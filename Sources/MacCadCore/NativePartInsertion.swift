import Foundation
import MacCadSketch
import simd

/// Replays a saved model as independently editable history in an existing document.
public struct NativePartInsertion: Sendable {
    public enum Selection: Hashable, Sendable { case all, body(CADID), bodies(Set<CADID>), component(CADID) }

    /// Source components with editable history, including the implicit root of a legacy package.
    public static func reusableComponents(in manifest: PartManifest) -> [PartComponent] {
        let records = manifest.components.isEmpty
            ? [PartComponent(id: manifest.documentId, name: PartComponent.rootName)] : manifest.components
        var owners = Set(manifest.features.map { manifest.normalizedComponentOwner($0.componentID) })
        for node in manifest.componentHierarchy.ordered.reversed() where owners.contains(node.component.id) {
            if let parent = node.component.parentID { owners.insert(parent) }
        }
        return records.filter { owners.contains($0.id == records.first?.id ? nil : $0.id) }
    }

    /// Portable captures can store an entire branch, but no unrelated history.
    public static func containsOnlyBranch(_ id: CADID, in manifest: PartManifest) -> Bool {
        let tree = manifest.componentHierarchy, ids = tree.branch(id)
        let reusable = reusableComponents(in: manifest)
        return reusable.contains { $0.id == id } && reusable.allSatisfy { ids.contains($0.id) }
    }

    private let source, destination: PartEvaluation; private let features: [Feature]
    private let joints: [AssemblyJoint]; private let drives: [ScrewDrive]; private let threadedBodies: Set<CADID>
    private let featureIDs, bodyIDs, relationshipIDs, familyIDs: [CADID: CADID]
    private let featureKeys, bodyKeys: [String: CADID]
    private let destinationComponents: [PartComponent]; private let destinationOwner: CADID?
    private let copiedComponentIDs: [CADID?: CADID]
    private let libraryPlacement: (bodies: [CADID], origin: SIMD3<Double>)?
    private let libraryComponentPlacement: (sourceID: CADID, origin: SIMD3<Double>)?
    private let usesSelectedParameters: Bool

    init(source: PartEvaluation, selection: Selection, destination: PartEvaluation, libraryOrigin: SIMD3<Double>? = nil,
         componentID: CADID? = nil) throws {
        try Task.checkCancellation()
        self.source = source
        self.destination = destination
        let active = Set(source.active.keys)
        let sourceManifest = source.package.manifest
        let componentBodies: Set<CADID>?
        if case .component(let id) = selection {
            guard Self.reusableComponents(in: sourceManifest).contains(where: { $0.id == id }) else {
                throw Self.invalid("Choose a source component with editable history.")
            }
            let branch = sourceManifest.componentHierarchy.branch(Self.sourceOwner(for: id, in: sourceManifest))
            let sourceOwnerByBody = sourceManifest.componentOwnership.bodies
            componentBodies = Set(sourceManifest.bodies.lazy.map(\.id).filter { branch.contains(sourceOwnerByBody[$0]) })
        } else {
            componentBodies = nil
        }
        let selected: Set<CADID> = switch selection {
        case .all: active
        case .body(let body): [body]
        case .bodies(let bodies): bodies
        case .component: active.intersection(componentBodies ?? [])
        }
        let scope: Selection
        if let libraryOrigin {
            guard (0..<3).allSatisfy({ ModelLimits.signedOffset.contains(libraryOrigin[$0]) }) else {
                throw Self.invalid("Choose a library part origin within ±100,000 mm on each world axis.")
            }
            if case .component(let id) = selection {
                libraryComponentPlacement = (id, libraryOrigin)
                libraryPlacement = nil
                scope = selection
            } else {
                let ordered = sourceManifest.bodies.map(\.id).filter(selected.contains)
                guard !ordered.isEmpty, selected.isSubset(of: active), ordered.count == selected.count else {
                    throw Self.invalid("Choose active library solids to place.")
                }
                libraryPlacement = (ordered, libraryOrigin)
                libraryComponentPlacement = nil
                // Keep the existing single-body capture path, including its
                // behavior with a source file that still has unrelated sketches.
                scope = selection == .all && ordered.count == 1 ? .body(ordered[0]) : selection
            }
        } else {
            libraryPlacement = nil
            libraryComponentPlacement = nil
            scope = selection
        }
        features = try Self.select(scope, from: source)
        if case .bodies = scope { usesSelectedParameters = true } else { usesSelectedParameters = false }
        guard !features.isEmpty else { throw Self.invalid("The source document has no editable features to insert.") }
        let relations = try Self.selectAssembly(scope, bodies: componentBodies ?? selected, from: sourceManifest)
        joints = relations.joints
        drives = relations.drives
        threadedBodies = Set(features.filter(\.buildsThreadedGeometry).flatMap { $0.outputs.map(\.bodyId) })
        let existing = destination.package.manifest.assemblyConfiguration
        guard existing.joints.count + existing.drives.count + joints.count + drives.count <= AssemblyJoint.maximumCount else {
            throw Self.invalid("Inserting this model would exceed the assembly relationship limit.")
        }

        // Give unavailable producers fresh identities too, so an unresolved
        // reference cannot attach to a body or feature in the receiving file.
        let referencedFeatures = Set(features.flatMap { $0.inputs.compactMap(\.producer) })
        let referencedBodies = Set(features.flatMap { $0.inputs.compactMap { $0.bodyVersion?.bodyId } })
        let outputs = Set(features.flatMap { $0.outputs.map(\.bodyId) })
        let destinationManifest = destination.package.manifest
        var occupied = Self.identities(in: sourceManifest).union(Self.identities(in: destinationManifest))
        let components = try Self.copyComponents(from: sourceManifest, to: destinationManifest, scope: scope,
                                                 features: features, destination: componentID, occupied: &occupied)
        destinationComponents = components.records
        destinationOwner = destinationManifest.normalizedComponentOwner(componentID)
        copiedComponentIDs = components.copies
        featureIDs = try Self.freshIDs(Set(features.map(\.id)).union(referencedFeatures), occupied: &occupied)
        bodyIDs = try Self.freshIDs(outputs.union(referencedBodies), occupied: &occupied)
        familyIDs = try Self.freshIDs(Set(features.compactMap(\.instanceFamily)), occupied: &occupied)
        featureKeys = Dictionary(uniqueKeysWithValues: featureIDs.map { ($0.key.description, $0.value) })
        bodyKeys = Dictionary(uniqueKeysWithValues: bodyIDs.map { ($0.key.description, $0.value) })
        relationshipIDs = try Self.freshIDs(Set(joints.map(\.id) + drives.map(\.id)), occupied: &occupied)
    }

    func copiedBodyID(_ sourceID: CADID) -> CADID? { bodyIDs[sourceID] }

    func copiedComponentID(_ sourceID: CADID) -> CADID? {
        copiedComponentIDs[Self.sourceOwner(for: sourceID, in: source.package.manifest)]
    }

