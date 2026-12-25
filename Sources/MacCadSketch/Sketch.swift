import Foundation
import simd

public typealias Point2 = SIMD2<Double>

// MARK: - Shared Internal 2D Geometry, Spatial Grid, and Graph Primitives

enum SketchGeometry2D {
    static let cardinalDirections: [(angle: Double, direction: Point2)] = [
        (0, Point2(1, 0)), (.pi / 2, Point2(0, 1)), (.pi, Point2(-1, 0)), (3 * .pi / 2, Point2(0, -1))
    ]
    @inline(__always) static func perp(_ v: Point2) -> Point2 { Point2(-v.y, v.x) }
    @inline(__always) static func cross(_ a: Point2, _ b: Point2) -> Double { a.x * b.y - a.y * b.x }
    @inline(__always) static func unitDirection(_ angle: Double) -> Point2 { Point2(cos(angle), sin(angle)) }
    @inline(__always) static func near(_ a: Point2, _ b: Point2, tolerance: Double = SketchSolver.linearTolerance) -> Bool {
        simd_distance(a, b) <= tolerance
    }
    @inline(__always) static func distanceToSegment(_ point: Point2, _ a: Point2, _ b: Point2) -> Double {
        let direction = b - a, squaredLength = simd_length_squared(direction)
        guard squaredLength > 0 else { return simd_distance(point, a) }
        return simd_distance(point, a + min(1, max(0, simd_dot(point - a, direction) / squaredLength)) * direction)
    }
    static func arcPoint(center: Point2, radius: Double, angle: Double) -> Point2 {
        let bearing = Curve.positiveAngle(angle)
        let dir = cardinalDirections.first { $0.angle == bearing }?.direction ?? unitDirection(angle)
        return center + radius * dir
    }
    static func arcBounds(center: Point2, radius: Double, start: Double, sweep: Double, angleMargin: Double = 0) -> AABB2D {
        var box = AABB2D(arcPoint(center: center, radius: radius, angle: start),
                         arcPoint(center: center, radius: radius, angle: start + sweep))
        let turn = 2 * Double.pi
        for (cardinal, dir) in cardinalDirections {
            let progress = Curve.positiveAngle(sweep >= 0 ? cardinal - start : start - cardinal)
            if progress <= abs(sweep) + angleMargin || turn - progress <= angleMargin {
                box.include(center + radius * dir)
            }
        }
        return box
    }
}

struct AABB2D: Sendable {
    var low: Point2, high: Point2
    init(low: Point2, high: Point2) { self.low = low; self.high = high }
    init(_ a: Point2, _ b: Point2) { low = simd_min(a, b); high = simd_max(a, b) }
    init(center: Point2, radius: Double) { let e = Point2(repeating: radius); low = center - e; high = center + e }
    mutating func include(_ pt: Point2) { low = simd_min(low, pt); high = simd_max(high, pt) }
    @inline(__always) func overlaps(_ other: Self, margin: Double = 0) -> Bool {
        !(high.x + margin < other.low.x || other.high.x + margin < low.x
          || high.y + margin < other.low.y || other.high.y + margin < low.y)
    }
    @inline(__always) func contains(_ pt: Point2, margin: Double = 0) -> Bool {
        pt.x >= low.x - margin && pt.x <= high.x + margin && pt.y >= low.y - margin && pt.y <= high.y + margin
    }
}

struct SpatialGrid2D<Element> {
    let inverseCellSize: Double
    private var cells: [SIMD2<Int64>: [Element]] = [:]
    init(cellSize: Double) { inverseCellSize = 1 / cellSize }
    @inline(__always) func cell(for point: Point2) -> SIMD2<Int64> {
        SIMD2(Int64(floor(point.x * inverseCellSize)), Int64(floor(point.y * inverseCellSize)))
    }
    mutating func insert(_ element: Element, at point: Point2) { cells[cell(for: point), default: []].append(element) }
    mutating func insert(_ element: Element, in cell: SIMD2<Int64>) { cells[cell, default: []].append(element) }
    func forEachNear(cell: SIMD2<Int64>, _ body: (Element) -> Void) {
        for dy in -1...1 as ClosedRange<Int64> {
            for dx in -1...1 as ClosedRange<Int64> {
                if let bucket = cells[cell &+ SIMD2(dx, dy)] { for item in bucket { body(item) } }
            }
        }
    }
    func containsNear(cell: SIMD2<Int64>, where predicate: (Element) -> Bool) -> Bool {
        for dy in -1...1 as ClosedRange<Int64> {
            for dx in -1...1 as ClosedRange<Int64> {
                if let bucket = cells[cell &+ SIMD2(dx, dy)], bucket.contains(where: predicate) { return true }
            }
        }
        return false
    }
}

struct DisjointSet<Key: Hashable> {
    private var parents: [Key: Key]
    init(_ keys: some Sequence<Key>) { parents = Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) }) }
    mutating func root(of key: Key) -> Key {
        var root = key
        while let parent = parents[root], parent != root { root = parent }
        var child = key
        while let parent = parents[child], parent != root { parents[child] = root; child = parent }
        return root
    }
    mutating func join(_ first: Key, _ second: Key) {
        let a = root(of: first), b = root(of: second)
        if a != b { parents[b] = a }
    }
    mutating func join(_ keys: [Key]) { guard let first = keys.first else { return }; for other in keys.dropFirst() { join(first, other) } }
    mutating func group(containing key: Key) -> Set<Key> {
        let target = root(of: key); return Set(Array(parents.keys).filter { root(of: $0) == target })
    }
}

func reachable<Key: Hashable, S: Sequence>(from start: Key, through neighbors: [Key: S]) -> Set<Key> where S.Element == Key {
    var visited: Set<Key> = [start], queue = [start], head = 0
    while head < queue.count {
        let current = queue[head]; head += 1
        if let nexts = neighbors[current] { for next in nexts where visited.insert(next).inserted { queue.append(next) } }
    }
    return visited
}

func addUndirectedEdge<Key: Hashable>(_ first: Key, _ second: Key, to graph: inout [Key: [Key]]) {
    graph[first, default: []].append(second); graph[second, default: []].append(first)
}

// MARK: - Core Sketch Types

public enum SketchCoordinateSpace: Equatable, Sendable {
    case datum, planarFace
    public static let worldLimit = 100_000.0
    public static let faceFrameOriginLimit = 400_000.0
    private static let faceLimit = (sqrt(3) * (worldLimit + faceFrameOriginLimit)).rounded(.up)
    public var coordinateLimit: Double { self == .datum ? Self.worldLimit : Self.faceLimit }
    public func contains(_ point: Point2) -> Bool { abs(point.x) <= coordinateLimit && abs(point.y) <= coordinateLimit }
}

public extension StringProtocol {
    /// Validate the canonical spelling without allocating a UUID and two formatted strings.
    var isLowercaseUUID: Bool {
        var text = String(self)
        return text.withUTF8 { bytes in
            guard bytes.count == 36 else { return false }
            for i in bytes.indices {
                let byte = bytes[i]
                switch i {
                case 8, 13, 18, 23: if byte != 45 { return false }
                default: if !(48...57).contains(byte) && !(97...102).contains(byte) { return false }
                }
            }
            return true
        }
    }
}

