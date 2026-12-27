import Foundation
import MacCadSketch
import simd

public struct ComponentAlignmentReference: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable { case face, edge, point }
    public let version: BodyVersion; public let key: String; public let kind: Kind
    public init(version: BodyVersion, key: String, kind: Kind) { self.version = version; self.key = key; self.kind = kind }
}

@MainActor
public final class PartHistory {
    public struct DownstreamProblem: Identifiable, Sendable {
        public let id: CADID, name: String, state: FeatureState; fileprivate let reviewDetail: String?
        public var isFailure: Bool { state.message != nil }
        public var message: String { state.message ?? reviewDetail ?? "Depends on the selected feature." }
    }

    public struct Candidate: Sendable {
        fileprivate let generation: UUID; public let result: PartEvaluation
        public let downstreamProblems: [DownstreamProblem]
        /// The existing consumer redirected to the newly inserted body version.
        public let insertionContinuation: CADID?; public fileprivate(set) var bodyGroupMoveCount = 0
        /// Bind restored PMI before accepting the geometry. Import, undo and
        /// redo then use one revision and one evaluated set of references.
        public func attachingImportedDefinitions(_ definitions: [ManufacturingDefinition]) throws -> Self {
            var evaluation = result
            try evaluation.setDefinitions(result.package.manifest.manufacturingDefinitions + definitions)
            return .init(generation: generation, result: evaluation, downstreamProblems: downstreamProblems,
                         insertionContinuation: insertionContinuation, bodyGroupMoveCount: bodyGroupMoveCount)
        }

        fileprivate static func clean(_ generation: UUID, _ result: PartEvaluation) -> Self {
            .init(generation: generation, result: result, downstreamProblems: [], insertionContinuation: nil)
        }
    }

    public let sessionId = CADID()
    public private(set) var current: PartEvaluation
    private var past: [PartEvaluation] = [], future: [PartEvaluation] = []
    public var previousEvaluation: PartEvaluation? { past.last }

    /// Inspect without moving the Undo cursor or retaining a second history.
    public var availableRevisions: [UInt64] {
        (past.map { $0.package.manifest.revision } + future.map { $0.package.manifest.revision } +
            [current.package.manifest.revision]).sorted(by: >)
    }

    public func evaluation(atRevision revision: UInt64) -> PartEvaluation? {
        if current.package.manifest.revision == revision { return current }
        return past.last { $0.package.manifest.revision == revision }
            ?? future.last { $0.package.manifest.revision == revision }
    }
    private let evaluator: PartEvaluator; private let retainsUndoHistory: Bool
    private var generation = UUID(); private var configurationComparisonRequest: UUID?

    public init(evaluator: PartEvaluator) {
        self.evaluator = evaluator; retainsUndoHistory = true
        current = PartEvaluation(package: PartPackage(manifest: PartManifest(occt: evaluator.geometry.version)))
    }

    private init(evaluator: PartEvaluator, planSource: PartEvaluation) {
        self.evaluator = evaluator; current = planSource; retainsUndoHistory = false
    }

    /// Evaluates a sequence against an isolated history and returns one candidate for this history.
    public func prepareModelingPlan<Result>(_ execute: (PartHistory) async throws -> Result) async throws -> (Candidate, Result) {
        let base = current, evaluating = generation
        guard base.package.manifest.revision < UInt64.max else {
            throw SketchError.invalid("The document revision limit has been reached.")
        }
        let working = PartHistory(evaluator: evaluator, planSource: base)
        let value = try await execute(working)
        try checkGeneration(evaluating, message: "The model changed during the modeling plan.")
        let result = working.current
        guard result.package.manifest != base.package.manifest || result.package.geometry != base.package.geometry else {
            throw SketchError.invalid("The plan made no document changes.")
        }
        return (.clean(evaluating, result), value)
    }

    /// Checks each intermediate result before a later plan step can overwrite it.
    public func acceptModelingPlanStep(_ candidate: Candidate) throws {
        guard !retainsUndoHistory else { throw SketchError.invalid("A plan step requires a private history.") }
        let result = candidate.result
        for feature in result.package.manifest.features where feature.enabled {
            guard result.states[feature.id] == .valid else {
                let reason = result.states[feature.id]?.message ?? "Its native rebuild did not finish."
                throw SketchError.invalid("\(feature.name): \(reason)")
            }
        }
        if let problem = candidate.downstreamProblems.first(where: \.isFailure) {
            throw SketchError.invalid("\(problem.name): \(problem.message)")
        }
        for version in result.active.values {
            guard let body = result.assembledBody(version) else {
                throw SketchError.invalid("An active body is unavailable after rebuilding the plan.")
            }
            let properties = body.scene.properties
            guard properties.solidCount == 1, properties.volume.isFinite, properties.volume > 0,
                  (0..<3).allSatisfy({ properties.minimum[$0].isFinite && properties.maximum[$0].isFinite }) else {
                throw SketchError.invalid("A modeled body did not rebuild as one solid with finite bounds and positive volume.")
            }
        }
        try commit(candidate)
    }

    public var canUndo: Bool { !past.isEmpty && current.package.manifest.revision < UInt64.max }
    public var canRedo: Bool { !future.isEmpty && current.package.manifest.revision < UInt64.max }

    /// Draws the same saved face from the current model or the nearest two Undo entries.
    /// The returned frame is in the source component’s authoring coordinates.
    public func referenceRepairFaceFrame(for featureID: CADID, input: FeatureInput) async throws -> SketchFrame? {
        guard case .face(let version, let key) = input, key.isProvenanceKey else { return nil }
        let request = generation
        try Task.checkCancellation()
        for body in referenceRepairBodies(for: featureID, input: input, version: version) {
            let reference = body.scene.mesh.preferredFaceReference(key)
            let frame: SketchFrame
            do { frame = try await evaluator.geometry.frame(of: reference, on: body.scene.solid) }
            catch is CancellationError { throw CancellationError() }
            catch {
                try Task.checkCancellation()
                guard generation == request else { return nil }
                continue
            }
            try Task.checkCancellation()
            guard generation == request else { return nil }

            let center: SIMD3<Double>
            do { center = try await evaluator.geometry.planarFaceCentroid(of: reference, on: body.scene.solid).centroid }
            catch is CancellationError { throw CancellationError() }
            catch { center = frame.origin }
            try Task.checkCancellation()
            guard generation == request else { return nil }
            let origin = center.x.isFinite && center.y.isFinite && center.z.isFinite ? center : frame.origin
            return SketchFrame(origin: origin, xDirection: frame.xDirection, yDirection: frame.yDirection)
        }
        return nil
    }

    /// Returns native samples of the exact saved edge in its source component’s authoring coordinates.
    public func referenceRepairEdgePath(for featureID: CADID, input: FeatureInput) -> [SIMD3<Double>]? {
        guard case .edge(let version, let key) = input, key.isProvenanceKey else { return nil }
        for body in referenceRepairBodies(for: featureID, input: input, version: version) {
            let mesh = body.scene.mesh, reference = mesh.preferredEdgeReference(key)
            let matches = mesh.edges.filter { mesh.edgeReferences[$0.key] == reference }
            guard matches.count == 1, let edge = matches.first, edge.points.count >= 2,
                  edge.points.lowerBound >= 0, edge.points.upperBound <= mesh.edgePoints.count else { continue }
            let path = mesh.edgePoints[edge.points].map(mesh.worldPoint)
            guard let first = path.first,
                  path.allSatisfy({ $0.x.isFinite && $0.y.isFinite && $0.z.isFinite }),
                  path.dropFirst().contains(where: { $0 != first }) else { continue }
            return path
        }
        return nil
    }

    private func referenceRepairBodies(for featureID: CADID, input: FeatureInput, version: BodyVersion) -> [EvaluatedBody] {
        func hasInput(_ snapshot: PartEvaluation) -> Bool {
            snapshot.feature(id: featureID)?.inputs.contains(input) == true
        }
        guard hasInput(current) else { return [] }
        var tried: Set<ObjectIdentifier> = []
        return ([current] + past.suffix(2).reversed()).compactMap { snapshot in
            guard hasInput(snapshot), snapshot.states[version.featureId] == .valid,
                  let body = snapshot.versions[version], tried.insert(ObjectIdentifier(body.scene.solid)).inserted else { return nil }
            return body
        }
    }

    public func prepare(_ package: PartPackage, editing: CADID? = nil,
                        deletingOrSuppressing: CADID? = nil) async throws -> Candidate {
        try await prepare(package, editing: editing, deletingOrSuppressing: deletingOrSuppressing, review: .edit)
    }

    public func prepareCreateComponent(name: String) async throws -> (Candidate, CADID) {
        var manifest = current.package.manifest
        let componentID = try Self.appendComponent(named: name, to: &manifest)
        return (try prepareComponentMetadata(manifest), componentID)
    }

