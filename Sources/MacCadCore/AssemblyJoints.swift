import Foundation
import MacCadSketch
import simd

public struct AssemblyJoint: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case fixed, hinge, slider, helical

        public var isAngular: Bool { self == .hinge || self == .helical }

        /// Radians for a hinge or helical joint and millimeters for a slider.
        public var positionRange: ClosedRange<Double> {
            switch self {
            case .fixed: 0...0
            case .hinge: ModelLimits.signedFullTurn
            case .slider: ModelLimits.signedOffset
            case .helical: ScrewDrive.angleRange
            }
        }
    }

    public struct Anchor: Codable, Equatable, Sendable {
        public let bodyID: CADID
        public let faceKey: String
        public let clockingEdgeKey: String?

        public init(bodyID: CADID, faceKey: String, clockingEdgeKey: String? = nil) throws {
            guard faceKey.isProvenanceKey, clockingEdgeKey?.isProvenanceKey ?? true else {
                throw SketchError.invalid("Choose a persistent planar face and boundary edge for the assembly anchor.")
            }
            self.bodyID = bodyID
            self.faceKey = faceKey
            self.clockingEdgeKey = clockingEdgeKey
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.wireContainer(requiring: ["bodyId", "faceKey", "clockingEdgeKey"])
            try self.init(bodyID: object.get("bodyId"), faceKey: object.get("faceKey"),
                          clockingEdgeKey: object.getPresent("clockingEdgeKey"))
        }

        public func encode(to encoder: Encoder) throws {
            var object = encoder.container(keyedBy: WireKey.self)
            try object.encode(bodyID, forKey: "bodyId")
            try object.encode(faceKey, forKey: "faceKey")
            try object.encodeIfPresent(clockingEdgeKey, forKey: "clockingEdgeKey")
        }

        /// Save the native reference that fixes this anchor's rotation around its face normal.
        public func capturingClocking(for body: EvaluatedBody, using geometry: GeometryService) async throws -> Anchor {
            let (_, edge) = try await frame(on: body, using: geometry, capturing: true)
            return try Anchor(bodyID: bodyID, faceKey: faceKey, clockingEdgeKey: edge)
        }

        public struct ClockingChoice: Sendable, Identifiable {
            public let id: String
            public let ordinal: UInt32
            public let direction: SIMD3<Double>
        }

        /// Eligible outer edges in automatic selection order, in authored coordinates.
        public func clockingChoices(for body: EvaluatedBody, using geometry: GeometryService) async throws -> [ClockingChoice] {
            let options = try await frames(on: body, using: geometry, mode: .choices)
            let ordinals = Dictionary(body.scene.mesh.edgeReferences.map { ($0.value, $0.key) }, uniquingKeysWith: min)
            return options.compactMap { frame, key in
                guard let ordinal = ordinals[key] else { return nil }
                return ClockingChoice(id: key, ordinal: ordinal, direction: frame.xDirection)
            }
        }

        private enum Resolution { case saved, capture, choices }
        private typealias Orientation = (frame: SketchFrame, clockingEdge: String)

        func frame(on body: EvaluatedBody, using geometry: GeometryService, capturing: Bool = false)
            async throws -> (frame: SketchFrame, clockingEdge: String) {
            let result = try await frames(on: body, using: geometry, mode: capturing ? .capture : .saved)
            guard let first = result.first else {
                throw SketchError.invalid("The anchor face needs a persistent straight, circular, or supported spline boundary edge to define its clocking.")
            }
            return first
        }

        private func frames(on body: EvaluatedBody, using geometry: GeometryService, mode: Resolution)
            async throws -> [Orientation] {
            guard body.id == bodyID else { throw SketchError.invalid("The assembly anchor's body is unavailable.") }
            let solid = body.scene.solid, mesh = body.scene.mesh
            let (centroid, outward) = try await geometry.planarFaceCentroid(of: faceKey, on: solid)
            let normal = simd_normalize(outward)
            let boundary = try await geometry.faceBoundaryEdges(ofFace: faceKey, on: solid, scope: .outer)
            let edges = Set(boundary.compactMap { mesh.edgeReferences[$0] })

            func frame(with edge: String) async throws -> SketchFrame? {
                let reference = try await geometry.projectionGeometry(ofEdge: edge, on: solid)
                let tangent: SIMD3<Double>
                switch reference {
                case .line:
                    let hinge = try await geometry.faceHinge(face: faceKey, edge: edge, on: solid)
                    tangent = hinge.end - hinge.start
                case .circle(_, _, let startDirection, _, _, _):
                    tangent = startDirection
                case .spline(let start, let first, let second, let end):
                    let vectors = [first - start, second - start, end - start]
                    guard let direction = vectors.first(where: { simd_length_squared($0) > 1e-18 }) else { return nil }
                    tangent = direction
                }
                let projected = tangent - simd_dot(tangent, normal) * normal
                let length = simd_length(projected)
                guard length.isFinite, length > 1e-9 else { return nil }
                let x = projected / length
                return SketchFrame(origin: centroid, xDirection: x, yDirection: simd_cross(normal, x))
            }

            if mode != .choices, let clockingEdgeKey {
                guard edges.contains(mesh.preferredEdgeReference(clockingEdgeKey)),
                      let resolved = try await frame(with: clockingEdgeKey) else {
                    throw SketchError.invalid("The saved clocking edge is no longer on the anchor face. Choose a replacement face.")
                }
                return [(resolved, clockingEdgeKey)]
            }

            let straight = Set(try await geometry.hingeEdgeOrdinals(on: faceKey, of: solid)
                .compactMap { mesh.edgeReferences[$0] }).intersection(edges)
            // New anchors use the same authored direction on opposing caps,
            // independent of random sketch entity IDs. Quantize roundoff before
            // breaking ties by Y, then Z. Keep the historic fallback for a
            // document that did not store a clocking edge.
            func rank(_ frame: SketchFrame) -> (Double, Double, Double) {
                let axis = frame.xDirection * 1e10
                return (axis.x.rounded(), axis.y.rounded(), axis.z.rounded())
            }
            var options: [Orientation] = []
            for group in [straight, edges.subtracting(straight)] where !group.isEmpty {
                var found: [Orientation] = []
                let candidates = mode == .saved ? group.sorted() : boundary.compactMap { mesh.edgeReferences[$0] }.filter(group.contains)
                var seen: Set<String> = []
                for edge in candidates where seen.insert(edge).inserted {
                    try Task.checkCancellation()
                    do {
                        guard let resolved = try await frame(with: edge) else { continue }
                        if mode == .saved { return [(resolved, edge)] }
                        found.append((resolved, edge))
                    } catch let failure as GeometryFailure where failure.kind == .reference || failure.kind == .unsupportedTopology
                        || failure.kind == .invalidInput {
                        continue
                    }
                }
                options += found.sorted { rank($0.frame) > rank($1.frame) }
                if mode == .capture, !options.isEmpty { break }
            }
            return options
        }
    }

    public static let maximumCount = 32
    public let id: CADID
    public let name: String
    public let kind: Kind
    public let parent: Anchor
    public let child: Anchor
    public let position: Double
    public let minimum: Double
    public let maximum: Double
    /// Signed axial travel per positive turn around the parent face normal.
    public let leadMMPerTurn: Double?

    public func axialOffset(at value: Double) -> Double {
        if let leadMMPerTurn { return value / (2 * .pi) * leadMMPerTurn }
        return kind == .slider ? value : 0
    }

    public init(id: CADID = CADID(), name: String, kind: Kind, parent: Anchor, child: Anchor,
                position: Double = 0, minimum: Double = 0, maximum: Double = 0, leadMMPerTurn: Double? = nil) throws {
        guard (1...128).contains(name.unicodeScalars.count), name == name.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw SketchError.invalid("Enter an assembly joint name from 1 to 128 characters.")
        }
        guard parent.bodyID != child.bodyID else {
            throw SketchError.invalid("Choose two different bodies for the assembly joint.")
        }
        guard kind.positionRange.contains(minimum), kind.positionRange.contains(maximum), minimum <= maximum else {
            let hint = switch kind {
            case .fixed: "A fixed joint has zero travel."
            case .hinge: "Enter ordered hinge limits between −360° and 360°."
            case .slider: "Enter ordered slider limits between −100,000 and 100,000 mm."
            case .helical: "Enter ordered helical limits between −3,600° and 3,600°."
            }
            throw SketchError.invalid(hint)
        }
        guard (minimum...maximum).contains(position) else {
            throw SketchError.invalid("Enter a joint position within its travel limits.")
        }
        if kind == .helical {
            guard let leadMMPerTurn, ModelLimits.positiveLength.contains(abs(leadMMPerTurn)) else {
                throw SketchError.invalid("Enter a signed lead of 0.001 to 100,000 mm per turn. Use a negative lead to reverse travel.")
            }
            guard [minimum, maximum].allSatisfy({ ModelLimits.signedOffset.contains($0 / (2 * .pi) * leadMMPerTurn) }) else {
                throw SketchError.invalid("Reduce the lead or angle limits to keep helical travel within 100,000 mm of zero.")
            }
        } else if leadMMPerTurn != nil {
            throw SketchError.invalid("Only a helical joint accepts a lead per turn.")
        }
        self.id = id
        self.name = name
        self.kind = kind
        self.parent = parent
        self.child = child
        self.position = position
        self.minimum = minimum
        self.maximum = maximum
        self.leadMMPerTurn = leadMMPerTurn
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["id", "name", "kind", "parent", "child", "position", "minimum", "maximum", "leadMMPerTurn"])
        try self.init(id: object.get("id"), name: object.get("name"), kind: object.get("kind"),
                      parent: object.get("parent"), child: object.get("child"), position: object.get("position"),
                      minimum: object.get("minimum"), maximum: object.get("maximum"), leadMMPerTurn: object.getPresent("leadMMPerTurn"))
    }

    public func withPosition(_ value: Double) throws -> Self {
        try Self(id: id, name: name, kind: kind, parent: parent, child: child,
                 position: value, minimum: minimum, maximum: maximum, leadMMPerTurn: leadMMPerTurn)
    }

    public static func validate(_ joints: [Self]) throws { _ = try parentFirst(joints) }

    public static func validate(_ joints: [Self], fittedLinks: [FittedPartFollowLink]) throws {
        try validate(joints, drives: [], fittedLinks: fittedLinks)
    }

    public static func validate(_ joints: [Self], drives: [ScrewDrive], fittedLinks: [FittedPartFollowLink]) throws {
        try validate(joints)
        try validateDriveRecords(joints, drives: drives)
        let graph = PlacementGraph(joints: joints, drives: drives, fittedLinks: fittedLinks)
        if graph.pending.contains(where: { if case .drive = $0 { return true }; return false }) {
            throw SketchError.invalid(PlacementGraph.cycleMessage)
        }
        if let diagnostic = drives.lazy.compactMap({ graph.driveDiagnostics[$0.id] }).first {
            throw SketchError.invalid(diagnostic)
        }
        guard graph.conflicts.isEmpty else { throw SketchError.invalid(PlacementGraph.conflictMessage) }
        guard graph.pending.isEmpty else { throw SketchError.invalid(PlacementGraph.cycleMessage) }
    }

    private static func validateDriveRecords(_ joints: [Self], drives: [ScrewDrive]) throws {
        guard drives.count <= maximumCount - joints.count else {
            throw SketchError.invalid("An assembly can contain up to \(maximumCount) joints and screw drives combined.")
        }
        let ids = joints.map(\.id) + drives.map(\.id)
        guard Set(ids).count == ids.count else {
            throw SketchError.invalid("Each assembly joint and screw drive needs a unique identity.")
        }
    }

    private static func parentFirst(_ joints: [Self]) throws -> [Self] {
        guard joints.count <= maximumCount else {
            throw SketchError.invalid("An assembly can contain up to \(maximumCount) joints.")
        }
        guard Set(joints.map(\.id)).count == joints.count else {
            throw SketchError.invalid("Each assembly joint needs a unique identity.")
        }
        var pendingChildren = Set(joints.map(\.child.bodyID))
        guard pendingChildren.count == joints.count else {
            throw SketchError.invalid("A moving body can have only one parent joint.")
        }
        var pending = joints, ordered: [Self] = []
        while !pending.isEmpty {
            guard let index = pending.firstIndex(where: { !pendingChildren.contains($0.parent.bodyID) }) else {
                throw SketchError.invalid("Assembly joints form a cycle. Give each group a body without a parent joint.")
            }
            let joint = pending.remove(at: index)
            pendingChildren.remove(joint.child.bodyID)
            ordered.append(joint)
        }
        return ordered
    }

    public static func solve(_ joints: [Self], drives: [ScrewDrive]? = nil,
                             in part: PartEvaluation, using geometry: GeometryService) async throws -> AssemblyPose {
        let drives = drives ?? part.package.manifest.screwDrives
        try validate(joints)
        try validateDriveRecords(joints, drives: drives)
        let graph = PlacementGraph(joints: joints, drives: drives, fittedLinks: liveFittedLinks(in: part))
        var pose = AssemblyPose.empty
        pose.screwDriveDiagnostics = graph.driveDiagnostics
        var unavailableDriveBodies = graph.unavailableDriveBodies

        // The shaft is a root but also moves. Compute both drive bodies before
        // placing any descendants of either shaft or nut.
        for drive in drives where graph.driveDiagnostics[drive.id] == nil {
            try Task.checkCancellation()
            do {
                let solved = try await drive.solve(in: part, using: geometry)
                pose.bodies[solved.shaft.id] = solved.shaft
                pose.bodies[solved.nut.id] = solved.nut
                pose.placements[solved.shaft.id] = solved.shaftPose
                pose.placements[solved.nut.id] = solved.nutPose
                pose.axisByJoint[drive.id] = solved.axis
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                pose.screwDriveDiagnostics[drive.id] = error.localizedDescription
                unavailableDriveBodies.formUnion([drive.shaft.bodyID, drive.nut.bodyID])
            }
        }

        var unavailable = graph.conflicts.union(unavailableDriveBodies)
        for relationship in graph.ordered {
            try Task.checkCancellation()
            if case .drive = relationship { continue }
            if graph.conflicts.contains(relationship.childID) {
                relationship.diagnose(PlacementGraph.conflictMessage, in: &pose)
                continue
            }
            if unavailableDriveBodies.contains(relationship.childID) {
                relationship.diagnose("Repair the screw drive before placing this body.", in: &pose)
                continue
            }
            if unavailable.contains(relationship.parentID) {
                relationship.diagnose("Repair the parent body's placement before this body can follow it.", in: &pose)
                unavailable.insert(relationship.childID)
                continue
            }

            do {
                let parentPose = pose.placements[relationship.parentID] ?? .identity
                switch relationship {
                case .joint(let joint):
                    let solved = try await joint.solve(in: part, parentPose: parentPose, using: geometry)
                    pose.bodies[solved.body.id] = solved.body
                    pose.placements[solved.body.id] = solved.placement
                    pose.axisByJoint[joint.id] = solved.axis
                case .fitted(let link):
                    let solved = try await link.solve(in: part, parentPose: parentPose, using: geometry)
                    pose.bodies[solved.body.id] = solved.body
                    pose.placements[solved.body.id] = solved.placement
                case .drive: break
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                relationship.diagnose(error.localizedDescription, in: &pose)
                unavailable.insert(relationship.childID)
            }
        }
        for relationship in graph.pending {
            try Task.checkCancellation()
            let message = graph.conflicts.contains(relationship.childID) ? PlacementGraph.conflictMessage : PlacementGraph.cycleMessage
            relationship.diagnose(message, in: &pose)
        }
        return pose
    }

    /// The selected root and every descendant whose placement follows it.
    public static func movingBodies(from bodyID: CADID, with joints: [Self], in part: PartEvaluation) -> Set<CADID> {
        movingBodies(from: bodyID, with: AssemblyConfiguration(joints: joints, drives: part.package.manifest.screwDrives), in: part)
    }

    public static func movingBodies(from bodyID: CADID, with configuration: AssemblyConfiguration,
                                    in part: PartEvaluation) -> Set<CADID> {
        movingBodies(from: [bodyID], with: configuration, in: part)
    }

    /// A screw drive moves the shaft, the nut, and both sets of descendants.
    public static func movingBodies(for drive: ScrewDrive, with configuration: AssemblyConfiguration,
                                    in part: PartEvaluation) -> Set<CADID> {
        movingBodies(from: [drive.shaft.bodyID, drive.nut.bodyID], with: configuration, in: part)
    }

    private static func movingBodies(from roots: [CADID], with configuration: AssemblyConfiguration,
                                     in part: PartEvaluation) -> Set<CADID> {
        let relationships = PlacementRelationship.all(joints: configuration.joints, drives: configuration.drives,
                                                        fittedLinks: liveFittedLinks(in: part))
        let children = Dictionary(grouping: relationships, by: \.parentID)
        var moving: Set<CADID> = [], pending = roots
        while let parent = pending.popLast() {
            guard moving.insert(parent).inserted else { continue }
            pending.append(contentsOf: (children[parent] ?? []).map(\.childID))
        }
        return moving
    }

    private static func liveFittedLinks(in part: PartEvaluation) -> [FittedPartFollowLink] {
        part.fitFollowLinks.filter { part.active[$0.child.bodyId] != nil }
    }

    private func solve(in part: PartEvaluation, parentPose: AssemblyRigidPose, using geometry: GeometryService) async throws
        -> (body: EvaluatedBody, placement: AssemblyRigidPose, axis: AssemblyAxis) {
        func body(_ id: CADID) -> EvaluatedBody? { part.active[id].flatMap(part.componentBody) }
        guard let fixed = body(parent.bodyID), let moving = body(child.bodyID) else {
            let role = body(parent.bodyID) == nil ? "parent" : "moving"
            throw SketchError.invalid("The \(role) body is unavailable. Restore its solid or choose a replacement anchor.")
        }
        let parentFrame = try await anchorFrame(parent, on: fixed, role: "parent", using: geometry)
        let childFrame = try await anchorFrame(child, on: moving, role: "moving", using: geometry)
        let origin = parentPose.point(parentFrame.origin)
        let axis = simd_normalize(parentPose.rotation.act(parentFrame.normal))
        let parentRotation = parentPose.rotation * Self.orientation(of: parentFrame)
        let opposed = simd_quatd(real: 0, imag: SIMD3(1, 0, 0))
        let hinge = simd_quatd(angle: kind.isAngular ? position : 0, axis: axis)
        let rotation = simd_normalize(hinge * parentRotation * opposed * Self.orientation(of: childFrame).inverse)
        let offset = axialOffset(at: position) * axis
        let placement = AssemblyRigidPose(rotation: rotation, translation: origin + offset - rotation.act(childFrame.origin))
        return (try await placement.placed(moving, using: geometry), placement, AssemblyAxis(origin: origin, direction: axis))
    }

    private func anchorFrame(_ anchor: Anchor, on body: EvaluatedBody, role: String, using geometry: GeometryService) async throws -> SketchFrame {
        do { return try await anchor.frame(on: body, using: geometry).frame }
        catch is CancellationError { throw CancellationError() }
        catch { throw SketchError.invalid("Replace the \(role) anchor. \(error.localizedDescription)") }
    }

    private static func orientation(of frame: SketchFrame) -> simd_quatd {
        simd_quatd(simd_double3x3(columns: (frame.xDirection, frame.yDirection, frame.normal)))
    }
}