public struct CADID: Codable, Hashable, Sendable, Comparable, CustomStringConvertible {
    public let description: String
    public init() { self.init(uuid: UUID()) }
    init(uuid: UUID) { description = uuid.uuidString.lowercased() }
    public init(from decoder: Decoder) throws {
        try self.init(validating: decoder.singleValueContainer().decode(String.self))
    }
    public init(validating value: String) throws {
        guard value.isLowercaseUUID else { throw SketchError.invalid("Expected a lowercase UUID.") }
        description = value
    }
    public func encode(to encoder: Encoder) throws { var v = encoder.singleValueContainer(); try v.encode(description) }
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.description < rhs.description }
    func ref(_ role: SketchRef.Role) -> SketchRef { SketchRef(self, role) }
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
        let b = middle - start, c = end - start, left = b.x * c.y, right = b.y * c.x
        let determinant = 2 * (left - right), roundoff = 8 * Double.ulpOfOne * (abs(left) + abs(right))
        guard determinant.isFinite, abs(determinant) > roundoff else { throw SketchError.invalid("Arc points must not be collinear.") }
        let b2 = simd_length_squared(b), c2 = simd_length_squared(c)
        let center = start + Point2(c.y * b2 - b.y * c2, b.x * c2 - c.x * b2) / determinant
        let startAngle = atan2(start.y - center.y, start.x - center.x), endAngle = atan2(end.y - center.y, end.x - center.x)
        let sweep = determinant > 0 ? positiveAngle(endAngle - startAngle) : -positiveAngle(startAngle - endAngle)
        guard sweep.isFinite, sweep != 0 else { throw SketchError.invalid("The arc endpoints coincide.") }
        return .arc(center: center, radius: simd_distance(center, start), startAngle: positiveAngle(startAngle), sweep: sweep)
    }

    public static func tangentArc(from start: Point2, toward direction: Point2, to end: Point2) throws -> Curve {
        let dirLen = hypot(direction.x, direction.y)
        guard dirLen.isFinite, dirLen > 0 else { throw SketchError.invalid("Choose a start endpoint with a defined tangent.") }
        let chord = end - start, chordLen = hypot(chord.x, chord.y)
        guard chordLen.isFinite, chordLen > 0 else { throw SketchError.invalid("Place the arc end at a different point from its start.") }
        let tangent = direction / dirLen, unitChord = chord / chordLen
        let left = tangent.x * unitChord.y, right = tangent.y * unitChord.x, sine = left - right
        guard abs(sine) > 8 * Double.ulpOfOne * (abs(left) + abs(right)) else { throw SketchError.invalid("Place the arc end off the tangent guide.") }
        let radius = chordLen / (2 * abs(sine))
        guard supportedRadiusRange.contains(radius) else { throw SketchError.invalid("Use a tangent arc radius between 0.001 and 100,000 mm.") }
        let sweep = 2 * atan2(sine, simd_dot(tangent, unitChord))
        guard abs(sweep) > 0, abs(sweep) < 2 * .pi else { throw SketchError.invalid("The tangent arc must turn less than a full circle.") }
        let outward = (sine > 0 ? 1.0 : -1.0) * Point2(tangent.y, -tangent.x)
        return .arc(center: start - radius * outward, radius: radius, startAngle: positiveAngle(atan2(outward.y, outward.x)), sweep: sweep)
    }

    public static func positiveAngle(_ radians: Double) -> Double {
        let turn = 2 * Double.pi, angle = radians.truncatingRemainder(dividingBy: turn)
        let positive = angle < 0 ? angle + turn : angle
        return positive >= turn ? 0 : positive
    }

    public func point(_ role: SketchRef.Role) -> Point2? {
        switch (self, role) {
        case (.point(let p), .point): p
        case (.line(let a, _), .start), (.spline(let a, _, _, _), .start): a
        case (.line(_, let b), .end), (.spline(_, _, _, let b), .end): b
        case (.circle(let c, _), .center), (.arc(let c, _, _, _), .center): c
        case (.arc(let c, let r, let a, _), .start): c + r * SketchGeometry2D.unitDirection(a)
        case (.arc(let c, let r, let a, let s), .end): c + r * SketchGeometry2D.unitDirection(a + s)
        case (.spline(_, let b, _, _), .control1): b
        case (.spline(_, _, let c, _), .control2): c
        default: nil
        }
    }

    public func tangentAwayFromEndpoint(_ role: SketchRef.Role) -> Point2? {
        guard role.isEndpoint else { return nil }
        let isStart = role == .start, tangent: Point2
        switch self {
        case .line(let start, let end): tangent = isStart ? end - start : start - end
        case .arc(_, _, let start, let sweep):
            tangent = (isStart == (sweep > 0) ? 1 : -1) * SketchGeometry2D.perp(SketchGeometry2D.unitDirection(isStart ? start : start + sweep))
        case .spline(let start, let c1, let c2, let end): tangent = isStart ? c1 - start : c2 - end
        case .point, .circle: return nil
        }
        let length = simd_length(tangent)
        return length.isFinite && length > 0 ? tangent / length : nil
    }

    public var radius: Double? { switch self { case .circle(_, let r), .arc(_, let r, _, _): r; default: nil } }

    func transformed(point: (Point2) -> Point2, arcAngle: (Double) -> Double = { $0 },
                     sweepSign: Double = 1, radiusScale: Double = 1) -> Curve {
        switch self {
        case .point(let p): .point(point(p))
        case .line(let a, let b): .line(point(a), point(b))
        case .circle(let c, let r): .circle(center: point(c), radius: r * radiusScale)
        case .arc(let c, let r, let a, let s): .arc(center: point(c), radius: r * radiusScale, startAngle: arcAngle(a), sweep: sweepSign * s)
        case .spline(let a, let b, let c, let d): .spline(start: point(a), control1: point(b), control2: point(c), end: point(d))
        }
    }

    public func translated(by offset: Point2) -> Curve { transformed { $0 + offset } }
    public var lineMidpoint: Point2? { if case .line(let a, let b) = self { return (a + b) * 0.5 }; return nil }
    func fixPointLocation(_ role: SketchRef.Role) -> Point2? { role == .entity ? lineMidpoint : point(role) }

    public func distance(to p: Point2, splineDeviation: Double = 0.001) -> Double {
        switch self {
        case .point(let position): return simd_distance(position, p)
        case .line(let a, let b): return SketchGeometry2D.distanceToSegment(p, a, b)
        case .circle(let center, let r): return abs(simd_distance(p, center) - r)
        case .arc(let center, let r, let start, let sweep):
            let delta = p - center, bearing = atan2(delta.y, delta.x)
            if Self.positiveAngle(sweep >= 0 ? bearing - start : start - bearing) <= abs(sweep) { return abs(simd_length(delta) - r) }
            return min(simd_distance(p, center + r * SketchGeometry2D.unitDirection(start)),
                       simd_distance(p, center + r * SketchGeometry2D.unitDirection(start + sweep)))
        case .spline:
            guard let pts = splinePoints(maximumDeviation: splineDeviation) else { return .infinity }
            return zip(pts, pts.dropFirst()).reduce(Double.infinity) { min($0, SketchGeometry2D.distanceToSegment(p, $1.0, $1.1)) }
        }
    }

    public var points: [Point2] {
        switch self {
        case .point(let p): [p]
        case .line(let a, let b): [a, b]
        case .circle(let c, let r): Self.sample(c, r, 0, 2 * .pi)
        case .arc(let c, let r, let start, let sweep): Self.sample(c, r, start, sweep)
        case .spline(let a, let b, let c, let d):
            (0...64).map {
                let t = Double($0) / 64, r = 1 - t
                return a * (r * r * r) + b * (3 * r * r * t) + c * (3 * r * t * t) + d * (t * t * t)
            }
        }
    }

    typealias CubicControlPoints = (a: Point2, b: Point2, c: Point2, d: Point2)

    static func splitCubic(_ a: Point2, _ b: Point2, _ c: Point2, _ d: Point2, at parameter: Double = 0.5)
        -> (CubicControlPoints, CubicControlPoints) {
        func mix(_ p: Point2, _ q: Point2) -> Point2 { p + (q - p) * parameter }
        let ab = mix(a, b), bc = mix(b, c), cd = mix(c, d), left = mix(ab, bc), right = mix(bc, cd), mid = mix(left, right)
        return ((a, ab, left, mid), (mid, right, cd, d))
    }

    public func splinePoints(maximumDeviation: Double) -> [Point2]? {
        guard case .spline(let a, let b, let c, let d) = self else { return nil }
        let tol = maximumDeviation.isFinite && maximumDeviation > 0 ? maximumDeviation : 0.001
        var pts = [a]
        func subdivide(_ a: Point2, _ b: Point2, _ c: Point2, _ d: Point2, depth: Int) {
            if depth == 12 || (SketchGeometry2D.distanceToSegment(b, a, d) <= tol && SketchGeometry2D.distanceToSegment(c, a, d) <= tol) {
                pts.append(d); return
            }
            let (first, second) = Self.splitCubic(a, b, c, d)
            subdivide(first.a, first.b, first.c, first.d, depth: depth + 1)
            subdivide(second.a, second.b, second.c, second.d, depth: depth + 1)
        }
        subdivide(a, b, c, d, depth: 0)
        return pts
    }

    private static func sample(_ center: Point2, _ radius: Double, _ start: Double, _ sweep: Double) -> [Point2] {
        (0...64).map { center + radius * SketchGeometry2D.unitDirection(start + sweep * Double($0) / 64) }
    }

    public var isValid: Bool { isValid(in: .datum) }

    public func isValid(in coordinates: SketchCoordinateSpace) -> Bool {
        switch self {
        case .point(let p): return coordinates.contains(p)
        case .line(let a, let b):
            guard coordinates.contains(a), coordinates.contains(b) else { return false }
            let delta = b - a, length = simd_length(delta), minimum = SketchConstraint.linearDimensionRange.lowerBound
            if length >= minimum { return true }
            guard length > 0 else { return false }
            let spacing = Point2(max(a.x.ulp, b.x.ulp), max(a.y.ulp, b.y.ulp))
            return length + 2 * simd_dot(simd_abs(delta) / length, spacing) >= minimum
        case .circle(let c, let r): return coordinates.contains(c) && Self.supportedRadiusRange.contains(r)
        case .arc(let c, let r, let angle, let sweep):
            return coordinates.contains(c) && Self.supportedRadiusRange.contains(r) && angle.isFinite && abs(sweep) > 0 && abs(sweep) < 2 * .pi
        case .spline(let a, let b, let c, let d):
            return coordinates.contains(b) && coordinates.contains(c) && Curve.line(a, d).isValid(in: coordinates)
        }
    }

    var boundingBox: AABB2D {
        switch self {
        case .point(let p): AABB2D(low: p, high: p)
        case .line(let a, let b): AABB2D(a, b)
        case .circle(let c, let r), .arc(let c, let r, _, _): AABB2D(center: c, radius: r)
        case .spline(let a, let b, let c, let d):
            AABB2D(low: simd_min(simd_min(a, b), simd_min(c, d)), high: simd_max(simd_max(a, b), simd_max(c, d)))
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
    func ref(_ role: SketchRef.Role) -> SketchRef { SketchRef(id, role) }

    private static let keysByKind: [Curve.Kind: Set<String>] = [
        .point: ["id", "kind", "construction", "position"],
        .line: ["id", "kind", "construction", "start", "end"],
        .circle: ["id", "kind", "construction", "center", "radius"],
        .arc: ["id", "kind", "construction", "center", "radius", "startAngle", "sweep"],
        .spline: ["id", "kind", "construction", "start", "control1", "control2", "end"]
    ]

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        id = try object.field("id"); construction = try object.field("construction")
        let kind: Curve.Kind = try object.field("kind")
        try object.requireKeys(Self.keysByKind[kind]!)
        switch kind {
        case .point: curve = .point(try object.field("position"))
        case .line: curve = .line(try object.field("start"), try object.field("end"))
        case .circle: curve = .circle(center: try object.field("center"), radius: try object.field("radius"))
        case .arc:
            let angle: Double = try object.field("startAngle")
            guard (0..<(2 * .pi)).contains(angle) else { throw SketchError.invalid("Invalid arc start angle.") }
            curve = .arc(center: try object.field("center"), radius: try object.field("radius"),
                         startAngle: angle, sweep: try object.field("sweep"))
        case .spline:
            curve = .spline(start: try object.field("start"), control1: try object.field("control1"),
                            control2: try object.field("control2"), end: try object.field("end"))
        }
        guard curve.isValid(in: .planarFace) else { throw SketchError.invalid("Invalid sketch entity dimensions.") }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(id, forKey: "id"); try object.encode(curve.kind, forKey: "kind"); try object.encode(construction, forKey: "construction")
        switch curve {
        case .point(let p): try object.encode(p, forKey: "position")
        case .line(let a, let b): try object.encode(a, forKey: "start"); try object.encode(b, forKey: "end")
        case .circle(let c, let r): try object.encode(c, forKey: "center"); try object.encode(r, forKey: "radius")
        case .arc(let c, let r, let a, let s):
            try object.encode(c, forKey: "center"); try object.encode(r, forKey: "radius")
            try object.encode(Curve.positiveAngle(a), forKey: "startAngle"); try object.encode(s, forKey: "sweep")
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
        var oppositeEndpoint: Role { self == .start ? .end : .start }
    }
    public let entityId: CADID?
    public let role: Role
    public init(_ entityId: CADID, _ role: Role) { self.entityId = entityId; self.role = role }
    private init() { entityId = nil; role = .origin }
    public static let origin = SketchRef()

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["entityId", "role"])
        role = try object.field("role"); entityId = try object.optionalField("entityId")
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
            case .equalLength: "Equal Length"; case .equalRadius: "Equal Radius"; case .fixPoint: "Fix Point"
            case .tangentInside: "Internal Tangent"; case .tangentAtJoin: "Tangent at Join"
            case .horizontalAlignment: "Horizontal Alignment"; case .verticalAlignment: "Vertical Alignment"
            case .horizontalDistance: "Horizontal Distance"; case .verticalDistance: "Vertical Distance"
            case .pointOnCurve: "Point on Curve"; case .symmetricPoints: "Symmetric"; case .lockCurve: "Projected Curve"
            default: rawValue.capitalized
            }
        }
        public var hasScalar: Bool { [.distance, .length, .radius, .angle, .horizontalDistance, .verticalDistance].contains(self) }
        public var distanceAxis: Int? { switch self { case .horizontalDistance: 0; case .verticalDistance: 1; default: nil } }

        fileprivate var pairedAxisConstraint: Self? {
            switch self {
            case .horizontalDistance: .verticalAlignment; case .verticalDistance: .horizontalAlignment
            case .horizontalAlignment: .verticalDistance; case .verticalAlignment: .horizontalDistance
            default: nil
            }
        }
        fileprivate var swappedAxes: Self? {
            switch self {
            case .horizontal: .vertical; case .vertical: .horizontal
            case .horizontalAlignment: .verticalAlignment; case .verticalAlignment: .horizontalAlignment
            case .horizontalDistance: .verticalDistance; case .verticalDistance: .horizontalDistance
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
        func validateScalar(_ value: Double) throws {
            guard value.isFinite else { throw SketchError.invalid("Enter a finite driving dimension.") }
            switch self {
            case .angle: guard value > 0 && value < 2 * .pi else { throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.") }
            case .radius: guard Curve.supportedRadiusRange.contains(value) else { throw SketchError.invalid("Enter a driving radius of at least 0.001 mm and at most 100,000 mm.") }
            case .horizontalDistance, .verticalDistance:
                guard SketchConstraint.axisDistanceRange.contains(value) else { throw SketchError.invalid("Enter a driving offset between −200,000 mm and 200,000 mm.") }
            default: guard SketchConstraint.linearDimensionRange.contains(value) else { throw SketchError.invalid("Enter a driving length of at least 0.001 mm and at most 200,000 mm.") }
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

    static func link(_ kind: Kind, _ refs: SketchRef...) -> Self { Self(kind, refs) }
    static func dim(_ kind: Kind, _ refs: SketchRef..., value: Double) -> Self { Self(kind, refs, .scalar(value)) }
    static func fix(_ ref: SketchRef, at point: Point2) -> Self { Self(.fixPoint, [ref], .point(point)) }

    static func supportsTangentJoin(_ first: Curve.Kind, _ second: Curve.Kind) -> Bool {
        [.line, .arc, .spline].contains(first) && [.line, .arc, .spline].contains(second)
    }
    static func validSymmetricPointReferences(_ refs: [SketchRef]) -> Bool {
        guard refs.count == 3, refs[0] != refs[1], refs[2].role == .entity, let axis = refs[2].entityId else { return false }
        return refs.prefix(2).allSatisfy { $0.role == .origin ? $0 == .origin : ($0.role != .entity && $0.entityId != nil && $0.entityId != axis) }
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        id = try object.field("id"); kind = try object.field("kind"); refs = try object.field("refs")
        if kind.hasScalar { value = .scalar(try object.field("value")); try object.requireKeys(["id", "kind", "refs", "value"]) }
        else if kind == .fixPoint { value = .point(try object.field("value")); try object.requireKeys(["id", "kind", "refs", "value"]) }
        else { try object.requireKeys(["id", "kind", "refs"]) }
        if kind == .lockCurve, refs.count != 1 || refs[0].role != .entity {
            throw SketchError.invalid("A projected curve constraint requires one entity reference.")
        }
        if kind == .tangentAtJoin, refs.count != 2 || !refs.allSatisfy({ $0.role.isEndpoint }) || refs[0].entityId == refs[1].entityId {
            throw SketchError.invalid("Tangent at Join requires endpoints on two different curves.")
        }
        if kind == .pointOnCurve, refs.count != 2 || refs[0].role == .entity || refs[1].role != .entity || refs[0].entityId == refs[1].entityId {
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
        case .scalar(let v): try object.encode(v, forKey: "value")
        case .point(let p): try object.encode(p, forKey: "value")
        case nil: break
        }
    }
}

public enum SketchSnap: Equatable, Sendable {
    case point(SketchRef), midpoint(CADID)
    public func position(in draft: SketchDraft) -> Point2? {
        switch self { case .point(let r): draft.point(r); case .midpoint(let id): draft.entities.first { $0.id == id }?.curve.lineMidpoint }
    }
    public func constraint(for placedPoint: SketchRef) -> SketchConstraint {
        switch self { case .point(let r): .link(.coincident, placedPoint, r); case .midpoint(let id): .link(.midpoint, placedPoint, id.ref(.entity)) }
    }
}

public struct SketchDeletion: Equatable, Sendable {
    public let entityIDs: Set<CADID>, constraintIDs: Set<CADID>
    public let outlineIDs: Set<CADID>, patternIDs: Set<CADID>, mirrorIDs: Set<CADID>
}

// MARK: - SketchDraft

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

    public func point(_ ref: SketchRef) -> Point2? { ref.role == .origin ? .zero : entities.first { $0.id == ref.entityId }?.curve.point(ref.role) }

    @discardableResult public mutating func addPoint(_ position: Point2, id: CADID = CADID()) throws -> CADID {
        guard coordinateSpace.contains(position) else { throw SketchError.invalid("Choose a point within the sketch coordinate limits.") }
        guard !entities.contains(where: { $0.id == id }) else { throw SketchError.invalid("The sketch point ID is already used.") }
        entities.append(SketchEntity(.point(position), id: id)); return id
    }

    public func fixPointLocation(_ ref: SketchRef) -> Point2? {
        ref.role == .origin ? .zero : entities.first { $0.id == ref.entityId }?.curve.fixPointLocation(ref.role)
    }

    static func closedLoopCoincidences(_ ids: [CADID], tangent: Bool = false) -> [SketchConstraint] {
        guard ids.count > 1 else { return [] }
        let joins = ids.indices.map { SketchConstraint.link(.coincident, ids[$0].ref(.end), ids[($0 + 1) % ids.count].ref(.start)) }
        return tangent ? joins + joins.map { SketchConstraint(.tangentAtJoin, $0.refs) } : joins
    }

    private func requireNoProfileCoincidence(_ curves: [Curve], message: String) throws {
        guard !entities.contains(where: { e in e.contributesToProfile && curves.contains { $0.coincidesWithWholeCurve(e.curve) } }) else {
            throw SketchError.invalid(message)
        }
    }

    private static func angleGuideConstraints(base: SketchRef, origin: SketchRef, driven: SketchRef,
                                              equalTo: SketchRef, angle: Double) -> (bearing: SketchConstraint, links: [SketchConstraint]) {
        let bearing = SketchConstraint.dim(.angle, base, driven, value: angle)
        return (bearing, [bearing, .link(.horizontal, base), .link(.midpoint, origin, base), .link(.equalLength, base, equalTo)])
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
            guard ref.role == .entity, case .line(let a, let b) = curve else { return nil }; return b - a
        }
        let radii = zip(selection, curves).map { ref, curve in ref.role == .entity ? curve?.radius : nil }
        let locked = Set(constraints.compactMap { $0.kind == .lockCurve ? $0.refs.first?.entityId : nil })
        let centers: [SketchRef?] = zip(selection, curves).map { ref, curve in
            if ref == .origin { return ref }
            guard ref.role == .entity || ref.role == .center, curve?.radius != nil, let id = ref.entityId else { return nil }
            return id.ref(.center)
        }
        func duplicate(_ kind: SketchConstraint.Kind, _ refs: [SketchRef]) -> Bool {
            constraints.contains { existing in
                guard existing.kind == kind || existing.kind == kind.pairedAxisConstraint else { return false }
                let prior = kind == .concentric ? existing.refs.map { $0.entityId?.ref(.center) ?? .origin } : existing.refs
                return kind == .midpoint ? prior == refs : Set(prior) == Set(refs)
            }
        }
        return SketchConstraint.Kind.allCases.compactMap { kind in
            guard kind.referenceCount == selection.count else { return nil }
            var refs = selection, value: SketchConstraint.Value?
            switch kind {
            case .horizontal, .vertical, .length:
                guard let d = lines[0] else { return nil }
                if kind == .length { value = .scalar(simd_length(d)) }
            case .parallel, .perpendicular, .equalLength, .angle:
                guard let a = lines[0], let b = lines[1] else { return nil }
                if kind == .angle { value = .scalar(Curve.positiveAngle(atan2(b.y, b.x) - atan2(a.y, a.x))) }
            case .coincident, .distance:
                guard let a = points[0], let b = points[1] else { return nil }
                if kind == .coincident, let entity = refs[0].entityId, entity == refs[1].entityId { return nil }
                if kind == .distance { value = .scalar(simd_distance(a, b)) }
            case .horizontalAlignment, .verticalAlignment: guard points[0] != nil, points[1] != nil else { return nil }
            case .horizontalDistance, .verticalDistance:
                guard let a = points[0], let b = points[1], let axis = kind.distanceAxis else { return nil }
                value = .scalar(b[axis] - a[axis])
            case .midpoint:
                guard (points[0] != nil && lines[1] != nil) || (points[1] != nil && lines[0] != nil) else { return nil }
                if lines[0] != nil { refs.reverse() }
                guard refs[0].entityId != refs[1].entityId else { return nil }
            case .pointOnCurve:
                let cIdx = refs[0].role == .entity ? 0 : 1
                guard points[1 - cIdx] != nil, refs[cIdx].role == .entity, let c = curves[cIdx],
                      c.isProfileEdge, c.kind != .spline, refs[0].entityId != refs[1].entityId else { return nil }
                if cIdx == 0 { refs.reverse() }
            case .symmetricPoints:
                guard let axis = lines.firstIndex(where: { $0 != nil }), curves[axis]?.isValid(in: coordinateSpace) == true,
                      refs.indices.allSatisfy({ $0 == axis || points[$0] != nil }) else { return nil }
                refs.append(refs.remove(at: axis))
                guard SketchConstraint.validSymmetricPointReferences(refs) else { return nil }
            case .fixPoint:
                guard refs[0] != .origin, refs[0].entityId.map(locked.contains) != true,
                      let pos = curves[0]?.fixPointLocation(refs[0].role) else { return nil }
                value = .point(pos)
            case .radius:
                guard refs[0].entityId.map(locked.contains) != true, let r = radii[0] else { return nil }; value = .scalar(r)
            case .equalRadius: guard radii[0] != nil, radii[1] != nil else { return nil }
            case .concentric: guard let a = centers[0], let b = centers[1], a != b else { return nil }; refs = [a, b]
            case .tangent: guard radii[0] != nil && (radii[1] != nil || lines[1] != nil) || radii[1] != nil && lines[0] != nil else { return nil }
            case .tangentInside: guard radii[0] != nil, radii[1] != nil else { return nil }
            case .tangentAtJoin:
                guard let first = curves[0], let second = curves[1], refs[0].entityId != refs[1].entityId,
                      SketchConstraint.supportsTangentJoin(first.kind, second.kind) else { return nil }
                let candidates = refs.map { $0.role == .entity ? [$0.entityId!.ref(.start), $0.entityId!.ref(.end)] : [$0] }
                let joins = candidates[0].flatMap { a in candidates[1].compactMap { b -> [SketchRef]? in
                    first.tangentAwayFromEndpoint(a.role) != nil && second.tangentAwayFromEndpoint(b.role) != nil && duplicate(.coincident, [a, b]) ? [a, b] : nil
                } }
                guard joins.count == 1 else { return nil }; refs = joins[0]
            case .lockCurve: return nil
            }
            return duplicate(kind, refs) ? nil : ConstraintChoice(kind: kind, references: refs, currentValue: value)
        }
    }

    public var dimensionedRectangleDiagonal: (SketchRef, SketchRef)? {
        let lengths = Set(constraints.filter { $0.kind == .length }.compactMap { $0.refs.first?.entityId })
        let lines = entities.compactMap { e -> (CADID, Point2, Point2)? in
            guard !e.construction, case .line(let a, let b) = e.curve else { return nil }; return (e.id, a, b)
        }
        func segment(_ a: Point2, _ b: Point2, excluding: Set<CADID>) -> CADID? {
            lines.first { !excluding.contains($0.0) && ((SketchGeometry2D.near($0.1, a) && SketchGeometry2D.near($0.2, b))
                || (SketchGeometry2D.near($0.1, b) && SketchGeometry2D.near($0.2, a))) }?.0
        }
        for (h, corner, adjacent) in lines where lengths.contains(h) && abs(corner.y - adjacent.y) <= SketchSolver.linearTolerance {
            for (v, a, b) in lines where lengths.contains(v) && v != h && abs(a.x - b.x) <= SketchSolver.linearTolerance {
                let endsAtAdjacent = SketchGeometry2D.near(b, adjacent)
                guard endsAtAdjacent || SketchGeometry2D.near(a, adjacent) else { continue }
                let opposite = endsAtAdjacent ? a : b, fourth = Point2(corner.x, opposite.y), chosen: Set<CADID> = [h, v]
                guard let third = segment(opposite, fourth, excluding: chosen),
                      segment(fourth, corner, excluding: chosen.union([third])) != nil else { continue }
                return (h.ref(.start), v.ref(endsAtAdjacent ? .start : .end))
            }
        }
        return nil
    }

    public func deletion(for ids: Set<CADID>) -> SketchDeletion {
        let existing = Set(entities.lazy.map(\.id))
        var removed = ids.intersection(existing)
        guard !removed.isEmpty else { return SketchDeletion(entityIDs: [], constraintIDs: [], outlineIDs: [], patternIDs: [], mirrorIDs: []) }
        var outlines: Set<CADID> = [], patterns: Set<CADID> = [], mirrors: Set<CADID> = []
        func cascade<S: Sequence, O: Sequence>(_ id: CADID, sources: S, outputs: O, axis: CADID? = nil, into set: inout Set<CADID>)
            where S.Element == CADID, O.Element == CADID {
            guard (axis.map(removed.contains) ?? false) || !removed.isDisjoint(with: sources) || !removed.isDisjoint(with: outputs) else { return }
            set.insert(id); removed.formUnion(outputs.lazy.filter(existing.contains))
        }
        for link in outlineOffsets { cascade(link.id, sources: link.sourceIDs, outputs: link.outputIDs, into: &outlines) }
        for link in sketchPatterns { cascade(link.id, sources: link.sourceIDs, outputs: link.outputIDs, into: &patterns) }
        for link in mirrorLinks { cascade(link.id, sources: link.sourceIDs, outputs: link.outputIDs, axis: link.axisID, into: &mirrors) }
        let incident = constraints.lazy.filter { $0.refs.contains { $0.entityId.map(removed.contains) ?? false } }.map(\.id)
        return SketchDeletion(entityIDs: removed, constraintIDs: Set(incident), outlineIDs: outlines, patternIDs: patterns, mirrorIDs: mirrors)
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

    // MARK: - Precision Profile Builders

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
            constraints.append(SketchConstraint(.coincident, [id.ref(.end), ids[(index + 1) % 4].ref(.start)]))
            constraints.append(SketchConstraint(index % 2 == 0 ? .horizontal : .vertical, [id.ref(.entity)]))
        }
        for (position, snap) in [(a, attachingFirst), (b, attachingOpposite)] {
            if let snap, let index = corners.firstIndex(of: position) { constraints.append(snap.constraint(for: ids[index].ref(.start))) }
        }
        if dimensioned {
            constraints += [
                .fix(ids[0].ref(.start), at: low),
                .dim(.length, ids[0].ref(.entity), value: high.x - low.x),
                .dim(.length, ids[1].ref(.entity), value: high.y - low.y)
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

    @discardableResult
    public mutating func positionedRectangle(anchor: Point2, placement: RectanglePlacement,
                                             width: Double, height: Double, angle: Double? = nil) throws -> RectangleDimensions {
        if let angle { return try angledRectangle(anchor: anchor, placement: placement, width: width, height: height, angle: angle) }
        guard SketchConstraint.linearDimensionRange.contains(width), SketchConstraint.linearDimensionRange.contains(height) else {
            throw SketchError.invalid("Enter an overall width and height from 0.001 to 200,000 mm.")
        }
        let (lower, upper) = placement.bounds(at: anchor, size: Point2(width, height))
        let edges = try rectangle(lower, upper), opposite = edges[2].ref(.start)
        let position = appendRectangleAnchor(at: anchor, placement: placement, lower: (lower, edges[0].ref(.start)), upper: (upper, opposite, opposite))
        let w = SketchConstraint.dim(.length, edges[0].ref(.entity), value: width), h = SketchConstraint.dim(.length, edges[1].ref(.entity), value: height)
        constraints += [w, h]
        return RectangleDimensions(anchor: position, width: w.id, height: h.id, edgeIDs: edges, angle: nil)
    }

    func angledRectangleCurves(anchor: Point2, placement: RectanglePlacement, width: Double, height: Double, angle: Double,
                               baseline: Double, guideAlongWidth: Bool, clockwise: Bool) throws -> [Curve] {
        guard angle > 0, angle < 2 * .pi else { throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.") }
        guard SketchConstraint.linearDimensionRange.contains(width), SketchConstraint.linearDimensionRange.contains(height) else {
            throw SketchError.invalid("Enter an overall width and height from 0.001 to 200,000 mm.")
        }
        let rot = SketchRotation(angle: baseline + angle, pivot: .zero)
        let along = width * rot.x, across = (clockwise ? -height : height) * rot.y, half = (along + across) / 2
        let first = placement == .lowerLeft ? anchor : anchor - half, center = placement == .center ? anchor : anchor + half
        let opposite = center + half, corners = [first, first + along, opposite, first + across]
        let leg = ((guideAlongWidth ? width : height) / 2) * SketchRotation(angle: baseline, pivot: .zero).x
        let curves = corners.indices.map { Curve.line(corners[$0], corners[($0 + 1) % 4]) } + [.line(center - leg, center + leg), .line(first, opposite), .point(center)]
        guard curves.allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Place the entire rectangle and its angle guide within the sketch coordinate range.")
        }
        return curves
    }

    private mutating func angledRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                          height: Double, angle: Double) throws -> RectangleDimensions {
        let curves = try angledRectangleCurves(anchor: anchor, placement: placement, width: width, height: height, angle: angle,
                                               baseline: 0, guideAlongWidth: width <= height, clockwise: false)
        try requireNoProfileCoincidence(Array(curves.prefix(4)), message: "A rectangle edge would coincide with an existing profile curve.")
        let edges = curves.prefix(4).map { SketchEntity($0) }, guides = curves.dropFirst(4).map { SketchEntity($0, construction: true) }
        let guide = guides[0], diagonal = guides[1], point = guides[2]
        let first = edges[0].ref(.start), center = point.wholeReference, sides = edges.map(\.wholeReference), ids = edges.map(\.id)
        let fixed = SketchConstraint.fix(placement == .center ? center : first, at: anchor)
        let span = SketchConstraint.dim(.length, sides[0], value: width), rise = SketchConstraint.dim(.length, sides[1], value: height)
        let bearing = SketchConstraint.dim(.angle, guide.wholeReference, sides[0], value: angle)
        entities += edges + guides
        constraints += Self.closedLoopCoincidences(ids) + [
            fixed, span, rise, bearing,
            .link(.parallel, sides[0], sides[2]), .link(.parallel, sides[1], sides[3]), .link(.perpendicular, sides[0], sides[1]),
            .link(.horizontal, guide.wholeReference), .link(.equalLength, guide.wholeReference, sides[width <= height ? 0 : 1]),
            .link(.coincident, first, diagonal.ref(.start)), .link(.coincident, ids[2].ref(.start), diagonal.ref(.end)),
            .link(.midpoint, center, diagonal.wholeReference), .link(.midpoint, center, guide.wholeReference)
        ]
        return RectangleDimensions(anchor: fixed.id, width: span.id, height: rise.id, edgeIDs: ids, angle: bearing.id)
    }

    private mutating func appendRectangleAnchor(at anchor: Point2, placement: RectanglePlacement,
                                                lower: (position: Point2, corner: SketchRef),
                                                upper: (position: Point2, x: SketchRef, y: SketchRef)) -> CADID {
        var reference = lower.corner
        if placement == .center {
            let diagonal = SketchEntity(.line(lower.position, upper.position), construction: true)
            reference = diagonal.ref(.entity); let end = diagonal.ref(.end)
            entities.append(diagonal)
            constraints += [.link(.coincident, diagonal.ref(.start), lower.corner),
                            .link(.verticalAlignment, end, upper.x), .link(.horizontalAlignment, end, upper.y)]
        }
        let fixed = SketchConstraint.fix(reference, at: anchor)
        constraints.append(fixed); return fixed.id
    }

    @discardableResult
    public mutating func positionedCircle(center: Point2, radius: Double) throws -> CADID {
        let circle = SketchEntity(.circle(center: center, radius: radius))
        guard circle.curve.isValid(in: coordinateSpace) else { throw SketchError.invalid("Enter a valid circle center and diameter.") }
        entities.append(circle)
        constraints += [.fix(circle.ref(.center), at: center), .dim(.radius, circle.ref(.entity), value: radius)]
        return circle.id
    }

    public struct RoundedRectangleDimensions: Equatable, Sendable {
        public let anchor: CADID, width: CADID, height: CADID, radius: CADID, edgeIDs: [CADID]
        public let angle: CADID?
    }

    @discardableResult
    public mutating func positionedRoundedRectangle(lowerLeft: Point2, width: Double, height: Double, radius: Double) throws -> RoundedRectangleDimensions {
        try positionedRoundedRectangle(anchor: lowerLeft, placement: .lowerLeft, width: width, height: height, radius: radius)
    }

    @discardableResult
    public mutating func positionedRoundedRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                                    height: Double, radius: Double, angle: Double? = nil) throws -> RoundedRectangleDimensions {
        if let angle { return try angledRoundedRectangle(anchor: anchor, placement: placement, width: width, height: height, radius: radius, angle: angle) }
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
        let centers = [Point2(upperRight.x - radius, lowerLeft.y + radius), upperRight - Point2(repeating: radius),
                       Point2(lowerLeft.x + radius, upperRight.y - radius), lowerLeft + Point2(repeating: radius)]
        let corners = centers.enumerated().map { i, c in SketchEntity(.arc(center: c, radius: radius, startAngle: Curve.positiveAngle(Double(i - 1) * .pi / 2), sweep: .pi / 2)) }
        let radial = [Point2(0, -radius), Point2(radius, 0), Point2(0, radius), Point2(-radius, 0)]
        let sides = centers.indices.map { SketchEntity(.line(centers[($0 + 3) % 4] + radial[$0], centers[$0] + radial[$0])) }
        let profile = zip(sides, corners).flatMap { [$0.0, $0.1] }
        guard sides.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Leave at least 0.001 mm of straight edge between adjacent rounded corners.")
        }
        guard (corners + [widthGuide, heightGuide]).allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The rounded rectangle dimensions are too small for its sketch coordinates.")
        }
        try requireNoProfileCoincidence(profile.map(\.curve), message: "A rounded rectangle edge would coincide with an existing profile curve.")

        let origin = widthGuide.ref(.start), right = widthGuide.ref(.end), top = heightGuide.ref(.end)
        let widthLine = widthGuide.ref(.entity), heightLine = heightGuide.ref(.entity), firstArc = corners[0].ref(.entity)
        let w = SketchConstraint.dim(.length, widthLine, value: width), h = SketchConstraint.dim(.length, heightLine, value: height)
        let r = SketchConstraint.dim(.radius, firstArc, value: radius)
        var additions = [w, h, r, .link(.horizontal, widthLine), .link(.vertical, heightLine), .link(.coincident, origin, heightGuide.ref(.start))]
        let supporting = [origin, right, top, origin]
        for i in sides.indices {
            let start = sides[i].ref(.start), end = sides[i].ref(.end)
            let prev = [corners[(i + 3) % 4].ref(.end), start], next = [end, corners[i].ref(.start)]
            let align: SketchConstraint.Kind = i.isMultiple(of: 2) ? .horizontalAlignment : .verticalAlignment
            additions += [.link(align, start, supporting[i]), .link(align, end, supporting[i]),
                          SketchConstraint(.coincident, prev), SketchConstraint(.tangentAtJoin, prev),
                          SketchConstraint(.coincident, next), SketchConstraint(.tangentAtJoin, next)]
            if i > 0 { additions.append(.link(.equalRadius, firstArc, corners[i].ref(.entity))) }
        }
        entities += profile + [widthGuide, heightGuide]
        let position = appendRectangleAnchor(at: anchor, placement: placement, lower: (lowerLeft, origin), upper: (upperRight, right, top))
        constraints += additions
        return RoundedRectangleDimensions(anchor: position, width: w.id, height: h.id, radius: r.id, edgeIDs: profile.map(\.id), angle: nil)
    }

    func roundedRectangleProfile(frame: [Curve], width: Double, height: Double, radius: Double, bearing: Double, clockwise: Bool) throws -> [Curve] {
        guard Curve.supportedRadiusRange.contains(radius) else { throw SketchError.invalid("Enter a corner radius from 0.001 to 100,000 mm.") }
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard min(width, height) >= 2 * radius + minimum else {
            throw SketchError.invalid("Leave at least 0.001 mm of straight edge between adjacent rounded corners.")
        }
        let rot = SketchRotation(angle: bearing, pivot: .zero), up = clockwise ? -rot.y : rot.y
        let dirs = [rot.x, up, -rot.x, -up], turn = (clockwise ? -1.0 : 1.0) * .pi / 2
        var curves: [Curve] = []
        for i in 0..<4 {
            guard case .line(let a, let b) = frame[i] else { throw SketchError.invalid("Missing rectangle guide.") }
            let half = max(minimum, (i.isMultiple(of: 2) ? width : height) - 2 * radius) / 2
            let mid = (a + b) / 2, span = half * dirs[i]
            curves += [.line(mid - span, mid + span),
                       .arc(center: mid + span + radius * dirs[(i + 1) % 4], radius: radius, startAngle: Curve.positiveAngle(bearing + Double(i - 1) * turn), sweep: turn)]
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
        let curves = try roundedRectangleProfile(frame: frame.entities.map(\.curve), width: width, height: height, radius: radius, bearing: angle, clockwise: false)
        try requireNoProfileCoincidence(curves, message: "A rounded rectangle edge would coincide with an existing profile curve.")
        let profile = curves.map { SketchEntity($0) }, ids = profile.map(\.id), first = profile[1].wholeReference
        let drivingRadius = SketchConstraint.dim(.radius, first, value: radius)
        var links = Self.closedLoopCoincidences(ids, tangent: true)
        for i in box.edgeIDs.indices {
            let guide = box.edgeIDs[i].ref(.entity)
            links += [.link(.parallel, profile[2 * i].wholeReference, guide), .link(.pointOnCurve, ids[2 * i].ref(.start), guide)]
            if i > 0 { links.append(.link(.equalRadius, first, profile[2 * i + 1].wholeReference)) }
        }
        entities += profile + frame.entities; constraints += frame.constraints + [drivingRadius] + links
        return RoundedRectangleDimensions(anchor: box.anchor, width: box.width, height: box.height, radius: drivingRadius.id, edgeIDs: ids, angle: box.angle)
    }

    func relievedRectangleCurves(anchor: Point2, placement: RectanglePlacement, width: Double, height: Double,
                                 radius: Double, bearing: Double, clockwise: Bool, tBoneAxis: SlotAxis?) throws -> [Curve] {
        guard SketchConstraint.linearDimensionRange.contains(width), SketchConstraint.linearDimensionRange.contains(height),
              Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Use nominal dimensions from 0.001 to 200,000 mm and a cutter radius from 0.001 to 100,000 mm.")
        }
        let minimum = SketchConstraint.linearDimensionRange.lowerBound, trimX: Double, trimY: Double
        if let axis = tBoneAxis {
            guard (axis == .horizontal ? width : height) >= 2 * radius else {
                throw SketchError.invalid("The cutter diameter must fit between the opposite walls of the T-bone pocket.")
            }
            trimX = axis == .horizontal ? 0 : 2 * radius; trimY = axis == .vertical ? 0 : 2 * radius
        } else { trimX = sqrt(2.0) * radius; trimY = trimX }
        guard width >= 2 * trimX + minimum, height >= 2 * trimY + minimum else {
            throw SketchError.invalid("Leave at least 0.001 mm of straight edge between adjacent corner reliefs.")
        }
        let frame = SketchRotation(angle: bearing, pivot: .zero), x = frame.x, y = clockwise ? -frame.y : frame.y
        let dirs = [x, y, -x, -y], diagonal = width * x + height * y
        let origin = placement == .center ? anchor - diagonal / 2 : anchor
        let corners = [origin, origin + width * x, origin + diagonal, origin + height * y]
        var profile: [Curve] = [], guides: [Curve] = []
        for i in 0..<4 {
            let u = dirs[i], v = dirs[(i + 1) % 4], corner = corners[(i + 1) % 4], mid = (corners[i] + corner) / 2
            let trim = i.isMultiple(of: 2) ? trimX : trimY
            let half = (max(minimum, (i.isMultiple(of: 2) ? width : height) - 2 * trim) / 2) * u
            let center: Point2, radial: Point2
            if tBoneAxis != nil { center = corner + radius * (trim == 0 ? v : -u); radial = trim == 0 ? -v : -u }
            else {
                center = corner + (trim / 2) * (v - u); radial = -u - v
                guides += [.line(corner, corner - trim * u), .line(corner, corner + trim * v)]
            }
            profile += [.line(mid - half, mid + half),
                        .arc(center: center, radius: radius, startAngle: Curve.positiveAngle(atan2(radial.y, radial.x)), sweep: clockwise ? -.pi : .pi)]
        }
        if placement == .center { guides.append(.line(origin, corners[2])) }
        let curves = profile + guides
        guard curves.allSatisfy({ $0.isValid(in: coordinateSpace) }), profile.allSatisfy(arcExtremaFit) else {
            throw SketchError.invalid("Place the entire pocket, including the cutter reliefs, within the sketch coordinate range.")
        }
        return curves
    }

    static func dogboneLinks(_ profile: [CADID], _ legs: [CADID], vertical: Bool) -> [(SketchConstraint.Kind, [SketchRef])] {
        var links: [(SketchConstraint.Kind, [SketchRef])] = []
        let first = profile[1].ref(.entity)
        for i in stride(from: 0, to: 8, by: 2) {
            let side = profile[i], arc = profile[i + 1], a = legs[i], b = legs[i + 1]
            let alongY = i.isMultiple(of: 4) == vertical, axis: SketchConstraint.Kind = alongY ? .vertical : .horizontal
            links += [(axis, [side.ref(.entity)]), (axis, [a.ref(.entity)]), (alongY ? .horizontal : .vertical, [b.ref(.entity)]),
                      (.coincident, [side.ref(.end), arc.ref(.start)]), (.coincident, [arc.ref(.end), profile[(i + 2) % 8].ref(.start)]),
                      (.coincident, [arc.ref(.start), a.ref(.end)]), (.coincident, [arc.ref(.end), b.ref(.end)]),
                      (.coincident, [b.ref(.start), a.ref(.start)]),
                      (.equalLength, [a.ref(.entity), b.ref(.entity)]), (.pointOnCurve, [a.ref(.start), arc.ref(.entity)])]
            if i > 0 { links.append((.equalRadius, [first, arc.ref(.entity)])) }
        }
        return links
    }

    static func tBoneLinks(_ profile: [CADID], axis: SlotAxis, vertical: Bool) -> [(SketchConstraint.Kind, [SketchRef])] {
        var links: [(SketchConstraint.Kind, [SketchRef])] = []
        let align: SketchConstraint.Kind = (axis == .horizontal) == vertical ? .horizontalAlignment : .verticalAlignment
        for i in stride(from: 0, to: 8, by: 2) {
            let arc = profile[i + 1], center = arc.ref(.center)
            links += [(i.isMultiple(of: 4) == vertical ? .vertical : .horizontal, [profile[i].ref(.entity)]),
                      (.coincident, [profile[i].ref(.end), arc.ref(.start)]), (.coincident, [arc.ref(.end), profile[(i + 2) % 8].ref(.start)]),
                      (align, [center, arc.ref(.start)]), (align, [center, arc.ref(.end)])]
            if i > 0 { links.append((.equalRadius, [profile[1].ref(.entity), arc.ref(.entity)])) }
        }
        return links
    }

    static func reliefCorners(_ profile: [CADID], _ guides: [CADID], tBoneAxis: SlotAxis?) -> [SketchRef] {
        tBoneAxis.map { ($0 == .horizontal ? [0, 1, 4, 5] : [7, 2, 3, 6]).map { profile[$0].ref(.start) } }
            ?? [6, 0, 2, 4].map { guides[$0].ref(.start) }
    }

    @discardableResult
    public mutating func positionedDogboneRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                                    height: Double, radius: Double) throws -> RoundedRectangleDimensions {
        try appendRelievedRectangle(anchor: anchor, placement: placement, width: width, height: height, radius: radius, tBoneAxis: nil)
    }

    @discardableResult
    public mutating func positionedTBoneRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                                  height: Double, radius: Double, axis: SlotAxis) throws -> RoundedRectangleDimensions {
        try appendRelievedRectangle(anchor: anchor, placement: placement, width: width, height: height, radius: radius, tBoneAxis: axis)
    }

    private mutating func appendRelievedRectangle(anchor: Point2, placement: RectanglePlacement, width: Double,
                                                  height: Double, radius: Double, tBoneAxis: SlotAxis?) throws -> RoundedRectangleDimensions {
        let curves = try relievedRectangleCurves(anchor: anchor, placement: placement, width: width, height: height,
                                                 radius: radius, bearing: 0, clockwise: false, tBoneAxis: tBoneAxis)
        try requireNoProfileCoincidence(Array(curves.prefix(8)), message: "A pocket edge would coincide with an existing profile curve.")
        let profile = curves.prefix(8).map { SketchEntity($0) }, guides = curves.dropFirst(8).map { SketchEntity($0, construction: true) }
        let ids = profile.map(\.id), legs = guides.map(\.id), corners = Self.reliefCorners(ids, legs, tBoneAxis: tBoneAxis), origin = corners[0]
        var reference = origin
        if placement == .center, let diagonal = guides.last {
            reference = diagonal.wholeReference
            constraints += [.link(.coincident, origin, diagonal.ref(.start)), .link(.coincident, corners[2], diagonal.ref(.end))]
        }
        let fixed = SketchConstraint.fix(reference, at: anchor), span = SketchConstraint.dim(.distance, origin, corners[1], value: width)
        let rise = SketchConstraint.dim(.distance, origin, corners[3], value: height), relief = SketchConstraint.dim(.radius, profile[1].wholeReference, value: radius)
        entities += profile + guides
        let links = tBoneAxis.map { Self.tBoneLinks(ids, axis: $0, vertical: false) } ?? Self.dogboneLinks(ids, legs, vertical: false)
        constraints += [fixed, span, rise, relief] + links.map { SketchConstraint($0.0, $0.1) }
        return RoundedRectangleDimensions(anchor: fixed.id, width: span.id, height: rise.id, radius: relief.id, edgeIDs: ids, angle: nil)
    }

    public enum PolygonOrientation: String, CaseIterable, Sendable { case flatBottom = "Flat bottom", vertexRight = "Vertex right" }
    public static let polygonSideRange = 3...16
    public struct PolygonDimensions: Equatable, Sendable { public let anchor: CADID, radius: CADID, edgeIDs: [CADID]; public let angle: CADID? }

    @discardableResult
    public mutating func positionedRegularPolygon(center: Point2, radius: Double, sides: Int, orientation: PolygonOrientation) throws -> PolygonDimensions {
        try appendRegularPolygon(center: center, radius: radius, sides: sides, flatBottom: orientation == .flatBottom, angle: nil)
    }

    @discardableResult
    public mutating func positionedRegularPolygon(center: Point2, radius: Double, sides: Int, angle: Double) throws -> PolygonDimensions {
        try appendRegularPolygon(center: center, radius: radius, sides: sides, flatBottom: false, angle: angle)
    }

    func regularPolygonCurves(center: Point2, radius: Double, sides: Int, flatBottom: Bool = false, angle: Double?,
                              baseline: Double = 0, clockwise: Bool = false) throws -> [Curve] {
        guard Self.polygonSideRange.contains(sides) else { throw SketchError.invalid("Enter a polygon side count from 3 to 16.") }
        guard Curve.supportedRadiusRange.contains(radius), coordinateSpace.contains(center) else {
            throw SketchError.invalid("Enter a valid polygon center and radius.")
        }
        if let angle, !(angle > 0 && angle < 2 * .pi) { throw SketchError.invalid("Enter a first vertex angle greater than 0° and less than 360°.") }
        let inc = (clockwise ? -2 : 2) * Double.pi / Double(sides), startAngle = flatBottom ? -(Double.pi + inc) / 2 : baseline + (angle ?? 0)
        let verts = (0..<sides).map { center + radius * SketchGeometry2D.unitDirection(startAngle + Double($0) * inc) }
        var curves = verts.indices.map { Curve.line(verts[$0], verts[($0 + 1) % sides]) } + verts.map { Curve.line(center, $0) }
        if angle != nil {
            let leg = (radius / 2) * SketchRotation(angle: baseline, pivot: .zero).x
            curves.append(.line(center - leg, center + leg))
        }
        guard curves.allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Keep the polygon inside the sketch coordinate range and each side at least 0.001 mm long.")
        }
        return curves
    }

    private mutating func appendRegularPolygon(center: Point2, radius: Double, sides: Int, flatBottom: Bool, angle: Double?) throws -> PolygonDimensions {
        let curves = try regularPolygonCurves(center: center, radius: radius, sides: sides, flatBottom: flatBottom, angle: angle)
        let edges = curves.prefix(sides).map { SketchEntity($0) }, spokes = curves.dropFirst(sides).map { SketchEntity($0, construction: true) }
        let edgeIDs = edges.map(\.id), centerRef = spokes[0].ref(.start), firstSpoke = spokes[0].ref(.entity)
        let anchor = SketchConstraint.fix(centerRef, at: center), drivingRadius = SketchConstraint.dim(.length, firstSpoke, value: radius)
        var additions = [anchor, drivingRadius], angleID: CADID?
        if let angle {
            try requireNoProfileCoincidence(Array(curves.prefix(sides)), message: "A polygon edge would coincide with an existing profile curve.")
            let guided = Self.angleGuideConstraints(base: spokes[sides].wholeReference, origin: centerRef, driven: firstSpoke, equalTo: firstSpoke, angle: angle)
            angleID = guided.bearing.id; additions += guided.links
        } else { additions.append(.link(.horizontal, flatBottom ? edges[0].wholeReference : firstSpoke)) }
        additions += Self.closedLoopCoincidences(edgeIDs)
        let increment = 2 * Double.pi / Double(sides)
        for i in edges.indices {
            let spoke = spokes[i].id
            additions.append(.link(.coincident, spoke.ref(.end), edgeIDs[i].ref(.start)))
            if i > 0 {
                let ref = spoke.ref(.entity)
                additions += [.link(.coincident, centerRef, spoke.ref(.start)), .link(.equalLength, firstSpoke, ref),
                              .dim(.angle, firstSpoke, ref, value: Double(i) * increment)]
            }
        }
        entities += edges + spokes; constraints += additions
        return PolygonDimensions(anchor: anchor.id, radius: drivingRadius.id, edgeIDs: edgeIDs, angle: angleID)
    }

    public enum SlotAxis: String, CaseIterable, Sendable { case horizontal = "Horizontal", vertical = "Vertical" }
    public struct SlotDimensions: Sendable { public let anchor: CADID, centerDistance: CADID, radius: CADID; public let angle: CADID? }

    @discardableResult
    public mutating func positionedSlot(firstCenter: Point2, centerDistance: Double, radius: Double, axis: SlotAxis) throws -> SlotDimensions {
        try positionedSlot(firstCenter: firstCenter, centerDistance: centerDistance, radius: radius,
                           direction: axis == .horizontal ? Point2(1, 0) : Point2(0, 1), bearing: axis == .horizontal ? 0 : .pi / 2, axis: axis)
    }

    @discardableResult
    public mutating func positionedSlot(firstCenter: Point2, centerDistance: Double, radius: Double, angle: Double) throws -> SlotDimensions {
        guard angle > 0, angle < 2 * .pi else { throw SketchError.invalid("Enter an angle greater than 0° and less than 360°.") }
        return try positionedSlot(firstCenter: firstCenter, centerDistance: centerDistance, radius: radius,
                                  direction: SketchRotation(angle: angle, pivot: .zero).x, bearing: angle, axis: nil)
    }

    private mutating func positionedSlot(firstCenter: Point2, centerDistance: Double, radius: Double,
                                         direction: Point2, bearing: Double, axis: SlotAxis?) throws -> SlotDimensions {
        guard SketchConstraint.linearDimensionRange.contains(centerDistance), Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Enter a center distance from 0.001 to 200,000 mm and a width from 0.002 to 200,000 mm.")
        }
        let across = radius * SketchGeometry2D.perp(direction), secondCenter = firstCenter + centerDistance * direction, margin = Point2(repeating: radius)
        guard [firstCenter, secondCenter].allSatisfy({ coordinateSpace.contains($0 - margin) && coordinateSpace.contains($0 + margin) }) else {
            throw SketchError.invalid("Place the entire slot within the sketch coordinate range.")
        }
        let centerline = SketchEntity(.line(firstCenter, secondCenter), construction: true)
        let incoming = SketchEntity(.line(firstCenter - across, secondCenter - across))
        let outgoing = SketchEntity(.line(secondCenter + across, firstCenter + across))
        let farCap = SketchEntity(.arc(center: secondCenter, radius: radius, startAngle: Curve.positiveAngle(bearing - .pi / 2), sweep: .pi))
        let nearCap = SketchEntity(.arc(center: firstCenter, radius: radius, startAngle: Curve.positiveAngle(bearing + .pi / 2), sweep: .pi))
        let profile = [incoming, farCap, outgoing, nearCap]
        guard centerline.curve.isValid(in: coordinateSpace), profile.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The slot dimensions are too small for its sketch coordinates.")
        }
        let first = centerline.ref(.start), second = centerline.ref(.end), line = centerline.ref(.entity)
        let anchor = SketchConstraint.fix(first, at: firstCenter), span = SketchConstraint.dim(.length, line, value: centerDistance)
        let drivingRadius = SketchConstraint.dim(.radius, nearCap.ref(.entity), value: radius)
        let joins = Self.closedLoopCoincidences(profile.map(\.id))
        var additions = [anchor, span, drivingRadius, .link(.coincident, first, nearCap.ref(.center)),
                         .link(.coincident, second, farCap.ref(.center)), .link(.equalRadius, nearCap.ref(.entity), farCap.ref(.entity))] + joins
        var guides = [centerline], angleID: CADID?
        if let axis {
            additions.append(.link(axis == .horizontal ? .horizontal : .vertical, line))
            let align: SketchConstraint.Kind = axis == .horizontal ? .verticalAlignment : .horizontalAlignment
            for cap in [nearCap, farCap] { additions += [.link(align, cap.ref(.center), cap.ref(.start)), .link(align, cap.ref(.center), cap.ref(.end))] }
        } else {
            let refLen = min(radius, 10), ref = SketchEntity(.line(firstCenter, firstCenter + Point2(refLen, 0)), construction: true)
            guard ref.curve.isValid(in: coordinateSpace) else { throw SketchError.invalid("The slot angle guide is too small for its sketch coordinates.") }
            guides.append(ref)
            let base = ref.ref(.entity), ang = SketchConstraint.dim(.angle, base, line, value: bearing)
            angleID = ang.id
            additions += [.link(.coincident, first, ref.ref(.start)), .link(.horizontal, base), .dim(.length, base, value: refLen), ang]
                + joins.map { SketchConstraint(.tangentAtJoin, $0.refs) }
        }
        entities += profile + guides; constraints += additions
        return SlotDimensions(anchor: anchor.id, centerDistance: span.id, radius: drivingRadius.id, angle: angleID)
    }

    public enum ShaftFlat: String, CaseIterable, Sendable {
        case top, right, bottom, left
        fileprivate var normal: Point2 { switch self { case .top: Point2(0, 1); case .right: Point2(1, 0); case .bottom: Point2(0, -1); case .left: Point2(-1, 0) } }
    }
    public struct ShaftDimensions: Sendable { public let anchor: CADID, radius: CADID, flatOffset: CADID }

    func shaftCurves(center: Point2, radius: Double, flatOffset: Double, normal: Point2, doubleFlat: Bool,
                     clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        guard Curve.supportedRadiusRange.contains(radius), SketchConstraint.linearDimensionRange.contains(flatOffset), flatOffset <= radius - 0.001 else {
            throw SketchError.invalid("Use a shaft radius up to 100,000 mm and leave at least 0.001 mm between the flat and both the center and rim.")
        }
        let sign = clockwise ? -1.0 : 1.0, halfW = sqrt((radius - flatOffset) * (radius + flatOffset))
        let halfA = sign * atan2(halfW, flatOffset), sweep = sign * ((doubleFlat ? 0 : Double.pi) + 2 * atan2(flatOffset, halfW))
        var profile: [Curve] = [], guides: [Curve] = []
        for side in doubleFlat ? [normal, -normal] : [normal] {
            let mid = center + flatOffset * side, along = (sign * halfW) * SketchGeometry2D.perp(side)
            profile += [.line(mid - along, mid + along),
                        .arc(center: center, radius: radius, startAngle: Curve.positiveAngle(atan2(side.y, side.x) + halfA), sweep: sweep)]
            guides.append(.line(center, mid))
        }
        let across = radius * SketchGeometry2D.perp(normal)
        guard (profile + guides).allSatisfy({ $0.isValid(in: coordinateSpace) }),
              coordinateSpace.contains(center - across), coordinateSpace.contains(center + across),
              doubleFlat || coordinateSpace.contains(center - radius * normal) else {
            throw SketchError.invalid("Place the entire shaft profile within the sketch coordinate range.")
        }
        return (profile, guides)
    }

    @discardableResult
    public mutating func positionedShaft(center: Point2, radius: Double, flatOffset: Double,
                                         flat: ShaftFlat, doubleFlat: Bool = false) throws -> ShaftDimensions {
        let curves = try shaftCurves(center: center, radius: radius, flatOffset: flatOffset, normal: flat.normal, doubleFlat: doubleFlat)
        try requireNoProfileCoincidence(curves.profile, message: "A shaft edge would coincide with an existing profile curve.")
        let profile = curves.profile.map { SketchEntity($0) }, guides = curves.guides.map { SketchEntity($0, construction: true) }
        let origin = profile[1].ref(.center), horiz = flat.normal.x == 0
        let anchor = SketchConstraint.fix(origin, at: center), size = SketchConstraint.dim(.radius, profile[1].wholeReference, value: radius)
        let offset = SketchConstraint.dim(.length, guides[0].wholeReference, value: flatOffset)
        var additions = [anchor, size, offset] + Self.closedLoopCoincidences(profile.map(\.id))
        for (i, guide) in guides.enumerated() {
            let chord = profile[2 * i]
            additions += [.link(.coincident, origin, guide.ref(.start)), .link(horiz ? .vertical : .horizontal, guide.wholeReference),
                          .link(horiz ? .horizontal : .vertical, chord.wholeReference),
                          .link(horiz ? .horizontalAlignment : .verticalAlignment, guide.ref(.end), chord.ref(.start))]
        }
        if doubleFlat {
            let arcs = [profile[1].wholeReference, profile[3].wholeReference]
            additions += [SketchConstraint(.concentric, arcs), SketchConstraint(.equalRadius, arcs),
                          SketchConstraint(.equalLength, guides.map(\.wholeReference))]
        }
        entities += profile + guides; constraints += additions
        return ShaftDimensions(anchor: anchor.id, radius: size.id, flatOffset: offset.id)
    }

    public struct KeywayDimensions: Equatable, Sendable {
        public let anchor: CADID, radius: CADID, width: CADID, offset: CADID; public let angle: CADID?
    }
    enum KeywayDirection { case fixed(Point2), angled(Double, baseline: Double) }

    private func arcExtremaFit(_ curve: Curve) -> Bool {
        guard case .arc(let center, let radius, let start, let sweep) = curve else { return true }
        return SketchGeometry2D.cardinalDirections.allSatisfy { angle, dir in
            Curve.positiveAngle(sweep < 0 ? start - angle : angle - start) > abs(sweep) || coordinateSpace.contains(center + radius * dir)
        }
    }

    func keywayCurves(center: Point2, radius: Double, width: Double, offset: Double, direction: KeywayDirection,
                      clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard Curve.supportedRadiusRange.contains(radius), SketchConstraint.linearDimensionRange.contains(width), width <= 2 * radius - minimum else {
            throw SketchError.invalid("Use a radius from 0.001 to 100,000 mm and a key width at least 0.001 mm below the diameter.")
        }
        let half = width / 2, mouth = sqrt((radius - half) * (radius + half))
        guard SketchConstraint.linearDimensionRange.contains(offset), offset <= mouth - minimum || offset >= radius + minimum else {
            throw SketchError.invalid("Place the key flat at least 0.001 mm from the center and either 0.001 mm inside the opening or 0.001 mm beyond the radius.")
        }
        let normal: Point2
        switch direction {
        case .fixed(let axis): normal = axis
        case .angled(let angle, let baseline):
            guard angle > 0, angle < 2 * .pi else { throw SketchError.invalid("Enter a keyway angle greater than 0° and less than 360°.") }
            normal = SketchRotation(angle: baseline + angle, pivot: .zero).x
        }
        let sign = clockwise ? -1.0 : 1.0, along = (sign * half) * SketchGeometry2D.perp(normal)
        let opening = center + mouth * normal, flat = center + offset * normal, angle = atan2(half, mouth)
        let profile: [Curve] = [.line(opening - along, flat - along), .line(flat - along, flat + along), .line(flat + along, opening + along),
                                .arc(center: center, radius: radius, startAngle: Curve.positiveAngle(atan2(normal.y, normal.x) + sign * angle),
                                     sweep: sign * (2 * .pi - 2 * angle))]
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

    @discardableResult
    public mutating func positionedKeyway(center: Point2, radius: Double, width: Double, offset: Double, side: ShaftFlat = .top) throws -> KeywayDimensions {
        try positionedKeyway(center: center, radius: radius, width: width, offset: offset, direction: .fixed(side.normal))
    }

    @discardableResult
    public mutating func positionedKeyway(center: Point2, radius: Double, width: Double, offset: Double, angle: Double) throws -> KeywayDimensions {
        try positionedKeyway(center: center, radius: radius, width: width, offset: offset, direction: .angled(angle, baseline: 0))
    }

    private mutating func positionedKeyway(center: Point2, radius: Double, width: Double, offset: Double, direction: KeywayDirection) throws -> KeywayDimensions {
        let curves = try keywayCurves(center: center, radius: radius, width: width, offset: offset, direction: direction)
        try requireNoProfileCoincidence(curves.profile, message: "A keyway edge would coincide with an existing profile curve.")
        let profile = curves.profile.map { SketchEntity($0) }, guides = curves.guides.map { SketchEntity($0, construction: true) }
        let guide = guides[0], origin = profile[3].ref(.center)
        let anchor = SketchConstraint.fix(origin, at: center), radial = SketchConstraint.dim(.radius, profile[3].wholeReference, value: radius)
        let span = SketchConstraint.dim(.length, profile[1].wholeReference, value: width), reach = SketchConstraint.dim(.length, guide.wholeReference, value: offset)
        entities += profile + guides
        constraints += Self.closedLoopCoincidences(profile.map(\.id)) + [
            anchor, radial, span, reach, .link(.coincident, origin, guide.ref(.start)), .link(.midpoint, guide.ref(.end), profile[1].wholeReference)
        ]
        var angleID: CADID?
        switch direction {
        case .fixed(let normal):
            let axis: SketchConstraint.Kind = normal.x == 0 ? .vertical : .horizontal
            constraints += [.link(axis, guide.wholeReference), .link(axis, profile[0].wholeReference),
                            .link(axis, profile[2].wholeReference), .link(axis == .vertical ? .horizontal : .vertical, profile[1].wholeReference)]
        case .angled(let angle, _):
            let rRef = guide.wholeReference
            let guided = Self.angleGuideConstraints(base: guides[1].wholeReference, origin: origin, driven: rRef, equalTo: profile[1].wholeReference, angle: angle)
            angleID = guided.bearing.id
            constraints += guided.links + [.link(.parallel, rRef, profile[0].wholeReference), .link(.parallel, rRef, profile[2].wholeReference),
                                           .link(.perpendicular, rRef, profile[1].wholeReference)]
        }
        return KeywayDimensions(anchor: anchor.id, radius: radial.id, width: span.id, offset: reach.id, angle: angleID)
    }

    public struct BeltDimensions: Equatable, Sendable { public let anchor: CADID, firstRadius: CADID, secondRadius: CADID, centerDistance: CADID }

    private static func beltGeometry(firstRadius: Double, secondRadius: Double, centerDistance: Double) throws -> (straight: Double, firstWrap: Double, secondWrap: Double) {
        guard Curve.supportedRadiusRange.contains(firstRadius), Curve.supportedRadiusRange.contains(secondRadius) else {
            throw SketchError.invalid("Enter pulley radii from 0.001 to 100,000 mm.")
        }
        guard SketchConstraint.linearDimensionRange.contains(centerDistance),
              centerDistance >= firstRadius + secondRadius + SketchConstraint.linearDimensionRange.lowerBound else {
            throw SketchError.invalid("Leave at least 0.001 mm between pulley rims and keep their centers within 200,000 mm.")
        }
        let diff = firstRadius - secondRadius, run = sqrt((centerDistance - diff) * (centerDistance + diff)), secondWrap = 2 * atan2(run, diff)
        return (run, 2 * .pi - secondWrap, secondWrap)
    }

    public static func beltPathLength(firstRadius: Double, secondRadius: Double, centerDistance: Double) throws -> Double {
        let belt = try beltGeometry(firstRadius: firstRadius, secondRadius: secondRadius, centerDistance: centerDistance)
        return 2 * belt.straight + firstRadius * belt.firstWrap + secondRadius * belt.secondWrap
    }

    func beltCurves(center: Point2, firstRadius: Double, secondRadius: Double, centerDistance: Double,
                    normal: Point2, clockwise: Bool = false) throws -> (profile: [Curve], guide: Curve) {
        let belt = try Self.beltGeometry(firstRadius: firstRadius, secondRadius: secondRadius, centerDistance: centerDistance)
        let far = center + centerDistance * normal
        for (c, r) in [(center, firstRadius), (far, secondRadius)] {
            let ext = Point2(repeating: r)
            guard coordinateSpace.contains(c - ext), coordinateSpace.contains(c + ext) else {
                throw SketchError.invalid("Place the entire belt within the sketch coordinate range.")
            }
        }
        let sign = clockwise ? -1.0 : 1.0, along = ((firstRadius - secondRadius) / centerDistance) * normal
        let across = (sign * belt.straight / centerDistance) * SketchGeometry2D.perp(normal), out = along - across, inb = along + across
        let profile: [Curve] = [
            .line(center + firstRadius * out, far + secondRadius * out),
            .arc(center: far, radius: secondRadius, startAngle: Curve.positiveAngle(atan2(out.y, out.x)), sweep: sign * belt.secondWrap),
            .line(far + secondRadius * inb, center + firstRadius * inb),
            .arc(center: center, radius: firstRadius, startAngle: Curve.positiveAngle(atan2(inb.y, inb.x)), sweep: sign * belt.firstWrap)
        ]
        let guide = Curve.line(center, far)
        guard guide.isValid(in: coordinateSpace), profile.allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The belt dimensions are too small for its sketch coordinates.")
        }
        return (profile, guide)
    }

    @discardableResult
    public mutating func positionedBelt(center: Point2, firstRadius: Double, secondRadius: Double, centerDistance: Double,
                                        side: ShaftFlat = .right) throws -> BeltDimensions {
        let curves = try beltCurves(center: center, firstRadius: firstRadius, secondRadius: secondRadius, centerDistance: centerDistance, normal: side.normal)
        try requireNoProfileCoincidence(curves.profile, message: "A belt edge would coincide with an existing profile curve.")
        let profile = curves.profile.map { SketchEntity($0) }, guide = SketchEntity(curves.guide, construction: true)
        let first = profile[3], second = profile[1], origin = first.ref(.center), end = second.ref(.center)
        let anchor = SketchConstraint.fix(origin, at: center), sizeA = SketchConstraint.dim(.radius, first.wholeReference, value: firstRadius)
        let sizeB = SketchConstraint.dim(.radius, second.wholeReference, value: secondRadius), reach = SketchConstraint.dim(.length, guide.wholeReference, value: centerDistance)
        entities += profile + [guide]
        constraints += Self.closedLoopCoincidences(profile.map(\.id), tangent: true) + [
            anchor, sizeA, sizeB, reach, .link(.coincident, origin, guide.ref(.start)), .link(.coincident, end, guide.ref(.end)),
            .link(side.normal.x == 0 ? .vertical : .horizontal, guide.wholeReference)
        ]
        return BeltDimensions(anchor: anchor.id, firstRadius: sizeA.id, secondRadius: sizeB.id, centerDistance: reach.id)
    }

    public struct KeyholeDimensions: Equatable, Sendable { public let anchor: CADID, radius: CADID, width: CADID, centerDistance: CADID }

    func keyholeCurves(center: Point2, radius: Double, width: Double, centerDistance: Double, normal: Point2,
                       clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard Curve.supportedRadiusRange.contains(radius), Curve.supportedRadiusRange.contains(width / 2), width <= 2 * radius - minimum else {
            throw SketchError.invalid("Use a neck width of at least 0.002 mm and leave at least 0.001 mm below the head diameter.")
        }
        guard SketchConstraint.linearDimensionRange.contains(centerDistance), centerDistance >= radius + minimum else {
            throw SketchError.invalid("Place the slot end center at least 0.001 mm beyond the head radius and within 200,000 mm of its center.")
        }
        var key = try keywayCurves(center: center, radius: radius, width: width, offset: centerDistance, direction: .fixed(normal), clockwise: clockwise)
        let diameter = key.profile[1], cap = center + centerDistance * normal
        guard coordinateSpace.contains(cap + (width / 2) * normal) else {
            throw SketchError.invalid("Place the rounded slot end within the sketch coordinate range.")
        }
        let sweep = clockwise ? -Double.pi : Double.pi
        key.profile[1] = .arc(center: cap, radius: width / 2, startAngle: Curve.positiveAngle(atan2(normal.y, normal.x) - sweep / 2), sweep: sweep)
        return (key.profile, key.guides + [diameter])
    }

    @discardableResult
    public mutating func positionedKeyhole(center: Point2, radius: Double, width: Double, centerDistance: Double,
                                           side: ShaftFlat = .top) throws -> KeyholeDimensions {
        let curves = try keyholeCurves(center: center, radius: radius, width: width, centerDistance: centerDistance, normal: side.normal)
        try requireNoProfileCoincidence(curves.profile, message: "A keyhole edge would coincide with an existing profile curve.")
        let profile = curves.profile.map { SketchEntity($0) }, guides = curves.guides.map { SketchEntity($0, construction: true) }
        let cl = guides[0], dia = guides[1], cap = profile[1], head = profile[3], origin = head.ref(.center), end = cap.ref(.center)
        let vert = side.normal.x == 0, axis: SketchConstraint.Kind = vert ? .vertical : .horizontal
        let anchor = SketchConstraint.fix(origin, at: center), radial = SketchConstraint.dim(.radius, head.wholeReference, value: radius)
        let span = SketchConstraint.dim(.length, dia.wholeReference, value: width), reach = SketchConstraint.dim(.length, cl.wholeReference, value: centerDistance)
        entities += profile + guides
        constraints += Self.closedLoopCoincidences(profile.map(\.id)) + [
            anchor, radial, span, reach, .link(.coincident, origin, cl.ref(.start)), .link(.coincident, end, cl.ref(.end)),
            .link(.coincident, cap.ref(.start), dia.ref(.start)), .link(.coincident, cap.ref(.end), dia.ref(.end)),
            .link(axis, cl.wholeReference), .link(axis, profile[0].wholeReference), .link(axis, profile[2].wholeReference),
            .link(vert ? .horizontal : .vertical, dia.wholeReference), .link(vert ? .horizontalAlignment : .verticalAlignment, end, cap.ref(.start))
        ]
        return KeyholeDimensions(anchor: anchor.id, radius: radial.id, width: span.id, centerDistance: reach.id)
    }

    public struct SplinedShaftDimensions: Equatable, Sendable {
        public let anchor: CADID, rootRadius: CADID, tipRadius: CADID, width: CADID; public let teeth: Int; public let angle: CADID?
    }
    public static let splinedShaftTeethRange = 4...16

    public static func maximumSplineWidth(rootRadius: Double, teeth: Int) -> Double {
        guard Curve.supportedRadiusRange.contains(rootRadius), splinedShaftTeethRange.contains(teeth) else { return 0 }
        return max(0, 2 * rootRadius * sin(.pi / Double(teeth)) - SketchConstraint.linearDimensionRange.lowerBound)
    }

    func splinedShaftCurves(center: Point2, rootRadius: Double, tipRadius: Double, width: Double, teeth: Int,
                            angle: Double?, baseline: Double = 0, clockwise: Bool = false) throws -> (profile: [Curve], guides: [Curve]) {
        guard Self.splinedShaftTeethRange.contains(teeth) else { throw SketchError.invalid("Choose 4 to 16 spline teeth.") }
        if let angle, !(angle > 0 && angle < 2 * .pi) { throw SketchError.invalid("Enter a tooth angle greater than 0° and less than 360°.") }
        let minimum = SketchConstraint.linearDimensionRange.lowerBound
        guard Curve.supportedRadiusRange.contains(rootRadius), Curve.supportedRadiusRange.contains(tipRadius), tipRadius >= rootRadius + minimum else {
            throw SketchError.invalid("Use radii from 0.001 to 100,000 mm and a tip radius at least 0.001 mm above the root.")
        }
        guard width >= minimum, width <= Self.maximumSplineWidth(rootRadius: rootRadius, teeth: teeth) else {
            throw SketchError.invalid("Use a spline tooth width of at least 0.001 mm and leave 0.001 mm between adjacent teeth.")
        }
        let bearing = baseline + (angle ?? 0), pitch = 2 * Double.pi / Double(teeth), sign = clockwise ? -1.0 : 1.0
        let half = width / 2, rootAngle = asin(half / rootRadius), tipAngle = asin(half / tipRadius)
        let rootReach = sqrt((rootRadius - half) * (rootRadius + half)), tipReach = sqrt((tipRadius - half) * (tipRadius + half))
        var profile: [Curve] = [], guides: [Curve] = []
        for tooth in 0..<teeth {
            let theta = bearing + sign * Double(tooth) * pitch
            let normal = SketchGeometry2D.unitDirection(theta), across = (sign * half) * SketchGeometry2D.perp(normal)
            let root = center + rootReach * normal, tip = center + tipReach * normal
            profile += [.line(root - across, tip - across),
                        .arc(center: center, radius: tipRadius, startAngle: Curve.positiveAngle(theta - sign * tipAngle), sweep: sign * 2 * tipAngle),
                        .line(tip + across, root + across),
                        .arc(center: center, radius: rootRadius, startAngle: Curve.positiveAngle(theta + sign * rootAngle), sweep: sign * (pitch - 2 * rootAngle))]
            guides += [.line(tip - across, tip + across),
                       .line(root + across, center + rootRadius * SketchGeometry2D.unitDirection(theta + sign * (pitch - rootAngle)))]
        }
        if angle != nil {
            let leg = half * SketchRotation(angle: baseline, pivot: .zero).x
            guides.append(.line(center - leg, center + leg))
        }
        guard (profile + guides).allSatisfy({ $0.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Keep the spline inside the sketch range with each edge at least 0.001 mm long.")
        }
        guard profile.allSatisfy(arcExtremaFit) else { throw SketchError.invalid("Place the entire spline inside the sketch coordinate range.") }
        return (profile, guides)
    }

    static func splineLinks(_ profile: [CADID], _ guides: [CADID]) -> [(SketchConstraint.Kind, [SketchRef])] {
        var links: [(SketchConstraint.Kind, [SketchRef])] = []
        let first = profile[1].ref(.entity)
        for i in guides.indices {
            let idx = 2 * i + 1, arc = profile[idx], guide = guides[i], chord = guide.ref(.entity), circle = arc.ref(.entity)
            links += [(.coincident, [arc.ref(.start), guide.ref(.start)]), (.coincident, [arc.ref(.end), guide.ref(.end)])]
            if i > 0 { links.append((.concentric, [first, circle])) }
            if i >= 2 {
                let seed = i % 2
                links += [(.equalRadius, [profile[2 * seed + 1].ref(.entity), circle]), (.equalLength, [guides[seed].ref(.entity), chord])]
            }
            if i.isMultiple(of: 2) {
                links += [(.perpendicular, [chord, profile[idx - 1].ref(.entity)]), (.perpendicular, [chord, profile[idx + 1].ref(.entity)])]
            }
        }
        return links
    }

    @discardableResult
    public mutating func positionedSplinedShaft(center: Point2, rootRadius: Double, tipRadius: Double,
                                                width: Double, teeth: Int, angle: Double? = nil) throws -> SplinedShaftDimensions {
        let curves = try splinedShaftCurves(center: center, rootRadius: rootRadius, tipRadius: tipRadius, width: width, teeth: teeth, angle: angle)
        try requireNoProfileCoincidence(curves.profile, message: "A spline edge would coincide with an existing profile curve.")
        let profile = curves.profile.map { SketchEntity($0) }, guides = curves.guides.map { SketchEntity($0, construction: true) }
        let anchor = SketchConstraint.fix(profile[1].ref(.center), at: center)
        let root = SketchConstraint.dim(.radius, profile[3].wholeReference, value: rootRadius)
        let tip = SketchConstraint.dim(.radius, profile[1].wholeReference, value: tipRadius)
        let span = SketchConstraint.dim(.length, guides[0].wholeReference, value: width)
        let ids = profile.map(\.id)
        entities += profile + guides
        constraints += [anchor, root, tip, span] + Self.closedLoopCoincidences(ids)
        var angleID: CADID?
        if let angle {
            let guided = Self.angleGuideConstraints(base: guides[2 * teeth].wholeReference, origin: anchor.refs[0],
                                                    driven: profile[0].wholeReference, equalTo: guides[0].wholeReference, angle: angle)
            angleID = guided.bearing.id; constraints += guided.links
        } else { constraints.append(.link(.vertical, guides[0].wholeReference)) }
        constraints += Self.splineLinks(ids, guides.prefix(2 * teeth).map(\.id)).map { SketchConstraint($0.0, $0.1) }
        return SplinedShaftDimensions(anchor: anchor.id, rootRadius: root.id, tipRadius: tip.id, width: span.id, teeth: teeth, angle: angleID)
    }

    public struct ArcDimensions: Equatable, Sendable { public let arc: CADID; public let anchor: CADID, radius: CADID, startAngle: CADID, sweep: CADID }
    public struct ArcSlotDimensions: Sendable { public let anchor: CADID, pathRadius: CADID, radius: CADID, startAngle: CADID, sweep: CADID }

    @discardableResult
    public mutating func positionedArc(center: Point2, radius: Double, startAngle: Double, sweep: Double) throws -> ArcDimensions {
        let curves = try guidedArcCurves(center: center, pathRadius: radius, startAngle: startAngle, sweep: sweep)
        try requireNoProfileCoincidence([curves[0]], message: "The arc would coincide with an existing profile curve.")
        let arc = SketchEntity(curves[0]), guides = curves.suffix(3).map { SketchEntity($0, construction: true) }
        let base = guides[0], first = guides[1], last = guides[2], origin = arc.ref(.center)
        let anchor = SketchConstraint.fix(origin, at: center), size = SketchConstraint.dim(.radius, arc.wholeReference, value: radius)
        let bearing = SketchConstraint.dim(.angle, base.wholeReference, first.wholeReference, value: startAngle)
        let turn = SketchConstraint.dim(.angle, first.wholeReference, last.wholeReference, value: sweep)
        entities += [arc] + guides
        constraints += [
            anchor, size, bearing, turn,
            .link(.horizontal, base.wholeReference), .link(.equalLength, base.wholeReference, first.wholeReference),
            .link(.midpoint, origin, base.wholeReference), .link(.coincident, origin, first.ref(.start)),
            .link(.coincident, origin, last.ref(.start)), .link(.coincident, first.ref(.end), arc.ref(.start)),
            .link(.coincident, last.ref(.end), arc.ref(.end))
        ]
        return ArcDimensions(arc: arc.id, anchor: anchor.id, radius: size.id, startAngle: bearing.id, sweep: turn.id)
    }

    @discardableResult
    public mutating func positionedArcSlot(center: Point2, pathRadius: Double, radius: Double,
                                           startAngle: Double, sweep: Double) throws -> ArcSlotDimensions {
        let curves = try guidedArcCurves(center: center, pathRadius: pathRadius, slotRadius: radius, startAngle: startAngle, sweep: sweep)
        try requireNoProfileCoincidence(Array(curves.prefix(4)), message: "An arc slot edge would coincide with an existing profile curve.")
        let profile = curves.prefix(4).map { SketchEntity($0) }, guides = curves.suffix(3).map { SketchEntity($0, construction: true) }
        let base = guides[0], first = guides[1], last = guides[2], origin = first.ref(.start)
        let anchor = SketchConstraint.fix(origin, at: center), path = SketchConstraint.dim(.length, first.wholeReference, value: pathRadius)
        let cap = SketchConstraint.dim(.radius, profile[3].wholeReference, value: radius)
        let bearing = SketchConstraint.dim(.angle, base.wholeReference, first.wholeReference, value: startAngle)
        let turn = SketchConstraint.dim(.angle, first.wholeReference, last.wholeReference, value: sweep)
        entities += profile + guides
        constraints += [
            anchor, path, cap, bearing, turn,
            .link(.horizontal, base.wholeReference), .link(.equalLength, base.wholeReference, first.wholeReference),
            .link(.midpoint, origin, base.wholeReference), .link(.coincident, origin, last.ref(.start)),
            .link(.coincident, origin, profile[0].ref(.center)), .link(.concentric, profile[0].wholeReference, profile[2].wholeReference),
            .link(.coincident, first.ref(.end), profile[3].ref(.center)), .link(.coincident, last.ref(.end), profile[1].ref(.center))
        ] + Self.closedLoopCoincidences(profile.map(\.id), tangent: true)
        return ArcSlotDimensions(anchor: anchor.id, pathRadius: path.id, radius: cap.id, startAngle: bearing.id, sweep: turn.id)
    }

    func guidedArcCurves(center: Point2, pathRadius: Double, slotRadius: Double? = nil, startAngle: Double, sweep: Double,
                         baseline: Double = 0, clockwise: Bool = false) throws -> [Curve] {
        guard startAngle > 0, startAngle < 2 * .pi, sweep > 0, sweep < 2 * .pi else {
            throw SketchError.invalid("Enter a start angle and sweep greater than 0° and less than 360°.")
        }
        let radius = slotRadius ?? 0, inner = pathRadius - radius
        guard slotRadius == nil || Curve.supportedRadiusRange.contains(radius), Curve.supportedRadiusRange.contains(pathRadius),
              Curve.supportedRadiusRange.contains(pathRadius + radius) else {
            throw SketchError.invalid("Use radii of at least 0.001 mm and keep the outside radius at or below 100,000 mm.")
        }
        guard Curve.supportedRadiusRange.contains(inner) else { throw SketchError.invalid("Leave at least 0.001 mm of radius inside the arc slot.") }
        let start = Curve.positiveAngle(baseline + startAngle), turn = clockwise ? sweep - 2 * .pi : sweep
        let capTurn = clockwise ? -Double.pi : Double.pi, chordFactor = 2 * sin(abs(turn) / 2)
        guard inner * chordFactor > SketchSolver.linearTolerance else {
            throw SketchError.invalid(slotRadius == nil ? "Increase the radius or separate the endpoints of the arc."
                                      : "Increase the arc slot's inner radius or separate the ends of its inner arc.")
        }
        guard slotRadius == nil || abs(turn) <= .pi || pathRadius * chordFactor - 2 * radius > SketchSolver.linearTolerance else {
            throw SketchError.invalid("Reduce the arc slot sweep or width so the end caps do not touch or overlap.")
        }
        let end = Curve.positiveAngle(start + turn)
        func pathPoint(_ angle: Double) -> Point2 { center + pathRadius * SketchRotation(angle: angle, pivot: .zero).x }
        let first = pathPoint(start), last = pathPoint(end), halfAxis = (pathRadius / 2) * SketchRotation(angle: baseline, pivot: .zero).x
        var extrema = [first, last]
        for (angle, dir) in SketchGeometry2D.cardinalDirections where Curve.positiveAngle(clockwise ? start - angle : angle - start) <= abs(turn) {
            extrema.append(center + pathRadius * dir)
        }
        let margin = Point2(repeating: radius)
        guard coordinateSpace.contains(center - halfAxis), coordinateSpace.contains(center + halfAxis),
              extrema.allSatisfy({ coordinateSpace.contains($0 - margin) && coordinateSpace.contains($0 + margin) }) else {
            throw SketchError.invalid("Place the entire \(slotRadius == nil ? "arc" : "arc slot") and its guides within the sketch coordinate range.")
        }
        let guides: [Curve] = [.line(center - halfAxis, center + halfAxis), .line(center, first), .line(center, last)]
        if slotRadius == nil { return [.arc(center: center, radius: pathRadius, startAngle: start, sweep: turn)] + guides }
        return [.arc(center: center, radius: pathRadius + radius, startAngle: start, sweep: turn),
                .arc(center: last, radius: radius, startAngle: end, sweep: capTurn),
                .arc(center: center, radius: inner, startAngle: end, sweep: -turn),
                .arc(center: first, radius: radius, startAngle: Curve.positiveAngle(start + .pi), sweep: capTurn)] + guides
    }

    public mutating func centeredCircle(between first: SketchRef, and second: SketchRef, radius: Double) throws {
        guard let a = point(first), let b = point(second) else { throw SketchError.invalid("Select two sketch points.") }
        let diagonal = SketchEntity(.line(a, b), construction: true), circle = SketchEntity(.circle(center: (a + b) * 0.5, radius: radius))
        guard diagonal.curve.isValid(in: coordinateSpace), circle.curve.isValid(in: coordinateSpace) else {
            throw SketchError.invalid("The diagonal or radius is too small.")
        }
        entities += [diagonal, circle]
        constraints += [.link(.coincident, diagonal.ref(.start), first), .link(.coincident, diagonal.ref(.end), second),
                        .link(.midpoint, circle.ref(.center), diagonal.ref(.entity)), .dim(.radius, circle.ref(.entity), value: radius)]
    }
}