    /// Prepare the component and its first editable sketch as one undoable change.
    public func prepareNamedPartSketch(name: String, support: FeatureInput) async throws
        -> (candidate: Candidate, componentID: CADID, sketchID: CADID) {
        let before = current, preparing = generation
        var package = before.package
        let componentID = try Self.appendComponent(named: name, to: &package.manifest)
        let frame: SketchFrame, usesPlacedFaceSupport: Bool
        switch support {
        case .datum(let datum):
            frame = SketchFrame(datum)
            usesPlacedFaceSupport = false
        case .face(let version, let key):
            guard key.isProvenanceKey, before.active[version.bodyId] == version, before.states[version.featureId] == .valid,
                  let body = before.versions[version], body.scene.mesh.planarFaceKeys.contains(where: { body.scene.mesh.faceReferences[$0] == key }) else {
                throw SketchError.invalid("Choose a current planar face with a persistent reference.")
            }
            guard before.assembly.placements[version.bodyId]?.isIdentity != false else {
                throw SketchError.invalid("Choose a support at its authored position or use a datum plane.")
            }
            frame = try await evaluator.geometry.frame(of: key, on: body.scene.solid)
            usesPlacedFaceSupport = true
        default:
            throw SketchError.invalid("Start the part on a datum plane or a current planar face.")
        }
        try checkGeneration(preparing, message: "The document changed. Start the named part again.")
        let parameters = SketchParameters(frame: frame, draft: SketchDraft(), usesPlacedFaceSupport: usesPlacedFaceSupport)
        let sketch = Feature(.sketch(parameters), inputs: [support], name: "Sketch 1", componentID: componentID)
        package.manifest.features.append(sketch)
        try Self.checkSaveSize(package.manifest, overLimit: "The named part would exceed the 32 MiB native manifest limit.")
        let candidate = try await prepare(package, editing: sketch.id)
        try checkGeneration(preparing, message: "The document changed. Start the named part again.")
        let result = candidate.result
        guard result.states[sketch.id] == .valid, result.sketches[sketch.id]?.solution.sketch.entities.isEmpty == true,
              result.package.manifest.componentOwner(ofFeature: sketch.id) == componentID,
              candidate.downstreamProblems.isEmpty, result.active == before.active,
              before.states.allSatisfy({ result.states[$0.key] == $0.value }),
              before.active.values.allSatisfy({ result.versions[$0]?.scene.solid === before.versions[$0]?.scene.solid }),
              result.assembly.diagnostics == before.assembly.diagnostics,
              result.assembly.fittedDiagnostics == before.assembly.fittedDiagnostics,
              result.assembly.screwDriveDiagnostics == before.assembly.screwDriveDiagnostics else {
            throw SketchError.invalid("The named part could not start without changing the existing model.")
        }
        return (candidate, componentID, sketch.id)
    }

    private static func appendComponent(named name: String, to manifest: inout PartManifest) throws -> CADID {
        if manifest.components.isEmpty { manifest.components = [PartComponent(name: PartComponent.rootName)] }
        guard manifest.components.count < PartComponent.maximumCount else {
            throw SketchError.invalid("A document can store up to \(PartComponent.maximumCount) components, including Root.")
        }
        let component = PartComponent(name: try PartComponent.validatedName(name))
        manifest.components.append(component)
        return component.id
    }

    public func prepareRenameComponent(_ id: CADID?, name: String) async throws -> Candidate {
        var manifest = current.package.manifest
        if manifest.components.isEmpty, id == nil { manifest.components = [PartComponent(name: PartComponent.rootName)] }
        guard let index = id.map({ value in manifest.components.firstIndex(where: { $0.id == value }) }) ?? manifest.components.indices.first else {
            throw SketchError.invalid("Choose an existing component to rename.")
        }
        manifest.components[index].name = try PartComponent.validatedName(name)
        return try prepareComponentMetadata(manifest)
    }

    private func prepareComponentMetadata(_ manifest: PartManifest) throws -> Candidate {
        try manifest.validate()
        try Self.checkSaveSize(manifest, overLimit: "The components would exceed the 32 MiB native manifest limit.")
        var result = current; result.setComponents(manifest.components)
        return .clean(generation, result)
    }

    public func prepareComponentHierarchy(_ id: CADID, parentID: CADID?, mode: PartComponent.Mode) async throws -> Candidate {
        var package = current.package
        guard let index = package.manifest.components.firstIndex(where: { $0.id == id }), index != 0 else {
            throw SketchError.invalid("Choose a named component other than Root.")
        }
        let original = package.manifest.components[index]
        let parent = package.manifest.normalizedComponentOwner(parentID)
        guard original.parentID != parent || (original.mode ?? .flexible) != mode else {
            throw SketchError.invalid("Choose a different parent or assembly mode.")
        }
        package.manifest.components[index].parentID = parent
        package.manifest.components[index].mode = mode == .flexible ? nil : mode
        try Self.checkSaveSize(package.manifest, overLimit: "The hierarchy would exceed the 32 MiB native manifest limit.")
        return try await prepareAssemblyChange(package)
    }

    public func componentPlacementIssue(_ id: CADID?) -> String? {
        let manifest = current.package.manifest
        if let id, !manifest.components.contains(where: { $0.id == id }) { return "Choose an existing component." }
        let owner = manifest.normalizedComponentOwner(id), ownership = manifest.componentOwnership.bodies
        let tree = manifest.componentHierarchy
        if let locked = tree.ordered.first(where: { $0.component.id == owner })?.rigidAncestor {
            return "Move \(tree.records[locked]?.name ?? "the rigid assembly") or switch it to Flexible first."
        }
        let branch = tree.branch(owner)
        let bodies = Set(current.active.keys.filter { branch.contains(ownership[$0]) })
        guard !bodies.isEmpty else { return "Create a solid in this component before placing it." }
        let driven = manifest.assemblyJoints.filter { !bodies.contains($0.parent.bodyID) }.map(\.child.bodyID)
            + manifest.screwDrives.filter { !bodies.contains($0.shaft.bodyID) }.map(\.nut.bodyID)
            + current.fitFollowLinks.filter { !bodies.contains($0.source.bodyId) }.map(\.child.bodyId)
        if !bodies.isDisjoint(with: driven) {
            return "Detach or edit the component’s assembly relationship to move its driven bodies."
        }
        return nil
    }

    public func prepareComponentPlacement(_ id: CADID?, placement: ComponentPlacement) async throws -> Candidate {
        try placement.validate()
        if let issue = componentPlacementIssue(id) { throw SketchError.invalid(issue) }
        let before = current
        var package = before.package
        guard placement != package.manifest.componentPlacement(id) else {
            throw SketchError.invalid("Enter a new component position or rotation.")
        }
        if package.manifest.components.isEmpty { package.manifest.components = [PartComponent(name: PartComponent.rootName)] }
        let index = id.flatMap { id in package.manifest.components.firstIndex { $0.id == id } } ?? 0
        try package.manifest.relocateComponent(at: index, to: placement)
        try Self.checkSaveSize(package.manifest, overLimit: "The component placement would exceed the 32 MiB native manifest limit.")
        let candidate = try await prepareAssemblyChange(package)
        let result = candidate.result
        for feature in before.package.manifest.features where before.states[feature.id] == .valid {
            guard result.states[feature.id] == .valid else {
                let reason = result.states[feature.id]?.message ?? "The feature is unavailable at the new placement."
                throw SketchError.invalid("\(feature.name) — \(reason)")
            }
        }
        guard result.active == before.active else {
            throw SketchError.invalid("The new component placement changes which solids are available.")
        }
        return candidate
    }

    /// Prepares one exact static placement. The selected references are only used to construct and verify the pose.
    public func prepareComponentAlignment(_ id: CADID?, moving: ComponentAlignmentReference,
                                          fixed: ComponentAlignmentReference, from base: ComponentPlacement,
                                          gap: Double, flip: Bool) async throws -> (candidate: Candidate, placement: ComponentPlacement) {
        try base.validate()
        if let issue = componentPlacementIssue(id) { throw SketchError.invalid(issue) }
        guard moving.kind == fixed.kind else { throw SketchError.invalid("Choose matching types of geometry to align.") }
        guard gap.isFinite, moving.kind == .face ? ComponentPlacement.translationRange.contains(gap) : gap == 0 else {
            throw SketchError.invalid("Face clearance must be from −100,000 to 100,000 mm. Edges and points have no clearance.")
        }
        let before = current, preparing = generation
        let manifest = before.package.manifest
        let owner = manifest.normalizedComponentOwner(id), owners = manifest.componentOwnership.bodies
        let group = manifest.componentHierarchy.branch(owner)
        guard group.contains(owners[moving.version.bodyId]), !group.contains(owners[fixed.version.bodyId]) else {
            throw SketchError.invalid("Choose moving geometry on this component and destination geometry on another component.")
        }
        let geometry = evaluator.geometry
        let movingWorld = try await alignmentGeometry(moving, role: "moving", in: before, using: geometry)
        let fixedWorld = try await alignmentGeometry(fixed, role: "destination", in: before, using: geometry)
        try checkGeneration(preparing, message: "The document changed. Choose both alignment references again.")

        let movingLocal = try movingWorld.placed(by: manifest.componentPlacement(owner).rigidPose.inverse)
        let placement = try alignmentPlacement(from: base, moving: movingLocal, fixed: fixedWorld,
                                               kind: moving.kind, gap: gap, flip: flip)
        let candidate = try await prepareComponentPlacement(id, placement: placement)
        let verifiedMoving = try await alignmentGeometry(moving, role: "moving", in: candidate.result, using: geometry)
        let verifiedFixed = try await alignmentGeometry(fixed, role: "destination", in: candidate.result, using: geometry)
        try checkGeneration(preparing, message: "The document changed. Choose both alignment references again.")
        guard verifiedMoving.matches(verifiedFixed, kind: moving.kind, gap: gap, flip: flip) else {
            throw SketchError.invalid("The selected geometry changed during the rebuild and could not keep the alignment.")
        }
        return (candidate, placement)
    }

