import OSLog
import Foundation
import MacCadSketch
import os
import simd

public enum ModelDiagnostics {
    public enum Command: String {
        case sketch, extrude, revolve, loft, sweep, cut, hole, boolean, fillet, chamfer, shell, localFace, draft
        case transform, bodyScale, bodyPattern, pathPattern, pointPattern, bodyMirror, bodySplit, bodyInstance, fittedPart, thread, leadScrew, matchingNut, socketHeadFastener, spurGear, gearRack, helicalCoil, sheetMetal
        case repeatFeature, stepImport, open, save
    }
    public enum Phase: String { case solve, evaluate, read, write }
    public enum Code: String { case badInput, missingReference, kernel, file, solver }
    private static let log = Logger(subsystem: "org.maccad.app", category: "commands")
    public static func failure(_ command: Command, _ phase: Phase, _ code: Code) {
        log.error("command=\(command.rawValue, privacy: .public) phase=\(phase.rawValue, privacy: .public) code=\(code.rawValue, privacy: .public)")
    }
}

public enum FeatureState: Equatable, Sendable {
    case valid, suppressed, failed(String), blocked(String)
    public var message: String? {
        switch self { case .failed(let message), .blocked(let message): message; default: nil }
    }
    public var title: String {
        switch self { case .valid: "Valid"; case .suppressed: "Suppressed"; case .failed: "Failed"; case .blocked: "Blocked" }
    }
}

/// The exact reference or earlier consumer responsible for a blocked feature.
public struct BlockingReference: Equatable, Sendable {
    public enum Reason: Equatable, Sendable { case unavailableInput, consumedBody, missingReference }
    public let featureID: CADID, field: ModelInputError.Field, reason: Reason
    public init(featureID: CADID, field: ModelInputError.Field, reason: Reason) {
        self.featureID = featureID; self.field = field; self.reason = reason
    }
}

public struct EvaluatedBody: Identifiable, Sendable {
    public let version: BodyVersion, scene: SolidScene, rgba: [Double]?
    public init(version: BodyVersion, scene: SolidScene, rgba: [Double]? = nil) {
        self.version = version; self.scene = scene; self.rgba = rgba
    }
    public var id: CADID { version.bodyId }
}

public struct EvaluatedSketch: Sendable {
    public let supportFrame: SketchFrame, frame: SketchFrame, solution: SketchSolution
}

public struct ResolvedAxisMove: Sendable {
    public let pivot: SIMD3<Double>, rotation: simd_quatd, translation: SIMD3<Double>
}

/// Native material removed from one explicitly selected body in a multi-body Cut or Hole.
public struct ScopedCutRemoval: Sendable {
    public let target: BodyVersion, removedVolume: Double, patternDiagnostics: CutPatternDiagnostics?
    public var bodyID: CADID { target.bodyId }
}

/// A connected profile Join proved against the union of every selected stock body.
public struct ScopedJoinResult: Sendable {
    public let primary: BodyVersion, absorbed: [BodyVersion], addedVolume: Double
}

public struct FeatureRepeatResult: Sendable {
    public let target: BodyVersion
    /// Zero-based pattern ordinals with new material change. Index zero is the existing source.
    public let positions: Set<Int>, volumeChange: Double
}

public enum BodyCopyPlacement: Sendable {
    case move(rotation: simd_quatd, translation: SIMD3<Double>)
    case reflection(origin: SIMD3<Double>, normal: SIMD3<Double>)
}

/// An operand placed by a Join Source body feature before it is fused into the result.
public struct JoinedBodyCopy: Sendable {
    public let key: String, label: String, placement: BodyCopyPlacement, solid: Solid
}

private extension BodyPatternParameters.Placement {
    var bodyPlacement: BodyCopyPlacement {
        switch motion {
        case .rigid(let move):
            let angles = move.rotation
            let rotation = simd_quatd(angle: angles.z, axis: SIMD3(0, 0, 1))
                * simd_quatd(angle: angles.y, axis: SIMD3(0, 1, 0))
                * simd_quatd(angle: angles.x, axis: SIMD3(1, 0, 0))
            return .move(rotation: rotation, translation: move.translation)
        case .oriented(let rotation, let translation):
            return .move(rotation: rotation, translation: translation)
        case .rotate(let origin, let normal, let angle):
            let rotation = simd_quatd(angle: angle.remainder(dividingBy: 2 * .pi), axis: simd_normalize(normal))
            return .move(rotation: rotation, translation: origin - rotation.act(origin))
        }
    }
}

public struct ResolvedFaceMove: Sendable {
    public let rotation: simd_quatd, translation: SIMD3<Double>
    init(rotation: simd_quatd, translation: SIMD3<Double>) { self.rotation = rotation; self.translation = translation }

    fileprivate init(moving: (centroid: SIMD3<Double>, normal: SIMD3<Double>),
                     fixed: (centroid: SIMD3<Double>, normal: SIMD3<Double>),
                     alignment: RigidTransform.FaceAlignment) {
        let from = simd_normalize(moving.normal), fixedNormal = simd_normalize(fixed.normal)
        let to = alignment.normalRelation == .opposed ? -fixedNormal : fixedNormal
        let cross = simd_cross(from, to), sine = simd_length(cross), cosine = simd_dot(from, to)
        let facing: simd_quatd
        if sine > 1e-12 {
            facing = simd_quatd(angle: atan2(sine, cosine), axis: cross / sine)
        } else if cosine >= 0 {
            facing = simd_quatd(real: 1, imag: .zero)
        } else {
            // At a half turn there is no unique shortest axis. Choose the
            // projection of world X, or Y if X is parallel to the face normal.
            let x = SIMD3<Double>(1, 0, 0) - from.x * from
            let tangent = simd_length(x) >= 1e-6 ? x : SIMD3<Double>(0, 1, 0) - from.y * from
            facing = simd_quatd(angle: .pi, axis: simd_normalize(tangent))
        }
        rotation = simd_normalize(simd_quatd(angle: alignment.twist, axis: fixedNormal) * facing)
        translation = fixed.centroid + alignment.gap * fixedNormal - rotation.act(moving.centroid)
    }
}

public struct PartEvaluation: Sendable {
    private final class DerivedCache: @unchecked Sendable {
        struct State: Sendable {
            var assembledBodies: [EvaluatedBody]?
            var visibleAssembledBodies: [EvaluatedBody]?
            var encodedManifest: Data?
            var inventory: PartsList?
            var survey: AssemblyInterference.Survey?
        }
        private let state = OSAllocatedUnfairLock<State>(initialState: State())
        var isPopulated: Bool {
            state.withLock {
                $0.assembledBodies != nil || $0.visibleAssembledBodies != nil || $0.encodedManifest != nil ||
                $0.inventory != nil || $0.survey != nil
            }
        }

        private func cached<T: Sendable>(_ build: () throws -> T,
                                         read: @Sendable (State) -> T?,
                                         store: @Sendable (inout State, T) -> Void) rethrows -> T {
            if let existing = state.withLock({ read($0) }) { return existing }
            let built = try build()
            return state.withLock { s in
                if let existing = read(s) { return existing }
                store(&s, built)
                return built
            }
        }
        func assembledBodies(_ build: () -> [EvaluatedBody]) -> [EvaluatedBody] {
            cached(build, read: { $0.assembledBodies }, store: { $0.assembledBodies = $1 })
        }
        func visibleAssembledBodies(_ build: () -> [EvaluatedBody]) -> [EvaluatedBody] {
            cached(build, read: { $0.visibleAssembledBodies }, store: { $0.visibleAssembledBodies = $1 })
        }
        func inventory(_ build: () -> PartsList) -> PartsList {
            cached(build, read: { $0.inventory }, store: { $0.inventory = $1 })
        }
        func survey() -> AssemblyInterference.Survey? { state.withLock { $0.survey } }
        func storeSurvey(_ result: AssemblyInterference.Survey) { state.withLock { $0.survey = result } }
        func encodedManifest(_ build: () throws -> Data) throws -> Data {
            try cached(build, read: { $0.encodedManifest }, store: { $0.encodedManifest = $1 })
        }
    }

    private var derivedCache = DerivedCache()
    func cachedInventory(_ build: () -> PartsList) -> PartsList { derivedCache.inventory(build) }
    var assembledSurvey: AssemblyInterference.Survey? { derivedCache.survey() }
    func rememberAssembledSurvey(_ result: AssemblyInterference.Survey) { derivedCache.storeSurvey(result) }

    private mutating func invalidateDerivedCache() {
        // Even an empty cache can be filled later by another snapshot.
        // Only reuse it while this evaluation is its sole owner.
        if !isKnownUniquelyReferenced(&derivedCache) || derivedCache.isPopulated {
            derivedCache = DerivedCache()
        }
    }

    /// Shared by metadata-only commits that keep the resolved model and feature results.
    public fileprivate(set) var evaluationID = UUID()
    public fileprivate(set) var package: PartPackage { didSet { invalidateDerivedCache() } }
    public fileprivate(set) var states: [CADID: FeatureState] = [:], parameterBlockedFeatures: Set<CADID> = []
    public fileprivate(set) var sketches: [CADID: EvaluatedSketch] = [:]
    public fileprivate(set) var holeLayoutFrames: [CADID: SketchFrame] = [:], holeOutwardNormals: [CADID: SIMD3<Double>] = [:]
    public fileprivate(set) var holeEndPlanes: [CADID: (origin: SIMD3<Double>, normal: SIMD3<Double>)] = [:]
    /// Zero-based authored positions with proved material removal on each grouped Hole output.
    public fileprivate(set) var holeCutPositionOffsets: [BodyVersion: Set<Int>] = [:]
    public fileprivate(set) var repeatSourceFrames: [CADID: SketchFrame] = [:], repeatResults: [CADID: [FeatureRepeatResult]] = [:]
    public fileprivate(set) var patternCutDiagnostics: [CADID: CutPatternDiagnostics] = [:]
    public fileprivate(set) var scopedCutRemovals: [CADID: [ScopedCutRemoval]] = [:], scopedJoinResults: [CADID: ScopedJoinResult] = [:]
    fileprivate var patternPlacements: [CADID: [CADID: BodyCopyPlacement]] = [:]
    public fileprivate(set) var bodyPatternFrames: [CADID: SketchFrame] = [:]
    fileprivate var bodyMirrorPlanes: [CADID: (origin: SIMD3<Double>, normal: SIMD3<Double>)] = [:]
    fileprivate var bodySplitPlanes: [CADID: (origin: SIMD3<Double>, normal: SIMD3<Double>)] = [:]
    /// The copy operands of each valid Join Source feature, in fuse order.
    public fileprivate(set) var joinedBodyCopies: [CADID: [JoinedBodyCopy]] = [:]
    public fileprivate(set) var resolvedFaceMoves: [CADID: ResolvedFaceMove] = [:], resolvedAxisMoves: [CADID: ResolvedAxisMove] = [:]
    public fileprivate(set) var resolvedBodyScalePivots: [CADID: SIMD3<Double>] = [:]
    public fileprivate(set) var active: [CADID: BodyVersion] = [:] { didSet { invalidateDerivedCache() } }
    public fileprivate(set) var versions: [BodyVersion: EvaluatedBody] = [:] { didSet { invalidateDerivedCache() } }
    public fileprivate(set) var assembly = AssemblyPose.empty { didSet { invalidateDerivedCache() } }
    private var authoredPlacements: [BodyVersion: AssemblyRigidPose] = [:]
    private var componentWorldBodies: [BodyVersion: EvaluatedBody] = [:] { didSet { invalidateDerivedCache() } }
    private var fittedPartFeatures: [CADID] = [] { didSet { invalidateDerivedCache() } }
    fileprivate(set) var geometryFailures: [CADID: GeometryFailure] = [:]
    private var consumers: [BodyVersion: CADID] = [:], featureIndices: [CADID: Int]
    private var profileConsumers: [CADID: [CADID]] = [:], componentPoses: [CADID: AssemblyRigidPose] = [:]

    public init(package: PartPackage) {
        self.package = package
        featureIndices = Dictionary(minimumCapacity: package.manifest.features.count)
        for (index, feature) in package.manifest.features.enumerated() {
            featureIndices[feature.id] = index
            for case .profile(let id) in feature.inputs where feature.splitSketchPlane != id {
                profileConsumers[id, default: []].append(feature.id)
            }
        }
        for component in package.manifest.components {
            if let placement = component.placement { componentPoses[component.id] = placement.rigidPose }
        }
    }
    mutating func reidentify(_ id: CADID) { package.manifest.reidentify(id) }
    mutating func setRevision(_ revision: UInt64) { package.manifest.revision = revision }
    mutating func setParameterMetadata(_ manifest: PartManifest) { package.manifest = manifest }
    // Metadata-only edits rename or add unplaced components. Placement changes require reevaluation.
    mutating func setComponents(_ components: [PartComponent]) { package.manifest.components = components }
    mutating func setAssemblyDrawing(_ layout: AssemblyDrawingSettings?) { package.manifest.assemblyDrawing = layout }
    mutating func setShopDrawing(_ settings: ShopDrawingSettings) throws { try package.manifest.setShopDrawing(settings) }
    mutating func setSavedCameraViews(_ views: [SavedCameraView]) { package.manifest.setSavedCameraViews(views) }
    mutating func setDefinitions(_ definitions: [ManufacturingDefinition]) throws {
        package.manifest.savedDefinitions = definitions.isEmpty ? nil : definitions
        try package.manifest.validate()
    }

    mutating func setDesignChecks(_ checks: SavedDesignChecks?) { package.manifest.designRequirements = checks }
    mutating func setMotorDrive(_ drive: MotorDrive?) { package.manifest.motorDrive = drive }
    mutating func setExplodedView(_ layout: ExplodedViewLayout?) { package.manifest.explodedView = layout }
    mutating func setBodyVisibility(_ shown: Bool, for ids: Set<CADID>) -> Bool { updateActiveBodies(ids, field: \.visible, value: shown, requireAll: false) }
    mutating func setFaceFinish(_ finish: BodyAppearancePreset?, on id: CADID, reference: String) throws -> Bool {
        guard var body = package.manifest.bodies.first(where: { $0.id == id }) else { return false }
        body.faceFinishes[reference] = finish
        try body.validateFaceFinishes()
        return updateActiveBodies([id], field: \.faceFinishes, value: body.faceFinishes)
    }
    mutating func setFaceFinishes(_ finishes: [String: BodyAppearancePreset], on id: CADID) -> Bool {
        updateActiveBodies([id], field: \.faceFinishes, value: finishes)
    }
    mutating func setBodyAppearance(_ appearance: BodyAppearancePreset, for ids: Set<CADID>) -> Bool { updateActiveBodies(ids, field: \.appearance, value: appearance) }
    mutating func setProcurement(_ value: PartProcurement?, for ids: Set<CADID>) throws -> Bool {
        try value?.validate()
        guard !ids.isEmpty, ids.allSatisfy({ active[$0] != nil }) else {
            throw SketchError.invalid("Choose active bodies for the order.")
        }
        // Updating the price of a row representing several casters must not
        // turn all of their individual solids into independent purchases.
        var records = package.manifest.bodies
        var changed = false
        for index in records.indices where ids.contains(records[index].id) {
            let old = records[index].procurement
            var next = value
            if value?.source == .buy, value?.group == nil { next?.group = old?.group }
            if next != old {
                records[index].procurement = next
                changed = true
            }
        }
        if changed { package.manifest.bodies = records }
        return changed
    }
    mutating func setBodyDensity(_ densityKgM3: Double?, for ids: Set<CADID>) throws -> Bool {
        try BodyRecord.validateDensity(densityKgM3)
        return updateActiveBodies(ids, field: \.densityKgM3, value: densityKgM3)
    }
    private mutating func updateActiveBodies<Value: Equatable>(_ ids: Set<CADID>, field: WritableKeyPath<BodyRecord, Value>,
                                                               value: Value, requireAll: Bool = true) -> Bool {
        guard !ids.isEmpty, !requireAll || ids.allSatisfy({ active[$0] != nil }) else { return false }
        var records = package.manifest.bodies
        var changed = false
        for index in records.indices {
            let record = records[index]
            guard ids.contains(record.id), requireAll || active[record.id] != nil, record[keyPath: field] != value else { continue }
            records[index][keyPath: field] = value; changed = true
        }
        if changed { package.manifest.bodies = records }
        return changed
    }
    func feature(id: CADID) -> Feature? { featureIndices[id].map { package.manifest.features[$0] } }

    public var bodies: [EvaluatedBody] { package.manifest.bodies.compactMap { active[$0.id].flatMap { versions[$0] } } }
    public var visibleBodies: [EvaluatedBody] { package.manifest.bodies.compactMap { $0.visible ? active[$0.id].flatMap { versions[$0] } : nil } }

    public var fitFollowLinks: [FittedPartFollowLink] {
        fittedPartFeatures.compactMap { id in
            guard let feature = feature(id: id), case .fittedPart(let fit) = feature.parameters, fit.followsSource,
                  case .target(let source)? = feature.inputs.first, let body = feature.outputs.first?.bodyId else { return nil }
            return FittedPartFollowLink(featureID: feature.id, source: source, child: BodyVersion(body, feature.id))
        }
    }

    public func authoredPlacement(for version: BodyVersion) -> AssemblyRigidPose {
        authoredPlacements[version] ?? .identity
    }

    public func componentPlacement(for version: BodyVersion) -> AssemblyRigidPose {
        guard !componentPoses.isEmpty else { return .identity }
        return componentPose(feature(id: version.featureId)?.componentID)
    }

    private func componentPose(_ id: CADID?) -> AssemblyRigidPose {
        guard let owner = id ?? package.manifest.components.first?.id else { return .identity }
        return componentPoses[owner] ?? .identity
    }

    public func relativeComponentPlacement(from source: BodyVersion, to componentID: CADID?) -> AssemblyRigidPose {
        guard !componentPoses.isEmpty else { return .identity }
        let manifest = package.manifest
        let sourceID = manifest.normalizedComponentOwner(feature(id: source.featureId)?.componentID)
        let destinationID = manifest.normalizedComponentOwner(componentID)
        guard sourceID != destinationID else { return .identity }
        return componentPose(destinationID).inverse.composed(with: componentPose(sourceID))
    }

    public func worldAuthoredPlacement(for version: BodyVersion) -> AssemblyRigidPose {
        componentPlacement(for: version).composed(with: authoredPlacement(for: version))
    }

    public func placementFromComponentLocal(for version: BodyVersion) -> AssemblyRigidPose {
        let overlay = active[version.bodyId] == version ? assembly.placements[version.bodyId] : nil
        return (overlay ?? .identity).composed(with: componentPlacement(for: version))
    }

    public func componentBody(_ version: BodyVersion) -> EvaluatedBody? {
        componentWorldBodies[version] ?? versions[version]
    }

    fileprivate mutating func placeComponentBodies(reusing previous: PartEvaluation?, using geometry: GeometryService) async throws {
        guard !componentPoses.isEmpty else { return }
        for record in package.manifest.bodies {
            try Task.checkCancellation()
            guard let version = active[record.id], let body = versions[version] else { continue }
            let placement = componentPlacement(for: version)
            guard !placement.isIdentity else { continue }
            if let previous, let placed = previous.componentWorldBodies[version],
               previous.versions[version]?.scene.solid === body.scene.solid, placed.rgba == body.rgba,
               placement.exactlyMatches(previous.componentPlacement(for: version)) {
                componentWorldBodies[version] = placed
            } else {
                componentWorldBodies[version] = try await placement.placed(
                    body, using: geometry, volumeFailure: "Moving the component could not preserve the exact solid volume.")
            }
        }
    }

    fileprivate func hasSameComponentOperands(as previous: PartEvaluation, for feature: Feature, old: Feature) -> Bool {
        if componentPoses.isEmpty && previous.componentPoses.isEmpty { return true }
        for (index, input) in feature.inputs.enumerated() where feature.permitsExternalComponentInput(input, at: index) {
            if case .projectedEdge(_, _, let id) = input, case .sketch(let sketch) = feature.parameters,
               !sketch.worldProjectedEdgeIDs.contains(id) { continue }
            if case .fittedPart(let parameters) = feature.parameters, !parameters.followsSource { continue }
            guard let source = input.bodyVersion else { continue }
            let newPose = relativeComponentPlacement(from: source, to: feature.componentID)
            let oldPose = previous.relativeComponentPlacement(from: source, to: old.componentID)
            guard newPose.exactlyMatches(oldPose) else { return false }
        }
        return true
    }

    public func leadScrewParameters(for version: BodyVersion) -> LeadScrewParameters? {
        guard versions[version] != nil, let row = feature(id: version.featureId), case .leadScrew(let parameters) = row.parameters
        else { return nil }
        return parameters
    }

    public func resolvedPlacement(for version: BodyVersion) -> AssemblyRigidPose {
        placementFromComponentLocal(for: version).composed(with: authoredPlacement(for: version))
    }

    public func fittedPartPlacement(for featureID: CADID) -> AssemblyRigidPose? {
        guard let feature = feature(id: featureID), case .fittedPart = feature.parameters,
              let id = feature.outputs.first?.bodyId, active[id] != nil,
              assembly.fittedDiagnostics[featureID] == nil else { return nil }
        let version = BodyVersion(id, featureID)
        return (assembly.placements[id] ?? .identity).composed(with: worldAuthoredPlacement(for: version))
    }

    public func fittedPartFollowsSource(_ bodyID: CADID) -> Bool {
        guard active[bodyID] != nil else { return false }
        return fitFollowLinks.contains { $0.child.bodyId == bodyID }
    }

    /// Placement endpoints require a joint, drive, or fitted-part edit to retain their relationship.
    public var bodyGroupMoveRestrictedIDs: Set<CADID> {
        var bodies = Set(assembly.placements.keys)
        for joint in package.manifest.assemblyJoints { bodies.formUnion([joint.parent.bodyID, joint.child.bodyID]) }
        for drive in package.manifest.screwDrives { bodies.formUnion([drive.shaft.bodyID, drive.nut.bodyID]) }
        for link in fitFollowLinks where active[link.child.bodyId] != nil {
            bodies.formUnion([link.source.bodyId, link.child.bodyId])
        }
        return bodies
    }

    /// Final assembly placement stays separate from the cached authored history.
    public func assembledBody(_ version: BodyVersion) -> EvaluatedBody? {
        if active[version.bodyId] == version {
            if let posed = assembly.bodies[version.bodyId] { return posed }
            if !assembly.fittedDiagnostics.isEmpty, fitFollowLinks.contains(where: {
                $0.child.bodyId == version.bodyId && assembly.fittedDiagnostics[$0.featureID] != nil
            }) { return nil }
        }
        return componentBody(version)
    }

    public var assembledBodies: [EvaluatedBody] {
        derivedCache.assembledBodies {
            package.manifest.bodies.compactMap { active[$0.id].flatMap(assembledBody) }
        }
    }

    /// Cached JSON bytes of `package.manifest` for read-only inspection calls.
    public func encodedManifestJSON() throws -> Data {
        try derivedCache.encodedManifest { try JSONEncoder().encode(package.manifest) }
    }

    /// A failed edit can leave the last valid solid visible. Reports about the
    /// whole design must distinguish that fallback from a complete rebuild.
    public var featureRebuildIssue: String? {
        guard package.manifest.features.contains(where: { $0.enabled && states[$0.id] != .valid }) else { return nil }
        return "One or more enabled features could not be rebuilt."
    }