// MARK: - Rigid Transforms, Scaling, Clipboard, and Mirror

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
        let reduced = angle.remainder(dividingBy: 2 * .pi), quarterTurn = Double.pi / 2
        let nearest = Int((reduced / quarterTurn).rounded()), exact = Double(nearest) * quarterTurn
        if abs(reduced - exact) <= 8 * Double.ulpOfOne * max(1, abs(exact)) {
            self.angle = exact
            (cosine, sine) = switch nearest { case 0: (1, 0); case 1: (0, 1); case -1: (0, -1); default: (-1, 0) }
        } else { self.angle = reduced; cosine = cos(reduced); sine = sin(reduced) }
    }
    func point(_ pt: Point2) -> Point2 { let d = pt - pivot; return pivot + Point2(cosine * d.x - sine * d.y, sine * d.x + cosine * d.y) }
    func curve(_ curve: Curve) -> Curve { curve.transformed(point: point, arcAngle: { Curve.positiveAngle($0 + angle) }) }
    func constraintKind(_ kind: SketchConstraint.Kind) throws -> SketchConstraint.Kind {
        guard let swapped = kind.swappedAxes else { return kind }
        if sine == 0 { return kind }; if cosine == 0 { return swapped }
        throw SketchError.invalid("The \(kind.title) constraint limits rotation to multiples of 90°. Edit the constraint to rotate by a different angle.")
    }
}