    private func alignmentGeometry(_ reference: ComponentAlignmentReference, role: String, in part: PartEvaluation,
                                   using geometry: GeometryService) async throws -> ComponentAlignmentGeometry {
        guard reference.key.isProvenanceKey, part.active[reference.version.bodyId] == reference.version,
              part.states[reference.version.featureId] == .valid, let body = part.assembledBody(reference.version) else {
            throw SketchError.invalid("Choose current, persistent \(role) geometry to align.")
        }
        do {
            switch reference.kind {
            case .face:
                let plane = try await geometry.plane(ofFace: reference.key, on: body.scene.solid)
                return try .init(point: plane.origin, direction: plane.normal)
            case .edge:
                let edge = try await geometry.lineEndpoints(ofEdge: reference.key, on: body.scene.solid)
                return try .init(point: edge.start + (edge.end - edge.start) / 2, direction: edge.end - edge.start)
            case .point:
                let (_, point) = try await geometry.measure(body.scene.solid, key: reference.key, kind: .vertex)
                return try .init(point: point)
            }
        } catch is CancellationError { throw CancellationError() }
        catch { throw SketchError.invalid("Replace the \(role) alignment reference. \(error.localizedDescription)") }
    }

    private func alignmentPlacement(from base: ComponentPlacement, moving: ComponentAlignmentGeometry,
                                    fixed: ComponentAlignmentGeometry, kind: ComponentAlignmentReference.Kind,
                                    gap: Double, flip: Bool) throws -> ComponentPlacement {
        let pose = base.rigidPose
        let rotation: simd_quatd
        if let movingDirection = moving.direction, let fixedDirection = fixed.direction {
            let from = pose.rotation.act(movingDirection)
            let to = (kind == .face ? !flip : flip) ? -fixedDirection : fixedDirection
            let delta = ComponentAlignmentGeometry.shortestRotation(from: from, to: to)
            rotation = delta.imag == .zero ? pose.rotation : simd_normalize(delta * pose.rotation)
        } else {
            rotation = pose.rotation
        }

        let rotatedPoint = rotation.act(moving.point)
        let translation: SIMD3<Double>
        if kind == .face, let normal = fixed.direction {
            let separation = simd_dot(rotatedPoint + pose.translation - fixed.point, normal)
            translation = pose.translation + (gap - separation) * normal
        } else {
            translation = fixed.point - rotatedPoint
        }
        let aligned = AssemblyRigidPose(rotation: rotation, translation: translation)
        let unchangedRotation = rotation.vector == pose.rotation.vector
        let placement = ComponentPlacement(translation: translation, rotation: unchangedRotation ? base.rotation : aligned.editableTransform.rotation)
        try placement.validate()
        guard aligned.matches(placement.rigidPose) else { throw SketchError.invalid("This alignment could not be expressed as an exact component pose.") }
        return placement
    }

    /// Authors separate editable Move features while verifying and committing their common pose atomically.
    public func prepareBodyGroupMove(_ targets: [BodyVersion], transform: RigidTransform) async throws -> Candidate {
        let before = current
        let selected = Set(targets.map(\.bodyId))
        guard targets.count >= 2, selected.count == targets.count else {
            throw SketchError.invalid("Choose at least two distinct bodies to move.")
        }
        guard transform.faceAlignment == nil, transform.pivot != .bodyCentroid else {
            throw SketchError.invalid("Use world axes and one shared pivot for all selected bodies.")
        }
        try transform.validatePivot()
        guard (0..<3).allSatisfy({
            (-2 * Double.pi...2 * Double.pi).contains(transform.rotation[$0])
                && RigidTransform.pivotRange.contains(transform.translation[$0])
        }) else {
            throw SketchError.invalid("Enter rotations within ±360° and translations within ±100,000 mm.")
        }
        let radians = transform.rotation
        let rotation = simd_quatd(angle: radians.z, axis: SIMD3(0, 0, 1))
            * simd_quatd(angle: radians.y, axis: SIMD3(0, 1, 0))
            * simd_quatd(angle: radians.x, axis: SIMD3(1, 0, 0))
        let pivot: SIMD3<Double>
        if case .custom(let point) = transform.pivot { pivot = point } else { pivot = .zero }
        let pose = AssemblyRigidPose(rotation: rotation, translation: pivot - rotation.act(pivot) + transform.translation)
        guard !pose.matches(.identity) else { throw SketchError.invalid("Enter a move that changes the bodies’ placement.") }

        let restricted = before.bodyGroupMoveRestrictedIDs
        var package = before.package
        var expected = before.active
        var steps: [(source: BodyVersion, result: BodyVersion, localPose: AssemblyRigidPose)] = []
        for target in targets {
            guard before.active[target.bodyId] == target, before.versions[target] != nil else {
                throw SketchError.invalid("A selected body changed. Choose its current version.")
            }
            guard !restricted.contains(target.bodyId) else {
                throw SketchError.invalid("A selected body is driven by or supports an assembly placement. Edit its placement relationship.")
            }
            let component = before.componentPlacement(for: target)
            let local = Self.componentLocalPose(pose, component: component)
            var editable = transform
            if !component.isIdentity {
                editable = local.editableTransform
                // Preserve the shared pivot for later angle edits. Very distant
                // pivots may only be representable as a combined local offset.
                let point = component.inverse.point(pivot)
                let delta = component.inverse.rotation.act(transform.translation)
                if (transform.pivot != nil || rotation.imag != .zero),
                   (0..<3).allSatisfy({ RigidTransform.pivotRange.contains(point[$0]) && RigidTransform.pivotRange.contains(delta[$0]) }) {
                    editable.pivot = .custom(point)
                    editable.translation = delta
                }
            }
            let move = Feature(.transform(editable), inputs: [.target(target)], name: "Move Body with Group",
                               componentID: before.feature(id: target.featureId)?.componentID)
            let result = BodyVersion(target.bodyId, move.id)
            package.manifest.features.append(move)
            expected[target.bodyId] = result
            steps.append((target, result, local))
        }
        var candidate = try await prepare(package)
        try Task.checkCancellation()
        guard candidate.generation == generation else {
            throw SketchError.invalid("The document changed during the group move preview.")
        }
        let after = candidate.result
        for step in steps {
            if let failure = after.geometryFailures[step.result.featureId] { throw failure }
            if let message = after.states[step.result.featureId]?.message { throw SketchError.invalid(message) }
        }
        guard after.active == expected, candidate.downstreamProblems.isEmpty,
              before.states.allSatisfy({ after.states[$0.key] == $0.value }),
              before.assembly.diagnostics == after.assembly.diagnostics,
              before.assembly.screwDriveDiagnostics == after.assembly.screwDriveDiagnostics,
              before.assembly.fittedDiagnostics == after.assembly.fittedDiagnostics else {
            throw SketchError.invalid("The group move could not preserve all existing solids and placement relationships.")
        }
        for step in steps {
            guard after.states[step.result.featureId] == .valid,
                  let source = before.versions[step.source], let moved = after.versions[step.result],
                  let native = after.resolvedAxisMoves[step.result.featureId],
                  step.localPose.matches(.init(rotation: native.rotation, translation: native.translation)),
                  pose.composed(with: before.resolvedPlacement(for: step.source)).matches(after.resolvedPlacement(for: step.result)),
                  moved.rgba == source.rgba else {
                throw SketchError.invalid("A selected body could not keep the common rigid placement.")
            }
            let original = source.scene.properties, result = moved.scene.properties
            guard result.solidCount == original.solidCount, result.volume.isFinite,
                  abs(result.volume - original.volume) <= max(1e-8, original.volume * 1e-8) else {
                throw SketchError.invalid("A selected body could not keep its native volume.")
            }
        }
        for (body, version) in before.active where !selected.contains(body) {
            guard before.resolvedPlacement(for: version).matches(after.resolvedPlacement(for: version)),
                  before.versions[version]?.scene.solid === after.versions[version]?.scene.solid else {
                throw SketchError.invalid("The group move would change an unselected body.")
            }
        }
        candidate.bodyGroupMoveCount = steps.count
        return candidate
    }

    /// Evaluate a tolerance corner relative to the inspected candidate. Its
    /// geometry, dependencies and locked inputs may differ from the live part.
    public static func evaluateParameters(_ manifest: PartManifest, from part: PartEvaluation,
                                          geometry: GeometryService) async throws -> PartEvaluation {
        let working = PartHistory(evaluator: PartEvaluator(geometry: geometry), planSource: part)
        var package = part.package
        package.manifest = manifest
        return try await working.prepareParameterEdit(package).result
    }

    public func prepareParameterEdit(_ package: PartPackage) async throws -> Candidate {
        try validateLockedParameters(in: package.manifest)
        if package.manifest.parameters == current.package.manifest.parameters,
           package.manifest.isOnlyConfigurationMetadataDifferent(from: current.package.manifest),
           package.manifest.parameterNamesByID == current.package.manifest.parameterNamesByID, package.geometry == current.package.geometry {
            try package.manifest.validateResolved()
            if package.manifest.configurations != current.package.manifest.configurations {
                try Self.checkSaveSize(package.manifest, overLimit: "These configurations would exceed the 32 MiB native manifest limit.")
            }
            var result = current; result.setParameterMetadata(package.manifest)
            return .clean(generation, result)
        }
        return try await prepare(package, editing: nil, deletingOrSuppressing: nil, review: .edit, validatingParameterSketches: true)
    }

    private func validateLockedParameters(in manifest: PartManifest) throws {
        let currentManifest = current.package.manifest
        let definitions = currentManifest.parameters ?? []
        let locked = definitions.filter { currentManifest.isParameterLocked($0.name) }
        guard !locked.isEmpty else { return }
        let proposed = manifest.parameters ?? []
        let renamed = Dictionary(uniqueKeysWithValues: definitions.compactMap { parameter -> (String, String)? in
            guard let identity = currentManifest.parameterIdentity(named: parameter.name),
                  let name = manifest.parameterName(for: identity), name != parameter.name else { return nil }
            return (parameter.name, name)
        })
        let renamedIDs = Dictionary(uniqueKeysWithValues: renamed.compactMap { oldName, newName in
            currentManifest.parameterIdentity(named: oldName).map { ($0, newName) }
        })
        for parameter in locked {
            guard let identity = currentManifest.parameterIdentity(named: parameter.name),
                  let name = manifest.parameterName(for: identity), let next = proposed.first(where: { $0.name == name }) else {
                throw SketchError.invalid("Unlock “\(parameter.name)” before deleting it.")
            }
            guard manifest.isParameterLocked(name) else { continue }
            if let prior = currentManifest.dimensionLink(for: identity),
               let updated = manifest.dimensionLink(for: identity), prior != updated {
                try manifest.validateDimensionLinks()
                continue
            }
            guard parameter.kind == next.kind,
                  try parameter.formula.remappingParameterNames(renamedIDs, legacyNames: renamed) == next.formula else {
                throw SketchError.invalid("Unlock “\(name)” before editing its formula or dimension.")
            }
        }
    }

