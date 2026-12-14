import Foundation
import MacCadSketch
import simd

/// Replays an instance's local source history without borrowing editable inputs from that source.
@MainActor
struct IndependentInstance {
    private let base: PartEvaluation
    private let index: Int
    private let link: Feature
    private let source: BodyVersion
    private let occurrence: BodyVersion
    private let branch: [Feature]
    private let featureIDs: [CADID: CADID]
    private let sketchIDs: [CADID: [CADID: CADID]]
    private let parameterCopies: CopiedParameterBindings

    init(_ id: CADID, in base: PartEvaluation) throws {
        self.base = base
        let features = base.package.manifest.features
        guard let index = features.firstIndex(where: { $0.id == id }), base.states[id] == .valid,
              features[index].enabled, case .bodyInstance = features[index].parameters,
              case .target(let source)? = features[index].inputs.first, let output = features[index].outputs.only,
              output.disposition == .create else {
            throw SketchError.invalid("Choose a valid Linked Instance to make independent.")
        }
        let occurrence = BodyVersion(output.bodyId, id)
        guard base.versions[occurrence] != nil, base.versions[source] != nil else {
            throw SketchError.invalid("Repair the linked source or its placement before making it independent.")
        }
        self.index = index; self.link = features[index]; self.source = source; self.occurrence = occurrence

        let earlier = Dictionary(uniqueKeysWithValues: features[..<index].map { ($0.id, $0) })
        var pending = [source.featureId], needed: Set<CADID> = []
        while let id = pending.popLast() {
            guard needed.insert(id).inserted else { continue }
            guard needed.count <= 64 else { throw SketchError.invalid("This linked source exceeds the editable copy history limit.") }
            guard let feature = earlier[id], base.states[id] == .valid else {
                throw SketchError.invalid("Repair the linked source's history before making it independent.")
            }
            try Self.validate(feature, sourceBody: source.bodyId)
            pending.append(contentsOf: feature.inputs.compactMap(\.producer))
        }
        let branch = features[..<index].filter { needed.contains($0.id) }
        self.branch = branch
        featureIDs = Dictionary(uniqueKeysWithValues: branch.map { ($0.id, CADID()) })
        var sketchIDs: [CADID: [CADID: CADID]] = [:]
        for feature in branch {
            guard case .sketch(let sketch) = feature.parameters else { continue }
            let local = sketch.entities.map(\.id) + sketch.constraints.map(\.id)
            guard Set(local).count == local.count else { throw SketchError.invalid("The source sketch has ambiguous geometry identities.") }
            sketchIDs[feature.id] = Dictionary(uniqueKeysWithValues: local.map { ($0, CADID()) })
        }
        self.sketchIDs = sketchIDs
        let manifest = base.package.manifest
        let expressions = (branch + [features[index]]).flatMap(\.expressions).map(\.formula)
        let neededParameters = try CopiedParameterBindings.required(by: expressions, in: manifest)
        let originals = manifest.parameters ?? []
        guard originals.count + neededParameters.count <= 128 else {
            throw SketchError.invalid("The independent body would exceed the 128 named parameter limit.")
        }
        var taken = Set(originals.map(\.name)), names: [String: String] = [:]
        for name in neededParameters.map(\.name).sorted() {
            var number = 1
            while true {
                let suffix = number == 1 ? "_copy" : "_copy_\(number)"
                let copy = String(name.prefix(64 - suffix.count)) + suffix
                if taken.insert(copy).inserted { names[name] = copy; break }
                number += 1
            }
        }
        parameterCopies = try CopiedParameterBindings(source: manifest, destination: manifest, incoming: neededParameters,
                                                       names: names, expressions: expressions)
    }