public struct SketchScale: Equatable, Sendable {
    public let factor: Double
    let pivot: Point2
    public var translation: Point2 { point(.zero) }
    func point(_ pt: Point2) -> Point2 {
        let d = pt - pivot; return Point2(pivot.x.addingProduct(factor, d.x), pivot.y.addingProduct(factor, d.y))
    }
}

private enum SketchCurveEdit {
    case translation(Point2), rotation(SketchRotation), scaling(SketchScale)
    var labels: (verb: String, past: String, gerund: String, unchanged: String) {
        switch self {
        case .translation: ("move", "moved", "moving", "The entered distance is too small to move the selected curves.")
        case .rotation: ("rotate", "rotated", "rotating", "The entered rotation does not change the selected curves.")
        case .scaling: ("scale", "scaled", "scaling", "The entered factor does not change the selected curves.")
        }
    }
    var rotation: SketchRotation? { if case .rotation(let r) = self { return r }; return nil }
    var scale: SketchScale? { if case .scaling(let s) = self { return s }; return nil }
    var preservesOrigin: Bool { switch self { case .translation: false; case .rotation(let r): r.pivot == .zero; case .scaling(let s): s.pivot == .zero } }
    func point(_ pt: Point2) -> Point2 { switch self { case .translation(let d): pt + d; case .rotation(let r): r.point(pt); case .scaling(let s): s.point(pt) } }
    func curve(_ c: Curve) -> Curve {
        switch self { case .translation(let d): c.translated(by: d); case .rotation(let r): r.curve(c); case .scaling(let s): c.transformed(point: s.point, radiusScale: s.factor) }
    }
    func constraintKind(_ k: SketchConstraint.Kind) throws -> SketchConstraint.Kind {
        if case .rotation(let r) = self { return try r.constraintKind(k) }; return k
    }
}

