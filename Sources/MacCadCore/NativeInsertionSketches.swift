import Foundation
import MacCadSketch

/// Records the new identity of every authored or generated curve in its source sketch.
struct NativeInsertionSketches {
    private let copies: [CADID: SketchCopy]

    init(features: [Feature]) throws {
        var copies: [CADID: SketchCopy] = [:]
        for feature in features {
            try Task.checkCancellation()
            guard case .sketch(let sketch) = feature.parameters else { continue }
            guard copies[feature.id] == nil else { throw Self.invalid("A source sketch identity is duplicated.") }
            let coordinates: SketchCoordinateSpace = if case .datum? = feature.inputs.first { .datum } else { .planarFace }
            do { copies[feature.id] = try SketchCopy(sketch, coordinates: coordinates) }
            catch { throw Self.invalid("The source sketch ‘\(feature.name)’ could not be copied. \(error.localizedDescription)") }
        }
        self.copies = copies
    }

    func entity(_ id: CADID, in sketchID: CADID) throws -> CADID {
        guard let replacement = copies[sketchID]?.entities[id] else {
            throw Self.invalid("A feature refers to a missing or unverified curve in its source sketch.")
        }
        return replacement
    }

    /// Inactive copies also reserve their destination by sketch entity, so
    /// remap every available layout identity, including deselected centers.
    func pointPatternCenters(for feature: Feature) -> [String: CADID] {
        guard case .pointPattern = feature.parameters, case .profile(let layout)? = feature.inputs.last,
              let copy = copies[layout] else { return [:] }
        return Dictionary(uniqueKeysWithValues: copy.entities.map { ($0.key.description, $0.value) })
    }

    func parameters(for sourceFeature: Feature) throws -> Feature.Parameters {
        switch sourceFeature.parameters {
        case .sketch:
            guard let sketch = copies[sourceFeature.id] else { throw missingSketch(for: sourceFeature) }
            return .sketch(sketch.parameters)
        case .extrude(var extrusion):
            if let anchor = extrusion.thinWallAnchor {
                extrusion.thinWallAnchor = try entity(anchor, in: profile(of: sourceFeature))
            }
            if let curves = extrusion.profileCurveIDs {
                let owner = try profile(of: sourceFeature)
                extrusion.profileCurveIDs = try curves.map { try entity($0, in: owner) }
            }
            if let region = extrusion.profileRegion {
                let owner = try profile(of: sourceFeature)
                extrusion.profileRegion = try region.remappingCurves { try entity($0, in: owner) }
            }
            return .extrude(extrusion)
        case .revolve(var revolve):
            if let anchor = revolve.thinWallAnchor {
                revolve.thinWallAnchor = try entity(anchor, in: profile(of: sourceFeature))
            }
            if let curves = revolve.profileCurveIDs {
                let owner = try profile(of: sourceFeature)
                revolve.profileCurveIDs = try curves.map { try entity($0, in: owner) }
            }
            if let region = revolve.profileRegion {
                let owner = try profile(of: sourceFeature)
                revolve.profileRegion = try region.remappingCurves { try entity($0, in: owner) }
            }
            if case .constructionLine(let id) = revolve.axis {
                revolve.axis = .constructionLine(try entity(id, in: profile(of: sourceFeature)))
            }
            return .revolve(revolve)
        case .pointPattern(let p):
            guard case .profile(let layout)? = sourceFeature.inputs.last else { throw missingSketch(for: sourceFeature) }
            let centers = try p.centers.map { try entity($0, in: layout) }
            return .pointPattern(try .init(centers: centers, result: p.result))
        case .pathPattern(let p):
            guard case .profile(let path)? = sourceFeature.inputs.dropFirst().first else { throw missingSketch(for: sourceFeature) }
            return .pathPattern(try BodyPathPatternParameters(entity: entity(p.entity, in: path), count: p.count,
                                                              reverse: p.reverse, keepOrientation: p.keepOrientation,
                                                              result: p.result, omittedInstances: p.omittedInstances,
                                                              continuation: p.continuation.map { try entity($0, in: path) },
                                                              pitch: p.pitch, endPitch: p.endPitch))
        case .sweep(let sweep):
            let route = try sourceFeature.validatedSweepInputs(for: sweep.mode).path
            return .sweep(try SweepParameters(pathEntityIds: sweep.pathEntityIds.map { try entity($0, in: route) },
                                              wallThickness: sweep.wallThickness, mode: sweep.mode,
                                              closesAtStation: sweep.closesAtStation, wallPlacement: sweep.wallPlacement))
        case .hole(let hole):
            guard let centers = hole.sketchCenters else { return sourceFeature.parameters }
            guard let owner = try sourceFeature.validatedHoleInputs(hole).sketch else { throw missingSketch(for: sourceFeature) }
            let newCenters = try centers.map { try entity($0, in: owner) }
            return .hole(try HoleParameters(frame: hole.frame, center: hole.center, diameter: hole.diameter,
                depth: hole.depth, entrance: hole.entrance, pattern: hole.pattern, pitchCircle: hole.pitchCircle,
                placementOrigin: hole.placementOrigin, omittedPositions: hole.omittedPositions, drillPointAngle: hole.drillPointAngle,
                sketchCenters: newCenters, endOffset: hole.endOffset, preset: hole.preset,
                multipleTargets: hole.multipleTargets, sketchDirection: hole.sketchDirection).preservingLegacyPlacement(from: hole))
        // Loft's stations and projected/path-normal sketch links are represented by FeatureInput.
        // The importer remaps import occurrences and their immutable payload paths separately.
        case .loft, .hollowLoft, .loftOnBody, .thread, .sheetMetal, .spurGear, .gearRack, .helicalCoil, .socketHeadFastener, .leadScrew, .matchingNut,
             .boolean, .fillet, .chamfer, .shell, .draft, .variableFillet,
             .twoDistanceChamfer, .distanceAngleChamfer, .transform, .bodyScale, .bodyPattern, .bodyMirror, .bodySplit,
             .bodyInstance, .fittedPart, .importSTEP, .repeatFeature:
            return sourceFeature.parameters
        }
    }