    public var rebuildIssues: [String] {
        var reasons = [String]()
        if let featureRebuildIssue { reasons.append(featureRebuildIssue) }
        if !assembly.diagnostics.isEmpty || !assembly.fittedDiagnostics.isEmpty || !assembly.screwDriveDiagnostics.isEmpty {
            reasons.append("One or more assembly relationships could not be resolved.")
        }
        return reasons
    }

    public var visibleAssembledBodies: [EvaluatedBody] {
        // Only persisted visibility belongs to the evaluation. Isolation and
        // temporary hiding are applied by each window after this lookup.
        derivedCache.visibleAssembledBodies {
            let records = package.manifest.bodies
            if records.allSatisfy(\.visible) { return assembledBodies }
            return records.compactMap { $0.visible ? active[$0.id].flatMap(assembledBody) : nil }
        }
    }

    /// Follows a produced copy to the exact source version and applied placement.
    public func independentBodyCopy(_ version: BodyVersion, producedBy producer: Feature)
        -> (source: BodyVersion, placement: BodyCopyPlacement)? {
        guard version.featureId == producer.id, states[producer.id] == .valid, versions[version] != nil,
              let feature = feature(id: producer.id), case .target(let source)? = feature.inputs.first,
              source.bodyId != version.bodyId, versions[source] != nil else { return nil }
        // Only published copies have entries. Dormant slots retain their IDs but no placement.
        if let placement = patternPlacements[feature.id]?[version.bodyId] { return (source, placement) }
        let outputs = feature.outputs.filter { $0.bodyId == version.bodyId }
        guard outputs.count == 1, let output = outputs.first, output.disposition == .create else { return nil }

        switch feature.parameters {
        case .bodyMirror(let parameters) where parameters.result == .newBody:
            guard output.provenanceKey == "mirror/\(source.bodyId)", let plane = bodyMirrorPlanes[producer.id] else { return nil }
            return (source, .reflection(origin: plane.origin, normal: plane.normal))
        case .bodyInstance:
            guard output.provenanceKey == Feature.bodyInstanceOutputKey(for: source.bodyId),
                  let move = resolvedAxisMoves[producer.id] else { return nil }
            return (source, .move(rotation: move.rotation, translation: move.translation))
        default: return nil
        }
    }

    /// Source and retained half-space of a published split result, including historical versions.
    public func splitSide(_ version: BodyVersion)
        -> (source: BodyVersion, origin: SIMD3<Double>, inward: SIMD3<Double>)? {
        guard states[version.featureId] == .valid, versions[version] != nil,
              let feature = feature(id: version.featureId), case .bodySplit(let parameters) = feature.parameters,
              case .target(let source)? = feature.inputs.first, versions[source] != nil,
              let plane = bodySplitPlanes[feature.id], consumers[source] == feature.id,
              let output = feature.outputs.first(where: { $0.bodyId == version.bodyId }) else { return nil }
        switch output.disposition {
        case .update:
            guard parameters.result != .keepPositive, version.bodyId == source.bodyId,
                  output.provenanceKey == "target/\(source.bodyId)" else { return nil }
            return (source, plane.origin, -plane.normal)
        case .create:
            guard parameters.result != .keepNegative, version.bodyId != source.bodyId,
                  output.provenanceKey == BodySplitParameters.positiveOutputKey(for: source.bodyId) else { return nil }
            return (source, plane.origin, plane.normal)
        }
    }

    public func blockedInput(for feature: CADID) -> ModelInputError? {
        guard case .blocked = states[feature], let failure = geometryFailures[feature], !failure.fields.isEmpty else { return nil }
        return ModelInputError(failure.message, fields: failure.fields)
    }

    /// The source sketch and affected curves of a failed Extrude, Cut, or Revolve.
    public func invalidProfile(for id: CADID) -> (sketch: CADID, failure: GeometryFailure)? {
        guard case .failed = states[id], let feature = feature(id: id),
              case .profile(let sketch)? = feature.inputs.first, sketches[sketch] != nil,
              let failure = geometryFailures[id], failure.fields.contains(.profile),
              !failure.affectedSketchEntities.isEmpty else { return nil }
        switch feature.parameters {
        case .extrude, .revolve: return (sketch, failure)
        default: return nil
        }
    }

    public func holeSketchCenterIssue(for id: CADID) -> ModelInputError? {
        guard let feature = feature(id: id), case .hole(let hole) = feature.parameters,
              let centers = hole.sketchCenters, let failure = geometryFailures[id], failure.fields.contains(.profile),
              let index = failure.inputIndex, centers.indices.contains(index) else { return nil }
        let key = centers[index].description
        guard failure.affectedSketchEntities.contains(key) else { return nil }
        return ModelInputError(failure.message, fields: failure.fields, subshapeKey: key)
    }

    /// Zero-based position of the input identified in the blocked input's role.
    public func blockedInputIndex(for feature: CADID) -> Int? {
        guard case .blocked = states[feature] else { return nil }
        return geometryFailures[feature]?.inputIndex
    }

    public func blockingReference(for feature: CADID) -> BlockingReference? {
        guard case .blocked = states[feature] else { return nil }
        return geometryFailures[feature]?.blockingReference
    }

    /// Follows the recorded blocker at each step, including a terminal deleted producer.
    public func blockingPath(for feature: CADID) -> [BlockingReference] {
        var path: [BlockingReference] = [], visited: Set<CADID> = [feature], current = feature
        while let reference = blockingReference(for: current), visited.insert(reference.featureID).inserted {
            path.append(reference); current = reference.featureID
        }
        return path
    }

    public var upstreamFailures: [BodyVersion: [Feature]] {
        guard states.values.contains(where: { $0.message != nil }) else { return [:] }
        var result: [BodyVersion: [Feature]] = [:]
        for (position, feature) in package.manifest.features.enumerated() where states[feature.id]?.message != nil {
            for case .target(let target) in feature.inputs {
                guard let retained = active[target.bodyId] else { continue }
                if retained == target || (versions[target] == nil && (featureIndices[retained.featureId] ?? .max) < (featureIndices[target.featureId] ?? position)) {
                    result[retained, default: []].append(feature)
                }
            }
        }
        return result
    }

    public var parameterBlockedBodyVersions: Set<BodyVersion> {
        guard !parameterBlockedFeatures.isEmpty else { return [] }
        return Set(upstreamFailures.compactMap { version, features in
            features.contains { parameterBlockedFeatures.contains($0.id) } ? version : nil
        })
    }

    /// The editable bodies available to a feature at its place in the history.
    public func bodies(before featureID: CADID) -> [EvaluatedBody] {
        guard let boundary = featureIndices[featureID] else { return bodies }
        var available: [CADID: EvaluatedBody] = [:]
        for feature in package.manifest.features[..<boundary] where states[feature.id] == .valid {
            for updated in feature.updatedTargets { available[updated.bodyId] = nil }
            for consumed in feature.consumedOperands { available[consumed.bodyId] = nil }
            for output in feature.outputs {
                if let body = versions[BodyVersion(output.bodyId, feature.id)] { available[output.bodyId] = body }
            }
        }
        return package.manifest.bodies.compactMap { available[$0.id] }
    }

    /// The live, explicitly descended stocks of a supported earlier operation, in source order.
    public func repeatTargetVersions(source: CADID, mode: FeatureRepeatParameters.Mode,
                                     before: CADID? = nil) throws -> [BodyVersion] {
        guard let feature = feature(id: source), states[source] == .valid,
              let index = featureIndices[source], before.flatMap({ featureIndices[$0] }).map({ index < $0 }) ?? true else {
            throw GeometryFailure.unavailableInput("Choose an available earlier Hole or Extrude as the repeat source.",
                                                   producer: source, field: .profile)
        }
        guard feature.repeatSourceMode == mode else {
            throw GeometryFailure(.reference, "Choose a source operation with the original Cut or Join mode and a supported depth.",
                                  fields: .profile, blockingReference: .init(featureID: source, field: .profile, reason: .missingReference))
        }
        let available = before.map { Dictionary(uniqueKeysWithValues: bodies(before: $0).map { ($0.id, $0.version) }) } ?? active
        let targets = try feature.outputs.enumerated().map { offset, output in
            let original = BodyVersion(output.bodyId, source)
            guard output.disposition == .update, versions[original] != nil, let target = available[output.bodyId],
                  followsRepeatSource(target, from: original) else {
                throw GeometryFailure(.reference, "Repeat stock \(offset + 1) no longer follows the selected source. Move the repeat earlier or repair the source.",
                                      fields: .target, inputIndex: offset,
                                      blockingReference: .init(featureID: source, field: .target, reason: .missingReference))
            }
            return target
        }
        guard !targets.isEmpty else {
            throw GeometryFailure.unavailableInput("The selected source has no published stock to repeat.", producer: source, field: .profile)
        }
        _ = try repeatPlacement(from: source, to: targets)
        return targets
    }

    /// Source plane as carried by any intervening rigid moves of the stock.
    public func repeatSourceFrame(source: CADID, before: CADID? = nil) -> SketchFrame? {
        guard let seed = feature(id: source), let mode = seed.repeatSourceMode,
              let targets = try? repeatTargetVersions(source: source, mode: mode, before: before),
              let placement = try? repeatPlacement(from: source, to: targets) else { return nil }
        let frame: SketchFrame?
        if case .extrude(let parameters) = seed.parameters, case .profile(let id)? = seed.inputs.first,
           let sketch = sketches[id] {
            frame = try? ExtrudeParameters.startFrame(from: sketch.frame, offset: parameters.startOffset)
        } else { frame = holeLayoutFrames[source] }
        return frame.map { placement.applied(to: $0) }
    }

    /// Drawing diagnostics for new Hole copies. The original is drawn under its source feature.
    public func repeatDrawingCutDiagnostics(for feature: CADID, on stock: BodyVersion? = nil) -> CutPatternDiagnostics? {
        guard let repeatFeature = self.feature(id: feature), case .repeatFeature(let parameters) = repeatFeature.parameters,
              parameters.mode == .cut, let source = repeatFeature.repeatSourceID,
              case .hole? = self.feature(id: source)?.parameters,
              let results = repeatResults[feature], results.map(\.target) == repeatFeature.repeatTargets,
              !results.isEmpty else { return nil }
        let proved: Set<Int>
        if let stock {
            guard let result = results.first(where: { $0.target == stock || BodyVersion($0.target.bodyId, feature) == stock }) else { return nil }
            proved = result.positions
        } else { proved = Set(results.flatMap(\.positions)) }
        guard !proved.isEmpty, proved.isSubset(of: 1..<parameters.count) else { return nil }
        return CutPatternDiagnostics(positionsWithoutMaterial: (2...parameters.count).filter { !proved.contains($0 - 1) },
                                     coincidentPositions: [], omittedPositions: [1])
    }

    private func followsRepeatSource(_ current: BodyVersion, from source: BodyVersion) -> Bool {
        var version = current, visited: Set<BodyVersion> = []
        while version != source {
            guard visited.insert(version).inserted, let writer = feature(id: version.featureId),
                  let prior = writer.updatedTargets.first(where: { $0.bodyId == version.bodyId }) else { return false }
            if case .bodyScale = writer.parameters { return false }
            version = prior
        }
        return true
    }

    fileprivate func repeatPlacement(from source: CADID, to targets: [BodyVersion]) throws -> AssemblyRigidPose {
        var delta: AssemblyRigidPose?
        for (index, target) in targets.enumerated() {
            let original = BodyVersion(target.bodyId, source)
            let current = authoredPlacement(for: target), initial = authoredPlacement(for: original)
            let same = current.rotation.vector == initial.rotation.vector && current.translation == initial.translation
            let composed: AssemblyRigidPose = same ? .identity : current.composed(with: initial.inverse)
            if let first = delta {
                let relative = first.rotation.inverse * composed.rotation
                guard simd_length(relative.imag) <= 1e-10,
                      simd_distance(first.translation, composed.translation) <= 1e-7 else {
                    throw GeometryFailure(.invalidInput, "The source stocks moved separately. Repeat before those moves or place the stocks together.",
                                          fields: .target, inputIndex: index)
                }
            } else { delta = composed }
        }
        return delta ?? .identity
    }

    /// A group ends at the selected operations. Each branch follows its own input
    /// versions, so an unrelated later cut cannot leak in through a shared body ID.
    public struct LibraryFeatureGroup: Sendable {
        public let featureIDs: Set<CADID>
        public let solids: [CADID: BodyVersion]
    }

    public func libraryFeatureGroup(endingAt tips: Set<CADID>) throws -> LibraryFeatureGroup {
        guard !tips.isEmpty else { throw SketchError.invalid("Choose at least one solid feature.") }
        var required = Set<CADID>(), pending = Array(tips)
        var solids: [CADID: BodyVersion] = [:]
        while let id = pending.popLast() {
            try Task.checkCancellation()
            guard required.insert(id).inserted else { continue }
            guard let operation = feature(id: id), states[id] == .valid else {
                throw SketchError.invalid("Repair missing or unavailable features before saving this group.")
            }
            let outputs = operation.outputs.map { BodyVersion($0.bodyId, id) }
            if tips.contains(id), !outputs.contains(where: { versions[$0] != nil }) {
                throw SketchError.invalid("Choose a solid-producing feature. Required sketches are included automatically.")
            }
            pending.append(contentsOf: operation.inputs.compactMap(\.producer))
        }
        for operation in package.manifest.features where required.contains(operation.id) {
            for output in operation.outputs {
                let version = BodyVersion(output.bodyId, operation.id)
                guard versions[version] != nil, consumer(of: version).map(required.contains) != true else { continue }
                guard solids.updateValue(version, forKey: output.bodyId) == nil else {
                    throw SketchError.invalid("Choose compatible stages of each solid.")
                }
            }
        }
        guard !solids.isEmpty else { throw SketchError.invalid("Choose a group that produces a solid.") }
        return LibraryFeatureGroup(featureIDs: required, solids: solids)
    }

    /// Reuse the evaluated historical geometry without rewinding the live document.
    /// Assembly constraints and their final poses belong to the completed model.
    func librarySource(for group: LibraryFeatureGroup) -> PartEvaluation {
        var source = self
        source.active = group.solids
        source.states = states.filter { group.featureIDs.contains($0.key) }
        source.assembly = .empty
        source.package.manifest.clearAssembly()
        source.consumers = consumers.filter { group.featureIDs.contains($0.value) }
        source.fittedPartFeatures = fittedPartFeatures.filter(group.featureIDs.contains)
        return source
    }

    /// A historical view for choosing geometry and profiles before inserting a feature.
    public func historyPrefix(before anchor: CADID) -> PartEvaluation? {
        guard let boundary = featureIndices[anchor] else { return nil }
        let prefix = Array(package.manifest.features[..<boundary])
        var result = self
        result.featureIndices = featureIndices.filter { $0.value < boundary }
        let featureIDs = result.featureIndices.keys
        let createdBodies = Set(prefix.flatMap { $0.outputs.filter { $0.disposition == .create }.map(\.bodyId) })
        let payloadPaths = Set(prefix.flatMap { feature -> [String] in
            if case .importSTEP(_, let parts) = feature.parameters { return parts.map(\.payloadPath) }
            return []
        })
        let featureKeys = Set(featureIDs.map(\.description))
        result.package.manifest.features = prefix
        result.package.manifest.bodies = package.manifest.bodies.filter { createdBodies.contains($0.id) }
        result.package.manifest.sketchVisibility = package.manifest.sketchVisibility.filter { featureKeys.contains($0.key) }
        result.package.manifest.payloads = package.manifest.payloads.filter { payloadPaths.contains($0.path) }
        result.package.geometry = package.geometry.filter { payloadPaths.contains($0.key) }
        result.active = Dictionary(uniqueKeysWithValues: bodies(before: anchor).map { ($0.id, $0.version) })
        result.assembly = .empty
        result.package.manifest.clearAssembly()
        func keep<V>(_ map: inout [CADID: V]) { map = map.filter { featureIDs.contains($0.key) } }
        func keepV<V>(_ map: inout [BodyVersion: V]) { map = map.filter { featureIDs.contains($0.key.featureId) } }
        keep(&result.states); keep(&result.sketches); keep(&result.holeLayoutFrames); keep(&result.holeOutwardNormals)
        keep(&result.holeEndPlanes); keep(&result.repeatSourceFrames); keep(&result.repeatResults); keep(&result.patternCutDiagnostics)
        keep(&result.scopedCutRemovals); keep(&result.scopedJoinResults); keep(&result.patternPlacements); keep(&result.bodyPatternFrames)
        keep(&result.bodyMirrorPlanes); keep(&result.bodySplitPlanes); keep(&result.joinedBodyCopies); keep(&result.resolvedFaceMoves)
        keep(&result.resolvedAxisMoves); keep(&result.resolvedBodyScalePivots); keep(&result.geometryFailures)
        keepV(&result.versions); keepV(&result.authoredPlacements); keepV(&result.holeCutPositionOffsets)
        result.componentWorldBodies = componentWorldBodies.filter { result.active[$0.key.bodyId] == $0.key }
        result.fittedPartFeatures = fittedPartFeatures.filter(featureIDs.contains)
        result.consumers = consumers.filter { featureIDs.contains($0.value) }
        return result
    }

    func consumer(of version: BodyVersion) -> CADID? {
        guard let consumer = consumers[version], states[consumer] == .valid else { return nil }
        return consumer
    }

    public func sketchVisible(_ id: CADID) -> Bool {
        if let preference = package.manifest.sketchVisibility[id.description] { return preference }
        // A history prefix shares the index but contains states only for retained features.
        return profileConsumers[id]?.contains { states[$0] == .valid } != true
    }

    public func sweepPathStation(for section: CADID?, on path: CADID)
        -> (segment: CADID, position: SketchPathEndpoint, distance: Double)? {
        guard let section, sketches[section] != nil,
              let feature = feature(id: section),
              case .sketch(let parameters) = feature.parameters,
              case .pathNormal(let source, let segment, let position)? = feature.inputs.first,
              source == path, position.usesPathDistance, let distance = parameters.pathDistance else { return nil }
        return (segment, position, distance)
    }

    /// The transient route keeps the authored entity IDs for connectivity and geometry lineage.
    public func sweepPathDraft(section: CADID?, path: CADID, startingAt first: CADID?) throws -> SketchDraft? {
        guard var route = sketches[path]?.solution.sketch else { return nil }
        guard let first, let station = sweepPathStation(for: section, on: path),
              station.segment == first else { return route }
        guard let index = route.entities.firstIndex(where: { $0.id == first && SweepParameters.isPathSegment($0) }) else {
            throw GeometryFailure.unavailableInput("The first sweep segment is unavailable. Choose another segment.",
                                                   producer: path, field: .path, inputIndex: 0)
        }
        route.entities[index].curve = try SketchFrame.pathSegment(route.entities[index].curve, at: station.position,
                                                                 distance: station.distance)
        return route
    }

    public func connectedSweepPath(section: CADID?, path: CADID, startingAt first: CADID, near center: Point2)
        throws -> (entities: [CADID], closesAtStation: Bool) {
        if let original = sketches[path]?.solution.sketch,
           let entry = sweepStationEntry(section: section, path: path, first: first, in: original),
           let loop = try? SweepParameters.connectedPath(in: original, startingAt: first, near: entry.point),
           SweepParameters.pathIsClosed(in: original, entities: loop, startingNear: entry.point) {
            return (loop, true)
        }
        guard let draft = try sweepPathDraft(section: section, path: path, startingAt: first) else {
            throw GeometryFailure.unavailableInput("The sweep path is unavailable. Choose another sketch.",
                                                   producer: path, field: .path)
        }
        return (try SweepParameters.connectedPath(in: draft, startingAt: first, near: center), false)
    }

    public func sweepLoopIsClosed(section: CADID?, path: CADID, entities: [CADID]) -> Bool {
        guard let first = entities.first, let draft = sketches[path]?.solution.sketch,
              let entry = sweepStationEntry(section: section, path: path, first: first, in: draft) else { return false }
        return SweepParameters.pathIsClosed(in: draft, entities: entities, startingNear: entry.point)
    }

    private func sweepStationEntry(section: CADID?, path: CADID, first: CADID, in draft: SketchDraft)
        -> (curve: Curve, position: SketchPathEndpoint, point: Point2)? {
        guard let station = sweepPathStation(for: section, on: path), station.segment == first,
              let curve = draft.entities.first(where: { $0.id == first && SweepParameters.isPathSegment($0) })?.curve,
              curve.kind != .circle else { return nil }
        let forward = station.position == .distanceFromStart
        guard let point = curve.point(forward ? .start : .end) else { return nil }
        return (curve, forward ? .start : .end, point)
    }

    fileprivate func sweepLoopSectionFrame(section: CADID, path: CADID, entities: [CADID]) throws -> SketchFrame {
        guard let sectionSketch = sketches[section], let pathSketch = sketches[path], let first = entities.first,
              let entry = sweepStationEntry(section: section, path: path, first: first, in: pathSketch.solution.sketch) else {
            throw GeometryFailure.unavailableInput("A closed Sweep at a distance station needs its section on the first path segment.",
                                                   producer: section, field: .profile)
        }
        guard SweepParameters.pathIsClosed(in: pathSketch.solution.sketch, entities: entities, startingNear: entry.point) else {
            throw GeometryFailure.unavailableInput("The saved Sweep route no longer closes. Repair the path or choose another route.",
                                                   producer: path, field: .path)
        }
        let entryFrame = try SketchFrame.perpendicularToPath(entry.curve, at: entry.position, in: pathSketch.frame)
        let stationFrame = sectionSketch.supportFrame
        // Transport the section to the first junction for OCCT without splitting an authored wall.
        // Preserve the placed sketch's relation to its support so the kernel still checks its fit.
        func rotate(_ vector: SIMD3<Double>) -> SIMD3<Double> {
            simd_dot(vector, stationFrame.xDirection) * entryFrame.xDirection
                + simd_dot(vector, stationFrame.yDirection) * entryFrame.yDirection
                + simd_dot(vector, stationFrame.normal) * entryFrame.normal
        }
        return SketchFrame(origin: entryFrame.origin + rotate(sectionSketch.frame.origin - stationFrame.origin),
                           xDirection: rotate(sectionSketch.frame.xDirection),
                           yDirection: rotate(sectionSketch.frame.yDirection))
    }

    /// Persistent opening faces of a fixed-depth New Body extrusion, including a stock
    /// version that was subsequently consumed by a feature.
    public func shellOpenings(for version: BodyVersion) -> (start: String?, end: String?) {
        guard let stock = shellStock(for: version) else { return (nil, nil) }
        return shellOpenings(for: version, stock: stock)
    }

    public func shellOpeningNormal(_ reference: String, for version: BodyVersion) -> SIMD3<Double>? {
        guard let stock = shellStock(for: version), let mesh = versions[version]?.scene.mesh else { return nil }
        let openings = shellOpenings(for: version, stock: stock)
        let key = mesh.preferredFaceReference(reference)
        let extrusionNormal = stock.direction == .reverse ? -stock.frame.normal : stock.frame.normal
        if key == openings.end { return extrusionNormal }
        if key == openings.start { return -extrusionNormal }
        return nil
    }

    public func shellExtrusionDepth(for version: BodyVersion) -> Double? {
        shellStock(for: version)?.depth
    }

    fileprivate typealias ShellStock = (frame: SketchFrame, output: FeatureOutput, direction: ExtrudeParameters.Direction, depth: Double)

