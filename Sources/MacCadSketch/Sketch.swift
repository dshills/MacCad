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

    public var coordinateLimit: Double {
        switch self {
        case .datum: Self.worldLimit
        case .planarFace: Self.faceLimit
        }
    }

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
    public var errorDescription: String? {
        switch self { case .invalid(let message): return message }
    }
}

public struct WireKey: CodingKey, ExpressibleByStringLiteral {
    public let stringValue: String
    public let intValue: Int? = nil
    public init(stringValue: String) { self.stringValue = stringValue }
    public init(stringLiteral value: String) { self.init(stringValue: value) }
    public init?(intValue: Int) { return nil }
}

public extension KeyedDecodingContainer where Key == WireKey {
    func requireKeys(_ allowed: Set<String>) throws {
        if let unknown = allKeys.first(where: { !allowed.contains($0.stringValue) }) {
            throw DecodingError.dataCorruptedError(forKey: unknown, in: self, debugDescription: "Unknown field.")
        }
    }
}

public enum Curve: Equatable, Sendable {
    public static let supportedRadiusRange = 0.001...SketchCoordinateSpace.worldLimit

    case line(Point2, Point2)
    case circle(center: Point2, radius: Double)
    case arc(center: Point2, radius: Double, startAngle: Double, sweep: Double)
    case spline(start: Point2, control1: Point2, control2: Point2, end: Point2)

    public enum Kind: String, Codable, Sendable { case line, circle, arc, spline }
    public var kind: Kind {
        switch self {
        case .line: return .line
        case .circle: return .circle
        case .arc: return .arc
        case .spline: return .spline
        }
    }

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

    public static func positiveAngle(_ radians: Double) -> Double {
        let turn = 2 * Double.pi
        let angle = radians.truncatingRemainder(dividingBy: turn)
        let positive = angle < 0 ? angle + turn : angle
        return positive >= turn ? 0 : positive
    }

    public func point(_ role: SketchRef.Role) -> Point2? {
        switch (self, role) {
        case (.line(let a, _), .start): return a
        case (.line(_, let b), .end): return b
        case (.circle(let center, _), .center), (.arc(let center, _, _, _), .center): return center
        case (.arc(let center, let radius, let angle, _), .start):
            return center + radius * Point2(cos(angle), sin(angle))
        case (.arc(let center, let radius, let angle, let sweep), .end):
            return center + radius * Point2(cos(angle + sweep), sin(angle + sweep))
        case (.spline(let a, _, _, _), .start): return a
        case (.spline(_, let b, _, _), .control1): return b
        case (.spline(_, _, let c, _), .control2): return c
        case (.spline(_, _, _, let d), .end): return d
        default: return nil
        }
    }

    public var radius: Double? {
        switch self {
        case .circle(_, let r), .arc(_, let r, _, _): return r
        case .line, .spline: return nil
        }
    }

    public func translated(by offset: Point2) -> Curve {
        switch self {
        case .line(let a, let b): .line(a + offset, b + offset)
        case .circle(let center, let radius): .circle(center: center + offset, radius: radius)
        case .arc(let center, let radius, let start, let sweep):
            .arc(center: center + offset, radius: radius, startAngle: start, sweep: sweep)
        case .spline(let a, let b, let c, let d):
            .spline(start: a + offset, control1: b + offset, control2: c + offset, end: d + offset)
        }
    }

    public var lineMidpoint: Point2? {
        guard case .line(let start, let end) = self else { return nil }
        return (start + end) * 0.5
    }

    func fixPointLocation(_ role: SketchRef.Role) -> Point2? {
        role == .entity ? lineMidpoint : point(role)
    }