public struct AssemblyAxis: Sendable {
    public let origin: SIMD3<Double>
    public let direction: SIMD3<Double>
}

public struct AssemblyRigidPose: Sendable {
    public let rotation: simd_quatd
    public let translation: SIMD3<Double>

    public init(rotation: simd_quatd, translation: SIMD3<Double>) {
        self.rotation = rotation
        self.translation = translation
    }

    public static let identity = Self(rotation: simd_quatd(real: 1, imag: .zero), translation: .zero)

    public func point(_ location: SIMD3<Double>) -> SIMD3<Double> { rotation.act(location) + translation }

    public func applied(to frame: SketchFrame) -> SketchFrame {
        if isIdentity { return frame }
        return SketchFrame(origin: point(frame.origin), xDirection: rotation.act(frame.xDirection), yDirection: rotation.act(frame.yDirection))
    }

    /// Apply the local pose first and this pose second.
    public func composed(with local: Self) -> Self {
        if isIdentity { return local }
        if local.isIdentity { return self }
        return Self(rotation: simd_normalize(rotation * local.rotation), translation: point(local.translation))
    }

    public var inverse: Self {
        let inverseRotation = rotation.inverse
        return Self(rotation: inverseRotation, translation: inverseRotation.act(-translation))
    }

    public var isIdentity: Bool {
        rotation.imag == .zero && abs(rotation.real) == 1 && translation == .zero
    }