    fileprivate func shellOpenings(for version: BodyVersion, stock: ShellStock) -> (start: String?, end: String?) {
        guard let caps = stock.output.sweepCaps, let mesh = versions[version]?.scene.mesh else { return (nil, nil) }
        let planarKeys = Set(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] })
        func opening(_ cap: String) -> String? {
            let key = mesh.preferredFaceReference(cap)
            return planarKeys.contains(key) ? key : nil
        }
        return (opening(caps.start), opening(caps.end))
    }

    fileprivate func shellStock(for version: BodyVersion) -> ShellStock? {
        guard let producer = feature(id: version.featureId),
              case .extrude(let extrusion) = producer.parameters,
              extrusion.mode == .newBody, extrusion.extent == .distance, extrusion.thinWallThickness == nil,
              case .profile(let profile)? = producer.inputs.first, let sketchFrame = sketches[profile]?.frame,
              let frame = try? ExtrudeParameters.startFrame(from: sketchFrame, offset: extrusion.startOffset),
              let output = producer.outputs.first(where: { $0.bodyId == version.bodyId && $0.disposition == .create }) else {
            return nil
        }
        return (frame, output, extrusion.direction, abs(extrusion.sweepRange(frame: frame, target: nil).distance))
    }

    fileprivate func target(_ version: BodyVersion) throws -> Solid { try targetBody(version).scene.solid }

    fileprivate enum Operand: String {
        case target, tool, source, support, termination
        case holeEnd = "hole end face", revolveAxis = "revolve axis edge"
        var field: ModelInputError.Field {
            switch self {
            case .target, .source: .target; case .tool: .tool
            case .support, .termination: .support; case .holeEnd: .endFace; case .revolveAxis: .axis
            }
        }
    }

    fileprivate func targetBody(_ version: BodyVersion, role: Operand = .target, inputIndex: Int? = nil,
                                label: String? = nil) throws -> EvaluatedBody {
        guard active[version.bodyId] == version, let body = versions[version] else {
            let subject = label ?? "the \(role.rawValue) body version"
            if let consumed = consumers[version], let feature = feature(id: consumed) {
                let message = if case .bodySplit(let split) = feature.parameters, split.result == .keepPositive {
                    "\(feature.name) discarded \(subject) with Keep Positive."
                } else if feature.isScopedProfileJoin, feature.profileJoinTargets.dropFirst().contains(version) {
                    "\(feature.name) absorbed \(subject). Choose an available replacement."
                } else { "\(feature.name) already consumed \(subject)." }
                throw GeometryFailure(.reference, message,
                                      fields: role.field, inputIndex: inputIndex,
                                      blockingReference: .init(featureID: consumed, field: role.field, reason: .consumedBody))
            }
            let fallback = label.map { "Replace \($0). Its body version is unavailable." }
                ?? "The \(role.rawValue) body version is unavailable."
            let message = unavailableBodyMessage(version, fallback: fallback)
            if hasAbsorbedFormerJoinOutput(version) {
                throw GeometryFailure(.reference, message, fields: role.field, inputIndex: inputIndex,
                                      blockingReference: .init(featureID: version.featureId, field: role.field, reason: .consumedBody))
            }
            throw GeometryFailure.unavailableInput(message, producer: version.featureId, field: role.field, inputIndex: inputIndex)
        }
        return body
    }

    fileprivate func unavailableBodyMessage(_ version: BodyVersion, fallback: String) -> String {
        guard states[version.featureId] == .valid, let producer = feature(id: version.featureId) else { return fallback }
        if producer.isScopedProfileJoin, let join = scopedJoinResults[version.featureId], join.primary.bodyId != version.bodyId,
           let name = package.manifest.bodies.first(where: { $0.id == version.bodyId })?.name {
            return hasAbsorbedFormerJoinOutput(version)
                ? "\(producer.name) absorbed \(name) after its primary target changed. Choose an available replacement."
                : "\(producer.name) no longer publishes \(name). Choose an available replacement."
        }
        guard let output = producer.outputs.first(where: { $0.bodyId == version.bodyId }) else { return fallback }
        let mode: String? = switch producer.parameters {
        case .extrude(let p) where output.disposition == .create && p.mode != .newBody: p.mode.title
        case .revolve(let p) where output.disposition == .create && p.mode != .newBody: p.mode.title
        case .sweep(let p) where output.disposition == .create && p.mode != .newBody: p.mode.title
        case .loftOnBody(let p) where output.disposition == .create: p.mode.title
        case .pathPattern(let p) where output.disposition == .create && p.result == .joinSource: p.result.title
        case .pointPattern(let p) where output.disposition == .create && p.result == .joinSource: p.result.title
        case .bodyPattern(let p) where output.disposition == .create && p.result == .joinSource: p.result.title
        case .bodyMirror(let p) where output.disposition == .create && p.result == .joinSource: p.result.title
        case .bodySplit(let p) where p.result == (output.disposition == .create ? .keepNegative : .keepPositive): p.result.title
        default: nil
        }
        guard let mode else { return fallback }
        let name = package.manifest.bodies.first(where: { $0.id == version.bodyId })?.name ?? "The created body"
        return "\(name) is unavailable while \(producer.name) uses \(mode)."
    }

    private func hasAbsorbedFormerJoinOutput(_ version: BodyVersion) -> Bool {
        scopedJoinResults[version.featureId]?.absorbed.contains(where: { $0.bodyId == version.bodyId }) == true
    }

    fileprivate mutating func publish(_ produced: [EvaluatedBody], replacing target: BodyVersion?,
                                      consuming tools: [BodyVersion] = [], by feature: CADID) {
        publish(produced, replacing: target.map { [$0] } ?? [], consuming: tools, by: feature)
    }

    fileprivate mutating func publish(_ produced: [EvaluatedBody], replacing targets: [BodyVersion],
                                      consuming tools: [BodyVersion] = [], by feature: CADID) {
        for version in targets + tools { active[version.bodyId] = nil; consumers[version] = feature }
        for body in produced { versions[body.version] = body; active[body.id] = body.version }
    }

    /// Eligibility does not mutate the evaluation. Only reuse at the original
    /// publication point, after checking active inputs against earlier features.
    fileprivate func canReuse(_ feature: Feature, from previous: PartEvaluation, reused: Set<CADID>) -> Bool {
        guard feature.inputs.allSatisfy({ $0.producer.map(reused.contains) ?? true }),
              let old = previous.feature(id: feature.id), old.enabled,
              previous.states[feature.id] == .valid, old.parameters == feature.parameters,
              old.requiresExplicitTangentEdges == feature.requiresExplicitTangentEdges,
              old.inputs == feature.inputs, old.outputs == feature.outputs else { return false }
        return hasSameComponentOperands(as: previous, for: feature, old: old)
    }

    fileprivate mutating func reuse(_ feature: Feature, from previous: PartEvaluation) -> Bool {
        for input in feature.inputs {
            let requiredVersion: BodyVersion? = switch input {
            case .target(let version), .tool(let version): version
            case .face(let version, _):
                switch feature.parameters {
                case .bodyMirror, .bodySplit, .bodyPattern: version
                case .localFace(let p) where p.operation == .replace: version
                case .transform(let t) where t.faceAlignment != nil: version
                case .extrude(let p) where p.extent == .toFace: version
                case .hole(let p) where p.depth == .toFace: version
                default: nil
                }
            case .edge(let version, _):
                switch feature.parameters {
                case .socketHeadFastener: version
                case .transform(let t) where t.faceAlignment?.referenceKind == .circularEdge: version
                case .revolve(let r) where r.axis == .referenceEdge: version
                default: nil
                }
            default: nil
            }
            if let version = requiredVersion, active[version.bodyId] != version { return false }
        }
        // A spatial path stores its solved inputs in the feature itself.
        // It has no solid output, but is still a reusable dependency.
        if case .spatial(.path) = feature.parameters { states[feature.id] = .valid; return true }
        if case .sketch = feature.parameters {
            guard let solved = previous.sketches[feature.id] else { return false }
            sketches[feature.id] = solved
        } else {
            if case .importSTEP(_, let parts) = feature.parameters,
               !parts.allSatisfy({ package.geometry[$0.payloadPath] == previous.package.geometry[$0.payloadPath] }) { return false }
            let produced = feature.outputs.compactMap { previous.versions[BodyVersion($0.bodyId, feature.id)] }
            guard !produced.isEmpty else { return false }
            if feature.isScopedProfileCut, produced.count != feature.profileCutTargets.count { return false }
            if case .repeatFeature = feature.parameters,
               produced.count != feature.repeatTargets.count || previous.repeatResults[feature.id]?.count != produced.count { return false }
            if feature.isScopedHole || feature.isSketchPlaneHole {
                guard produced.count == feature.holeTargets.count,
                      produced.allSatisfy({ previous.holeCutPositionOffsets[$0.version] != nil }) else { return false }
                for body in produced { holeCutPositionOffsets[body.version] = previous.holeCutPositionOffsets[body.version] }
            }
            if feature.isScopedProfileJoin {
                guard let join = previous.scopedJoinResults[feature.id], produced.count == 1,
                      produced.first?.id == join.primary.bodyId,
                      feature.profileJoinTargets == [join.primary] + join.absorbed else { return false }
            }
            publish(produced, replacing: feature.updatedTargets, consuming: feature.consumedOperands, by: feature.id)
            for body in produced { authoredPlacements[body.version] = previous.authoredPlacements[body.version] }
            if case .fittedPart = feature.parameters { fittedPartFeatures.append(feature.id) }
        }
        func copy<V>(_ dst: inout [CADID: V], _ src: [CADID: V]) { if !src.isEmpty { dst[feature.id] = src[feature.id] } }
        copy(&holeLayoutFrames, previous.holeLayoutFrames); copy(&holeOutwardNormals, previous.holeOutwardNormals)
        copy(&holeEndPlanes, previous.holeEndPlanes); copy(&repeatSourceFrames, previous.repeatSourceFrames)
        copy(&repeatResults, previous.repeatResults); copy(&patternCutDiagnostics, previous.patternCutDiagnostics)
        copy(&scopedCutRemovals, previous.scopedCutRemovals); copy(&scopedJoinResults, previous.scopedJoinResults)
        copy(&patternPlacements, previous.patternPlacements); copy(&bodyPatternFrames, previous.bodyPatternFrames)
        copy(&bodyMirrorPlanes, previous.bodyMirrorPlanes); copy(&bodySplitPlanes, previous.bodySplitPlanes)
        copy(&joinedBodyCopies, previous.joinedBodyCopies); copy(&resolvedFaceMoves, previous.resolvedFaceMoves)
        copy(&resolvedAxisMoves, previous.resolvedAxisMoves); copy(&resolvedBodyScalePivots, previous.resolvedBodyScalePivots)
        states[feature.id] = .valid
        return true
    }

    fileprivate mutating func recordAuthoredPlacements(for featureID: CADID) {
        guard let feature = feature(id: featureID) else { return }
        if case .fittedPart = feature.parameters { fittedPartFeatures.append(featureID) }
        let targets = feature.inputs.compactMap { if case .target(let version) = $0 { version } else { nil } }
        let input = targets.first
        var predecessors: [CADID: BodyVersion] = [:]
        if targets.count > 1 {
            for target in targets where predecessors[target.bodyId] == nil { predecessors[target.bodyId] = target }
        }
        for output in feature.outputs {
            let version = BodyVersion(output.bodyId, featureID)
            guard versions[version] != nil else { continue }
            if case .socketHeadFastener = feature.parameters, let seat = resolvedFaceMoves[featureID] {
                authoredPlacements[version] = AssemblyRigidPose(rotation: seat.rotation, translation: seat.translation)
            } else if case .fittedPart(let fit) = feature.parameters, let input {
                authoredPlacements[version] = fit.fixedPlacement?.pose ?? relativeComponentPlacement(from: input, to: feature.componentID)
                    .composed(with: authoredPlacement(for: input))
            } else if case .matchingNut = feature.parameters, let input, let screw = leadScrewParameters(for: input) {
                authoredPlacements[version] = relativeComponentPlacement(from: input, to: feature.componentID).composed(with:
                    AssemblyRigidPose(rotation: AssemblyRigidPose.identity.rotation, translation: SIMD3(screw.nutRestOffset, 0, 0)))
            } else if case .transform = feature.parameters, let input {
                let placement: AssemblyRigidPose
                if let moved = resolvedAxisMoves[featureID] {
                    placement = AssemblyRigidPose(rotation: moved.rotation, translation: moved.translation)
                } else if let moved = resolvedFaceMoves[featureID] {
                    placement = AssemblyRigidPose(rotation: moved.rotation, translation: moved.translation)
                } else { continue }
                authoredPlacements[version] = placement.composed(with: authoredPlacement(for: input))
            } else if let copy = independentBodyCopy(version, producedBy: feature),
                      case .move(let rotation, let translation) = copy.placement {
                authoredPlacements[version] = AssemblyRigidPose(rotation: rotation, translation: translation)
                    .composed(with: authoredPlacement(for: copy.source))
            } else if output.disposition == .update,
                      let predecessor = input?.bodyId == output.bodyId ? input : predecessors[output.bodyId] {
                authoredPlacements[version] = authoredPlacements[predecessor]
            } else if let input, splitSide(version) != nil {
                authoredPlacements[version] = authoredPlacements[input]
            } else if case .extrude(let p) = feature.parameters, p.mode == .newBody,
                      case .profile(let id)? = feature.inputs.first, let frame = sketches[id]?.frame {
                let basis = simd_double3x3(columns: (frame.xDirection, frame.yDirection, frame.normal))
                authoredPlacements[version] = AssemblyRigidPose(rotation: simd_quatd(basis), translation: frame.origin)
            }
        }
    }

    fileprivate func checkFittedPartDependencies(for feature: Feature) throws {
        guard !fittedPartFeatures.isEmpty else { return }
        if case .transform = feature.parameters, case .target(let target)? = feature.inputs.first,
           fittedPartFollowsSource(target.bodyId) {
            throw GeometryFailure(.invalidInput, "Turn off Follow Source Position before moving the fitted part.",
                                  fields: .target)
        }
        for case .projectedEdge(let target, _, _) in feature.projectedEdgeInputs {
            if fittedPartFollowsSource(target.bodyId) {
                throw GeometryFailure(.invalidInput, "Turn off Follow Source Position before linking sketch projections.",
                                      fields: .support)
            }
        }
        let geometryUpdates = feature.materialChangeTargets + feature.consumedOperands
        guard !geometryUpdates.isEmpty else { return }
        let alteredIDs = Set(geometryUpdates.map(\.bodyId))
        for id in fittedPartFeatures {
            guard let reader = self.feature(id: id), case .target(let source)? = reader.inputs.first,
                  alteredIDs.contains(source.bodyId), let child = reader.outputs.first?.bodyId, active[child] != nil else { continue }
            throw GeometryFailure(.invalidInput, "Insert this source edit before \(reader.name) so its fitted part can rebuild.",
                                  fields: .target)
        }
    }
}

public struct PartEvaluator: Sendable {
    private static let performance = OSSignposter(subsystem: "org.maccad.app", category: "performance")
    public let geometry: GeometryService
    public init(geometry: GeometryService) { self.geometry = geometry }

    public func evaluate(_ package: PartPackage) async throws -> PartEvaluation { try await evaluate(package, reusing: nil) }

    /// Captures overlapping active authored bodies in document order without changing the evaluation.
    /// The recipe contains a profile or Hole layout and the reference axis edge when applicable, with no saved targets.
    public func captureIntersectedProfileTargets(_ feature: Feature, in prefix: PartEvaluation) async throws -> [BodyVersion] {
        try Task.checkCancellation()
        let savedOwner = prefix.package.manifest.normalizedComponentOwner(prefix.feature(id: feature.id)?.componentID)
        let prefix = prefix.historyPrefix(before: feature.id) ?? prefix
        var recipe = feature
        recipe.componentID = recipe.componentID ?? savedOwner
        let manifest = prefix.package.manifest
        if !recipe.expressions.isEmpty {
            recipe.parameters = try recipe.parameters.resolving(recipe.expressions, parameters: manifest.parameterResolution().values,
                                                                  namesByID: manifest.parameterNamesByID)
        }
        if !recipe.isSketchPlaneHole { _ = try recipe.validatedScopedProfileInputs(capturing: true) }
        let owner = manifest.normalizedComponentOwner(recipe.componentID)
        let ownership = manifest.componentOwnership
        try manifest.validateComponentScope(of: recipe, componentIDs: Set(manifest.components.map(\.id)),
                                            knownFeatures: Set(manifest.features.map(\.id)), knownBodies: Set(prefix.active.keys),
                                            ownership: ownership)
        let targets = prefix.bodies.filter { ownership.bodies[$0.id] == owner }
        if case .hole(let parameters) = recipe.parameters, let direction = parameters.sketchDirection {
            guard recipe.enabled, recipe.inputs.count == 1, case .profile(let sketch)? = recipe.inputs.first,
                  let centers = parameters.sketchCenters else {
                throw GeometryFailure(.invalidInput, "Capture requires a sketch-plane Hole with a layout and no saved targets.",
                                      fields: .profile)
            }
            return try await captureSketchHoleTargets(parameters, direction: direction, sketch: sketch, centers: centers,
                                                      candidates: targets, feature: recipe.id, in: prefix)
        }
        let tools: [GeometryService.ExtrudedBody], pattern: CutPattern?, frame: SketchFrame
        switch recipe.parameters {
        case .extrude(let parameters) where parameters.mode != .newBody && parameters.extent != .toFace:
            try parameters.validate()
            let prepared = try extrudeProfile(for: recipe, parameters: parameters, in: prefix)
            frame = prepared.frame
            pattern = parameters.pattern
            tools = try await extrudeProfileTools(prepared.draft, frame: frame, parameters: parameters,
                                                targets: targets.map { $0.scene.properties }, outputs: [])
        case .revolve(let parameters) where parameters.mode != .newBody:
            try parameters.validate()
            let prepared = try await revolveProfileTools(for: recipe, parameters: parameters, in: prefix)
            frame = prepared.frame
            pattern = parameters.pattern
            tools = prepared.solids
        default:
            throw GeometryFailure(.invalidInput, "Capture requires Revolve Join or Cut, Fixed Depth Extrude Join, or a Fixed Depth or Through All Cut.",
                                  fields: .target)
        }
        guard !targets.isEmpty else { return [] }
        let indices = try await geometry.intersectedProfileCutTargetIndices(targets.map { $0.scene.solid },
                                                                           tools: tools.map(\.solid), pattern: pattern, frame: frame)
        try Task.checkCancellation()
        guard indices.count <= Feature.profileCutTargetCount.upperBound else {
            throw GeometryFailure(.invalidInput, "The profile intersects more than \(Feature.profileCutTargetCount.upperBound) bodies. Adjust the profile or pick targets explicitly.",
                                  fields: .target)
        }
        guard indices.allSatisfy(targets.indices.contains), indices == Array(Set(indices)).sorted() else {
            throw GeometryFailure(.kernel, "The native overlap results do not match the candidate bodies.", fields: .target)
        }
        return indices.map { targets[$0].version }
    }

    private func captureSketchHoleTargets(_ parameters: HoleParameters, direction: HoleParameters.SketchDirection,
                                          sketch: CADID, centers: [CADID], candidates: [EvaluatedBody],
                                          feature: CADID, in result: PartEvaluation) async throws -> [BodyVersion] {
        let layout = try sketchHoleLayout(sketch, in: result)
        let locations = try await holeSketchLocations(centers, sketchID: sketch, on: layout, requiringEntry: nil, in: result)
        guard !candidates.isEmpty else { return [] }
        let frame = sketchHoleCutter(on: layout, center: locations[0].center, direction: direction)
        let length = holeCutterLength(parameters, in: frame, targets: candidates.map { $0.scene.properties })
        let cutter = try await geometry.holeTool(parameters, frame: frame, length: length, id: feature)
        let indices = try await geometry.intersectedHoleTargetIndices(candidates.map { $0.scene.solid }, cutter: cutter,
                                                                      at: locations, origin: frame.origin)
        try Task.checkCancellation()
        let limit = HoleParameters.sketchTargetCount.upperBound
        guard indices.count <= limit else {
            throw GeometryFailure(.invalidInput, "The drill intersects more than \(limit) bodies. Adjust the layout or pick stock explicitly.",
                                  fields: .target)
        }
        return indices.map { candidates[$0].version }
    }

    public func captureIntersectedProfileCutTargets(_ feature: Feature, in prefix: PartEvaluation) async throws -> [BodyVersion] {
        try await captureIntersectedProfileTargets(feature, in: prefix)
    }

    private func resolvingReference<T>(from producer: CADID, role: ModelInputError.Field,
                                       _ resolve: () async throws -> T) async throws -> T {
        do { return try await resolve() }
        catch let failure as GeometryFailure where failure.kind == .reference {
            throw failure.identifyingMissingReference(from: producer, fallbackRole: role)
        }
    }

    private func referenceForAlignment(_ key: String, on solid: Solid, producer: CADID,
                                       kind: RigidTransform.FaceAlignment.ReferenceKind, role: ModelInputError.Field)
        async throws -> (centroid: SIMD3<Double>, normal: SIMD3<Double>) {
        do {
            switch kind {
            case .planarFace: return try await geometry.planarFaceCentroid(of: key, on: solid)
            case .circularEdge:
                let circle = try await geometry.circularEdgePlane(solid, key: key)
                return (circle.center, circle.normal)
            }
        } catch let failure as GeometryFailure where failure.kind == .reference
            || (kind == .circularEdge && (failure.kind == .invalidInput || failure.kind == .unsupportedTopology)) {
            let position = role == .support ? "fixed" : "moving", label = kind == .planarFace ? "face" : "circular edge"
            throw GeometryFailure(.reference, "Replace the \(position) \(label). \(failure.message)", fields: role,
                                  blockingReference: .init(featureID: producer, field: role, reason: .missingReference))
        }
    }

    private func fastenerPlacement(_ parameters: SocketHeadFastenerParameters, feature: Feature,
                                   in result: PartEvaluation) async throws -> ResolvedFaceMove? {
        guard let seat = try feature.validatedFastenerSeat(parameters) else { return nil }
        let support = try result.targetBody(seat.version, role: .support)
        let frame: (centroid: SIMD3<Double>, normal: SIMD3<Double>)
        do {
            frame = try await geometry.fastenerSeat(ofEdge: seat.key, on: support.scene.solid)
        } catch let failure as GeometryFailure where failure.kind == .reference || failure.kind == .invalidInput
            || failure.kind == .unsupportedTopology {
            throw GeometryFailure(.reference, "Replace the fastener seat edge. \(failure.message)", fields: .support,
                                  blockingReference: .init(featureID: seat.version.featureId, field: .support, reason: .missingReference))
        }
        let relative = result.relativeComponentPlacement(from: seat.version, to: feature.componentID)
        let fixed = (centroid: relative.point(frame.centroid), normal: relative.rotation.act(frame.normal))
        // The underside of the blank is at the origin, facing down the shaft.
        return ResolvedFaceMove(moving: (.zero, SIMD3(0, 0, -1)), fixed: fixed, alignment: seat.alignment)
    }