    public func distance(to p: Point2, splineDeviation: Double = 0.001) -> Double {
        switch self {
        case .line(let a, let b):
            return Self.distance(p, toSegmentFrom: a, to: b)
        case .circle(let center, let r):
            return abs(simd_distance(p, center) - r)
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
        let direction = b - a
        let squaredLength = simd_length_squared(direction)
        guard squaredLength > 0 else { return simd_distance(point, a) }
        let t = min(1, max(0, simd_dot(point - a, direction) / squaredLength))
        return simd_distance(point, a + t * direction)
    }

    public var points: [Point2] {
        switch self {
        case .line(let a, let b): return [a, b]
        case .circle(let c, let r): return Self.sample(c, r, 0, 2 * .pi)
        case .arc(let c, let r, let start, let sweep): return Self.sample(c, r, start, sweep)
        case .spline(let a, let b, let c, let d):
            return (0...64).map { sample in
                let t = Double(sample) / 64
                let rest = 1 - t
                return a * (rest * rest * rest) + b * (3 * rest * rest * t)
                    + c * (3 * rest * t * t) + d * (t * t * t)
            }
        }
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
            let ab = (a + b) * 0.5, bc = (b + c) * 0.5, cd = (c + d) * 0.5
            let left = (ab + bc) * 0.5, right = (bc + cd) * 0.5
            let center = (left + right) * 0.5
            subdivide(a, ab, left, center, depth: depth + 1)
            subdivide(center, right, cd, d, depth: depth + 1)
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
        case .line(let a, let b):
            guard coordinates.contains(a), coordinates.contains(b) else { return false }
            let delta = b - a
            let length = simd_length(delta)
            let minimum = SketchConstraint.linearDimensionRange.lowerBound
            if length >= minimum { return true }
            guard length > 0 else { return false }
            // A minimum-length edge can round down when its endpoints are
            // stored far from the local origin. Admit only endpoint roundoff.
            let spacing = Point2(max(a.x.ulp, b.x.ulp), max(a.y.ulp, b.y.ulp))
            let roundoff = 2 * simd_dot(simd_abs(delta) / length, spacing)
            return length + roundoff >= minimum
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

    public init(_ curve: Curve, construction: Bool = false, id: CADID = CADID()) {
        self.id = id
        self.curve = curve
        self.construction = construction
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        id = try object.decode(CADID.self, forKey: "id")
        construction = try object.decode(Bool.self, forKey: "construction")
        let common: Set<String> = ["id", "kind", "construction"]
        switch try object.decode(Curve.Kind.self, forKey: "kind") {
        case .line:
            try object.requireKeys(common.union(["start", "end"]))
            curve = .line(try object.decode(Point2.self, forKey: "start"),
                          try object.decode(Point2.self, forKey: "end"))
        case .circle:
            try object.requireKeys(common.union(["center", "radius"]))
            curve = .circle(center: try object.decode(Point2.self, forKey: "center"),
                            radius: try object.decode(Double.self, forKey: "radius"))
        case .arc:
            try object.requireKeys(common.union(["center", "radius", "startAngle", "sweep"]))
            let angle = try object.decode(Double.self, forKey: "startAngle")
            guard (0..<(2 * .pi)).contains(angle) else { throw SketchError.invalid("Invalid arc start angle.") }
            curve = .arc(center: try object.decode(Point2.self, forKey: "center"),
                         radius: try object.decode(Double.self, forKey: "radius"), startAngle: angle,
                         sweep: try object.decode(Double.self, forKey: "sweep"))
        case .spline:
            try object.requireKeys(common.union(["start", "control1", "control2", "end"]))
            curve = .spline(start: try object.decode(Point2.self, forKey: "start"),
                            control1: try object.decode(Point2.self, forKey: "control1"),
                            control2: try object.decode(Point2.self, forKey: "control2"),
                            end: try object.decode(Point2.self, forKey: "end"))
        }
        guard curve.isValid(in: .planarFace) else { throw SketchError.invalid("Invalid sketch entity dimensions.") }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(id, forKey: "id")
        try object.encode(curve.kind, forKey: "kind")
        try object.encode(construction, forKey: "construction")
        switch curve {
        case .line(let a, let b):
            try object.encode(a, forKey: "start")
            try object.encode(b, forKey: "end")
        case .circle(let c, let r):
            try object.encode(c, forKey: "center")
            try object.encode(r, forKey: "radius")
        case .arc(let c, let r, let angle, let sweep):
            try object.encode(c, forKey: "center")
            try object.encode(r, forKey: "radius")
            try object.encode(Curve.positiveAngle(angle), forKey: "startAngle")
            try object.encode(sweep, forKey: "sweep")
        case .spline(let a, let b, let c, let d):
            try object.encode(a, forKey: "start")
            try object.encode(b, forKey: "control1")
            try object.encode(c, forKey: "control2")
            try object.encode(d, forKey: "end")
        }
    }
}

public struct SketchRef: Hashable, Codable, Sendable {
    public enum Role: String, Codable, Sendable {
        case entity, start, end, center, origin, control1, control2

        var isEndpoint: Bool { self == .start || self == .end }
    }
    public let entityId: CADID?
    public let role: Role

    public init(_ entityId: CADID, _ role: Role) { self.entityId = entityId; self.role = role }
    private init() { entityId = nil; role = .origin }
    public static let origin = SketchRef()

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        try object.requireKeys(["entityId", "role"])
        role = try object.decode(Role.self, forKey: "role")
        entityId = try object.decodeIfPresent(CADID.self, forKey: "entityId")
        guard (role == .origin) == (entityId == nil) else { throw SketchError.invalid("Invalid sketch reference.") }
    }
}

public struct SketchConstraint: Identifiable, Equatable, Codable, Sendable {
    public static let linearDimensionRange = 0.001...200_000.0

    public enum Kind: String, CaseIterable, Codable, Sendable {
        case coincident, horizontal, vertical, parallel, perpendicular, equalLength, equalRadius
        case distance, midpoint, length, radius, angle, fixPoint, concentric, tangent, tangentInside, tangentAtJoin
        case horizontalAlignment, verticalAlignment, lockCurve

        public var title: String {
            switch self {
            case .equalLength: return "Equal Length"
            case .equalRadius: return "Equal Radius"
            case .fixPoint: return "Fix Point"
            case .tangentInside: return "Internal Tangent"
            case .tangentAtJoin: return "Tangent at Join"
            case .horizontalAlignment: return "Horizontal Alignment"
            case .verticalAlignment: return "Vertical Alignment"
            case .lockCurve: return "Projected Curve"
            default: return rawValue.capitalized
            }
        }
        public var hasScalar: Bool { [.distance, .length, .radius, .angle].contains(self) }
        var referenceCount: Int {
            switch self {
            case .horizontal, .vertical, .length, .radius, .fixPoint, .lockCurve: 1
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
        (first == .line && (second == .line || second == .arc)) || (first == .arc && second == .line)
    }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        id = try object.decode(CADID.self, forKey: "id")
        kind = try object.decode(Kind.self, forKey: "kind")
        refs = try object.decode([SketchRef].self, forKey: "refs")
        var keys: Set<String> = ["id", "kind", "refs"]
        if kind.hasScalar {
            value = .scalar(try object.decode(Double.self, forKey: "value"))
            keys.insert("value")
        } else if kind == .fixPoint {
            value = .point(try object.decode(Point2.self, forKey: "value"))
            keys.insert("value")
        }
        try object.requireKeys(keys)
        if kind == .lockCurve, refs.count != 1 || refs[0].role != .entity {
            throw SketchError.invalid("A projected curve constraint requires one entity reference.")
        }
        if kind == .tangentAtJoin,
           refs.count != 2 || !refs.allSatisfy({ $0.role.isEndpoint }) || refs[0].entityId == refs[1].entityId {
            throw SketchError.invalid("Tangent at Join requires endpoints on two different curves.")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: WireKey.self)
        try object.encode(id, forKey: "id")
        try object.encode(kind, forKey: "kind")
        try object.encode(refs, forKey: "refs")
        switch value {
        case .scalar(let value): try object.encode(value, forKey: "value")
        case .point(let point): try object.encode(point, forKey: "value")
        case nil: break
        }
    }
}

public enum SketchSnap: Equatable, Sendable {
    case point(SketchRef)
    case midpoint(CADID)