    func replay(using evaluator: PartEvaluator) async throws -> PartEvaluation {
        let resources = try NativeInsertionResources(source: source.package, destination: destination.package,
                                                     selectedFeatures: features, usesSelectedParameters: usesSelectedParameters)
        let sketches = try NativeInsertionSketches(features: features)
        var package = destination.package
        package.manifest = resources.parameters.manifest
        package.manifest.components = destinationComponents
        package.manifest.payloads = resources.payloads
        package.geometry = resources.geometry
        package.manifest.bodies += copiedBodyRecords()
        for feature in features {
            if let shown = source.package.manifest.sketchVisibility[feature.id.description] {
                package.manifest.sketchVisibility[featureIDs[feature.id]!.description] = shown
            }
        }

        var previous = destination
        var start = features.startIndex
        while start < features.endIndex {
            // An array run uses body IDs only. It needs no intermediate
            // geometry for matching faces, edges, or sketch profiles.
            var end = start + 1
            if let family = features[start].instanceFamily {
                while end < features.endIndex && features[end].instanceFamily == family { end += 1 }
            }
            let offset = package.manifest.features.count
            for original in features[start..<end] {
                try Task.checkCancellation()
                var item = try await copy(original, into: previous, sketches: sketches, resources: resources, using: evaluator)
                if original.hasProfileBodyOutputs {
                    item.outputs = try await profileOutputs(of: original, copiedAs: item, in: package,
                                                            reusing: previous, using: evaluator)
                }
                package.manifest.features.append(item)
            }
            let next = try await evaluator.evaluate(package, reusing: previous, includingAssembly: false)
            let versions = end - start > 1 ? Dictionary(grouping: next.versions.keys, by: \.featureId) : nil
            for index in start..<end {
                try Task.checkCancellation()
                let item = package.manifest.features[offset + (index - start)]
                try await verify(features[index], copiedAs: item, in: next, versions: versions,
                                 sketches: sketches, using: evaluator.geometry)
            }
            previous = next
            package = next.package
            start = end
        }

        try await copyFinishes(into: &package.manifest, evaluated: previous, using: evaluator.geometry)
        let copiedJoints = try await copyJoints(into: previous, using: evaluator.geometry)
        let copiedDrives = try copyScrewDrives()
        let existing = destination.package.manifest.assemblyConfiguration
        try package.manifest.setAssemblyConfiguration(.init(joints: existing.joints + copiedJoints, drives: existing.drives + copiedDrives))
        try package.manifest.validateResolved()
        let candidate = try await evaluator.evaluate(package, reusing: previous)
        try await verifyFinal(candidate, copiedJoints: copiedJoints, copiedDrives: copiedDrives, using: evaluator.geometry)
        if let libraryPlacement {
            return try await place(libraryPlacement.bodies, at: libraryPlacement.origin, in: candidate, using: evaluator)
        }
        if let libraryComponentPlacement {
            return try await placeComponent(libraryComponentPlacement.sourceID, at: libraryComponentPlacement.origin,
                                            in: candidate, using: evaluator)
        }
        return candidate
    }

    private func placeComponent(_ sourceID: CADID, at origin: SIMD3<Double>, in candidate: PartEvaluation,
                                using evaluator: PartEvaluator) async throws -> PartEvaluation {
        guard let id = copiedComponentID(sourceID) else { throw Self.invalid("The copied library component is unavailable.") }
        var package = candidate.package
        let components = package.manifest.components
        guard let index = components.firstIndex(where: { $0.id == id }) else {
            throw Self.invalid("The copied library component is unavailable.")
        }
        let before = components[index].placement ?? .identity
        let delta = origin - before.translation
        guard delta != .zero else { return candidate }
        let placement = ComponentPlacement(translation: origin, rotation: before.rotation)
        try placement.validate()
        try package.manifest.relocateComponent(at: index, to: placement)
        let result = try await evaluator.evaluate(package, reusing: candidate)
        try Task.checkCancellation()
        guard result.active == candidate.active, result.states == candidate.states,
              result.assembly.diagnostics == candidate.assembly.diagnostics,
              result.assembly.fittedDiagnostics == candidate.assembly.fittedDiagnostics,
              result.assembly.screwDriveDiagnostics == candidate.assembly.screwDriveDiagnostics else {
            throw Self.invalid("Placing the library component changed its editable history or assembly relationships.")
        }

        let owners = package.manifest.componentOwnership
        let branch = package.manifest.componentHierarchy.branch(id)
        for (body, version) in candidate.active where branch.contains(owners.bodies[body]) {
            try Task.checkCancellation()
            let prior = candidate.resolvedPlacement(for: version)
            guard let original = candidate.assembledBody(version), let placed = result.assembledBody(version),
                  result.resolvedPlacement(for: version).matches(.init(rotation: prior.rotation, translation: prior.translation + delta)),
                  Self.sameTranslatedBody(original, placed, by: delta) else {
                throw Self.invalid("Placing the library component could not preserve every solid’s shape and relative position.")
            }
        }
        for (feature, sketch) in candidate.sketches where branch.contains(owners.features[feature]) {
            guard let placed = result.sketches[feature], Self.sameFrame(sketch.frame, placed.frame),
                  Self.sameFrame(sketch.supportFrame, placed.supportFrame) else {
                throw Self.invalid("Placing the library component changed a sketch's authored frame.")
            }
        }
        return result
    }

    private static func sameTranslatedBody(_ original: EvaluatedBody, _ placed: EvaluatedBody, by delta: SIMD3<Double>) -> Bool {
        let source = original.scene.properties, result = placed.scene.properties
        return source.solidCount == result.solidCount && original.rgba == placed.rgba
            && abs(source.volume - result.volume) <= max(1e-10, source.volume * 1e-9)
            && IndependentReference.near(source.minimum + delta, result.minimum)
            && IndependentReference.near(source.maximum + delta, result.maximum)
    }