    /// Resolve the base plane independently of the sketch's projected edges so a blocked link can be repaired.
    public func sketchSupportFrame(of feature: Feature, in result: PartEvaluation) async throws -> SketchFrame {
        guard case .sketch(let sketch) = feature.parameters else {
            throw GeometryFailure(.invalidInput, "Choose a sketch before resolving its plane.", fields: .support)
        }
        let supports = feature.sketchPlaneInputs
        switch supports.first {
        case .datum(let plane): return SketchFrame(plane)
        case .vertex: return try await vertexSketchFrame(supports: supports, in: result)
        case .face(let version, let key):
            guard let support = result.versions[version] else {
                let fallback = feature.isMidplaneSketch ? "The first midplane support body is unavailable." : "The support body is unavailable."
                throw GeometryFailure.unavailableInput(result.unavailableBodyMessage(version, fallback: fallback),
                                                       producer: version.featureId, field: .support)
            }
            if feature.isMidplaneSketch, case .face(let secondVersion, let secondKey) = supports[1] {
                guard let secondSupport = result.versions[secondVersion] else {
                    throw GeometryFailure.unavailableInput(
                        result.unavailableBodyMessage(secondVersion, fallback: "The second midplane support body is unavailable."),
                        producer: secondVersion.featureId, field: .support)
                }
                let firstPlane = try await resolvingReference(from: version.featureId, role: .support) {
                    try await geometry.plane(ofFace: key, on: support.scene.solid)
                }
                let secondPlane = try await resolvingReference(from: secondVersion.featureId, role: .support) {
                    try await geometry.plane(ofFace: secondKey, on: secondSupport.scene.solid)
                }
                return try GeometryService.midplane(between: firstPlane, and: secondPlane, preserving: sketch.frame).frame
            }
            if feature.isAngledSketch, case .edge(_, let edge) = supports[1], let angle = sketch.planeAngle {
                let hinge = try await resolvingReference(from: version.featureId, role: .support) {
                    try await geometry.faceHinge(face: key, edge: edge, on: support.scene.solid)
                }
                return try hinge.frame(angle: angle)
            }
            let sourceFrame = try await resolvingReference(from: version.featureId, role: .support) {
                try await geometry.frame(of: key, on: support.scene.solid, preserving: sketch.frame)
            }
            if sketch.usesPlacedFaceSupport {
                return result.relativeComponentPlacement(from: version, to: feature.componentID).applied(to: sourceFrame)
            }
            return sourceFrame
        case .pathNormal(let pathID, let entityID, let endpoint):
            guard let path = result.sketches[pathID] else {
                throw GeometryFailure.unavailableInput("The path sketch is unavailable. Select a replacement path.",
                                                       producer: pathID, field: .support)
            }
            guard let entity = path.solution.sketch.entities.first(where: { $0.id == entityID && SweepParameters.isPathSegment($0) }) else {
                throw GeometryFailure(.reference, "The path segment is unavailable. Select a replacement segment.", fields: .support,
                                      blockingReference: .init(featureID: pathID, field: .support, reason: .missingReference))
            }
            return try await resolvingReference(from: pathID, role: .support) {
                do {
                    return try SketchFrame.perpendicularToPath(entity.curve, at: endpoint, in: path.frame,
                                                              circleAngle: sketch.pathAngle, pathDistance: sketch.pathDistance)
                } catch let error as ModelInputError where endpoint.usesPathDistance {
                    throw GeometryFailure(.reference, error.message, fields: .pathDistance)
                }
            }
        default: throw GeometryFailure(.invalidInput, "Select a sketch plane.")
        }
    }

    /// Resolve the ordered, persistent B-rep vertices of a three-point sketch plane.
    public func vertexSketchFrame(supports: [FeatureInput], in result: PartEvaluation) async throws -> SketchFrame {
        let slots = ["origin", "X direction", "plane side"]
        guard supports.count == slots.count else {
            throw GeometryFailure(.invalidInput, "Choose three vertices for the sketch plane.", fields: .vertices)
        }
        var points: [SIMD3<Double>] = []
        for (index, input) in supports.enumerated() {
            let slot = slots[index]
            guard case .vertex(let version, let key) = input, key.isProvenanceKey else {
                throw GeometryFailure(.invalidInput, "Choose a persistent reference for the \(slot) vertex.",
                                      fields: .vertices, inputIndex: index)
            }
            guard let body = result.versions[version] else {
                let message = result.unavailableBodyMessage(version, fallback: "The body for the \(slot) vertex is unavailable.")
                throw GeometryFailure.unavailableInput("\(message) Replace the \(slot) vertex.", producer: version.featureId,
                                                       field: .vertices, inputIndex: index)
            }
            do { points.append(try await geometry.measure(body.scene.solid, key: key, kind: .vertex).1) }
            catch let failure as GeometryFailure where failure.kind == .reference {
                throw GeometryFailure(.reference, "Replace the \(slot) vertex. \(failure.message)", fields: .vertices, inputIndex: index,
                                      blockingReference: .init(featureID: version.featureId, field: .vertices, reason: .missingReference))
            }
        }
        return try SketchFrame.throughVertices(origin: points[0], xDirection: points[1], planeSide: points[2])
    }

    /// A joint edit changes only the assembly overlay. Share the solved feature
    /// history, including component placement, but invalidate presentation caches.
    public func positioning(_ configuration: AssemblyConfiguration, in previous: PartEvaluation) async throws -> PartEvaluation {
        try Task.checkCancellation()
        var result = previous
        try result.package.manifest.setAssemblyConfiguration(configuration)
        guard previous.featureRebuildIssue == nil else {
            // Retry failed features, including fitted links blocked by a previous pose.
            try result.package.manifest.validate()
            return try await evaluate(result.package, reusing: previous)
        }
        try result.package.manifest.validateResolved()
        result.evaluationID = UUID()
        try await solveAssembly(in: &result, reusing: previous)
        return result
    }

    private func solveAssembly(in result: inout PartEvaluation, reusing previous: PartEvaluation?) async throws {
        result.assembly = .empty
        let manifest = result.package.manifest
        guard manifest.mechanism != nil || !manifest.assemblyJoints.isEmpty || !manifest.screwDrives.isEmpty || !result.fitFollowLinks.isEmpty else { return }
        result.assembly = try await AssemblyJoint.solve(manifest.assemblyJoints, in: result, using: geometry, reusing: previous)
        for (id, message) in result.assembly.fittedDiagnostics { result.states[id] = .blocked(message) }
    }

    /// Models often have long runs of independent sketch/body pairs
    /// interleaved with patterns or transforms. Hoist independent datum sketches
    /// and unpinned paths, batch all independent bodies across cores, and keep
    /// every body publication and dependent feature in exact file order.
    private struct BuildPlan {
        var order: [Int] = []
        var batches: [Int: (bodies: [Int], cuts: [Int])] = [:]

        init(_ features: [Feature]) {
            guard features.count >= 8 else { order = Array(features.indices); return }
            var pre: [Int] = [], seq: [Int] = [], bodies: [Int] = []
            var earlierPaths = Set<CADID>(), pendingSeqIDs = Set<CADID>(), pendingReferencedIDs = Set<CADID>()
            func recordSeq(_ index: Int) {
                seq.append(index)
                let feature = features[index]
                pendingSeqIDs.insert(feature.id)
                for input in feature.inputs { if let producer = input.producer { pendingReferencedIDs.insert(producer) } }
            }
            func flush() {
                order.append(contentsOf: pre)
                if bodies.count >= 2 {
                    let cuts = seq.filter {
                        if case .boolean(.cut, _, false) = features[$0].parameters { return true }
                        return false
                    }
                    batches[bodies[0]] = (bodies, cuts)
                }
                order.append(contentsOf: seq)
                pre.removeAll(keepingCapacity: true); seq.removeAll(keepingCapacity: true); bodies.removeAll(keepingCapacity: true)
                pendingSeqIDs.removeAll(keepingCapacity: true); pendingReferencedIDs.removeAll(keepingCapacity: true)
            }
            var i = 0
            while i < features.count {
                let source = features[i]
                if bodies.count >= 1024 { flush() }
                switch source.parameters {
                case .spatial(.surface(let design)) where source.inputs.isEmpty && design.sew == nil:
                    recordSeq(i); bodies.append(i)
                case .spurGear where source.inputs.isEmpty,
                     .socketHeadFastener where source.inputs.isEmpty:
                    recordSeq(i); bodies.append(i)
                case .spatial(.path(let path)):
                    // A pin must see the final state of its supporting surface or sketch,
                    // and a later path must never jump ahead of an earlier consumer that referenced it.
                    if !pendingSeqIDs.isDisjoint(with: path.pinSources) || pendingReferencedIDs.contains(source.id) { flush() }
                    earlierPaths.insert(source.id); pre.append(i)
                case .spatial(.member) where source.inputs.count == 1 && source.inputs[0].producer.map(earlierPaths.contains) == true,
                     .spatial(.loft) where !source.inputs.isEmpty && source.inputs.allSatisfy({
                         if case .featureSource(let id) = $0 { earlierPaths.contains(id) } else { false }
                     }):
                    recordSeq(i); bodies.append(i)
                default:
                    if i + 1 < features.count, Self.isPair(source, features[i + 1]) {
                        if pendingReferencedIDs.contains(source.id) { flush() }
                        pre.append(i); i += 1; recordSeq(i); bodies.append(i)
                    } else { recordSeq(i) }
                }
                i += 1
            }
            flush()
        }

        static func isPair(_ source: Feature, _ output: Feature) -> Bool {
            guard source.inputs.count == 1, case .datum = source.inputs[0],
                  output.inputs.count == 1, case .profile = output.inputs[0],
                  output.inputs[0].producer == source.id else { return false }
            switch (source.parameters, output.parameters) {
            case (.sketch, .extrude(let p)): return p.mode == .newBody && !p.multipleTargets && p.extent != .toFace && p.pattern == nil
            case (.sketch, .revolve(let p)): return p.axis != .referenceEdge && p.mode == .newBody && !p.multipleTargets && p.pattern == nil
            default: return false
            }
        }
    }

    private func loftPaths(for feature: Feature, in result: PartEvaluation,
                           pathPoints: [CADID: [SpatialSketch.Point]] = [:]) throws -> (paths: [SpatialSketch], solved: [[SpatialSketch.Point]?]) {
        var paths = [SpatialSketch](), solved = [[SpatialSketch.Point]?]()
        paths.reserveCapacity(feature.inputs.count)
        solved.reserveCapacity(feature.inputs.count)
        for input in feature.inputs {
            guard case .featureSource(let id) = input, result.states[id] == .valid,
                  case .spatial(.path(let path)) = result.feature(id: id)?.parameters else {
                throw GeometryFailure(.reference, "Select an available earlier 3D sketch.", fields: .path)
            }
            paths.append(path)
            solved.append(pathPoints[id])
        }
        return (paths, solved)
    }

    /// A second parallel pass can drill or trim separate pieces of stock.
    /// Use only direct outputs from this batch, with no shared operands. The
    /// serial evaluator still resolves every reference and checks object identity.
    private func independentCuts(_ indices: [Int], bodies: [Int], in part: PartEvaluation,
                                 previous: PartEvaluation?, prepared: [Int: GeometryService.BuildResult])
        async throws -> [Int: GeometryService.PreparedCut] {
        guard indices.count > 1 else { return [:] }
        let features = part.package.manifest.features
        var sources: [BodyVersion: Solid] = [:], fresh = Set<BodyVersion>()
        for i in bodies {
            let f = features[i]
            guard f.enabled, f.outputs.count == 1, let output = f.outputs.first, output.disposition == .create else { continue }
            let version = BodyVersion(output.bodyId, f.id)
            if let built = prepared[i] {
                guard case .success(let rows) = built, rows.count == 1, rows[0].key == output.provenanceKey else { continue }
                sources[version] = rows[0].scene.solid
                fresh.insert(version)
            } else if let previous, previous.states[f.id] == .valid {
                sources[version] = previous.versions[version]?.scene.solid
            }
        }
        var taken = Set<ObjectIdentifier>(), jobs: [GeometryService.CutJob] = []
        for i in indices {
            let f = features[i]
            guard f.enabled, let input = try? f.validatedBooleanInputs() else { continue }
            let versions = [input.target] + input.tools
            guard versions.allSatisfy({ part.feature(id: $0.featureId)?.componentID == f.componentID }),
                  !fresh.isDisjoint(with: versions),
                  let target = sources[input.target] else { continue }
            let tools = input.tools.compactMap { sources[$0] }
            guard tools.count == input.tools.count else { continue }
            let identities = ([target] + tools).map(ObjectIdentifier.init)
            guard taken.isDisjoint(with: identities), Set(identities).count == identities.count else { continue }
            taken.formUnion(identities)
            jobs.append(.init(index: i, target: target, tools: tools))
        }
        return jobs.count > 1 ? try await geometry.buildIndependentCuts(jobs) : [:]
    }

    private func independentJob(_ feature: Feature, in result: PartEvaluation,
                                pathPoints: [CADID: [SpatialSketch.Point]]) async throws -> GeometryService.BodyJob? {
        switch feature.parameters {
        case .extrude(let p):
            let (draft, frame) = try extrudeProfile(for: feature, parameters: p, in: result)
            let range = p.sweepRange(frame: frame, targets: [])
            return try geometry.extrusionJob(draft, frame: frame, start: range.start, distance: range.distance,
                                             mode: p.mode, extent: p.extent, outputs: feature.outputs, draftAngle: p.draftAngle ?? 0)
        case .spurGear(let p):
            return geometry.gearJob(p, id: feature.id)
        case .socketHeadFastener(let p):
            guard p.seatAlignment == nil, feature.inputs.isEmpty,
                  let key = feature.parameters.generatedBodyKey(for: feature.id) else { return nil }
            return geometry.generatedJob(key: key, make: geometry.socketHeadBuilder(p, id: feature.id))
        case .revolve(let p):
            return try await revolveProfileJob(for: feature, parameters: p, in: result).job
        case .spatial(.member(let member)):
            guard let key = feature.parameters.generatedBodyKey(for:feature.id) else { return nil }
            let resolved = try loftPaths(for: feature, in: result, pathPoints: pathPoints)
            guard let master = resolved.paths.first else { return nil }
            return try geometry.frameJob(member, on: master, solvedPoints: resolved.solved.first ?? nil, id: feature.id, key: key)
        case .spatial(.loft(let design)):
            guard let key = feature.parameters.generatedBodyKey(for: feature.id) else { return nil }
            let resolved = try loftPaths(for: feature, in: result, pathPoints: pathPoints)
            return geometry.deferredGeneratedJob(key: key) { [geometry, id = feature.id] in
                try geometry.loftBuilder(design, paths: resolved.paths, solvedPoints: resolved.solved, id: id)
            }
        case .spatial(.surface(let design)):
            guard design.sew == nil, let key = feature.parameters.generatedBodyKey(for: feature.id) else { return nil }
            return geometry.deferredGeneratedJob(key: key) { [geometry, id = feature.id] in
                try geometry.surfaceBuilder(design, id: id)
            }
        default: return nil
        }
    }

    func evaluate(_ package: PartPackage, reusing previous: PartEvaluation?,
                  validatingRequiredImports: Bool = false, resolvedParameterBlocks: [CADID: GeometryFailure]? = nil,
                  includingAssembly: Bool = true) async throws -> PartEvaluation {
        var package = package
        let parameterBlocks = try resolvedParameterBlocks ?? package.manifest.resolveParameters()
        if var bank = package.manifest.compoundMotion?.writingBank {
            try bank.read(package.manifest.features)
            package.manifest.compoundMotion?.writingBank = bank
        }
        if !package.manifest.components.isEmpty || package.manifest.features.contains(where: { $0.componentID != nil }) {
            let componentIDs = Set(package.manifest.components.map(\.id))
            let ownership = package.manifest.componentOwnership
            let knownFeatures = Set(package.manifest.features.map(\.id))
            let knownBodies = Set(package.manifest.features.flatMap { $0.outputs.filter { $0.disposition == .create }.map(\.bodyId) })
            for feature in package.manifest.features {
                try package.manifest.validateComponentScope(of: feature, componentIDs: componentIDs, knownFeatures: knownFeatures,
                                                            knownBodies: knownBodies, ownership: ownership)
            }
        }
        let span = Self.performance.beginInterval("Part recompute", id: Self.performance.makeSignpostID())
        defer { Self.performance.endInterval("Part recompute", span) }
        // Suppressed imports still retain required payloads for future replay.
        let decodedImports = validatingRequiredImports ? try await decodeRequiredImports(in: package) : [:]
        // The same accepted payload may supply many placed occurrences. Keep
        // the immutable authored mesh once per rebuild, never a posed copy.
        var importedScenes: [String: SolidScene] = [:]
        if let previous, !package.geometry.isEmpty {
            // A link can refresh just one of hundreds of parts. Reuse even
            // when the enclosing feature changed, but never trust a path alone.
            for feature in previous.package.manifest.features {
                guard case .importSTEP(_, let parts) = feature.parameters else { continue }
                try Task.checkCancellation()
                for part in parts where importedScenes[part.payloadPath] == nil {
                    guard let bytes = package.geometry[part.payloadPath],
                          bytes == previous.package.geometry[part.payloadPath] else { continue }
                    let version = BodyVersion(part.bodyId, feature.id)
                    importedScenes[part.payloadPath] = previous.versions[version]?.scene
                }
            }
        }
        var reused: Set<CADID> = [], result = PartEvaluation(package: package)
        var pathPoints: [CADID: [SpatialSketch.Point]] = [:]
        let plan = BuildPlan(package.manifest.features)
        var prepared: [Int: GeometryService.BuildResult] = [:]
        var preparedCuts: [Int: GeometryService.PreparedCut] = [:]
        for index in plan.order {
            try Task.checkCancellation()
            if let batch = plan.batches[index] {
                let indices = batch.bodies
                preparedCuts.removeAll()
                // A missing or invalid sketch follows the ordinary diagnostic path.
                var jobs: [GeometryService.BodyJob] = [], slots: [Int] = []
                // Start curved sweeps early. Even a short smooth spine can
                // generate many more sections than a straight two-point route.
                var curved: [Int] = [], complex: [Int] = [], simple: [Int] = []
                for i in indices {
                    let body = package.manifest.features[i]
                    // Solved paths and datum sketches already precede this batch.
                    // Leave unchanged bodies out of the kernel queue on edits.
                    guard body.enabled, parameterBlocks[body.id] == nil else { continue }
                    if let previous, result.canReuse(body, from: previous, reused: reused) { continue }
                    switch body.parameters {
                    case .socketHeadFastener, .spurGear, .spatial(.surface):
                        complex.append(i)
                    case .spatial(.loft(let p)):
                        if body.inputs.count > 1 || p.controls?.isEmpty == false {
                            complex.append(i)
                        } else if let id = body.inputs.first?.producer,
                                  case .spatial(.path(let path)) = result.feature(id: id)?.parameters,
                                  path.stations.count > 8 || (path.smooth && path.stations.count > 2) {
                            curved.append(i)
                        } else {
                            simple.append(i)
                        }
                    default: simple.append(i)
                    }
                }
                for i in curved + complex + simple {
                    try Task.checkCancellation()
                    let body = result.package.manifest.features[i]
                    guard let job = try? await independentJob(body, in: result, pathPoints: pathPoints) else { continue }
                    jobs.append(job)
                    slots.append(i)
                }
                if !jobs.isEmpty {
                    do {
                        let built = try await geometry.buildIndependent(jobs)
                        prepared = Dictionary(uniqueKeysWithValues: zip(slots, built))
                        preparedCuts = try await independentCuts(batch.cuts, bodies: indices, in: result,
                                                                 previous: previous, prepared: prepared)
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        // A worker setup error must still yield per-feature diagnostics.
                        prepared.removeAll()
                    }
                }
            }
            let feature = result.package.manifest.features[index]
            guard feature.enabled else { result.states[feature.id] = .suppressed; continue }
            if let failure = parameterBlocks[feature.id] {
                result.geometryFailures[feature.id] = failure
                result.states[feature.id] = .blocked(failure.message)
                result.parameterBlockedFeatures.insert(feature.id)
                continue
            }
            do {
                try result.checkFittedPartDependencies(for: feature)
                // Reuse requires the same active inputs in the new history.
                if let previous, prepared[index] == nil, result.canReuse(feature, from: previous, reused: reused),
                   result.reuse(feature, from: previous) {
                    reused.insert(feature.id); continue
                }
                if let built = prepared.removeValue(forKey: index) {
                    let name: String?
                    if case .spatial(.member) = feature.parameters { name = feature.name }
                    else if case .socketHeadFastener(let p) = feature.parameters { name = "\(p.size.label) Socket Head Blank" }
                    else { name = feature.parameters.generatedBodyKey(for: feature.id) == nil ? nil : feature.parameters.title }
                    try publishBodies(built.get(), initialName: name, for: feature, at: index, result: &result)
                } else {
                    try await evaluate(feature, index: index, result: &result, decodedImports: decodedImports,
                                       importedScenes: &importedScenes, pathPoints: &pathPoints,
                                       preparedCut: preparedCuts.removeValue(forKey: index))
                }
                result.states[feature.id] = .valid
                result.recordAuthoredPlacements(for: feature.id)
            } catch is CancellationError { throw CancellationError() }
            catch let failure as GeometryFailure {
                result.geometryFailures[feature.id] = failure
                if failure.kind == .reference {
                    if feature.inputs.contains(where: { $0.producer.map(result.parameterBlockedFeatures.contains) == true }) {
                        result.parameterBlockedFeatures.insert(feature.id)
                    }
                    ModelDiagnostics.failure(feature.command, .evaluate, .missingReference)
                    result.states[feature.id] = .blocked(failure.message)
                } else {
                    ModelDiagnostics.failure(feature.command, .evaluate, failure.kind == .kernel ? .kernel : .badInput)
                    result.states[feature.id] = .failed(failure.message)
                }
            } catch {
                ModelDiagnostics.failure(feature.command, .evaluate, .kernel)
                result.states[feature.id] = .failed(error.localizedDescription)
            }
        }
        if includingAssembly {
            try await result.placeComponentBodies(reusing: previous, using: geometry)
            try await solveAssembly(in: &result, reusing: previous)
        }
        return result
    }

    private func decodeRequiredImports(in package: PartPackage) async throws -> [String: Solid] {
        var decoded: [String: Solid] = [:]
        for payload in package.manifest.payloads where payload.purpose == .importedBRep {
            try Task.checkCancellation()
            guard let data = package.geometry[payload.path] else {
                throw GeometryFailure(.file, "The imported geometry payload \(payload.path) is missing.")
            }
            do { decoded[payload.path] = try await geometry.decodeBRep(data, requiringSingleSolid: true) }
            catch is CancellationError { throw CancellationError() }
            catch { throw GeometryFailure(.file, "Could not read the imported geometry payload \(payload.path). \(error.localizedDescription)") }
        }
        return decoded
    }

