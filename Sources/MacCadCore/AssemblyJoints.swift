import Foundation
import MacCadSketch
import simd

public struct AssemblyJoint: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case fixed, hinge, slider, helical, cylindrical, pinSlot, planar, ball, concentric, coincident, parallel, tangent, distance, gearMesh, fastener

        public var isAngular: Bool { self == .hinge || self == .helical || self == .ball }

        /// Positive U follows the fixed face's clocking edge.
        public var slidesInPlane: Bool { self == .pinSlot || self == .planar }
        public var acceptsFollower: Bool { self == .slider || self == .pinSlot || self == .cylindrical }

        public var secondaryAxes: [Axis] {
            switch self {
            case .cylindrical, .pinSlot: [.spin]
            case .planar: [.v, .spin]
            case .ball: [.pitch, .roll]
            default: []
            }
        }

        /// Primary travel uses radians for rotations and millimeters for slides.
        public var positionRange: ClosedRange<Double> {
            switch self {
            case .fixed, .coincident, .parallel, .concentric, .tangent, .gearMesh, .fastener: 0...0
            case .hinge, .ball: ModelLimits.signedFullTurn
            case .slider, .distance, .cylindrical, .pinSlot, .planar: ModelLimits.signedOffset
            case .helical: ScrewDrive.angleRange
            }
        }
    }

    /// Additional independently bounded coordinates in the parent anchor frame.
    public enum Axis: String, CaseIterable, Codable, Sendable {
        case spin, v, pitch, roll

        public var isAngular: Bool { self != .v }
        public var initial: Coordinate {
            let extent = isAngular ? Double.pi : 10
            return Coordinate(position: 0, minimum: -extent, maximum: extent)
        }
    }

    public struct Coordinate: Codable, Equatable, Sendable {
        public let position, minimum, maximum: Double
        public init(position: Double, minimum: Double, maximum: Double) {
            self.position = position; self.minimum = minimum; self.maximum = maximum
        }
        private static let allowedKeys: Set<String> = ["position", "minimum", "maximum"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(position: o.get("position"), minimum: o.get("minimum"), maximum: o.get("maximum"))
        }
    }

    /// Harmonic translating follower, one revolution per cycle. Stops define the
    /// stroke. The cam drives the primary slide only, leaving spin independent.
    public struct Cam: Codable, Equatable, Sendable {
        public let riseDegrees, highDwellDegrees, returnDegrees: Double
        public init(riseDegrees: Double, highDwellDegrees: Double, returnDegrees: Double) throws {
            guard riseDegrees >= 1, returnDegrees >= 1, highDwellDegrees >= 0,
                  riseDegrees + highDwellDegrees + returnDegrees <= 360 else {
                throw SketchError.invalid("Use at least 1° each for rise and return, a nonnegative dwell and at most 360° total.")
            }
            self.riseDegrees = riseDegrees; self.highDwellDegrees = highDwellDegrees; self.returnDegrees = returnDegrees
        }

        private static let allowedKeys: Set<String> = ["riseDegrees", "highDwellDegrees", "returnDegrees"]
        public init(from decoder: Decoder) throws {
            let f = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(riseDegrees: f.get("riseDegrees"), highDwellDegrees: f.get("highDwellDegrees"), returnDegrees: f.get("returnDegrees"))
        }

        public var returnStart: Double { riseDegrees + highDwellDegrees }
        public var returnEnd: Double { returnStart + returnDegrees }

        public func position(atDegrees degrees: Double, limits: ClosedRange<Double>) -> Double {
            let phase = degrees.truncatingRemainder(dividingBy: 360)
            let angle = phase < 0 ? phase + 360 : phase
            if angle == 0 || angle >= returnEnd { return limits.lowerBound }
            if angle >= riseDegrees && angle <= returnStart { return limits.upperBound }
            let u = angle < riseDegrees ? angle / riseDegrees : (returnEnd - angle) / returnDegrees
            let lift = (1 - cos(u * .pi)) / 2
            return min(limits.upperBound, max(limits.lowerBound, limits.lowerBound + (limits.upperBound - limits.lowerBound) * lift))
        }

        /// Resume on the rise after a free drag without jumping the follower.
        public func riseAngle(at position: Double, limits: ClosedRange<Double>) -> Double {
            let span = limits.upperBound - limits.lowerBound
            guard span > 0 else { return 0 }
            let u = (position - limits.lowerBound) / span
            return riseDegrees * (acos(min(1, max(-1, 1 - 2 * u))) / .pi)
        }
    }

    /// A bilateral linear spring. A neutral point beyond either stop models preload.
    public struct Spring: Codable, Equatable, Sendable {
        public let rateNPerMM, neutralMM: Double

        public init(rateNPerMM: Double, neutralMM: Double) throws {
            guard (0.000001...1e9).contains(rateNPerMM), ModelLimits.signedOffset.contains(neutralMM) else {
                throw SketchError.invalid("Use 0.000001 to 1 billion N/mm and a neutral position within ±100,000 mm.")
            }
            self.rateNPerMM = rateNPerMM; self.neutralMM = neutralMM
        }

        private static let allowedKeys: Set<String> = ["rateNPerMM", "neutralMM"]
        public init(from decoder: Decoder) throws {
            let f = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(rateNPerMM: f.get("rateNPerMM"), neutralMM: f.get("neutralMM"))
        }

        public func force(at mm: Double) -> Double { rateNPerMM * (neutralMM - mm) }
        public func energyJ(at mm: Double) -> Double { force(at: mm) * (neutralMM - mm) / 2000 }

        public func equilibrium(loadN: Double, limits: ClosedRange<Double>) throws -> (position: Double, reactionN: Double) {
            guard abs(loadN) <= 1e12 else { throw SketchError.invalid("Enter a finite load within ±10¹² N.") }
            let free = neutralMM + loadN / rateNPerMM
            let x = min(limits.upperBound, max(limits.lowerBound, free))
            return (x, limits.contains(free) ? 0 : -(loadN + force(at: x)))
        }
    }

    public struct Anchor: Codable, Equatable, Sendable {
        public let bodyID: CADID; public let faceKey: String; public let clockingEdgeKey: String?

        /// A complete circular boundary locates the pivot independently of the face centroid.
        public struct Rim: Codable, Equatable, Sendable {
            public let edgeKey: String; public let inner: Bool; public let offsetMM, phase: Double
            public init(edgeKey: String, inner: Bool, offsetMM: Double = 0, phase: Double = 0) {
                self.edgeKey = edgeKey; self.inner = inner; self.offsetMM = offsetMM; self.phase = phase
            }
        }
        public let rim: Rim?

        public init(bodyID: CADID, faceKey: String, clockingEdgeKey: String? = nil, rim: Rim? = nil) throws {
            guard faceKey.isProvenanceKey, clockingEdgeKey?.isProvenanceKey ?? true else {
                throw SketchError.invalid("Choose a persistent planar face and boundary edge for the assembly anchor.")
            }
            if let rim {
                guard clockingEdgeKey == nil, rim.edgeKey.isProvenanceKey, ModelLimits.signedOffset.contains(rim.offsetMM),
                      ModelLimits.signedFullTurn.contains(rim.phase) else {
                    throw SketchError.invalid("Choose a circular rim with a valid offset and phase instead of a clocking edge.")
                }
            }
            self.bodyID = bodyID; self.faceKey = faceKey; self.rim = rim; self.clockingEdgeKey = clockingEdgeKey
        }

        private static let allowedKeys: Set<String> = ["bodyId", "faceKey", "clockingEdgeKey", "rim"]
        public init(from decoder: Decoder) throws {
            let o = try decoder.wireContainer(requiring: Self.allowedKeys)
            try self.init(bodyID: o.get("bodyId"), faceKey: o.get("faceKey"),
                          clockingEdgeKey: o.getPresent("clockingEdgeKey"), rim: o.getPresent("rim"))
        }

        public func encode(to encoder: Encoder) throws {
            var o = encoder.container(keyedBy: WireKey.self)
            try o.encode(bodyID, forKey: "bodyId"); try o.encode(faceKey, forKey: "faceKey")
            try o.encodeIfPresent(clockingEdgeKey, forKey: "clockingEdgeKey"); try o.encodeIfPresent(rim, forKey: "rim")
        }

        /// Save the native reference that fixes this anchor's rotation around its face normal.
        public func capturingClocking(for body: EvaluatedBody, using geometry: GeometryService) async throws -> Anchor {
            let (_, edge) = try await frame(on: body, using: geometry, capturing: true)
            if rim != nil { return self }
            return try Anchor(bodyID: bodyID, faceKey: faceKey, clockingEdgeKey: edge)
        }

        public struct ClockingChoice: Sendable, Identifiable { public let id: String; public let ordinal: UInt32; public let direction: SIMD3<Double> }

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
            if let rim {
                let circle = try await resolvedRim(on: body, using: geometry)
                return (circle.frame, rim.edgeKey)
            }
            let result = try await frames(on: body, using: geometry, mode: capturing ? .capture : .saved)
            guard let first = result.first else {
                throw SketchError.invalid("The anchor face needs a persistent straight, circular, or supported spline boundary edge to define its clocking.")
            }
            return first
        }

        func resolvedRim(on body: EvaluatedBody, using geometry: GeometryService) async throws
            -> (frame: SketchFrame, radius: Double) {
            guard let rim, body.id == bodyID else { throw SketchError.invalid("Select a circular joint boundary.") }
            let solid = body.scene.solid, mesh = body.scene.mesh
            let key = mesh.preferredEdgeReference(rim.edgeKey)
            let boundary = try await geometry.faceBoundaryEdges(ofFace: faceKey, on: solid, scope: .all)
            let outer = try await geometry.faceBoundaryEdges(ofFace: faceKey, on: solid, scope: .outer)
            guard boundary.contains(where: { mesh.edgeReferences[$0] == key }),
                  outer.contains(where: { mesh.edgeReferences[$0] == key }) != rim.inner,
                  case .circle(let center, let axis, let start, let radius, _, true) =
                    try await geometry.projectionGeometry(ofEdge: key, on: solid) else {
                throw SketchError.invalid("The circular boundary changed. Find a new shaft and bore pair.")
            }
            let (_, outward) = try await geometry.planarFaceCentroid(of: faceKey, on: solid)
            let normal = simd_normalize(outward)
            guard abs(simd_dot(normal, axis)) > 0.999999 else {
                throw SketchError.invalid("The selected rim no longer lies on the anchor plane.")
            }
            let x = simd_quatd(angle: rim.phase, axis: normal).act(simd_normalize(start))
            return (SketchFrame(origin: center + rim.offsetMM * normal, xDirection: x, yDirection: simd_cross(normal, x)), radius)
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
    public let id: CADID; public let name: String; public let kind: Kind; public let parent, child: Anchor
    public let position, minimum, maximum: Double
    /// Signed axial travel per positive turn around the parent face normal.
    public let leadMMPerTurn: Double?; public let axes: [String: Coordinate]?; public let cam: Cam?; public let spring: Spring?

    public func axialOffset(at value: Double) -> Double {
        if let leadMMPerTurn { return value / (2 * .pi) * leadMMPerTurn }
        return kind == .slider || kind == .cylindrical ? value : 0
    }

    public init(id: CADID = CADID(), name: String, kind: Kind, parent: Anchor, child: Anchor,
                position: Double = 0, minimum: Double = 0, maximum: Double = 0, leadMMPerTurn: Double? = nil,
                axes: [String: Coordinate]? = nil, cam: Cam? = nil, spring: Spring? = nil) throws {
        guard (1...128).contains(name.unicodeScalars.count), name == name.trimmingCharacters(in: .whitespacesAndNewlines) else {
            throw SketchError.invalid("Enter an assembly joint name from 1 to 128 characters.")
        }
        try kind.validate(parent: parent, child: child)
        guard parent.bodyID != child.bodyID else {
            throw SketchError.invalid("Choose two different bodies for the assembly joint.")
        }
        guard kind.positionRange.contains(minimum), kind.positionRange.contains(maximum), minimum <= maximum else {
            let hint = switch kind {
            case .fixed, .coincident, .parallel, .concentric, .tangent, .gearMesh, .fastener: "This constraint has no travel limits."
            case .hinge, .ball: "Enter ordered angle limits between −360° and 360°."
            case .slider, .distance, .cylindrical, .pinSlot, .planar: "Use distances between −100,000 and 100,000 mm."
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
        self.id = id; self.name = name; self.kind = kind; self.parent = parent; self.child = child
        self.position = position; self.minimum = minimum; self.maximum = maximum; self.leadMMPerTurn = leadMMPerTurn
        if cam != nil || spring != nil {
            guard kind.acceptsFollower, minimum < maximum else {
                throw SketchError.invalid("Use a slider, pin-slot or cylindrical joint with distinct travel stops for a cam or spring.")
            }
        }
        self.cam = cam; self.spring = spring
        let supported = kind.secondaryAxes
        guard (axes ?? [:]).keys.allSatisfy({ key in supported.contains { $0.rawValue == key } }) else {
            throw SketchError.invalid("Choose only the independent axes of this joint type.")
        }
        var coordinates: [String: Coordinate] = [:]
        for axis in supported {
            let coordinate = axes?[axis.rawValue] ?? axis.initial
            let range = axis.isAngular ? ModelLimits.signedFullTurn : ModelLimits.signedOffset
            guard range.contains(coordinate.minimum), range.contains(coordinate.maximum),
                  coordinate.minimum <= coordinate.position, coordinate.position <= coordinate.maximum else {
                throw SketchError.invalid("Check the \(axis.rawValue) limits and enter a position within them.")
            }
            coordinates[axis.rawValue] = coordinate
        }
        self.axes = coordinates.isEmpty ? nil : coordinates
    }

    private static let allowedKeys: Set<String> = [
        "id", "name", "kind", "parent", "child", "position", "minimum", "maximum", "leadMMPerTurn", "axes", "cam", "spring"
    ]
    public init(from decoder: Decoder) throws {
        let o = try decoder.wireContainer(requiring: Self.allowedKeys)
        try self.init(id: o.get("id"), name: o.get("name"), kind: o.get("kind"), parent: o.get("parent"), child: o.get("child"),
                      position: o.get("position"), minimum: o.get("minimum"), maximum: o.get("maximum"),
                      leadMMPerTurn: o.getPresent("leadMMPerTurn"), axes: o.getPresent("axes"),
                      cam: o.getPresent("cam"), spring: o.getPresent("spring"))
    }

    public var movableCoordinates: [Axis?] {
        guard kind.hasTravel else { return [] }
        var result: [Axis?] = minimum < maximum ? [nil] : []
        for axis in kind.secondaryAxes {
            if let value = axes?[axis.rawValue], value.minimum < value.maximum { result.append(axis) }
        }
        return result
    }

    public func coordinate(_ axis: Axis?) throws -> Coordinate {
        guard let axis else { return Coordinate(position: position, minimum: minimum, maximum: maximum) }
        guard let coordinate = axes?[axis.rawValue] else {
            throw SketchError.invalid("“\(name)” has no \(axis.rawValue) axis.")
        }
        return coordinate
    }

    public func withPosition(_ value: Double, on axis: Axis? = nil) throws -> Self {
        var updated = axes
        if let axis {
            let limits = try coordinate(axis)
            updated?[axis.rawValue] = Coordinate(position: value, minimum: limits.minimum, maximum: limits.maximum)
        }
        return try Self(id: id, name: name, kind: kind, parent: parent, child: child,
                 position: axis == nil ? value : position, minimum: minimum, maximum: maximum, leadMMPerTurn: leadMMPerTurn,
                 axes: updated, cam: cam, spring: spring)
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
        var seats: [CADID: [String: String]] = [:]
        for joint in joints where joint.kind == .fastener {
            guard let key = joint.parent.rim?.edgeKey else { continue }
            if let other = seats[joint.parent.bodyID]?[key] {
                throw SketchError.invalid("‘\(other)’ and ‘\(joint.name)’ use the same hole. Choose an unused seat for the second fastener.")
            }
            seats[joint.parent.bodyID, default: [:]][key] = joint.name
        }
        var pendingChildren = Set(joints.map(\.child.bodyID))
        guard pendingChildren.count == joints.count else {
            let grouped = Dictionary(grouping: joints, by: { $0.child.bodyID })
            let group = joints.compactMap { grouped[$0.child.bodyID] }.first { $0.count > 1 } ?? []
            let names = group.map { "‘" + $0.name + "’" }.joined(separator: " and ")
            throw SketchError.invalid("\(names) both position the same body. Edit its existing constraint or choose a different moving body.")
        }
        var pending = joints, ordered: [Self] = []
        while !pending.isEmpty {
            guard let index = pending.firstIndex(where: { !pendingChildren.contains($0.parent.bodyID) }) else {
                let names = pending.map { "‘" + $0.name + "’" }.joined(separator: ", ")
                throw SketchError.invalid("Placement cycle affecting \(names). Reverse or remove a link so one body stays independent.")
            }
            let joint = pending.remove(at: index)
            pendingChildren.remove(joint.child.bodyID)
            ordered.append(joint)
        }
        return ordered
    }

    public static func solve(_ joints: [Self], drives: [ScrewDrive]? = nil,
                             in part: PartEvaluation, using geometry: GeometryService,
                             reusing previous: PartEvaluation? = nil) async throws -> AssemblyPose {
        // Travel checks solve over a committed part; history edits supply a separate previous snapshot.
        let prior = previous ?? part
        let drives = drives ?? part.package.manifest.screwDrives
        try validate(joints)
        try validateDriveRecords(joints, drives: drives)
        let fitted = liveFittedLinks(in: part)
        let rigid = try rigidFollowers(in: part, joints: joints, drives: drives, fitted: fitted)
        let graph = PlacementGraph(joints: joints, drives: drives, fittedLinks: fitted, rigid: rigid)
        guard rigid.isEmpty || !graph.pending.contains(where: { if case .rigid = $0 { true } else { false } }) else {
            throw SketchError.invalid("A rigid subassembly creates a placement cycle. Change its parent mate or switch it to Flexible.")
        }
        let saved = Dictionary(uniqueKeysWithValues: prior.package.manifest.assemblyJoints.map { ($0.id, $0) })
        var pose = AssemblyPose.empty
        if let mechanism = part.package.manifest.mechanism {
            // Overlay the simultaneous links before evaluating followers so
            // fitted parts inherit the solved world transform of their stock.
            let members = mechanism.members
            let children = Set(graph.ordered.map(\.childID))
            guard members.isDisjoint(with:children),
                  joints.allSatisfy({ !members.contains($0.child.bodyID) && !members.contains($0.parent.bodyID) }),
                  drives.allSatisfy({ !members.contains($0.shaft.bodyID) && !members.contains($0.nut.bodyID) }) else {
                throw SketchError.invalid("A mechanism body cannot also follow another placement. Remove the conflicting mate or fitted link.")
            }
            let solution = try mechanism.solve()
            for (id,placement) in solution.placements {
                try Task.checkCancellation()
                guard let version = part.active[id], let body = part.componentBody(version) else {
                    throw SketchError.invalid("A moving group needs an active body. Restore it or remove it from the mechanism.")
                }
                pose.placements[id] = placement
                pose.bodies[id] = try await placement.placed(body,using:geometry,reusing:prior)
            }
        }
        pose.screwDriveDiagnostics = graph.driveDiagnostics
        var unavailableDriveBodies = graph.unavailableDriveBodies

        // The shaft is a root but also moves. Compute both drive bodies before
        // placing any descendants of either shaft or nut.
        for drive in drives where graph.driveDiagnostics[drive.id] == nil {
            try Task.checkCancellation()
            do {
                let solved = try await drive.solve(in: part, using: geometry, reusing: prior)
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
                    if saved[joint.id] == joint, joint.canReuseAnchors(in: part, parentPose: parentPose, reusing: prior) {
                        let child = joint.child.bodyID
                        pose.bodies[child] = prior.assembly.bodies[child]
                        pose.placements[child] = prior.assembly.placements[child]
                        pose.axisByJoint[joint.id] = prior.assembly.axisByJoint[joint.id]
                        pose.secondaryAxes[joint.id] = prior.assembly.secondaryAxes[joint.id]
                        continue
                    }
                    let solved = try await joint.solve(in: part, parentPose: parentPose, using: geometry, reusing: prior)
                    pose.bodies[solved.body.id] = solved.body
                    pose.placements[solved.body.id] = solved.placement
                    pose.axisByJoint[joint.id] = solved.axis
                    if !solved.secondary.isEmpty { pose.secondaryAxes[joint.id] = solved.secondary }
                case .rigid(_, let member):
                    // Joint placements are world deltas applied to the component-space
                    // solid. The identical delta preserves every member's offset.
                    guard let version = part.active[member], let body = part.componentBody(version) else {
                        throw SketchError.invalid("Restore the missing rigid subassembly member.")
                    }
                    pose.placements[member] = parentPose
                    pose.bodies[member] = try await parentPose.placed(body, using: geometry, reusing: prior)
                case .fitted(let link):
                    let solved = try await link.solve(in: part, parentPose: parentPose, using: geometry, reusing: prior)
                    pose.bodies[solved.body.id] = solved.body
                    pose.placements[solved.body.id] = solved.placement
                case .drive: break
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                if case .rigid = relationship { throw error }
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
        let fitted = liveFittedLinks(in: part)
        let rigid = (try? rigidFollowers(in: part, joints: configuration.joints, drives: configuration.drives, fitted: fitted)) ?? []
        let relationships = PlacementRelationship.all(joints: configuration.joints, drives: configuration.drives,
                                                        fittedLinks: fitted) + rigid
        let children = Dictionary(grouping: relationships, by: \.parentID)
        var moving: Set<CADID> = [], pending = roots
        while let parent = pending.popLast() {
            guard moving.insert(parent).inserted else { continue }
            pending.append(contentsOf: (children[parent] ?? []).map(\.childID))
        }
        return moving
    }

    /// Collapse each outermost rigid branch onto the one body driven by a
    /// relation outside the branch. Include these edges in both the solver and
    /// motion queries, so outgoing joints start in the new frame in this solve.
    private static func rigidFollowers(in part: PartEvaluation, joints: [Self], drives: [ScrewDrive],
                                       fitted: [FittedPartFollowLink]) throws -> [PlacementRelationship] {
        let manifest = part.package.manifest
        guard manifest.components.contains(where: { $0.mode == .rigid }) else { return [] }
        let tree = manifest.componentHierarchy
        var rigid: [CADID: CADID] = [:]
        for node in tree.ordered {
            rigid[node.component.id] = node.rigidAncestor ?? (node.component.mode == .rigid ? node.component.id : nil)
        }
        let owners = manifest.componentOwnership.bodies
        var groups: [CADID: Set<CADID>] = [:]
        for body in part.active.keys {
            if let owner = owners[body], let branch = rigid[owner] { groups[branch, default: []].insert(body) }
        }
        var drivers = [CADID: CADID]()
        for edge in PlacementRelationship.all(joints: joints, drives: drives, fittedLinks: fitted) {
            drivers[edge.childID] = edge.parentID
        }
        let sources = Set(drives.map(\.shaft.bodyID)).union(manifest.mechanism?.members ?? [])
        var edges: [PlacementRelationship] = []
        for (id, members) in groups where members.count > 1 {
            let inputs = members.filter { drivers[$0] != nil || sources.contains($0) }
            guard let pivot = inputs.first else { continue }
            guard inputs.count == 1, drivers[pivot].map({ !members.contains($0) }) ?? true else {
                throw SketchError.invalid("\(tree.records[id]?.name ?? "A rigid assembly") needs one external driver and no internal joints. Switch to Flexible to articulate members independently.")
            }
            for member in members where member != pivot { edges.append(.rigid(pivot, member)) }
        }
        return edges
    }

    private static func liveFittedLinks(in part: PartEvaluation) -> [FittedPartFollowLink] {
        part.fitFollowLinks.filter { part.active[$0.child.bodyId] != nil }
    }

    /// A fully defined joint only reads its two anchor frames and the incoming
    /// parent pose. Constraints can also depend on authored frames or gear data.
    private func canReuseAnchors(in part: PartEvaluation, parentPose: AssemblyRigidPose, reusing prior: PartEvaluation) -> Bool {
        guard !kind.isConstraint, prior.assembly.axisByJoint[id] != nil,
              prior.assembly.placements[child.bodyID] != nil, prior.assembly.bodies[child.bodyID] != nil,
              parentPose.exactlyMatches(prior.assembly.placements[parent.bodyID] ?? .identity) else { return false }
        for endpoint in [parent.bodyID, child.bodyID] {
            guard let version = part.active[endpoint], prior.active[endpoint] == version,
                  let current = part.componentBody(version), let saved = prior.componentBody(version),
                  current.scene.solid === saved.scene.solid, current.scene.mesh.id == saved.scene.mesh.id,
                  current.rgba == saved.rgba else { return false }
        }
        return true
    }

    private func solve(in part: PartEvaluation, parentPose: AssemblyRigidPose, using geometry: GeometryService,
                       reusing previous: PartEvaluation) async throws
        -> (body: EvaluatedBody, placement: AssemblyRigidPose, axis: AssemblyAxis, secondary: [Axis: AssemblyAxis]) {
        func body(_ id: CADID) -> EvaluatedBody? { part.active[id].flatMap(part.componentBody) }
        guard let fixed = body(parent.bodyID), let moving = body(child.bodyID) else {
            let role = body(parent.bodyID) == nil ? "parent" : "moving"
            throw SketchError.invalid("The \(role) body is unavailable. Restore its solid or choose a replacement anchor.")
        }
        if kind.isConstraint {
            let result = try await constrainedPose(fixed: fixed, moving: moving, in: part, parentPose: parentPose, using: geometry)
            return (try await result.placement.placed(moving, using: geometry, reusing: previous), result.placement, result.axis, [:])
        }
        let parentFrame: SketchFrame, childFrame: SketchFrame
        if let rim = parent.rim {
            let a = try await parent.resolvedRim(on: fixed, using: geometry)
            let b = try await child.resolvedRim(on: moving, using: geometry)
            let clearance = rim.inner ? a.radius - b.radius : b.radius - a.radius
            guard clearance >= -1e-7 else {
                throw SketchError.invalid("The shaft is larger than the bore. Resize the fit or find a new pair.")
            }
            parentFrame = a.frame
            childFrame = b.frame
        } else {
            parentFrame = try await anchorFrame(parent, on: fixed, role: "parent", using: geometry)
            childFrame = try await anchorFrame(child, on: moving, role: "moving", using: geometry)
        }
        let origin = parentPose.point(parentFrame.origin)
        let axis = simd_normalize(parentPose.rotation.act(parentFrame.normal))
        let parentRotation = parentPose.rotation * Self.orientation(of: parentFrame)
        let opposed = simd_quatd(real: 0, imag: SIMD3(1, 0, 0))
        let u = simd_normalize(parentPose.rotation.act(parentFrame.xDirection))
        let v = simd_cross(axis, u)
        let angle = kind.isAngular ? position : (axes?["spin"]?.position ?? 0)
        var spin = simd_quatd(angle: angle, axis: axis)
        var secondary: [Axis: AssemblyAxis] = [:]
        if kind == .ball {
            // Each control rotates about its intrinsic axis after the preceding rotations.
            let pitch = simd_quatd(angle: axes?["pitch"]?.position ?? 0, axis: v)
            let roll = simd_quatd(angle: axes?["roll"]?.position ?? 0, axis: u)
            secondary[.pitch] = AssemblyAxis(origin: origin, direction: spin.act(v))
            secondary[.roll] = AssemblyAxis(origin: origin, direction: (spin * pitch).act(u))
            spin = spin * pitch * roll
        }
        let rotation = simd_normalize(spin * parentRotation * opposed * Self.orientation(of: childFrame).inverse)
        let offset = kind.slidesInPlane ? position * u + (axes?["v"]?.position ?? 0) * v : axialOffset(at: position) * axis
        let placement = AssemblyRigidPose(rotation: rotation, translation: origin + offset - rotation.act(childFrame.origin))
        if kind.secondaryAxes.contains(.spin) {
            secondary[.spin] = AssemblyAxis(origin: origin + offset, direction: axis)
        }
        if kind == .planar { secondary[.v] = AssemblyAxis(origin: origin + position * u, direction: v) }
        let primary = AssemblyAxis(origin: origin, direction: kind.slidesInPlane ? u : axis)
        return (try await placement.placed(moving, using: geometry, reusing: previous), placement, primary, secondary)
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

public struct AssemblyAxis: Sendable { public let origin, direction: SIMD3<Double> }

public struct AssemblyRigidPose: Sendable {
    public let rotation: simd_quatd; public let translation: SIMD3<Double>

    public init(rotation: simd_quatd, translation: SIMD3<Double>) { self.rotation = rotation; self.translation = translation }
    public static let identity = Self(rotation: simd_quatd(real: 1, imag: .zero), translation: .zero)
    public func point(_ location: SIMD3<Double>) -> SIMD3<Double> { rotation.act(location) + translation }

    public func applied(to frame: SketchFrame) -> SketchFrame {
        isIdentity ? frame : SketchFrame(origin: point(frame.origin), xDirection: rotation.act(frame.xDirection), yDirection: rotation.act(frame.yDirection))
    }

    /// Apply the local pose first and this pose second.
    public func composed(with local: Self) -> Self {
        if isIdentity { return local }; if local.isIdentity { return self }
        return Self(rotation: simd_normalize(rotation * local.rotation), translation: point(local.translation))
    }

    public var inverse: Self { let inv = rotation.inverse; return Self(rotation: inv, translation: inv.act(-translation)) }
    public var isIdentity: Bool { rotation.imag == .zero && abs(rotation.real) == 1 && translation == .zero }
    func exactlyMatches(_ other: Self) -> Bool {
        translation == other.translation && (rotation.vector == other.rotation.vector || rotation.vector == -other.rotation.vector)
    }

    public func placed(_ body: EvaluatedBody, using geometry: GeometryService, reusing previous: PartEvaluation? = nil,
                       volumeFailure: String = "The joint could not preserve the moving body's exact solid volume.") async throws -> EvaluatedBody {
        if isIdentity { return body }
        // A dimension change can retain the same BodyVersion. Only the same
        // component-space solid at the exact solved pose can keep its mesh.
        if let previous, let prior = previous.assembly.bodies[body.id],
           prior.version == body.version, prior.rgba == body.rgba,
           previous.componentBody(body.version)?.scene.solid === body.scene.solid,
           let placement = previous.assembly.placements[body.id], exactlyMatches(placement) {
            return prior
        }
        let scene = try await geometry.placedScene(of: body.scene, by: ResolvedFaceMove(rotation: rotation, translation: translation))
        let source = body.scene.properties, result = scene.properties
        guard result.solidCount == source.solidCount, result.volume.isFinite,
              abs(result.volume - source.volume) <= max(1e-6, source.volume * 1e-8) else {
            throw SketchError.invalid(volumeFailure)
        }
        return EvaluatedBody(version: body.version, scene: scene, rgba: body.rgba)
    }
}

public struct AssemblyPose: Sendable {
    public fileprivate(set) var bodies: [CADID: EvaluatedBody] = [:]; public fileprivate(set) var placements: [CADID: AssemblyRigidPose] = [:]
    public fileprivate(set) var diagnostics: [CADID: String] = [:]; public fileprivate(set) var fittedDiagnostics: [CADID: String] = [:]
    public fileprivate(set) var screwDriveDiagnostics: [CADID: String] = [:]; public fileprivate(set) var axisByJoint: [CADID: AssemblyAxis] = [:]
    fileprivate var secondaryAxes: [CADID: [AssemblyJoint.Axis: AssemblyAxis]] = [:]

    public func motionAxis(for joint: CADID, coordinate: AssemblyJoint.Axis?) -> AssemblyAxis? {
        coordinate.map { secondaryAxes[joint]?[$0] } ?? axisByJoint[joint]
    }
    public static let empty = Self()
}

private enum PlacementRelationship {
    case joint(AssemblyJoint), fitted(FittedPartFollowLink), drive(ScrewDrive), rigid(CADID, CADID)
    var parentID: CADID { switch self { case .joint(let j): j.parent.bodyID; case .fitted(let l): l.source.bodyId; case .drive(let d): d.shaft.bodyID; case .rigid(let id, _): id } }
    var childID: CADID { switch self { case .joint(let j): j.child.bodyID; case .fitted(let l): l.child.bodyId; case .drive(let d): d.nut.bodyID; case .rigid(_, let id): id } }
    func diagnose(_ message: String, in pose: inout AssemblyPose) {
        switch self {
        case .joint(let j): pose.diagnostics[j.id] = message
        case .fitted(let l): pose.fittedDiagnostics[l.featureID] = message
        case .drive(let d): pose.screwDriveDiagnostics[d.id] = message
        case .rigid: break // Incoming driver owns the diagnostic.
        }
    }
    static func all(joints: [AssemblyJoint], drives: [ScrewDrive], fittedLinks: [FittedPartFollowLink]) -> [Self] {
        joints.map(Self.joint) + fittedLinks.map(Self.fitted) + drives.map(Self.drive)
    }
}

private struct PlacementGraph {
    static let conflictMessage = "A body can have only one placement parent. Turn off Follow Source Position or remove the competing joint."
    static let cycleMessage = "Assembly relationships form or depend on a placement cycle. Remove a relationship to restore placement."

    let ordered, pending: [PlacementRelationship]; let conflicts: Set<CADID>
    let driveDiagnostics: [CADID: String]; let unavailableDriveBodies: Set<CADID>

    init(joints: [AssemblyJoint], drives: [ScrewDrive], fittedLinks: [FittedPartFollowLink], rigid: [PlacementRelationship] = []) {
        let relationships = PlacementRelationship.all(joints: joints, drives: drives, fittedLinks: fittedLinks) + rigid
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
    func solve(in part: PartEvaluation, parentPose: AssemblyRigidPose, using geometry: GeometryService,
               reusing previous: PartEvaluation) async throws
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
        let placed = try await placement.placed(body, using: geometry, reusing: previous,
                                                volumeFailure: "Following the source could not preserve the fitted body's exact solid volume.")
        return (placed, placement)
    }
}

extension AssemblyJoint {
    public struct Suggestion: Sendable {
        public let parent, child: Anchor; public let parentFace, childFace: UInt32
        public let shaftRadius, boreRadius: Double?; public let travelMM: Double
        public var kind: Kind = .fixed; public var pitchDistance: Double? = nil; public var seatCenter: SIMD3<Double>? = nil
        public var radialClearance: Double? { shaftRadius.flatMap { s in boreRadius.map { max(0, $0 - s) } } }
    }

    private struct Seat {
        let face: String; let ordinal: UInt32; let center, normal: SIMD3<Double>; let circles: [Circle]
        struct Circle { let key: String; let inner: Bool; let center, x: SIMD3<Double>; let radius: Double }
    }

    /// Read exact boundaries in authored space, then rank them where the bodies are displayed.
    private static func seats(_ id: CADID, in part: PartEvaluation, using geometry: GeometryService) async throws -> [Seat] {
        guard let version = part.active[id], let body = part.versions[version], part.assembledBody(version) != nil else {
            throw SketchError.invalid("Choose two available solids.")
        }
        let transform = part.placementFromComponentLocal(for: version)
        let solid = body.scene.solid, mesh = body.scene.mesh
        let circular = Set(mesh.edges.filter(\.isCircular).map(\.key))
        var result: [Seat] = []
        let faces = mesh.planarFaceKeys.sorted()
        for ordinal in faces {
            try Task.checkCancellation()
            guard let face = mesh.faceReferences[ordinal], face.isProvenanceKey else { continue }
            let (center, direction) = try await geometry.planarFaceCentroid(of: face, on: solid)
            let normal = simd_normalize(transform.rotation.act(direction))
            var circles: [Seat.Circle] = []
            if !circular.isEmpty {
                let edges: [UInt32], outer: Set<UInt32>
                do {
                    edges = try await geometry.faceBoundaryEdges(ofFace: face, on: solid, scope: .all)
                    outer = Set(try await geometry.faceBoundaryEdges(ofFace: face, on: solid, scope: .outer))
                } catch let error as GeometryFailure where error.kind == .reference || error.kind == .unsupportedTopology {
                    // A face can be usable as a plane even if a trimmed boundary has no persistent edge.
                    result.append(Seat(face: face, ordinal: ordinal, center: transform.point(center), normal: normal, circles: []))
                    continue
                }
                for edge in edges where circular.contains(edge) {
                    try Task.checkCancellation()
                    guard let key = mesh.edgeReferences[edge], key.isProvenanceKey,
                          case .circle(let origin, _, let start, let radius, _, true) =
                            try await geometry.projectionGeometry(ofEdge: key, on: solid) else { continue }
                    circles.append(.init(key: key, inner: !outer.contains(edge), center: transform.point(origin),
                                         x: transform.rotation.act(start), radius: radius))
                }
            }
            result.append(Seat(face: face, ordinal: ordinal, center: transform.point(center), normal: normal, circles: circles))
        }
        return result
    }

    /// Suggestions are proposals only. The normal joint solver and interference preview still run before Apply.
    public static func suggestions(parent: CADID, child: CADID, in part: PartEvaluation,
                                   using geometry: GeometryService, configuration: AssemblyConfiguration? = nil) async throws -> [Suggestion] {
        guard parent != child else { throw SketchError.invalid("Choose two different bodies.") }
        let layout = configuration ?? AssemblyConfiguration(joints: part.package.manifest.assemblyJoints,
                                                            drives: part.package.manifest.screwDrives)
        guard !layout.joints.contains(where: { $0.child.bodyID == child }),
              !layout.drives.contains(where: { $0.nut.bodyID == child || $0.shaft.bodyID == child }),
              !part.fittedPartFollowsSource(child) else {
            throw SketchError.invalid("The moving body already has a placement constraint. Edit that relationship or swap the bodies.")
        }
        guard !movingBodies(from: child, with: layout, in: part).contains(parent) else {
            throw SketchError.invalid("The fixed body already follows the moving body. This joint would form a cycle.")
        }
        if let pair = try GearPair(parent: parent, child: child, in: part) {
            func cap(_ id: CADID) throws -> (Anchor, UInt32) {
                guard let version = part.active[id], let mesh = part.versions[version]?.scene.mesh,
                      let ordinal = mesh.planarFaceKeys.sorted().first(where: { mesh.faceReferences[$0]?.isProvenanceKey == true }),
                      let key = mesh.faceReferences[ordinal] else {
                    throw SketchError.invalid("Restore the gear's end face before positioning it.")
                }
                return (try Anchor(bodyID: id, faceKey: key), ordinal)
            }
            let a = try cap(parent), b = try cap(child)
            let result = try pair.solve(parentPose: part.assembly.placements[parent] ?? .identity)
            let shift = simd_distance(result.placement.point(pair.b.translation), pair.b.translation)
            return [Suggestion(parent: a.0, child: b.0, parentFace: a.1, childFace: b.1, shaftRadius: nil, boreRadius: nil,
                                travelMM: shift, kind: .gearMesh, pitchDistance: pair.distance)]
        }
        let occupied = Set(layout.joints.filter { $0.kind == .fastener && $0.parent.bodyID == parent }
            .compactMap { $0.parent.rim?.edgeKey })
        let hardware = fastener(child, in: part)
        let tip = part.active[child].flatMap { version in
            hardware.map { part.resolvedPlacement(for: version).point(SIMD3(0, 0, -$0.length)) }
        }
        let fixed = try await seats(parent, in: part, using: geometry)
        let moving = try await seats(child, in: part, using: geometry)
        func span(_ id: CADID, along axis: SIMD3<Double>) -> ClosedRange<Double>? {
            guard let version = part.active[id], let box = part.assembledBody(version)?.scene.properties else { return nil }
            let mid = simd_dot((box.minimum + box.maximum) * 0.5, axis)
            let half = simd_dot((box.maximum - box.minimum) * 0.5, simd_abs(axis))
            return (mid - half)...(mid + half)
        }
        var coaxial: [Suggestion] = []
        var fits: [Suggestion] = [], planes: [Suggestion] = [], tangents: [Suggestion] = []
        let prior = part.package.manifest.assemblyJoints.first { $0.child.bodyID == child && $0.parent.bodyID == parent }
        for a in fixed {
            try Task.checkCancellation()
            guard let fixedSpan = span(parent, along: a.normal), let movingSpan = span(child, along: a.normal) else { continue }
            let overlap = min(fixedSpan.upperBound, movingSpan.upperBound) - max(fixedSpan.lowerBound, movingSpan.lowerBound)
            for b in moving where simd_dot(a.normal, b.normal) < -0.99999999 {
                let distance = simd_distance(a.center, b.center)
                if planes.count < 3 || distance < planes[2].travelMM {
                    planes.append(try Suggestion(parent: Anchor(bodyID: parent, faceKey: a.face),
                        child: Anchor(bodyID: child, faceKey: b.face), parentFace: a.ordinal, childFace: b.ordinal,
                        shaftRadius: nil, boreRadius: nil, travelMM: distance))
                    planes.sort { $0.travelMM < $1.travelMM }
                    if planes.count > 3 { planes.removeLast() }
                }
                for p in a.circles {
                    try Task.checkCancellation()
                    for q in b.circles {
                        if !p.inner, !q.inner, overlap > 1e-7, hardware == nil {
                            let radial = simd_length(simd_cross(q.center - p.center, a.normal))
                            if radial > 1e-7 {
                                let travel = abs(radial - p.radius - q.radius)
                                if tangents.isEmpty || travel < tangents[0].travelMM {
                                    let pa = try Anchor(bodyID: parent, faceKey: a.face, rim: .init(edgeKey: p.key, inner: false))
                                    let ca = try Anchor(bodyID: child, faceKey: b.face, rim: .init(edgeKey: q.key, inner: false))
                                    tangents = [Suggestion(parent: pa, child: ca, parentFace: a.ordinal, childFace: b.ordinal,
                                                            shaftRadius: nil, boreRadius: nil, travelMM: travel, kind: .tangent)]
                                }
                            }
                        }
                        if p.inner == q.inner {
                            // Bores on adjacent plates and end-to-end shafts can share an axis
                            // without implying that one radius must fit inside the other.
                            guard hardware == nil, p.inner || overlap <= 1e-7 else { continue }
                            let travel = simd_length(simd_cross(q.center - p.center, a.normal))
                            if coaxial.isEmpty || travel < coaxial[0].travelMM {
                                let pa = try Anchor(bodyID: parent, faceKey: a.face, rim: .init(edgeKey: p.key, inner: p.inner))
                                let ca = try Anchor(bodyID: child, faceKey: b.face, rim: .init(edgeKey: q.key, inner: q.inner))
                                coaxial = [Suggestion(parent: pa, child: ca, parentFace: a.ordinal, childFace: b.ordinal,
                                                       shaftRadius: nil, boreRadius: nil, travelMM: travel,
                                                       kind: .concentric, seatCenter: p.center)]
                            }
                            continue
                        }
                        if let tip, !p.inner || occupied.contains(p.key) || simd_distance(tip, q.center) > 1e-5 { continue }
                        let shaft = p.inner ? q.radius : p.radius, bore = p.inner ? p.radius : q.radius
                        guard bore + 1e-7 >= shaft, bore - shaft <= max(0.5, shaft * 0.1) else { continue }
                        let delta = q.center - p.center
                        let depth = simd_dot(delta, a.normal)
                        // Opposed end faces pointing into one another have a positive gap.
                        // Close that gap. Retain insertion depth when the shaft is already inside.
                        if hardware == nil && depth < -1e-7 && overlap <= 1e-7 { continue }
                        let target = hardware.map { -$0.length } ?? min(0, depth)
                        var offset = target
                        var phase = atan2(simd_dot(a.normal, simd_cross(p.x, q.x)), simd_dot(p.x, q.x))
                        // Re-selecting a saved study must not add its current angle or stroke twice.
                        if let prior, let axis = part.assembly.axisByJoint[prior.id] {
                            let sign = simd_dot(axis.direction, a.normal)
                            offset -= sign * prior.axialOffset(at: prior.position)
                            if prior.kind.isAngular { phase -= sign * prior.position }
                            if prior.kind == .cylindrical { phase -= sign * (prior.axes?["spin"]?.position ?? 0) }
                            phase = phase.remainder(dividingBy: 2 * .pi)
                        }
                        guard ModelLimits.signedOffset.contains(offset) else { continue }
                        let pa = try Anchor(bodyID: parent, faceKey: a.face,
                            rim: .init(edgeKey: p.key, inner: p.inner, offsetMM: offset, phase: phase))
                        let ca = try Anchor(bodyID: child, faceKey: b.face, rim: .init(edgeKey: q.key, inner: q.inner))
                        let travel = simd_length(delta - target * a.normal)
                        fits.append(Suggestion(parent: pa, child: ca, parentFace: a.ordinal, childFace: b.ordinal,
                                               shaftRadius: shaft, boreRadius: bore, travelMM: travel,
                                               kind: hardware == nil ? .hinge : .fastener, seatCenter: p.inner ? p.center : q.center))
                        fits.sort { lhs, rhs in
                            let l = (lhs.travelMM, lhs.radialClearance ?? 0, abs(lhs.parent.rim?.offsetMM ?? 0))
                            let r = (rhs.travelMM, rhs.radialClearance ?? 0, abs(rhs.parent.rim?.offsetMM ?? 0))
                            return l < r
                        }
                        if fits.count > 3 { fits.removeLast() }
                    }
                }
            }
        }
        if hardware != nil && fits.isEmpty && !occupied.isEmpty {
            throw SketchError.invalid("No compatible open seat. Check the shank diameter or move a fastener that occupies the hole.")
        }
        return fits + coaxial + tangents + planes
    }
}
