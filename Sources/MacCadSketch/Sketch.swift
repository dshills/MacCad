import Foundation
import simd

public typealias Point2 = SIMD2<Double>

public enum SketchCoordinateSpace: Equatable, Sendable {
    case datum, planarFace

    public static let worldLimit = 100_000.0
    public static let faceFrameOriginLimit = 400_000.0
    // The length of worldPoint - frameOrigin bounds its projection onto
    // either unit frame axis, including a frame preserved through repair.
    private static let faceLimit = (sqrt(3) * (worldLimit + faceFrameOriginLimit)).rounded(.up)

    public var coordinateLimit: Double { self == .datum ? Self.worldLimit : Self.faceLimit }

    public func contains(_ point: Point2) -> Bool {
        abs(point.x) <= coordinateLimit && abs(point.y) <= coordinateLimit
    }
}

public struct CADID: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let description: String

    public init() { self.init(uuid: UUID()) }
    init(uuid: UUID) { description = uuid.uuidString.lowercased() }

    public init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer().decode(String.self)
        guard let uuid = UUID(uuidString: value), uuid.uuidString.lowercased() == value else {
            throw SketchError.invalid("Expected a lowercase UUID.")
        }
        description = value
    }

    public func encode(to encoder: Encoder) throws {
        var value = encoder.singleValueContainer()
        try value.encode(description)
    }

    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.description < rhs.description }
}

public enum SketchError: LocalizedError, Equatable, Sendable {
    case invalid(String)
    public var errorDescription: String? { switch self { case .invalid(let message): message } }
}

public struct WireKey: CodingKey, ExpressibleByStringLiteral {
    public let stringValue: String
    public let intValue: Int? = nil
    public init(stringValue: String) { self.stringValue = stringValue }
    public init(stringLiteral value: String) { self.init(stringValue: value) }
    public init?(intValue: Int) { nil }
}

public extension KeyedDecodingContainer where Key == WireKey {
    func requireKeys(_ allowed: Set<String>) throws {
        if let unknown = allKeys.first(where: { !allowed.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(forKey: unknown, in: self, debugDescription: "Unknown field.")
        }
    }
}

extension KeyedDecodingContainer where Key == WireKey {
    func field<T: Decodable>(_ key: WireKey) throws -> T { try decode(T.self, forKey: key) }
    func optionalField<T: Decodable>(_ key: WireKey) throws -> T? { try decodeIfPresent(T.self, forKey: key) }
}

public enum Curve: Equatable, Sendable {
    public static let supportedRadiusRange = 0.001...SketchCoordinateSpace.worldLimit

    case point(Point2)
    case line(Point2, Point2)
    case circle(center: Point2, radius: Double)
    case arc(center: Point2, radius: Double, startAngle: Double, sweep: Double)
    case spline(start: Point2, control1: Point2, control2: Point2, end: Point2)

    public enum Kind: String, Codable, Sendable { case point, line, circle, arc, spline }
    public var kind: Kind {
        switch self { case .point: .point; case .line: .line; case .circle: .circle; case .arc: .arc; case .spline: .spline }
    }

    public var isProfileEdge: Bool { kind != .point }

    public static func through(_ start: Point2, _ middle: Point2, _ end: Point2) throws -> Curve {
        let b = middle - start, c = end - start
        let left = b.x * c.y, right = b.y * c.x
        let determinant = 2 * (left - right)
        let roundoff = 8 * Double.ulpOfOne * (abs(left) + abs(right))
        guard determinant.isFinite, abs(determinant) > roundoff else {
            throw SketchError.invalid("Arc points must not be collinear.")
        }
        let b2 = simd_length_squared(b), c2 = simd_length_squared(c)
        let center = start + Point2(c.y * b2 - b.y * c2, b.x * c2 - c.x * b2) / determinant
        let startAngle = atan2(start.y - center.y, start.x - center.x)
        let endAngle = atan2(end.y - center.y, end.x - center.x)
        // The orientation of the three points selects the branch. Measure
        // in that direction so a short clockwise sweep keeps its precision.
        let sweep = determinant > 0 ? Self.positiveAngle(endAngle - startAngle) : -Self.positiveAngle(startAngle - endAngle)
        guard sweep.isFinite, sweep != 0 else { throw SketchError.invalid("The arc endpoints coincide.") }
        return .arc(center: center, radius: simd_distance(center, start),
                    startAngle: Self.positiveAngle(startAngle), sweep: sweep)
    }

    /// An arc from `start` toward the directed tangent, terminating at `end`.
    public static func tangentArc(from start: Point2, toward direction: Point2, to end: Point2) throws -> Curve {
        let directionLength = hypot(direction.x, direction.y)
        guard directionLength.isFinite, directionLength > 0 else {
            throw SketchError.invalid("Choose a start endpoint with a defined tangent.")
        }
        let chord = end - start, chordLength = hypot(chord.x, chord.y)
        guard chordLength.isFinite, chordLength > 0 else {
            throw SketchError.invalid("Place the arc end at a different point from its start.")
        }
        let tangent = direction / directionLength, unitChord = chord / chordLength
        let left = tangent.x * unitChord.y, right = tangent.y * unitChord.x
        let sine = left - right
        let roundoff = 8 * Double.ulpOfOne * (abs(left) + abs(right))
        guard abs(sine) > roundoff else {
            throw SketchError.invalid("Place the arc end off the tangent guide.")
        }
        let radius = chordLength / (2 * abs(sine))
        guard Self.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Use a tangent arc radius between 0.001 and 100,000 mm.")
        }
        // The signed angle from the tangent to the chord is half the sweep.
        let sweep = 2 * atan2(sine, simd_dot(tangent, unitChord))
        guard abs(sweep) > 0, abs(sweep) < 2 * .pi else {
            throw SketchError.invalid("The tangent arc must turn less than a full circle.")
        }
        let outward = (sine > 0 ? 1.0 : -1.0) * Point2(tangent.y, -tangent.x)
        let center = start - radius * outward
        let startAngle = Self.positiveAngle(atan2(outward.y, outward.x))
        return .arc(center: center, radius: radius, startAngle: startAngle, sweep: sweep)
    }

    public static func positiveAngle(_ radians: Double) -> Double {
        let turn = 2 * Double.pi
        let angle = radians.truncatingRemainder(dividingBy: turn)
        let positive = angle < 0 ? angle + turn : angle
        return positive >= turn ? 0 : positive
    }

    public func point(_ role: SketchRef.Role) -> Point2? {
        switch (self, role) {
        case (.point(let position), .point): position
        case (.line(let a, _), .start), (.spline(let a, _, _, _), .start): a
        case (.line(_, let b), .end), (.spline(_, _, _, let b), .end): b
        case (.circle(let center, _), .center), (.arc(let center, _, _, _), .center): center
        case (.arc(let center, let radius, let angle, _), .start): center + radius * Point2(cos(angle), sin(angle))
        case (.arc(let center, let radius, let angle, let sweep), .end):
            center + radius * Point2(cos(angle + sweep), sin(angle + sweep))
        case (.spline(_, let b, _, _), .control1): b
        case (.spline(_, _, let c, _), .control2): c
        default: nil
        }
    }

    /// The unit tangent pointing from the endpoint into this curve.
    public func tangentAwayFromEndpoint(_ role: SketchRef.Role) -> Point2? {
        guard role.isEndpoint else { return nil }
        let isStart = role == .start, tangent: Point2
        switch self {
        case .line(let start, let end):
            tangent = isStart ? end - start : start - end
        case .arc(_, _, let start, let sweep):
            let angle = isStart ? start : start + sweep
            let radial = Point2(cos(angle), sin(angle))
            tangent = (isStart == (sweep > 0) ? 1 : -1) * Point2(-radial.y, radial.x)
        case .spline(let start, let firstHandle, let secondHandle, let end):
            tangent = isStart ? firstHandle - start : secondHandle - end
        case .point, .circle:
            return nil
        }
        let length = simd_length(tangent)
        guard length.isFinite, length > 0 else { return nil }
        return tangent / length
    }

    public var radius: Double? {
        switch self { case .circle(_, let r), .arc(_, let r, _, _): r; case .point, .line, .spline: nil }
    }

    func transformed(point: (Point2) -> Point2, arcAngle: (Double) -> Double = { $0 },
                     sweepSign: Double = 1, radiusScale: Double = 1) -> Curve {
        switch self {
        case .point(let position): .point(point(position))
        case .line(let a, let b): .line(point(a), point(b))
        case .circle(let center, let radius): .circle(center: point(center), radius: radius * radiusScale)
        case .arc(let center, let radius, let start, let sweep):
            .arc(center: point(center), radius: radius * radiusScale, startAngle: arcAngle(start), sweep: sweepSign * sweep)
        case .spline(let a, let b, let c, let d):
            .spline(start: point(a), control1: point(b), control2: point(c), end: point(d))
        }
    }

    public func translated(by offset: Point2) -> Curve { transformed { $0 + offset } }

    public var lineMidpoint: Point2? {
        guard case .line(let start, let end) = self else { return nil }
        return (start + end) * 0.5
    }

    func fixPointLocation(_ role: SketchRef.Role) -> Point2? { role == .entity ? lineMidpoint : point(role) }

    public func distance(to p: Point2, splineDeviation: Double = 0.001) -> Double {
        switch self {
        case .point(let position): return simd_distance(position, p)
        case .line(let a, let b): return Self.distance(p, toSegmentFrom: a, to: b)
        case .circle(let center, let r): return abs(simd_distance(p, center) - r)
        case .arc(let center, let r, let start, let sweep):
            let delta = p - center
            let bearing = atan2(delta.y, delta.x)
            let progress = Self.positiveAngle(sweep >= 0 ? bearing - start : start - bearing)
            if progress <= abs(sweep) { return abs(simd_length(delta) - r) }
            let a = center + r * Point2(cos(start), sin(start))
            let b = center + r * Point2(cos(start + sweep), sin(start + sweep))
            return min(simd_distance(p, a), simd_distance(p, b))
        case .spline:
            guard let points = splinePoints(maximumDeviation: splineDeviation) else { return .infinity }
            return zip(points, points.dropFirst()).reduce(Double.infinity) { nearest, segment in
                min(nearest, Self.distance(p, toSegmentFrom: segment.0, to: segment.1))
            }
        }
    }

    private static func distance(_ point: Point2, toSegmentFrom a: Point2, to b: Point2) -> Double {
        let direction = b - a, squaredLength = simd_length_squared(direction)
        guard squaredLength > 0 else { return simd_distance(point, a) }
        let t = min(1, max(0, simd_dot(point - a, direction) / squaredLength))
        return simd_distance(point, a + t * direction)
    }

    public var points: [Point2] {
        switch self {
        case .point(let position): [position]
        case .line(let a, let b): [a, b]
        case .circle(let c, let r): Self.sample(c, r, 0, 2 * .pi)
        case .arc(let c, let r, let start, let sweep): Self.sample(c, r, start, sweep)
        case .spline(let a, let b, let c, let d):
            (0...64).map { sample in
                let t = Double(sample) / 64, rest = 1 - t
                return a * (rest * rest * rest) + b * (3 * rest * rest * t) + c * (3 * rest * t * t) + d * (t * t * t)
            }
        }
    }

    typealias CubicControlPoints = (a: Point2, b: Point2, c: Point2, d: Point2)

    static func splitCubic(_ a: Point2, _ b: Point2, _ c: Point2, _ d: Point2, at parameter: Double = 0.5)
        -> (CubicControlPoints, CubicControlPoints) {
        func mix(_ p: Point2, _ q: Point2) -> Point2 { p + (q - p) * parameter }
        let ab = mix(a, b), bc = mix(b, c), cd = mix(c, d)
        let left = mix(ab, bc), right = mix(bc, cd)
        let middle = mix(left, right)
        return ((a, ab, left, middle), (middle, right, cd, d))
    }

    /// Subdivides the control polygon until each chord follows the curve to the
    /// requested sketch-space tolerance. The depth limit bounds draw and pick cost.
    public func splinePoints(maximumDeviation: Double) -> [Point2]? {
        guard case .spline(let a, let b, let c, let d) = self else { return nil }
        let tolerance = maximumDeviation.isFinite && maximumDeviation > 0 ? maximumDeviation : 0.001
        var points = [a]
        func subdivide(_ a: Point2, _ b: Point2, _ c: Point2, _ d: Point2, depth: Int) {
            if depth == 12 || (Self.distance(b, toSegmentFrom: a, to: d) <= tolerance
                && Self.distance(c, toSegmentFrom: a, to: d) <= tolerance) {
                points.append(d)
                return
            }
            let (first, second) = Self.splitCubic(a, b, c, d)
            subdivide(first.a, first.b, first.c, first.d, depth: depth + 1)
            subdivide(second.a, second.b, second.c, second.d, depth: depth + 1)
        }
        subdivide(a, b, c, d, depth: 0)
        return points
    }

    private static func sample(_ center: Point2, _ radius: Double, _ start: Double, _ sweep: Double) -> [Point2] {
        (0...64).map {
            let t = start + sweep * Double($0) / 64
            return center + radius * Point2(cos(t), sin(t))
        }
    }

    public var isValid: Bool { isValid(in: .datum) }

    public func isValid(in coordinates: SketchCoordinateSpace) -> Bool {
        switch self {
        case .point(let position): return coordinates.contains(position)
        case .line(let a, let b):
            guard coordinates.contains(a), coordinates.contains(b) else { return false }
            let delta = b - a, length = simd_length(delta), minimum = SketchConstraint.linearDimensionRange.lowerBound
            if length >= minimum { return true }
            guard length > 0 else { return false }
            // A minimum-length edge can round down when its endpoints are
            // stored far from the local origin. Admit only endpoint roundoff.
            let spacing = Point2(max(a.x.ulp, b.x.ulp), max(a.y.ulp, b.y.ulp))
            return length + 2 * simd_dot(simd_abs(delta) / length, spacing) >= minimum
        case .circle(let c, let r): return coordinates.contains(c) && Self.supportedRadiusRange.contains(r)
        case .arc(let c, let r, let angle, let sweep):
            return coordinates.contains(c) && Self.supportedRadiusRange.contains(r) && angle.isFinite
                && abs(sweep) > 0 && abs(sweep) < 2 * .pi
        case .spline(let a, let b, let c, let d):
            return coordinates.contains(b) && coordinates.contains(c) && Curve.line(a, d).isValid(in: coordinates)
        }
    }
}

public struct SketchEntity: Identifiable, Equatable, Codable, Sendable {
    public let id: CADID
    public var curve: Curve
    public var construction: Bool
    public var contributesToProfile: Bool { !construction && curve.isProfileEdge }
    public var wholeReference: SketchRef { SketchRef(id, curve.isProfileEdge ? .entity : .point) }

    public init(_ curve: Curve, construction: Bool = false, id: CADID = CADID()) {
        self.id = id; self.curve = curve; self.construction = construction
    }

    private static let pointKeys: Set<String> = ["id", "kind", "construction", "position"]
    private static let lineKeys: Set<String> = ["id", "kind", "construction", "start", "end"]
    private static let circleKeys: Set<String> = ["id", "kind", "construction", "center", "radius"]
    private static let arcKeys: Set<String> = ["id", "kind", "construction", "center", "radius", "startAngle", "sweep"]
    private static let splineKeys: Set<String> = ["id", "kind", "construction", "start", "control1", "control2", "end"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        id = try object.field("id")
        construction = try object.field("construction")
        switch try object.field("kind") as Curve.Kind {
        case .point:
            try object.requireKeys(Self.pointKeys)
            curve = .point(try object.field("position"))
        case .line:
            try object.requireKeys(Self.lineKeys)
            curve = .line(try object.field("start"), try object.field("end"))
        case .circle:
            try object.requireKeys(Self.circleKeys)
            curve = .circle(center: try object.field("center"), radius: try object.field("radius"))
        case .arc:
            try object.requireKeys(Self.arcKeys)
            let angle: Double = try object.field("startAngle")
            guard (0..<(2 * .pi)).contains(angle) else { throw SketchError.invalid("Invalid arc start angle.") }
            curve = .arc(center: try object.field("center"), radius: try object.field("radius"),
                         startAngle: angle, sweep: try object.field("sweep"))
        case .spline:
            try object.requireKeys(Self.splineKeys)
            curve = .spline(start: try object.field("start"), control1: try object.field("control1"),
                            control2: try object.field("control2"), end: try object.field("end"))
        }
        guard curve.isValid(in: .planarFace) else { throw SketchError.invalid("Invalid sketch entity dimensions.") }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(id, forKey: "id"); try object.encode(curve.kind, forKey: "kind")
        try object.encode(construction, forKey: "construction")
        switch curve {
        case .point(let position):
            try object.encode(position, forKey: "position")
        case .line(let a, let b):
            try object.encode(a, forKey: "start"); try object.encode(b, forKey: "end")
        case .circle(let c, let r):
            try object.encode(c, forKey: "center"); try object.encode(r, forKey: "radius")
        case .arc(let c, let r, let angle, let sweep):
            try object.encode(c, forKey: "center"); try object.encode(r, forKey: "radius")
            try object.encode(Curve.positiveAngle(angle), forKey: "startAngle"); try object.encode(sweep, forKey: "sweep")
        case .spline(let a, let b, let c, let d):
            try object.encode(a, forKey: "start"); try object.encode(b, forKey: "control1")
            try object.encode(c, forKey: "control2"); try object.encode(d, forKey: "end")
        }
    }
}

public struct SketchRef: Hashable, Codable, Sendable {
    public enum Role: String, Codable, Sendable {
        case entity, start, end, center, origin, control1, control2, point
        var isEndpoint: Bool { self == .start || self == .end }
    }
    public let entityId: CADID?
    public let role: Role