    func field(_ field: ModelInputError.Field, of featureID: CADID) throws -> ModelInputError.Field {
        guard case .sketchDimension(let dimension) = field else { return field }
        guard let copy = copies[featureID] else { throw Self.invalid("An expression refers to a missing source sketch.") }
        let mapped: SketchDimensionField
        switch dimension {
        case .scalar(let id):
            guard let constraint = copy.constraints[id] else { throw Self.invalid("A source sketch constraint is unavailable.") }
            mapped = .scalar(constraint)
        case .coordinate(let id, let axis):
            guard let constraint = copy.constraints[id] else { throw Self.invalid("A source sketch constraint is unavailable.") }
            mapped = .coordinate(constraint, axis)
        case .outlineOffset(let id):
            guard let outline = copy.outlines[id] else { throw Self.invalid("A source linked outline is unavailable.") }
            mapped = .outlineOffset(outline)
        case .pattern(let id, let dimension):
            guard let pattern = copy.patterns[id] else { throw Self.invalid("A source linked pattern is unavailable.") }
            mapped = .pattern(pattern, dimension)
        }
        return .sketchDimension(mapped)
    }

    private func profile(of feature: Feature) throws -> CADID {
        guard case .profile(let owner)? = feature.inputs.first, copies[owner] != nil else { throw missingSketch(for: feature) }
        return owner
    }

    private func missingSketch(for feature: Feature) -> SketchError {
        Self.invalid("The source sketch for ‘\(feature.name)’ is unavailable.")
    }

    private static func invalid(_ reason: String) -> SketchError { .invalid(reason) }

    private struct SketchCopy {
        let parameters: SketchParameters
        let entities: [CADID: CADID]
        let constraints: [CADID: CADID]
        let outlines: [CADID: CADID]
        let patterns: [CADID: CADID]