    public func compareConfigurations(_ ids: [CADID]) async throws -> ConfigurationComparison {
        guard (1...ConfigurationComparison.maximumVariants).contains(ids.count), Set(ids).count == ids.count else {
            throw SketchError.invalid("Choose one to eight distinct configurations to compare.")
        }
        let base = current, preparing = generation
        let saved = Dictionary(uniqueKeysWithValues: base.package.manifest.configurations.map { ($0.id, $0) })
        let selections = try ids.map { id in
            guard let configuration = saved[id] else { throw SketchError.invalid("A selected configuration is no longer available.") }
            return configuration
        }
        let request = UUID()
        configurationComparisonRequest = request
        var rows: [ConfigurationComparison.Row] = []
        var budget = ConfigurationMeshBudget(live: base, single: selections.count == 1)
        for selection in selections {
            try checkConfigurationComparison(request: request, generation: preparing)
            do {
                var package = base.package
                try package.manifest.applyConfiguration(selection.id)
                let candidate = try await prepareParameterEdit(package)
                try checkConfigurationComparison(request: request, generation: preparing)
                try Self.validateConfigurationResult(candidate.result)
                try budget.retain(candidate.result)
                let names = Dictionary(uniqueKeysWithValues: candidate.result.package.manifest.bodies.map { ($0.id, $0.name) })
                let bodies = candidate.result.assembledBodies.map { ConfigurationBody(body: $0, name: names[$0.id] ?? "Body") }
                rows.append(.init(id: selection.id, name: selection.name, bodies: bodies, error: nil, candidate: candidate))
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try checkConfigurationComparison(request: request, generation: preparing)
                rows.append(.init(id: selection.id, name: selection.name, bodies: [], error: error.localizedDescription, candidate: nil))
            }
        }
        try checkConfigurationComparison(request: request, generation: preparing)
        return ConfigurationComparison(request: request, generation: preparing, rows: rows)
    }

    public func configurationComparisonIsCurrent(_ comparison: ConfigurationComparison) -> Bool {
        comparison.generation == generation && configurationComparisonRequest == comparison.request
    }

    public func invalidateConfigurationComparison() { configurationComparisonRequest = nil }

    public func prepareConfigurationApply(_ comparison: ConfigurationComparison, configurationID: CADID) throws -> Candidate {
        guard configurationComparisonIsCurrent(comparison) else {
            throw SketchError.invalid("This comparison expired. Compare the configurations again before applying one.")
        }
        guard let candidate = comparison.rows.first(where: { $0.id == configurationID })?.candidate else {
            throw SketchError.invalid("Choose a configuration with a successful native comparison.")
        }
        return candidate
    }

    private func checkConfigurationComparison(request: UUID, generation preparing: UUID) throws {
        try Task.checkCancellation()
        guard generation == preparing, configurationComparisonRequest == request else { throw CancellationError() }
    }

    /// Rebuild one saved size without creating or invalidating the document's
    /// interactive comparison. This also supports uncommitted plan candidates.
    public static func evaluateConfiguration(_ id: CADID, from part: PartEvaluation,
                                             geometry: GeometryService) async throws -> PartEvaluation {
        var manifest = part.package.manifest
        try manifest.applyConfiguration(id)
        let result = manifest == part.package.manifest ? part : try await evaluateParameters(manifest, from: part, geometry: geometry)
        try Task.checkCancellation()
        try validateConfigurationResult(result)
        return result
    }

    private static func validateConfigurationResult(_ result: PartEvaluation) throws {
        for feature in result.package.manifest.features {
            if let failure = result.states[feature.id]?.message {
                throw SketchError.invalid("\(feature.name): \(failure)")
            }
        }
        for joint in result.package.manifest.assemblyJoints {
            if let failure = result.assembly.diagnostics[joint.id] {
                throw SketchError.invalid("\(joint.name): \(failure)")
            }
        }
        for drive in result.package.manifest.screwDrives {
            if let failure = result.assembly.screwDriveDiagnostics[drive.id] {
                throw SketchError.invalid("\(drive.name): \(failure)")
            }
        }
    }

    public func prepareIndependentInstance(_ instance: CADID) async throws -> Candidate {
        let preparing = generation
        let result = try await IndependentInstance(instance, in: current).replay(using: evaluator)
        try checkGeneration(preparing, message: "The document changed while preparing the independent body.")
        return .clean(preparing, result)
    }

    private func emptyLibraryDestination(like source: PartEvaluation) -> PartEvaluation {
        var manifest = PartManifest(occt: evaluator.geometry.version)
        manifest.displayLengthUnit = source.package.manifest.displayLengthUnit
        return PartEvaluation(package: PartPackage(manifest: manifest))
    }

    /// Copy one committed, self-contained body into a fresh editable document.
    public func captureLibraryPart(bodyID: CADID) async throws -> PartEvaluation {
        try await captureLibraryPart(bodyIDs: [bodyID])
    }

    /// Copy a closed set of committed solids and its editable history into a new document.
    public func captureLibraryPart(bodyIDs: Set<CADID>) async throws -> PartEvaluation {
        try await captureLibrarySolids(bodyIDs, from: current)
    }

    /// Replay the selected operations and only their dependencies into a fresh package.
    public func captureLibraryFeatureGroup(featureIDs: Set<CADID>) async throws -> PartEvaluation {
        let group = try current.libraryFeatureGroup(endingAt: featureIDs)
        let captured = try await captureLibrarySolids(Set(group.solids.keys), from: current.librarySource(for: group),
                                                      featureGroup: true)
        guard captured.package.manifest.features.count == group.featureIDs.count else {
            throw SketchError.invalid("The selected group did not preserve every required operation.")
        }
        return captured
    }

    private func captureLibrarySolids(_ bodyIDs: Set<CADID>, from source: PartEvaluation,
                                      featureGroup: Bool = false) async throws -> PartEvaluation {
        let preparing = generation
        let selected = source.assembledBodies.filter { bodyIDs.contains($0.id) }
        guard !bodyIDs.isEmpty, selected.count == bodyIDs.count else {
            throw SketchError.invalid("Choose active solids to save to the part library.")
        }
        let selection: NativePartInsertion.Selection = !featureGroup && selected.count == 1 ? .body(selected[0].id) : .bodies(bodyIDs)
        let insertion = try NativePartInsertion(source: source, selection: selection, destination: emptyLibraryDestination(like: source))
        var captured = try await insertion.replay(using: evaluator)
        try checkGeneration(preparing, message: "The document changed while capturing the library part.")
        let copies = Set(bodyIDs.compactMap(insertion.copiedBodyID))
        guard copies.count == bodyIDs.count, copies.isDisjoint(with: bodyIDs), copies == Set(captured.active.keys),
              captured.package.manifest.features.allSatisfy({ captured.states[$0.id] == .valid }) else {
            throw SketchError.invalid("The library capture did not preserve the selected editable solids.")
        }
        for original in selected {
            guard let id = insertion.copiedBodyID(original.id), let version = captured.active[id],
                  source.resolvedPlacement(for: original.version).matches(captured.resolvedPlacement(for: version)) else {
                throw SketchError.invalid("The library capture did not preserve the saved placement of every selected solid.")
            }
        }
        _ = captured.setBodyVisibility(true, for: copies)
        try Self.checkSaveSize(captured.package.manifest, overLimit: "The library part would exceed the native manifest size limit.")
        return captured
    }

    /// Copy a complete component into a self-contained editable library package.
    public func captureLibraryComponent(_ componentID: CADID) async throws -> (part: PartEvaluation, componentID: CADID) {
        let source = current, preparing = generation
        let insertion = try NativePartInsertion(source: source, selection: .component(componentID), destination: emptyLibraryDestination(like: source))
        let captured = try await insertion.replay(using: evaluator)
        try checkGeneration(preparing, message: "The document changed while capturing the library component.")
        let result = captured.package.manifest
        guard let copy = insertion.copiedComponentID(componentID),
              NativePartInsertion.containsOnlyBranch(copy, in: result),
              result.componentPlacement(copy) == source.package.manifest.componentPlacement(componentID),
              captured.states.values.allSatisfy({ $0.message == nil }),
              !captured.active.isEmpty || captured.sketches.values.contains(where: { !$0.solution.sketch.entities.isEmpty }) else {
            throw SketchError.invalid("The library capture must retain a valid editable component with a solid or sketch.")
        }
        try Self.checkSaveSize(result, overLimit: "The library component would exceed the native manifest size limit.")
        return (captured, copy)
    }