    private func evaluate(_ feature: Feature, index: Int, result: inout PartEvaluation,
                          decodedImports: [String: Solid], importedScenes: inout [String: SolidScene],
                          pathPoints: inout [CADID: [SpatialSketch.Point]], preparedCut: GeometryService.PreparedCut?) async throws {
        switch feature.parameters {
        case .sketch(let sketch):
            let supportFrame = try await sketchSupportFrame(of: feature, in: result)
            var draft = sketch.draft
            switch feature.inputs.first {
            case .datum: draft.coordinateSpace = .datum
            default: draft.coordinateSpace = .planarFace
            }
            let frame: SketchFrame
            do {
                frame = try supportFrame.placed(atSketchOffset: sketch.planeOffset)
            } catch let issue as ModelInputError {
                throw GeometryFailure(.invalidInput, issue.message, fields: .planeOffset)
            }
            let projections = feature.projectedEdgeInputs
            let projected = try await projectedSketchDraft(draft, links: projections, onto: frame, in: result,
                                                           destinationComponentID: feature.componentID,
                                                           worldProjectedEdgeIDs: sketch.worldProjectedEdgeIDs)
            let solution = try SketchSolver().solve(projected)
            guard solution.status.accepted else {
                ModelDiagnostics.failure(.sketch, .solve, .solver)
                throw SketchError.invalid(solution.status.rawValue)
            }
            result.sketches[feature.id] = EvaluatedSketch(supportFrame: supportFrame, frame: frame, solution: solution)
            // Reopening and later edits start from the most recently accepted branch and anchor coordinates.
            if !feature.expressions.isEmpty || !projections.isEmpty || !sketch.outlineOffsets.isEmpty
                || sketch.hasLinkedCopies {
                var accepted = SketchParameters(frame: sketch.frame, draft: solution.sketch,
                                                planeOffset: sketch.planeOffset, planeAngle: sketch.planeAngle,
                                                pathAngle: sketch.pathAngle, pathDistance: sketch.pathDistance,
                                                worldProjectedEdgeIDs: sketch.worldProjectedEdgeIDs,
                                                usesPlacedFaceSupport: sketch.usesPlacedFaceSupport)
                accepted.engraving = sketch.engraving; accepted.ornament = sketch.ornament
                result.package.manifest.features[index].parameters = .sketch(accepted)
            }
        case .extrude(let parameters):
            let target = parameters.multipleTargets ? nil : try sweepTarget(feature, mode: parameters.mode, in: result)
            if parameters.multipleTargets { try parameters.validate() }
            let (draft, frame) = try extrudeProfile(for: feature, parameters: parameters, in: result)
            let pattern = parameters.pattern.map { ($0, frame) }
            if parameters.multipleTargets {
                let targets = try scopedProfileTargets(for: feature, in: result)
                let solids = try await extrudeProfileTools(draft, frame: frame, parameters: parameters,
                                                          targets: targets.map { $0.body.scene.properties }, outputs: [])
                try await publishScopedProfile(solids, for: targets, pattern: pattern, feature: feature, index: index, result: &result)
                return
            }
            let outputs = parameters.mode == .newBody ? feature.outputs : []
            let solids: [GeometryService.ExtrudedBody]
            if parameters.extent == .toFace {
                let direction = parameters.direction == .reverse ? -1.0 : 1.0
                let end = try await extrusionEndFace(for: feature, parameters: parameters, profile: draft, frame: frame,
                                                     direction: direction, in: result)
                do {
                    if let target, let repetition = parameters.pattern {
                        let solid = try await geometry.extrude(draft, frame: frame, to: end, direction: direction,
                                                               pattern: repetition, target: target.scene.solid,
                                                               joining: parameters.mode == .join)
                        try await publishUpdate(solid, of: target.version, feature, index, &result)
                        if parameters.mode == .cut {
                            result.patternCutDiagnostics[feature.id] = geometry.cutPatternDiagnostics(of: solid)
                        }
                        return
                    }
                    solids = try await geometry.extrude(draft, frame: frame, to: end, direction: direction,
                                                         mode: parameters.mode, outputs: outputs)
                } catch let failure as GeometryFailure
                    where (parameters.endOffset ?? 0) != 0 && failure.fields == [.support]
                        && (failure.kind == .invalidInput || failure.kind == .invalidShape) {
                    throw GeometryFailure(failure.kind, failure.message, fields: .support, .endOffset, inputIndex: failure.inputIndex)
                }
            } else {
                solids = try await extrudeProfileTools(draft, frame: frame, parameters: parameters,
                                                      targets: target.map { [$0.scene.properties] } ?? [], outputs: outputs)
            }
            let allowsSupportJoin = parameters.mode == .join
                && target.map { joinsSketchSupport(feature, target: $0.id, in: result) } == true
            try await publishSweep(solids, mode: parameters.mode, target: target, feature: feature, index: index, result: &result,
                                   pattern: pattern, allowsSupportJoin: allowsSupportJoin)
        case .revolve(let parameters):
            if parameters.multipleTargets {
                try parameters.validate()
                let targets = try scopedProfileTargets(for: feature, in: result)
                let (solids, frame) = try await revolveProfileTools(for: feature, parameters: parameters, in: result)
                try await publishScopedProfile(solids, for: targets, pattern: parameters.pattern.map { ($0, frame) },
                                               feature: feature, index: index, result: &result)
                return
            }
            let target = try sweepTarget(feature, mode: parameters.mode, in: result)
            let (solids, frame) = try await revolveProfileTools(for: feature, parameters: parameters, in: result)
            try await publishSweep(solids, mode: parameters.mode, target: target, feature: feature, index: index, result: &result,
                                   pattern: parameters.pattern.map { ($0, frame) })
        case .loft, .hollowLoft, .loftOnBody:
            let inputs = try feature.validatedLoftInputs()
            let target = try inputs.target.map { try result.targetBody($0) }
            let sections = try inputs.profiles.enumerated().map { position, id in
                guard let sketch = result.sketches[id] else {
                    throw GeometryFailure.unavailableInput("Loft section \(position + 1) is unavailable. Replace its sketch.",
                                                           producer: id, field: .profile)
                }
                return (id: id, draft: sketch.solution.sketch, frame: sketch.frame)
            }
            let rail = try inputs.rail.map { id in
                guard let sketch = result.sketches[id] else {
                    throw GeometryFailure.unavailableInput("Loft guide unavailable. Replace the guide sketch.",
                                                           producer: id, field: .path)
                }
                return (draft: sketch.solution.sketch, frame: sketch.frame)
            }
            let solid = try await geometry.loft(sections, id: feature.id,
                                                wallThickness: feature.parameters.loftWallThickness, rail: rail)
            if case .loftOnBody(let parameters) = feature.parameters, let target {
                let updated: Solid
                do {
                    updated = try await geometry.applySweep(solid, to: target.scene.solid, mode: parameters.mode)
                } catch let failure as GeometryFailure where parameters.mode == .join && failure.kind == .noMaterialEffect {
                    throw GeometryFailure(.noMaterialEffect,
                                          "Loft Join must overlap the target and add measurable material. Adjust the sections or choose a different target.",
                                          fields: .target)
                }
                try await publishUpdate(updated, of: target.version, feature, index, &result)
            } else {
                try publishBodies([(feature.loftOutputKey, try await geometry.scene(for: solid), nil)],
                                  for: feature, at: index, result: &result)
            }
        case .sweep(let parameters):
            let inputs = try feature.validatedSweepInputs(for: parameters.mode)
            let target = try inputs.target.map { try result.targetBody($0) }
            guard let sectionSketch = result.sketches[inputs.section] else {
                throw GeometryFailure.unavailableInput("The sweep section is unavailable. Choose another sketch.",
                                                       producer: inputs.section, field: .profile)
            }
            guard let pathSketch = result.sketches[inputs.path] else {
                throw GeometryFailure.unavailableInput("The sweep path is unavailable. Choose another sketch.",
                                                       producer: inputs.path, field: .path)
            }
            let route = if parameters.closesAtStation { pathSketch.solution.sketch }
                else { try result.sweepPathDraft(section: inputs.section, path: inputs.path,
                                                startingAt: parameters.pathEntityIds.first) ?? pathSketch.solution.sketch }
            let section = sectionSketch.solution.sketch
            guard let profile = SweepParameters.sectionProfile(in: section) else {
                throw GeometryFailure(.unsupportedTopology, "Draw one circle, rectangle, rounded rectangle or convex polygon with 3 to 16 sides in the sweep section sketch.",
                                      fields: .profile)
            }
            let eligible = route.entities.filter(SweepParameters.isPathSegment)
            let byId = Dictionary(uniqueKeysWithValues: eligible.map { ($0.id, $0) })
            let path = try parameters.pathEntityIds.enumerated().map { index, id in
                guard let entity = byId[id] else {
                    throw GeometryFailure(.reference, "Sweep path segment \(index + 1) is unavailable. Choose a replacement segment.",
                                          fields: .path, sketchEntity: id, inputIndex: index,
                                          blockingReference: .init(featureID: inputs.path, field: .path, reason: .missingReference))
                }
                return entity
            }
            if path.count > 1, let circle = path.firstIndex(where: { $0.curve.kind == .circle }) {
                throw GeometryFailure(.unsupportedTopology, "Choose a full circle as the only sweep path curve.", fields: .path,
                                      sketchEntity: path[circle].id, inputIndex: circle + 1)
            }
            let sectionFrame = if parameters.closesAtStation {
                try result.sweepLoopSectionFrame(section: inputs.section, path: inputs.path, entities: parameters.pathEntityIds)
            } else { sectionSketch.frame }
            if let station = result.sweepPathStation(for: inputs.section, on: inputs.path),
               station.segment == parameters.pathEntityIds.first,
               simd_distance(sectionSketch.frame.world(profile.center), sectionSketch.supportFrame.origin) > SketchSolver.linearTolerance {
                throw GeometryFailure(.invalidInput, "Center the section on the distance station in the path sketch.", fields: .profile)
            }
            let solid = try await geometry.sweep(section.entities.filter(\.contributesToProfile),
                                                 frame: sectionFrame, path: path, pathFrame: pathSketch.frame,
                                                 parameters: parameters, id: feature.id)
            if let target {
                let updated = try await geometry.applySweep(solid, to: target.scene.solid, mode: parameters.mode)
                try await publishUpdate(updated, of: target.version, feature, index, &result)
            } else {
                try publishBodies([(feature.sweepOutputKey, try await geometry.scene(for: solid), nil)],
                                  for: feature, at: index, result: &result)
            }
        case .hole(let parameters):
            let inputs: Feature.HoleInputs
            do {
                inputs = try feature.validatedHoleInputs(parameters)
            } catch let error as ModelInputError {
                throw GeometryFailure(.reference, error.message, fields: error.fields.first ?? .support)
            }
            if let direction = parameters.sketchDirection, let sketchID = inputs.sketch, let centers = parameters.sketchCenters {
                let layout = try sketchHoleLayout(sketchID, in: result)
                let start = sketchHoleCutter(on: layout, center: layout.origin, direction: direction)
                result.holeLayoutFrames[feature.id] = layout
                result.holeOutwardNormals[feature.id] = start.normal
                let locations = try await holeSketchLocations(centers, sketchID: sketchID, on: layout, requiringEntry: nil, in: result)
                let cutter = sketchHoleCutter(on: layout, center: locations[0].center, direction: direction)
                let targets = try scopedTargets(for: inputs.targets, in: result)
                try await publishGroupedHole(parameters, layout: layout, cutterFrame: cutter, sketchLocations: locations,
                                             targets: targets, feature: feature, index: index, result: &result)
                return
            }
            guard let (version, key) = inputs.entry else {
                throw GeometryFailure(.reference, "Choose a planar face on the target body.", fields: .support)
            }
            let body = if parameters.multipleTargets {
                try scopedTargets(for: [version], in: result)[0].body
            } else {
                try result.targetBody(version)
            }
            let target = body.scene.solid
            let frames = try await resolvingReference(from: version.featureId, role: .support) {
                try await geometry.holeFrames(of: key, on: target, preserving: parameters)
            }
            result.holeLayoutFrames[feature.id] = frames.layout
            result.holeOutwardNormals[feature.id] = frames.cutter.normal
            let sketchLocations: [GeometryService.HoleSketchLocation]?
            let cutterFrame: SketchFrame
            if let layoutSketch = inputs.sketch, let centers = parameters.sketchCenters {
                let locations = try await holeSketchLocations(centers, sketchID: layoutSketch, on: frames.layout,
                                                               requiringEntry: parameters.multipleTargets ? nil : (key, target), in: result)
                sketchLocations = locations
                cutterFrame = SketchFrame(origin: locations[0].center, xDirection: frames.cutter.xDirection,
                                          yDirection: frames.cutter.yDirection)
            } else {
                sketchLocations = nil
                cutterFrame = frames.cutter
            }
            if sketchLocations == nil, parameters.requiresCenterOnFace,
               try await geometry.contains(cutterFrame.origin, onPlanarFace: key, of: target) == false {
                if parameters.pitchCircle != nil {
                    throw GeometryFailure(.invalidInput, "Adjust the pitch circle to place the seed hole on the selected face.",
                                          fields: .pitchDiameter, .seedAngle)
                }
                throw GeometryFailure(.invalidInput, "Place the hole center on the selected face.", fields: .centerX, .centerY)
            }
            if parameters.multipleTargets {
                let targets = try scopedTargets(for: inputs.targets, in: result)
                try await publishGroupedHole(parameters, layout: frames.layout, cutterFrame: cutterFrame,
                                             sketchLocations: sketchLocations, targets: targets, feature: feature,
                                             index: index, result: &result)
                return
            }
            let omittedPositions: [UInt32] = (parameters.pattern?.holePositions ?? []).enumerated().compactMap { index, position in
                parameters.omittedPositions.contains(position) ? UInt32(index) : nil
            }
            let solid: Solid
            if let endFace = inputs.end {
                let support = try result.targetBody(endFace.version, role: .holeEnd)
                let plane: (origin: SIMD3<Double>, normal: SIMD3<Double>)
                do {
                    plane = try await geometry.plane(ofFace: endFace.key, on: support.scene.solid)
                } catch let failure as GeometryFailure where failure.kind == .reference {
                    throw GeometryFailure(.reference, "Replace the missing or non-planar end face for the hole.",
                                          fields: .endFace,
                                          blockingReference: .init(featureID: endFace.version.featureId, field: .endFace,
                                                                   reason: .missingReference))
                }
                let end = offsetEndPlane(plane, by: parameters.endOffset, travel: -cutterFrame.normal)
                do {
                    solid = try await geometry.cutHole(target, parameters: parameters, frame: cutterFrame,
                                                       layout: frames.layout, to: end, id: feature.id,
                                                       sketchLocations: sketchLocations)
                } catch let failure as GeometryFailure
                    where (parameters.endOffset ?? 0) != 0 && failure.fields == [.endFace]
                        && (failure.kind == .invalidInput || failure.kind == .invalidShape) {
                    throw GeometryFailure(failure.kind, failure.message, fields: .endFace, .endOffset, inputIndex: failure.inputIndex)
                }
                result.holeEndPlanes[feature.id] = end
            } else {
                let length = holeCutterLength(parameters, in: cutterFrame, targets: [body.scene.properties])
                let cutter = try await geometry.holeTool(parameters, frame: cutterFrame, length: length, id: feature.id)
                if let sketchLocations {
                    solid = try await geometry.cutHoleLayout(target, cutter: cutter, at: sketchLocations, origin: cutterFrame.origin)
                } else if let circle = parameters.coincidentCircularPattern {
                    solid = try await geometry.cut(target, coincidentHole: cutter, positions: circle.count)
                } else if let pattern = parameters.pattern {
                    solid = try await geometry.cut(target, with: [cutter], pattern: pattern, frame: frames.layout,
                                                   omittingPositions: omittedPositions)
                } else {
                    solid = try await geometry.cut(target, with: [cutter])
                }
            }
            try await publishUpdate(solid, of: version, feature, index, &result)
            if parameters.pattern != nil || sketchLocations != nil {
                result.patternCutDiagnostics[feature.id] = geometry.cutPatternDiagnostics(of: solid, omittingPositions: omittedPositions)
            }
        case .repeatFeature(let parameters):
            try await publishFeatureRepeat(parameters, feature: feature, index: index, result: &result)
        case .shell(let parameters):
            let input = try feature.validatedShellInputs()
            let target = try requireTarget(feature, in: result, message: "Select a body to shell.")
            let stock = parameters.method == nil ? result.shellStock(for: target.version) : nil
            let caps = stock.map { result.shellOpenings(for: target.version, stock: $0) }
            let frame = caps?.start != nil || caps?.end != nil ? stock?.frame : nil
            var solid = try await resolvingReference(from: target.version.featureId, role: .support) {
                try await geometry.shell(target.scene.solid, opening: input.openings.first, frame: frame,
                                         additionalOpenings: Array(input.openings.dropFirst()),
                                         thickness: parameters.thickness, floorThickness: parameters.floorThickness,
                                         method: parameters.method, outwardThickness: parameters.outwardThickness,
                                         walls: input.walls, wallThicknesses: parameters.wallThicknesses ?? [], id: feature.id)
            }
            if let rim = parameters.rim {
                guard let stock, let frame, let opening = input.openings.first,
                      let normal = result.shellOpeningNormal(opening, for: target.version),
                      case .extrude(let extrusion)? = result.feature(id: target.version.featureId)?.parameters,
                      (extrusion.draftAngle ?? 0) == 0 else {
                    throw ModelInputError("Use a flat end cap of a straight, undrafted extrusion for a lip or groove.", fields: .support)
                }
                solid = try await rim.build(on: solid, blank: target.scene.solid, opening: opening, frame: frame, normal: normal,
                    depth: stock.depth, wall: parameters.thickness, floor: parameters.effectiveFloorThickness, id: feature.id, geometry: geometry)
            }
            if let mounts = parameters.mounts, let opening = input.openings.first {
                solid = try await mounts.build(on: solid, stock: target, opening: opening,
                                               depth: frame == nil ? nil : stock?.depth, wall: parameters.thickness,
                                               floor: parameters.effectiveFloorThickness, id: feature.id, geometry: geometry)
            }
            try await publishUpdate(solid, of: target.version, feature, index, &result)
        case .localFace(let saved):
            let input = try feature.validatedLocalFaceInputs(), target = try result.target(input.target)
            let parameters: LocalFaceParameters
            if var relief = saved.relief, case .profile(let id)? = feature.inputs.last {
                guard let sketch = result.sketches[id] else {
                    throw GeometryFailure.unavailableInput("The Wrap sketch is unavailable.", producer: id, field: .profile)
                }
                relief.loops = try WrappedRelief.outlines(sketch.solution.sketch)
                parameters = try LocalFaceParameters(operation: .wrap, relief: relief)
            } else { parameters = saved }
            let reference = try input.reference.map { try result.targetBody($0, role: .support, inputIndex: 2).scene.solid }
            let solid = try await resolvingReference(from: input.target.featureId, role: .support) {
                try await geometry.localFace(target, key: input.key, parameters: parameters,
                                             additional: input.additional, reference: reference, id: feature.id)
            }
            try await publishUpdate(solid, of: input.target, feature, index, &result)
        case .draft(let parameters):
            let input = try feature.validatedDraftInputs(), target = try result.target(input.target)
            let solid = try await resolvingReference(from: input.target.featureId, role: .support) {
                try await geometry.draft(target, neutral: input.neutral, walls: input.walls, angle: parameters.angle,
                                         partingDepth: parameters.partingDepth, id: feature.id)
            }
            try await publishUpdate(solid, of: input.target, feature, index, &result)
        case .thread(let parameters):
            let input = try feature.validatedThreadInputs(), target = try result.target(input.target)
            let solid: Solid
            do {
                solid = try await geometry.thread(target, wall: input.wall, start: input.rim, parameters: parameters, id: feature.id)
            } catch let failure as GeometryFailure where failure.kind == .reference
                || (failure.kind == .unsupportedTopology && failure.fields == [.faces])
                || (failure.kind == .invalidInput && failure.fields == [.edges]) {
                let field = failure.fields.first ?? .faces
                throw GeometryFailure(.reference, failure.message, fields: field,
                                      blockingReference: .init(featureID: input.target.featureId, field: field, reason: .missingReference))
            }
            try await publishUpdate(solid, of: input.target, feature, index, &result)
        case .boolean(let operation, _, let partition):
            let inputs = try feature.validatedBooleanInputs(), target = try result.target(inputs.target)
            var tools: [Solid] = []
            for (toolIndex, tool) in inputs.tools.enumerated() {
                let label: String? = inputs.tools.count > 1
                    ? (result.package.manifest.bodies.first { $0.id == tool.bodyId }.map { "tool \(toolIndex + 1) (\($0.name))" } ?? "tool \(toolIndex + 1)")
                    : nil
                let body = try result.targetBody(tool, role: .tool, inputIndex: toolIndex, label: label)
                try await tools.append(solidInComponent(body, componentID: feature.componentID, in: result))
            }
            if let preparedCut, preparedCut.job.target === target, preparedCut.job.tools.elementsEqual(tools, by: { $0 === $1 }) {
                publishUpdate(preparedCut.scene, of: inputs.target, feature, index, &result)
            } else {
                let solid = try await geometry.combine(target, tools: tools, operation: operation, partition: partition)
                try await publishUpdate(solid, of: inputs.target, feature, index, &result)
            }
        case .sheetMetal(let parameters):
            try await publishGeneratedBody(parameters.makeSolid(id: feature.id, using: geometry), feature, index, &result)
        case .spurGear(let parameters):
            try await publishGeneratedBody(geometry.spurGear(parameters, id: feature.id), feature, index, &result)
        case .gearRack(let parameters):
            try await publishGeneratedBody(geometry.gearRack(parameters, id: feature.id), feature, index, &result)
        case .spatial(.path(let sketch)):
            let driven = try sketch.resolvingPins(in:result,owner:feature.componentID)
            pathPoints[feature.id] = try driven.validatePathPoints()
            if driven != sketch {
                result.package.manifest.features[index].parameters = .spatial(.path(driven))
            }
        case .spatial(.sculpt(let design)):
            var source: DisplayMesh?
            if case .target(let version)? = feature.inputs.first {
                source = try result.targetBody(version).scene.mesh
            }
            try await publishGeneratedBody(geometry.sculpt(design, source:source, id:feature.id), feature, index, &result)
        case .spatial(.rolled(let roll)):
            let source = try loftPaths(for:feature,in:result,pathPoints:pathPoints)
            guard let path = source.paths.first else { throw SketchError.invalid("Select a roll axis.") }
            let points = try source.solved[0] ?? path.solved()
            try await publishGeneratedBody(geometry.rolledSheet(roll,on:points,id:feature.id),feature,index,&result,name:feature.name)
        case .spatial(.gusset(let plate)):
            let source = try loftPaths(for: feature, in: result, pathPoints: pathPoints)
            guard let path = source.paths.first else { throw SketchError.invalid("Select a gusset skeleton.") }
            let points = try source.solved[0] ?? path.solved()
            try await publishGeneratedBody(geometry.gussetPlate(plate,on:points,id:feature.id),feature,index,&result,name:feature.name)
        case .spatial(.member(let member)):
            let resolved = try loftPaths(for: feature, in: result, pathPoints: pathPoints)
            guard let master = resolved.paths.first else {
                throw SketchError.invalid("The frame member needs a master sketch.")
            }
            try await publishGeneratedBody(geometry.frameMember(member,on:master,id:feature.id),
                                           feature,index,&result,name:feature.name)
        case .spatial(.loft(let design)):
            let resolved = try loftPaths(for: feature, in: result, pathPoints: pathPoints)
            try await publishGeneratedBody(geometry.spatialLoft(design, paths: resolved.paths, solvedPoints: resolved.solved, id: feature.id),
                                           feature, index, &result)
        case .spatial(.surface(let design)):
            try await evaluateSurface(design, feature, index, &result)
        case .helicalCoil(let parameters):
            try await publishGeneratedBody(geometry.helicalCoil(parameters, id: feature.id), feature, index, &result)
        case .leadScrew(let parameters):
            try await publishGeneratedBody(geometry.leadScrew(parameters, id: feature.id), feature, index, &result)
        case .socketHeadFastener(let parameters):
            let placement = try await fastenerPlacement(parameters, feature: feature, in: result)
            var solid = try await geometry.socketHeadFastener(parameters, id: feature.id)
            if let placement { solid = try await geometry.transform(solid, by: placement) }
            try await publishGeneratedBody(solid, feature, index, &result, name: "\(parameters.size.label) Socket Head Blank")
            result.resolvedFaceMoves[feature.id] = placement
        case .matchingNut(let parameters):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select the original lead screw for the matching nut.")
            guard let screw = result.leadScrewParameters(for: source.version) else {
                throw GeometryFailure(.reference, "Choose the original modeled lead screw.", fields: .target)
            }
            do { try parameters.validate(for: screw) }
            catch let issue as ModelInputError {
                throw GeometryFailure(.invalidInput, issue.message, fields: issue.fields.first ?? .threadLength)
            }
            let local = try await geometry.matchingNut(parameters, for: source.scene.solid, screw: screw, id: feature.id)
            let placement = result.relativeComponentPlacement(from: source.version, to: feature.componentID)
                .composed(with: .init(rotation: AssemblyRigidPose.identity.rotation, translation: SIMD3(screw.nutRestOffset, 0, 0)))
            let placed = try await placeSolid(local, with: placement)
            try await publishGeneratedBody(placed, feature, index, &result)
        case .transform(let transform):
            let body = try requireTarget(feature, in: result, kind: .invalidInput, message: "Select the body to move.")
            let target = body.scene.solid
            if let alignment = transform.faceAlignment {
                let kind = alignment.referenceKind, references = try feature.validatedAlignmentInputs(for: kind)
                let fixed = try result.targetBody(references.fixed, role: .support)
                let movingReference = try await referenceForAlignment(references.movingKey, on: target,
                                                                      producer: references.moving.featureId, kind: kind,
                                                                      role: kind == .planarFace ? .faces : .edges)
                let fixedReference = try await referenceForAlignment(references.fixedKey, on: fixed.scene.solid,
                                                                     producer: references.fixed.featureId, kind: kind, role: .support)
                let relative = result.relativeComponentPlacement(from: fixed.version, to: feature.componentID)
                let destinationReference = (centroid: relative.point(fixedReference.centroid), normal: relative.rotation.act(fixedReference.normal))
                let placement = ResolvedFaceMove(moving: movingReference, fixed: destinationReference, alignment: alignment)
                try await publishUpdate(try await geometry.transform(target, by: placement), of: body.version, feature, index, &result)
                result.resolvedFaceMoves[feature.id] = placement
            } else {
                let moved = try await geometry.transformByAxes(target, by: transform)
                try await publishUpdate(moved.solid, of: body.version, feature, index, &result)
                result.resolvedAxisMoves[feature.id] = moved.placement
            }
        case .bodyInstance(let transform):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select a source body to instance.")
            let relative: AssemblyRigidPose = feature.instanceFamily == nil
                ? result.relativeComponentPlacement(from: source.version, to: feature.componentID) : .identity
            let scene: SolidScene, placement: ResolvedAxisMove
            if feature.instanceFamily != nil && transform == RigidTransform() {
                scene = source.scene
                placement = .init(pivot: .zero, rotation: .init(real: 1, imag: .zero), translation: .zero)
            } else if relative.isIdentity, transform.rotation == .zero, transform.pivot == nil {
                scene = try await geometry.translatedScene(of: source.scene, by: transform.translation)
                placement = .init(pivot: .zero, rotation: simd_quatd(real: 1, imag: .zero), translation: transform.translation)
            } else {
                let operand = try await placeSolid(source.scene.solid, with: relative)
                let placed = try await geometry.transformByAxes(operand, by: transform)
                scene = try await geometry.scene(for: placed.solid)
                placement = placed.placement
            }
            try publishBodies([(Feature.bodyInstanceOutputKey(for: source.id), scene, nil)],
                              copyingFrom: source, for: feature, at: index, result: &result)
            let recorded = AssemblyRigidPose(rotation: placement.rotation, translation: placement.translation)
                .composed(with: relative)
            result.resolvedAxisMoves[feature.id] = .init(pivot: placement.pivot, rotation: recorded.rotation, translation: recorded.translation)
        case .fittedPart(let parameters):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select a source body for the fitted part.")
            let sourceFrame = result.authoredPlacement(for: source.version)
            let followedFrame = result.relativeComponentPlacement(from: source.version, to: feature.componentID).composed(with: sourceFrame)
            let scene = try await FittedPartGeometry.build(source: source.scene.solid, parameters: parameters,
                                                           sourcePlacement: sourceFrame, followedPlacement: followedFrame,
                                                           featureID: feature.id, using: geometry)
            try publishBodies([(Feature.fittedPartOutputKey(for: feature.id), scene, nil)], for: feature, at: index, result: &result)
        case .bodyScale(let parameters):
            let body = try requireTarget(feature, in: result, message: "Select the body to scale.")
            let scaled = try await geometry.scaleResolvingPivot(body.scene.solid, by: parameters)
            try await publishUpdate(scaled.solid, of: body.version, feature, index, &result)
            result.resolvedBodyScalePivots[feature.id] = scaled.pivot
        case .pointPattern(let parameters):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select a source body to pattern.")
            guard feature.inputs.count == 2, case .profile(let id) = feature.inputs[1] else {
                throw GeometryFailure(.reference, "Choose a sketch containing the pattern centers.", fields: .profile)
            }
            guard let layout = result.sketches[id] else {
                throw GeometryFailure.unavailableInput("The point pattern layout is unavailable.", producer: id, field: .profile)
            }
            let placements = try await resolvingReference(from: id, role: .profile) {
                try parameters.copies(of: source, in: layout)
            }
            try await publishPattern(placements, mode: parameters.result, source: source, feature: feature, index: index, result: &result)
        case .pathPattern(let parameters):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select a source body to pattern.")
            guard case .profile(let id)? = feature.inputs.dropFirst().first else {
                throw GeometryFailure(.reference, "Choose a sketch containing the path.", fields: .path)
            }
            guard let sketch = result.sketches[id] else {
                throw GeometryFailure.unavailableInput("The pattern path sketch is unavailable.", producer: id, field: .path)
            }
            let placements = try await resolvingReference(from: id, role: .path) {
                try parameters.copies(of: source, along: sketch)
            }
            try await publishPattern(placements, mode: parameters.result, source: source, feature: feature, index: index, result: &result)
        case .bodyPattern(let parameters):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select a source body to pattern.")
            let frame: SketchFrame
            if let datum = parameters.plane {
                frame = SketchFrame(datum)
            } else {
                guard let saved = parameters.faceFrame, case .face(let support, let key)? = feature.inputs.dropFirst().first else {
                    throw GeometryFailure(.reference, "Choose a planar face for the body pattern.", fields: .support)
                }
                let body = try result.targetBody(support, role: .support)
                frame = try await resolvingReference(from: support.featureId, role: .support) {
                    try await geometry.patternFaceFrame(of: key, on: body.scene.solid, preserving: saved)
                }
            }
            let placements = try parameters.copies(of: source, in: frame)
            try await publishPattern(placements, mode: parameters.result, source: source, feature: feature, index: index, result: &result)
            result.bodyPatternFrames[feature.id] = frame
        case .bodyMirror(let parameters):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select a source body to mirror.")
            let plane = try await modelPlane(for: feature, in: result,
                                             missing: "Select a datum or a persistent planar face to mirror about.")
            let origin = plane.origin + parameters.offset * plane.normal
            switch parameters.result {
            case .newBody:
                let solid = try await geometry.reflect(source.scene.solid, origin: origin, normal: plane.normal)
                try publishBodies([("mirror/\(source.id)", try await geometry.scene(for: solid), nil)],
                                  copyingFrom: source, for: feature, at: index, result: &result)
                result.bodyMirrorPlanes[feature.id] = (origin, plane.normal)
            case .joinSource:
                let mirrored = try await geometry.reflectJoiningWithCopy(source.scene.solid, origin: origin,
                                                                         normal: plane.normal, id: feature.id)
                try await publishUpdate(mirrored.joined, of: source.version, feature, index, &result)
                result.joinedBodyCopies[feature.id] = [
                    JoinedBodyCopy(key: "mirror/\(source.id)", label: "Reflected copy",
                                   placement: .reflection(origin: origin, normal: plane.normal), solid: mirrored.copy)
                ]
            }
        case .bodySplit(let parameters):
            let source = try requireTarget(feature, in: result, role: .source, message: "Select a body to split.")
            let plane: (origin: SIMD3<Double>, normal: SIMD3<Double>)
            if let sketch = feature.splitSketchPlane {
                guard let frame = result.sketches[sketch]?.frame else {
                    throw GeometryFailure.unavailableInput("Choose another earlier solved sketch for the split plane.",
                                                           producer: sketch, field: .support)
                }
                plane = (frame.origin, frame.normal)
            } else {
                plane = try await modelPlane(for: feature, in: result,
                    missing: "Choose a datum, planar face, or earlier solved sketch for the split plane.")
            }
            let origin = plane.origin + parameters.offset * plane.normal
            let halves = try await geometry.split(source.scene.solid, origin: origin, normal: plane.normal, id: feature.id)
            let positiveKey = BodySplitParameters.positiveOutputKey(for: source.id)
            let negative = parameters.result == .keepPositive ? nil : try await geometry.scene(for: halves.negative)
            let positive = parameters.result == .keepNegative ? nil : try await geometry.scene(for: halves.positive)
            try publishBodies(positive.map { [(positiveKey, $0, nil)] } ?? [], copyingFrom: source,
                              replacing: (source, negative), reserving: parameters.result == .keepNegative ? positiveKey : nil,
                              for: feature, at: index, result: &result)
            result.bodySplitPlanes[feature.id] = (origin, plane.normal)
        case .fillet(let radius), .chamfer(let radius):
            let (version, keys) = try feature.validatedEdgeInputs(), solid = try result.target(version)
            let chamfer = if case .chamfer = feature.parameters { true } else { false }
            let rounded = try await resolvingReference(from: version.featureId, role: .edges) {
                try await geometry.fillet(solid, edges: keys, radius: radius, chamfer: chamfer,
                                           requiresExplicitTangentEdges: feature.requiresExplicitTangentEdges)
            }
            try await publishUpdate(rounded, of: version, feature, index, &result)
        case .cornerFillet(let parameters):
            let (version, edges) = try feature.validatedEdgeInputs(), solid = try result.target(version)
            let rounded = try await resolvingReference(from: version.featureId, role: .edges) {
                try await geometry.cornerFillet(solid, edges: edges, parameters: parameters)
            }
            try await publishUpdate(rounded, of: version, feature, index, &result)
        case .variableFillet(let parameters):
            let inputs = try feature.validatedVariableFilletInputs(), target = try result.target(inputs.target)
            let rounded = try await resolvingReference(from: inputs.target.featureId, role: .edges) {
                try await geometry.variableFillet(target, edge: inputs.edge, parameters: parameters)
            }
            try await publishUpdate(rounded, of: inputs.target, feature, index, &result)
        case .twoDistanceChamfer, .distanceAngleChamfer:
            let inputs = try feature.validatedFaceChamferInputs(), target = try result.target(inputs.target)
            let beveled = try await resolvingReference(from: inputs.target.featureId, role: .support) {
                switch feature.parameters {
                case .twoDistanceChamfer(let p):
                    return try await geometry.chamfer(target, edges: inputs.edges, referenceFace: inputs.face,
                                                      distance: p.distance, otherDistance: p.otherDistance)
                case .distanceAngleChamfer(let p):
                    return try await geometry.chamfer(target, edges: inputs.edges, referenceFace: inputs.face,
                                                      distance: p.distance, angle: p.angle)
                default: preconditionFailure()
                }
            }
            try await publishUpdate(beveled, of: inputs.target, feature, index, &result)
        case .importSTEP(_, let parts):
            var produced: [EvaluatedBody] = []
            for part in parts {
                try Task.checkCancellation()
                if let cached = importedScenes[part.payloadPath] {
                    produced.append(EvaluatedBody(version: BodyVersion(part.bodyId, feature.id), scene: cached, rgba: part.rgba))
                    continue
                }
                let solid: Solid
                if let decoded = decodedImports[part.payloadPath] {
                    solid = decoded
                } else {
                    guard let data = result.package.geometry[part.payloadPath] else {
                        throw GeometryFailure(.file, "An imported shape payload is missing.")
                    }
                    solid = try await geometry.decodeBRep(data, requiringSingleSolid: true)
                }
                let scene = try await geometry.scene(for: solid)
                importedScenes[part.payloadPath] = scene
                produced.append(EvaluatedBody(version: BodyVersion(part.bodyId, feature.id), scene: scene, rgba: part.rgba))
            }
            result.publish(produced, replacing: nil, by: feature.id)
        }
    }