        init(_ original: SketchParameters, coordinates: SketchCoordinateSpace) throws {
            let authored = original.entities.map(\.id)
            let constraintIDs = original.constraints.map(\.id)
            let outlineIDs = original.outlineOffsets.map(\.id)
            let patternIDs = original.rectangularPatterns.map(\.id) + original.circularPatterns.map(\.id)
            let mirrorIDs = original.mirrorLinks.map(\.id)
            let declared = authored + constraintIDs + outlineIDs + patternIDs + mirrorIDs
            guard Set(declared).count == declared.count else { throw invalid("A sketch contains an ambiguous identity.") }

            var occupied = Set(declared)
            occupied.formUnion(original.rectangularPatterns.flatMap(\.activeOutputIDs))
            occupied.formUnion(original.circularPatterns.flatMap(\.activeOutputIDs))
            occupied.formUnion(original.mirrorLinks.flatMap(\.activeOutputIDs))
            let originals = try Self.freshIDs(authored, occupied: &occupied)
            let constraints = try Self.freshIDs(constraintIDs, occupied: &occupied)
            let outlines = try Self.freshIDs(outlineIDs, occupied: &occupied)
            let patterns = try Self.freshIDs(patternIDs, occupied: &occupied)
            let mirrors = try Self.freshIDs(mirrorIDs, occupied: &occupied)
            var allCurves = originals

            func authoredID(_ id: CADID) throws -> CADID {
                guard let replacement = originals[id] else { throw invalid("A linked curve's authored source is unavailable.") }
                return replacement
            }
            func registerCopies(_ old: [CADID], _ new: [CADID]) throws {
                guard old.count == new.count else { throw invalid("A linked sketch copy changed its layout during insertion.") }
                for (prior, next) in zip(old, new) {
                    guard occupied.insert(next).inserted, allCurves.updateValue(next, forKey: prior) == nil else {
                        throw invalid("A generated curve identity is ambiguous.")
                    }
                }
            }

            var sketch = original
            sketch.entities = try original.entities.map { SketchEntity($0.curve, construction: $0.construction, id: try authoredID($0.id)) }
            sketch.constraints = try original.constraints.map { constraint in
                let refs = try constraint.refs.map { ref -> SketchRef in
                    guard let id = ref.entityId else {
                        guard ref == .origin else { throw invalid("A sketch constraint has an invalid origin reference.") }
                        return .origin
                    }
                    return SketchRef(try authoredID(id), ref.role)
                }
                return SketchConstraint(constraint.kind, refs, constraint.value, id: constraints[constraint.id]!)
            }
            // Outline outputs are archived as ordinary sketch entities and retain their explicit IDs
            // inside the link. Pattern and mirror outputs are instead derived from the new link/source IDs.
            sketch.outlineOffsets = try original.outlineOffsets.map { outline in
                try SketchOutlineLink(id: outlines[outline.id]!, seed: authoredID(outline.seed), distance: outline.distance,
                                      outward: outline.outward, sourceIDs: outline.sourceIDs.map(authoredID),
                                      outputIDs: outline.outputIDs.map(authoredID))
            }
            sketch.rectangularPatterns = try original.rectangularPatterns.map { pattern in
                let replacement = try SketchRectangularPattern(id: patterns[pattern.id]!, sourceIDs: pattern.sourceIDs.map(authoredID),
                    columns: pattern.columns, rows: pattern.rows, columnSpacing: pattern.columnSpacing, rowSpacing: pattern.rowSpacing,
                    angle: pattern.angle)
                // The public constructor enumerates both lists by the same row, column and source order.
                try registerCopies(pattern.activeOutputIDs, replacement.activeOutputIDs)
                return replacement
            }
            sketch.circularPatterns = try original.circularPatterns.map { pattern in
                let replacement = try SketchCircularPattern(id: patterns[pattern.id]!, sourceIDs: pattern.sourceIDs.map(authoredID),
                                                            count: pattern.count, center: pattern.center, sweep: pattern.sweep)
                try registerCopies(pattern.activeOutputIDs, replacement.activeOutputIDs)
                return replacement
            }
            sketch.mirrorLinks = try original.mirrorLinks.map { mirror in
                let replacement = try SketchMirrorLink(id: mirrors[mirror.id]!, sourceIDs: mirror.sourceIDs.map(authoredID),
                                                       axisID: authoredID(mirror.axisID))
                try registerCopies(mirror.activeOutputIDs, replacement.activeOutputIDs)
                return replacement
            }
            var validation = sketch.draft
            validation.coordinateSpace = coordinates
            try validation.validateOutlineOffsets()
            try validation.validateLinkedSketchCopies()
            sketch.worldProjectedEdgeIDs = try Set(original.worldProjectedEdgeIDs.map(authoredID))
            parameters = sketch
            entities = allCurves
            self.constraints = constraints
            self.outlines = outlines
            self.patterns = patterns
        }

        private static func freshIDs(_ ids: [CADID], occupied: inout Set<CADID>) throws -> [CADID: CADID] {
            var fresh: [CADID] = []
            for _ in ids {
                let count = fresh.count
                for _ in 0..<16 {
                    let id = CADID()
                    if occupied.insert(id).inserted { fresh.append(id); break }
                }
                guard fresh.count > count else { throw invalid("Could not allocate an independent sketch identity.") }
            }
            // Mixed lofts use authored curve order to pick a matching station seam.
            return Dictionary(uniqueKeysWithValues: zip(ids.sorted(), fresh.sorted()))
        }
    }
}