    /// A library origin places the copied authored frame at a world point without changing its orientation.
    /// Without an origin the source keeps its saved position.
    public func prepareNativeInsertion(_ source: PartEvaluation, selection: NativePartInsertion.Selection,
                                       libraryOrigin: SIMD3<Double>? = nil, componentID: CADID? = nil) async throws -> Candidate {
        let preparing = generation
        let insertion = try NativePartInsertion(source: source, selection: selection, destination: current,
                                                libraryOrigin: libraryOrigin, componentID: componentID)
        let result = try await insertion.replay(using: evaluator)
        try Task.checkCancellation()
        try Self.checkSaveSize(result.package.manifest, overLimit: "Inserting this model would exceed the 32 MiB native manifest limit.")
        try checkGeneration(preparing, message: "The document changed while preparing the reusable part.")
        return .clean(preparing, result)
    }

    public func prepareManufacturingCorrection(in report: ManufacturingChecks.Report,
                                                findingID: String) async throws -> ManufacturingCorrectionPreview {
        let base = current, preparing = generation
        let manifest = base.package.manifest
        guard report.documentID == manifest.documentId, report.revision == manifest.revision,
              report.evaluationID == base.evaluationID,
              let finding = report.findings.first(where: { $0.id == findingID }),
              let correction = finding.correction else {
            throw SketchError.invalid("Run Manufacturing Checks again before previewing this correction.")
        }
        let package = try ManufacturingCorrectionPreview.edit(correction, in: base)
        let candidate = try await prepare(package, editing: correction.featureID)
        try await ManufacturingCorrectionPreview.verify(candidate, against: base, bodies: finding.bodyIDs, using: evaluator.geometry)
        let updated = try await ManufacturingChecks.evaluate(candidate.result, settings: report.settings, using: evaluator.geometry)
        try Task.checkCancellation()
        guard preparing == generation else {
            throw SketchError.invalid("The model changed during preview. Run Manufacturing Checks again.")
        }
        guard !updated.findings.contains(where: { $0.id == findingID }) else {
            throw SketchError.invalid("The native rebuild did not resolve the selected finding.")
        }
        return ManufacturingCorrectionPreview(candidate: candidate, updatedReport: updated, findingID: findingID,
                                               reportID: report.id, sourceEvaluationID: base.evaluationID,
                                               featureID: correction.featureID)
    }

    private static func checkSaveSize(_ snapshot: PartManifest, overLimit: String) throws {
        var manifest = snapshot
        manifest.payloads.removeAll { $0.purpose == .derivedBRep }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard try encoder.encode(manifest).count <= PartManifest.maximumManifestBytes else {
            throw SketchError.invalid(overLimit)
        }
    }

    public func prepareAssemblyJoints(_ joints: [AssemblyJoint]) async throws -> Candidate {
        try await prepareAssemblyConfiguration(.init(joints: joints, drives: current.package.manifest.screwDrives))
    }

    public func prepareAssemblyConfiguration(_ configuration: AssemblyConfiguration) async throws -> Candidate {
        let before = current, preparing = generation
        let result = try await evaluator.positioning(configuration, in: before)
        return try assemblyCandidate(result, before: before, preparing: preparing)
    }

    /// Removes the mating relationship and retains its last verified world pose as an editable move.
    public func prepareAssemblyDetach(_ id: CADID) async throws -> Candidate {
        let before = current
        if let drive = before.package.manifest.screwDrives.first(where: { $0.id == id }) {
            return try await prepareScrewDriveDetach(drive)
        }
        let joints = before.package.manifest.assemblyJoints
        guard let joint = joints.first(where: { $0.id == id }),
              let placement = before.assembly.placements[joint.child.bodyID],
              let target = before.active[joint.child.bodyID], let posed = before.assembledBody(target) else {
            throw SketchError.invalid("Repair the joint before detaching at its current pose, or remove it to restore the authored position.")
        }
        let local = Self.componentLocalPose(placement, component: before.package.manifest.componentPlacement(forBody: target.bodyId).rigidPose)
        let move = Feature(.transform(local.editableTransform), inputs: [.target(target)], name: "Detached Assembly Placement",
                           componentID: before.package.manifest.componentOwner(ofBody: target.bodyId))
        var package = before.package
        package.manifest.features.append(move)
        try package.manifest.setAssemblyJoints(joints.filter { $0.id != id })
        let candidate = try await prepareAssemblyChange(package)
        guard let after = candidate.result.assembledBodies.first(where: { $0.id == target.bodyId }),
              candidate.result.states[move.id] == .valid else {
            throw SketchError.invalid("The detached body could not keep its verified pose.")
        }
        let reference = posed.scene.properties, baked = after.scene.properties
        let overlap = try await evaluator.geometry.overlapVolume(between: posed.scene.solid, and: after.scene.solid)
        guard baked.solidCount == reference.solidCount,
              simd_distance(baked.minimum, reference.minimum) <= 1e-6,
              simd_distance(baked.maximum, reference.maximum) <= 1e-6,
              abs(overlap - reference.volume) <= max(1e-9, reference.volume * 1e-9),
              generation == candidate.generation else {
            throw SketchError.invalid("The detached body could not keep its verified pose.")
        }
        return candidate
    }

    private func prepareScrewDriveDetach(_ drive: ScrewDrive) async throws -> Candidate {
        let before = current, configuration = before.package.manifest.assemblyConfiguration
        let message = "The screw and nut need verified poses to detach. Repair the drive or remove it to restore the authored positions."
        guard before.assembly.screwDriveDiagnostics[drive.id] == nil else { throw SketchError.invalid(message) }
        let members = try [drive.shaft.bodyID, drive.nut.bodyID].map { bodyID in
            guard let placement = before.assembly.placements[bodyID], let version = before.active[bodyID],
                  let authored = before.versions[version], let posed = before.assembly.bodies[bodyID] else {
                throw SketchError.invalid(message)
            }
            let local = Self.componentLocalPose(placement, component: before.package.manifest.componentPlacement(forBody: bodyID).rigidPose)
            let move = Feature(.transform(local.editableTransform), inputs: [.target(version)], name: "Detached Screw Drive Placement",
                               componentID: before.package.manifest.componentOwner(ofBody: bodyID))
            return (placement: local, authored: authored, posed: posed, move: move)
        }
        var package = before.package
        package.manifest.features.append(contentsOf: members.map(\.move))
        try package.manifest.setAssemblyConfiguration(.init(joints: configuration.joints, drives: configuration.drives.filter { $0.id != drive.id }))
        let candidate = try await prepareAssemblyChange(package)
        let result = candidate.result
        for member in members {
            let version = BodyVersion(member.authored.id, member.move.id)
            // Verify the native Move used the exact same operand and the same
            // rigid motion as the assembly overlay. Coincident helical faces
            // can make a Common operation unreliable even on the same solid.
            guard result.versions[member.authored.version]?.scene.solid === member.authored.scene.solid,
                  result.active[version.bodyId] == version,
                  let baked = result.assembledBody(version), let move = result.resolvedAxisMoves[member.move.id],
                  member.placement.matches(.init(rotation: move.rotation, translation: move.translation)),
                  Self.samePoseBounds(member.posed, baked) else {
                throw SketchError.invalid("The detached screw and nut could not keep both verified poses.")
            }
        }
        let moving = AssemblyJoint.movingBodies(for: drive, with: configuration, in: before)
        for id in moving.subtracting([drive.shaft.bodyID, drive.nut.bodyID]) {
            guard let version = before.active[id], let old = before.assembledBody(version) else { continue }
            guard let new = result.assembledBody(version), Self.samePoseBounds(old, new),
                  before.resolvedPlacement(for: version).matches(result.resolvedPlacement(for: version)) else {
                throw SketchError.invalid("A connected body could not keep its placement after detaching the screw drive.")
            }
        }
        return candidate
    }

    private static func samePoseBounds(_ first: EvaluatedBody, _ second: EvaluatedBody) -> Bool {
        let a = first.scene.properties, b = second.scene.properties
        return a.solidCount == b.solidCount && simd_distance(a.minimum, b.minimum) <= 1e-6 &&
            simd_distance(a.maximum, b.maximum) <= 1e-6 && abs(a.volume - b.volume) <= max(1e-8, a.volume * 1e-8)
    }

    private func prepareAssemblyChange(_ package: PartPackage) async throws -> Candidate {
        let before = current, preparing = generation
        try package.manifest.validate()
        let result = try await evaluator.evaluate(package, reusing: before)
        return try assemblyCandidate(result, before: before, preparing: preparing)
    }

    private func assemblyCandidate(_ result: PartEvaluation, before: PartEvaluation, preparing: UUID) throws -> Candidate {
        try checkGeneration(preparing, message: "The assembly changed while preparing this preview.")
        for joint in result.package.manifest.assemblyJoints {
            guard let diagnostic = result.assembly.diagnostics[joint.id] else { continue }
            if !before.package.manifest.assemblyJoints.contains(joint) || before.assembly.diagnostics[joint.id] != diagnostic {
                throw SketchError.invalid(diagnostic)
            }
        }
        for (id, diagnostic) in result.assembly.fittedDiagnostics where before.assembly.fittedDiagnostics[id] != diagnostic {
            throw SketchError.invalid(diagnostic)
        }
        for drive in result.package.manifest.screwDrives {
            guard let diagnostic = result.assembly.screwDriveDiagnostics[drive.id] else { continue }
            if !before.package.manifest.screwDrives.contains(drive) || before.assembly.screwDriveDiagnostics[drive.id] != diagnostic {
                throw SketchError.invalid(diagnostic)
            }
        }
        return .clean(preparing, result)
    }

    public func prepareMove(_ featureID: CADID, to index: Int) async throws -> Candidate {
        var package = current.package
        guard package.manifest.featureMoveBounds(for: featureID)?.currentIndex != index else {
            throw SketchError.invalid("Choose a different position in the feature history.")
        }
        try package.manifest.moveFeature(featureID, to: index)
        return try await prepare(package, editing: nil, deletingOrSuppressing: nil, review: .move)
    }