    public init(_ entityId: CADID, _ role: Role) { self.entityId = entityId; self.role = role }
    private init() { entityId = nil; role = .origin }
    public static let origin = SketchRef()

    private static let allowedKeys: Set<String> = ["entityId", "role"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(Self.allowedKeys)
        role = try object.field("role")
        entityId = try object.optionalField("entityId")
        guard (role == .origin) == (entityId == nil) else { throw SketchError.invalid("Invalid sketch reference.") }
    }
}

public struct SketchConstraint: Identifiable, Equatable, Codable, Sendable {
    public static let linearDimensionRange = 0.001...200_000.0
    public static let axisDistanceRange = -200_000.0...200_000.0

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case coincident, horizontal, vertical, parallel, perpendicular, equalLength, equalRadius
        case distance, midpoint, length, radius, angle, fixPoint, concentric, tangent, tangentInside, tangentAtJoin
        case horizontalAlignment, verticalAlignment, horizontalDistance, verticalDistance, pointOnCurve, symmetricPoints, lockCurve

        public var title: String {
            switch self {
            case .equalLength: "Equal Length"
            case .equalRadius: "Equal Radius"
            case .fixPoint: "Fix Point"
            case .tangentInside: "Internal Tangent"
            case .tangentAtJoin: "Tangent at Join"
            case .horizontalAlignment: "Horizontal Alignment"
            case .verticalAlignment: "Vertical Alignment"
            case .horizontalDistance: "Horizontal Distance"
            case .verticalDistance: "Vertical Distance"
            case .pointOnCurve: "Point on Curve"
            case .symmetricPoints: "Symmetric"
            case .lockCurve: "Projected Curve"
            default: rawValue.capitalized
            }
        }
        public var hasScalar: Bool { [.distance, .length, .radius, .angle, .horizontalDistance, .verticalDistance].contains(self) }

        /// The sketch-axis component measured from the first point to the second.
        public var distanceAxis: Int? {
            switch self {
            case .horizontalDistance: 0
            case .verticalDistance: 1
            default: nil
            }
        }

        fileprivate var pairedAxisConstraint: Self? {
            switch self {
            case .horizontalDistance: .verticalAlignment
            case .verticalDistance: .horizontalAlignment
            case .horizontalAlignment: .verticalDistance
            case .verticalAlignment: .horizontalDistance
            default: nil
            }
        }

        fileprivate var swappedAxes: Self? {
            switch self {
            case .horizontal: .vertical
            case .vertical: .horizontal
            case .horizontalAlignment: .verticalAlignment
            case .verticalAlignment: .horizontalAlignment
            case .horizontalDistance: .verticalDistance
            case .verticalDistance: .horizontalDistance
            default: nil
            }
        }

        fileprivate func reversesDistance(to transformed: Self, x: Point2, y: Point2) -> Bool {
            guard let axis = distanceAxis, let transformedAxis = transformed.distanceAxis else { return false }
            return (axis == 0 ? x : y)[transformedAxis] < 0
        }

        var referenceCount: Int {
            switch self {
            case .horizontal, .vertical, .length, .radius, .fixPoint, .lockCurve: 1
            case .symmetricPoints: 3
            default: 2
            }
        }
    }
    public enum Value: Equatable, Sendable { case scalar(Double), point(Point2) }

    public let id: CADID
    public var kind: Kind
    public var refs: [SketchRef]
    public var value: Value?
    public init(_ kind: Kind, _ refs: [SketchRef], _ value: Value? = nil, id: CADID = CADID()) {
        self.id = id; self.kind = kind; self.refs = refs; self.value = value
    }

    static func supportsTangentJoin(_ first: Curve.Kind, _ second: Curve.Kind) -> Bool {
        [.line, .arc, .spline].contains(first) && [.line, .arc, .spline].contains(second)
    }

    static func validSymmetricPointReferences(_ refs: [SketchRef]) -> Bool {
        guard refs.count == 3, refs[0] != refs[1], refs[2].role == .entity, let axis = refs[2].entityId else { return false }
        return refs.prefix(2).allSatisfy { ref in
            if ref.role == .origin { return ref == .origin }
            return ref.role != .entity && ref.entityId != nil && ref.entityId != axis
        }
    }

    private static let baseKeys: Set<String> = ["id", "kind", "refs"]
    private static let valuedKeys: Set<String> = ["id", "kind", "refs", "value"]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        id = try object.field("id"); kind = try object.field("kind"); refs = try object.field("refs")
        if kind.hasScalar {
            value = .scalar(try object.field("value"))
            try object.requireKeys(Self.valuedKeys)
        } else if kind == .fixPoint {
            value = .point(try object.field("value"))
            try object.requireKeys(Self.valuedKeys)
        } else {
            try object.requireKeys(Self.baseKeys)
        }
        if kind == .lockCurve, refs.count != 1 || refs[0].role != .entity {
            throw SketchError.invalid("A projected curve constraint requires one entity reference.")
        }
        if kind == .tangentAtJoin,
           refs.count != 2 || !refs.allSatisfy({ $0.role.isEndpoint }) || refs[0].entityId == refs[1].entityId {
            throw SketchError.invalid("Tangent at Join requires endpoints on two different curves.")
        }
        if kind == .pointOnCurve,
           refs.count != 2 || refs[0].role == .entity || refs[1].role != .entity || refs[0].entityId == refs[1].entityId {
            throw SketchError.invalid("Point on Curve requires a point and a different curve.")
        }
        if kind == .symmetricPoints, !Self.validSymmetricPointReferences(refs) {
            throw SketchError.invalid("Symmetric requires two distinct points and a separate line as the axis.")
        }
        if kind.distanceAxis != nil {
            guard refs.count == 2, refs[0] != refs[1], refs.allSatisfy({ $0.role != .entity }) else {
                throw SketchError.invalid("\(kind.title) requires two distinct sketch points.")
            }
            guard case .scalar(let amount)? = value, Self.axisDistanceRange.contains(amount) else {
                throw SketchError.invalid("Enter a signed sketch distance from −200,000 to 200,000 mm.")
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(id, forKey: "id"); try object.encode(kind, forKey: "kind"); try object.encode(refs, forKey: "refs")
        switch value {
        case .scalar(let value): try object.encode(value, forKey: "value")
        case .point(let point): try object.encode(point, forKey: "value")
        case nil: break
        }
    }
}

public enum SketchSnap: Equatable, Sendable {
    case point(SketchRef), midpoint(CADID)

    public func position(in draft: SketchDraft) -> Point2? {
        switch self {
        case .point(let reference): draft.point(reference)
        case .midpoint(let id): draft.entities.first { $0.id == id }?.curve.lineMidpoint
        }
    }

    public func constraint(for placedPoint: SketchRef) -> SketchConstraint {
        switch self {
        case .point(let reference): SketchConstraint(.coincident, [placedPoint, reference])
        case .midpoint(let id): SketchConstraint(.midpoint, [placedPoint, SketchRef(id, .entity)])
        }
    }
}

public struct SketchDeletion: Equatable, Sendable {
    public let entityIDs: Set<CADID>, constraintIDs: Set<CADID>
    public let outlineIDs: Set<CADID>, patternIDs: Set<CADID>, mirrorIDs: Set<CADID>
}

public struct SketchDraft: Equatable, Sendable {
    public var entities: [SketchEntity]
    public var constraints: [SketchConstraint]
    public var coordinateSpace: SketchCoordinateSpace
    public var outlineOffsets: [SketchOutlineLink]
    public var rectangularPatterns: [SketchRectangularPattern]
    public var circularPatterns: [SketchCircularPattern]
    public var mirrorLinks: [SketchMirrorLink]

    public init(entities: [SketchEntity] = [], constraints: [SketchConstraint] = [], coordinateSpace: SketchCoordinateSpace = .datum,
                outlineOffsets: [SketchOutlineLink] = [], rectangularPatterns: [SketchRectangularPattern] = [],
                circularPatterns: [SketchCircularPattern] = [], mirrorLinks: [SketchMirrorLink] = []) {
        self.entities = entities; self.constraints = constraints; self.coordinateSpace = coordinateSpace
        self.outlineOffsets = outlineOffsets; self.rectangularPatterns = rectangularPatterns
        self.circularPatterns = circularPatterns; self.mirrorLinks = mirrorLinks
    }

    public func point(_ ref: SketchRef) -> Point2? {
        ref.role == .origin ? .zero : entities.first { $0.id == ref.entityId }?.curve.point(ref.role)
    }

    @discardableResult public mutating func addPoint(_ position: Point2, id: CADID = CADID()) throws -> CADID {
        guard coordinateSpace.contains(position) else {
            throw SketchError.invalid("Choose a point within the sketch coordinate limits.")
        }
        guard !entities.contains(where: { $0.id == id }) else { throw SketchError.invalid("The sketch point ID is already used.") }
        entities.append(SketchEntity(.point(position), id: id))
        return id
    }

    /// Returns the solved point governed by Fix Point, including a whole line's midpoint.
    public func fixPointLocation(_ ref: SketchRef) -> Point2? {
        ref.role == .origin ? .zero : entities.first { $0.id == ref.entityId }?.curve.fixPointLocation(ref.role)
    }

    static func closedLoopCoincidences(_ ids: [CADID]) -> [SketchConstraint] {
        guard ids.count > 1 else { return [] }
        return ids.indices.map { i in
            SketchConstraint(.coincident, [SketchRef(ids[i], .end), SketchRef(ids[(i + 1) % ids.count], .start)])
        }
    }

    public struct ConstraintChoice: Sendable {
        public let kind: SketchConstraint.Kind
        public let references: [SketchRef]
        public let currentValue: SketchConstraint.Value?
    }

    public func constraintChoices(for selection: [SketchRef]) -> [ConstraintChoice] {
        guard (1...3).contains(selection.count), Set(selection).count == selection.count else { return [] }
        let linked = linkedGeneratedEntities
        guard !selection.contains(where: { $0.entityId.map(linked.contains) == true }) else { return [] }
        let curves = selection.map { ref in entities.first { $0.id == ref.entityId }?.curve }
        let points = zip(selection, curves).map { ref, curve in ref == .origin ? .zero : curve?.point(ref.role) }
        let lines: [Point2?] = zip(selection, curves).map { ref, curve in
            guard ref.role == .entity, case .line(let a, let b) = curve else { return nil }
            return b - a
        }
        let radii = zip(selection, curves).map { ref, curve in ref.role == .entity ? curve?.radius : nil }
        let locked = Set(constraints.compactMap { $0.kind == .lockCurve ? $0.refs.first?.entityId : nil })
        let centers: [SketchRef?] = zip(selection, curves).map { ref, curve in
            if ref == .origin { return ref }
            guard ref.role == .entity || ref.role == .center, curve?.radius != nil, let id = ref.entityId else { return nil }
            return SketchRef(id, .center)
        }
        // A concentricity reference can store a circular entity or its center.
        // Normalize both forms when comparing it with an existing relation.
        func centerRef(_ ref: SketchRef) -> SketchRef { ref.entityId.map { SketchRef($0, .center) } ?? .origin }
        func duplicate(_ kind: SketchConstraint.Kind, _ refs: [SketchRef]) -> Bool {
            constraints.contains { existing in
                guard existing.kind == kind || existing.kind == kind.pairedAxisConstraint else { return false }
                let prior = kind == .concentric ? existing.refs.map(centerRef) : existing.refs
                return kind == .midpoint ? prior == refs : Set(prior) == Set(refs)
            }
        }
        return SketchConstraint.Kind.allCases.compactMap { kind in
            guard kind.referenceCount == selection.count else { return nil }
            var refs = selection, value: SketchConstraint.Value?
            switch kind {
            case .horizontal, .vertical, .length:
                guard let direction = lines[0] else { return nil }
                if kind == .length { value = .scalar(simd_length(direction)) }
            case .parallel, .perpendicular, .equalLength, .angle:
                guard let a = lines[0], let b = lines[1] else { return nil }
                if kind == .angle { value = .scalar(Curve.positiveAngle(atan2(b.y, b.x) - atan2(a.y, a.x))) }
            case .coincident, .distance:
                guard let a = points[0], let b = points[1] else { return nil }
                if kind == .coincident, let entity = refs[0].entityId, entity == refs[1].entityId { return nil }
                if kind == .distance { value = .scalar(simd_distance(a, b)) }
            case .horizontalAlignment, .verticalAlignment:
                guard points[0] != nil, points[1] != nil else { return nil }
            case .horizontalDistance, .verticalDistance:
                guard let a = points[0], let b = points[1], let axis = kind.distanceAxis else { return nil }
                value = .scalar(b[axis] - a[axis])
            case .midpoint:
                guard (points[0] != nil && lines[1] != nil) || (points[1] != nil && lines[0] != nil) else { return nil }
                if lines[0] != nil { refs.reverse() }
                guard refs[0].entityId != refs[1].entityId else { return nil }
            case .pointOnCurve:
                let curveIndex = refs[0].role == .entity ? 0 : 1
                guard points[1 - curveIndex] != nil, refs[curveIndex].role == .entity,
                      let curve = curves[curveIndex], curve.isProfileEdge, curve.kind != .spline,
                      refs[0].entityId != refs[1].entityId else { return nil }
                if curveIndex == 0 { refs.reverse() }
            case .symmetricPoints:
                guard let axis = lines.firstIndex(where: { $0 != nil }), curves[axis]?.isValid(in: coordinateSpace) == true,
                      refs.indices.allSatisfy({ $0 == axis || points[$0] != nil }) else { return nil }
                let axisRef = refs.remove(at: axis)
                refs.append(axisRef)
                guard SketchConstraint.validSymmetricPointReferences(refs) else { return nil }
            case .fixPoint:
                guard refs[0] != .origin, refs[0].entityId.map(locked.contains) != true,
                      let position = curves[0]?.fixPointLocation(refs[0].role) else { return nil }
                value = .point(position)
            case .radius:
                guard refs[0].entityId.map(locked.contains) != true, let radius = radii[0] else { return nil }
                value = .scalar(radius)
            case .equalRadius: guard radii[0] != nil, radii[1] != nil else { return nil }
            case .concentric:
                guard let a = centers[0], let b = centers[1], a != b else { return nil }
                refs = [a, b]
            case .tangent:
                guard radii[0] != nil && (radii[1] != nil || lines[1] != nil)
                   || radii[1] != nil && lines[0] != nil else { return nil }
            case .tangentInside: guard radii[0] != nil, radii[1] != nil else { return nil }
            case .tangentAtJoin:
                guard let first = curves[0], let second = curves[1], refs[0].entityId != refs[1].entityId,
                      SketchConstraint.supportsTangentJoin(first.kind, second.kind) else { return nil }
                // When exactly one shared endpoint is possible, users can select the two curves directly.
                let candidates = refs.map { ref -> [SketchRef] in
                    guard ref.role == .entity, let id = ref.entityId else { return [ref] }
                    return [SketchRef(id, .start), SketchRef(id, .end)]
                }
                let joins = candidates[0].flatMap { a in candidates[1].compactMap { b -> [SketchRef]? in
                    guard first.tangentAwayFromEndpoint(a.role) != nil, second.tangentAwayFromEndpoint(b.role) != nil,
                          duplicate(.coincident, [a, b]) else { return nil }
                    return [a, b]
                } }
                guard joins.count == 1 else { return nil }
                refs = joins[0]
            case .lockCurve: return nil
            }
            guard !duplicate(kind, refs) else { return nil }
            return ConstraintChoice(kind: kind, references: refs, currentValue: value)
        }
    }

    public var dimensionedRectangleDiagonal: (SketchRef, SketchRef)? {
        let lengths = Set(constraints.filter { $0.kind == .length }.compactMap { $0.refs.first?.entityId })
        let lines = entities.compactMap { entity -> (CADID, Point2, Point2)? in
            guard !entity.construction, case .line(let a, let b) = entity.curve else { return nil }
            return (entity.id, a, b)
        }
        func near(_ a: Point2, _ b: Point2) -> Bool { simd_distance(a, b) <= SketchSolver.linearTolerance }
        func segment(_ a: Point2, _ b: Point2, excluding: Set<CADID>) -> CADID? {
            lines.first {
                !excluding.contains($0.0) && ((near($0.1, a) && near($0.2, b)) || (near($0.1, b) && near($0.2, a)))
            }?.0
        }
        for (horizontal, corner, adjacent) in lines where lengths.contains(horizontal) && abs(corner.y - adjacent.y) <= SketchSolver.linearTolerance {
            for (vertical, a, b) in lines where lengths.contains(vertical) && vertical != horizontal && abs(a.x - b.x) <= SketchSolver.linearTolerance {
                let endsAtAdjacent = near(b, adjacent)
                guard endsAtAdjacent || near(a, adjacent) else { continue }
                let opposite = endsAtAdjacent ? a : b, fourth = Point2(corner.x, opposite.y)
                let chosen: Set<CADID> = [horizontal, vertical]
                guard let third = segment(opposite, fourth, excluding: chosen),
                      segment(fourth, corner, excluding: chosen.union([third])) != nil else { continue }
                return (SketchRef(horizontal, .start), SketchRef(vertical, endsAtAdjacent ? .start : .end))
            }
        }
        return nil
    }