    func exactlyMatches(_ other: Self) -> Bool {
        translation == other.translation && (rotation.vector == other.rotation.vector || rotation.vector == -other.rotation.vector)
    }

    public func placed(_ body: EvaluatedBody, using geometry: GeometryService,
                       volumeFailure: String = "The joint could not preserve the moving body's exact solid volume.") async throws -> EvaluatedBody {
        if isIdentity { return body }
        let solid = try await geometry.transform(body.scene.solid, by: ResolvedFaceMove(rotation: rotation, translation: translation))
        let scene = try await geometry.scene(for: solid)
        let source = body.scene.properties, result = scene.properties
        guard result.solidCount == source.solidCount, result.volume.isFinite,
              abs(result.volume - source.volume) <= max(1e-6, source.volume * 1e-8) else {
            throw SketchError.invalid(volumeFailure)
        }
        return EvaluatedBody(version: body.version, scene: scene, rgba: body.rgba)
    }
}

public struct AssemblyPose: Sendable {
    public fileprivate(set) var bodies: [CADID: EvaluatedBody] = [:]
    public fileprivate(set) var placements: [CADID: AssemblyRigidPose] = [:]
    public fileprivate(set) var diagnostics: [CADID: String] = [:]
    public fileprivate(set) var fittedDiagnostics: [CADID: String] = [:]
    public fileprivate(set) var screwDriveDiagnostics: [CADID: String] = [:]
    public fileprivate(set) var axisByJoint: [CADID: AssemblyAxis] = [:]