public extension SketchDraft {
    func translating(_ selected: Set<CADID>, by offset: Point2, excludingProjected projected: Set<CADID> = []) throws -> SketchTranslation {
        guard offset.x.isFinite, offset.y.isFinite, offset != .zero else { throw SketchError.invalid("Enter a finite, nonzero distance along X or Y.") }
        return try applyingCurveEdit(.translation(offset), to: selected, excludingProjected: projected)
    }

    func rotating(_ selected: Set<CADID>, by angle: Double, around pivot: Point2, excludingProjected projected: Set<CADID> = []) throws -> SketchTranslation {
        guard angle.isFinite else { throw SketchError.invalid("Enter a finite rotation angle.") }
        guard coordinateSpace.contains(pivot) else { throw SketchError.invalid("The pivot exceeds the sketch coordinate limits.") }
        let rotation = SketchRotation(angle: angle, pivot: pivot)
        guard rotation.angle != 0 else { throw SketchError.invalid("Enter a rotation other than zero or a whole turn.") }
        return try applyingCurveEdit(.rotation(rotation), to: selected, excludingProjected: projected)
    }

    func scaling(_ selected: Set<CADID>, by factor: Double, around pivot: Point2, excludingProjected projected: Set<CADID> = []) throws -> SketchTranslation {
        guard factor.isFinite, factor > 0, factor != 1 else { throw SketchError.invalid("Enter a finite, positive scale factor other than 1.") }
        guard coordinateSpace.contains(pivot) else { throw SketchError.invalid("The pivot exceeds the sketch coordinate limits.") }
        return try applyingCurveEdit(.scaling(SketchScale(factor: factor, pivot: pivot)), to: selected, excludingProjected: projected)
    }