    /// Finds every curve, linked operation, and constraint affected by deleting the requested entities.
    public func deletion(for ids: Set<CADID>) -> SketchDeletion {
        let existing = Set(entities.lazy.map(\.id))
        var removed = ids.intersection(existing)
        guard !removed.isEmpty else {
            return SketchDeletion(entityIDs: [], constraintIDs: [], outlineIDs: [], patternIDs: [], mirrorIDs: [])
        }
        var outlines: Set<CADID> = [], patterns: Set<CADID> = [], mirrors: Set<CADID> = []
        func cascade<S: Sequence, O: Sequence>(_ id: CADID, sources: S, outputs: O, axis: CADID? = nil, into set: inout Set<CADID>)
            where S.Element == CADID, O.Element == CADID {
            guard (axis.map(removed.contains) ?? false) || !removed.isDisjoint(with: sources)
                || !removed.isDisjoint(with: outputs) else { return }
            set.insert(id)
            removed.formUnion(outputs.lazy.filter(existing.contains))
        }
        // The validated order places every generated source before the links that use it.
        for link in outlineOffsets { cascade(link.id, sources: link.sourceIDs, outputs: link.outputIDs, into: &outlines) }
        for link in sketchPatterns { cascade(link.id, sources: link.sourceIDs, outputs: link.outputIDs, into: &patterns) }
        for link in mirrorLinks { cascade(link.id, sources: link.sourceIDs, outputs: link.outputIDs, axis: link.axisID, into: &mirrors) }
        let incident = constraints.lazy.filter { $0.refs.contains { $0.entityId.map(removed.contains) ?? false } }.map(\.id)
        return SketchDeletion(entityIDs: removed, constraintIDs: Set(incident), outlineIDs: outlines,
                              patternIDs: patterns, mirrorIDs: mirrors)
    }

    @discardableResult
    public mutating func delete(_ ids: Set<CADID>) -> SketchDeletion {
        let plan = deletion(for: ids)
        guard !plan.entityIDs.isEmpty else { return plan }
        entities.removeAll { plan.entityIDs.contains($0.id) }
        constraints.removeAll { plan.constraintIDs.contains($0.id) }
        outlineOffsets.removeAll { plan.outlineIDs.contains($0.id) }
        rectangularPatterns.removeAll { plan.patternIDs.contains($0.id) }
        circularPatterns.removeAll { plan.patternIDs.contains($0.id) }
        mirrorLinks.removeAll { plan.mirrorIDs.contains($0.id) }
        return plan
    }

    public mutating func delete(_ entity: CADID) { delete([entity]) }

    /// Creates independent line entities. Coincidence and alignment remain editable constraints.
    @discardableResult
    public mutating func rectangle(_ a: Point2, _ b: Point2, dimensioned: Bool = false,
                                   snapA: SketchRef? = nil, snapB: SketchRef? = nil) throws -> [CADID] {
        try rectangle(a, b, dimensioned: dimensioned, attachingFirst: snapA.map(SketchSnap.point),
                      attachingOpposite: snapB.map(SketchSnap.point))
    }