    public func prepareInsertion(_ feature: Feature, before anchor: CADID, continuingBody: Bool) async throws -> Candidate {
        var package = current.package
        guard let boundary = package.manifest.features.firstIndex(where: { $0.id == anchor }) else {
            throw SketchError.invalid("Choose a feature to insert before.")
        }
        guard !package.manifest.features.contains(where: { $0.id == feature.id }) else {
            throw SketchError.invalid("An inserted feature needs a new identity.")
        }
        var continuation: CADID?
        let continuingTargets = continuingBody && feature.enabled ? insertionTargets(of: feature) : []
        for version in continuingTargets {
            let replacement = BodyVersion(version.bodyId, feature.id)
            // Nonconsuming readers follow the inserted version.
            for index in package.manifest.features.indices.dropFirst(boundary) {
                let reader = package.manifest.features[index]
                switch reader.parameters {
                case .bodyInstance, .fittedPart: break
                default: continue
                }
                guard reader.inputs == [.target(version)] else { continue }
                package.manifest.features[index].inputs = [.target(replacement)]
            }
            if let consumer = current.consumer(of: version),
               let index = package.manifest.features[boundary...].firstIndex(where: { $0.id == consumer }) {
                package.manifest.features[index].inputs = package.manifest.features[index].inputs.map { input in
                    switch input {
                    case .target(let s) where s == version: .target(replacement)
                    case .tool(let s) where s == version: .tool(replacement)
                    case .face(let s, let key) where s == version: .face(replacement, key)
                    case .edge(let s, let key) where s == version: .edge(replacement, key)
                    case .vertex(let s, let key) where s == version: .vertex(replacement, key)
                    case .projectedEdge(let s, let key, let id) where s == version: .projectedEdge(replacement, key, id)
                    default: input
                    }
                }
                if continuation == nil { continuation = consumer }
            }
        }
        package.manifest.features.insert(feature, at: boundary)
        for output in feature.outputs where output.disposition == .create {
            package.manifest.bodies.append(BodyRecord(id: output.bodyId, name: "Body \(package.manifest.bodies.count + 1)"))
        }
        return try await prepare(package, editing: feature.id, deletingOrSuppressing: nil,
                                 review: .insert, insertionContinuation: continuation)
    }

    private func insertionTargets(of feature: Feature) -> [BodyVersion] {
        if feature.isScopedProfileCut { return feature.profileCutTargets }
        if feature.isScopedProfileJoin { return Array(feature.profileJoinTargets.prefix(1)) }
        if feature.isScopedHole { return feature.holeTargets }
        if case .repeatFeature = feature.parameters { return feature.repeatTargets }
        switch feature.parameters {
        case .extrude(let p) where p.mode != .newBody: break
        case .revolve(let p) where p.mode != .newBody: break
        case .sweep(let p) where p.mode != .newBody: break
        case .pathPattern(let p) where p.result == .joinSource: break
        case .pointPattern(let p) where p.result == .joinSource: break
        case .bodyPattern(let p) where p.result == .joinSource: break
        case .bodyMirror(let p) where p.result == .joinSource: break
        case .bodySplit(let p) where p.result != .keepPositive: break
        case .loftOnBody, .hole, .thread, .shell, .draft, .localFace, .boolean, .transform, .bodyScale, .fillet, .cornerFillet, .variableFillet, .chamfer,
             .twoDistanceChamfer, .distanceAngleChamfer: break
        default: return []
        }
        if let target = feature.inputs.first(where: { if case .target = $0 { true } else { false } }),
           case .target(let version) = target { return [version] }
        return []
    }

    private enum Review { case edit, move, insert }

    private func prepare(_ package: PartPackage, editing: CADID?, deletingOrSuppressing: CADID?,
                         review: Review, insertionContinuation: CADID? = nil,
                         validatingParameterSketches: Bool = false) async throws -> Candidate {
        let base = current, evaluating = generation
        var package = package
        if !package.manifest.components.isEmpty || !base.package.manifest.components.isEmpty {
            try preserveComponentScope(in: &package.manifest, basedOn: base)
        }
        let parameterBlocks = try package.manifest.resolveParameters()
        try package.manifest.validateResolved()
        var changed = Set(package.manifest.features.compactMap { feature -> CADID? in
            base.feature(id: feature.id).flatMap { $0.parameters != feature.parameters ? feature.id : nil }
        })
        if let editing, let index = package.manifest.features.firstIndex(where: { $0.id == editing }) {
            let previous = base.feature(id: editing)
            package.manifest.features[index].preserveLegacyTangentEdges(from: previous)
            changed.insert(editing)
        }
        // Insertion redirects a specific version and replays the saved reference keys as authored.
        if insertionContinuation == nil, !changed.isEmpty {
            try await preserveReferences(in: &package, after: changed, basedOn: base)
        }
        let result = try await evaluator.evaluate(package, reusing: base, resolvedParameterBlocks: parameterBlocks)
        if let editing, case .fittedPart? = result.feature(id: editing)?.parameters {
            let links = result.fitFollowLinks.filter { result.active[$0.child.bodyId] != nil }
            try AssemblyJoint.validate(result.package.manifest.assemblyJoints, drives: result.package.manifest.screwDrives,
                                       fittedLinks: links)
        }
        if let editing, let failure = result.geometryFailures[editing] { throw failure }
        if let editing, let message = result.states[editing]?.message { throw SketchError.invalid(message) }
        if validatingParameterSketches {
            for feature in package.manifest.features where changed.contains(feature.id) {
                if case .sketch = feature.parameters, case .failed(let reason)? = result.states[feature.id] {
                    throw SketchError.invalid("Could not solve \(feature.name) with these parameter values. \(reason)")
                }
            }
        }
        var affected: Set<CADID> = []
        if let removed = deletingOrSuppressing { affected.insert(removed) }
        let bodyNames = review == .move ? Dictionary(uniqueKeysWithValues: result.package.manifest.bodies.map { ($0.id, $0.name) }) : [:]
        let problems = result.package.manifest.features.compactMap { feature -> DownstreamProblem? in
            let depends = !affected.isEmpty && feature.inputs.contains { $0.producer.map(affected.contains) ?? false }
            if depends { affected.insert(feature.id) }
            guard let state = result.states[feature.id] else { return nil }
            guard depends || state.message != nil || (review == .move && state == .valid) else { return nil }
            let previous = base.states[feature.id]
            // An edit can reword an existing block without changing the reference that needs repair.
            let changedState = review == .edit ? state.title != previous?.title : state != previous
            let changedFailure = changedState
                || result.blockingReference(for: feature.id) != base.blockingReference(for: feature.id)
                || result.blockedInputIndex(for: feature.id) != base.blockedInputIndex(for: feature.id)
            if review == .move, state == .valid {
                let newInputs = feature.inputs.compactMap { input -> String? in
                    let version: BodyVersion
                    switch input {
                    case .target(let target), .tool(let target): version = target
                    default: return nil
                    }
                    guard result.consumer(of: version) == feature.id, base.consumer(of: version) != feature.id else { return nil }
                    return bodyNames[version.bodyId]
                }
                let detail: String
                if !newInputs.isEmpty {
                    detail = "Now consumes \(ListFormatter.localizedString(byJoining: newInputs)) in the proposed order."
                } else if previous?.message != nil {
                    detail = "Evaluates successfully in the proposed order."
                } else { return nil }
                return DownstreamProblem(id: feature.id, name: feature.name, state: state, reviewDetail: detail)
            }
            guard depends || (state.message != nil && changedFailure) else { return nil }
            return DownstreamProblem(id: feature.id, name: feature.name, state: state, reviewDetail: nil)
        }
        let driveProblems = result.package.manifest.screwDrives.compactMap { drive -> DownstreamProblem? in
            guard let diagnostic = result.assembly.screwDriveDiagnostics[drive.id],
                  base.assembly.screwDriveDiagnostics[drive.id] != diagnostic else { return nil }
            return DownstreamProblem(id: drive.id, name: drive.name, state: .blocked(diagnostic), reviewDetail: nil)
        }
        let joinedBodyIDs = editing.map { id in
            Set([base.scopedJoinResults[id], result.scopedJoinResults[id]].compactMap { $0 }
                .flatMap { ([$0.primary] + $0.absorbed).map(\.bodyId) })
        } ?? []
        let jointProblems = result.package.manifest.assemblyJoints.compactMap { joint -> DownstreamProblem? in
            guard joinedBodyIDs.contains(joint.parent.bodyID) || joinedBodyIDs.contains(joint.child.bodyID),
                  let diagnostic = result.assembly.diagnostics[joint.id],
                  base.assembly.diagnostics[joint.id] != diagnostic else { return nil }
            return DownstreamProblem(id: joint.id, name: joint.name, state: .blocked(diagnostic), reviewDetail: nil)
        }
        return Candidate(generation: evaluating, result: result, downstreamProblems: problems + driveProblems + jointProblems,
                         insertionContinuation: insertionContinuation)
    }