    private static func validate(_ feature: Feature, sourceBody: CADID) throws {
        guard feature.inputs.allSatisfy({ $0.bodyVersion.map { $0.bodyId == sourceBody } ?? true }) else {
            throw SketchError.invalid("‘\(feature.name)’ depends on another body. Make its source self-contained before making this instance independent.")
        }
        let supported: Bool
        switch feature.parameters {
        case .sketch(let sketch):
            supported = !sketch.hasLinkedCopies && sketch.outlineOffsets.isEmpty && feature.inputs.count == 1 &&
                feature.inputs.allSatisfy { input in if case .datum = input { true } else if case .face = input { true } else { false } }
        case .extrude(let extrusion):
            supported = extrusion.mode == .newBody ? extrusion.extent == .distance : extrusion.mode == .cut
        case .hole, .sheetMetal, .spurGear, .gearRack, .helicalCoil, .socketHeadFastener, .fillet, .chamfer, .variableFillet, .twoDistanceChamfer, .distanceAngleChamfer:
            supported = true
        case .repeatFeature(let repeatParameters): supported = repeatParameters.mode == .cut
        case .transform(let move): supported = move.faceAlignment == nil
        case .importSTEP(_, let parts): supported = parts.count == 1
        default: supported = false
        }
        guard supported, feature.outputs.allSatisfy({ $0.bodyId == sourceBody }), feature.outputs.count <= 1 else {
            throw SketchError.invalid("‘\(feature.name)’ uses \(feature.parameters.title) history that cannot yet be copied independently.")
        }
    }

    func replay(using evaluator: PartEvaluator) async throws -> PartEvaluation {
        guard var previous = base.historyPrefix(before: link.id) else {
            throw SketchError.invalid("The linked feature is unavailable in the current history.")
        }
        var package = base.package
        package.manifest = parameterCopies.manifest
        package.manifest.features = Array(package.manifest.features[..<index])
        let geometry = evaluator.geometry
        let label = package.manifest.bodies.first { $0.id == occurrence.bodyId }?.name ?? link.name
        for original in branch {
            try Task.checkCancellation()
            var copy = try await clone(original, namedFor: label, in: previous, using: geometry)
            let prior = previous
            let insertion = package.manifest.features.count
            package.manifest.features.append(copy)
            if case .extrude(let extrusion) = copy.parameters, extrusion.mode == .newBody {
                // A profile's published key depends on the remapped sketch IDs. Obtain it by native replay.
                let trial = try await evaluator.evaluate(package, reusing: prior, includingAssembly: false)
                try requireValid(copy, in: trial)
                guard let output = trial.package.manifest.features[insertion].outputs.only, output.disposition == .create else {
                    throw cannotReplay(original, "The profile needs to create exactly one body.")
                }
                copy.outputs = [FeatureOutput(occurrence.bodyId, .create, output.provenanceKey, sweepCaps: output.sweepCaps)]
                package.manifest.features[insertion] = copy
            }
            if case .sketch = copy.parameters {
                let shown = package.manifest.sketchVisibility[original.id.description] ?? false
                package.manifest.sketchVisibility[copy.id.description] = shown
            }
            previous = try await evaluator.evaluate(package, reusing: prior, includingAssembly: false)
            try requireValid(copy, in: previous)
            let originalVersion = BodyVersion(source.bodyId, original.id)
            if let body = base.versions[originalVersion] {
                try await requireSameBody(body, previous.versions[BodyVersion(occurrence.bodyId, copy.id)],
                                          for: original, using: geometry)
            }
            package = previous.package
        }

        guard let id = featureIDs[source.featureId], case .bodyInstance(let transform) = link.parameters else {
            throw cannotReplay(link, "The independent branch has no terminal body.")
        }
        var target = BodyVersion(occurrence.bodyId, id)
        let relative = base.relativeComponentPlacement(from: source, to: link.componentID)
        if !relative.isIdentity {
            let transfer = Feature(.transform(relative.editableTransform), inputs: [.target(target)],
                                   name: "Place Independent Source",
                                   outputs: [FeatureOutput(occurrence.bodyId, .update, "target/\(occurrence.bodyId)")],
                                   componentID: link.componentID)
            package.manifest.features.append(transfer)
            previous = try await evaluator.evaluate(package, reusing: previous, includingAssembly: false)
            try requireValid(transfer, in: previous)
            package = previous.package
            target = BodyVersion(occurrence.bodyId, transfer.id)
        }
        var placement = link
        placement.inputs = [.target(target)]
        placement.parameters = .transform(transform)
        placement.expressions = try remap(link.expressions)
        placement.outputs = [FeatureOutput(occurrence.bodyId, .update, "target/\(occurrence.bodyId)")]
        package.manifest.features.append(placement)
        previous = try await evaluator.evaluate(package, reusing: previous, includingAssembly: false)
        try requireValid(placement, in: previous)
        try await requireSameBody(base.versions[occurrence]!, previous.versions[occurrence], for: link, using: geometry)
        package = previous.package

        // Replay affected rows in order so every saved reference can follow an already verified producer.
        var changed: Set<CADID> = [link.id], affectedBodies: Set<CADID> = [occurrence.bodyId]
        for original in base.package.manifest.features.dropFirst(index + 1) {
            try Task.checkCancellation()
            guard original.inputs.contains(where: { $0.producer.map(changed.contains) ?? false }) else {
                package.manifest.features.append(original)
                continue
            }
            guard changed.count <= 64 else { throw cannotReplay(link, "Too many downstream features require reference verification.") }
            var feature = original
            for (inputIndex, input) in original.inputs.enumerated() {
                guard let version = input.bodyVersion, changed.contains(version.featureId), input.reference != nil,
                      let old = base.versions[version] else { continue }
                guard let replacement = previous.versions[version] else {
                    throw cannotReplay(original, "Its earlier body is unavailable after copying.")
                }
                feature.inputs[inputIndex] = try await transfer(input, from: old, to: replacement, for: original, using: geometry)
            }
            package.manifest.features.append(feature)
            let trial = try await evaluator.evaluate(package, reusing: previous, includingAssembly: false)
            if base.states[feature.id] == .valid {
                try requireValid(feature, in: trial)
                for output in original.outputs {
                    let version = BodyVersion(output.bodyId, feature.id)
                    affectedBodies.insert(output.bodyId)
                    if let body = base.versions[version] {
                        try await requireSameBody(body, trial.versions[version], for: original, using: geometry)
                    }
                }
            }
            changed.insert(feature.id)
            previous = trial
            package = trial.package
        }
        try updateDrawings(in: &package.manifest, affectedBodies: affectedBodies)
        let result = try await evaluator.evaluate(package, reusing: previous)
        try result.package.manifest.validateResolved()
        guard result.package.manifest.bodies == base.package.manifest.bodies, result.active == base.active else {
            throw cannotReplay(link, "Body identities or the active results changed.")
        }
        return result
    }