    public func position(in draft: SketchDraft) -> Point2? {
        switch self {
        case .point(let reference):
            return draft.point(reference)
        case .midpoint(let id):
            return draft.entities.first { $0.id == id }?.curve.lineMidpoint
        }
    }

    public func constraint(for placedPoint: SketchRef) -> SketchConstraint {
        switch self {
        case .point(let reference):
            return SketchConstraint(.coincident, [placedPoint, reference])
        case .midpoint(let id):
            return SketchConstraint(.midpoint, [placedPoint, SketchRef(id, .entity)])
        }
    }
}

public struct SketchDeletion: Equatable, Sendable {
    public let entityIDs: Set<CADID>
    public let constraintIDs: Set<CADID>
    public let outlineIDs: Set<CADID>
    public let patternIDs: Set<CADID>
    public let mirrorIDs: Set<CADID>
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
        self.entities = entities
        self.constraints = constraints
        self.coordinateSpace = coordinateSpace
        self.outlineOffsets = outlineOffsets
        self.rectangularPatterns = rectangularPatterns
        self.circularPatterns = circularPatterns
        self.mirrorLinks = mirrorLinks
    }

    public func point(_ ref: SketchRef) -> Point2? {
        if ref.role == .origin { return .zero }
        return entities.first { $0.id == ref.entityId }?.curve.point(ref.role)
    }

    /// Returns the solved point governed by Fix Point, including a whole line's midpoint.
    public func fixPointLocation(_ ref: SketchRef) -> Point2? {
        if ref.role == .origin { return .zero }
        return entities.first { $0.id == ref.entityId }?.curve.fixPointLocation(ref.role)
    }

    public struct ConstraintChoice: Sendable {
        public let kind: SketchConstraint.Kind
        public let references: [SketchRef]
        public let currentValue: SketchConstraint.Value?
    }

