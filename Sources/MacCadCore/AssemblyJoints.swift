import Foundation
import MacCadSketch
import simd

public struct AssemblyJoint: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case fixed, hinge, slider

        /// Radians for a hinge and millimeters for a slider.
        public var positionRange: ClosedRange<Double> {
            switch self {
            case .fixed: 0...0
            case .hinge: ModelLimits.signedFullTurn
            case .slider: ModelLimits.signedOffset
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
            let (_, edge) = try await frame(on: body, using: geometry)
            return try Anchor(bodyID: bodyID, faceKey: faceKey, clockingEdgeKey: edge)
        }

        fileprivate func frame(on body: EvaluatedBody, using geometry: GeometryService)
            async throws -> (frame: SketchFrame, clockingEdge: String) {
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

            if let clockingEdgeKey {
                guard edges.contains(mesh.preferredEdgeReference(clockingEdgeKey)),
                      let resolved = try await frame(with: clockingEdgeKey) else {
                    throw SketchError.invalid("The saved clocking edge is no longer on the anchor face. Choose a replacement face.")
                }
                return (resolved, clockingEdgeKey)
            }

            let straight = Set(try await geometry.hingeEdgeOrdinals(on: faceKey, of: solid)
                .compactMap { mesh.edgeReferences[$0] }).intersection(edges)
            for edge in straight.sorted() + edges.subtracting(straight).sorted() {
                try Task.checkCancellation()
                do {
                    if let resolved = try await frame(with: edge) { return (resolved, edge) }
                } catch let failure as GeometryFailure where failure.kind == .reference || failure.kind == .unsupportedTopology
                    || failure.kind == .invalidInput {
                    continue
                }
            }
            throw SketchError.invalid("The anchor face needs a persistent straight, circular, or supported spline boundary edge to define its clocking.")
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

    public init(id: CADID = CADID(), name: String, kind: Kind, parent: Anchor, child: Anchor,
                position: Double = 0, minimum: Double = 0, maximum: Double = 0) throws {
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
            }
            throw SketchError.invalid(hint)
        }
        guard (minimum...maximum).contains(position) else {
            throw SketchError.invalid("Enter a joint position within its travel limits.")
        }
        self.id = id
        self.name = name
        self.kind = kind
        self.parent = parent
        self.child = child
        self.position = position
        self.minimum = minimum
        self.maximum = maximum
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.wireContainer(requiring: ["id", "name", "kind", "parent", "child", "position", "minimum", "maximum"])
        try self.init(id: object.get("id"), name: object.get("name"), kind: object.get("kind"),
                      parent: object.get("parent"), child: object.get("child"), position: object.get("position"),
                      minimum: object.get("minimum"), maximum: object.get("maximum"))
    }

    public func withPosition(_ value: Double) throws -> Self {
        try Self(id: id, name: name, kind: kind, parent: parent, child: child,
                 position: value, minimum: minimum, maximum: maximum)
    }

    public static func validate(_ joints: [Self]) throws { _ = try parentFirst(joints) }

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

    public static func solve(_ joints: [Self], in part: PartEvaluation, using geometry: GeometryService) async throws -> AssemblyPose {
        let ordered = try parentFirst(joints)
        func body(_ id: CADID) -> EvaluatedBody? { part.active[id].flatMap { part.versions[$0] } }

        var pose = AssemblyPose.empty
        var unavailable = Set<CADID>()
        for joint in ordered {
            try Task.checkCancellation()
            defer {
                if pose.diagnostics[joint.id] != nil { unavailable.insert(joint.child.bodyID) }
            }
            guard !unavailable.contains(joint.parent.bodyID) else {
                pose.diagnostics[joint.id] = "The parent body's joint needs repair before this body can follow it."
                continue
            }
            guard let fixed = body(joint.parent.bodyID), let moving = body(joint.child.bodyID) else {
                let role = body(joint.parent.bodyID) == nil ? "parent" : "moving"
                pose.diagnostics[joint.id] = "The \(role) body is unavailable. Restore its solid or choose a replacement anchor."
                continue
            }
            do {
                let parentFrame = try await joint.anchorFrame(joint.parent, on: fixed, role: "parent", using: geometry)
                let childFrame = try await joint.anchorFrame(joint.child, on: moving, role: "moving", using: geometry)
                let parentPose = pose.placements[fixed.id] ?? .identity
                let origin = parentPose.point(parentFrame.origin)
                let axis = simd_normalize(parentPose.rotation.act(parentFrame.normal))
                let parentRotation = parentPose.rotation * orientation(of: parentFrame)
                let opposed = simd_quatd(real: 0, imag: SIMD3(1, 0, 0))
                let hinge = simd_quatd(angle: joint.kind == .hinge ? joint.position : 0, axis: axis)
                let rotation = simd_normalize(hinge * parentRotation * opposed * orientation(of: childFrame).inverse)
                let offset = joint.kind == .slider ? joint.position * axis : .zero
                let placement = AssemblyRigidPose(rotation: rotation, translation: origin + offset - rotation.act(childFrame.origin))
                let placed = try await placement.placed(moving, using: geometry)
                pose.bodies[moving.id] = placed
                pose.placements[moving.id] = placement
                pose.axisByJoint[joint.id] = AssemblyAxis(origin: origin, direction: axis)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                pose.diagnostics[joint.id] = error.localizedDescription
            }
        }
        return pose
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

    public static let identity = Self(rotation: simd_quatd(real: 1, imag: .zero), translation: .zero)

    public func point(_ location: SIMD3<Double>) -> SIMD3<Double> { rotation.act(location) + translation }

    fileprivate func placed(_ body: EvaluatedBody, using geometry: GeometryService) async throws -> EvaluatedBody {
        if rotation.imag == .zero, translation == .zero { return body }
        let solid = try await geometry.transform(body.scene.solid, by: ResolvedFaceMove(rotation: rotation, translation: translation))
        let scene = try await geometry.scene(for: solid)
        let source = body.scene.properties, result = scene.properties
        guard result.solidCount == source.solidCount, result.volume.isFinite,
              abs(result.volume - source.volume) <= max(1e-6, source.volume * 1e-8) else {
            throw SketchError.invalid("The joint could not preserve the moving body's exact solid volume.")
        }
        return EvaluatedBody(version: body.version, scene: scene, rgba: body.rgba)
    }
}

public struct AssemblyPose: Sendable {
    public fileprivate(set) var bodies: [CADID: EvaluatedBody] = [:]
    public fileprivate(set) var placements: [CADID: AssemblyRigidPose] = [:]
    public fileprivate(set) var diagnostics: [CADID: String] = [:]
    public fileprivate(set) var axisByJoint: [CADID: AssemblyAxis] = [:]

    public static let empty = Self()
}