    private func clone(_ original: Feature, namedFor body: String, in current: PartEvaluation,
                       using geometry: GeometryService) async throws -> Feature {
        guard let id = featureIDs[original.id] else { throw cannotReplay(original, "The source identity could not be copied.") }
        var parameters = original.parameters
        switch parameters {
        case .sketch(var sketch):
            sketch.entities = try sketch.entities.map {
                SketchEntity($0.curve, construction: $0.construction, id: try sketchID($0.id, in: original.id))
            }
            sketch.constraints = try sketch.constraints.map { constraint in
                let refs = try constraint.refs.map { ref in
                    try ref.entityId.map { SketchRef(try sketchID($0, in: original.id), ref.role) } ?? .origin
                }
                return SketchConstraint(constraint.kind, refs, constraint.value, id: try sketchID(constraint.id, in: original.id))
            }
            parameters = .sketch(sketch)
        case .extrude(var extrusion):
            if let curves = extrusion.profileCurveIDs {
                let profile = try localProfile(of: original)
                extrusion.profileCurveIDs = try curves.map { try sketchID($0, in: profile) }
            }
            if let region = extrusion.profileRegion {
                let profile = try localProfile(of: original)
                extrusion.profileRegion = try region.remappingCurves { try sketchID($0, in: profile) }
            }
            parameters = .extrude(extrusion)
        case .hole(let hole):
            guard let centers = hole.sketchCenters else { break }
            let profile = try localProfile(of: original)
            parameters = .hole(try HoleParameters(frame: hole.frame, center: hole.center, diameter: hole.diameter,
                depth: hole.depth, entrance: hole.entrance, pattern: hole.pattern, pitchCircle: hole.pitchCircle,
                placementOrigin: hole.placementOrigin, omittedPositions: hole.omittedPositions, drillPointAngle: hole.drillPointAngle,
                sketchCenters: centers.map { try sketchID($0, in: profile) }, endOffset: hole.endOffset,
                preset: hole.preset, multipleTargets: hole.multipleTargets,
                sketchDirection: hole.sketchDirection).preservingLegacyPlacement(from: hole))
        case .importSTEP(let label, let parts):
            parameters = .importSTEP(label, parts.map { $0.assigningBodyID(occurrence.bodyId) })
        default: break
        }
        var inputs: [FeatureInput] = []
        for input in original.inputs {
            if let version = input.bodyVersion {
                guard let old = base.versions[version], let producer = featureIDs[version.featureId],
                      let replacement = current.versions[BodyVersion(occurrence.bodyId, producer)] else {
                    throw cannotReplay(original, "A body dependency is unavailable in its independent history.")
                }
                inputs.append(try await transfer(input, from: old, to: replacement, for: original, using: geometry))
            } else if case .profile(let profile) = input {
                guard let replacement = featureIDs[profile] else { throw cannotReplay(original, "A source sketch is missing.") }
                inputs.append(.profile(replacement))
            } else if case .featureSource(let source) = input {
                guard let replacement = featureIDs[source] else { throw cannotReplay(original, "A source operation is missing.") }
                inputs.append(.featureSource(replacement))
            } else { inputs.append(input) }
        }
        let fields = try original.expressions.map { expression in
            FeatureExpression(field: try cloneField(expression.field, for: original.id), formula: expression.formula)
        }
        let outputs = original.outputs.compactMap { output -> FeatureOutput? in
            if output.disposition == .update { return FeatureOutput(occurrence.bodyId, .update, "target/\(occurrence.bodyId)") }
            if case .importSTEP = parameters { return FeatureOutput(occurrence.bodyId, .create, output.provenanceKey) }
            if case .sheetMetal = parameters {
                return FeatureOutput(occurrence.bodyId, .create, Feature.sheetMetalOutputKey(for: id))
            }
            if case .spurGear = parameters {
                return FeatureOutput(occurrence.bodyId, .create, Feature.spurGearOutputKey(for: id))
            }
            if case .gearRack = parameters {
                return FeatureOutput(occurrence.bodyId, .create, Feature.gearRackOutputKey(for: id))
            }
            if case .helicalCoil = parameters {
                return FeatureOutput(occurrence.bodyId, .create, Feature.helicalCoilOutputKey(for: id))
            }
            if case .socketHeadFastener = parameters {
                return FeatureOutput(occurrence.bodyId, .create, Feature.socketHeadFastenerOutputKey(for: id))
            }
            return nil
        }
        func label(_ value: String, limit: Int) -> String {
            String(String.UnicodeScalarView(value.unicodeScalars.prefix(limit))).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let name = "\(label(body, limit: 56)) · \(label(original.name, limit: 69))"
        var copy = Feature(parameters, inputs: inputs, name: name, id: id, outputs: outputs,
                           expressions: try remap(fields), componentID: link.componentID)
        copy.copyTangentEdgeBehavior(from: original)
        return copy
    }

    private func sketchID(_ id: CADID, in sketch: CADID) throws -> CADID {
        guard let replacement = sketchIDs[sketch]?[id] else { throw cannotReplay(link, "A sketch identity could not be copied.") }
        return replacement
    }

    private func localProfile(of feature: Feature) throws -> CADID {
        guard let profile = feature.inputs.compactMap({ if case .profile(let id) = $0 { id } else { nil } }).only,
              sketchIDs[profile] != nil else { throw cannotReplay(feature, "A source sketch is missing.") }
        return profile
    }

    private func cloneField(_ field: ModelInputError.Field, for feature: CADID) throws -> ModelInputError.Field {
        guard case .sketchDimension(let dimension) = field else { return field }
        let remapped: SketchDimensionField = switch dimension {
        case .scalar(let id): .scalar(try sketchID(id, in: feature))
        case .coordinate(let id, let axis): .coordinate(try sketchID(id, in: feature), axis)
        case .outlineOffset(let id): .outlineOffset(try sketchID(id, in: feature))
        case .pattern(let id, let dimension): .pattern(try sketchID(id, in: feature), dimension)
        }
        return .sketchDimension(remapped)
    }

    private func updateDrawings(in manifest: inout PartManifest, affectedBodies: Set<CADID>) throws {
        for drawing in manifest.shopDrawings where affectedBodies.contains(drawing.bodyID) {
            let anchors = drawing.dimensions.flatMap { [$0.first, $0.second].compactMap { $0 } }
            guard !drawing.pocketDimensions.contains(where: { featureIDs[$0.cutID] != nil }),
                  drawing.bodyID == occurrence.bodyId || !anchors.contains(where: { featureIDs[$0.featureID] != nil }) else {
                throw cannotReplay(link, "A saved drawing on an affected body refers to the linked features. Remove those dimensions before making the instance independent.")
            }
            guard drawing.bodyID == occurrence.bodyId, anchors.contains(where: { featureIDs[$0.featureID] != nil }) else { continue }
            func center(_ anchor: ShopDrawingHoleCenter) throws -> ShopDrawingHoleCenter {
                guard let feature = featureIDs[anchor.featureID] else { return anchor }
                var position = anchor.position
                if case .sketchCenter(let id) = anchor.position {
                    guard let hole = branch.first(where: { $0.id == anchor.featureID }) else {
                        throw cannotReplay(link, "A saved drawing refers to an unavailable Hole layout.")
                    }
                    position = .sketchCenter(try sketchID(id, in: localProfile(of: hole)))
                }
                return ShopDrawingHoleCenter(featureID: feature, position: position,
                                             copies: anchor.copies.filter { $0.featureID != link.id })
            }
            let dimensions = try drawing.dimensions.map {
                try ShopDrawingDimension(id: $0.id, view: $0.view, kind: $0.kind, first: center($0.first),
                                         second: $0.second.map(center), tolerance: $0.tolerance)
            }
            try manifest.setShopDrawing(ShopDrawingSettings(bodyID: drawing.bodyID, sectionPosition: drawing.sectionPosition,
                sectionAxis: drawing.sectionAxis, sectionReversed: drawing.sectionReversed, centerMarks: drawing.centerMarks,
                boltCircles: drawing.boltCircles, holeDimensionGuides: drawing.holeDimensionGuides, hiddenEdges: drawing.hiddenEdges,
                isometricView: drawing.isometricView, turningAxis: drawing.turningAxis, turningTolerances: drawing.turningTolerances,
                shaftDimensions: drawing.shaftDimensions, rimCallouts: drawing.rimCallouts,
                paperSize: drawing.paperSize, printScale: drawing.printScale,
                dimensions: dimensions, titleBlock: drawing.titleBlock, overallTolerances: drawing.overallTolerances,
                detailView: drawing.detailView, pocketDimensions: drawing.pocketDimensions))
        }
    }

    private func requireValid(_ feature: Feature, in result: PartEvaluation) throws {
        guard result.states[feature.id] == .valid else {
            throw cannotReplay(feature, result.states[feature.id]?.message ?? "The copied feature did not evaluate.")
        }
    }

    private func requireSameBody(_ original: EvaluatedBody, _ candidate: EvaluatedBody?, for feature: Feature,
                                 using geometry: GeometryService) async throws {
        guard let candidate else { throw cannotReplay(feature, "The original solid was not reproduced.") }
        let old = original.scene.properties, new = candidate.scene.properties
        let volumeTolerance = max(1e-10, old.volume * 1e-9)
        guard old.solidCount == 1, new.solidCount == 1, original.rgba == candidate.rgba,
              abs(old.volume - new.volume) <= volumeTolerance,
              IndependentReference.near(old.minimum, new.minimum), IndependentReference.near(old.maximum, new.maximum),
              abs(try await geometry.overlapVolume(between: original.scene.solid, and: candidate.scene.solid) - old.volume) <= volumeTolerance else {
            throw cannotReplay(feature, "The reproduced solid does not match the existing shape and placement.")
        }
    }

    private func cannotReplay(_ feature: Feature, _ detail: String) -> SketchError {
        .invalid("Cannot make this instance independent at ‘\(feature.name)’. \(detail)")
    }

    private func remap(_ expressions: [FeatureExpression]) throws -> [FeatureExpression] {
        try expressions.map { FeatureExpression(field: $0.field, formula: try parameterCopies.formula($0.formula)) }
    }

    private func transfer(_ input: FeatureInput, from old: EvaluatedBody, to new: EvaluatedBody,
                          for feature: Feature, using geometry: GeometryService) async throws -> FeatureInput {
        let version = new.version
        guard let (kind, key) = input.reference else {
            return if case .target = input { .target(version) } else { .tool(version) }
        }
        let replacement: String
        do { replacement = try await IndependentReference.matching(kind, key: key, from: old.scene, to: new.scene, using: geometry) }
        catch is CancellationError { throw CancellationError() }
        catch { throw cannotReplay(feature, "A saved \(kind.rawValue) reference could not be matched uniquely to independent geometry.") }
        switch input {
        case .face: return .face(version, replacement)
        case .edge: return .edge(version, replacement)
        case .vertex: return .vertex(version, replacement)
        case .projectedEdge(_, _, let entity): return .projectedEdge(version, replacement, entity)
        default: return input
        }
    }
}

extension FeatureInput {
    var bodyVersion: BodyVersion? {
        switch self {
        case .target(let body), .tool(let body), .face(let body, _), .edge(let body, _),
             .vertex(let body, _), .projectedEdge(let body, _, _): body
        default: nil
        }
    }