    private func applyingCurveEdit(_ edit: SketchCurveEdit, to selected: Set<CADID>, excludingProjected projected: Set<CADID>) throws -> SketchTranslation {
        let labels = edit.labels
        guard !selected.isEmpty else { throw SketchError.invalid("Select whole sketch curves to \(labels.verb).") }
        guard selected.isSubset(of: Set(entities.map(\.id))) else { throw SketchError.invalid("One or more selected curves are unavailable.") }
        guard selected.isDisjoint(with: projected) else { throw SketchError.invalid("Make the projected edge independent before \(labels.gerund) it.") }
        try validateOutlineOffsets(); try validateLinkedSketchCopies()
        guard selected.isDisjoint(with: linkedPatternEntities) else {
            throw SketchError.invalid("\(labels.verb.capitalized) the pattern source curves or make the pattern independent before \(labels.gerund) its copies.")
        }
        guard selected.isDisjoint(with: linkedMirrorEntities) else {
            throw SketchError.invalid("\(labels.verb.capitalized) the mirror source or axis, or make the copies independent before \(labels.gerund) them.")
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
        let affectedCopies = Set(sketchPatterns.filter { !moved.isDisjoint(with: $0.sourceIDs) }.flatMap(\.outputIDs)
            + mirrorLinks.filter { moved.contains($0.axisID) || !moved.isDisjoint(with: $0.sourceIDs) }.flatMap(\.outputIDs))

        var result = self, fixedConstraints = Set<CADID>(), scaledLinearConstraints = Set<CADID>()
        for (index, constraint) in constraints.enumerated() {
            let references = constraint.refs.compactMap(\.entityId)
            guard !moved.isDisjoint(with: references) else { continue }
            if constraint.kind == .lockCurve { throw SketchError.invalid("Make the projected edge independent before \(labels.gerund) it.") }
            if constraint.refs.contains(.origin), !edit.preservesOrigin {
                throw SketchError.invalid("The \(constraint.kind.title) constraint uses the sketch origin. Edit the constraint before \(labels.gerund) these curves.")
            }
            guard references.allSatisfy(moved.contains) else {
                throw SketchError.invalid("The \(constraint.kind.title) constraint reaches outside the selection. Select all the curves it connects.")
            }
            result.constraints[index].kind = try edit.constraintKind(constraint.kind)
            if let rotation = edit.rotation, constraint.kind.reversesDistance(to: result.constraints[index].kind, x: rotation.x, y: rotation.y) {
                result.constraints[index].refs.reverse()
            }
            if case .point(let fixed)? = constraint.value, constraint.kind == .fixPoint {
                let pt = edit.point(fixed)
                guard coordinateSpace.contains(pt) else { throw SketchError.invalid("A \(labels.past) fixed point would exceed the sketch coordinate limits.") }
                if pt != fixed { result.constraints[index].value = .point(pt) }
                if pt != fixed || edit.rotation != nil || edit.scale != nil { fixedConstraints.insert(constraint.id) }
            } else if let scale = edit.scale, constraint.kind.hasScalar, constraint.kind != .angle, case .scalar(let value)? = constraint.value {
                let scaled = value * scale.factor
                guard (try? constraint.kind.validateScalar(scaled)) != nil else {
                    throw SketchError.invalid("The scaled \(constraint.kind.title.lowercased()) would exceed the sketch dimension limits.")
                }
                result.constraints[index].value = .scalar(scaled); scaledLinearConstraints.insert(constraint.id)
            }
        }
        let carried = moved.union(affectedCopies), stationary = entities.filter { !carried.contains($0.id) }
        let transformed = edit.scale == nil ? moved : moved.subtracting(derived)
        for (index, entity) in entities.enumerated() where transformed.contains(entity.id) {
            try Task.checkCancellation()
            let curve = edit.curve(entity.curve)
            guard curve.isValid(in: coordinateSpace), edit.scale == nil || curve.offsetFits(in: coordinateSpace) else {
                throw SketchError.invalid("A \(labels.past) curve would exceed the sketch coordinate or size limits.")
            }
            guard !stationary.contains(where: { curve.coincidesWithWholeCurve($0.curve) }) else {
                throw SketchError.invalid("A \(labels.past) curve would coincide with a stationary curve.")
            }
            result.entities[index].curve = curve
        }
        guard result.entities != entities else { throw SketchError.invalid(labels.unchanged) }
        if !derived.isEmpty {
            let outline = result.linkedSketchCopySourceDraft
            let replayedByID = Dictionary(uniqueKeysWithValues: try outline.replayingOutlineOffsets(on: outline.outlineSourceDraft).entities.map { ($0.id, $0) })
            for i in result.entities.indices { if let copy = replayedByID[result.entities[i].id], derived.contains(copy.id) { result.entities[i] = copy } }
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
    public let entities: [SketchEntity], constraints: [SketchConstraint], outlineOffsets: [SketchOutlineLink]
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
        try SketchDraft(entities: entities, constraints: constraints, coordinateSpace: coordinateSpace, outlineOffsets: outlineOffsets).validateOutlineOffsets()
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
        let copiedConstraints = constraints.filter {
            $0.kind != .lockCurve && !excludingConstraints.contains($0.id) && $0.refs.allSatisfy { $0.entityId.map(selected.contains) == true }
        }
        let copiedOutlines = outlineOffsets.filter { $0.sourceIDs.allSatisfy(selected.contains) && $0.outputIDs.allSatisfy(selected.contains) }
        let geometry = SketchClipboardGeometry(entities: copies, constraints: copiedConstraints, outlineOffsets: copiedOutlines, anchor: anchor)
        try geometry.validate(in: coordinateSpace)
        return geometry
    }

    func pasting(_ geometry: SketchClipboardGeometry, at anchor: Point2, checkingCoincidence: Bool = true) throws -> SketchPaste {
        try geometry.validate(in: .planarFace)
        let offset = anchor - geometry.anchor
        guard coordinateSpace.contains(anchor), offset.x.isFinite, offset.y.isFinite else {
            throw SketchError.invalid("Choose a paste location within the sketch coordinate limits.")
        }
        var result = self, entityIDs: [CADID: CADID] = [:], constraintIDs: [CADID: CADID] = [:], outlineIDs: [CADID: CADID] = [:]
        var usedIDs = Set(entities.map(\.id) + constraints.map(\.id) + outlineOffsets.map(\.id)
            + geometry.entities.map(\.id) + geometry.constraints.map(\.id) + geometry.outlineOffsets.map(\.id))
        func freshID() -> CADID { var id = CADID(); while !usedIDs.insert(id).inserted { id = CADID() }; return id }
        for entity in geometry.entities {
            try Task.checkCancellation()
            let curve = entity.curve.translated(by: offset)
            guard curve.isValid(in: coordinateSpace) else { throw SketchError.invalid("A pasted curve would exceed the sketch coordinate or size limits.") }
            if checkingCoincidence { try Self.requireDistinctPastedCurve(curve, among: result.entities) }
            let id = freshID(); entityIDs[entity.id] = id; result.entities.append(SketchEntity(curve, construction: entity.construction, id: id))
        }
        func pastedEntityID(_ original: CADID?) throws -> CADID {
            guard let original, let id = entityIDs[original] else { throw SketchError.invalid("The sketch clipboard references a curve outside the copy.") }
            return id
        }
        for constraint in geometry.constraints {
            let refs = try constraint.refs.map { try pastedEntityID($0.entityId).ref($0.role) }
            var value = constraint.value
            if case .point(let fixed) = value {
                let pt = fixed + offset
                guard coordinateSpace.contains(pt) else { throw SketchError.invalid("A pasted fixed point would exceed the sketch coordinate limits.") }
                value = .point(pt)
            }
            let id = freshID(); constraintIDs[constraint.id] = id; result.constraints.append(SketchConstraint(constraint.kind, refs, value, id: id))
        }
        for link in geometry.outlineOffsets {
            let id = freshID()
            let copy = try SketchOutlineLink(id: id, seed: pastedEntityID(link.seed), distance: link.distance, outward: link.outward,
                                             sourceIDs: link.sourceIDs.map { try pastedEntityID($0) }, outputIDs: link.outputIDs.map { try pastedEntityID($0) })
            outlineIDs[link.id] = id; result.outlineOffsets.append(copy)
        }
        try result.validateOutlineOffsets()
        return SketchPaste(draft: result, entityIDs: entityIDs, constraintIDs: constraintIDs, outlineIDs: outlineIDs, translation: offset)
    }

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
        case (.fixPoint, .point(let pt)) where coordinateSpace.contains(pt): break
        case (_, .scalar(let s)) where kind.hasScalar && (try? kind.validateScalar(s)) != nil: break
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
        case .horizontalAlignment, .verticalAlignment, .horizontalDistance, .verticalDistance: return refs[0] != refs[1] && refs.indices.allSatisfy(point)
        case .midpoint: return point(0) && line(1)
        case .pointOnCurve: return point(0) && refs[1].role == .entity && referenced[1].isProfileEdge && referenced[1].kind != .spline && refs[0].entityId != refs[1].entityId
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
    public let entityIDs: [CADID: CADID], constraintIDs: [CADID: CADID]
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
            guard curve.isValid(in: coordinateSpace) else { throw SketchError.invalid("The mirrored curve would exceed the sketch coordinate or size limits.") }
            guard !result.entities.contains(where: { curve.coincidesWithWholeCurve($0.curve) }) else {
                throw SketchError.invalid("A mirrored curve would coincide with geometry already in the sketch.")
            }
            let copy = SketchEntity(curve, construction: source.construction)
            entityIDs[source.id] = copy.id; result.entities.append(copy)
        }
        for constraint in constraints where constraint.refs.contains(where: { $0.entityId.map(sources.contains) == true }) {
            let copy = try transform.constraint(constraint, using: entityIDs, axisID: axisID)
            constraintIDs[constraint.id] = copy.id; result.constraints.append(copy)
        }
        return SketchMirror(draft: result, entityIDs: entityIDs, constraintIDs: constraintIDs,
                            reflectionX: transform.x, reflectionY: transform.y, translation: transform.translation)
    }
}