    private func place(_ selected: [CADID], at origin: SIMD3<Double>, in candidate: PartEvaluation,
                       using evaluator: PartEvaluator) async throws -> PartEvaluation {
        try Task.checkCancellation()
        let bodies = try selected.map { id in
            guard let original = source.active[id], let copyID = bodyIDs[id],
                  let copied = candidate.active[copyID], let before = candidate.assembledBody(copied) else {
                throw Self.invalid("A library solid could not be found in its editable copy.")
            }
            let savedPose = source.resolvedPlacement(for: original)
            guard savedPose.matches(candidate.resolvedPlacement(for: copied)) else {
                throw Self.invalid("A copied library solid lost its saved reference frame.")
            }
            return (sourceID: id, before: before, pose: savedPose)
        }
        guard let anchor = bodies.first else { throw Self.invalid("Choose active library solids to place.") }
        let delta = origin - anchor.pose.translation
        guard delta != .zero else { return candidate }

        // Move the roots. Joint, screw-drive, and fitted children receive the
        // same world translation through their placement relationships.
        let followers = Set(joints.map(\.child.bodyID) + drives.map(\.nut.bodyID) + source.fitFollowLinks.map(\.child.bodyId))
        var package = candidate.package
        var expected = candidate.active
        var moves: [CADID] = []
        for member in bodies where !followers.contains(member.sourceID) {
            let pose = candidate.componentPlacement(for: member.before.version)
            let move = Feature(.transform(.init(translation: pose.inverse.rotation.act(delta))),
                               inputs: [.target(member.before.version)], name: "Place Library Part",
                               componentID: candidate.feature(id: member.before.version.featureId)?.componentID)
            package.manifest.features.append(move)
            expected[member.before.id] = BodyVersion(member.before.id, move.id)
            moves.append(move.id)
        }
        let result = try await evaluator.evaluate(package, reusing: candidate)
        try Task.checkCancellation()
        if let issue = moves.lazy.compactMap({ result.states[$0]?.message }).first { throw Self.invalid(issue) }
        guard !moves.isEmpty, moves.allSatisfy({ result.states[$0] == .valid }), result.active == expected,
              candidate.states.allSatisfy({ result.states[$0.key] == $0.value }),
              candidate.assembly.diagnostics == result.assembly.diagnostics,
              candidate.assembly.fittedDiagnostics == result.assembly.fittedDiagnostics,
              candidate.assembly.screwDriveDiagnostics == result.assembly.screwDriveDiagnostics else {
            throw Self.invalid("Placing the library part changed its reference frame or the existing model.")
        }
        for member in bodies {
            let before = member.before, pose = member.pose
            guard let version = result.active[before.id], let after = result.assembledBody(version),
                  result.resolvedPlacement(for: version).matches(.init(rotation: pose.rotation, translation: pose.translation + delta)) else {
                throw Self.invalid("Placing the library part changed a solid’s saved assembly position.")
            }
            guard Self.sameTranslatedBody(before, after, by: delta) else {
                throw Self.invalid("The native library placement changed a solid’s shape.")
            }
        }
        return result
    }

    private static func select(_ selection: Selection, from source: PartEvaluation) throws -> [Feature] {
        let manifest = source.package.manifest
        if case .component(let id) = selection { return try selectComponent(id, from: source) }
        if case .bodies(let bodies) = selection { return try selectBodies(bodies, from: source) }
        guard case .body(let body) = selection else { return manifest.features }
        guard let final = source.active[body], source.versions[final] != nil else {
            throw invalid("Choose an active solid from the source document.")
        }
        guard !manifest.assemblyJoints.contains(where: { $0.parent.bodyID == body || $0.child.bodyID == body }) else {
            throw invalid("The selected solid participates in an assembly joint. Insert the entire model to keep the relationship.")
        }
        guard !manifest.screwDrives.contains(where: { $0.shaft.bodyID == body || $0.nut.bodyID == body }) else {
            throw invalid("The selected solid participates in a screw drive. Insert the entire model to keep the relationship.")
        }
        let byID = Dictionary(uniqueKeysWithValues: manifest.features.map { ($0.id, $0) })
        var closure: Set<CADID> = [], pending = [final.featureId]
        while let id = pending.popLast() {
            try Task.checkCancellation()
            guard closure.insert(id).inserted else { continue }
            guard let feature = byID[id] else {
                throw invalid("Repair the selected solid’s missing feature before inserting it.")
            }
            let sharedOutputs = feature.outputs.contains { $0.bodyId != body }
            let sharedInputs = feature.inputs.contains { $0.bodyVersion.map { $0.bodyId != body } ?? false }
            guard !sharedInputs, !sharedOutputs || feature.isNativeImport else {
                throw invalid("‘\(feature.name)’ depends on other solids. Insert the entire model to keep that history.")
            }
            pending.append(contentsOf: feature.inputs.compactMap(\.producer))
        }
        return manifest.features.filter { closure.contains($0.id) }.map { feature in
            guard case .importSTEP(let name, let parts) = feature.parameters else { return feature }
            // Each occurrence in a STEP row has its own immutable solids and no
            // feature dependencies, so a single occurrence remains editable.
            var selected = feature
            selected.parameters = .importSTEP(name, parts.filter { $0.bodyId == body })
            selected.outputs = feature.outputs.filter { $0.bodyId == body }
            return selected
        }
    }

    private static func sourceOwner(for id: CADID, in manifest: PartManifest) -> CADID? {
        id == (manifest.components.first?.id ?? manifest.documentId) ? nil : id
    }

    private static func selectComponent(_ id: CADID, from source: PartEvaluation) throws -> [Feature] {
        let manifest = source.package.manifest
        let owner = sourceOwner(for: id, in: manifest), ownership = manifest.componentOwnership
        let branch = manifest.componentHierarchy.branch(owner)
        let selected = manifest.features.filter { branch.contains(ownership.features[$0.id]) }
        let selectedIDs = Set(selected.map(\.id))
        let featureIDs = Set(manifest.features.map(\.id)), bodyIDs = Set(manifest.bodies.map(\.id))
        let fullModelScope = source.active.isEmpty ? "Full Model" : "All Bodies"
        for feature in selected {
            try Task.checkCancellation()
            let hasOutsideInput = feature.inputs.contains { input in
                if let producer = input.producer, featureIDs.contains(producer), !selectedIDs.contains(producer) { return true }
                if let body = input.bodyVersion?.bodyId, bodyIDs.contains(body), !branch.contains(ownership.bodies[body]) { return true }
                return false
            }
            let hasOutsideConsumer = feature.outputs.contains { output in
                source.consumer(of: BodyVersion(output.bodyId, feature.id)).map { !selectedIDs.contains($0) } ?? false
            }
            if hasOutsideInput || hasOutsideConsumer {
                throw invalid("‘\(feature.name)’ shares history with another component. Choose \(fullModelScope) to keep those references.")
            }
        }
        return selected
    }