    private func placeSolid(_ solid: Solid, with placement: AssemblyRigidPose) async throws -> Solid {
        guard !placement.isIdentity else { return solid }
        return try await geometry.transform(solid, by: ResolvedFaceMove(rotation: placement.rotation, translation: placement.translation))
    }

    private func solidInComponent(_ body: EvaluatedBody, componentID: CADID?, in part: PartEvaluation) async throws -> Solid {
        try await placeSolid(body.scene.solid, with: part.relativeComponentPlacement(from: body.version, to: componentID))
    }

    /// Reads an authored edge and expresses its exact geometry in the destination component.
    public func projectableEdge(_ key: String, on body: EvaluatedBody, destinationComponentID: CADID?,
                                in result: PartEvaluation) async throws -> GeometryService.ProjectableEdge {
        let edge = try await geometry.projectionGeometry(ofEdge: key, on: body.scene.solid)
        let relative = result.relativeComponentPlacement(from: body.version, to: destinationComponentID)
        guard !relative.isIdentity else { return edge }
        return switch edge {
        case .line(let start, let end):
            .line(start: relative.point(start), end: relative.point(end))
        case .circle(let center, let normal, let direction, let radius, let sweep, let closed):
            .circle(center: relative.point(center), normal: relative.rotation.act(normal), startDirection: relative.rotation.act(direction),
                    radius: radius, sweep: sweep, closed: closed)
        case .spline(let start, let first, let second, let end):
            .spline(start: relative.point(start), control1: relative.point(first), control2: relative.point(second), end: relative.point(end))
        }
    }

    /// Refreshes source-controlled curves and anchors before the caller solves the sketch.
    public func projectedSketchDraft(_ sourceDraft: SketchDraft, links: [FeatureInput], onto frame: SketchFrame,
                                     in result: PartEvaluation, destinationComponentID: CADID? = nil,
                                     worldProjectedEdgeIDs: Set<CADID> = []) async throws -> SketchDraft {
        var draft = sourceDraft
        for (index, input) in links.enumerated() {
            try Task.checkCancellation()
            guard case .projectedEdge(let source, let key, let entity) = input else { continue }
            func unavailable(_ detail: String, reason: BlockingReference.Reason) -> GeometryFailure {
                GeometryFailure(.reference, "Projected Edge \(index + 1): \(detail)", fields: .edges, sketchEntity: entity,
                                blockingReference: .init(featureID: source.featureId, field: .edges, reason: reason))
            }
            guard let body = result.versions[source] else {
                let detail = result.unavailableBodyMessage(source, fallback: "The source body is unavailable. Choose a replacement edge.")
                throw unavailable(detail, reason: .unavailableInput)
            }
            do {
                let edge = if worldProjectedEdgeIDs.contains(entity) {
                    try await projectableEdge(key, on: body, destinationComponentID: destinationComponentID, in: result)
                } else {
                    try await geometry.projectionGeometry(ofEdge: key, on: body.scene.solid)
                }
                let curve = try SketchProjection.curve(edge, in: frame, coordinateSpace: draft.coordinateSpace)
                try SketchProjection.update(curve, entity: entity, in: &draft)
            } catch let failure as GeometryFailure {
                switch failure.kind {
                case .reference, .invalidInput, .unsupportedTopology: throw unavailable(failure.message, reason: .missingReference)
                default: throw failure
                }
            }
        }
        return draft
    }

    private func modelPlane(for feature: Feature, in result: PartEvaluation, missing: String) async throws
        -> (origin: SIMD3<Double>, normal: SIMD3<Double>) {
        switch feature.inputs.dropFirst().first {
        case .datum(let datum):
            let frame = SketchFrame(datum)
            return (frame.origin, frame.normal)
        case .face(let support, let key) where key.isProvenanceKey:
            let body = try result.targetBody(support, role: .support)
            return try await resolvingReference(from: support.featureId, role: .support) {
                try await geometry.plane(ofFace: key, on: body.scene.solid)
            }
        default:
            throw GeometryFailure(.reference, missing, fields: .support)
        }
    }

    private func thinWallProfile(of draft: SketchDraft, thickness: Double, placement: ThinWallPlacement, anchor: CADID?) throws -> SketchDraft {
        do {
            return try draft.thinWallProfile(thickness: thickness, placement: placement, anchor: anchor)
        } catch ThinWallProfileError.path(let message) {
            throw GeometryFailure(.unsupportedTopology, message, fields: .profile)
        } catch ThinWallProfileError.thickness(let message) {
            throw GeometryFailure(.invalidInput, message, fields: .thinWallThickness)
        }
    }

    private func selectedProfile(_ draft: SketchDraft, selecting curveIDs: [CADID]?,
                                 region: SketchRegionReference?, producer: CADID) throws -> SketchDraft {
        if let region {
            let diagnostic = BlockingReference(featureID: producer, field: .profile, reason: .missingReference)
            let regions: [SketchRegion]
            do { regions = try SketchRegions.find(in: draft) }
            catch is CancellationError { throw CancellationError() }
            catch {
                throw GeometryFailure(.reference, error.localizedDescription, fields: .profile, blockingReference: diagnostic)
            }
            guard let resolved = regions.first(where: { $0.reference == region }) else {
                throw GeometryFailure(.reference, "The selected sketch region changed. Choose a replacement under Profile Geometry.",
                                      fields: .profile, blockingReference: diagnostic)
            }
            return resolved.draft
        }
        guard let curveIDs else {
            guard draft.entities.contains(where: \.contributesToProfile) else {
                throw GeometryFailure(.missingInput, "Choose a sketch with at least one profile edge.", fields: .profile)
            }
            return draft
        }
        var unavailable = Set(curveIDs)
        let entities = draft.entities.filter { entity in
            entity.contributesToProfile && unavailable.remove(entity.id) != nil
        }
        if let first = curveIDs.first(where: unavailable.contains) {
            throw GeometryFailure(.reference, "A selected contour is missing or no longer a profile edge. Repair the Selected Contours list.",
                                  fields: .profile, sketchEntity: first,
                                  blockingReference: .init(featureID: producer, field: .profile, reason: .missingReference))
        }
        return SketchDraft(entities: entities, coordinateSpace: draft.coordinateSpace)
    }

    private func revolveAxis(for feature: Feature, parameters: RevolveParameters, sketch: EvaluatedSketch,
                             profileID: CADID, in result: PartEvaluation) async throws -> (start: Point2, end: Point2) {
        switch parameters.axis {
        case .constructionLine(let id):
            do {
                return try RevolveParameters.constructionAxis(id, in: sketch.solution.sketch)
            } catch let failure as GeometryFailure {
                throw failure.identifyingMissingReference(from: profileID, fallbackRole: .axis)
            }
        case .sketchX:
            return (.zero, Point2(1, 0))
        case .sketchY:
            return (.zero, Point2(0, 1))
        case .referenceEdge:
            guard case .edge(let version, let key)? = feature.inputs.last else {
                throw GeometryFailure(.reference, "Choose a persistent straight edge for the revolve axis.", fields: .axis)
            }
            let body = try result.targetBody(version, role: .revolveAxis, label: "the revolve axis edge")
            return try await resolvingReference(from: version.featureId, role: .axis) {
                try await geometry.revolveAxis(ofEdge: key, on: body.scene.solid, in: sketch.frame)
            }
        }
    }

    private func extrusionEndFace(for feature: Feature, parameters: ExtrudeParameters, profile: SketchDraft,
                                  frame: SketchFrame, direction: Double, in result: PartEvaluation) async throws
        -> (origin: SIMD3<Double>, normal: SIMD3<Double>) {
        guard parameters.direction.supports(.toFace) else {
            throw GeometryFailure(.invalidInput, "To Face requires the Normal or Reverse direction.", fields: .support)
        }
        guard case .face(let version, let key)? = feature.inputs.dropFirst(parameters.mode == .newBody ? 1 : 2).first,
              key.isProvenanceKey else {
            throw GeometryFailure(.reference, "Choose a persistent planar termination face.", fields: .support)
        }
        let body = try result.targetBody(version, role: .termination)
        let plane = try await resolvingReference(from: version.featureId, role: .support) {
            try await geometry.plane(ofFace: key, on: body.scene.solid)
        }
        if parameters.requiresEndFaceCoverage {
            try await geometry.requireExtrusionFaceCoverage(profile, frame: frame, direction: direction,
                                                            on: body.scene.solid, face: key, pattern: parameters.pattern)
        }
        return offsetEndPlane(plane, by: parameters.endOffset, travel: frame.normal * direction)
    }

    private func offsetEndPlane(_ plane: (origin: SIMD3<Double>, normal: SIMD3<Double>),
                                by offset: Double?, travel: SIMD3<Double>) -> (origin: SIMD3<Double>, normal: SIMD3<Double>) {
        guard let offset, offset != 0 else { return plane }
        let towardStart = simd_dot(plane.normal, travel) > 0 ? -plane.normal : plane.normal
        return (plane.origin + offset * towardStart, plane.normal)
    }

    private func profile(_ feature: Feature, in result: PartEvaluation) throws -> (CADID, EvaluatedSketch) {
        guard case .profile(let profile) = feature.inputs.first else {
            throw GeometryFailure(.reference, "The profile sketch is unavailable.", fields: .profile)
        }
        guard let sketch = result.sketches[profile] else {
            throw GeometryFailure.unavailableInput("The profile sketch is unavailable.", producer: profile, field: .profile)
        }
        return (profile, sketch)
    }

    private func holeSketchLocations(_ selected: [CADID], sketchID: CADID, on face: SketchFrame,
                                     requiringEntry entry: (key: String, solid: Solid)?, in result: PartEvaluation) async throws
        -> [GeometryService.HoleSketchLocation] {
        guard let sketch = result.sketches[sketchID] else {
            throw GeometryFailure.unavailableInput("The hole layout sketch is unavailable. Choose another sketch.",
                                                   producer: sketchID, field: .profile)
        }
        guard HoleParameters.canProjectSketchCenters(from: sketch.frame, onto: face) else {
            throw GeometryFailure(.invalidInput, "Choose a layout sketch parallel to the hole entry face.", fields: .profile)
        }
        let centers = Dictionary(uniqueKeysWithValues: sketch.solution.sketch.entities.compactMap { entity in
            HoleParameters.sketchCenter(in: entity.curve).map { (entity.id, $0) }
        })
        var locations: [GeometryService.HoleSketchLocation] = []
        for (index, id) in selected.enumerated() {
            guard let center = centers[id] else {
                throw GeometryFailure(.reference, "Hole center \(index + 1) is unavailable. Choose a sketch point, circle, or arc to replace it.",
                                      fields: .profile, sketchEntity: id, inputIndex: index,
                                      blockingReference: .init(featureID: sketchID, field: .profile, reason: .missingReference))
            }
            let world = HoleParameters.projectSketchCenter(center, from: sketch.frame, onto: face)
            if let other = locations.firstIndex(where: { simd_distance($0.center, world) <= SketchSolver.linearTolerance }) {
                throw GeometryFailure(.invalidInput, "Hole center \(index + 1) coincides with center \(other + 1).",
                                      fields: .profile, sketchEntity: id, inputIndex: index)
            }
            if let entry, try await geometry.contains(world, onPlanarFace: entry.key, of: entry.solid) == false {
                throw GeometryFailure(.invalidInput, "Hole center \(index + 1) falls outside the selected entry face.",
                                      fields: .profile, sketchEntity: id, inputIndex: index)
            }
            locations.append((id, world))
        }
        return locations
    }