    private func preserveComponentScope(in manifest: inout PartManifest, basedOn evaluation: PartEvaluation) throws {
        let base = evaluation.package.manifest
        if let root = base.components.first, manifest.components.first?.id != root.id {
            throw SketchError.invalid("The root component’s identity cannot change during a feature edit.")
        }
        var featureOwners: [CADID: CADID?] = [:], bodyOwners: [CADID: CADID?] = [:]
        for index in manifest.features.indices {
            var feature = manifest.features[index]
            if let previous = evaluation.feature(id: feature.id) {
                if let requestedOwner = feature.componentID,
                   manifest.normalizedComponentOwner(requestedOwner) != base.normalizedComponentOwner(previous.componentID) {
                    throw SketchError.invalid("‘\(feature.name)’ cannot change components during a feature edit.")
                }
                feature.componentID = previous.componentID
            } else if feature.componentID == nil {
                // Older authoring flows omit an owner. Infer it only from a consistent local dependency.
                var localOwners: Set<CADID?> = []
                for (inputIndex, input) in feature.inputs.enumerated() where !feature.permitsExternalComponentInput(input, at: inputIndex) {
                    if let body = input.bodyVersion?.bodyId, let owner = bodyOwners[body] { localOwners.insert(owner) }
                    if let producer = input.producer, let owner = featureOwners[producer] { localOwners.insert(owner) }
                }
                if localOwners.count == 1, let owner = localOwners.first { feature.componentID = owner }
            } else {
                // An explicit Root suppresses inference during authoring and needs no saved ownership field.
                feature.componentID = manifest.normalizedComponentOwner(feature.componentID)
            }
            manifest.features[index].componentID = feature.componentID
            let owner = manifest.normalizedComponentOwner(feature.componentID)
            featureOwners.updateValue(owner, forKey: feature.id)
            for output in feature.outputs where output.disposition == .create { bodyOwners.updateValue(owner, forKey: output.bodyId) }
        }
    }

    private struct LegacyCutReferences: OptionSet, Sendable {
        let rawValue: Int
        static let edges = Self(rawValue: 1)
        static let faces = Self(rawValue: 2)
    }

    private func preserveReferences(in package: inout PartPackage, after changed: Set<CADID>,
                                    basedOn base: PartEvaluation) async throws {
        func cutReferences(_ feature: Feature) -> LegacyCutReferences {
            switch feature.parameters {
            case .extrude(let p) where p.mode == .cut: break
            case .hole: break
            default: return []
            }
            switch base.feature(id: feature.id)?.parameters {
            case .extrude(let p) where p.mode == .cut: return [.edges, .faces]
            case .hole(let p): return p.coincidentCircularPattern == nil ? .edges : [.edges, .faces]
            default: return []
            }
        }
        var affected: Set<CADID> = [], fromCut: [CADID: LegacyCutReferences] = [:]
        for index in package.manifest.features.indices {
            var feature = package.manifest.features[index]
            guard changed.contains(feature.id) || (!affected.isEmpty && feature.inputs.contains(where: {
                $0.producer.map(affected.contains) ?? false
            })) else { continue }
            let producers = feature.inputs.compactMap(\.producer)
            var rewritten = false
            affected.insert(feature.id)
            fromCut[feature.id] = producers.reduce(cutReferences(feature)) { $0.union(fromCut[$1] ?? []) }
            for inputIndex in feature.inputs.indices {
                let input = feature.inputs[inputIndex]
                let version: BodyVersion, key: String, isFace: Bool
                switch input {
                case .face(let body, let ref): (version, key, isFace) = (body, ref, true)
                case .edge(let body, let ref), .projectedEdge(let body, let ref, _): (version, key, isFace) = (body, ref, false)
                default: continue
                }
                guard affected.contains(version.featureId), let solid = base.versions[version]?.scene.solid else { continue }
                let stable: String?
                if isFace, let lineage = try await evaluator.geometry.faceLineageReference(solid, key: key) {
                    stable = lineage
                } else if fromCut[version.featureId]?.contains(isFace ? .faces : .edges) == true {
                    stable = try await evaluator.geometry.stableReference(solid, key: key, isFace: isFace)
                } else { continue }
                guard let stable, stable != key else { continue }
                rewritten = true
                feature.inputs[inputIndex] = switch input {
                case .projectedEdge(_, _, let entity): .projectedEdge(version, stable, entity)
                default: isFace ? .face(version, stable) : .edge(version, stable)
                }
            }
            if rewritten { package.manifest.features[index] = feature }
        }
    }

    public func prepareOpen(_ package: PartPackage) async throws -> PartEvaluation {
        try await evaluator.evaluate(package, reusing: nil, validatingRequiredImports: true)
    }

    public func open(_ loaded: PartEvaluation) {
        current = loaded; past.removeAll(); future.removeAll(); generation = UUID()
        invalidateConfigurationComparison()
    }

    public func reopen(_ loaded: PartEvaluation) throws {
        let floor = max(current.package.manifest.revision, loaded.package.manifest.revision)
        guard floor < UInt64.max else { throw SketchError.invalid("The document revision limit has been reached.") }
        var promoted = loaded; promoted.setRevision(floor + 1); open(promoted)
    }

    /// An in-flight review can survive Save a Copy because it still edits the same content.
    public func reidentify(_ id: CADID, preserving candidate: Candidate?) -> Candidate? { reidentify(id)(candidate) }

    /// Returns the conversion that carries a current candidate over to the new identity.
    public func reidentify(_ id: CADID) -> (Candidate?) -> Candidate? {
        let previousGeneration = generation
        current.reidentify(id)
        for index in past.indices { past[index].reidentify(id) }
        for index in future.indices { future[index].reidentify(id) }
        generation = UUID()
        invalidateConfigurationComparison()
        let renewedGeneration = generation
        return { candidate in
            guard let candidate, candidate.generation == previousGeneration else { return nil }
            var result = candidate.result; result.reidentify(id)
            return Candidate(generation: renewedGeneration, result: result, downstreamProblems: candidate.downstreamProblems,
                             insertionContinuation: candidate.insertionContinuation, bodyGroupMoveCount: candidate.bodyGroupMoveCount)
        }
    }

    public func commit(_ candidate: Candidate) throws {
        guard candidate.generation == generation,
              candidate.result.package.manifest.documentId == current.package.manifest.documentId else {
            throw SketchError.invalid("The document changed before the operation completed.")
        }
        guard current.package.manifest.revision < UInt64.max else {
            throw SketchError.invalid("The document revision limit has been reached.")
        }
        try candidate.result.package.manifest.validateResolved()
        if retainsUndoHistory {
            past.append(current)
            if past.count > 100 { past.removeFirst() }
        }
        future.removeAll()
        advance(to: candidate.result)
    }

    private func checkGeneration(_ expected: UUID, message: String) throws {
        try Task.checkCancellation()
        guard generation == expected else { throw SketchError.invalid(message) }
    }

    private static func componentLocalPose(_ pose: AssemblyRigidPose, component: AssemblyRigidPose) -> AssemblyRigidPose {
        component.inverse.composed(with: pose).composed(with: component)
    }

    @discardableResult
    private func commitMetadata(_ mutate: (inout PartEvaluation) throws -> Bool) throws -> Bool {
        var result = current
        guard try mutate(&result) else { return false }
        try commit(.clean(generation, result))
        return true
    }

    public func saveAssemblyDrawing(_ layout: AssemblyDrawingSettings?) throws -> Bool {
        try layout?.validate()
        var faces = (layout?.faceDimensions ?? []).flatMap { [$0.first, $0.second] }
        if let auxiliary = layout?.auxiliary { faces.append(auxiliary) }
        for view in faces {
            guard let body = current.visibleBodies.first(where: { $0.id == view.bodyID }),
                  body.scene.mesh.faceReferences.contains(where: {
                      body.scene.mesh.planarFaceKeys.contains($0.key) && $0.value == body.scene.mesh.preferredFaceReference(view.face)
                  }) else {
                throw SketchError.invalid("Choose a visible planar face for the assembly drawing.")
            }
        }
        for section in layout?.sections ?? [] {
            if let id = section.detailBodyID, !current.visibleAssembledBodies.contains(where: { $0.id == id }) {
                throw SketchError.invalid("Show the component for Detail \(section.detailID) or choose another body.")
            }
        }
        return try commitMetadata {
            guard $0.package.manifest.assemblyDrawing != layout else { return false }
            $0.setAssemblyDrawing(layout); return true
        }
    }

    public func saveShopDrawing(_ settings: ShopDrawingSettings) throws -> Bool {
        guard current.active[settings.bodyID] != nil else { throw SketchError.invalid("This drawing's body is unavailable.") }
        guard !current.package.manifest.shopDrawings.contains(settings) else { return false }
        return try commitMetadata {
            try $0.setShopDrawing(settings)
            return $0.package.manifest != current.package.manifest
        }
    }

    @discardableResult
    public func addSavedCameraView(name: String, pose: SavedCameraView.Pose) throws -> SavedCameraView {
        let view = try SavedCameraView(name: name, pose: pose)
        try commitSavedCameraViews(current.package.manifest.savedCameraViews + [view])
        return view
    }

    @discardableResult
    public func removeSavedCameraView(_ id: CADID) throws -> Bool {
        try commitSavedCameraViews(current.package.manifest.savedCameraViews.filter { $0.id != id })
    }

    @discardableResult
    public func renameSavedCameraView(_ id: CADID, name: String) throws -> Bool {
        try editSavedCameraView(id) { try SavedCameraView(id: $0.id, name: name, pose: $0.pose) }
    }

    @discardableResult
    public func updateSavedCameraView(_ id: CADID, pose: SavedCameraView.Pose) throws -> Bool {
        try editSavedCameraView(id) { try SavedCameraView(id: $0.id, name: $0.name, pose: pose) }
    }

    private func editSavedCameraView(_ id: CADID, transform: (SavedCameraView) throws -> SavedCameraView) throws -> Bool {
        var views = current.package.manifest.savedCameraViews
        guard let index = views.firstIndex(where: { $0.id == id }) else { return false }
        views[index] = try transform(views[index])
        return try commitSavedCameraViews(views)
    }

    @discardableResult
    private func commitSavedCameraViews(_ views: [SavedCameraView]) throws -> Bool {
        try commitMetadata {
            guard $0.package.manifest.savedCameraViews != views else { return false }
            $0.setSavedCameraViews(views); return true
        }
    }