    public static let empty = Self()
}

private enum PlacementRelationship {
    case joint(AssemblyJoint)
    case fitted(FittedPartFollowLink)
    case drive(ScrewDrive)

    var parentID: CADID {
        switch self {
        case .joint(let joint): joint.parent.bodyID
        case .fitted(let link): link.source.bodyId
        case .drive(let drive): drive.shaft.bodyID
        }
    }

    var childID: CADID {
        switch self {
        case .joint(let joint): joint.child.bodyID
        case .fitted(let link): link.child.bodyId
        case .drive(let drive): drive.nut.bodyID
        }
    }

    func diagnose(_ message: String, in pose: inout AssemblyPose) {
        switch self {
        case .joint(let joint): pose.diagnostics[joint.id] = message
        case .fitted(let link): pose.fittedDiagnostics[link.featureID] = message
        case .drive(let drive): pose.screwDriveDiagnostics[drive.id] = message
        }
    }

    static func all(joints: [AssemblyJoint], drives: [ScrewDrive], fittedLinks: [FittedPartFollowLink]) -> [Self] {
        joints.map(Self.joint) + fittedLinks.map(Self.fitted) + drives.map(Self.drive)
    }
}

private struct PlacementGraph {
    static let conflictMessage = "A body can have only one placement parent. Turn off Follow Source Position or remove the competing joint."
    static let cycleMessage = "Assembly relationships form or depend on a placement cycle. Remove a relationship to restore placement."