    private func sketchHoleLayout(_ sketch: CADID, in result: PartEvaluation) throws -> SketchFrame {
        guard let frame = result.sketches[sketch]?.frame else {
            throw GeometryFailure.unavailableInput("Choose an available layout sketch for the Hole.", producer: sketch, field: .profile)
        }
        return frame
    }

    private func sketchHoleCutter(on layout: SketchFrame, center: SIMD3<Double>, direction: HoleParameters.SketchDirection) -> SketchFrame {
        // The native cutter advances along the negative normal of its input frame.
        SketchFrame(origin: center, xDirection: layout.xDirection,
                    yDirection: direction == .normal ? -layout.yDirection : layout.yDirection)
    }

    private func holeCutterLength(_ parameters: HoleParameters, in frame: SketchFrame, targets: [SolidProperties]) -> Double {
        if case .blind(let depth) = parameters.depth { return depth }
        let through = ExtrudeParameters(distance: 1, direction: .reverse, mode: .cut, extent: .throughAll)
        let inward = -through.sweepRange(frame: frame, targets: targets).distance
        // Keep one complete tool even if only the entrance touches the stock.
        return max(inward, (parameters.seatDepth ?? 0) + 0.01)
    }

    private func repeatSeed(_ seed: Feature, for id: CADID, posedBy pose: AssemblyRigidPose,
                            stocks: [SolidProperties], in result: PartEvaluation) async throws -> (Solid, SketchFrame) {
        switch seed.parameters {
        case .extrude(let parameters):
            let prepared = try extrudeProfile(for: seed, parameters: parameters, in: result)
            let tools = try await extrudeProfileTools(prepared.draft, frame: prepared.frame, parameters: parameters,
                                                      targets: [], outputs: [])
            guard tools.count == 1, let tool = tools.first else {
                throw GeometryFailure(.unsupportedTopology, "Select an Extrude source that builds one swept tool. Its profile may include inner loops.",
                                      fields: .profile)
            }
            let placed = if pose.rotation.imag != .zero || pose.translation != .zero {
                try await geometry.transform(tool.solid, by: ResolvedFaceMove(rotation: pose.rotation, translation: pose.translation))
            } else { tool.solid }
            return (placed, pose.applied(to: prepared.frame))
        case .hole(let parameters):
            let inputs = try seed.validatedHoleInputs(parameters)
            let layout: SketchFrame, cutter: SketchFrame
            if let direction = parameters.sketchDirection, let sketchID = inputs.sketch, let centers = parameters.sketchCenters {
                layout = try sketchHoleLayout(sketchID, in: result)
                let locations = try await holeSketchLocations(centers, sketchID: sketchID, on: layout, requiringEntry: nil, in: result)
                cutter = sketchHoleCutter(on: layout, center: locations[0].center, direction: direction)
            } else {
                guard let entry = inputs.entry, let stock = result.versions[entry.owner] else {
                    throw GeometryFailure.unavailableInput("The original Hole entry stock is unavailable.", producer: seed.id, field: .profile)
                }
                let frames = try await geometry.holeFrames(of: entry.key, on: stock.scene.solid, preserving: parameters)
                layout = frames.layout
                if let sketchID = inputs.sketch, let centers = parameters.sketchCenters {
                    let locations = try await holeSketchLocations(centers, sketchID: sketchID, on: layout, requiringEntry: nil, in: result)
                    cutter = SketchFrame(origin: locations[0].center, xDirection: frames.cutter.xDirection, yDirection: frames.cutter.yDirection)
                } else { cutter = frames.cutter }
            }
            // Every copy starts in the posed entry plane and keeps its inward axis.
            // Bound the temporary drilling tool by the current stocks; the original Hole is never reapplied.
            let placedCutter = pose.applied(to: cutter)
            let length = holeCutterLength(parameters, in: placedCutter, targets: stocks)
            return (try await geometry.holeTool(parameters, frame: placedCutter, length: length, id: id), pose.applied(to: layout))
        default:
            throw GeometryFailure(.invalidInput, "Choose an earlier single-position Hole or distance Extrude.", fields: .profile)
        }
    }

    private func publishFeatureRepeat(_ parameters: FeatureRepeatParameters, feature: Feature, index: Int,
                                      result: inout PartEvaluation) async throws {
        let inputs = try feature.validatedRepeatInputs(mode: parameters.mode)
        let currentTargets = try result.repeatTargetVersions(source: inputs.source, mode: parameters.mode)
        guard let source = result.feature(id: inputs.source) else {
            throw GeometryFailure.unavailableInput("The source operation is unavailable.", producer: inputs.source, field: .profile)
        }
        let savedTargets = try scopedTargets(for: inputs.targets, in: result)
        guard currentTargets == inputs.targets else {
            throw GeometryFailure(.reference, "The repeat stock no longer matches the source. Reselect its source to repair the scope.",
                                  fields: .target,
                                  blockingReference: .init(featureID: inputs.source, field: .target, reason: .missingReference))
        }
        let pose = try result.repeatPlacement(from: inputs.source, to: currentTargets)
        let (seed, placedFrame) = try await repeatSeed(source, for: feature.id, posedBy: pose,
                                                       stocks: savedTargets.map { $0.body.scene.properties }, in: result)
        if case .circular(let circle) = parameters.cutPattern, case .extrude = source.parameters,
           case .profile(let id)? = source.inputs.first, let sketch = result.sketches[id] {
            try circle.validateCenter(in: sketch.solution.sketch.coordinateSpace)
        }
        let placements = repeatPlacements(parameters.cutPattern, in: placedFrame)
        let mode: ExtrudeParameters.Mode = parameters.mode == .cut ? .cut : .join
        let repeated: (solids: [Solid], positions: [Set<Int>])
        do {
            repeated = try await geometry.repeatFeature(stocks: savedTargets.map { $0.body.scene.solid }, seed: seed,
                                                        placements: placements, mode: mode, id: feature.id)
        } catch let failure as GeometryFailure {
            if failure.fields == [.profile], let slot = failure.inputIndex {
                throw GeometryFailure(failure.kind, "Position \(slot + 1). \(failure.message)", fields: parameters.countField, inputIndex: slot)
            }
            if failure.fields == [.target], let slot = failure.inputIndex, savedTargets.indices.contains(slot) {
                throw GeometryFailure(failure.kind, "Could not repeat on \(savedTargets[slot].label). \(failure.message)", fields: .target, inputIndex: slot)
            }
            throw failure
        }
        let copies = Set(1..<parameters.count)
        guard repeated.solids.count == savedTargets.count, repeated.positions.count == savedTargets.count,
              repeated.positions.allSatisfy({ !$0.isEmpty && $0.isSubset(of: copies) }),
              Set(repeated.positions.flatMap { $0 }) == copies else {
            throw GeometryFailure(.kernel, "The repeat proof does not match its selected stocks and positions.")
        }
        var updates: [EvaluatedBody] = [], changes: [FeatureRepeatResult] = []
        for (offset, selected) in savedTargets.enumerated() {
            try Task.checkCancellation()
            let target = selected.body
            let scene = try await geometry.scene(for: repeated.solids[offset])
            let volume = scene.properties.volume - target.scene.properties.volume
            guard scene.properties.solidCount == 1, volume.isFinite, parameters.mode == .cut ? volume < 0 : volume > 0 else {
                throw GeometryFailure(.invalidShape, "Repeat on \(selected.label) must change material and leave one solid.",
                                      fields: .target, inputIndex: offset)
            }
            updates.append(EvaluatedBody(version: BodyVersion(target.id, feature.id), scene: scene, rgba: target.rgba))
            changes.append(FeatureRepeatResult(target: target.version, positions: repeated.positions[offset], volumeChange: volume))
        }
        try Task.checkCancellation()
        result.package.manifest.features[index].outputs = inputs.targets.map { .updating($0.bodyId) }
        result.publish(updates, replacing: inputs.targets, by: feature.id)
        result.repeatSourceFrames[feature.id] = placedFrame
        result.repeatResults[feature.id] = changes
    }

    private func repeatPlacements(_ pattern: CutPattern, in frame: SketchFrame) -> [ResolvedFaceMove] {
        let identity = AssemblyRigidPose.identity.rotation
        switch pattern {
        case .rectangular(let grid):
            return (0..<grid.rows).flatMap { row in
                (0..<grid.columns).map { column in
                    ResolvedFaceMove(rotation: identity, translation: grid.displacement(row: row, column: column, in: frame))
                }
            }
        case .circular(let circle):
            let center = frame.world(circle.center)
            return (0..<circle.count).map { index in
                let rotation = simd_quatd(angle: circle.angle(at: index), axis: frame.normal)
                return ResolvedFaceMove(rotation: rotation, translation: center - rotation.act(center))
            }
        }
    }

    typealias GroupedHolePosition = (offset: Int, location: GeometryService.HoleSketchLocation)

    static func groupedHolePositions(_ parameters: HoleParameters, layout: SketchFrame, cutterFrame: SketchFrame,
                                      sketchLocations: [GeometryService.HoleSketchLocation]?, id: CADID) -> [GroupedHolePosition] {
        if let sketchLocations { return sketchLocations.enumerated().map { ($0.offset, $0.element) } }
        let seed = (offset: 0, location: (id: id, center: cutterFrame.origin))
        guard let pattern = parameters.pattern, parameters.coincidentCircularPattern == nil else { return [seed] }
        return [seed] + pattern.holePositions.enumerated().dropFirst().compactMap { offset, address in
            guard !parameters.omittedPositions.contains(address) else { return nil }
            let point: Point2
            let key: String
            switch (pattern, address) {
            case (.rectangular(let grid), .rectangular(let row, let column)):
                point = parameters.center + grid.offset(row: row - 1, column: column - 1)
                key = "grid/\(row)/\(column)"
            case (.circular(let circle), .circular(let instance)):
                let angle = circle.angle(at: instance - 1), c = cos(angle), s = sin(angle)
                let delta = parameters.center - circle.center
                point = circle.center + Point2(c * delta.x - s * delta.y, s * delta.x + c * delta.y)
                key = "circle/\(instance)"
            default: return nil
            }
            return (offset, (CADID.derived(from: "grouped-hole/\(id)/\(key)"), layout.world(point)))
        }
    }

    private func publishGroupedHole(_ parameters: HoleParameters, layout: SketchFrame, cutterFrame: SketchFrame,
                                    sketchLocations: [GeometryService.HoleSketchLocation]?, targets: [ScopedTarget],
                                    feature: Feature, index: Int, result: inout PartEvaluation) async throws {
        let positions = Self.groupedHolePositions(parameters, layout: layout, cutterFrame: cutterFrame,
                                             sketchLocations: sketchLocations, id: feature.id)
        let length = holeCutterLength(parameters, in: cutterFrame, targets: targets.map { $0.body.scene.properties })
        let cutter = try await geometry.holeTool(parameters, frame: cutterFrame, length: length, id: feature.id)
        let cuts: (solids: [Solid], positions: [Set<Int>])
        do {
            cuts = try await geometry.cutGroupedHole(targets.map { $0.body.scene.solid }, cutter: cutter,
                                                     at: positions.map(\.location), origin: cutterFrame.origin,
                                                     preservingSeedIdentity: sketchLocations == nil)
        } catch let failure as GeometryFailure {
            throw groupedHoleFailure(failure, positions: positions, parameters: parameters, targets: targets)
        }
        guard cuts.solids.count == targets.count, cuts.positions.count == targets.count,
              cuts.positions.allSatisfy({ !$0.isEmpty && $0.allSatisfy(positions.indices.contains) }),
              Set(cuts.positions.flatMap { $0 }) == Set(positions.indices) else {
            throw GeometryFailure(.kernel, "The native Hole results do not match the selected bodies and drill positions.")
        }

        let authoredCount = parameters.pattern?.holePositions.count ?? positions.count
        let omitted = (parameters.pattern?.holePositions ?? []).enumerated().compactMap { index, position in
            parameters.omittedPositions.contains(position) ? index + 1 : nil
        }
        let coincident = parameters.coincidentCircularPattern == nil ? [] : Array(2...authoredCount).filter { !omitted.contains($0) }
        let omittedOrCoincident = Set(omitted + coincident)
        let tracksPositions = parameters.pattern != nil || sketchLocations != nil
        var updates: [EvaluatedBody] = [], removals: [ScopedCutRemoval] = [], positionOffsets: [BodyVersion: Set<Int>] = [:]
        for offset in targets.indices {
            try Task.checkCancellation()
            let selected = targets[offset], target = selected.body
            let scene: SolidScene
            do {
                scene = try await geometry.scene(for: cuts.solids[offset])
            } catch let failure as GeometryFailure {
                throw groupedHoleFailure(failure, positions: positions, parameters: parameters, targets: targets, targetIndex: offset)
            }
            let removed = target.scene.properties.volume - scene.properties.volume
            guard scene.properties.solidCount == 1, removed.isFinite, removed > 0 else {
                throw GeometryFailure(.noMaterialEffect, "Could not drill \(selected.label). The Hole must remove measurable material and leave one solid.",
                                      fields: .target, inputIndex: offset)
            }
            let version = BodyVersion(target.id, feature.id)
            let authoredOffsets = Set(cuts.positions[offset].map { positions[$0].offset })
            let diagnostics: CutPatternDiagnostics? = if tracksPositions {
                CutPatternDiagnostics(positionsWithoutMaterial: (1...authoredCount).filter { position in
                    !omittedOrCoincident.contains(position) && !authoredOffsets.contains(position - 1)
                }, coincidentPositions: coincident, omittedPositions: omitted)
            } else { nil }
            updates.append(EvaluatedBody(version: version, scene: scene, rgba: target.rgba))
            removals.append(ScopedCutRemoval(target: target.version, removedVolume: removed, patternDiagnostics: diagnostics))
            positionOffsets[version] = authoredOffsets
        }
        try Task.checkCancellation()
        let versions = targets.map { $0.body.version }
        result.package.manifest.features[index].outputs = versions.map { .updating($0.bodyId) }
        result.publish(updates, replacing: versions, by: feature.id)
        result.scopedCutRemovals[feature.id] = removals
        if tracksPositions {
            result.patternCutDiagnostics[feature.id] = CutPatternDiagnostics(positionsWithoutMaterial: [],
                coincidentPositions: coincident, omittedPositions: omitted)
        }
        result.holeCutPositionOffsets.merge(positionOffsets) { _, replacement in replacement }
    }

    private func groupedHoleFailure(_ failure: GeometryFailure, positions: [GroupedHolePosition], parameters: HoleParameters,
                                    targets: [ScopedTarget], targetIndex: Int? = nil) -> GeometryFailure {
        if let index = targetIndex ?? (failure.fields.contains(.target) ? failure.inputIndex : nil), targets.indices.contains(index) {
            return GeometryFailure(failure.kind, "Could not drill \(targets[index].label). \(failure.message)", fields: .target,
                                   inputIndex: index, blockingReference: failure.blockingReference)
        }
        guard failure.fields.contains(.profile), let index = failure.inputIndex, positions.indices.contains(index) else { return failure }
        let placement = positions[index], offset = placement.offset
        if parameters.sketchCenters != nil {
            return GeometryFailure(failure.kind, "Hole center \(offset + 1). \(failure.message)", fields: .profile,
                                   sketchEntity: placement.location.id, inputIndex: offset)
        }
        let addresses = parameters.pattern?.holePositions ?? []
        guard addresses.indices.contains(offset) else {
            return GeometryFailure(failure.kind, failure.message, fields: .centerX, .centerY, inputIndex: offset)
        }
        let address = addresses[offset], message = "\(address.title). \(failure.message)"
        switch address {
        case .rectangular: return GeometryFailure(failure.kind, message, fields: .columns, .rows, inputIndex: offset)
        case .circular: return GeometryFailure(failure.kind, message, fields: .instances, inputIndex: offset)
        }
    }

    private func requireTarget(_ feature: Feature, in result: PartEvaluation, role: PartEvaluation.Operand = .target,
                               kind: GeometryFailure.Kind = .reference, message: String) throws -> EvaluatedBody {
        guard case .target(let version) = feature.inputs.first else {
            throw kind == .reference ? GeometryFailure(kind, message, fields: .target) : GeometryFailure(kind, message)
        }
        return try result.targetBody(version, role: role)
    }

    private func sweepTarget(_ feature: Feature, mode: ExtrudeParameters.Mode, in result: PartEvaluation) throws -> EvaluatedBody? {
        guard mode != .newBody else { return nil }
        guard case .target(let version) = feature.inputs.dropFirst().first else {
            throw GeometryFailure(.reference, "Select a target body.", fields: .target)
        }
        guard !feature.inputs.dropFirst(2).contains(where: { if case .target = $0 { true } else { false } }) else {
            throw GeometryFailure(.invalidInput, "Enable multiple targets before selecting additional bodies.", fields: .target)
        }
        return try result.targetBody(version)
    }

    private func extrudeProfile(for feature: Feature, parameters: ExtrudeParameters, in result: PartEvaluation) throws
        -> (draft: SketchDraft, frame: SketchFrame) {
        let (producer, sketch) = try profile(feature, in: result)
        let frame: SketchFrame
        do {
            frame = try ExtrudeParameters.startFrame(from: sketch.frame, offset: parameters.startOffset)
        } catch let issue as ModelInputError {
            throw GeometryFailure(.invalidInput, issue.message, fields: .startOffset)
        }
        let source = try selectedProfile(sketch.solution.sketch, selecting: parameters.profileCurveIDs,
                                         region: parameters.profileRegion, producer: producer)
        let draft = try parameters.thinWallThickness.map {
            try thinWallProfile(of: source, thickness: $0, placement: parameters.thinWallPlacement, anchor: parameters.thinWallAnchor)
        } ?? source
        return (draft, frame)
    }

    private func extrudeProfileTools(_ draft: SketchDraft, frame: SketchFrame, parameters: ExtrudeParameters,
                                     targets: [SolidProperties], outputs: [FeatureOutput]) async throws -> [GeometryService.ExtrudedBody] {
        let range = parameters.sweepRange(frame: frame, targets: targets)
        return try await geometry.extrude(draft, frame: frame, start: range.start, distance: range.distance,
                                          mode: parameters.mode, extent: parameters.extent, outputs: outputs,
                                          draftAngle: parameters.draftAngle ?? 0)
    }

    private func revolveProfileTools(for feature: Feature, parameters: RevolveParameters, in result: PartEvaluation) async throws
        -> (solids: [GeometryService.ExtrudedBody], frame: SketchFrame) {
        let (job, frame) = try await revolveProfileJob(for: feature, parameters: parameters, in: result)
        return (try await geometry.executeProfile(job), frame)
    }

    private func revolveProfileJob(for feature: Feature, parameters: RevolveParameters, in result: PartEvaluation) async throws
        -> (job: GeometryService.BodyJob, frame: SketchFrame) {
        let (producer, sketch) = try profile(feature, in: result)
        do {
            try parameters.validatePattern(in: sketch.solution.sketch.coordinateSpace)
        } catch let issue as ModelInputError {
            throw GeometryFailure(.invalidInput, issue.message, fields: issue.fields.first ?? .profile)
        }
        let source = try selectedProfile(sketch.solution.sketch, selecting: parameters.profileCurveIDs,
                                        region: parameters.profileRegion, producer: producer)
        let axis = try await revolveAxis(for: feature, parameters: parameters, sketch: sketch, profileID: producer, in: result)
        let draft = try parameters.thinWallThickness.map {
            try thinWallProfile(of: source, thickness: $0, placement: parameters.thinWallPlacement, anchor: parameters.thinWallAnchor)
        } ?? source
        let sweep = try parameters.sweep(from: sketch.frame, about: axis)
        let job = geometry.revolutionJob(draft, frame: sweep.frame, axis: axis, angle: sweep.angle,
                                         mode: parameters.mode, outputs: parameters.mode == .newBody ? feature.outputs : [])
        return (job, sketch.frame)
    }

    private typealias ScopedTarget = (body: EvaluatedBody, label: String)

    private func scopedProfileTargets(for feature: Feature, in result: PartEvaluation) throws -> [ScopedTarget] {
        try scopedTargets(for: feature.validatedScopedProfileInputs(), in: result)
    }

    private func scopedTargets(for versions: [BodyVersion], in result: PartEvaluation) throws -> [ScopedTarget] {
        let names = Dictionary(uniqueKeysWithValues: result.package.manifest.bodies.map { ($0.id, $0.name) })
        return try versions.enumerated().map { offset, version in
            let slot = "target \(offset + 1)"
            let label = names[version.bodyId].map { "\(slot) (\($0))" } ?? slot
            return (try result.targetBody(version, inputIndex: offset, label: label), label)
        }
    }

    private func publishScopedProfile(_ solids: [GeometryService.ExtrudedBody], for targets: [ScopedTarget],
                                      pattern: (CutPattern, SketchFrame)?, feature: Feature, index: Int,
                                      result: inout PartEvaluation) async throws {
        let tools = solids.map(\.solid)
        if feature.isScopedProfileJoin {
            try await publishScopedProfileJoin(tools, for: targets, pattern: pattern, feature: feature, index: index, result: &result)
            return
        }
        var updates: [EvaluatedBody] = [], removals: [ScopedCutRemoval] = []
        updates.reserveCapacity(targets.count)
        removals.reserveCapacity(targets.count)
        for (offset, selected) in targets.enumerated() {
            try Task.checkCancellation()
            let target = selected.body
            do {
                let cut = if let (pattern, frame) = pattern {
                    try await geometry.cut(target.scene.solid, with: tools, pattern: pattern, frame: frame)
                } else {
                    try await geometry.cut(target.scene.solid, with: tools)
                }
                let scene = try await geometry.scene(for: cut)
                let removed = target.scene.properties.volume - scene.properties.volume
                // The native Cut has already checked measurable removal and exactly one valid solid.
                guard scene.properties.solidCount == 1, removed.isFinite, removed > 0 else {
                    throw GeometryFailure(.noMaterialEffect, "The Cut must remove measurable material and leave one solid.")
                }
                updates.append(EvaluatedBody(version: BodyVersion(target.id, feature.id), scene: scene, rgba: target.rgba))
                removals.append(ScopedCutRemoval(target: target.version, removedVolume: removed,
                                                patternDiagnostics: pattern == nil ? nil : geometry.cutPatternDiagnostics(of: cut)))
            } catch let failure as GeometryFailure {
                throw GeometryFailure(failure.kind, "Could not cut \(selected.label). \(failure.message)",
                                      fields: .target, inputIndex: offset, blockingReference: failure.blockingReference)
            }
        }
        try Task.checkCancellation()
        // A late no-op, invalid solid, tessellation failure, or cancellation leaves every input active.
        let versions = targets.map { $0.body.version }
        result.package.manifest.features[index].outputs = versions.map { .updating($0.bodyId) }
        result.publish(updates, replacing: versions, by: feature.id)
        result.scopedCutRemovals[feature.id] = removals
    }