    @discardableResult
    public mutating func rectangle(_ a: Point2, _ b: Point2, dimensioned: Bool = false,
                                   attachingFirst: SketchSnap?, attachingOpposite: SketchSnap?) throws -> [CADID] {
        let low = simd_min(a, b), high = simd_max(a, b)
        let corners = [low, Point2(high.x, low.y), high, Point2(low.x, high.y)]
        let lines = corners.indices.map { SketchEntity(.line(corners[$0], corners[($0 + 1) % 4])) }
        guard lines.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Enter two distinct rectangle corners within the sketch coordinate range.")
        }
        let ids = lines.map(\.id)
        entities += lines
        for (index, id) in ids.enumerated() {
            constraints.append(SketchConstraint(.coincident, [SketchRef(id, .end), SketchRef(ids[(index + 1) % 4], .start)]))
            constraints.append(SketchConstraint(index % 2 == 0 ? .horizontal : .vertical, [SketchRef(id, .entity)]))
        }
        for (position, snap) in [(a, attachingFirst), (b, attachingOpposite)] {
            if let snap, let index = corners.firstIndex(of: position) {
                constraints.append(snap.constraint(for: SketchRef(ids[index], .start)))
            }
        }
        if dimensioned {
            constraints += [
                SketchConstraint(.fixPoint, [SketchRef(ids[0], .start)], .point(low)),
                SketchConstraint(.length, [SketchRef(ids[0], .entity)], .scalar(high.x - low.x)),
                SketchConstraint(.length, [SketchRef(ids[1], .entity)], .scalar(high.y - low.y))
            ]
        }
        return ids
    }

    public enum RectanglePlacement: String, CaseIterable, Sendable {
        case lowerLeft = "Lower left", center = "Center"
        fileprivate func bounds(at anchor: Point2, size: Point2) -> (lower: Point2, upper: Point2) {
            self == .lowerLeft ? (anchor, anchor + size) : (anchor - size / 2, anchor + size / 2)
        }
    }

    public struct RectangleDimensions: Equatable, Sendable {
        public let anchor: CADID, width: CADID, height: CADID, edgeIDs: [CADID]
        public let angle: CADID?
    }

    /// Adds a dimensioned box whose specified placement point remains fixed during resizing.
    @discardableResult
    public mutating func positionedRectangle(anchor: Point2, placement: RectanglePlacement,
                                              width: Double, height: Double, angle: Double? = nil) throws -> RectangleDimensions {
        if let angle {
            return try angledRectangle(anchor: anchor, placement: placement, width: width, height: height, angle: angle)
        }
        let range = SketchConstraint.linearDimensionRange
        guard range.contains(width), range.contains(height) else {
            throw SketchError.invalid("Enter an overall width and height from 0.001 to 200,000 mm.")
        }
        let (lower, upper) = placement.bounds(at: anchor, size: Point2(width, height))
        let edges = try rectangle(lower, upper), opposite = SketchRef(edges[2], .start)
        let position = appendRectangleAnchor(at: anchor, placement: placement,
                                             lower: (lower, SketchRef(edges[0], .start)),
                                             upper: (upper, opposite, opposite))
        let drivingWidth = SketchConstraint(.length, [SketchRef(edges[0], .entity)], .scalar(width))
        let drivingHeight = SketchConstraint(.length, [SketchRef(edges[1], .entity)], .scalar(height))
        constraints += [drivingWidth, drivingHeight]
        return RectangleDimensions(anchor: position, width: drivingWidth.id, height: drivingHeight.id, edgeIDs: edges, angle: nil)
    }

    func angledRectangleCurves(anchor: Point2, placement: RectanglePlacement, width: Double, height: Double, angle: Double,
                               baseline: Double, guideAlongWidth: Bool, clockwise: Bool) throws -> [Curve] {
        guard angle > 0, angle < 2 * .pi else {
            throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.")
        }
        let range = SketchConstraint.linearDimensionRange
        guard range.contains(width), range.contains(height) else {
            throw SketchError.invalid("Enter an overall width and height from 0.001 to 200,000 mm.")
        }
        let rotation = SketchRotation(angle: baseline + angle, pivot: .zero)
        let along = width * rotation.x, across = (clockwise ? -height : height) * rotation.y
        let half = (along + across) / 2
        let first = placement == .lowerLeft ? anchor : anchor - half
        let center = placement == .center ? anchor : anchor + half
        let opposite = center + half
        let corners = [first, first + along, opposite, first + across]
        let profile: [Curve] = corners.indices.map { .line(corners[$0], corners[($0 + 1) % 4]) }
        let reference = SketchRotation(angle: baseline, pivot: .zero)
        let leg = ((guideAlongWidth ? width : height) / 2) * reference.x
        let curves = profile + [.line(center - leg, center + leg), .line(first, opposite), .point(center)]
        guard curves.allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Place the entire rectangle and its angle guide within the sketch coordinate range.")
        }
        return curves
    }

    private mutating func angledRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                          height: Double, angle: Double) throws -> RectangleDimensions {
        let curves = try angledRectangleCurves(anchor: anchor, placement: placement, width: width, height: height, angle: angle,
                                              baseline: 0, guideAlongWidth: width <= height, clockwise: false)
        let edges = curves.prefix(4).map { SketchEntity($0) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && edges.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else { throw SketchError.invalid("A rectangle edge would coincide with an existing profile curve.") }
        // A shared center keeps the horizontal reference inside the rectangle's
        // bounds. Its length follows an edge, avoiding a second width control.
        let guide = SketchEntity(curves[4], construction: true)
        let diagonal = SketchEntity(curves[5], construction: true)
        let point = SketchEntity(curves[6], construction: true)
        let first = SketchRef(edges[0].id, .start), center = point.wholeReference
        let fixed = SketchConstraint(.fixPoint, [placement == .center ? center : first], .point(anchor))
        let sides = edges.map(\.wholeReference)
        let span = SketchConstraint(.length, [sides[0]], .scalar(width))
        let rise = SketchConstraint(.length, [sides[1]], .scalar(height))
        let bearing = SketchConstraint(.angle, [guide.wholeReference, sides[0]], .scalar(angle))
        let ids = edges.map(\.id)
        entities += edges + [guide, diagonal, point]
        constraints += Self.closedLoopCoincidences(ids)
        constraints += [
            fixed, span, rise, bearing,
            SketchConstraint(.parallel, [sides[0], sides[2]]),
            SketchConstraint(.parallel, [sides[1], sides[3]]),
            SketchConstraint(.perpendicular, [sides[0], sides[1]]),
            SketchConstraint(.horizontal, [guide.wholeReference]),
            SketchConstraint(.equalLength, [guide.wholeReference, sides[width <= height ? 0 : 1]]),
            SketchConstraint(.coincident, [first, SketchRef(diagonal.id, .start)]),
            SketchConstraint(.coincident, [SketchRef(ids[2], .start), SketchRef(diagonal.id, .end)]),
            SketchConstraint(.midpoint, [center, diagonal.wholeReference]),
            SketchConstraint(.midpoint, [center, guide.wholeReference])
        ]
        return RectangleDimensions(anchor: fixed.id, width: span.id, height: rise.id, edgeIDs: ids, angle: bearing.id)
    }

    private mutating func appendRectangleAnchor(at anchor: Point2, placement: RectanglePlacement,
                                                lower: (position: Point2, corner: SketchRef),
                                                upper: (position: Point2, x: SketchRef, y: SketchRef)) -> CADID {
        var reference = lower.corner
        if placement == .center {
            let diagonal = SketchEntity(.line(lower.position, upper.position), construction: true)
            reference = SketchRef(diagonal.id, .entity)
            let diagonalEnd = SketchRef(diagonal.id, .end)
            entities.append(diagonal)
            constraints += [
                SketchConstraint(.coincident, [SketchRef(diagonal.id, .start), lower.corner]),
                SketchConstraint(.verticalAlignment, [diagonalEnd, upper.x]),
                SketchConstraint(.horizontalAlignment, [diagonalEnd, upper.y])
            ]
        }
        let fixed = SketchConstraint(.fixPoint, [reference], .point(anchor))
        constraints.append(fixed)
        return fixed.id
    }

    @discardableResult
    public mutating func positionedCircle(center: Point2, radius: Double) throws -> CADID {
        let circle = SketchEntity(.circle(center: center, radius: radius))
        guard circle.curve.isValid(in: coordinateSpace) else { throw SketchError.invalid("Enter a valid circle center and diameter.") }
        entities.append(circle)
        constraints += [
            SketchConstraint(.fixPoint, [SketchRef(circle.id, .center)], .point(center)),
            SketchConstraint(.radius, [SketchRef(circle.id, .entity)], .scalar(radius))
        ]
        return circle.id
    }

    public struct RoundedRectangleDimensions: Equatable, Sendable {
        public let anchor: CADID, width: CADID, height: CADID, radius: CADID, edgeIDs: [CADID]
        public let angle: CADID?
    }

    /// Adds an analytic rounded boundary with independent overall dimensions and a common corner radius.
    @discardableResult
    public mutating func positionedRoundedRectangle(lowerLeft: Point2, width: Double, height: Double,
                                                    radius: Double) throws -> RoundedRectangleDimensions {
        try positionedRoundedRectangle(anchor: lowerLeft, placement: .lowerLeft, width: width, height: height, radius: radius)
    }

    @discardableResult
    public mutating func positionedRoundedRectangle(anchor: Point2, placement: RectanglePlacement,
                                                    width: Double, height: Double, radius: Double,
                                                    angle: Double? = nil) throws -> RoundedRectangleDimensions {
        if let angle {
            return try angledRoundedRectangle(anchor: anchor, placement: placement, width: width, height: height,
                                              radius: radius, angle: angle)
        }
        guard SketchConstraint.linearDimensionRange.contains(width), SketchConstraint.linearDimensionRange.contains(height),
              Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Enter an overall width and height from 0.001 to 200,000 mm and a radius from 0.001 to 100,000 mm.")
        }
        guard width > 2 * radius, height > 2 * radius else {
            throw SketchError.invalid("Leave at least 0.001 mm of straight edge between adjacent rounded corners.")
        }
        let (lowerLeft, upperRight) = placement.bounds(at: anchor, size: Point2(width, height))
        guard coordinateSpace.contains(lowerLeft), coordinateSpace.contains(upperRight) else {
            throw SketchError.invalid("Place the entire rounded rectangle within the sketch coordinate range.")
        }

        let widthGuide = SketchEntity(.line(lowerLeft, Point2(upperRight.x, lowerLeft.y)), construction: true)
        let heightGuide = SketchEntity(.line(lowerLeft, Point2(lowerLeft.x, upperRight.y)), construction: true)
        let centers = [
            Point2(upperRight.x - radius, lowerLeft.y + radius), upperRight - Point2(repeating: radius),
            Point2(lowerLeft.x + radius, upperRight.y - radius), lowerLeft + Point2(repeating: radius)
        ]
        let quarterTurn = Double.pi / 2
        let corners = centers.enumerated().map { index, center in
            SketchEntity(.arc(center: center, radius: radius,
                              startAngle: Curve.positiveAngle(Double(index - 1) * quarterTurn), sweep: quarterTurn))
        }
        let radial = [Point2(0, -radius), Point2(radius, 0), Point2(0, radius), Point2(-radius, 0)]
        let sides = centers.indices.map { i in
            SketchEntity(.line(centers[(i + 3) % 4] + radial[i], centers[i] + radial[i]))
        }
        let profile = zip(sides, corners).flatMap { [$0.0, $0.1] }
        guard sides.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Leave at least 0.001 mm of straight edge between adjacent rounded corners.")
        }
        guard (corners + [widthGuide, heightGuide]).allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The rounded rectangle dimensions are too small for its sketch coordinates.")
        }
        guard !entities.contains(where: { existing in
            !existing.construction && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else {
            throw SketchError.invalid("A rounded rectangle edge would coincide with an existing profile curve.")
        }

        let origin = SketchRef(widthGuide.id, .start), right = SketchRef(widthGuide.id, .end), top = SketchRef(heightGuide.id, .end)
        let widthLine = SketchRef(widthGuide.id, .entity), heightLine = SketchRef(heightGuide.id, .entity)
        let firstArc = SketchRef(corners[0].id, .entity)
        let drivingWidth = SketchConstraint(.length, [widthLine], .scalar(width))
        let drivingHeight = SketchConstraint(.length, [heightLine], .scalar(height))
        let drivingRadius = SketchConstraint(.radius, [firstArc], .scalar(radius))
        var additions = [
            drivingWidth, drivingHeight, drivingRadius,
            SketchConstraint(.horizontal, [widthLine]), SketchConstraint(.vertical, [heightLine]),
            SketchConstraint(.coincident, [origin, SketchRef(heightGuide.id, .start)])
        ]
        let supportingPoints = [origin, right, top, origin]
        for i in sides.indices {
            let start = SketchRef(sides[i].id, .start), end = SketchRef(sides[i].id, .end)
            let prevJoin = [SketchRef(corners[(i + 3) % 4].id, .end), start]
            let nextJoin = [end, SketchRef(corners[i].id, .start)]
            let alignment: SketchConstraint.Kind = i.isMultiple(of: 2) ? .horizontalAlignment : .verticalAlignment
            additions += [
                SketchConstraint(alignment, [start, supportingPoints[i]]),
                SketchConstraint(alignment, [end, supportingPoints[i]]),
                SketchConstraint(.coincident, prevJoin), SketchConstraint(.tangentAtJoin, prevJoin),
                SketchConstraint(.coincident, nextJoin), SketchConstraint(.tangentAtJoin, nextJoin)
            ]
            if i > 0 { additions.append(SketchConstraint(.equalRadius, [firstArc, SketchRef(corners[i].id, .entity)])) }
        }
        entities += profile + [widthGuide, heightGuide]
        let position = appendRectangleAnchor(at: anchor, placement: placement, lower: (lowerLeft, origin),
                                             upper: (upperRight, right, top))
        constraints += additions
        return RoundedRectangleDimensions(anchor: position, width: drivingWidth.id, height: drivingHeight.id,
                                          radius: drivingRadius.id, edgeIDs: profile.map(\.id), angle: nil)
    }

    /// The four construction sides meet at the virtual corners, independent of
    /// the common radius. Trim each side symmetrically and turn into the next.
    func roundedRectangleProfile(frame: [Curve], width: Double, height: Double, radius: Double,
                                 bearing: Double, clockwise: Bool) throws -> [Curve] {
        guard Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Enter a corner radius from 0.001 to 100,000 mm.")
        }
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard min(width, height) >= 2 * radius + minimum else {
            throw SketchError.invalid("Leave at least 0.001 mm of straight edge between adjacent rounded corners.")
        }
        let rotation = SketchRotation(angle: bearing, pivot: .zero)
        let up = clockwise ? -rotation.y : rotation.y
        let directions = [rotation.x, up, -rotation.x, -up]
        let turn = (clockwise ? -1.0 : 1.0) * .pi / 2
        var curves: [Curve] = []
        for i in 0..<4 {
            guard case .line(let a, let b) = frame[i] else { throw SketchError.invalid("Missing rectangle guide.") }
            let half = max(minimum, (i.isMultiple(of: 2) ? width : height) - 2 * radius) / 2
            let middle = (a + b) / 2, span = half * directions[i]
            let center = middle + span + radius * directions[(i + 1) % 4]
            let start = Curve.positiveAngle(bearing + Double(i - 1) * turn)
            curves.append(.line(middle - span, middle + span))
            curves.append(.arc(center: center, radius: radius, startAngle: start, sweep: turn))
        }
        guard curves.allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The rounded edges are too small for their sketch coordinates.")
        }
        return curves
    }

    private mutating func angledRoundedRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                                 height: Double, radius: Double, angle: Double) throws -> RoundedRectangleDimensions {
        var frame = SketchDraft(coordinateSpace: coordinateSpace)
        let box = try frame.angledRectangle(anchor: anchor, placement: placement, width: width, height: height, angle: angle)
        for i in frame.entities.indices { frame.entities[i].construction = true }
        let curves = try roundedRectangleProfile(frame: frame.entities.map(\.curve), width: width, height: height,
                                                 radius: radius, bearing: angle, clockwise: false)
        let profile = curves.map { SketchEntity($0) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && curves.contains { $0.coincidesWithWholeCurve(existing.curve) }
        }) else { throw SketchError.invalid("A rounded rectangle edge would coincide with an existing profile curve.") }
        let ids = profile.map(\.id), first = profile[1].wholeReference
        let drivingRadius = SketchConstraint(.radius, [first], .scalar(radius))
        let joins = Self.closedLoopCoincidences(ids)
        var links = joins + joins.map { SketchConstraint(.tangentAtJoin, $0.refs) }
        for i in box.edgeIDs.indices {
            let guide = SketchRef(box.edgeIDs[i], .entity)
            links.append(SketchConstraint(.parallel, [profile[2 * i].wholeReference, guide]))
            links.append(SketchConstraint(.pointOnCurve, [SketchRef(ids[2 * i], .start), guide]))
            if i > 0 { links.append(SketchConstraint(.equalRadius, [first, profile[2 * i + 1].wholeReference])) }
        }
        entities += profile + frame.entities
        constraints += frame.constraints + [drivingRadius] + links
        return RoundedRectangleDimensions(anchor: box.anchor, width: box.width, height: box.height,
                                          radius: drivingRadius.id, edgeIDs: ids, angle: box.angle)
    }

    func relievedRectangleCurves(anchor: Point2, placement: RectanglePlacement, width: Double, height: Double,
                                  radius: Double, bearing: Double, clockwise: Bool, tBoneAxis: SlotAxis?) throws -> [Curve] {
        guard SketchConstraint.linearDimensionRange.contains(width), SketchConstraint.linearDimensionRange.contains(height),
              Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Use nominal dimensions from 0.001 to 200,000 mm and a cutter radius from 0.001 to 100,000 mm.")
        }
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        let trimX: Double, trimY: Double
        if let axis = tBoneAxis {
            guard (axis == .horizontal ? width : height) >= 2 * radius else {
                throw SketchError.invalid("The cutter diameter must fit between the opposite walls of the T-bone pocket.")
            }
            trimX = axis == .horizontal ? 0 : 2 * radius
            trimY = axis == .vertical ? 0 : 2 * radius
        } else {
            trimX = sqrt(2.0) * radius
            trimY = trimX
        }
        guard width >= 2 * trimX + minimum, height >= 2 * trimY + minimum else {
            throw SketchError.invalid("Leave at least 0.001 mm of straight edge between adjacent corner reliefs.")
        }
        let frame = SketchRotation(angle: bearing, pivot: .zero)
        let x = frame.x, y = clockwise ? -frame.y : frame.y
        let directions = [x, y, -x, -y]
        let diagonal = width * x + height * y
        let origin = placement == .center ? anchor - diagonal / 2 : anchor
        let corners = [origin, origin + width * x, origin + diagonal, origin + height * y]
        var profile: [Curve] = [], guides: [Curve] = []
        for i in 0..<4 {
            let next = (i + 1) % 4, u = directions[i], v = directions[next]
            let corner = corners[next], middle = (corners[i] + corner) / 2
            let trim = i.isMultiple(of: 2) ? trimX : trimY
            let span = max(minimum, (i.isMultiple(of: 2) ? width : height) - 2 * trim)
            let half = (span / 2) * u
            let center: Point2, radial: Point2
            if tBoneAxis != nil {
                // The chord follows a single wall. The sharp corner is one
                // end of the cutter diameter, on the untrimmed side.
                center = corner + radius * (trim == 0 ? v : -u)
                radial = trim == 0 ? -v : -u
            } else {
                // Equal construction legs place the corner halfway along
                // the outer semicircle of a diagonal relief.
                center = corner + (trim / 2) * (v - u)
                radial = -u - v
                guides += [.line(corner, corner - trim * u), .line(corner, corner + trim * v)]
            }
            let start = Curve.positiveAngle(atan2(radial.y, radial.x))
            profile.append(.line(middle - half, middle + half))
            profile.append(.arc(center: center, radius: radius, startAngle: start, sweep: clockwise ? -.pi : .pi))
        }
        if placement == .center { guides.append(.line(origin, corners[2])) }
        let curves = profile + guides
        guard curves.allSatisfy({ $0.isValid(in: coordinateSpace) }), profile.allSatisfy(arcExtremaFit) else {
            throw SketchError.invalid("Place the entire pocket, including the cutter reliefs, within the sketch coordinate range.")
        }
        return curves
    }

    // Each pair of equal construction legs locates a sharp nominal corner
    // on the relief arc without requiring any additional driving dimensions.
    static func dogboneLinks(_ profile: [CADID], _ legs: [CADID], vertical: Bool) -> [(SketchConstraint.Kind, [SketchRef])] {
        var links: [(SketchConstraint.Kind, [SketchRef])] = []
        let first = SketchRef(profile[1], .entity)
        for i in stride(from: 0, to: 8, by: 2) {
            let side = profile[i], arc = profile[i + 1], a = legs[i], b = legs[i + 1]
            let alongY = i.isMultiple(of: 4) == vertical
            let axis: SketchConstraint.Kind = alongY ? .vertical : .horizontal
            links += [
                (axis, [SketchRef(side, .entity)]),
                (axis, [SketchRef(a, .entity)]),
                (alongY ? .horizontal : .vertical, [SketchRef(b, .entity)]),
                (.coincident, [SketchRef(side, .end), SketchRef(arc, .start)]),
                (.coincident, [SketchRef(arc, .end), SketchRef(profile[(i + 2) % 8], .start)]),
                (.coincident, [SketchRef(arc, .start), SketchRef(a, .end)]),
                (.coincident, [SketchRef(arc, .end), SketchRef(b, .end)]),
                (.coincident, [SketchRef(b, .start), SketchRef(a, .start)]),
                (.equalLength, [SketchRef(a, .entity), SketchRef(b, .entity)]),
                (.pointOnCurve, [SketchRef(a, .start), SketchRef(arc, .entity)])
            ]
            if i > 0 { links.append((.equalRadius, [first, SketchRef(arc, .entity)])) }
        }
        return links
    }

    // Keep the diameter of every T-bone on the same pair of opposite walls.
    // A reflected or quarter-turned sketch can exchange the world axes.
    static func tBoneLinks(_ profile: [CADID], axis: SlotAxis, vertical: Bool) -> [(SketchConstraint.Kind, [SketchRef])] {
        var links: [(SketchConstraint.Kind, [SketchRef])] = []
        let align: SketchConstraint.Kind = (axis == .horizontal) == vertical ? .horizontalAlignment : .verticalAlignment
        for i in stride(from: 0, to: 8, by: 2) {
            let arc = profile[i + 1], center = SketchRef(arc, .center)
            links += [
                (i.isMultiple(of: 4) == vertical ? .vertical : .horizontal, [SketchRef(profile[i], .entity)]),
                (.coincident, [SketchRef(profile[i], .end), SketchRef(arc, .start)]),
                (.coincident, [SketchRef(arc, .end), SketchRef(profile[(i + 2) % 8], .start)]),
                (align, [center, SketchRef(arc, .start)]),
                (align, [center, SketchRef(arc, .end)])
            ]
            if i > 0 { links.append((.equalRadius, [SketchRef(profile[1], .entity), SketchRef(arc, .entity)])) }
        }
        return links
    }

    static func reliefCorners(_ profile: [CADID], _ guides: [CADID], tBoneAxis: SlotAxis?) -> [SketchRef] {
        // Lower left, lower right, upper right, upper left in the local frame.
        if let axis = tBoneAxis {
            return (axis == .horizontal ? [0, 1, 4, 5] : [7, 2, 3, 6]).map { SketchRef(profile[$0], .start) }
        }
        return [6, 0, 2, 4].map { SketchRef(guides[$0], .start) }
    }

    /// Nominal dimensions describe the sharp-cornered part that fits inside
    /// the pocket. Each semicircular cutter relief projects beyond those bounds.
    @discardableResult
    public mutating func positionedDogboneRectangle(anchor: Point2, placement: RectanglePlacement,
                                                    width: Double, height: Double, radius: Double) throws -> RoundedRectangleDimensions {
        try appendRelievedRectangle(anchor: anchor, placement: placement, width: width, height: height,
                                    radius: radius, tBoneAxis: nil)
    }

    /// Horizontal reliefs project left and right. Vertical reliefs project
    /// above and below the nominal rectangular opening.
    @discardableResult
    public mutating func positionedTBoneRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                                  height: Double, radius: Double, axis: SlotAxis) throws -> RoundedRectangleDimensions {
        try appendRelievedRectangle(anchor: anchor, placement: placement, width: width, height: height,
                                    radius: radius, tBoneAxis: axis)
    }

    private mutating func appendRelievedRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                                  height: Double, radius: Double, tBoneAxis: SlotAxis?) throws -> RoundedRectangleDimensions {
        let curves = try relievedRectangleCurves(anchor: anchor, placement: placement, width: width, height: height,
                                                 radius: radius, bearing: 0, clockwise: false, tBoneAxis: tBoneAxis)
        let profile = curves.prefix(8).map { SketchEntity($0) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else { throw SketchError.invalid("A pocket edge would coincide with an existing profile curve.") }
        let guides = curves.dropFirst(8).map { SketchEntity($0, construction: true) }
        let ids = profile.map(\.id), legs = guides.map(\.id)
        let corners = Self.reliefCorners(ids, legs, tBoneAxis: tBoneAxis)
        let origin = corners[0]
        var reference = origin
        if placement == .center, let diagonal = guides.last {
            reference = diagonal.wholeReference
            constraints += [
                SketchConstraint(.coincident, [origin, SketchRef(diagonal.id, .start)]),
                SketchConstraint(.coincident, [corners[2], SketchRef(diagonal.id, .end)])
            ]
        }
        let fixed = SketchConstraint(.fixPoint, [reference], .point(anchor))
        let span = SketchConstraint(.distance, [origin, corners[1]], .scalar(width))
        let rise = SketchConstraint(.distance, [origin, corners[3]], .scalar(height))
        let relief = SketchConstraint(.radius, [profile[1].wholeReference], .scalar(radius))
        entities += profile + guides
        constraints += [fixed, span, rise, relief]
        let links = tBoneAxis.map { Self.tBoneLinks(ids, axis: $0, vertical: false) } ?? Self.dogboneLinks(ids, legs, vertical: false)
        constraints += links.map { SketchConstraint($0.0, $0.1) }
        return RoundedRectangleDimensions(anchor: fixed.id, width: span.id, height: rise.id, radius: relief.id,
                                          edgeIDs: ids, angle: nil)
    }

    public enum PolygonOrientation: String, CaseIterable, Sendable {
        case flatBottom = "Flat bottom", vertexRight = "Vertex right"
    }

    public static let polygonSideRange = 3...16

    public struct PolygonDimensions: Equatable, Sendable {
        public let anchor: CADID, radius: CADID, edgeIDs: [CADID]
        public let angle: CADID?
    }

    /// Creates a regular boundary with an editable center and circumradius. Construction spokes keep the vertices on that radius.
    @discardableResult
    public mutating func positionedRegularPolygon(center: Point2, radius: Double, sides: Int,
                                                  orientation: PolygonOrientation) throws -> PolygonDimensions {
        try appendRegularPolygon(center: center, radius: radius, sides: sides, flatBottom: orientation == .flatBottom, angle: nil)
    }

    /// Bearing of the first vertex, in radians counterclockwise from local +X.
    @discardableResult
    public mutating func positionedRegularPolygon(center: Point2, radius: Double, sides: Int,
                                                  angle: Double) throws -> PolygonDimensions {
        try appendRegularPolygon(center: center, radius: radius, sides: sides, flatBottom: false, angle: angle)
    }

    func regularPolygonCurves(center: Point2, radius: Double, sides: Int, flatBottom: Bool = false, angle: Double?,
                              baseline: Double = 0, clockwise: Bool = false) throws -> [Curve] {
        guard Self.polygonSideRange.contains(sides) else { throw SketchError.invalid("Enter a polygon side count from 3 to 16.") }
        guard Curve.supportedRadiusRange.contains(radius), coordinateSpace.contains(center) else {
            throw SketchError.invalid("Enter a valid polygon center and radius.")
        }
        if let angle, !(angle > 0 && angle < 2 * .pi) {
            throw SketchError.invalid("Enter a first vertex angle greater than 0° and less than 360°.")
        }
        let increment = (clockwise ? -2 : 2) * Double.pi / Double(sides)
        let startAngle = flatBottom ? -(Double.pi + increment) / 2 : baseline + (angle ?? 0)
        let vertices = (0..<sides).map { i -> Point2 in
            let angle = startAngle + Double(i) * increment
            return center + radius * Point2(cos(angle), sin(angle))
        }
        var curves = vertices.indices.map { Curve.line(vertices[$0], vertices[($0 + 1) % sides]) }
        curves += vertices.map { Curve.line(center, $0) }
        if angle != nil {
            // The inradius is at least half the circumradius, so this full
            // length reference fits inside even a triangle at any bearing.
            let leg = (radius / 2) * SketchRotation(angle: baseline, pivot: .zero).x
            curves.append(.line(center - leg, center + leg))
        }
        guard curves.allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Keep the polygon inside the sketch coordinate range and each side at least 0.001 mm long.")
        }
        return curves
    }

    private mutating func appendRegularPolygon(center: Point2, radius: Double, sides: Int,
                                                flatBottom: Bool, angle: Double?) throws -> PolygonDimensions {
        let curves = try regularPolygonCurves(center: center, radius: radius, sides: sides, flatBottom: flatBottom, angle: angle)
        let edges = curves.prefix(sides).map { SketchEntity($0) }
        let spokes = curves.dropFirst(sides).map { SketchEntity($0, construction: true) }
        let edgeIDs = edges.map(\.id)
        let centerReference = SketchRef(spokes[0].id, .start), firstSpoke = SketchRef(spokes[0].id, .entity)
        let anchor = SketchConstraint(.fixPoint, [centerReference], .point(center))
        let drivingRadius = SketchConstraint(.length, [firstSpoke], .scalar(radius))
        var additions = [anchor, drivingRadius]
        var angleID: CADID?
        if let angle {
            guard !entities.contains(where: { existing in
                existing.contributesToProfile && edges.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
            }) else { throw SketchError.invalid("A polygon edge would coincide with an existing profile curve.") }
            let guide = spokes[sides].wholeReference
            let bearing = SketchConstraint(.angle, [guide, firstSpoke], .scalar(angle))
            angleID = bearing.id
            additions += [bearing, SketchConstraint(.horizontal, [guide]),
                          SketchConstraint(.midpoint, [centerReference, guide]),
                          SketchConstraint(.equalLength, [guide, firstSpoke])]
        } else {
            additions.append(SketchConstraint(.horizontal, [flatBottom ? edges[0].wholeReference : firstSpoke]))
        }
        additions += Self.closedLoopCoincidences(edgeIDs)
        let increment = 2 * Double.pi / Double(sides)
        for i in edges.indices {
            let spoke = spokes[i].id
            additions.append(SketchConstraint(.coincident, [SketchRef(spoke, .end), SketchRef(edgeIDs[i], .start)]))
            if i > 0 {
                let reference = SketchRef(spoke, .entity)
                additions += [
                    SketchConstraint(.coincident, [centerReference, SketchRef(spoke, .start)]),
                    SketchConstraint(.equalLength, [firstSpoke, reference]),
                    SketchConstraint(.angle, [firstSpoke, reference], .scalar(Double(i) * increment))
                ]
            }
        }
        entities += edges + spokes
        constraints += additions
        return PolygonDimensions(anchor: anchor.id, radius: drivingRadius.id, edgeIDs: edgeIDs, angle: angleID)
    }

    public enum SlotAxis: String, CaseIterable, Sendable {
        case horizontal = "Horizontal", vertical = "Vertical"
    }

    public struct SlotDimensions: Sendable {
        public let anchor: CADID, centerDistance: CADID, radius: CADID
        public let angle: CADID?
    }

    /// Adds an analytic capsule profile whose origin and dimensions remain editable.
    @discardableResult
    public mutating func positionedSlot(firstCenter: Point2, centerDistance: Double, radius: Double,
                                        axis: SlotAxis) throws -> SlotDimensions {
        let direction = axis == .horizontal ? Point2(1, 0) : Point2(0, 1)
        return try positionedSlot(firstCenter: firstCenter, centerDistance: centerDistance, radius: radius,
                                  direction: direction, bearing: axis == .horizontal ? 0 : .pi / 2, axis: axis)
    }

    /// The bearing is measured counterclockwise from local positive X.
    @discardableResult
    public mutating func positionedSlot(firstCenter: Point2, centerDistance: Double, radius: Double,
                                        angle: Double) throws -> SlotDimensions {
        guard angle > 0, angle < 2 * .pi else {
            throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.")
        }
        let rotation = SketchRotation(angle: angle, pivot: .zero)
        return try positionedSlot(firstCenter: firstCenter, centerDistance: centerDistance, radius: radius,
                                  direction: rotation.x, bearing: angle, axis: nil)
    }

    private mutating func positionedSlot(firstCenter: Point2, centerDistance: Double, radius: Double,
                                         direction: Point2, bearing: Double, axis: SlotAxis?) throws -> SlotDimensions {
        guard SketchConstraint.linearDimensionRange.contains(centerDistance),
              Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Enter a center distance from 0.001 to 200,000 mm and a width from 0.002 to 200,000 mm.")
        }
        let across = radius * Point2(-direction.y, direction.x)
        let secondCenter = firstCenter + centerDistance * direction, margin = Point2(repeating: radius)
        guard [firstCenter, secondCenter].allSatisfy({ coordinateSpace.contains($0 - margin) && coordinateSpace.contains($0 + margin) }) else {
            throw SketchError.invalid("Place the entire slot within the sketch coordinate range.")
        }

        let centerline = SketchEntity(.line(firstCenter, secondCenter), construction: true)
        let incoming = SketchEntity(.line(firstCenter - across, secondCenter - across))
        let outgoing = SketchEntity(.line(secondCenter + across, firstCenter + across))
        let farCap = SketchEntity(.arc(center: secondCenter, radius: radius,
                                      startAngle: Curve.positiveAngle(bearing - .pi / 2), sweep: .pi))
        let nearCap = SketchEntity(.arc(center: firstCenter, radius: radius,
                                       startAngle: Curve.positiveAngle(bearing + .pi / 2), sweep: .pi))
        let profile = [incoming, farCap, outgoing, nearCap]
        guard centerline.curve.isValid(in: coordinateSpace),
              profile.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The slot dimensions are too small for its sketch coordinates.")
        }

        let first = SketchRef(centerline.id, .start), second = SketchRef(centerline.id, .end)
        let line = SketchRef(centerline.id, .entity)
        let anchor = SketchConstraint(.fixPoint, [first], .point(firstCenter))
        let span = SketchConstraint(.length, [line], .scalar(centerDistance))
        let drivingRadius = SketchConstraint(.radius, [SketchRef(nearCap.id, .entity)], .scalar(radius))
        let joins = Self.closedLoopCoincidences(profile.map(\.id))
        var additions = [
            anchor, span, drivingRadius,
            SketchConstraint(.coincident, [first, SketchRef(nearCap.id, .center)]),
            SketchConstraint(.coincident, [second, SketchRef(farCap.id, .center)]),
            SketchConstraint(.equalRadius, [SketchRef(nearCap.id, .entity), SketchRef(farCap.id, .entity)])
        ] + joins
        var guides = [centerline]
        var angleID: CADID?
        if let axis {
            additions.append(SketchConstraint(axis == .horizontal ? .horizontal : .vertical, [line]))
            let alignment: SketchConstraint.Kind = axis == .horizontal ? .verticalAlignment : .horizontalAlignment
            for cap in [nearCap, farCap] {
                let center = SketchRef(cap.id, .center)
                additions += [
                    SketchConstraint(alignment, [center, SketchRef(cap.id, .start)]),
                    SketchConstraint(alignment, [center, SketchRef(cap.id, .end)])
                ]
            }
        } else {
            // A local +X leg keeps the regular driving Angle editable in the sketch ledger.
            let referenceLength = min(radius, 10)
            let reference = SketchEntity(.line(firstCenter, firstCenter + Point2(referenceLength, 0)), construction: true)
            guard reference.curve.isValid(in: coordinateSpace) else {
                throw SketchError.invalid("The slot angle guide is too small for its sketch coordinates.")
            }
            guides.append(reference)
            let base = SketchRef(reference.id, .entity)
            let angle = SketchConstraint(.angle, [base, line], .scalar(bearing))
            angleID = angle.id
            additions += [
                SketchConstraint(.coincident, [first, SketchRef(reference.id, .start)]),
                SketchConstraint(.horizontal, [base]),
                SketchConstraint(.length, [base], .scalar(referenceLength)),
                angle
            ]
            additions += joins.map { SketchConstraint(.tangentAtJoin, $0.refs) }
        }
        entities += profile + guides
        constraints += additions
        return SlotDimensions(anchor: anchor.id, centerDistance: span.id, radius: drivingRadius.id, angle: angleID)
    }

    public enum ShaftFlat: String, CaseIterable, Sendable {
        case top, right, bottom, left

        fileprivate var normal: Point2 {
            switch self {
            case .top: Point2(0, 1)
            case .right: Point2(1, 0)
            case .bottom: Point2(0, -1)
            case .left: Point2(-1, 0)
            }
        }
    }

    public struct ShaftDimensions: Sendable {
        public let anchor: CADID, radius: CADID, flatOffset: CADID
    }

    func shaftCurves(center: Point2, radius: Double, flatOffset: Double, normal: Point2, doubleFlat: Bool,
                     clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        guard Curve.supportedRadiusRange.contains(radius),
              SketchConstraint.linearDimensionRange.contains(flatOffset), flatOffset <= radius - 0.001 else {
            throw SketchError.invalid("Use a shaft radius up to 100,000 mm and leave at least 0.001 mm between the flat and both the center and rim.")
        }
        let sign = clockwise ? -1.0 : 1.0
        let halfWidth = sqrt((radius - flatOffset) * (radius + flatOffset))
        let halfAngle = sign * atan2(halfWidth, flatOffset)
        let sweep = sign * ((doubleFlat ? 0 : Double.pi) + 2 * atan2(flatOffset, halfWidth))
        var profile: [Curve] = [], guides: [Curve] = []
        for side in doubleFlat ? [normal, -normal] : [normal] {
            let midpoint = center + flatOffset * side
            let along = (sign * halfWidth) * Point2(-side.y, side.x)
            let start = Curve.positiveAngle(atan2(side.y, side.x) + halfAngle)
            profile.append(.line(midpoint - along, midpoint + along))
            profile.append(.arc(center: center, radius: radius, startAngle: start, sweep: sweep))
            guides.append(.line(center, midpoint))
        }
        // The line endpoints bound the trimmed sides. Only the remaining
        // cardinal extrema of the original circle need separate checks.
        let across = radius * Point2(-normal.y, normal.x)
        guard (profile + guides).allSatisfy({ $0.isValid(in: coordinateSpace) }),
              coordinateSpace.contains(center - across), coordinateSpace.contains(center + across),
              doubleFlat || coordinateSpace.contains(center - radius * normal) else {
            throw SketchError.invalid("Place the entire shaft profile within the sketch coordinate range.")
        }
        return (profile, guides)
    }

    /// Replaces one or two opposing circular segments with chords. The
    /// offset is the distance from the shaft center to each flat.
    @discardableResult
    public mutating func positionedShaft(center: Point2, radius: Double, flatOffset: Double,
                                         flat: ShaftFlat, doubleFlat: Bool = false) throws -> ShaftDimensions {
        let curves = try shaftCurves(center: center, radius: radius, flatOffset: flatOffset,
                                     normal: flat.normal, doubleFlat: doubleFlat)
        let profile = curves.profile.map { SketchEntity($0) }
        let guides = curves.guides.map { SketchEntity($0, construction: true) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else {
            throw SketchError.invalid("A shaft edge would coincide with an existing profile curve.")
        }
        let origin = SketchRef(profile[1].id, .center)
        let anchor = SketchConstraint(.fixPoint, [origin], .point(center))
        let size = SketchConstraint(.radius, [profile[1].wholeReference], .scalar(radius))
        let offset = SketchConstraint(.length, [guides[0].wholeReference], .scalar(flatOffset))
        let horizontal = flat.normal.x == 0
        var additions = [anchor, size, offset] + Self.closedLoopCoincidences(profile.map(\.id))
        for (i, guide) in guides.enumerated() {
            let chord = profile[2 * i]
            additions += [
                SketchConstraint(.coincident, [origin, SketchRef(guide.id, .start)]),
                SketchConstraint(horizontal ? .vertical : .horizontal, [guide.wholeReference]),
                SketchConstraint(horizontal ? .horizontal : .vertical, [chord.wholeReference]),
                SketchConstraint(horizontal ? .horizontalAlignment : .verticalAlignment,
                                 [SketchRef(guide.id, .end), SketchRef(chord.id, .start)])
            ]
        }
        if doubleFlat {
            let arcs = [profile[1].wholeReference, profile[3].wholeReference]
            additions += [
                SketchConstraint(.concentric, arcs), SketchConstraint(.equalRadius, arcs),
                SketchConstraint(.equalLength, guides.map(\.wholeReference))
            ]
        }
        entities += profile + guides
        constraints += additions
        return ShaftDimensions(anchor: anchor.id, radius: size.id, flatOffset: offset.id)
    }

    public struct KeywayDimensions: Equatable, Sendable {
        public let anchor: CADID, radius: CADID, width: CADID, offset: CADID
        public let angle: CADID?
    }

    enum KeywayDirection {
        case fixed(Point2)
        case angled(Double, baseline: Double)
    }

    // The endpoints are checked on the adjoining lines. The only other
    // possible extrema are the cardinal points on the retained arc.
    private func arcExtremaFit(_ curve: Curve) -> Bool {
        guard case .arc(let center, let radius, let start, let sweep) = curve else { return true }
        for quadrant in 0..<4 {
            let angle = Double(quadrant) * .pi / 2
            let distance = Curve.positiveAngle(sweep < 0 ? start - angle : angle - start)
            if distance <= abs(sweep),
               !coordinateSpace.contains(center + radius * SketchRotation(angle: angle, pivot: .zero).x) { return false }
        }
        return true
    }

    func keywayCurves(center: Point2, radius: Double, width: Double, offset: Double, direction: KeywayDirection,
                      clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard Curve.supportedRadiusRange.contains(radius),
              SketchConstraint.linearDimensionRange.contains(width), width <= 2 * radius - minimum else {
            throw SketchError.invalid("Use a radius from 0.001 to 100,000 mm and a key width at least 0.001 mm below the diameter.")
        }
        let half = width / 2
        let mouth = sqrt((radius - half) * (radius + half))
        guard SketchConstraint.linearDimensionRange.contains(offset),
              offset <= mouth - minimum || offset >= radius + minimum else {
            throw SketchError.invalid("Place the key flat at least 0.001 mm from the center and either 0.001 mm inside the opening or 0.001 mm beyond the radius.")
        }
        let normal: Point2
        switch direction {
        case .fixed(let axis): normal = axis
        case .angled(let angle, let baseline):
            guard angle > 0, angle < 2 * .pi else {
                throw SketchError.invalid("Enter a keyway angle greater than 0° and less than 360°.")
            }
            normal = SketchRotation(angle: baseline + angle, pivot: .zero).x
        }
        let sign = clockwise ? -1.0 : 1.0
        let across = Point2(-normal.y, normal.x)
        let along = (sign * half) * across
        let opening = center + mouth * normal, flat = center + offset * normal
        let angle = atan2(half, mouth)
        let start = Curve.positiveAngle(atan2(normal.y, normal.x) + sign * angle)
        let profile: [Curve] = [
            .line(opening - along, flat - along), .line(flat - along, flat + along),
            .line(flat + along, opening + along),
            .arc(center: center, radius: radius, startAngle: start, sweep: sign * (2 * .pi - 2 * angle))
        ]
        var guides = [Curve.line(center, flat)]
        if case .angled(_, let baseline) = direction {
            let leg = half * SketchRotation(angle: baseline, pivot: .zero).x
            guides.append(.line(center - leg, center + leg))
        }
        guard (profile + guides).allSatisfy({ $0.isValid(in: coordinateSpace) }), arcExtremaFit(profile[3]) else {
            throw SketchError.invalid("Place the entire profile within the sketch coordinate range.")
        }
        return (profile, guides)
    }

    /// The flat's offset from the center controls a recessed shaft keyseat
    /// or a projecting key for a bore cut. Both use the same curve identities.
    @discardableResult
    public mutating func positionedKeyway(center: Point2, radius: Double, width: Double, offset: Double,
                                          side: ShaftFlat = .top) throws -> KeywayDimensions {
        try positionedKeyway(center: center, radius: radius, width: width, offset: offset, direction: .fixed(side.normal))
    }

    /// The angle runs counterclockwise from +X to the flat midpoint in radians.
    @discardableResult
    public mutating func positionedKeyway(center: Point2, radius: Double, width: Double, offset: Double,
                                          angle: Double) throws -> KeywayDimensions {
        try positionedKeyway(center: center, radius: radius, width: width, offset: offset,
                             direction: .angled(angle, baseline: 0))
    }

    private mutating func positionedKeyway(center: Point2, radius: Double, width: Double, offset: Double,
                                           direction: KeywayDirection) throws -> KeywayDimensions {
        let curves = try keywayCurves(center: center, radius: radius, width: width, offset: offset, direction: direction)
        let profile = curves.profile.map { SketchEntity($0) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else {
            throw SketchError.invalid("A keyway edge would coincide with an existing profile curve.")
        }
        let guides = curves.guides.map { SketchEntity($0, construction: true) }
        let guide = guides[0]
        let origin = SketchRef(profile[3].id, .center)
        let anchor = SketchConstraint(.fixPoint, [origin], .point(center))
        let radial = SketchConstraint(.radius, [profile[3].wholeReference], .scalar(radius))
        let span = SketchConstraint(.length, [profile[1].wholeReference], .scalar(width))
        let reach = SketchConstraint(.length, [guide.wholeReference], .scalar(offset))
        entities += profile + guides
        constraints += Self.closedLoopCoincidences(profile.map(\.id))
        constraints += [
            anchor, radial, span, reach,
            SketchConstraint(.coincident, [origin, SketchRef(guide.id, .start)]),
            SketchConstraint(.midpoint, [SketchRef(guide.id, .end), profile[1].wholeReference])
        ]
        var angleID: CADID?
        switch direction {
        case .fixed(let normal):
            let axis: SketchConstraint.Kind = normal.x == 0 ? .vertical : .horizontal
            constraints += [
                SketchConstraint(axis, [guide.wholeReference]),
                SketchConstraint(axis, [profile[0].wholeReference]),
                SketchConstraint(axis, [profile[2].wholeReference]),
                SketchConstraint(axis == .vertical ? .horizontal : .vertical, [profile[1].wholeReference])
            ]
        case .angled(let angle, _):
            let base = guides[1].wholeReference, radial = guide.wholeReference
            let bearing = SketchConstraint(.angle, [base, radial], .scalar(angle))
            angleID = bearing.id
            constraints += [
                bearing, SketchConstraint(.horizontal, [base]), SketchConstraint(.midpoint, [origin, base]),
                SketchConstraint(.equalLength, [base, profile[1].wholeReference]),
                SketchConstraint(.parallel, [radial, profile[0].wholeReference]),
                SketchConstraint(.parallel, [radial, profile[2].wholeReference]),
                SketchConstraint(.perpendicular, [radial, profile[1].wholeReference])
            ]
        }
        return KeywayDimensions(anchor: anchor.id, radius: radial.id, width: span.id, offset: reach.id, angle: angleID)
    }

    public struct BeltDimensions: Equatable, Sendable {
        public let anchor: CADID, firstRadius: CADID, secondRadius: CADID, centerDistance: CADID
    }

    /// The radial direction at either tangent point projects (r1 - r2) / d
    /// onto the axis. The signed difference keeps the long wrap on the larger
    /// pulley even when edits exchange the two sizes.
    private static func beltGeometry(firstRadius: Double, secondRadius: Double, centerDistance: Double) throws
        -> (straight: Double, firstWrap: Double, secondWrap: Double) {
        guard Curve.supportedRadiusRange.contains(firstRadius), Curve.supportedRadiusRange.contains(secondRadius) else {
            throw SketchError.invalid("Enter pulley radii from 0.001 to 100,000 mm.")
        }
        guard SketchConstraint.linearDimensionRange.contains(centerDistance),
              centerDistance >= firstRadius + secondRadius + SketchConstraint.linearDimensionRange.lowerBound else {
            throw SketchError.invalid("Leave at least 0.001 mm between pulley rims and keep their centers within 200,000 mm.")
        }
        let difference = firstRadius - secondRadius
        let run = sqrt((centerDistance - difference) * (centerDistance + difference))
        let secondWrap = 2 * atan2(run, difference)
        return (run, 2 * .pi - secondWrap, secondWrap)
    }

    /// Length at the pulley contact surface, before adding belt stock.
    public static func beltPathLength(firstRadius: Double, secondRadius: Double, centerDistance: Double) throws -> Double {
        let belt = try beltGeometry(firstRadius: firstRadius, secondRadius: secondRadius, centerDistance: centerDistance)
        return 2 * belt.straight + firstRadius * belt.firstWrap + secondRadius * belt.secondWrap
    }

    func beltCurves(center: Point2, firstRadius: Double, secondRadius: Double, centerDistance: Double,
                    normal: Point2, clockwise: Bool = false) throws -> (profile: [Curve], guide: Curve) {
        let belt = try Self.beltGeometry(firstRadius: firstRadius, secondRadius: secondRadius, centerDistance: centerDistance)
        let far = center + centerDistance * normal
        for (c, r) in [(center, firstRadius), (far, secondRadius)] {
            let extent = Point2(repeating: r)
            guard coordinateSpace.contains(c - extent), coordinateSpace.contains(c + extent) else {
                throw SketchError.invalid("Place the entire belt within the sketch coordinate range.")
            }
        }
        let sign = clockwise ? -1.0 : 1.0
        let along = ((firstRadius - secondRadius) / centerDistance) * normal
        let across = (sign * belt.straight / centerDistance) * Point2(-normal.y, normal.x)
        let outbound = along - across, inbound = along + across
        let profile: [Curve] = [
            .line(center + firstRadius * outbound, far + secondRadius * outbound),
            .arc(center: far, radius: secondRadius, startAngle: Curve.positiveAngle(atan2(outbound.y, outbound.x)),
                 sweep: sign * belt.secondWrap),
            .line(far + secondRadius * inbound, center + firstRadius * inbound),
            .arc(center: center, radius: firstRadius, startAngle: Curve.positiveAngle(atan2(inbound.y, inbound.x)),
                 sweep: sign * belt.firstWrap)
        ]
        let guide = Curve.line(center, far)
        guard guide.isValid(in: coordinateSpace), profile.allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The belt dimensions are too small for its sketch coordinates.")
        }
        return (profile, guide)
    }

    /// An open (uncrossed) belt. The first pulley is anchored and the second
    /// follows the dimensioned construction centerline.
    @discardableResult
    public mutating func positionedBelt(center: Point2, firstRadius: Double, secondRadius: Double, centerDistance: Double,
                                       side: ShaftFlat = .right) throws -> BeltDimensions {
        let curves = try beltCurves(center: center, firstRadius: firstRadius, secondRadius: secondRadius,
                                    centerDistance: centerDistance, normal: side.normal)
        let profile = curves.profile.map { SketchEntity($0) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else {
            throw SketchError.invalid("A belt edge would coincide with an existing profile curve.")
        }
        let guide = SketchEntity(curves.guide, construction: true)
        let first = profile[3], second = profile[1]
        let origin = SketchRef(first.id, .center), end = SketchRef(second.id, .center)
        let anchor = SketchConstraint(.fixPoint, [origin], .point(center))
        let sizeA = SketchConstraint(.radius, [first.wholeReference], .scalar(firstRadius))
        let sizeB = SketchConstraint(.radius, [second.wholeReference], .scalar(secondRadius))
        let reach = SketchConstraint(.length, [guide.wholeReference], .scalar(centerDistance))
        let joins = Self.closedLoopCoincidences(profile.map(\.id))
        entities += profile + [guide]
        constraints += joins + joins.map { SketchConstraint(.tangentAtJoin, $0.refs) }
        constraints += [
            anchor, sizeA, sizeB, reach,
            SketchConstraint(.coincident, [origin, SketchRef(guide.id, .start)]),
            SketchConstraint(.coincident, [end, SketchRef(guide.id, .end)]),
            SketchConstraint(side.normal.x == 0 ? .vertical : .horizontal, [guide.wholeReference])
        ]
        return BeltDimensions(anchor: anchor.id, firstRadius: sizeA.id, secondRadius: sizeB.id, centerDistance: reach.id)
    }

    public struct KeyholeDimensions: Equatable, Sendable {
        public let anchor: CADID, radius: CADID, width: CADID, centerDistance: CADID
    }

    func keyholeCurves(center: Point2, radius: Double, width: Double, centerDistance: Double, normal: Point2,
                       clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard Curve.supportedRadiusRange.contains(radius), Curve.supportedRadiusRange.contains(width / 2),
              width <= 2 * radius - minimum else {
            throw SketchError.invalid("Use a neck width of at least 0.002 mm and leave at least 0.001 mm below the head diameter.")
        }
        guard SketchConstraint.linearDimensionRange.contains(centerDistance), centerDistance >= radius + minimum else {
            throw SketchError.invalid("Place the slot end center at least 0.001 mm beyond the head radius and within 200,000 mm of its center.")
        }
        // The flat of a projecting key becomes the construction diameter
        // of a semicircle. The walls and the trimmed head are identical.
        var key = try keywayCurves(center: center, radius: radius, width: width, offset: centerDistance,
                                   direction: .fixed(normal), clockwise: clockwise)
        let diameter = key.profile[1]
        let cap = center + centerDistance * normal
        guard coordinateSpace.contains(cap + (width / 2) * normal) else {
            throw SketchError.invalid("Place the rounded slot end within the sketch coordinate range.")
        }
        let sweep = clockwise ? -Double.pi : Double.pi
        let start = Curve.positiveAngle(atan2(normal.y, normal.x) - sweep / 2)
        key.profile[1] = .arc(center: cap, radius: width / 2, startAngle: start, sweep: sweep)
        return (key.profile, key.guides + [diameter])
    }

    /// The anchor fixes the head center. The neck width drives the end
    /// diameter, and centerDistance runs from the head to the rounded end.
    @discardableResult
    public mutating func positionedKeyhole(center: Point2, radius: Double, width: Double, centerDistance: Double,
                                           side: ShaftFlat = .top) throws -> KeyholeDimensions {
        let curves = try keyholeCurves(center: center, radius: radius, width: width, centerDistance: centerDistance,
                                       normal: side.normal)
        let profile = curves.profile.map { SketchEntity($0) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else {
            throw SketchError.invalid("A keyhole edge would coincide with an existing profile curve.")
        }
        let guides = curves.guides.map { SketchEntity($0, construction: true) }
        let centerline = guides[0], diameter = guides[1], cap = profile[1], head = profile[3]
        let origin = SketchRef(head.id, .center), end = SketchRef(cap.id, .center)
        let anchor = SketchConstraint(.fixPoint, [origin], .point(center))
        let radial = SketchConstraint(.radius, [head.wholeReference], .scalar(radius))
        let span = SketchConstraint(.length, [diameter.wholeReference], .scalar(width))
        let reach = SketchConstraint(.length, [centerline.wholeReference], .scalar(centerDistance))
        let vertical = side.normal.x == 0
        let axis: SketchConstraint.Kind = vertical ? .vertical : .horizontal
        entities += profile + guides
        constraints += Self.closedLoopCoincidences(profile.map(\.id))
        constraints += [
            anchor, radial, span, reach,
            SketchConstraint(.coincident, [origin, SketchRef(centerline.id, .start)]),
            SketchConstraint(.coincident, [end, SketchRef(centerline.id, .end)]),
            SketchConstraint(.coincident, [SketchRef(cap.id, .start), SketchRef(diameter.id, .start)]),
            SketchConstraint(.coincident, [SketchRef(cap.id, .end), SketchRef(diameter.id, .end)]),
            SketchConstraint(axis, [centerline.wholeReference]),
            SketchConstraint(axis, [profile[0].wholeReference]),
            SketchConstraint(axis, [profile[2].wholeReference]),
            SketchConstraint(vertical ? .horizontal : .vertical, [diameter.wholeReference]),
            SketchConstraint(vertical ? .horizontalAlignment : .verticalAlignment, [end, SketchRef(cap.id, .start)])
        ]
        return KeyholeDimensions(anchor: anchor.id, radius: radial.id, width: span.id, centerDistance: reach.id)
    }

    public struct SplinedShaftDimensions: Equatable, Sendable {
        public let anchor: CADID, rootRadius: CADID, tipRadius: CADID, width: CADID
        public let teeth: Int
        public let angle: CADID?
    }

    public static let splinedShaftTeethRange = 4...16

    /// Reserve a measurable root land between successive tooth flanks.
    public static func maximumSplineWidth(rootRadius: Double, teeth: Int) -> Double {
        guard Curve.supportedRadiusRange.contains(rootRadius), splinedShaftTeethRange.contains(teeth) else { return 0 }
        return max(0, 2 * rootRadius * sin(.pi / Double(teeth)) - SketchConstraint.linearDimensionRange.lowerBound)
    }

    func splinedShaftCurves(center: Point2, rootRadius: Double, tipRadius: Double, width: Double, teeth: Int,
                            angle: Double?, baseline: Double = 0, clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        guard Self.splinedShaftTeethRange.contains(teeth) else { throw SketchError.invalid("Choose 4 to 16 spline teeth.") }
        if let angle, !(angle > 0 && angle < 2 * .pi) {
            throw SketchError.invalid("Enter a tooth angle greater than 0° and less than 360°.")
        }
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard Curve.supportedRadiusRange.contains(rootRadius), Curve.supportedRadiusRange.contains(tipRadius),
              tipRadius >= rootRadius + minimum else {
            throw SketchError.invalid("Use radii from 0.001 to 100,000 mm and a tip radius at least 0.001 mm above the root.")
        }
        guard width >= minimum, width <= Self.maximumSplineWidth(rootRadius: rootRadius, teeth: teeth) else {
            throw SketchError.invalid("Use a spline tooth width of at least 0.001 mm and leave 0.001 mm between adjacent teeth.")
        }
        let bearing = baseline + (angle ?? 0)
        let pitch = 2 * Double.pi / Double(teeth), sign = clockwise ? -1.0 : 1.0
        let half = width / 2, rootAngle = asin(half / rootRadius), tipAngle = asin(half / tipRadius)
        let rootReach = sqrt((rootRadius - half) * (rootRadius + half))
        let tipReach = sqrt((tipRadius - half) * (tipRadius + half))
        var profile: [Curve] = [], guides: [Curve] = []
        for tooth in 0..<teeth {
            let angle = bearing + sign * Double(tooth) * pitch
            let normal = Point2(cos(angle), sin(angle)), across = (sign * half) * Point2(-normal.y, normal.x)
            let root = center + rootReach * normal, tip = center + tipReach * normal
            let gap = Curve.arc(center: center, radius: rootRadius, startAngle: Curve.positiveAngle(angle + sign * rootAngle),
                                sweep: sign * (pitch - 2 * rootAngle))
            profile += [
                .line(root - across, tip - across),
                .arc(center: center, radius: tipRadius, startAngle: Curve.positiveAngle(angle - sign * tipAngle),
                     sweep: sign * 2 * tipAngle),
                .line(tip + across, root + across), gap
            ]
            let next = angle + sign * (pitch - rootAngle)
            guides += [.line(tip - across, tip + across), .line(root + across, center + rootRadius * Point2(cos(next), sin(next)))]
        }
        if angle != nil {
            // A centered line as long as the tooth is wide fits inside the root.
            let leg = half * SketchRotation(angle: baseline, pivot: .zero).x
            guides.append(.line(center - leg, center + leg))
        }
        guard (profile + guides).allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Keep the spline inside the sketch range with each edge at least 0.001 mm long.")
        }
        guard profile.allSatisfy(arcExtremaFit) else {
            throw SketchError.invalid("Place the entire spline inside the sketch coordinate range.")
        }
        return (profile, guides)
    }

    // Equal tip chords control tooth width. Equal root chords ensure uniform
    // angular spacing without a separate driving angle for each tooth.
    static func splineLinks(_ profile: [CADID], _ guides: [CADID]) -> [(SketchConstraint.Kind, [SketchRef])] {
        var links: [(SketchConstraint.Kind, [SketchRef])] = []
        let first = SketchRef(profile[1], .entity)
        for i in guides.indices {
            let index = 2 * i + 1, arc = profile[index], guide = guides[i]
            let chord = SketchRef(guide, .entity), circle = SketchRef(arc, .entity)
            links += [
                (.coincident, [SketchRef(arc, .start), SketchRef(guide, .start)]),
                (.coincident, [SketchRef(arc, .end), SketchRef(guide, .end)])
            ]
            if i > 0 { links.append((.concentric, [first, circle])) }
            if i >= 2 {
                let seed = i % 2
                links.append((.equalRadius, [SketchRef(profile[2 * seed + 1], .entity), circle]))
                links.append((.equalLength, [SketchRef(guides[seed], .entity), chord]))
            }
            if i.isMultiple(of: 2) {
                links.append((.perpendicular, [chord, SketchRef(profile[index - 1], .entity)]))
                links.append((.perpendicular, [chord, SketchRef(profile[index + 1], .entity)]))
            }
        }
        return links
    }

    /// Straight parallel flanks join circular lands. The first tooth faces
    /// +X unless given an editable counterclockwise angle in radians.
    @discardableResult
    public mutating func positionedSplinedShaft(center: Point2, rootRadius: Double, tipRadius: Double,
                                               width: Double, teeth: Int, angle: Double? = nil) throws -> SplinedShaftDimensions {
        let curves = try splinedShaftCurves(center: center, rootRadius: rootRadius, tipRadius: tipRadius,
                                            width: width, teeth: teeth, angle: angle)
        let profile = curves.profile.map { SketchEntity($0) }
        let guides = curves.guides.map { SketchEntity($0, construction: true) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else {
            throw SketchError.invalid("A spline edge would coincide with an existing profile curve.")
        }
        let anchor = SketchConstraint(.fixPoint, [SketchRef(profile[1].id, .center)], .point(center))
        let root = SketchConstraint(.radius, [profile[3].wholeReference], .scalar(rootRadius))
        let tip = SketchConstraint(.radius, [profile[1].wholeReference], .scalar(tipRadius))
        let span = SketchConstraint(.length, [guides[0].wholeReference], .scalar(width))
        let ids = profile.map(\.id)
        let links = Self.splineLinks(ids, guides.prefix(2 * teeth).map(\.id))
        entities += profile + guides
        constraints += [anchor, root, tip, span] + Self.closedLoopCoincidences(ids)
        var angleID: CADID?
        if let angle {
            let base = guides[2 * teeth].wholeReference
            // The first outward flank points along the tooth centerline.
            let bearing = SketchConstraint(.angle, [base, profile[0].wholeReference], .scalar(angle))
            angleID = bearing.id
            constraints += [bearing, SketchConstraint(.horizontal, [base]),
                            SketchConstraint(.midpoint, [anchor.refs[0], base]),
                            SketchConstraint(.equalLength, [base, guides[0].wholeReference])]
        } else {
            constraints.append(SketchConstraint(.vertical, [guides[0].wholeReference]))
        }
        constraints += links.map { SketchConstraint($0.0, $0.1) }
        return SplinedShaftDimensions(anchor: anchor.id, rootRadius: root.id, tipRadius: tip.id, width: span.id,
                                       teeth: teeth, angle: angleID)
    }

    public struct ArcDimensions: Equatable, Sendable {
        public let arc: CADID
        public let anchor: CADID, radius: CADID, startAngle: CADID, sweep: CADID
    }

    /// One profile arc with a horizontal baseline and two radial construction guides.
    /// The bearing from local +X and the counterclockwise sweep are in radians.
    @discardableResult
    public mutating func positionedArc(center: Point2, radius: Double, startAngle: Double, sweep: Double) throws -> ArcDimensions {
        let curves = try guidedArcCurves(center: center, pathRadius: radius, startAngle: startAngle, sweep: sweep)
        let arc = SketchEntity(curves[0])
        guard !entities.contains(where: { $0.contributesToProfile && arc.curve.coincidesWithWholeCurve($0.curve) }) else {
            throw SketchError.invalid("The arc would coincide with an existing profile curve.")
        }
        let guides = curves.suffix(3).map { SketchEntity($0, construction: true) }
        let base = guides[0], first = guides[1], last = guides[2]
        let origin = SketchRef(arc.id, .center)
        let anchor = SketchConstraint(.fixPoint, [origin], .point(center))
        let size = SketchConstraint(.radius, [arc.wholeReference], .scalar(radius))
        let bearing = SketchConstraint(.angle, [base.wholeReference, first.wholeReference], .scalar(startAngle))
        let turn = SketchConstraint(.angle, [first.wholeReference, last.wholeReference], .scalar(sweep))
        entities += [arc] + guides
        // The two spoke lengths already follow the arc radius through the endpoint ties.
        constraints += [
            anchor, size, bearing, turn,
            SketchConstraint(.horizontal, [base.wholeReference]),
            SketchConstraint(.equalLength, [base.wholeReference, first.wholeReference]),
            SketchConstraint(.midpoint, [origin, base.wholeReference]),
            SketchConstraint(.coincident, [origin, SketchRef(first.id, .start)]),
            SketchConstraint(.coincident, [origin, SketchRef(last.id, .start)]),
            SketchConstraint(.coincident, [SketchRef(first.id, .end), SketchRef(arc.id, .start)]),
            SketchConstraint(.coincident, [SketchRef(last.id, .end), SketchRef(arc.id, .end)])
        ]
        return ArcDimensions(arc: arc.id, anchor: anchor.id, radius: size.id, startAngle: bearing.id, sweep: turn.id)
    }

    public struct ArcSlotDimensions: Sendable {
        public let anchor: CADID, pathRadius: CADID, radius: CADID, startAngle: CADID, sweep: CADID
    }

    /// The cap radius is half the slot width. Both angles are counterclockwise in radians,
    /// with the first measured from local +X and the second from the first radial guide.
    @discardableResult
    public mutating func positionedArcSlot(center: Point2, pathRadius: Double, radius: Double,
                                          startAngle: Double, sweep: Double) throws -> ArcSlotDimensions {
        let curves = try guidedArcCurves(center: center, pathRadius: pathRadius, slotRadius: radius,
                                        startAngle: startAngle, sweep: sweep)
        let profile = curves.prefix(4).map { SketchEntity($0) }
        guard !entities.contains(where: { existing in
            existing.contributesToProfile && profile.contains { $0.curve.coincidesWithWholeCurve(existing.curve) }
        }) else {
            throw SketchError.invalid("An arc slot edge would coincide with an existing profile curve.")
        }
        let guides = curves.suffix(3).map { SketchEntity($0, construction: true) }
        let base = guides[0], first = guides[1], last = guides[2]
        let origin = SketchRef(first.id, .start)
        let anchor = SketchConstraint(.fixPoint, [origin], .point(center))
        let path = SketchConstraint(.length, [first.wholeReference], .scalar(pathRadius))
        let cap = SketchConstraint(.radius, [profile[3].wholeReference], .scalar(radius))
        let bearing = SketchConstraint(.angle, [base.wholeReference, first.wholeReference], .scalar(startAngle))
        let turn = SketchConstraint(.angle, [first.wholeReference, last.wholeReference], .scalar(sweep))
        let joins = Self.closedLoopCoincidences(profile.map(\.id))
        // The two tangencies at the far cap determine its radius and the length
        // of the last spoke. Driving either again would overconstrain the loop.
        entities += profile + guides
        constraints += [
            anchor, path, cap, bearing, turn,
            SketchConstraint(.horizontal, [base.wholeReference]),
            SketchConstraint(.equalLength, [base.wholeReference, first.wholeReference]),
            SketchConstraint(.midpoint, [origin, base.wholeReference]),
            SketchConstraint(.coincident, [origin, SketchRef(last.id, .start)]),
            SketchConstraint(.coincident, [origin, SketchRef(profile[0].id, .center)]),
            SketchConstraint(.concentric, [profile[0].wholeReference, profile[2].wholeReference]),
            SketchConstraint(.coincident, [SketchRef(first.id, .end), SketchRef(profile[3].id, .center)]),
            SketchConstraint(.coincident, [SketchRef(last.id, .end), SketchRef(profile[1].id, .center)])
        ] + joins + joins.map { SketchConstraint(.tangentAtJoin, $0.refs) }
        return ArcSlotDimensions(anchor: anchor.id, pathRadius: path.id, radius: cap.id, startAngle: bearing.id, sweep: turn.id)
    }

    /// An arc or its slot outline followed by the baseline, first spoke and last spoke.
    func guidedArcCurves(center: Point2, pathRadius: Double, slotRadius: Double? = nil, startAngle: Double, sweep: Double,
                         baseline: Double = 0, clockwise: Bool = false) throws -> [Curve] {
        guard startAngle > 0, startAngle < 2 * .pi, sweep > 0, sweep < 2 * .pi else {
            throw SketchError.invalid("Enter a start angle and sweep greater than 0° and less than 360°.")
        }
        let radius = slotRadius ?? 0
        guard slotRadius == nil || Curve.supportedRadiusRange.contains(radius), Curve.supportedRadiusRange.contains(pathRadius),
              Curve.supportedRadiusRange.contains(pathRadius + radius) else {
            throw SketchError.invalid("Use radii of at least 0.001 mm and keep the outside radius at or below 100,000 mm.")
        }
        let inner = pathRadius - radius
        guard Curve.supportedRadiusRange.contains(inner) else {
            throw SketchError.invalid("Leave at least 0.001 mm of radius inside the arc slot.")
        }
        // A mirrored angle constraint holds the positive complement of the
        // original angle, while the reflected outer arc runs clockwise.
        let start = Curve.positiveAngle(baseline + startAngle)
        let turn = clockwise ? sweep - 2 * .pi : sweep
        let capTurn = clockwise ? -Double.pi : Double.pi
        let chordFactor = 2 * sin(abs(turn) / 2)
        guard inner * chordFactor > SketchSolver.linearTolerance else {
            throw SketchError.invalid(slotRadius == nil ? "Increase the radius or separate the endpoints of the arc."
                                      : "Increase the arc slot's inner radius or separate the ends of its inner arc.")
        }
        // Only reflex sweeps face the semicircular caps toward one another.
        guard slotRadius == nil || abs(turn) <= .pi || pathRadius * chordFactor - 2 * radius > SketchSolver.linearTolerance else {
            throw SketchError.invalid("Reduce the arc slot sweep or width so the end caps do not touch or overlap.")
        }
        let end = Curve.positiveAngle(start + turn)
        func pathPoint(_ angle: Double) -> Point2 { center + pathRadius * SketchRotation(angle: angle, pivot: .zero).x }
        let first = pathPoint(start), last = pathPoint(end)
        let halfAxis = (pathRadius / 2) * SketchRotation(angle: baseline, pivot: .zero).x
        var extrema = [first, last]
        for i in 0..<4 {
            let angle = Double(i) * .pi / 2
            if Curve.positiveAngle(clockwise ? start - angle : angle - start) <= abs(turn) { extrema.append(pathPoint(angle)) }
        }
        let margin = Point2(repeating: radius)
        guard coordinateSpace.contains(center - halfAxis), coordinateSpace.contains(center + halfAxis),
              extrema.allSatisfy({ coordinateSpace.contains($0 - margin) && coordinateSpace.contains($0 + margin) }) else {
            throw SketchError.invalid("Place the entire \(slotRadius == nil ? "arc" : "arc slot") and its guides within the sketch coordinate range.")
        }
        let guides: [Curve] = [.line(center - halfAxis, center + halfAxis), .line(center, first), .line(center, last)]
        if slotRadius == nil {
            return [.arc(center: center, radius: pathRadius, startAngle: start, sweep: turn)] + guides
        }
        return [
            .arc(center: center, radius: pathRadius + radius, startAngle: start, sweep: turn),
            .arc(center: last, radius: radius, startAngle: end, sweep: capTurn),
            .arc(center: center, radius: inner, startAngle: end, sweep: -turn),
            .arc(center: first, radius: radius, startAngle: Curve.positiveAngle(start + .pi), sweep: capTurn)
        ] + guides
    }

    public mutating func centeredCircle(between first: SketchRef, and second: SketchRef, radius: Double) throws {
        guard let a = point(first), let b = point(second) else { throw SketchError.invalid("Select two sketch points.") }
        let diagonal = SketchEntity(.line(a, b), construction: true)
        let circle = SketchEntity(.circle(center: (a + b) * 0.5, radius: radius))
        guard diagonal.curve.isValid(in: coordinateSpace), circle.curve.isValid(in: coordinateSpace) else {
            throw SketchError.invalid("The diagonal or radius is too small.")
        }
        entities += [diagonal, circle]
        constraints += [
            SketchConstraint(.coincident, [SketchRef(diagonal.id, .start), first]),
            SketchConstraint(.coincident, [SketchRef(diagonal.id, .end), second]),
            SketchConstraint(.midpoint, [SketchRef(circle.id, .center), SketchRef(diagonal.id, .entity)]),
            SketchConstraint(.radius, [SketchRef(circle.id, .entity)], .scalar(radius))
        ]
    }
}

public struct SketchTranslation: Equatable, Sendable {
    public let draft: SketchDraft
    public let moved: Set<CADID>, derived: Set<CADID>, translatedFixedConstraints: Set<CADID>
    public let rotation: SketchRotation?
    public let scale: SketchScale?, scaledLinearConstraints: Set<CADID>
}

public struct SketchRotation: Equatable, Sendable {
    let pivot: Point2, angle: Double, cosine: Double, sine: Double

    public var x: Point2 { Point2(cosine, sine) }
    public var y: Point2 { Point2(-sine, cosine) }
    public var translation: Point2 { point(.zero) }

    init(angle: Double, pivot: Point2) {
        self.pivot = pivot
        let reduced = angle.remainder(dividingBy: 2 * .pi)
        let quarterTurn = Double.pi / 2
        let nearest = Int((reduced / quarterTurn).rounded())
        let exact = Double(nearest) * quarterTurn
        if abs(reduced - exact) <= 8 * Double.ulpOfOne * max(1, abs(exact)) {
            self.angle = exact
            (cosine, sine) = switch nearest {
            case 0: (1, 0)
            case 1: (0, 1)
            case -1: (0, -1)
            default: (-1, 0)
            }
        } else {
            self.angle = reduced
            cosine = cos(reduced); sine = sin(reduced)
        }
    }

    func point(_ point: Point2) -> Point2 {
        let delta = point - pivot
        return pivot + Point2(cosine * delta.x - sine * delta.y, sine * delta.x + cosine * delta.y)
    }

    func curve(_ curve: Curve) -> Curve {
        curve.transformed(point: point, arcAngle: { Curve.positiveAngle($0 + angle) })
    }

    func constraintKind(_ kind: SketchConstraint.Kind) throws -> SketchConstraint.Kind {
        guard let swapped = kind.swappedAxes else { return kind }
        if sine == 0 { return kind }
        if cosine == 0 { return swapped }
        throw SketchError.invalid("The \(kind.title) constraint limits rotation to multiples of 90°. Edit the constraint to rotate by a different angle.")
    }
}

public struct SketchScale: Equatable, Sendable {
    public let factor: Double
    let pivot: Point2

    public var translation: Point2 { point(.zero) }

    func point(_ point: Point2) -> Point2 {
        let delta = point - pivot
        return Point2(pivot.x.addingProduct(factor, delta.x), pivot.y.addingProduct(factor, delta.y))
    }
}

private enum SketchCurveEdit {
    case translation(Point2), rotation(SketchRotation), scaling(SketchScale)

    var verb: String {
        switch self { case .translation: "move"; case .rotation: "rotate"; case .scaling: "scale" }
    }
    var pastTense: String {
        switch self { case .translation: "moved"; case .rotation: "rotated"; case .scaling: "scaled" }
    }
    var gerund: String {
        switch self { case .translation: "moving"; case .rotation: "rotating"; case .scaling: "scaling" }
    }
    var rotation: SketchRotation? {
        if case .rotation(let rotation) = self { return rotation }
        return nil
    }
    var scale: SketchScale? {
        if case .scaling(let scale) = self { return scale }
        return nil
    }
    var preservesOrigin: Bool {
        switch self {
        case .translation: false
        case .rotation(let rotation): rotation.pivot == .zero
        case .scaling(let scale): scale.pivot == .zero
        }
    }
    var unchangedMessage: String {
        switch self {
        case .translation: "The entered distance is too small to move the selected curves."
        case .rotation: "The entered rotation does not change the selected curves."
        case .scaling: "The entered factor does not change the selected curves."
        }
    }

    func point(_ point: Point2) -> Point2 {
        switch self {
        case .translation(let offset): point + offset
        case .rotation(let rotation): rotation.point(point)
        case .scaling(let scale): scale.point(point)
        }
    }
    func curve(_ curve: Curve) -> Curve {
        switch self {
        case .translation(let offset): curve.translated(by: offset)
        case .rotation(let rotation): rotation.curve(curve)
        case .scaling(let scale):
            curve.transformed(point: scale.point, radiusScale: scale.factor)
        }
    }
    func constraintKind(_ kind: SketchConstraint.Kind) throws -> SketchConstraint.Kind {
        switch self {
        case .translation, .scaling: kind
        case .rotation(let rotation): try rotation.constraintKind(kind)
        }
    }
}

public extension SketchDraft {
    func translating(_ selected: Set<CADID>, by offset: Point2,
                     excludingProjected projected: Set<CADID> = []) throws -> SketchTranslation {
        guard offset.x.isFinite, offset.y.isFinite, offset != .zero else {
            throw SketchError.invalid("Enter a finite, nonzero distance along X or Y.")
        }
        return try applyingCurveEdit(.translation(offset), to: selected, excludingProjected: projected)
    }

    /// Rotates selected whole curves around a pivot in local sketch coordinates. The angle is in radians.
    func rotating(_ selected: Set<CADID>, by angle: Double, around pivot: Point2,
                  excludingProjected projected: Set<CADID> = []) throws -> SketchTranslation {
        guard angle.isFinite else { throw SketchError.invalid("Enter a finite rotation angle.") }
        guard coordinateSpace.contains(pivot) else { throw SketchError.invalid("The pivot exceeds the sketch coordinate limits.") }
        let rotation = SketchRotation(angle: angle, pivot: pivot)
        guard rotation.angle != 0 else { throw SketchError.invalid("Enter a rotation other than zero or a whole turn.") }
        return try applyingCurveEdit(.rotation(rotation), to: selected, excludingProjected: projected)
    }

    /// Scales selected whole curves and their driving lengths around a pivot in sketch coordinates.
    func scaling(_ selected: Set<CADID>, by factor: Double, around pivot: Point2,
                 excludingProjected projected: Set<CADID> = []) throws -> SketchTranslation {
        guard factor.isFinite, factor > 0, factor != 1 else {
            throw SketchError.invalid("Enter a finite, positive scale factor other than 1.")
        }
        guard coordinateSpace.contains(pivot) else { throw SketchError.invalid("The pivot exceeds the sketch coordinate limits.") }
        return try applyingCurveEdit(.scaling(SketchScale(factor: factor, pivot: pivot)), to: selected, excludingProjected: projected)
    }

    private func applyingCurveEdit(_ edit: SketchCurveEdit, to selected: Set<CADID>,
                                   excludingProjected projected: Set<CADID>) throws -> SketchTranslation {
        guard !selected.isEmpty else { throw SketchError.invalid("Select whole sketch curves to \(edit.verb).") }
        guard selected.isSubset(of: Set(entities.map(\.id))) else {
            throw SketchError.invalid("One or more selected curves are unavailable.")
        }
        guard selected.isDisjoint(with: projected) else {
            throw SketchError.invalid("Make the projected edge independent before \(edit.gerund) it.")
        }

        try validateOutlineOffsets()
        try validateLinkedSketchCopies()
        guard selected.isDisjoint(with: linkedPatternEntities) else {
            throw SketchError.invalid("\(edit.verb.capitalized) the pattern source curves or make the pattern independent before \(edit.gerund) its copies.")
        }
        guard selected.isDisjoint(with: linkedMirrorEntities) else {
            throw SketchError.invalid("\(edit.verb.capitalized) the mirror source or axis, or make the copies independent before \(edit.gerund) them.")
        }
        var moved = selected.subtracting(linkedOutlineEntities), derived = Set<CADID>()
        for link in outlineOffsets {
            try Task.checkCancellation()
            guard !moved.isDisjoint(with: link.sourceIDs) || !selected.isDisjoint(with: link.outputIDs) else { continue }
            guard link.sourceIDs.allSatisfy(moved.contains) else {
                throw SketchError.invalid("Select every curve in the linked offset’s source boundary or make the offset independent.")
            }
            moved.formUnion(link.outputIDs); derived.formUnion(link.outputIDs)
        }
        let affectedPatterns = sketchPatterns.filter { !moved.isDisjoint(with: $0.sourceIDs) }
        let affectedMirrors = mirrorLinks.filter { moved.contains($0.axisID) || !moved.isDisjoint(with: $0.sourceIDs) }
        let affectedCopies = Set(affectedPatterns.flatMap(\.outputIDs) + affectedMirrors.flatMap(\.outputIDs))

        var result = self, fixedConstraints = Set<CADID>(), scaledLinearConstraints = Set<CADID>()
        for (index, constraint) in constraints.enumerated() {
            let references = constraint.refs.compactMap(\.entityId)
            guard !moved.isDisjoint(with: references) else { continue }
            if constraint.kind == .lockCurve {
                throw SketchError.invalid("Make the projected edge independent before \(edit.gerund) it.")
            }
            if constraint.refs.contains(.origin), !edit.preservesOrigin {
                throw SketchError.invalid("The \(constraint.kind.title) constraint uses the sketch origin. Edit the constraint before \(edit.gerund) these curves.")
            }
            guard references.allSatisfy(moved.contains) else {
                throw SketchError.invalid("The \(constraint.kind.title) constraint reaches outside the selection. Select all the curves it connects.")
            }
            result.constraints[index].kind = try edit.constraintKind(constraint.kind)
            if let rotation = edit.rotation,
               constraint.kind.reversesDistance(to: result.constraints[index].kind, x: rotation.x, y: rotation.y) {
                result.constraints[index].refs.reverse()
            }
            if case .point(let fixed)? = constraint.value, constraint.kind == .fixPoint {
                let point = edit.point(fixed)
                guard coordinateSpace.contains(point) else {
                    throw SketchError.invalid("A \(edit.pastTense) fixed point would exceed the sketch coordinate limits.")
                }
                if point != fixed { result.constraints[index].value = .point(point) }
                // Future edits to a named coordinate still go through the transform, even when its current value is at the pivot.
                if point != fixed || edit.rotation != nil || edit.scale != nil { fixedConstraints.insert(constraint.id) }
            } else if let scale = edit.scale, constraint.kind.hasScalar, constraint.kind != .angle,
                      case .scalar(let value)? = constraint.value {
                let scaled = value * scale.factor
                let range: ClosedRange<Double> = switch constraint.kind {
                case .radius: Curve.supportedRadiusRange
                case .horizontalDistance, .verticalDistance: SketchConstraint.axisDistanceRange
                default: SketchConstraint.linearDimensionRange
                }
                guard range.contains(scaled) else {
                    throw SketchError.invalid("The scaled \(constraint.kind.title.lowercased()) would exceed the sketch dimension limits.")
                }
                result.constraints[index].value = .scalar(scaled)
                scaledLinearConstraints.insert(constraint.id)
            }
        }

        let carried = moved.union(affectedCopies)
        let stationary = entities.filter { !carried.contains($0.id) }
        let transformed = edit.scale == nil ? moved : moved.subtracting(derived)
        for (index, entity) in entities.enumerated() where transformed.contains(entity.id) {
            try Task.checkCancellation()
            let curve = edit.curve(entity.curve)
            guard curve.isValid(in: coordinateSpace), edit.scale == nil || curve.offsetFits(in: coordinateSpace) else {
                throw SketchError.invalid("A \(edit.pastTense) curve would exceed the sketch coordinate or size limits.")
            }
            guard !stationary.contains(where: { curve.coincidesWithWholeCurve($0.curve) }) else {
                throw SketchError.invalid("A \(edit.pastTense) curve would coincide with a stationary curve.")
            }
            result.entities[index].curve = curve
        }
        guard result.entities != entities else { throw SketchError.invalid(edit.unchangedMessage) }
        if !derived.isEmpty {
            let outline = result.linkedSketchCopySourceDraft
            let replayed = try outline.replayingOutlineOffsets(on: outline.outlineSourceDraft)
            let replayedByID = Dictionary(uniqueKeysWithValues: replayed.entities.map { ($0.id, $0) })
            for index in result.entities.indices {
                if let copy = replayedByID[result.entities[index].id], derived.contains(copy.id) {
                    result.entities[index] = copy
                }
            }
        }
        if !affectedCopies.isEmpty {
            result = try result.replayingLinkedSketchCopies(on: result.linkedSketchCopySourceDraft)
            derived.formUnion(affectedCopies); moved.formUnion(affectedCopies)
        }
        return SketchTranslation(draft: result, moved: moved, derived: derived, translatedFixedConstraints: fixedConstraints,
                                 rotation: edit.rotation, scale: edit.scale, scaledLinearConstraints: scaledLinearConstraints)
    }
}

public struct SketchClipboardGeometry: Codable, Equatable, Sendable {
    public let entities: [SketchEntity]
    public let constraints: [SketchConstraint]
    public let outlineOffsets: [SketchOutlineLink]
    public let anchor: Point2

    fileprivate func validate(in coordinateSpace: SketchCoordinateSpace) throws {
        let ids = entities.map(\.id) + constraints.map(\.id) + outlineOffsets.map(\.id)
        guard !entities.isEmpty, Set(ids).count == ids.count, anchor.x.isFinite, anchor.y.isFinite,
              entities.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The sketch clipboard contains invalid or duplicate geometry.")
        }
        let curves = Dictionary(uniqueKeysWithValues: entities.map { ($0.id, $0.curve) })
        guard constraints.allSatisfy({ $0.isValidForClipboard(in: curves, coordinateSpace: coordinateSpace) }) else {
            throw SketchError.invalid("The sketch clipboard contains an invalid constraint or reference.")
        }
        try SketchDraft(entities: entities, constraints: constraints, coordinateSpace: coordinateSpace,
                        outlineOffsets: outlineOffsets).validateOutlineOffsets()
    }
}

public struct SketchPaste: Equatable, Sendable {
    public let draft: SketchDraft
    public let entityIDs: [CADID: CADID], constraintIDs: [CADID: CADID], outlineIDs: [CADID: CADID]
    public let translation: Point2
}

public extension SketchDraft {
    func clipboardGeometry(for selected: Set<CADID>, excludingConstraints: Set<CADID> = []) throws -> SketchClipboardGeometry {
        let copies = entities.filter { selected.contains($0.id) }
        guard let first = copies.first else { throw SketchError.invalid("Select sketch curves to copy.") }
        guard Set(copies.map(\.id)) == selected,
              let anchor = first.curve.point(.point) ?? first.curve.point(.start) ?? first.curve.point(.center) else {
            throw SketchError.invalid("One or more selected curves are unavailable.")
        }
        let copiedConstraints = constraints.filter { constraint in
            constraint.kind != .lockCurve && !excludingConstraints.contains(constraint.id)
                && constraint.refs.allSatisfy { $0.entityId.map(selected.contains) == true }
        }
        let copiedOutlines = outlineOffsets.filter {
            $0.sourceIDs.allSatisfy(selected.contains) && $0.outputIDs.allSatisfy(selected.contains)
        }
        let geometry = SketchClipboardGeometry(entities: copies, constraints: copiedConstraints,
                                               outlineOffsets: copiedOutlines, anchor: anchor)
        try geometry.validate(in: coordinateSpace)
        return geometry
    }

    func pasting(_ geometry: SketchClipboardGeometry, at anchor: Point2, checkingCoincidence: Bool = true) throws -> SketchPaste {
        // A face sketch can author coordinates beyond the datum range. Validate its payload in the widest
        // supported space before applying the destination's actual coordinate limits.
        try geometry.validate(in: .planarFace)
        let offset = anchor - geometry.anchor
        guard coordinateSpace.contains(anchor), offset.x.isFinite, offset.y.isFinite else {
            throw SketchError.invalid("Choose a paste location within the sketch coordinate limits.")
        }
        var result = self
        var entityIDs: [CADID: CADID] = [:], constraintIDs: [CADID: CADID] = [:], outlineIDs: [CADID: CADID] = [:]
        var usedIDs = Set(entities.map(\.id) + constraints.map(\.id) + outlineOffsets.map(\.id)
            + geometry.entities.map(\.id) + geometry.constraints.map(\.id) + geometry.outlineOffsets.map(\.id))
        func freshID() -> CADID {
            var id = CADID()
            while !usedIDs.insert(id).inserted { id = CADID() }
            return id
        }
        for entity in geometry.entities {
            try Task.checkCancellation()
            let curve = entity.curve.translated(by: offset)
            guard curve.isValid(in: coordinateSpace) else {
                throw SketchError.invalid("A pasted curve would exceed the sketch coordinate or size limits.")
            }
            if checkingCoincidence { try Self.requireDistinctPastedCurve(curve, among: result.entities) }
            let id = freshID()
            entityIDs[entity.id] = id
            result.entities.append(SketchEntity(curve, construction: entity.construction, id: id))
        }
        func pastedEntityID(_ original: CADID?) throws -> CADID {
            guard let original, let id = entityIDs[original] else {
                throw SketchError.invalid("The sketch clipboard references a curve outside the copy.")
            }
            return id
        }
        for constraint in geometry.constraints {
            let refs = try constraint.refs.map { SketchRef(try pastedEntityID($0.entityId), $0.role) }
            var value = constraint.value
            if case .point(let fixed) = value {
                let point = fixed + offset
                guard coordinateSpace.contains(point) else {
                    throw SketchError.invalid("A pasted fixed point would exceed the sketch coordinate limits.")
                }
                value = .point(point)
            }
            let id = freshID()
            constraintIDs[constraint.id] = id
            result.constraints.append(SketchConstraint(constraint.kind, refs, value, id: id))
        }
        for link in geometry.outlineOffsets {
            let id = freshID()
            let copy = try SketchOutlineLink(id: id, seed: pastedEntityID(link.seed), distance: link.distance, outward: link.outward,
                                             sourceIDs: link.sourceIDs.map { try pastedEntityID($0) },
                                             outputIDs: link.outputIDs.map { try pastedEntityID($0) })
            outlineIDs[link.id] = id
            result.outlineOffsets.append(copy)
        }
        try result.validateOutlineOffsets()
        return SketchPaste(draft: result, entityIDs: entityIDs, constraintIDs: constraintIDs,
                           outlineIDs: outlineIDs, translation: offset)
    }

    /// Checks the pasted curves against the rest of the draft, including other pasted curves.
    func validatePastedCurves(_ created: Set<CADID>) throws {
        var compared = entities.filter { !created.contains($0.id) }
        for entity in entities where created.contains(entity.id) {
            try Task.checkCancellation()
            try Self.requireDistinctPastedCurve(entity.curve, among: compared)
            compared.append(entity)
        }
    }

    private static func requireDistinctPastedCurve(_ curve: Curve, among entities: [SketchEntity]) throws {
        guard !entities.contains(where: { curve.coincidesWithWholeCurve($0.curve) }) else {
            throw SketchError.invalid("A pasted curve would coincide with geometry already in the sketch.")
        }
    }
}

private extension SketchConstraint {
    func isValidForClipboard(in curves: [CADID: Curve], coordinateSpace: SketchCoordinateSpace) -> Bool {
        guard kind != .lockCurve, refs.count == kind.referenceCount else { return false }
        let referenced = refs.compactMap { $0.entityId.flatMap { curves[$0] } }
        guard referenced.count == refs.count else { return false }
        switch (kind, value) {
        case (.fixPoint, .point(let point)) where coordinateSpace.contains(point): break
        case (.angle, .scalar(let angle)) where angle > 0 && angle < 2 * .pi: break
        case (.radius, .scalar(let radius)) where Curve.supportedRadiusRange.contains(radius): break
        case (.horizontalDistance, .scalar(let amount)), (.verticalDistance, .scalar(let amount)):
            guard Self.axisDistanceRange.contains(amount) else { return false }
        case (.length, .scalar(let length)), (.distance, .scalar(let length)):
            guard Self.linearDimensionRange.contains(length) else { return false }
        case (_, nil) where kind != .fixPoint && !kind.hasScalar: break
        default: return false
        }
        func point(_ i: Int) -> Bool { referenced[i].point(refs[i].role) != nil }
        func line(_ i: Int) -> Bool { refs[i].role == .entity && referenced[i].kind == .line }
        func round(_ i: Int) -> Bool { refs[i].role == .entity && referenced[i].radius != nil }
        switch kind {
        case .horizontal, .vertical, .length, .parallel, .perpendicular, .equalLength, .angle: return refs.indices.allSatisfy(line)
        case .radius, .equalRadius: return refs.indices.allSatisfy(round)
        case .fixPoint: return referenced[0].fixPointLocation(refs[0].role) != nil
        case .coincident, .distance: return refs.indices.allSatisfy(point)
        case .horizontalAlignment, .verticalAlignment, .horizontalDistance, .verticalDistance:
            return refs[0] != refs[1] && refs.indices.allSatisfy(point)
        case .midpoint: return point(0) && line(1)
        case .pointOnCurve:
            return point(0) && refs[1].role == .entity && referenced[1].isProfileEdge && referenced[1].kind != .spline
                && refs[0].entityId != refs[1].entityId
        case .symmetricPoints: return Self.validSymmetricPointReferences(refs) && point(0) && point(1) && line(2)
        case .concentric: return refs.indices.allSatisfy { referenced[$0].radius != nil && (refs[$0].role == .entity || refs[$0].role == .center) }
        case .tangent: return refs[0] != refs[1] && (round(0) && (round(1) || line(1)) || line(0) && round(1))
        case .tangentInside: return refs[0] != refs[1] && round(0) && round(1)
        case .tangentAtJoin: return refs.allSatisfy { $0.role.isEndpoint } && Self.supportsTangentJoin(referenced[0].kind, referenced[1].kind)
        case .lockCurve: return false
        }
    }
}

public struct SketchMirror: Equatable, Sendable {
    public let draft: SketchDraft
    /// Original entity IDs mapped to the independent mirrored entities.
    public let entityIDs: [CADID: CADID]
    /// Original constraint IDs mapped to their mirrored constraints.
    public let constraintIDs: [CADID: CADID]
    /// The columns and translation of the affine map, in sketch coordinates.
    public let reflectionX: Point2, reflectionY: Point2, translation: Point2
}

public extension SketchDraft {
    func mirror(_ sourceIDs: Set<CADID>, across axisID: CADID) throws -> SketchMirror {
        guard let axis = entities.first(where: { $0.id == axisID }),
              case .line(let start, let end) = axis.curve, axis.curve.isValid(in: coordinateSpace) else {
            throw SketchError.invalid("Choose a valid sketch line for the mirror axis.")
        }
        let sources = sourceIDs.subtracting([axisID])
        guard !sources.isEmpty else { throw SketchError.invalid("Select curves to mirror besides the axis.") }
        let selected = entities.filter { sources.contains($0.id) }
        guard Set(selected.map(\.id)) == sources, selected.count == sources.count else {
            throw SketchError.invalid("One or more selected curves are unavailable.")
        }
        let transform = SketchReflection(start: start, end: end)
        var result = self, entityIDs: [CADID: CADID] = [:], constraintIDs: [CADID: CADID] = [:]
        for source in selected {
            try Task.checkCancellation()
            let curve = transform.curve(source.curve)
            guard curve.isValid(in: coordinateSpace) else {
                throw SketchError.invalid("The mirrored curve would exceed the sketch coordinate or size limits.")
            }
            guard !result.entities.contains(where: { curve.coincidesWithWholeCurve($0.curve) }) else {
                throw SketchError.invalid("A mirrored curve would coincide with geometry already in the sketch.")
            }
            let copy = SketchEntity(curve, construction: source.construction)
            entityIDs[source.id] = copy.id
            result.entities.append(copy)
        }
        for constraint in constraints where constraint.refs.contains(where: { $0.entityId.map(sources.contains) == true }) {
            let copy = try transform.constraint(constraint, using: entityIDs, axisID: axisID)
            constraintIDs[constraint.id] = copy.id
            result.constraints.append(copy)
        }
        return SketchMirror(draft: result, entityIDs: entityIDs, constraintIDs: constraintIDs,
                            reflectionX: transform.x, reflectionY: transform.y, translation: transform.translation)
    }
}

struct SketchReflection {
    private static let roundoff = 16 * Double.ulpOfOne
    let x: Point2, y: Point2, translation: Point2

    init(start: Point2, end: Point2) {
        let delta = end - start, square = delta * delta, lengthSquared = square.x + square.y
        let diagonal = (square.x - square.y) / lengthSquared
        let offDiagonal = (2 * delta.x * delta.y) / lengthSquared
        // Keep exact zeros and sign changes on principal and diagonal axes,
        // including axes whose coordinates have only floating-point noise.
        if abs(offDiagonal) <= Self.roundoff {
            let sign = diagonal > 0 ? 1.0 : -1.0
            x = Point2(sign, 0); y = Point2(0, -sign)
        } else if abs(diagonal) <= Self.roundoff {
            let sign = offDiagonal > 0 ? 1.0 : -1.0
            x = Point2(0, sign); y = Point2(sign, 0)
        } else {
            x = Point2(diagonal, offDiagonal); y = Point2(offDiagonal, -diagonal)
        }
        let first = x * start.x, second = y * start.y, offset = start - first - second
        let noise = Self.roundoff * (simd_abs(start) + simd_abs(first) + simd_abs(second))
        translation = Point2(abs(offset.x) <= noise.x ? 0 : offset.x, abs(offset.y) <= noise.y ? 0 : offset.y)
    }

    private func point(_ value: Point2) -> Point2 { x * value.x + y * value.y + translation }

    func curve(_ source: Curve) -> Curve {
        source.transformed(point: point, arcAngle: { angle in
            let direction = x * cos(angle) + y * sin(angle)
            return Curve.positiveAngle(atan2(direction.y, direction.x))
        }, sweepSign: -1)
    }

    func constraint(_ source: SketchConstraint, using entityIDs: [CADID: CADID], axisID: CADID) throws -> SketchConstraint {
        guard source.kind != .lockCurve else {
            throw SketchError.invalid("Make the projected edge independent before mirroring it.")
        }
        var refs = try source.refs.map { ref -> SketchRef in
            if let id = ref.entityId, let copy = entityIDs[id] { return SketchRef(copy, ref.role) }
            if ref == .origin {
                guard translation == .zero else {
                    throw SketchError.invalid("The \(source.kind.title) constraint uses the origin. Choose an axis through the origin or edit the constraint.")
                }
                return ref
            }
            if ref.entityId == axisID {
                throw SketchError.invalid("The \(source.kind.title) constraint uses the mirror axis. Choose an independent axis or edit the constraint.")
            }
            throw SketchError.invalid("The \(source.kind.title) constraint reaches outside the selection. Select all the curves it connects.")
        }
        let kind = try direction(for: source.kind)
        if source.kind.reversesDistance(to: kind, x: x, y: y) { refs.reverse() }
        var value = source.value
        switch (kind, source.value) {
        case (.angle, .scalar(let angle)):
            let reflected = 2 * Double.pi - angle
            guard reflected > 0, reflected < 2 * .pi else {
                throw SketchError.invalid("The mirrored angle is outside the supported range.")
            }
            value = .scalar(reflected)
        case (.fixPoint, .point(let anchor)): value = .point(point(anchor))
        default: break
        }
        return SketchConstraint(kind, refs, value)
    }

    private func direction(for kind: SketchConstraint.Kind) throws -> SketchConstraint.Kind {
        guard let swapped = kind.swappedAxes else { return kind }
        if x.y == 0 { return kind }
        if x.x == 0 { return swapped }
        throw SketchError.invalid("The \(kind.title) constraint needs a horizontal, vertical, or 45° mirror axis.")
    }
}

public extension Curve {
    func coincidesWithWholeCurve(_ other: Curve) -> Bool {
        // Compare whole curves at floating-point precision. A nearby curve
        // must still be available for the normal sketch/profile validation.
        func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 16 * Double.ulpOfOne * max(1, abs(a), abs(b)) }
        func same(_ a: Point2, _ b: Point2) -> Bool { same(a.x, b.x) && same(a.y, b.y) }
        func sameDirection(_ a: Double, _ b: Double) -> Bool { same(Point2(cos(a), sin(a)), Point2(cos(b), sin(b))) }
        switch (self, other) {
        case (.point(let a), .point(let b)): return same(a, b)
        case (.line(let a, let b), .line(let c, let d)):
            return (same(a, c) && same(b, d)) || (same(a, d) && same(b, c))
        case (.circle(let a, let r), .circle(let b, let s)): return same(r, s) && same(a, b)
        case (.arc(let a, let r, let start, let sweep), .arc(let b, let s, let otherStart, let otherSweep)):
            guard same(r, s), same(a, b) else { return false }
            return (same(sweep, otherSweep) && sameDirection(start, otherStart))
                || (same(sweep, -otherSweep) && sameDirection(start, otherStart + otherSweep))
        case (.spline(let a, let b, let c, let d), .spline(let e, let f, let g, let h)):
            return (same(a, e) && same(b, f) && same(c, g) && same(d, h))
                || (same(a, h) && same(b, g) && same(c, f) && same(d, e))
        default: return false
        }
    }
}