    private static func selectBodies(_ bodies: Set<CADID>, from source: PartEvaluation) throws -> [Feature] {
        let manifest = source.package.manifest, failures = source.upstreamFailures
        let active = bodies.compactMap { source.active[$0] }
        guard !bodies.isEmpty, active.count == bodies.count else {
            throw invalid("Choose active solids from the source document.")
        }
        guard active.allSatisfy({ source.versions[$0] != nil && failures[$0] == nil }) else {
            throw invalid("Repair the selected solids’ history before inserting them.")
        }

        let byID = Dictionary(uniqueKeysWithValues: manifest.features.map { ($0.id, $0) })
        let names = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0.name) })
        var closure: Set<CADID> = [], pending = active.map(\.featureId), requiredBodies = bodies
        while let id = pending.popLast() {
            try Task.checkCancellation()
            guard closure.insert(id).inserted else { continue }
            guard let feature = byID[id] else {
                throw invalid("Repair a missing feature in the selected solids before inserting them.")
            }
            let inputBodies = feature.inputs.compactMap { $0.bodyVersion?.bodyId }
            let related = feature.isNativeImport ? inputBodies : inputBodies + feature.outputs.map(\.bodyId)
            if let outside = related.first(where: { source.active[$0] != nil && !bodies.contains($0) }) {
                let name = names[outside] ?? "the other solid"
                throw invalid("‘\(feature.name)’ requires ‘\(name)’. Include it in the solids to insert.")
            }
            requiredBodies.formUnion(inputBodies)
            pending.append(contentsOf: feature.inputs.compactMap(\.producer))
        }

        var latest: [CADID: BodyVersion] = [:], selected: [Feature] = []
        for original in manifest.features where closure.contains(original.id) {
            var feature = original
            if case .importSTEP(let name, let parts) = original.parameters {
                // Independently embedded occurrences share a row but have separate history.
                feature.parameters = .importSTEP(name, parts.filter { requiredBodies.contains($0.bodyId) })
                feature.outputs = original.outputs.filter { requiredBodies.contains($0.bodyId) }
            }
            selected.append(feature)
            for output in feature.outputs {
                let version = BodyVersion(output.bodyId, feature.id)
                if source.versions[version] != nil { latest[output.bodyId] = version }
            }
        }
        for (body, version) in latest where !bodies.contains(body) {
            guard let consumer = source.consumer(of: version), closure.contains(consumer) else {
                let name = names[body] ?? "the other solid"
                throw invalid("The selected history leaves ‘\(name)’ active. Include the feature that consumes it or insert the entire model.")
            }
        }
        return selected
    }

    private static func selectAssembly(_ selection: Selection, bodies: Set<CADID>, from manifest: PartManifest) throws
        -> (joints: [AssemblyJoint], drives: [ScrewDrive]) {
        if selection == .all { return (manifest.assemblyJoints, manifest.screwDrives) }
        let componentSelection: Bool
        switch selection {
        case .component: componentSelection = true
        case .bodies: componentSelection = false
        default: return ([], [])
        }
        func includes(_ first: CADID, _ second: CADID, kind: String, name: String) throws -> Bool {
            let includesFirst = bodies.contains(first)
            guard includesFirst == bodies.contains(second) else {
                if componentSelection {
                    throw invalid("The \(kind) ‘\(name)’ connects to another component. Choose All Bodies to keep the relationship.")
                }
                throw invalid("Include both bodies of \(kind) ‘\(name)’ to keep its relationship.")
            }
            return includesFirst
        }
        let joints = try manifest.assemblyJoints.filter {
            try includes($0.parent.bodyID, $0.child.bodyID, kind: "joint", name: $0.name)
        }
        let drives = try manifest.screwDrives.filter {
            try includes($0.shaft.bodyID, $0.nut.bodyID, kind: "screw drive", name: $0.name)
        }
        return (joints, drives)
    }

    private static func identities(in manifest: PartManifest) -> Set<CADID> {
        var identities: Set<CADID> = [manifest.documentId]
        identities.formUnion(manifest.bodies.map(\.id))
        identities.formUnion(manifest.components.map(\.id))
        identities.formUnion(manifest.parameterIDsByName.values)
        identities.formUnion(manifest.configurations.map(\.id))
        identities.formUnion(manifest.savedCameraViews.map(\.id))
        identities.formUnion(manifest.photoReferences.map(\.id))
        identities.formUnion(manifest.photoMeasurements.map(\.id))
        identities.formUnion(manifest.shopDrawings.map(\.bodyID))
        identities.formUnion(manifest.explodedView?.groups.flatMap(\.bodyIDs) ?? [])
        for joint in manifest.assemblyJoints {
            identities.formUnion([joint.id, joint.parent.bodyID, joint.child.bodyID])
        }
        for drive in manifest.screwDrives {
            identities.formUnion([drive.id, drive.shaft.bodyID, drive.nut.bodyID, drive.shaft.featureID, drive.nut.featureID])
        }
        for feature in manifest.features {
            identities.insert(feature.id)
            if let family = feature.instanceFamily { identities.insert(family) }
            identities.formUnion(feature.inputs.compactMap(\.producer))
            identities.formUnion(feature.inputs.compactMap { $0.bodyVersion?.bodyId })
            if case .sketch(let sketch) = feature.parameters {
                identities.formUnion(sketch.entities.map(\.id))
                identities.formUnion(sketch.constraints.map(\.id))
                identities.formUnion(sketch.outlineOffsets.map(\.id))
                identities.formUnion(sketch.rectangularPatterns.map(\.id))
                identities.formUnion(sketch.circularPatterns.map(\.id))
                identities.formUnion(sketch.mirrorLinks.map(\.id))
                if sketch.hasLinkedCopies { identities.formUnion(sketch.draft.linkedCopyEntities) }
            }
        }
        return identities
    }

    private static func copyComponents(from source: PartManifest, to manifest: PartManifest, scope: Selection,
                                       features: [Feature], destination: CADID?, occupied: inout Set<CADID>) throws
        -> (records: [PartComponent], copies: [CADID?: CADID]) {
        var records = manifest.components
        if let destination, !records.contains(where: { $0.id == destination }) {
            throw invalid("Choose an existing component to receive the part.")
        }
        let root = source.components.first ?? PartComponent(id: source.documentId, name: PartComponent.rootName)
        let destinationPlacement = manifest.componentPlacement(destination)
        let owners = Set(features.map { source.normalizedComponentOwner($0.componentID) })
        var originals: [PartComponent]
        if case .component(let id) = scope {
            let branch = source.componentHierarchy.branch(id)
            originals = id == root.id ? [root] : source.components.filter { branch.contains($0.id) }
        } else {
            let stations = Set(features.compactMap { $0.instanceFamily == nil ? nil : $0.componentID })
            originals = source.components.dropFirst().filter {
                scope == .all || stations.contains($0.id) || (owners.contains($0.id) && ($0.placement ?? .identity) != destinationPlacement)
            }
            if owners.contains(nil), source.componentPlacement(nil) != destinationPlacement { originals.insert(root, at: 0) }
        }
        guard !originals.isEmpty else { return (records, [:]) }
        let rootSlot = records.isEmpty ? 1 : 0
        guard originals.count + records.count + rootSlot <= PartComponent.maximumCount else {
            throw invalid("Inserting this model would exceed the \(PartComponent.maximumCount)-component limit, including Root.")
        }
        let copies = try freshIDs(Set(originals.map(\.id)), occupied: &occupied)
        if records.isEmpty {
            let id = try freshIDs([manifest.documentId], occupied: &occupied)[manifest.documentId]!
            records.append(PartComponent(id: id, name: PartComponent.rootName))
        }
        var names = Set(records.map { PartComponent.nameKey($0.name) })
        for original in originals {
            var name = original.name, number = 2
            while !names.insert(PartComponent.nameKey(name)).inserted {
                let suffix = " \(number)"
                name = String(original.name.unicodeScalars.prefix(128 - suffix.unicodeScalars.count)) + suffix
                number += 1
            }
            records.append(PartComponent(id: copies[original.id]!, name: name, placement: original.placement,
                                         parentID: original.parentID.flatMap { copies[$0] } ?? manifest.normalizedComponentOwner(destination),
                                         mode: original.mode))
        }
        return (records, Dictionary(uniqueKeysWithValues: copies.map { ($0.key == root.id ? nil : $0.key, $0.value) }))
    }

    private static func freshIDs(_ ids: Set<CADID>, occupied: inout Set<CADID>) throws -> [CADID: CADID] {
        var generated: [CADID] = []
        generated.reserveCapacity(ids.count)
        for _ in ids {
            try Task.checkCancellation()
            guard let copy = (0..<16).lazy.map({ _ in CADID() }).first(where: { occupied.insert($0).inserted }) else {
                throw invalid("Could not allocate an independent model identity.")
            }
            generated.append(copy)
        }
        // Mixed-profile loft resolves station clocking by lexical feature ID.
        // Preserve the relative source order while allocating unrelated IDs.
        return Dictionary(uniqueKeysWithValues: zip(ids.sorted(), generated.sorted()))
    }

    /// Fresh IDs can change face names. Only transfer an exact kernel match
    /// or a verified planar boundary. Curved faces need the same area and centroid.
    private func copyFinishes(into manifest: inout PartManifest, evaluated: PartEvaluation,
                              using geometry: GeometryService) async throws {
        struct Face: Hashable {
            let source, destination: UUID
            let key: String
        }
        var matches = [Face: String?]()
        let records = source.package.manifest.bodies
        guard records.contains(where: { !$0.faceFinishes.isEmpty }) else { return }
        let indices = Dictionary(uniqueKeysWithValues: manifest.bodies.enumerated().map { ($1.id, $0) })
        for record in records where !record.faceFinishes.isEmpty {
            try Task.checkCancellation()
            guard let id = bodyIDs[record.id], let index = indices[id],
                  let version = source.active[record.id], let old = source.versions[version],
                  let new = evaluated.versions[mapped(version)] else { continue }
            var finishes = [String: BodyAppearancePreset]()
            for (key, finish) in record.faceFinishes {
                let face = Face(source: old.scene.mesh.id, destination: new.scene.mesh.id, key: key)
                let replacement: String?
                if let cached = matches[face] {
                    replacement = cached
                } else {
                    let mesh = old.scene.mesh
                    if let name = mesh.copiedFaceReference(key, in: new.scene.mesh) {
                        replacement = name
                    } else if mesh.planarFaceKeys.contains(where: { mesh.faceReferences[$0] == mesh.preferredFaceReference(key) }) {
                        replacement = try? await IndependentReference.matching(.face, key: mesh.preferredFaceReference(key),
                                                                               from: old.scene, to: new.scene, using: geometry)
                        try Task.checkCancellation()
                    } else {
                        let moved = try? await IndependentReference.matchingFinishes([key: finish], from: old.scene, to: new.scene, using: geometry)
                        try Task.checkCancellation()
                        replacement = moved?.keys.first
                    }
                    matches.updateValue(replacement, forKey: face)
                }
                guard let name = replacement else { continue }
                if let prior = finishes[name], prior != finish {
                    throw Self.invalid("Two different finishes map to one face on ‘\(record.name)’.")
                }
                finishes[name] = finish
            }
            manifest.bodies[index].faceFinishes = finishes
        }
    }

    private func copiedBodyRecords() -> [BodyRecord] {
        let selectedBodies = Set(features.flatMap { $0.outputs.map(\.bodyId) })
        var names = Set(destination.package.manifest.bodies.map(\.name))
        var groups = [String:String](), nextSuffix = [String:Int]()
        return source.package.manifest.bodies.compactMap { original in
            guard selectedBodies.contains(original.id), let id = bodyIDs[original.id] else { return nil }
            var name = original.name
            var copy = nextSuffix[original.name] ?? 2
            while !names.insert(name).inserted {
                let suffix = " \(copy)"
                name = String(original.name.unicodeScalars.prefix(128 - suffix.unicodeScalars.count)) + suffix
                copy += 1
            }
            nextSuffix[original.name] = copy
            return BodyRecord(id: id, name: name, visible: original.visible, appearance: original.appearance,
                              densityKgM3: original.densityKgM3, procurement: original.procurement?.copied(remapping: &groups))
        }
    }

    private func copy(_ original: Feature, into current: PartEvaluation, sketches: NativeInsertionSketches,
                      resources: NativeInsertionResources, using evaluator: PartEvaluator) async throws -> Feature {
        let id = featureIDs[original.id]!
        var parameters = try sketches.parameters(for: original)
        if case .importSTEP(let name, let parts) = parameters {
            parameters = .importSTEP(name, try parts.map { try resources.importedPart($0, newBodyID: bodyIDs[$0.bodyId]!) })
        } else if case .spatial(let spatial) = parameters {
            parameters = .spatial(try spatial.remappingSources {
                guard let source = featureIDs[$0] else { throw cannotReplay(original, "The source operation is missing.") }
                return source
            })
        }
        let expressions = try original.expressions.map { expression in
            FeatureExpression(field: try sketches.field(expression.field, of: original.id),
                              formula: try resources.formula(expression.formula))
        }
        var inputs: [FeatureInput] = []
        for input in original.inputs {
            inputs.append(try await copy(input, for: original, into: current, sketches: sketches, using: evaluator))
        }
        let pointCenters = sketches.pointPatternCenters(for: original)
        let outputs = original.outputs.map { output in
            FeatureOutput(bodyIDs[output.bodyId]!, output.disposition, remappedOutputKey(output.provenanceKey, pointCenters: pointCenters),
                          sweepCaps: output.sweepCaps)
        }
        let owner = source.package.manifest.normalizedComponentOwner(original.componentID)
        let componentID = copiedComponentIDs[owner] ?? destinationOwner
        var result = Feature(parameters, inputs: inputs, name: original.name, id: id,
                             enabled: original.enabled, outputs: outputs, expressions: expressions, componentID: componentID)
        result.instanceFamily = original.instanceFamily.flatMap { familyIDs[$0] }
        result.copyTangentEdgeBehavior(from: original)
        return result
    }

    private func copy(_ input: FeatureInput, for feature: Feature, into current: PartEvaluation,
                      sketches: NativeInsertionSketches, using evaluator: PartEvaluator) async throws -> FeatureInput {
        switch input {
        case .datum: return input
        case .profile(let id): return .profile(featureIDs[id]!)
        case .featureSource(let id):
            guard let source = featureIDs[id] else { throw cannotReplay(feature, "The source operation is missing.") }
            return .featureSource(source)
        case .pathNormal(let id, let curve, let endpoint):
            return .pathNormal(featureIDs[id]!, try sketches.entity(curve, in: id), endpoint)
        default: break
        }

        let old = input.bodyVersion!, new = mapped(old)
        if case .target = input { return .target(new) }
        if case .tool = input { return .tool(new) }
        let (kind, key) = input.reference!
        let match: String
        if let (body, replacement) = try await referenceBodies(old, and: new, for: feature, in: current, using: evaluator) {
            do {
                if case .thread = feature.parameters, kind == .face,
                   let rim = feature.inputs.compactMap(\.reference).first(where: { $0.0 == .edge })?.1 {
                    match = try await IndependentReference.matchingThreadWall(key, rim: rim, from: body.scene,
                                                                              to: replacement.scene, using: evaluator.geometry)
                } else {
                    match = try await IndependentReference.matching(kind, key: key, from: body.scene,
                                                                   to: replacement.scene, using: evaluator.geometry)
                }
            } catch is CancellationError { throw CancellationError() }
            catch { throw cannotReplay(feature, "A saved \(kind.rawValue) could not be matched uniquely to the copied solid.") }
        } else {
            guard current.versions[new] == nil else { throw cannotReplay(feature, "An unavailable reference became active.") }
            match = key
        }
        switch input {
        case .face: return .face(new, match)
        case .edge: return .edge(new, match)
        case .vertex: return .vertex(new, match)
        case .projectedEdge(_, _, let curve): return .projectedEdge(new, match, try sketches.entity(curve, in: feature.id))
        default: preconditionFailure("A subshape reference must contain a face, edge, vertex or projected edge.")
        }
    }

    private func referenceBodies(_ old: BodyVersion, and new: BodyVersion, for feature: Feature, in current: PartEvaluation,
                                 using evaluator: PartEvaluator) async throws -> (EvaluatedBody, EvaluatedBody)? {
        if let before = source.versions[old], let after = current.versions[new] { return (before, after) }
        guard source.versions[old] == nil, current.versions[new] == nil else {
            throw cannotReplay(feature, "An earlier solid changed availability.")
        }
        // A reference to a deleted producer remains unresolved under a fresh
        // feature ID. A saved reference to a dormant producer must still work
        // if it is later re-enabled, so verify it in the necessary ancestry.
        guard source.package.manifest.features.contains(where: { producer in
            producer.id == old.featureId && producer.outputs.contains { $0.bodyId == old.bodyId }
        }) else { return nil }
        let oldTrial = Self.enablingAncestors(of: old.featureId, in: source.package)
        let newTrial = Self.enablingAncestors(of: new.featureId, in: current.package)
        let before = try await evaluator.evaluate(oldTrial, reusing: source, includingAssembly: false)
        let after = try await evaluator.evaluate(newTrial, reusing: current, includingAssembly: false)
        guard let earlier = before.versions[old], let copied = after.versions[new],
              try await Self.sameSolid(earlier, copied, using: evaluator.geometry) else {
            throw cannotReplay(feature, "A saved reference to a dormant solid cannot be verified. Restore or repair its producer before inserting.")
        }
        return (earlier, copied)
    }

    private static func enablingAncestors(of producer: CADID, in package: PartPackage) -> PartPackage {
        var trial = package
        let indices = Dictionary(uniqueKeysWithValues: package.manifest.features.enumerated().map { ($0.element.id, $0.offset) })
        guard let last = indices[producer] else { return package }
        trial.manifest.features = Array(trial.manifest.features.prefix(last + 1))
        var pending = [producer], visited: Set<CADID> = []
        while let id = pending.popLast() {
            guard visited.insert(id).inserted, let index = indices[id], index <= last else { continue }
            trial.manifest.features[index].enabled = true
            pending.append(contentsOf: trial.manifest.features[index].inputs.compactMap(\.producer))
        }
        return trial
    }

    private func mapped(_ version: BodyVersion) -> BodyVersion {
        BodyVersion(bodyIDs[version.bodyId]!, featureIDs[version.featureId]!)
    }

    private func remappedOutputKey(_ key: String, pointCenters: [String: CADID]) -> String {
        let segments = key.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count > 1 else { return key }
        let identity = String(segments[1])
        let replacement: CADID?
        switch segments[0] {
        case "loft", "sweep", "fit", "sheet-metal", "spur-gear", "gear-rack", "spatial", "helical-coil", "socket-head-fastener", "lead-screw", "matching-nut":
            replacement = featureKeys[identity]
        case "target", "instance", "mirror", "split", "pattern": replacement = bodyKeys[identity]
        default: return key
        }
        guard let replacement else { return key }
        if segments.count == 4, segments[0] == "pattern", segments[2] == "point",
           let center = pointCenters[String(segments[3])] {
            return BodyPointPatternParameters.outputKey(source: replacement, center: center)
        }
        return ([String(segments[0]), replacement.description] + segments.dropFirst(2).map(String.init)).joined(separator: "/")
    }

    /// Profile output keys hash the outer sketch curve IDs. A replay with new
    /// IDs produces new hashes, so bind its keys to the reserved bodies by the
    /// replayed exact solid at each contour. Old inactive slots stay reserved.
    private func profileOutputs(of original: Feature, copiedAs copy: Feature, in base: PartPackage,
                                reusing previous: PartEvaluation, using evaluator: PartEvaluator) async throws -> [FeatureOutput] {
        var originalResult = source
        let dormant = source.states[original.id] != .valid
        if dormant {
            let oldTrial = Self.enablingAncestors(of: original.id, in: source.package)
            originalResult = try await evaluator.evaluate(oldTrial, reusing: source, includingAssembly: false)
        }
        guard originalResult.states[original.id] == .valid else { return copy.outputs }

        var trial = base, trialFeature = copy
        trialFeature.enabled = true
        trialFeature.outputs.removeAll { $0.disposition == .create }
        trial.manifest.features.append(trialFeature)
        if dormant { trial = Self.enablingAncestors(of: copy.id, in: trial) }
        let result = try await evaluator.evaluate(trial, reusing: previous, includingAssembly: false)
        guard let evaluated = result.package.manifest.features.last, result.states[copy.id] == .valid else {
            throw cannotReplay(original, result.states[copy.id]?.message ?? "The copied profiles did not produce editable solids.")
        }
        var unused = evaluated.outputs.filter { $0.disposition == .create }
        var replacements: [FeatureOutput] = []
        for (old, proposed) in zip(original.outputs, copy.outputs) {
            let version = BodyVersion(old.bodyId, original.id)
            guard old.disposition == .create, let body = originalResult.versions[version] else {
                replacements.append(proposed)
                continue
            }
            var matches: [Int] = []
            for index in unused.indices {
                let output = unused[index], newVersion = BodyVersion(output.bodyId, copy.id)
                if let candidate = result.versions[newVersion], try await Self.sameSolid(body, candidate, using: evaluator.geometry) {
                    matches.append(index)
                    if matches.count > 1 { break }
                }
            }
            guard matches.count == 1, let index = matches.first else {
                throw cannotReplay(original, "A profile solid could not be matched uniquely to its original contour.")
            }
            let output = unused.remove(at: index)
            replacements.append(FeatureOutput(proposed.bodyId, .create, output.provenanceKey, sweepCaps: output.sweepCaps))
        }
        // A suppressed row can have a newly added contour only visible in the
        // trial. Publish it normally if the row is later re-enabled.
        guard dormant || unused.isEmpty else {
            throw cannotReplay(original, "The copied profiles produced a different set of solids.")
        }
        return replacements
    }

    private func copyJoints(into current: PartEvaluation, using geometry: GeometryService) async throws -> [AssemblyJoint] {
        var copies: [AssemblyJoint] = []
        for joint in joints {
            try Task.checkCancellation()
            guard source.assembly.diagnostics[joint.id] == nil else {
                throw Self.invalid("Repair the source joint ‘\(joint.name)’ before inserting the assembly.")
            }
            let parent = try await copy(joint.parent, for: joint, into: current, using: geometry)
            let child = try await copy(joint.child, for: joint, into: current, using: geometry)
            copies.append(try AssemblyJoint(id: relationshipIDs[joint.id]!, name: joint.name, kind: joint.kind, parent: parent, child: child,
                                            position: joint.position, minimum: joint.minimum, maximum: joint.maximum,
                                            leadMMPerTurn: joint.leadMMPerTurn, axes: joint.axes, cam: joint.cam, spring: joint.spring))
        }
        return copies
    }

    private func copyScrewDrives() throws -> [ScrewDrive] {
        try drives.map { drive in
            try Task.checkCancellation()
            func mapped(_ endpoint: ScrewDrive.Endpoint) -> ScrewDrive.Endpoint? {
                guard let featureID = featureIDs[endpoint.featureID], let bodyID = bodyIDs[endpoint.bodyID] else { return nil }
                return .init(bodyID: bodyID, featureID: featureID)
            }
            guard source.assembly.screwDriveDiagnostics[drive.id] == nil, let id = relationshipIDs[drive.id],
                  let shaft = mapped(drive.shaft), let nut = mapped(drive.nut) else {
                throw Self.invalid("Repair the source screw drive ‘\(drive.name)’ before inserting the model.")
            }
            return try ScrewDrive(id: id, name: drive.name, shaft: shaft, nut: nut, angle: drive.angle)
        }
    }

    private func copy(_ anchor: AssemblyJoint.Anchor, for joint: AssemblyJoint, into current: PartEvaluation,
                      using geometry: GeometryService) async throws -> AssemblyJoint.Anchor {
        guard let version = source.active[anchor.bodyID], let old = source.versions[version],
              let new = current.versions[mapped(version)] else {
            throw Self.invalid("An anchor of assembly joint ‘\(joint.name)’ is unavailable.")
        }
        do {
            // Resolve the source exactly as the solver did. An older anchor without
            // an explicit edge can have a different orientation from a new joint.
            if joint.kind == .gearMesh {
                let mesh = new.scene.mesh
                guard let ordinal = mesh.planarFaceKeys.sorted().first(where: { mesh.faceReferences[$0]?.isProvenanceKey == true }),
                      let cap = mesh.faceReferences[ordinal] else { throw Self.invalid("The gear has no end face.") }
                return try AssemblyJoint.Anchor(bodyID: new.id, faceKey: cap)
            }
            let face = try await IndependentReference.matching(.face, key: anchor.faceKey, from: old.scene, to: new.scene, using: geometry)
            if joint.kind.usesPlanes { return try AssemblyJoint.Anchor(bodyID: new.id, faceKey: face) }
            let origin = try await anchor.frame(on: old, using: geometry)
            let edge = try await IndependentReference.matching(.edge, key: origin.clockingEdge, from: old.scene,
                                                               to: new.scene, using: geometry)
            if let rim = anchor.rim {
                return try AssemblyJoint.Anchor(bodyID: new.id, faceKey: face,
                    rim: .init(edgeKey: edge, inner: rim.inner, offsetMM: rim.offsetMM, phase: rim.phase))
            }
            return try AssemblyJoint.Anchor(bodyID: new.id, faceKey: face, clockingEdgeKey: edge)
        } catch is CancellationError { throw CancellationError() }
        catch { throw Self.invalid("Could not verify a face or clocking edge of assembly joint ‘\(joint.name)’.") }
    }

    private func verify(_ original: Feature, copiedAs copy: Feature, in current: PartEvaluation,
                        versions: [CADID: [BodyVersion]]?, sketches: NativeInsertionSketches, using geometry: GeometryService) async throws {
        guard let oldState = source.states[original.id], let newState = current.states[copy.id],
              oldState.title == newState.title else {
            throw cannotReplay(original, current.states[copy.id]?.message ?? "The copied feature changed evaluation state.")
        }
        guard oldState == .valid else { return }
        if let old = source.sketches[original.id] {
            guard let new = current.sketches[copy.id], Self.sameFrame(old.frame, new.frame),
                  Self.sameFrame(old.supportFrame, new.supportFrame),
                  old.solution.status == new.solution.status, old.solution.degreesOfFreedom == new.solution.degreesOfFreedom else {
                throw cannotReplay(original, "The copied sketch changed plane, position, or constraint status.")
            }
            let oldEntities = old.solution.sketch.entities
            let newEntities = Dictionary(uniqueKeysWithValues: new.solution.sketch.entities.map { ($0.id, $0) })
            guard oldEntities.count == newEntities.count else { throw cannotReplay(original, "The copied sketch changed its curve set.") }
            for entity in oldEntities {
                guard let other = newEntities[try sketches.entity(entity.id, in: original.id)],
                      entity.construction == other.construction, Self.sameCurve(entity.curve, other.curve) else {
                    throw cannotReplay(original, "A copied sketch curve changed its position or dimensions.")
                }
            }
        }
        let expected = Set(original.outputs.compactMap { output -> BodyVersion? in
            let version = BodyVersion(output.bodyId, original.id)
            return source.versions[version] == nil ? nil : mapped(version)
        })
        let actual = versions.map { Set($0[copy.id] ?? []) } ?? Set(current.versions.keys.filter { $0.featureId == copy.id })
        guard expected == actual else { throw cannotReplay(original, "The copied feature changed its produced body set.") }
        for output in original.outputs {
            let version = BodyVersion(output.bodyId, original.id)
            guard let old = source.versions[version], let new = current.versions[mapped(version)] else { continue }
            // Identity array members reuse the exact OCCT solids of an already
            // verified source pair. Check both links and the station pose.
            if original.instanceFamily != nil {
                guard source.componentPlacement(for: version).matches(current.componentPlacement(for: new.version)) else {
                    throw cannotReplay(original, "A repeated component changed position.")
                }
                if case .target(let seed)? = original.inputs.first,
                   let oldSeed = source.versions[seed], let newSeed = current.versions[mapped(seed)],
                   old.scene.solid === oldSeed.scene.solid, new.scene.solid === newSeed.scene.solid,
                   old.rgba == new.rgba { continue }
            }
            if try await !Self.sameSolid(old, new, compareBRep: threadedBodies.contains(output.bodyId), using: geometry) {
                throw cannotReplay(original, "A copied solid changed its shape or placement.")
            }
        }
    }

    private func verifyFinal(_ current: PartEvaluation, copiedJoints: [AssemblyJoint], copiedDrives: [ScrewDrive],
                             using geometry: GeometryService) async throws {
        let originals = Set(features.flatMap { $0.outputs.map(\.bodyId) })
        var expected = destination.active
        for id in originals {
            guard let version = source.active[id] else { continue }
            expected[bodyIDs[id]!] = mapped(version)
        }
        guard expected == current.active,
              current.package.manifest.features.prefix(destination.package.manifest.features.count).elementsEqual(destination.package.manifest.features),
              current.package.manifest.bodies.prefix(destination.package.manifest.bodies.count).elementsEqual(destination.package.manifest.bodies) else {
            throw Self.invalid("The insertion changed the document’s existing history or the active solid set.")
        }
        for (original, copy) in zip(joints, copiedJoints) {
            guard current.assembly.diagnostics[copy.id] == nil,
                  let before = source.assembly.placements[original.child.bodyID],
                  let after = current.assembly.placements[copy.child.bodyID],
                  IndependentReference.near(before.translation, after.translation),
                  1 - abs(simd_dot(before.rotation.vector, after.rotation.vector)) < 1e-10,
                  let state = source.active[original.child.bodyID],
                  let old = source.assembledBody(state), let new = current.assembledBody(mapped(state)),
                  try await Self.sameSolid(old, new, compareBRep: threadedBodies.contains(original.child.bodyID), using: geometry) else {
                throw Self.invalid("Could not preserve the saved pose of assembly joint ‘\(original.name)’.")
            }
        }
        for (original, copy) in zip(drives, copiedDrives) {
            for (oldEndpoint, newEndpoint) in [(original.shaft, copy.shaft), (original.nut, copy.nut)] {
                guard current.assembly.screwDriveDiagnostics[copy.id] == nil,
                      let before = source.assembly.placements[oldEndpoint.bodyID], let after = current.assembly.placements[newEndpoint.bodyID],
                      before.matches(after),
                      let state = source.active[oldEndpoint.bodyID], let old = source.assembly.bodies[oldEndpoint.bodyID],
                      let new = current.assembly.bodies[mapped(state).bodyId],
                      try await Self.sameSolid(old, new, compareBRep: true, using: geometry) else {
                    throw Self.invalid("Could not preserve both poses of screw drive ‘\(original.name)’.")
                }
            }
        }
        for link in source.fitFollowLinks where originals.contains(link.child.bodyId) {
            guard let state = source.active[link.child.bodyId] else { continue }
            guard let featureID = featureIDs[link.featureID], current.assembly.fittedDiagnostics[featureID] == nil,
                  let old = source.assembledBody(state), let new = current.assembledBody(mapped(state)),
                  try await Self.sameSolid(old, new, using: geometry) else {
                throw Self.invalid("Could not preserve the saved placement of a fitted part.")
            }
        }
        for (id, state) in destination.states where current.states[id] != state {
            throw Self.invalid("The insertion changed the state of an existing feature.")
        }
        guard destination.assembly.diagnostics.allSatisfy({ current.assembly.diagnostics[$0.key] == $0.value }),
              current.assembly.diagnostics.count == destination.assembly.diagnostics.count,
              current.assembly.fittedDiagnostics == destination.assembly.fittedDiagnostics,
              current.assembly.screwDriveDiagnostics == destination.assembly.screwDriveDiagnostics else {
            throw Self.invalid("The insertion changed existing assembly placement diagnostics.")
        }
    }

    private static func sameFrame(_ first: SketchFrame, _ second: SketchFrame) -> Bool {
        IndependentReference.near(first.origin, second.origin) &&
        IndependentReference.near(first.xDirection, second.xDirection) &&
        IndependentReference.near(first.yDirection, second.yDirection)
    }

    private static func sameCurve(_ first: Curve, _ second: Curve) -> Bool {
        let point: (Point2, Point2) -> Bool = { simd_distance($0, $1) <= SketchSolver.linearTolerance }
        switch (first, second) {
        case (.point(let a), .point(let b)):
            return point(a, b)
        case (.line(let a, let b), .line(let c, let d)):
            return point(a, c) && point(b, d)
        case (.circle(let a, let r), .circle(let b, let s)):
            return point(a, b) && abs(r - s) <= SketchSolver.linearTolerance
        case (.arc(let a, let r, let start, let sweep), .arc(let b, let s, let otherStart, let otherSweep)):
            return point(a, b) && abs(r - s) <= SketchSolver.linearTolerance &&
                abs((start - otherStart).remainder(dividingBy: 2 * .pi)) <= SketchSolver.angularTolerance &&
                abs(sweep - otherSweep) <= SketchSolver.angularTolerance
        case (.spline(let a, let b, let c, let d), .spline(let e, let f, let g, let h)):
            return point(a, e) && point(b, f) && point(c, g) && point(d, h)
        default: return false
        }
    }

    private static func sameSolid(_ first: EvaluatedBody, _ second: EvaluatedBody, compareBRep: Bool = false,
                                  using geometry: GeometryService) async throws -> Bool {
        let a = first.scene.properties, b = second.scene.properties
        let tolerance = max(1e-10, a.volume * 1e-9)
        if a.solidCount == 0, b.solidCount == 0 {
            // A surface sheet has no volume to compare. Check every face in its place.
            let faces = Set(first.scene.mesh.faceKeys)
            guard first.rgba == second.rgba, !faces.isEmpty, faces == Set(second.scene.mesh.faceKeys),
                  IndependentReference.near(a.minimum, b.minimum), IndependentReference.near(a.maximum, b.maximum) else { return false }
            for ordinal in faces.sorted() {
                try Task.checkCancellation()
                let old = try await geometry.measure(first.scene.solid, key: "", kind: .area, meshOrdinal: ordinal)
                let new = try await geometry.measure(second.scene.solid, key: "", kind: .area, meshOrdinal: ordinal)
                guard IndependentReference.sameFace(old, new) else { return false }
            }
            return true
        }
        guard a.solidCount == 1, b.solidCount == 1, first.rgba == second.rgba,
              abs(a.volume - b.volume) <= tolerance,
              IndependentReference.near(a.minimum, b.minimum), IndependentReference.near(a.maximum, b.maximum) else { return false }
        if first.scene.solid === second.scene.solid { return true }
        // This omits display tessellation and feature tags. An identical native
        // B-rep also avoids intersecting coincident helical surfaces.
        if compareBRep, try await geometry.encodeBRep(first.scene.solid) == geometry.encodeBRep(second.scene.solid) { return true }
        let common = try await geometry.overlapVolume(between: first.scene.solid, and: second.scene.solid)
        return abs(common - a.volume) <= tolerance
    }

    private static func invalid(_ message: String) -> SketchError { .invalid(message) }

    private func cannotReplay(_ feature: Feature, _ detail: String) -> SketchError {
        Self.invalid("Cannot insert the source feature ‘\(feature.name)’. \(detail)")
    }
}

private extension Feature {
    var buildsThreadedGeometry: Bool {
        switch parameters { case .thread, .leadScrew, .matchingNut: true; default: false }
    }

    var isNativeImport: Bool {
        if case .importSTEP = parameters { return true }
        return false
    }

    var hasProfileBodyOutputs: Bool {
        let makesProfileBodies: Bool
        switch parameters {
        case .extrude(let parameters): makesProfileBodies = parameters.mode == .newBody
        case .revolve(let parameters): makesProfileBodies = parameters.mode == .newBody
        default: makesProfileBodies = false
        }
        return makesProfileBodies && outputs.contains { $0.disposition == .create }
    }
}