    public func constraintChoices(for selection: [SketchRef]) -> [ConstraintChoice] {
        guard (1...2).contains(selection.count), Set(selection).count == selection.count else { return [] }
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
        func centerRef(_ ref: SketchRef) -> SketchRef {
            ref.entityId.map { SketchRef($0, .center) } ?? .origin
        }
        func duplicate(_ kind: SketchConstraint.Kind, _ refs: [SketchRef]) -> Bool {
            constraints.contains { existing in
                guard existing.kind == kind else { return false }
                let prior = kind == .concentric ? existing.refs.map(centerRef) : existing.refs
                return kind == .midpoint ? prior == refs : Set(prior) == Set(refs)
            }
        }
        return SketchConstraint.Kind.allCases.compactMap { kind in
            guard kind.referenceCount == selection.count else { return nil }
            var refs = selection
            var value: SketchConstraint.Value?
            switch kind {
            case .horizontal, .vertical, .length:
                guard let direction = lines[0] else { return nil }
                if kind == .length { value = .scalar(simd_length(direction)) }
            case .parallel, .perpendicular, .equalLength, .angle:
                guard let a = lines[0], let b = lines[1] else { return nil }
                if kind == .angle {
                    value = .scalar(Curve.positiveAngle(atan2(b.y, b.x) - atan2(a.y, a.x)))
                }
            case .coincident, .distance:
                guard let a = points[0], let b = points[1] else { return nil }
                if kind == .coincident, let entity = refs[0].entityId, entity == refs[1].entityId { return nil }
                if kind == .distance { value = .scalar(simd_distance(a, b)) }
            case .horizontalAlignment, .verticalAlignment:
                guard points[0] != nil, points[1] != nil else { return nil }
            case .midpoint:
                guard (points[0] != nil && lines[1] != nil) || (points[1] != nil && lines[0] != nil) else { return nil }
                if lines[0] != nil { refs.reverse() }
                guard refs[0].entityId != refs[1].entityId else { return nil }
            case .fixPoint:
                guard refs[0] != .origin, refs[0].entityId.map(locked.contains) != true,
                      let position = curves[0]?.fixPointLocation(refs[0].role) else { return nil }
                value = .point(position)
            case .radius:
                guard refs[0].entityId.map(locked.contains) != true, let radius = radii[0] else { return nil }
                value = .scalar(radius)
            case .equalRadius:
                guard radii[0] != nil, radii[1] != nil else { return nil }
            case .concentric:
                guard let a = centers[0], let b = centers[1], a != b else { return nil }
                refs = [a, b]
            case .tangent:
                guard radii[0] != nil && (radii[1] != nil || lines[1] != nil)
                   || radii[1] != nil && lines[0] != nil else { return nil }
            case .tangentInside:
                guard radii[0] != nil, radii[1] != nil else { return nil }
            case .tangentAtJoin:
                guard let first = curves[0]?.kind, let second = curves[1]?.kind,
                      SketchConstraint.supportsTangentJoin(first, second),
                      refs.allSatisfy({ $0.role.isEndpoint }),
                      duplicate(.coincident, refs) else { return nil }
            case .lockCurve:
                return nil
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
                let opposite = endsAtAdjacent ? a : b
                let fourth = Point2(corner.x, opposite.y)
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

        var outlines: Set<CADID> = []
        // The validated order places every generated source before the links that use it.
        for link in outlineOffsets where !removed.isDisjoint(with: link.sourceIDs) || !removed.isDisjoint(with: link.outputIDs) {
            outlines.insert(link.id)
            removed.formUnion(link.outputIDs.lazy.filter(existing.contains))
        }
        var patterns: Set<CADID> = []
        for link in sketchPatterns where !removed.isDisjoint(with: link.sourceIDs) || !removed.isDisjoint(with: link.outputIDs) {
            patterns.insert(link.id)
            removed.formUnion(link.outputIDs.intersection(existing))
        }
        var mirrors: Set<CADID> = []
        for link in mirrorLinks where removed.contains(link.axisID) || !removed.isDisjoint(with: link.sourceIDs)
            || !removed.isDisjoint(with: link.outputIDs) {
            mirrors.insert(link.id)
            removed.formUnion(link.outputIDs.intersection(existing))
        }
        let incident = constraints.lazy.filter { constraint in
            constraint.refs.contains { $0.entityId.map(removed.contains) ?? false }
        }.map(\.id)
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

    public mutating func delete(_ entity: CADID) {
        delete([entity])
    }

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
        entities += lines
        for (index, line) in lines.enumerated() {
            constraints.append(SketchConstraint(.coincident, [SketchRef(line.id, .end), SketchRef(lines[(index + 1) % 4].id, .start)]))
            constraints.append(SketchConstraint(index % 2 == 0 ? .horizontal : .vertical, [SketchRef(line.id, .entity)]))
        }
        for (position, snap) in [(a, attachingFirst), (b, attachingOpposite)] {
            if let snap, let index = corners.firstIndex(of: position) {
                constraints.append(snap.constraint(for: SketchRef(lines[index].id, .start)))
            }
        }
        if dimensioned {
            constraints += [
                SketchConstraint(.fixPoint, [SketchRef(lines[0].id, .start)], .point(low)),
                SketchConstraint(.length, [SketchRef(lines[0].id, .entity)], .scalar(high.x - low.x)),
                SketchConstraint(.length, [SketchRef(lines[1].id, .entity)], .scalar(high.y - low.y))
            ]
        }
        return lines.map(\.id)
    }

    public enum RectanglePlacement: String, CaseIterable, Sendable {
        case lowerLeft = "Lower left"
        case center = "Center"

        fileprivate func bounds(at anchor: Point2, size: Point2) -> (lower: Point2, upper: Point2) {
            switch self {
            case .lowerLeft: return (anchor, anchor + size)
            case .center: return (anchor - size / 2, anchor + size / 2)
            }
        }
    }

    public struct RectangleDimensions: Sendable {
        public let anchor: CADID
        public let width: CADID
        public let height: CADID
        public let edgeIDs: [CADID]
    }

    /// Adds a dimensioned box whose specified placement point remains fixed during resizing.
    @discardableResult
    public mutating func positionedRectangle(anchor: Point2, placement: RectanglePlacement,
                                              width: Double, height: Double) throws -> RectangleDimensions {
        let range = SketchConstraint.linearDimensionRange
        guard range.contains(width), range.contains(height) else {
            throw SketchError.invalid("Enter an overall width and height from 0.001 to 200,000 mm.")
        }
        let (lower, upper) = placement.bounds(at: anchor, size: Point2(width, height))
        let edges = try rectangle(lower, upper)
        let opposite = SketchRef(edges[2], .start)
        let position = appendRectangleAnchor(at: anchor, placement: placement,
                                             lower: (lower, SketchRef(edges[0], .start)),
                                             upper: (upper, opposite, opposite))
        let drivingWidth = SketchConstraint(.length, [SketchRef(edges[0], .entity)], .scalar(width))
        let drivingHeight = SketchConstraint(.length, [SketchRef(edges[1], .entity)], .scalar(height))
        constraints += [drivingWidth, drivingHeight]
        return RectangleDimensions(anchor: position, width: drivingWidth.id, height: drivingHeight.id, edgeIDs: edges)
    }

    private mutating func appendRectangleAnchor(at anchor: Point2, placement: RectanglePlacement,
                                                lower: (position: Point2, corner: SketchRef),
                                                upper: (position: Point2, x: SketchRef, y: SketchRef)) -> CADID {
        var reference = lower.corner
        if placement == .center {
            let diagonal = SketchEntity(.line(lower.position, upper.position), construction: true)
            reference = SketchRef(diagonal.id, .entity)
            let diagonalStart = SketchRef(diagonal.id, .start)
            let diagonalEnd = SketchRef(diagonal.id, .end)
            entities.append(diagonal)
            constraints += [
                SketchConstraint(.coincident, [diagonalStart, lower.corner]),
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

    public struct RoundedRectangleDimensions: Sendable {
        public let anchor: CADID
        public let width: CADID
        public let height: CADID
        public let radius: CADID
        public let edgeIDs: [CADID]
    }

    /// Adds an analytic rounded boundary with independent overall dimensions and a common corner radius.
    @discardableResult
    public mutating func positionedRoundedRectangle(lowerLeft: Point2, width: Double, height: Double,
                                                    radius: Double) throws -> RoundedRectangleDimensions {
        try positionedRoundedRectangle(anchor: lowerLeft, placement: .lowerLeft, width: width, height: height, radius: radius)
    }

    @discardableResult
    public mutating func positionedRoundedRectangle(anchor: Point2, placement: RectanglePlacement,
                                                    width: Double, height: Double, radius: Double) throws -> RoundedRectangleDimensions {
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
            Point2(upperRight.x - radius, lowerLeft.y + radius),
            upperRight - Point2(repeating: radius),
            Point2(lowerLeft.x + radius, upperRight.y - radius),
            lowerLeft + Point2(repeating: radius)
        ]
        let quarterTurn = Double.pi / 2
        let corners = centers.enumerated().map { index, center in
            SketchEntity(.arc(center: center, radius: radius,
                              startAngle: Curve.positiveAngle(Double(index - 1) * quarterTurn), sweep: quarterTurn))
        }
        let radial = [Point2(0, -radius), Point2(radius, 0), Point2(0, radius), Point2(-radius, 0)]
        let sides = centers.indices.map { index in
            let previous = (index + centers.count - 1) % centers.count
            return SketchEntity(.line(centers[previous] + radial[index], centers[index] + radial[index]))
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

        let origin = SketchRef(widthGuide.id, .start)
        let right = SketchRef(widthGuide.id, .end)
        let top = SketchRef(heightGuide.id, .end)
        let widthLine = SketchRef(widthGuide.id, .entity)
        let heightLine = SketchRef(heightGuide.id, .entity)
        let firstArc = SketchRef(corners[0].id, .entity)
        let drivingWidth = SketchConstraint(.length, [widthLine], .scalar(width))
        let drivingHeight = SketchConstraint(.length, [heightLine], .scalar(height))
        let drivingRadius = SketchConstraint(.radius, [firstArc], .scalar(radius))
        var additions = [
            drivingWidth, drivingHeight, drivingRadius,
            SketchConstraint(.horizontal, [widthLine]),
            SketchConstraint(.vertical, [heightLine]),
            SketchConstraint(.coincident, [origin, SketchRef(heightGuide.id, .start)])
        ]
        let supportingPoints = [origin, right, top, origin]
        for index in sides.indices {
            let previous = (index + sides.count - 1) % sides.count
            let start = SketchRef(sides[index].id, .start)
            let end = SketchRef(sides[index].id, .end)
            let previousEnd = SketchRef(corners[previous].id, .end)
            let cornerStart = SketchRef(corners[index].id, .start)
            let alignment: SketchConstraint.Kind = index.isMultiple(of: 2) ? .horizontalAlignment : .verticalAlignment
            additions += [
                SketchConstraint(alignment, [start, supportingPoints[index]]),
                SketchConstraint(alignment, [end, supportingPoints[index]]),
                SketchConstraint(.coincident, [previousEnd, start]),
                SketchConstraint(.tangentAtJoin, [previousEnd, start]),
                SketchConstraint(.coincident, [end, cornerStart]),
                SketchConstraint(.tangentAtJoin, [end, cornerStart])
            ]
            if index > 0 {
                additions.append(SketchConstraint(.equalRadius, [firstArc, SketchRef(corners[index].id, .entity)]))
            }
        }
        entities += profile + [widthGuide, heightGuide]
        let position = appendRectangleAnchor(at: anchor, placement: placement, lower: (lowerLeft, origin),
                                             upper: (upperRight, right, top))
        constraints += additions
        return RoundedRectangleDimensions(anchor: position, width: drivingWidth.id, height: drivingHeight.id,
                                          radius: drivingRadius.id, edgeIDs: profile.map(\.id))
    }

    public enum PolygonOrientation: String, CaseIterable, Sendable {
        case flatBottom = "Flat bottom"
        case vertexRight = "Vertex right"
    }

    public static let polygonSideRange = 3...16

    public struct PolygonDimensions: Sendable {
        public let anchor: CADID
        public let radius: CADID
        public let edgeIDs: [CADID]
    }

    /// Creates a regular boundary with an editable center and circumradius. Construction spokes keep the vertices on that radius.
    @discardableResult
    public mutating func positionedRegularPolygon(center: Point2, radius: Double, sides: Int,
                                                  orientation: PolygonOrientation) throws -> PolygonDimensions {
        guard Self.polygonSideRange.contains(sides) else { throw SketchError.invalid("Enter a polygon side count from 3 to 16.") }
        guard Curve.supportedRadiusRange.contains(radius), coordinateSpace.contains(center) else {
            throw SketchError.invalid("Enter a valid polygon center and radius.")
        }

        let increment = 2 * Double.pi / Double(sides)
        let startAngle = orientation == .flatBottom ? -(Double.pi + increment) / 2 : 0
        let vertices = (0..<sides).map { index in
            let angle = startAngle + Double(index) * increment
            return center + radius * Point2(cos(angle), sin(angle))
        }
        let edges = vertices.indices.map { SketchEntity(.line(vertices[$0], vertices[($0 + 1) % sides])) }
        let spokes = vertices.map { SketchEntity(.line(center, $0), construction: true) }
        guard (edges + spokes).allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("Keep the polygon inside the sketch coordinate range and each side at least 0.001 mm long.")
        }

        let centerReference = SketchRef(spokes[0].id, .start)
        let firstSpoke = SketchRef(spokes[0].id, .entity)
        let anchor = SketchConstraint(.fixPoint, [centerReference], .point(center))
        let drivingRadius = SketchConstraint(.length, [firstSpoke], .scalar(radius))
        let horizontal = orientation == .flatBottom ? SketchRef(edges[0].id, .entity) : firstSpoke
        var additions = [anchor, drivingRadius, SketchConstraint(.horizontal, [horizontal])]
        for index in vertices.indices {
            let edge = edges[index].id
            let nextEdge = edges[(index + 1) % sides].id
            let spoke = spokes[index].id
            additions += [
                SketchConstraint(.coincident, [SketchRef(edge, .end), SketchRef(nextEdge, .start)]),
                SketchConstraint(.coincident, [SketchRef(spoke, .end), SketchRef(edge, .start)])
            ]
            if index > 0 {
                let reference = SketchRef(spoke, .entity)
                additions += [
                    SketchConstraint(.coincident, [centerReference, SketchRef(spoke, .start)]),
                    SketchConstraint(.equalLength, [firstSpoke, reference]),
                    SketchConstraint(.angle, [firstSpoke, reference], .scalar(Double(index) * increment))
                ]
            }
        }
        entities += edges + spokes
        constraints += additions
        return PolygonDimensions(anchor: anchor.id, radius: drivingRadius.id, edgeIDs: edges.map(\.id))
    }

    public enum SlotAxis: String, CaseIterable, Sendable {
        case horizontal = "Horizontal"
        case vertical = "Vertical"
    }

    public struct SlotDimensions: Sendable {
        public let anchor: CADID
        public let centerDistance: CADID
        public let radius: CADID
    }

    /// Adds an analytic capsule profile whose origin and dimensions remain editable.
    @discardableResult
    public mutating func positionedSlot(firstCenter: Point2, centerDistance: Double, radius: Double,
                                        axis: SlotAxis) throws -> SlotDimensions {
        guard SketchConstraint.linearDimensionRange.contains(centerDistance),
              Curve.supportedRadiusRange.contains(radius) else {
            throw SketchError.invalid("Enter a center distance from 0.001 to 200,000 mm and a width from 0.002 to 200,000 mm.")
        }
        let direction = axis == .horizontal ? Point2(1, 0) : Point2(0, 1)
        let across = radius * Point2(-direction.y, direction.x)
        let secondCenter = firstCenter + centerDistance * direction
        let margin = Point2(repeating: radius)
        guard coordinateSpace.contains(firstCenter - margin), coordinateSpace.contains(secondCenter + margin) else {
            throw SketchError.invalid("Place the entire slot within the sketch coordinate range.")
        }

        let centerline = SketchEntity(.line(firstCenter, secondCenter), construction: true)
        let incoming = SketchEntity(.line(firstCenter - across, secondCenter - across))
        let outgoing = SketchEntity(.line(secondCenter + across, firstCenter + across))
        let farCap = SketchEntity(.arc(center: secondCenter, radius: radius,
                                      startAngle: axis == .horizontal ? 3 * .pi / 2 : 0, sweep: .pi))
        let nearCap = SketchEntity(.arc(center: firstCenter, radius: radius,
                                       startAngle: axis == .horizontal ? .pi / 2 : .pi, sweep: .pi))
        let profile = [incoming, farCap, outgoing, nearCap]
        guard centerline.curve.isValid(in: coordinateSpace),
              profile.allSatisfy({ $0.curve.isValid(in: coordinateSpace) }) else {
            throw SketchError.invalid("The slot dimensions are too small for its sketch coordinates.")
        }

        let first = SketchRef(centerline.id, .start), second = SketchRef(centerline.id, .end)
        let anchor = SketchConstraint(.fixPoint, [first], .point(firstCenter))
        let span = SketchConstraint(.length, [SketchRef(centerline.id, .entity)], .scalar(centerDistance))
        let drivingRadius = SketchConstraint(.radius, [SketchRef(nearCap.id, .entity)], .scalar(radius))
        let alignment: SketchConstraint.Kind = axis == .horizontal ? .verticalAlignment : .horizontalAlignment
        let nearCenter = SketchRef(nearCap.id, .center), farCenter = SketchRef(farCap.id, .center)
        entities += profile + [centerline]
        constraints += [
            anchor, span, drivingRadius,
            SketchConstraint(axis == .horizontal ? .horizontal : .vertical, [SketchRef(centerline.id, .entity)]),
            SketchConstraint(.coincident, [first, nearCenter]),
            SketchConstraint(.coincident, [second, farCenter]),
            SketchConstraint(.equalRadius, [SketchRef(nearCap.id, .entity), SketchRef(farCap.id, .entity)])
        ]
        for (index, entity) in profile.enumerated() {
            let next = profile[(index + 1) % profile.count]
            constraints.append(SketchConstraint(.coincident, [SketchRef(entity.id, .end), SketchRef(next.id, .start)]))
        }
        // Each endpoint lies on the diameter across the centerline. The arc's
        // initial sweep selects which side of that diameter closes the slot.
        for cap in [nearCap, farCap] {
            let center = SketchRef(cap.id, .center)
            constraints.append(SketchConstraint(alignment, [center, SketchRef(cap.id, .start)]))
            constraints.append(SketchConstraint(alignment, [center, SketchRef(cap.id, .end)]))
        }
        return SlotDimensions(anchor: anchor.id, centerDistance: span.id, radius: drivingRadius.id)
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
    public let moved: Set<CADID>
    public let derived: Set<CADID>
    public let translatedFixedConstraints: Set<CADID>
}

public extension SketchDraft {
    func translating(_ selected: Set<CADID>, by offset: Point2,
                     excludingProjected projected: Set<CADID> = []) throws -> SketchTranslation {
        guard !selected.isEmpty else { throw SketchError.invalid("Select whole sketch curves to move.") }
        guard selected.isSubset(of: Set(entities.map(\.id))) else {
            throw SketchError.invalid("One or more selected curves are unavailable.")
        }
        guard offset.x.isFinite, offset.y.isFinite, offset != .zero else {
            throw SketchError.invalid("Enter a finite, nonzero distance along X or Y.")
        }
        guard selected.isDisjoint(with: projected) else {
            throw SketchError.invalid("Make the projected edge independent before moving it.")
        }

        try validateOutlineOffsets()
        try validateLinkedSketchCopies()
        guard selected.isDisjoint(with: linkedPatternEntities) else {
            throw SketchError.invalid("Move the pattern source curves or make the pattern independent before moving its copies.")
        }
        guard selected.isDisjoint(with: linkedMirrorEntities) else {
            throw SketchError.invalid("Move the mirror source or axis, or make the copies independent before moving them.")
        }
        var moved = selected.subtracting(linkedOutlineEntities)
        var derived = Set<CADID>()
        for link in outlineOffsets {
            try Task.checkCancellation()
            let movedSource = !moved.isDisjoint(with: link.sourceIDs)
            guard movedSource || !selected.isDisjoint(with: link.outputIDs) else { continue }
            guard link.sourceIDs.allSatisfy(moved.contains) else {
                throw SketchError.invalid("Select every curve in the linked offset’s source boundary or make the offset independent.")
            }
            moved.formUnion(link.outputIDs)
            derived.formUnion(link.outputIDs)
        }
        let affectedPatterns = sketchPatterns.filter { !moved.isDisjoint(with: $0.sourceIDs) }
        let affectedMirrors = mirrorLinks.filter { moved.contains($0.axisID) || !moved.isDisjoint(with: $0.sourceIDs) }
        let affectedCopies = Set(affectedPatterns.flatMap(\.outputIDs) + affectedMirrors.flatMap(\.outputIDs))

        var result = self
        var fixedConstraints = Set<CADID>()
        for (index, constraint) in constraints.enumerated() {
            let references = constraint.refs.compactMap(\.entityId)
            guard !moved.isDisjoint(with: references) else { continue }
            if constraint.kind == .lockCurve {
                throw SketchError.invalid("Make the projected edge independent before moving it.")
            }
            if constraint.refs.contains(.origin) {
                throw SketchError.invalid("The \(constraint.kind.title) constraint uses the sketch origin. Edit the constraint before moving these curves.")
            }
            guard references.allSatisfy(moved.contains) else {
                throw SketchError.invalid("The \(constraint.kind.title) constraint reaches outside the selection. Select all the curves it connects.")
            }
            if case .point(let fixed)? = constraint.value, constraint.kind == .fixPoint {
                let point = fixed + offset
                guard coordinateSpace.contains(point) else {
                    throw SketchError.invalid("A moved fixed point would exceed the sketch coordinate limits.")
                }
                if point != fixed {
                    result.constraints[index].value = .point(point)
                    fixedConstraints.insert(constraint.id)
                }
            }
        }

        let carried = moved.union(affectedCopies)
        let stationary = entities.filter { !carried.contains($0.id) }
        for (index, entity) in entities.enumerated() where moved.contains(entity.id) {
            try Task.checkCancellation()
            let curve = entity.curve.translated(by: offset)
            guard curve.isValid(in: coordinateSpace) else {
                throw SketchError.invalid("A moved curve would exceed the sketch coordinate or size limits.")
            }
            guard !stationary.contains(where: { curve.coincidesWithWholeCurve($0.curve) }) else {
                throw SketchError.invalid("A moved curve would coincide with a stationary curve.")
            }
            result.entities[index].curve = curve
        }
        guard result.entities != entities else {
            throw SketchError.invalid("The entered distance is too small to move the selected curves.")
        }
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
            derived.formUnion(affectedCopies)
            moved.formUnion(affectedCopies)
        }
        return SketchTranslation(draft: result, moved: moved, derived: derived,
                                 translatedFixedConstraints: fixedConstraints)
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
    public let entityIDs: [CADID: CADID]
    public let constraintIDs: [CADID: CADID]
    public let outlineIDs: [CADID: CADID]
    public let translation: Point2
}

public extension SketchDraft {
    func clipboardGeometry(for selected: Set<CADID>, excludingConstraints: Set<CADID> = []) throws -> SketchClipboardGeometry {
        let copies = entities.filter { selected.contains($0.id) }
        guard let first = copies.first else { throw SketchError.invalid("Select sketch curves to copy.") }
        guard Set(copies.map(\.id)) == selected, let anchor = first.curve.point(.start) ?? first.curve.point(.center) else {
            throw SketchError.invalid("One or more selected curves are unavailable.")
        }
        let copiedConstraints = constraints.filter { constraint in
            constraint.kind != .lockCurve && !excludingConstraints.contains(constraint.id)
                && constraint.refs.allSatisfy { $0.entityId.map(selected.contains) == true }
        }
        let copiedOutlines = outlineOffsets.filter { link in
            link.sourceIDs.allSatisfy(selected.contains) && link.outputIDs.allSatisfy(selected.contains)
        }
        let geometry = SketchClipboardGeometry(entities: copies, constraints: copiedConstraints,
                                               outlineOffsets: copiedOutlines, anchor: anchor)
        try geometry.validate(in: coordinateSpace)
        return geometry
    }

    func pasting(_ geometry: SketchClipboardGeometry, at anchor: Point2) throws -> SketchPaste {
        // A face sketch can author coordinates beyond the datum range. Validate its payload in the widest
        // supported space before applying the destination's actual coordinate limits.
        try geometry.validate(in: .planarFace)
        let offset = anchor - geometry.anchor
        guard coordinateSpace.contains(anchor), offset.x.isFinite, offset.y.isFinite else {
            throw SketchError.invalid("Choose a paste location within the sketch coordinate limits.")
        }
        var result = self
        var entityIDs: [CADID: CADID] = [:], constraintIDs: [CADID: CADID] = [:], outlineIDs: [CADID: CADID] = [:]
        var usedIDs = Set(entities.map(\.id) + constraints.map(\.id) + outlineOffsets.map(\.id))
        usedIDs.formUnion(geometry.entities.map(\.id))
        usedIDs.formUnion(geometry.constraints.map(\.id))
        usedIDs.formUnion(geometry.outlineOffsets.map(\.id))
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
            guard !result.entities.contains(where: { curve.coincidesWithWholeCurve($0.curve) }) else {
                throw SketchError.invalid("A pasted curve would coincide with geometry already in the sketch.")
            }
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
        case (.length, .scalar(let length)), (.distance, .scalar(let length)):
            guard Self.linearDimensionRange.contains(length) else { return false }
        case (_, nil) where kind != .fixPoint && !kind.hasScalar: break
        default: return false
        }

        func point(_ index: Int) -> Bool { referenced[index].point(refs[index].role) != nil }
        func line(_ index: Int) -> Bool { refs[index].role == .entity && referenced[index].kind == .line }
        func round(_ index: Int) -> Bool { refs[index].role == .entity && referenced[index].radius != nil }
        switch kind {
        case .horizontal, .vertical, .length, .parallel, .perpendicular, .equalLength, .angle:
            return refs.indices.allSatisfy(line)
        case .radius, .equalRadius:
            return refs.indices.allSatisfy(round)
        case .fixPoint:
            return referenced[0].fixPointLocation(refs[0].role) != nil
        case .coincident, .distance:
            return refs.indices.allSatisfy(point)
        case .horizontalAlignment, .verticalAlignment:
            return refs[0] != refs[1] && refs.indices.allSatisfy(point)
        case .midpoint:
            return point(0) && line(1)
        case .concentric:
            return refs.indices.allSatisfy { index in
                referenced[index].radius != nil && (refs[index].role == .entity || refs[index].role == .center)
            }
        case .tangent:
            return refs[0] != refs[1] && (round(0) && (round(1) || line(1)) || line(0) && round(1))
        case .tangentInside:
            return refs[0] != refs[1] && round(0) && round(1)
        case .tangentAtJoin:
            return refs.allSatisfy { $0.role.isEndpoint }
                && Self.supportsTangentJoin(referenced[0].kind, referenced[1].kind)
        case .lockCurve:
            return false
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
    public let reflectionX: Point2
    public let reflectionY: Point2
    public let translation: Point2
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
        var result = self
        var entityIDs: [CADID: CADID] = [:]
        var constraintIDs: [CADID: CADID] = [:]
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
    let x: Point2
    let y: Point2
    let translation: Point2

    init(start: Point2, end: Point2) {
        let delta = end - start
        let square = delta * delta
        let lengthSquared = square.x + square.y
        let diagonal = (square.x - square.y) / lengthSquared
        let offDiagonal = (2 * delta.x * delta.y) / lengthSquared
        // Keep exact zeros and sign changes on principal and diagonal axes,
        // including axes whose coordinates have only floating-point noise.
        if abs(offDiagonal) <= Self.roundoff {
            let sign = diagonal > 0 ? 1.0 : -1.0
            x = Point2(sign, 0)
            y = Point2(0, -sign)
        } else if abs(diagonal) <= Self.roundoff {
            let sign = offDiagonal > 0 ? 1.0 : -1.0
            x = Point2(0, sign)
            y = Point2(sign, 0)
        } else {
            x = Point2(diagonal, offDiagonal)
            y = Point2(offDiagonal, -diagonal)
        }
        let first = x * start.x, second = y * start.y
        let offset = start - first - second
        let noise = Self.roundoff * (simd_abs(start) + simd_abs(first) + simd_abs(second))
        translation = Point2(abs(offset.x) <= noise.x ? 0 : offset.x, abs(offset.y) <= noise.y ? 0 : offset.y)
    }

    private func point(_ value: Point2) -> Point2 {
        x * value.x + y * value.y + translation
    }

    func curve(_ source: Curve) -> Curve {
        switch source {
        case .line(let a, let b):
            return .line(point(a), point(b))
        case .circle(let center, let radius):
            return .circle(center: point(center), radius: radius)
        case .arc(let center, let radius, let angle, let sweep):
            let direction = x * cos(angle) + y * sin(angle)
            return .arc(center: point(center), radius: radius,
                        startAngle: Curve.positiveAngle(atan2(direction.y, direction.x)), sweep: -sweep)
        case .spline(let a, let b, let c, let d):
            return .spline(start: point(a), control1: point(b), control2: point(c), end: point(d))
        }
    }

    func constraint(_ source: SketchConstraint, using entityIDs: [CADID: CADID], axisID: CADID) throws -> SketchConstraint {
        guard source.kind != .lockCurve else {
            throw SketchError.invalid("Make the projected edge independent before mirroring it.")
        }
        let refs = try source.refs.map { ref -> SketchRef in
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
        var value = source.value
        switch (kind, source.value) {
        case (.angle, .scalar(let angle)):
            let reflected = 2 * Double.pi - angle
            guard reflected > 0, reflected < 2 * .pi else {
                throw SketchError.invalid("The mirrored angle is outside the supported range.")
            }
            value = .scalar(reflected)
        case (.fixPoint, .point(let anchor)):
            value = .point(point(anchor))
        default: break
        }
        return SketchConstraint(kind, refs, value)
    }

    private func direction(for kind: SketchConstraint.Kind) throws -> SketchConstraint.Kind {
        let swapped: SketchConstraint.Kind
        switch kind {
        case .horizontal: swapped = .vertical
        case .vertical: swapped = .horizontal
        case .horizontalAlignment: swapped = .verticalAlignment
        case .verticalAlignment: swapped = .horizontalAlignment
        default: return kind
        }
        if x.y == 0 { return kind }
        if x.x == 0 { return swapped }
        throw SketchError.invalid("The \(kind.title) constraint needs a horizontal, vertical, or 45° mirror axis.")
    }
}

extension Curve {
    func coincidesWithWholeCurve(_ other: Curve) -> Bool {
        // Compare whole curves at floating-point precision. A nearby curve
        // must still be available for the normal sketch/profile validation.
        func same(_ a: Double, _ b: Double) -> Bool {
            abs(a - b) <= 16 * Double.ulpOfOne * max(1, abs(a), abs(b))
        }
        func same(_ a: Point2, _ b: Point2) -> Bool { same(a.x, b.x) && same(a.y, b.y) }
        func sameDirection(_ a: Double, _ b: Double) -> Bool {
            same(Point2(cos(a), sin(a)), Point2(cos(b), sin(b)))
        }
        switch (self, other) {
        case (.line(let a, let b), .line(let c, let d)):
            return (same(a, c) && same(b, d)) || (same(a, d) && same(b, c))
        case (.circle(let a, let r), .circle(let b, let s)):
            return same(r, s) && same(a, b)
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