    var reference: (IndependentReference.Kind, String)? {
        switch self {
        case .face(_, let key): (.face, key)
        case .edge(_, let key), .projectedEdge(_, let key, _): (.edge, key)
        case .vertex(_, let key): (.vertex, key)
        default: nil
        }
    }
}

private extension Array {
    var only: Element? { count == 1 ? first : nil }
}

/// Uses the display tables only to enumerate keys. All matching evidence comes from the exact native trims.
enum IndependentReference {
    enum Kind: String { case face, edge, vertex }

    private static let linearTolerance = 3e-6
    private static let angularTolerance = 1e-8

    static func near(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Bool { simd_distance(a, b) <= linearTolerance }

    static func matching(_ kind: Kind, key: String, from old: SolidScene, to new: SolidScene,
                         using geometry: GeometryService) async throws -> String {
        let candidates: [String]
        switch kind {
        case .face:
            let reference = try await face(key, in: old, using: geometry)
            candidates = try await unique(new.mesh.planarFaceKeys.compactMap { new.mesh.faceReferences[$0] }) { candidate in
                let measure = try await geometry.measure(new.solid, key: candidate, kind: .area)
                guard reference.matches(area: measure.0, center: measure.1) else { return false }
                let proof = try await face(candidate, in: new, using: geometry, measured: measure)
                return reference.hasSameBoundary(as: proof)
            }
        case .edge:
            let reference = try await geometry.projectionGeometry(ofEdge: key, on: old.solid)
            candidates = try await unique(Array(new.mesh.edgeReferences.values)) { candidate in
                let proof = try await geometry.projectionGeometry(ofEdge: candidate, on: new.solid)
                return sameEdge(reference, proof)
            }
        case .vertex:
            let reference = try await geometry.measure(old.solid, key: key, kind: .vertex).1
            candidates = try await unique(Array(new.mesh.vertexReferences.values)) { candidate in
                near(reference, try await geometry.measure(new.solid, key: candidate, kind: .vertex).1)
            }
        }
        guard let match = candidates.only else { throw unresolved(kind) }
        return match
    }

    static func matchingThreadWall(_ wall: String, rim: String, from old: SolidScene, to new: SolidScene,
                                   using geometry: GeometryService) async throws -> String {
        let oldSupport = try await geometry.threadSupport(old.solid, wall: wall, start: rim)
        let oldArea = try await geometry.measure(old.solid, key: wall, kind: .area)
        let newRim = try await matching(.edge, key: rim, from: old, to: new, using: geometry)
        let candidates = try await unique(Array(new.mesh.faceReferences.values)) { key in
            let support = try await geometry.threadSupport(new.solid, wall: key, start: newRim)
            guard oldSupport.isInternal == support.isInternal,
                  abs(oldSupport.stockDiameter - support.stockDiameter) <= linearTolerance,
                  abs(oldSupport.availableLength - support.availableLength) <= linearTolerance,
                  near(oldSupport.startCenter, support.startCenter),
                  simd_distance(oldSupport.inward, support.inward) <= angularTolerance else { return false }
            let area = try await geometry.measure(new.solid, key: key, kind: .area)
            return abs(oldArea.0 - area.0) <= max(1e-9, oldArea.0 * 1e-9) && near(oldArea.1, area.1)
        }
        guard let match = candidates.only else { throw unresolved(.face) }
        return match
    }

    private static func unique(_ candidates: [String], matching proof: (String) async throws -> Bool) async throws -> [String] {
        guard candidates.count <= 2048 else { return [] }
        var matches: [String] = []
        for key in Set(candidates).sorted() {
            try Task.checkCancellation()
            do {
                if try await proof(key) { matches.append(key); if matches.count > 1 { break } }
            } catch is GeometryFailure { continue }
        }
        return matches
    }

    private static func unresolved(_ kind: Kind) -> SketchError {
        .invalid("A saved \(kind.rawValue) reference could not be matched uniquely to independent geometry. Repair or remove that reference before making the instance independent.")
    }

    private struct PlanarFace {
        let area: Double
        let center, normal: SIMD3<Double>
        let edges: [GeometryService.ProjectableEdge]

        func matches(area: Double, center: SIMD3<Double>) -> Bool {
            abs(self.area - area) <= max(1e-9, self.area * 1e-9) && IndependentReference.near(self.center, center)
        }

        func hasSameBoundary(as other: Self) -> Bool {
            guard simd_distance(normal, other.normal) <= IndependentReference.angularTolerance,
                  edges.count == other.edges.count else { return false }
            var remaining = other.edges
            for edge in edges {
                let matches = remaining.indices.filter { IndependentReference.sameEdge(edge, remaining[$0]) }
                guard let index = matches.only else { return false }
                remaining.remove(at: index)
            }
            return true
        }
    }

    private static func face(_ key: String, in scene: SolidScene, using geometry: GeometryService,
                             measured: (Double, SIMD3<Double>)? = nil) async throws -> PlanarFace {
        let measurement: (Double, SIMD3<Double>)
        if let measured { measurement = measured }
        else { measurement = try await geometry.measure(scene.solid, key: key, kind: .area) }
        let plane = try await geometry.plane(ofFace: key, on: scene.solid)
        let ordinals = try await geometry.projectionBoundaryEdges(ofFace: key, on: scene.solid)
        guard !ordinals.isEmpty, ordinals.count <= 256 else { throw unresolved(.face) }
        var edges: [GeometryService.ProjectableEdge] = []
        for ordinal in ordinals {
            guard let edge = scene.mesh.edgeReferences[ordinal] else { throw unresolved(.face) }
            edges.append(try await geometry.projectionGeometry(ofEdge: edge, on: scene.solid))
        }
        return PlanarFace(area: measurement.0, center: measurement.1, normal: plane.normal, edges: edges)
    }

    private static func sameEdge(_ a: GeometryService.ProjectableEdge, _ b: GeometryService.ProjectableEdge) -> Bool {
        switch (a, b) {
        case (.line(let a0, let a1), .line(let b0, let b1)):
            return samePoints([a0, a1], [b0, b1])
        case (.spline(let a0, let a1, let a2, let a3), .spline(let b0, let b1, let b2, let b3)):
            return samePoints([a0, a1, a2, a3], [b0, b1, b2, b3])
        case (.circle(let ca, let na, let sa, let ra, let aa, let fullA),
              .circle(let cb, let nb, let sb, let rb, let ab, let fullB)):
            guard fullA == fullB, near(ca, cb), abs(ra - rb) <= linearTolerance,
                  simd_length(simd_cross(na, nb)) <= angularTolerance,
                  abs(abs(aa) - abs(ab)) <= angularTolerance else { return false }
            if fullA { return true }
            func samples(_ center: SIMD3<Double>, _ normal: SIMD3<Double>, _ start: SIMD3<Double>, _ radius: Double,
                         _ sweep: Double) -> [SIMD3<Double>] {
                [0, 0.5, 1].map { sample in
                    let angle = sweep * sample
                    return center + radius * (start * cos(angle) + simd_cross(normal, start) * sin(angle))
                }
            }
            return samePoints(samples(ca, na, sa, ra, aa), samples(cb, nb, sb, rb, ab))
        default: return false
        }
    }

    private static func samePoints(_ first: [SIMD3<Double>], _ second: [SIMD3<Double>]) -> Bool {
        zip(first, second).allSatisfy { near($0, $1) } || zip(first, second.reversed()).allSatisfy { near($0, $1) }
    }
}