    let ordered: [PlacementRelationship]
    let pending: [PlacementRelationship]
    let conflicts: Set<CADID>
    let driveDiagnostics: [CADID: String]
    let unavailableDriveBodies: Set<CADID>

    init(joints: [AssemblyJoint], drives: [ScrewDrive], fittedLinks: [FittedPartFollowLink]) {
        let relationships = PlacementRelationship.all(joints: joints, drives: drives, fittedLinks: fittedLinks)
        var incoming: [CADID: Int] = [:], children: [CADID: [Int]] = [:]
        for (index, relationship) in relationships.enumerated() {
            incoming[relationship.childID, default: 0] += 1
            children[relationship.parentID, default: []].append(index)
        }
        conflicts = Set(incoming.compactMap { $0.value > 1 ? $0.key : nil })
        (driveDiagnostics, unavailableDriveBodies) = Self.checkDrives(drives, incoming: incoming)

        var roots: Set<CADID> = []
        var ready = relationships.compactMap { relationship -> CADID? in
            let parent = relationship.parentID
            return incoming[parent] == nil && roots.insert(parent).inserted ? parent : nil
        }
        var cursor = 0, visited: Set<Int> = [], ordered: [PlacementRelationship] = []
        while cursor < ready.count {
            let parent = ready[cursor]
            cursor += 1
            for index in children[parent] ?? [] {
                let relationship = relationships[index]
                visited.insert(index)
                ordered.append(relationship)
                incoming[relationship.childID, default: 0] -= 1
                if incoming[relationship.childID] == 0 { ready.append(relationship.childID) }
            }
        }
        self.ordered = ordered
        pending = relationships.enumerated().compactMap { visited.contains($0.offset) ? nil : $0.element }
    }