    @discardableResult
    public func savePhotoReferences(_ references: [PhotoReference], measurements: [PhotoMeasurement]) throws -> Bool {
        try commitMetadata { part in
            var manifest = part.package.manifest
            guard manifest.photoReferences != references || manifest.photoMeasurements != measurements else { return false }
            try manifest.setPhotoReferences(references, measurements: measurements)
            try Self.checkSaveSize(manifest, overLimit: "The photographs would exceed the 32 MiB native manifest limit.")
            part.setParameterMetadata(manifest)
            return true
        }
    }

    public func saveScanStudy(_ study: ScanStudy) throws -> Bool {
        try study.validate()
        return try commitMetadata { part in
            var manifest = part.package.manifest
            guard (manifest.scanStudy ?? ScanStudy()) != study else { return false }
            manifest.scanStudy = study == ScanStudy() ? nil : study
            try Self.checkSaveSize(manifest, overLimit: "Reduce scan density to stay within the 32 MiB document limit.")
            part.setParameterMetadata(manifest)
            return true
        }
    }

    public func saveManufacturingDefinitions(_ definitions: [ManufacturingDefinition]) throws -> Bool {
        try commitMetadata {
            guard $0.package.manifest.manufacturingDefinitions != definitions else { return false }
            try $0.setDefinitions(definitions)
            return true
        }
    }

    public func saveToleranceStudy(_ study: AxialToleranceStudy?, named name: String) throws -> Bool {
        try commitMetadata { part in
            var manifest = part.package.manifest
            var studies = manifest.toleranceStudies ?? [:]
            if let study {
                guard study.terms.allSatisfy({ part.active[$0.body] != nil }) else {
                    throw SketchError.invalid("Choose active bodies before saving the tolerance study.")
                }
            } else if studies[name] == nil { throw SketchError.invalid("Choose a saved tolerance study.") }
            guard studies[name] != study else { return false }
            studies[name] = study
            try AxialToleranceStudy.validateSaved(studies)
            manifest.toleranceStudies = studies.isEmpty ? nil : studies
            part.setParameterMetadata(manifest)
            return true
        }
    }

    public func saveInterferenceDecisions(_ decisions: [InterferenceDecision]) throws -> Bool {
        try InterferenceDecision.validate(decisions)
        return try commitMetadata {
            var manifest = $0.package.manifest
            guard (manifest.interferenceDecisions ?? []) != decisions else { return false }
            manifest.interferenceDecisions = decisions.isEmpty ? nil : decisions
            try manifest.validate()
            $0.setParameterMetadata(manifest)
            return true
        }
    }

    public func saveWorkshop(_ brief: WorkshopBrief?) throws -> Bool {
        try brief?.validate()
        return try commitMetadata {
            var manifest = $0.package.manifest
            guard manifest.workshop != brief else { return false }
            manifest.workshop = brief
            $0.setParameterMetadata(manifest)
            return true
        }
    }

    public func saveDesignChecks(_ checks: SavedDesignChecks?) throws -> Bool {
        try commitMetadata {
            guard $0.package.manifest.designRequirements != checks else { return false }
            $0.setDesignChecks(checks); return true
        }
    }

    public func saveMotorDrive(_ drive: MotorDrive?) throws -> Bool {
        try commitMetadata {
            guard $0.package.manifest.motorDrive != drive else { return false }
            _ = try drive?.resolve(in: $0)
            $0.setMotorDrive(drive); return true
        }
    }

    /// Explosion layout edits reuse the assembled geometry and form one undo entry.
    public func saveExplodedView(_ layout: ExplodedViewLayout?) throws -> Bool {
        try commitMetadata {
            $0.setExplodedView(layout)
            return $0.package.manifest.explodedView != current.package.manifest.explodedView
        }
    }

    /// Visibility edits reuse evaluated solids and form one undo entry for the entire selection.
    public func setBodyVisibility(_ shown: Bool, for ids: Set<CADID>) throws -> Bool {
        try commitMetadata { $0.setBodyVisibility(shown, for: ids) }
    }

    public func setFaceFinish(_ finish: BodyAppearancePreset?, on id: CADID, reference: String) throws -> Bool {
        try commitMetadata { try $0.setFaceFinish(finish, on: id, reference: reference) }
    }

    public func setBodyAppearance(_ appearance: BodyAppearancePreset, for id: CADID) throws -> Bool {
        try setBodyAppearance(appearance, for: [id])
    }

    public func setBodyAppearance(_ appearance: BodyAppearancePreset, for ids: Set<CADID>) throws -> Bool {
        try commitMetadata { $0.setBodyAppearance(appearance, for: ids) }
    }

    public func setProcurement(_ info: PartProcurement?, for ids: Set<CADID>) throws -> Bool {
        try commitMetadata { try $0.setProcurement(info, for: ids) }
    }

    /// Assign or clear a physical density without rebuilding solid geometry.
    public func setBodyDensity(_ densityKgM3: Double?, for ids: Set<CADID>) throws -> Bool {
        try commitMetadata { try $0.setBodyDensity(densityKgM3, for: ids) }
    }

    public func undo() {
        guard canUndo, let preceding = past.popLast() else { return }
        future.append(current); advance(to: preceding)
    }

    public func redo() {
        guard canRedo, let next = future.popLast() else { return }
        past.append(current); advance(to: next)
    }

    private func advance(to result: PartEvaluation) {
        let revision = current.package.manifest.revision + (retainsUndoHistory ? 1 : 0)
        current = result; current.setRevision(revision); generation = UUID()
        invalidateConfigurationComparison()
    }
}

private struct ComponentAlignmentGeometry {
    let point: SIMD3<Double>; let direction: SIMD3<Double>?

    init(point: SIMD3<Double>, direction: SIMD3<Double>? = nil) throws {
        guard (0..<3).allSatisfy({ point[$0].isFinite }) else { throw SketchError.invalid("The alignment reference has no finite location.") }
        if let direction {
            let length = simd_length(direction)
            guard length.isFinite, length > 1e-12 else { throw SketchError.invalid("The alignment reference has no usable direction.") }
            self.direction = direction / length
        } else { self.direction = nil }
        self.point = point
    }

    func placed(by pose: AssemblyRigidPose) throws -> Self {
        try .init(point: pose.point(point), direction: direction.map { pose.rotation.act($0) })
    }

    func matches(_ fixed: Self, kind: ComponentAlignmentReference.Kind, gap: Double, flip: Bool) -> Bool {
        let displacement = point - fixed.point
        if let direction, let fixedDirection = fixed.direction {
            let desired = (kind == .face ? !flip : flip) ? -fixedDirection : fixedDirection
            guard simd_distance(direction, desired) <= SketchSolver.angularTolerance else { return false }
            if kind == .face { return abs(simd_dot(displacement, fixedDirection) - gap) <= SketchSolver.linearTolerance }
        }
        return simd_length(displacement) <= SketchSolver.linearTolerance
    }

    static func shortestRotation(from: SIMD3<Double>, to: SIMD3<Double>) -> simd_quatd {
        let cross = simd_cross(from, to), sine = simd_length(cross), cosine = simd_dot(from, to)
        if sine > 1e-12 { return simd_quatd(angle: atan2(sine, cosine), axis: cross / sine) }
        if cosine >= 0 { return AssemblyRigidPose.identity.rotation }
        let basis = abs(from.x) < 0.9 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        return simd_quatd(angle: .pi, axis: simd_normalize(basis - simd_dot(basis, from) * from))
    }
}

extension AssemblyRigidPose {
    func matches(_ other: Self) -> Bool {
        let a = rotation.vector, b = other.rotation.vector
        return simd_distance(translation, other.translation) <= 1e-7 &&
            min(simd_length(a - b), simd_length(a + b)) <= 1e-9
    }

    var editableTransform: RigidTransform {
        let basis = simd_double3x3(rotation)
        let horizontal = hypot(basis.columns.0.x, basis.columns.0.y)
        let pitch = atan2(-basis.columns.0.z, horizontal)
        let yaw = horizontal > 1e-12 ? atan2(basis.columns.0.y, basis.columns.0.x) : atan2(-basis.columns.1.x, basis.columns.1.y)
        let roll = horizontal > 1e-12 ? atan2(basis.columns.1.z, basis.columns.2.z) : 0
        return RigidTransform(rotation: SIMD3(roll, pitch, yaw), translation: translation)
    }
}

extension PartHistory {
    /// Project parents must see the revision the child will actually have after commit.
    public func projectResult(_ candidate: Candidate) throws -> PartEvaluation {
        guard retainsUndoHistory, generation == candidate.generation,
              candidate.result.package.manifest.documentId == current.package.manifest.documentId,
              current.package.manifest.revision < UInt64.max else {
            throw SketchError.invalid("Project input changed. Preview the complete project again.")
        }
        var result = candidate.result
        guard result.rebuildIssues.isEmpty else {
            throw SketchError.invalid("Repair the project before applying. " + result.rebuildIssues.prefix(3).joined(separator: " "))
        }
        try result.package.manifest.validateResolved()
        result.setRevision(current.package.manifest.revision + 1)
        return result
    }

    /// Validate every generation and every solid before mutating any history.
    /// This synchronous main-actor boundary never yields between documents.
    public static func commitProject(_ members: [(PartHistory, Candidate)]) throws {
        guard Set(members.map { $0.0.sessionId }).count == members.count, !members.isEmpty else {
            throw SketchError.invalid("Choose one change per project document.")
        }
        let staged = try members.map { try $0.0.projectResult($0.1) }
        try Task.checkCancellation()
        for ((history, _), value) in zip(members, staged) {
            history.past.append(history.current)
            if history.past.count > 100 { history.past.removeFirst() }
            history.future.removeAll()
            history.advance(to: value)
        }
    }
}