struct SketchReflection {
    private static let roundoff = 16 * Double.ulpOfOne
    let x: Point2, y: Point2, translation: Point2

    init(start: Point2, end: Point2) {
        let delta = end - start, square = delta * delta, lenSq = square.x + square.y
        let diagonal = (square.x - square.y) / lenSq, offDiagonal = (2 * delta.x * delta.y) / lenSq
        if abs(offDiagonal) <= Self.roundoff { let s = diagonal > 0 ? 1.0 : -1.0; x = Point2(s, 0); y = Point2(0, -s) }
        else if abs(diagonal) <= Self.roundoff { let s = offDiagonal > 0 ? 1.0 : -1.0; x = Point2(0, s); y = Point2(s, 0) }
        else { x = Point2(diagonal, offDiagonal); y = Point2(offDiagonal, -diagonal) }
        let first = x * start.x, second = y * start.y, offset = start - first - second
        let noise = Self.roundoff * (simd_abs(start) + simd_abs(first) + simd_abs(second))
        translation = Point2(abs(offset.x) <= noise.x ? 0 : offset.x, abs(offset.y) <= noise.y ? 0 : offset.y)
    }
    private func point(_ v: Point2) -> Point2 { x * v.x + y * v.y + translation }
    func curve(_ source: Curve) -> Curve {
        source.transformed(point: point, arcAngle: { let d = x * cos($0) + y * sin($0); return Curve.positiveAngle(atan2(d.y, d.x)) }, sweepSign: -1)
    }
    func constraint(_ source: SketchConstraint, using entityIDs: [CADID: CADID], axisID: CADID) throws -> SketchConstraint {
        guard source.kind != .lockCurve else { throw SketchError.invalid("Make the projected edge independent before mirroring it.") }
        var refs = try source.refs.map { ref -> SketchRef in
            if let id = ref.entityId, let copy = entityIDs[id] { return copy.ref(ref.role) }
            if ref == .origin {
                guard translation == .zero else {
                    throw SketchError.invalid("The \(source.kind.title) constraint uses the origin. Choose an axis through the origin or edit the constraint.")
                }
                return ref
            }
            if ref.entityId == axisID { throw SketchError.invalid("The \(source.kind.title) constraint uses the mirror axis. Choose an independent axis or edit the constraint.") }
            throw SketchError.invalid("The \(source.kind.title) constraint reaches outside the selection. Select all the curves it connects.")
        }
        let kind = try direction(for: source.kind)
        if source.kind.reversesDistance(to: kind, x: x, y: y) { refs.reverse() }
        var value = source.value
        switch (kind, source.value) {
        case (.angle, .scalar(let angle)):
            let reflected = 2 * Double.pi - angle
            guard reflected > 0, reflected < 2 * .pi else { throw SketchError.invalid("The mirrored angle is outside the supported range.") }
            value = .scalar(reflected)
        case (.fixPoint, .point(let anchor)): value = .point(point(anchor))
        default: break
        }
        return SketchConstraint(kind, refs, value)
    }
    private func direction(for kind: SketchConstraint.Kind) throws -> SketchConstraint.Kind {
        guard let swapped = kind.swappedAxes else { return kind }
        if x.y == 0 { return kind }; if x.x == 0 { return swapped }
        throw SketchError.invalid("The \(kind.title) constraint needs a horizontal, vertical, or 45° mirror axis.")
    }
}

