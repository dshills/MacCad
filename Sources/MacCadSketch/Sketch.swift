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

    public init() { description = UUID().uuidString.lowercased() }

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
    static let supportedRadiusRange = 0.001...SketchCoordinateSpace.worldLimit

    case line(Point2, Point2)
    case circle(center: Point2, radius: Double)
    case arc(center: Point2, radius: Double, startAngle: Double, sweep: Double)

    public enum Kind: String, Codable, Sendable { case line, circle, arc }
    public var kind: Kind {
        switch self {
        case .line: return .line
        case .circle: return .circle
        case .arc: return .arc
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
        default: return nil
        }
    }

    public var radius: Double? {
        switch self {
        case .circle(_, let r), .arc(_, let r, _, _): return r
        case .line: return nil
        }
    }

    public func distance(to p: Point2) -> Double {
        switch self {
        case .line(let a, let b):
            let direction = b - a
            let squaredLength = simd_length_squared(direction)
            guard squaredLength > 0 else { return simd_distance(p, a) }
            let t = min(1, max(0, simd_dot(p - a, direction) / squaredLength))
            return simd_distance(p, a + t * direction)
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
        }
    }

    public var points: [Point2] {
        switch self {
        case .line(let a, let b): return [a, b]
        case .circle(let c, let r): return Self.sample(c, r, 0, 2 * .pi)
        case .arc(let c, let r, let start, let sweep): return Self.sample(c, r, start, sweep)
        }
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
        }
    }
}

public struct SketchRef: Hashable, Codable, Sendable {
    public enum Role: String, Codable, Sendable { case entity, start, end, center, origin }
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
        case distance, midpoint, length, radius, angle, fixPoint, concentric, tangent, tangentInside

        public var title: String {
            switch self {
            case .equalLength: return "Equal Length"
            case .equalRadius: return "Equal Radius"
            case .fixPoint: return "Fix Point"
            case .tangentInside: return "Internal Tangent"
            default: return rawValue.capitalized
            }
        }
        public var hasScalar: Bool { [.distance, .length, .radius, .angle].contains(self) }
        var referenceCount: Int {
            switch self {
            case .horizontal, .vertical, .length, .radius, .fixPoint: 1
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

public struct SketchDraft: Equatable, Sendable {
    public var entities: [SketchEntity]
    public var constraints: [SketchConstraint]
    public var coordinateSpace: SketchCoordinateSpace
    public init(entities: [SketchEntity] = [], constraints: [SketchConstraint] = [], coordinateSpace: SketchCoordinateSpace = .datum) {
        self.entities = entities
        self.constraints = constraints
        self.coordinateSpace = coordinateSpace
    }

    public func point(_ ref: SketchRef) -> Point2? {
        if ref.role == .origin { return .zero }
        return entities.first { $0.id == ref.entityId }?.curve.point(ref.role)
    }

    public struct ConstraintChoice: Sendable {
        public let kind: SketchConstraint.Kind
        public let references: [SketchRef]
        public let currentValue: SketchConstraint.Value?
    }

    public func constraintChoices(for selection: [SketchRef]) -> [ConstraintChoice] {
        guard (1...2).contains(selection.count), Set(selection).count == selection.count else { return [] }
        let curves = selection.map { ref in entities.first { $0.id == ref.entityId }?.curve }
        let points = zip(selection, curves).map { ref, curve in ref == .origin ? .zero : curve?.point(ref.role) }
        let lines: [Point2?] = zip(selection, curves).map { ref, curve in
            guard ref.role == .entity, case .line(let a, let b) = curve else { return nil }
            return b - a
        }
        let radii = zip(selection, curves).map { ref, curve in ref.role == .entity ? curve?.radius : nil }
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
            case .midpoint:
                guard (points[0] != nil && lines[1] != nil) || (points[1] != nil && lines[0] != nil) else { return nil }
                if lines[0] != nil { refs.reverse() }
                guard refs[0].entityId != refs[1].entityId else { return nil }
            case .fixPoint:
                guard refs[0] != .origin, let position = points[0] else { return nil }
                value = .point(position)
            case .radius:
                guard let radius = radii[0] else { return nil }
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

    public mutating func delete(_ entity: CADID) {
        entities.removeAll { $0.id == entity }
        constraints.removeAll { $0.refs.contains { $0.entityId == entity } }
    }

    /// Creates independent line entities. Coincidence and alignment remain editable constraints.
    @discardableResult
    public mutating func rectangle(_ a: Point2, _ b: Point2, dimensioned: Bool = false,
                                   snapA: SketchRef? = nil, snapB: SketchRef? = nil) throws -> [CADID] {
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
        for (position, snap) in [(a, snapA), (b, snapB)] {
            if let snap, let index = corners.firstIndex(of: position) {
                constraints.append(SketchConstraint(.coincident, [SketchRef(lines[index].id, .start), snap]))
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