    private static func checkDrives(_ drives: [ScrewDrive], incoming: [CADID: Int]) -> ([CADID: String], Set<CADID>) {
        let shafts = Dictionary(grouping: drives, by: { $0.shaft.bodyID })
        var diagnostics: [CADID: String] = [:], unavailable: Set<CADID> = []
        for drive in drives {
            let shaft = drive.shaft.bodyID, nut = drive.nut.bodyID
            if incoming[shaft] != nil || shafts[shaft, default: []].count > 1 {
                diagnostics[drive.id] = "A screw drive needs a rooted shaft with one matching nut and no incoming placement relationship."
            } else if incoming[nut, default: 0] > 1 {
                diagnostics[drive.id] = "A screw drive's nut cannot have a second placement parent."
            }
            if diagnostics[drive.id] != nil { unavailable.formUnion([shaft, nut]) }
        }
        // An invalid drive may share an endpoint with an otherwise valid
        // drive. Resolve the conflict before posing either of those pairs.
        var affectedCount = -1
        while affectedCount != unavailable.count {
            affectedCount = unavailable.count
            for drive in drives where diagnostics[drive.id] == nil {
                let shaft = drive.shaft.bodyID, nut = drive.nut.bodyID
                if unavailable.contains(shaft) || unavailable.contains(nut) {
                    diagnostics[drive.id] = "Repair the other screw drive that shares this shaft or nut."
                    unavailable.formUnion([shaft, nut])
                }
            }
        }
        return (diagnostics, unavailable)
    }
}

private extension FittedPartFollowLink {
    func solve(in part: PartEvaluation, parentPose: AssemblyRigidPose, using geometry: GeometryService) async throws
        -> (body: EvaluatedBody, placement: AssemblyRigidPose) {
        guard part.versions[source] != nil, let activeSource = part.active[source.bodyId],
              part.versions[activeSource] != nil else {
            throw SketchError.invalid("The fitted part's source is unavailable. Restore the solid or choose a new source.")
        }
        guard part.versions[child] != nil, let activeChild = part.active[child.bodyId],
              let body = part.componentBody(activeChild) else {
            throw SketchError.invalid("The fitted part's body is unavailable. Restore it before following the source.")
        }

        let reference = part.worldAuthoredPlacement(for: source), current = part.worldAuthoredPlacement(for: activeSource)
        // The fitted solid is already authored along the source frame at its
        // feature row. Apply only the subsequent source motion.
        let placement = if reference.rotation.vector == current.rotation.vector && reference.translation == current.translation {
            parentPose
        } else {
            parentPose.composed(with: current).composed(with: reference.inverse)
        }
        let placed = try await placement.placed(body, using: geometry,
                                                volumeFailure: "Following the source could not preserve the fitted body's exact solid volume.")
        return (placed, placement)
    }
}