public extension Curve {
    func coincidesWithWholeCurve(_ other: Curve) -> Bool {
        func same(_ a: Double, _ b: Double) -> Bool { abs(a - b) <= 16 * Double.ulpOfOne * max(1, abs(a), abs(b)) }
        func same(_ a: Point2, _ b: Point2) -> Bool { same(a.x, b.x) && same(a.y, b.y) }
        func sameDir(_ a: Double, _ b: Double) -> Bool { same(SketchGeometry2D.unitDirection(a), SketchGeometry2D.unitDirection(b)) }
        switch (self, other) {
        case (.point(let a), .point(let b)): return same(a, b)
        case (.line(let a, let b), .line(let c, let d)): return (same(a, c) && same(b, d)) || (same(a, d) && same(b, c))
        case (.circle(let a, let r), .circle(let b, let s)): return same(r, s) && same(a, b)
        case (.arc(let a, let r, let s1, let w1), .arc(let b, let s, let s2, let w2)):
            return same(r, s) && same(a, b) && ((same(w1, w2) && sameDir(s1, s2)) || (same(w1, -w2) && sameDir(s1, s2 + w2)))
        case (.spline(let a, let b, let c, let d), .spline(let e, let f, let g, let h)):
            return (same(a, e) && same(b, f) && same(c, g) && same(d, h)) || (same(a, h) && same(b, g) && same(c, f) && same(d, e))
        default: return false
        }
    }
}