    private func publishScopedProfileJoin(_ tools: [Solid], for targets: [ScopedTarget], pattern: (CutPattern, SketchFrame)?,
                                          feature: Feature, index: Int, result: inout PartEvaluation) async throws {
        guard let primary = targets.first?.body else { throw GeometryFailure(.missingInput, "Choose a primary target body.", fields: .target) }
        let joined: (solid: Solid, addedVolume: Double)
        let scene: SolidScene
        do {
            joined = try await geometry.joinProfile(stocks: targets.map { $0.body.scene.solid }, tools: tools,
                                                    pattern: pattern?.0, frame: pattern?.1)
            scene = try await geometry.scene(for: joined.solid)
        } catch let failure as GeometryFailure where failure.fields.contains(.target) {
            guard let slot = failure.inputIndex, targets.indices.contains(slot) else { throw failure }
            throw GeometryFailure(failure.kind, "Could not join \(targets[slot].label). \(failure.message)",
                                  fields: .target, inputIndex: slot, blockingReference: failure.blockingReference)
        }
        guard scene.properties.solidCount == 1, joined.addedVolume.isFinite, joined.addedVolume > 0 else {
            throw GeometryFailure(.invalidShape, "Join must add measurable material beyond the selected bodies and leave one solid.",
                                  fields: .target)
        }
        try Task.checkCancellation()
        let absorbed = targets.dropFirst().map { $0.body.version }
        let updated = EvaluatedBody(version: BodyVersion(primary.id, feature.id), scene: scene, rgba: primary.rgba)
        result.package.manifest.features[index].outputs = [.updating(primary.id)]
        result.publish([updated], replacing: primary.version, consuming: absorbed, by: feature.id)
        result.scopedJoinResults[feature.id] = .init(primary: primary.version, absorbed: absorbed, addedVolume: joined.addedVolume)
    }

    private func joinsSketchSupport(_ feature: Feature, target: CADID, in result: PartEvaluation) -> Bool {
        guard case .profile(let id)? = feature.inputs.first,
              let sketch = result.feature(id: id),
              case .face(let support, _)? = sketch.inputs.first else { return false }
        return support.bodyId == target
    }

    private func publishSweep(_ solids: [GeometryService.ExtrudedBody], mode: ExtrudeParameters.Mode, target: EvaluatedBody?,
                              feature: Feature, index: Int, result: inout PartEvaluation,
                              pattern: (CutPattern, SketchFrame)? = nil, allowsSupportJoin: Bool = false) async throws {
        if let target {
            let tools = solids.map(\.solid)
            let solid: Solid
            do {
                solid = if let (pattern, frame) = pattern {
                    try await geometry.cut(target.scene.solid, with: tools, pattern: pattern, frame: frame, joining: mode == .join)
                } else {
                    try await geometry.cut(target.scene.solid, with: tools, joining: mode == .join)
                }
            } catch let failure as GeometryFailure where allowsSupportJoin && failure.kind == .noMaterialEffect {
                // A boss starting exactly on its supported face shares a face with stock.
                // Prove a connected, manifold union with added volume before retaining it.
                solid = try await geometry.joinProfile(stocks: [target.scene.solid], tools: tools, pattern: pattern?.0,
                                                       frame: pattern?.1).solid
            }
            try await publishUpdate(solid, of: target.version, feature, index, &result)
            if mode == .cut && pattern != nil {
                result.patternCutDiagnostics[feature.id] = geometry.cutPatternDiagnostics(of: solid)
            }
        } else {
            var added: [(key: String, scene: SolidScene, sweepCaps: SweepCapKeys?)] = []
            added.reserveCapacity(solids.count)
            for item in solids { added.append((item.profileKey, try await geometry.scene(for: item.solid), item.sweepCaps)) }
            try publishBodies(added, for: feature, at: index, result: &result)
        }
    }

    private func evaluateSurface(_ design: SurfaceDesign, _ feature: Feature, _ index: Int,
                                 _ result: inout PartEvaluation) async throws {
        let root = result.package.manifest.components.first?.id
        func source(_ id: CADID) throws -> SurfaceDesign {
            guard result.states[id] == .valid, let upstream=result.feature(id:id),
                  (upstream.componentID ?? root) == (feature.componentID ?? root),
                  case .spatial(.surface(let panel)) = upstream.parameters, panel.sew == nil else {
                throw SketchError.invalid("Restore the upstream surface in this component.")
            }
            return panel
        }
        if let ids=design.sew {
            let sheets = try ids.map { id -> Solid in
                guard try source(id).depth == 0,
                      let sheet=result.versions.first(where:{$0.key.featureId == id})?.value else {
                    throw SketchError.invalid("Restore the zero-thickness source sheet.")
                }
                return sheet.scene.solid
            }
            try await publishGeneratedBody(geometry.sewSheets(sheets,id:feature.id),feature,index,&result,name:"Sewn solid")
            return
        }
        let resolved = try design.resolvingSurfaces(source)
        if resolved != design {
            result.package.manifest.features[index].parameters = .spatial(.surface(resolved))
        }
        try await publishGeneratedBody(geometry.surfaceDesign(resolved, id: feature.id), feature, index, &result,
                                       name: resolved.depth == 0 ? "Surface sheet" : nil)
    }

    private func publishGeneratedBody(_ solid: Solid, _ feature: Feature, _ index: Int,
                                      _ result: inout PartEvaluation, name: String? = nil) async throws {
        guard let key = feature.parameters.generatedBodyKey(for: feature.id) else {
            throw GeometryFailure(.invalidInput, "Missing output identity for \(feature.parameters.title).")
        }
        try publishBodies([(key, try await geometry.scene(for: solid), nil)], initialName: name ?? feature.parameters.title,
                          for: feature, at: index, result: &result)
    }

    private func publishUpdate(_ solid: Solid, of target: BodyVersion, _ feature: Feature,
                               _ index: Int, _ result: inout PartEvaluation) async throws {
        let scene = try await geometry.scene(for: solid)
        publishUpdate(scene, of: target, feature, index, &result)
    }

    private func publishUpdate(_ scene: SolidScene, of target: BodyVersion, _ feature: Feature,
                               _ index: Int, _ result: inout PartEvaluation) {
        let updated = EvaluatedBody(version: BodyVersion(target.bodyId, feature.id), scene: scene, rgba: result.versions[target]?.rgba)
        var outputs = feature.outputs.filter { $0.disposition == .create }
        outputs.append(.updating(target.bodyId))
        result.package.manifest.features[index].outputs = outputs
        result.publish([updated], replacing: target, consuming: feature.consumedOperands, by: feature.id)
    }

    private func publishPattern(_ placements: [BodyPatternParameters.Placement], mode: BodyCopyResult,
                                source: EvaluatedBody, feature: Feature,
                                index: Int, result: inout PartEvaluation) async throws {
        guard !placements.isEmpty else {
            throw GeometryFailure(.invalidInput, "Keep at least one body copy in addition to the source.")
        }
        guard mode == .joinSource else {
            let copies = try await geometry.patternScenes(of: source.scene, placements: placements)
            let bodies = try publishBodies(copies.map { ($0.key, $0.scene, nil) }, copyingFrom: source,
                                           for: feature, at: index, result: &result)
            // Keep the resolved placement by output ID. Recreating every placement for
            // each authored pose makes opening a large pattern quadratic.
            var byBody: [CADID: BodyCopyPlacement] = [:]
            for (body, placement) in zip(bodies, placements) { byBody[body.id] = placement.bodyPlacement }
            result.patternPlacements[feature.id] = byBody
            return
        }
        let copies = try await geometry.patternSolids(of: source.scene.solid, placements: placements)
        let joined: Solid
        do {
            joined = try await geometry.joinBodyCopies(source.scene.solid, copies: copies, id: feature.id)
        } catch let failure as GeometryFailure
            where [.emptyResult, .multipleResults, .noMaterialEffect, .invalidShape].contains(failure.kind) {
            let fields: [ModelInputError.Field] = switch feature.parameters {
            case .pointPattern: [.profile]
            case .bodyPattern(let p):
                switch p.pattern {
                case .rectangular(let g) where g.rows == 1: [.columnSpacing]
                case .rectangular(let g) where g.columns == 1: [.rowSpacing]
                case .rectangular: [.columnSpacing, .rowSpacing]
                case .circular where p.axialStep != nil: [.patternCenterX, .patternCenterY, .sweep, .axialStep]
                case .circular: [.patternCenterX, .patternCenterY, .sweep]
                }
            default: [.instances, .path]
            }
            throw GeometryFailure(failure.kind, failure.message, fields: fields)
        }
        try await publishUpdate(joined, of: source.version, feature, index, &result)
        result.joinedBodyCopies[feature.id] = zip(placements, copies).map { placement, copy in
            JoinedBodyCopy(key: copy.key, label: placement.label, placement: placement.bodyPlacement, solid: copy.solid)
        }
    }

    @discardableResult
    private func publishBodies(_ added: [(key: String, scene: SolidScene, sweepCaps: SweepCapKeys?)],
                               copyingFrom original: EvaluatedBody? = nil, initialName: String? = nil,
                               replacing source: (body: EvaluatedBody, with: SolidScene?)? = nil,
                               reserving dormantKey: String? = nil,
                               for feature: Feature, at index: Int, result: inout PartEvaluation) throws -> [EvaluatedBody] {
        try Task.checkCancellation()
        var outputs = feature.outputs.filter { $0.disposition == .create }
        var records: [BodyRecord] = [], produced: [EvaluatedBody] = []
        if let (source, replacement) = source {
            outputs.insert(.updating(source.id), at: 0)
            if let replacement {
                produced.append(EvaluatedBody(version: BodyVersion(source.id, feature.id), scene: replacement, rgba: source.rgba))
            }
        }
        // Seed only new records. Replayed and suppressed outputs keep independent finishes and densities.
        let samePurchase: Bool = switch feature.parameters {
        case .bodyPattern(let p): p.samePurchase
        case .pointPattern(let p): p.samePurchase
        default: false
        }
        var sourceRecord: BodyRecord?
        // Keep the persisted order, including omitted positions, while matching a batch in one pass.
        var slotByKey: [String: Int] = [:]
        for index in outputs.indices { slotByKey[outputs[index].provenanceKey] = index }
        func reserve(_ key: String, sweepCaps: SweepCapKeys?) -> CADID {
            let priorIndex = slotByKey[key]
            let prior = priorIndex.map { outputs[$0] }
            let output = FeatureOutput(prior?.bodyId ?? CADID(), .create, key, sweepCaps: prior?.sweepCaps ?? sweepCaps)
            if let priorIndex { outputs[priorIndex] = output }
            else {
                slotByKey[key] = outputs.count
                outputs.append(output)
                if records.isEmpty, let original {
                    sourceRecord = result.package.manifest.bodies.first { $0.id == original.id }
                }
                let name = initialName ?? "Body \(result.package.manifest.bodies.count + records.count + 1)"
                records.append(BodyRecord(id: output.bodyId, name: name, appearance: sourceRecord?.appearance ?? .default,
                                          densityKgM3: sourceRecord?.densityKgM3,
                                          procurement: samePurchase || sourceRecord?.procurement?.group == nil ? sourceRecord?.procurement : nil))
            }
            return output.bodyId
        }
        for item in added {
            let body = reserve(item.key, sweepCaps: item.sweepCaps)
            produced.append(EvaluatedBody(version: BodyVersion(body, feature.id), scene: item.scene, rgba: original?.rgba))
        }
        if let dormantKey { _ = reserve(dormantKey, sweepCaps: nil) }
        result.package.manifest.bodies += records
        result.package.manifest.features[index].outputs = outputs
        result.publish(produced, replacing: source?.body.version, by: feature.id)
        return produced
    }
}

private extension GeometryFailure {
    static func unavailableInput(_ message: String, producer: CADID, field: ModelInputError.Field,
                                 inputIndex: Int? = nil) -> Self {
        Self(.reference, message, fields: field, inputIndex: inputIndex,
             blockingReference: .init(featureID: producer, field: field, reason: .unavailableInput))
    }
}

extension PartManifest {
    /// Count modeled results without evaluating a gallery model or loading its BReps.
    /// A suppressed branch can invalidate downstream features, so defer to evaluation in that case.
    public var plannedBodyCount: Int? {
        var ids = Set<CADID>()
        for feature in features {
            guard feature.enabled else { return nil }
            for operand in feature.consumedOperands { ids.remove(operand.bodyId) }
            for result in feature.outputs { ids.insert(result.bodyId) }
        }
        return ids.count
    }
}

extension Feature {
    var consumedOperands: [BodyVersion] {
        if isScopedProfileJoin { return Array(profileJoinTargets.dropFirst()) }
        guard case .boolean(_, keepTool: false, _) = parameters else { return [] }
        return booleanTools
    }

    fileprivate var updatedTargets: [BodyVersion] {
        guard !inputs.isEmpty else { return [] }
        let bodyIDs = Set(outputs.lazy.filter { $0.disposition == .update }.map(\.bodyId))
        return inputs.compactMap {
            if case .target(let target) = $0, bodyIDs.contains(target.bodyId) { return target }
            return nil
        }
    }

    fileprivate var materialChangeTargets: [BodyVersion] {
        switch parameters {
        case .extrude(let p) where p.mode != .newBody: break
        case .revolve(let p) where p.mode != .newBody: break
        case .sweep(let p) where p.mode != .newBody: break
        case .pathPattern(let p) where p.result == .joinSource: break
        case .pointPattern(let p) where p.result == .joinSource: break
        case .bodyPattern(let p) where p.result == .joinSource: break
        case .bodyMirror(let p) where p.result == .joinSource: break
        case .loftOnBody, .bodySplit, .hole, .repeatFeature, .thread, .shell, .draft, .localFace, .boolean, .bodyScale,
             .fillet, .cornerFillet, .variableFillet, .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: break
        default: return []
        }
        return inputs.compactMap { if case .target(let version) = $0 { version } else { nil } }
    }

    fileprivate var command: ModelDiagnostics.Command {
        switch parameters {
        case .sketch, .spatial(.path): .sketch
        case .extrude(let p): p.mode == .cut ? .cut : .extrude
        case .revolve: .revolve
        case .loft, .hollowLoft, .loftOnBody, .spatial: .loft
        case .sweep: .sweep; case .hole: .hole; case .repeatFeature: .repeatFeature; case .boolean: .boolean
        case .chamfer, .twoDistanceChamfer, .distanceAngleChamfer: .chamfer
        case .localFace: .localFace; case .shell: .shell; case .draft: .draft; case .transform: .transform
        case .thread: .thread; case .sheetMetal: .sheetMetal; case .spurGear: .spurGear; case .gearRack: .gearRack
        case .helicalCoil: .helicalCoil; case .socketHeadFastener: .socketHeadFastener
        case .leadScrew: .leadScrew; case .matchingNut: .matchingNut
        case .pathPattern: .pathPattern; case .pointPattern: .pointPattern; case .bodyPattern: .bodyPattern
        case .bodyMirror: .bodyMirror; case .bodySplit: .bodySplit; case .bodyScale: .bodyScale
        case .bodyInstance: .bodyInstance; case .fittedPart: .fittedPart
        case .fillet, .cornerFillet, .variableFillet: .fillet; case .importSTEP: .stepImport
        }
    }
}

private extension ShellParameters.Mounts {
    func build(on shell: Solid, stock: EvaluatedBody, opening: String, depth: Double?, wall: Double,
               floor: Double, id: CADID, geometry: GeometryService) async throws -> Solid {
        let solid = stock.scene.solid
        let mesh = stock.scene.mesh
        let key = mesh.preferredFaceReference(opening)
        let plane = try await geometry.planarFaceCentroid(of: key, on: solid)
        let blankDepth: Double
        if let depth {
            blankDepth = depth
        } else {
            let choices = try await geometry.shellFaceOpenings(of: solid)
            guard let choice = choices.first(where: { mesh.faceReferences[$0.ordinal] == key }) else {
                throw ModelInputError("Choose a supported enclosure opening to locate the mounting floor.", fields: .support)
            }
            blankDepth = choice.depth
        }
        let cavity = blankDepth - floor
        guard height <= cavity else {
            throw ModelInputError("Boss height exceeds the available depth above the floor. Reduce the height or floor thickness.", fields: .amount)
        }
        let axes = try SketchFrame.planar(origin: plane.centroid, normal: plane.normal, preserving: nil)
        let center = plane.centroid - axes.normal * cavity
        let x = axes.xDirection, y = axes.yDirection
        let seed = center - x * (Double(columns - 1) * pitchX / 2) - y * (Double(rows - 1) * pitchY / 2)
        let frame = SketchFrame(origin: seed, xDirection: x, yDirection: y)
        let count = columns * rows
        var pattern: CutPattern?
        if count > 1 {
            pattern = .rectangular(try .init(columns: columns, rows: rows,
                                            columnSpacing: columns > 1 ? pitchX : 0, rowSpacing: rows > 1 ? pitchY : 0))
        }

        func extrude(_ curves: [Curve], _ label: String, _ basis: SketchFrame, _ distance: Double) async throws -> Solid {
            let draft = SketchDraft(entities: curves.enumerated().map { i, curve in
                SketchEntity(curve, id: .derived(from: "mounts/\(id)/\(label)/\(i)"))
            })
            let bodies = try await geometry.extrude(draft, frame: basis, distance: distance)
            guard bodies.count == 1, let body = bodies.first else {
                throw ModelInputError("Could not form a continuous mounting boss.", fields: .profile)
            }
            return body.solid
        }

        let r = diameter / 2
        var boss = try await extrude([.circle(center: .zero, radius: r)], "post", frame, height)
        if ribLength > 0 {
            let thickness = ribThickness(wall: wall)
            let a = Point2(0.7 * r, 0), b = Point2(r + ribLength, 0), c = Point2(a.x, height * 0.8)
            var ribs: [Solid] = []
            for (i, direction) in [x, y, -x, -y].enumerated() {
                try Task.checkCancellation()
                let offset = simd_cross(axes.normal, direction) * (thickness / 2)
                let basis = SketchFrame(origin: seed + offset, xDirection: direction, yDirection: axes.normal)
                ribs.append(try await extrude([.line(a, b), .line(b, c), .line(c, a)], "rib/\(i)", basis, thickness))
            }
            boss = try await geometry.joinProfile(stocks: [boss], tools: ribs).solid
        }

        // A connected fuse alone can accept a post straddling a wall. Check
        // containment in the blank, then account for the entire added volume.
        let volume = try await geometry.properties(of: boss).volume * Double(count)
        let tolerance = max(1e-6, volume * 1e-8)
        let inside = try await geometry.profileCutOverlapVolume(of: solid, with: [boss], pattern: pattern, frame: frame)
        guard abs(inside - volume) <= tolerance else {
            throw ModelInputError("Mounting bosses extend outside the blank. Reduce pitch, diameter or rib length.", fields: .profile)
        }
        let joined = try await geometry.joinProfile(stocks: [shell], tools: [boss], pattern: pattern, frame: frame)
        guard abs(joined.addedVolume - volume) <= tolerance else {
            throw ModelInputError("A mounting boss or rib intersects the enclosure wall. Reduce pitch, diameter or rib length.", fields: .profile)
        }
        guard pilotDiameter > 0 else { return joined.solid }
        let start = frame.offsetAlongNormal(by: height - pilotDepth)
        let drill = try await extrude([.circle(center: .zero, radius: pilotDiameter / 2)], "pilot", start, pilotDepth)
        if let pattern {
            return try await geometry.cut(joined.solid, with: [drill], pattern: pattern, frame: frame)
        }
        return try await geometry.cut(joined.solid, with: [drill])
    }
}

extension SpatialSketch {
    /// Keep the resolved target alongside the reference so that viewport
    /// queries, save/reopen, and dependent sweeps all see the same geometry.
    public func resolvingPins(in part: PartEvaluation, owner: CADID?) throws -> Self {
        guard var rules = constraints, rules.contains(where:{ $0.pin != nil }) else { return self }
        let root = part.package.manifest.components.first?.id
        var masters: [CADID:[Point]] = [:]
        for i in rules.indices {
            guard let pin = rules[i].pin else { continue }
            guard rules[i].kind == .fixed, abs(pin.offset) < 100_000,
                  part.states[pin.source] == .valid, let source = part.feature(id:pin.source),
                  (source.componentID ?? root) == (owner ?? root) else {
                throw SketchError.invalid("Constraint \(i+1) needs an earlier sketch or surface in this component and a finite offset.")
            }
            if let number = pin.station {
                guard case .spatial(.path(let master)) = source.parameters, number > 0, number <= master.stations.count else {
                    throw SketchError.invalid("Skeleton pin \(i+1) needs an existing station on \(source.name).")
                }
                if masters[pin.source] == nil { masters[pin.source] = try master.solved() }
                guard let point = masters[pin.source]?[number-1] else {
                    throw SketchError.invalid("Could not resolve skeleton station \(number).")
                }
                rules[i].point = point + (pin.translation ?? .zero)
                continue
            }
            guard case .spatial(.surface(let panel)) = source.parameters else {
                throw SketchError.invalid("Choose an earlier surface for pin \(i+1).")
            }
            do {
                let sample = try panel.probe(atU:pin.u,atV:pin.v)
                rules[i].point = sample.positionMM + sample.normal*pin.offset
            } catch {
                throw SketchError.invalid("Surface pin \(i+1) on \(source.name) could not be evaluated. \(error.localizedDescription)")
            }
        }
        var copy = self
        copy.constraints = rules
        return copy
    }
}

private extension ShellParameters.Rim {
    func build(on shell: Solid, blank: Solid, opening: String, frame: SketchFrame, normal: SIMD3<Double>,
               depth: Double, wall: Double, floor: Double, id: CADID, geometry: GeometryService) async throws -> Solid {
        guard extent <= depth - (kind == .lip ? 0.001 : floor + 0.01) else {
            throw ModelInputError(kind == .lip ? "Keep the lip shorter than the original extrusion."
                : "Leave at least 0.01 mm between the groove bottom and the inner floor.",
                fields: .rimHeight, .rimEndClearance, .floorThickness)
        }
        // Subtract shallow shells made from the same cap. Both floors cancel,
        // retaining a continuous band with the exact offset arcs of the wall.
        func sleeve(_ inset: Double, _ side: String) async throws -> Solid {
            try await geometry.shell(blank, opening: opening, frame: frame, thickness: inset,
                                     floorThickness: depth - extent, id: .derived(from: "\(id)/rim/\(side)"))
        }
        let outer = try await sleeve((wall - span) / 2, "outer")
        let inner = try await sleeve((wall + span) / 2, "inner")
        let band = try await geometry.cut(inner, with: [outer])
        let expected = try await geometry.properties(of: band).volume
        let original = try await geometry.properties(of: shell).volume
        let result: Solid
        if kind == .lip {
            let raised = try await geometry.transform(band, by: .init(translation: normal * extent))
            result = try await geometry.joinProfile(stocks: [shell], tools: [raised]).solid
        } else {
            result = try await geometry.cut(shell, with: [band])
        }
        let properties = try await geometry.properties(of: result)
        let change = (properties.volume - original) * (kind == .lip ? 1.0 : -1.0)
        guard properties.solidCount == 1, expected > 0, abs(change - expected) <= max(1e-6, expected * 1e-7) else {
            throw ModelInputError("The rim did not follow the entire opening. Check the extrusion and the wall thickness.", fields: .support)
        }
        return result
    }
}
