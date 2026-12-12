import Foundation
import simd

/// A cell is identified by source spans and their junctions, independently of entity order.
public struct SketchRegionReference: Codable, Hashable, Sendable {
    fileprivate struct Contact: Codable, Hashable, Sendable, Comparable {
        enum Kind: String, Codable, Sendable { case lineCircle, circleCircle, arcEndpoint }

        let kind: Kind
        let first: CADID
        let second: CADID
        // For a line and a circle, the line comes first and the roots are ordered along it.
        // For two circles, order the IDs and measure the branch across their center line.
        // For an arc endpoint, both IDs name the arc and positive marks its CCW end.
        let positive: Bool

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.first != rhs.first { return lhs.first < rhs.first }
            if lhs.second != rhs.second { return lhs.second < rhs.second }
            if lhs.kind != rhs.kind { return lhs.kind.rawValue < rhs.kind.rawValue }
            return !lhs.positive && rhs.positive
        }

        func remapping(_ remap: (CADID) throws -> CADID) rethrows -> Self {
            let a = try remap(first), b = try remap(second)
            if kind == .circleCircle, b < a { return Self(kind: kind, first: b, second: a, positive: !positive) }
            return Self(kind: kind, first: a, second: b, positive: positive)
        }

        var signature: String { "\(first):\(second):\(kind.rawValue):\(positive ? "+" : "-")" }
    }

    fileprivate struct Junction: Comparable {
        let curves: [CADID]
        let contacts: [Contact]

        static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.curves != rhs.curves { return lhs.curves.lexicographicallyPrecedes(rhs.curves) }
            return lhs.contacts.lexicographicallyPrecedes(rhs.contacts)
        }

        func isValid(for source: CADID) -> Bool {
            (2...SketchRegions.maximumJunctionCurves).contains(curves.count)
                && curves.contains(source) && curves == Array(Set(curves)).sorted()
                && contacts == Array(Set(contacts)).sorted()
                && contacts.count <= curves.count * (curves.count + 1) / 2
                && contacts.allSatisfy { contact in
                    guard curves.contains(contact.first), curves.contains(contact.second) else { return false }
                    switch contact.kind {
                    case .arcEndpoint: return contact.first == contact.second
                    case .lineCircle: return contact.first != contact.second
                    case .circleCircle: return contact.first < contact.second
                    }
                }
        }

        func remapping(_ remap: (CADID) throws -> CADID) rethrows -> Self {
            try Self(curves: curves.map(remap).sorted(), contacts: contacts.map { try $0.remapping(remap) }.sorted())
        }

        var signature: String {
            let ids = curves.map(\.description).joined(separator: ",")
            return contacts.isEmpty ? ids : ids + "@" + contacts.map(\.signature).joined(separator: ",")
        }
    }

    public struct Span: Codable, Hashable, Sendable, Comparable {
        fileprivate enum Shape: String, Codable, Sendable { case clockwise, counterclockwise, circle }

        public let curve: CADID
        public let firstJunction: [CADID]
        public let lastJunction: [CADID]
        private let firstContacts: [Contact]?
        private let lastContacts: [Contact]?
        fileprivate let shape: Shape?

        private var first: Junction { Junction(curves: firstJunction, contacts: firstContacts ?? []) }
        private var last: Junction { Junction(curves: lastJunction, contacts: lastContacts ?? []) }

        fileprivate init(curve: CADID, from start: Junction, to end: Junction, circular: Bool) {
            self.curve = curve
            let (first, last) = start < end ? (start, end) : (end, start)
            firstJunction = first.curves
            lastJunction = last.curves
            firstContacts = first.contacts.isEmpty ? nil : first.contacts
            lastContacts = last.contacts.isEmpty ? nil : last.contacts
            shape = circular ? (start < end ? .counterclockwise : .clockwise) : nil
        }

        fileprivate init(circle: CADID) {
            curve = circle
            firstJunction = []
            lastJunction = []
            firstContacts = nil
            lastContacts = nil
            shape = .circle
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: WireKey.self)
            let curve = try object.decode(CADID.self, forKey: "curve")
            let shape = try object.decodeIfPresent(Shape.self, forKey: "shape")
            let first = try Junction(curves: object.decode([CADID].self, forKey: "firstJunction"),
                                     contacts: object.decodeIfPresent([Contact].self, forKey: "firstContacts") ?? [])
            let last = try Junction(curves: object.decode([CADID].self, forKey: "lastJunction"),
                                    contacts: object.decodeIfPresent([Contact].self, forKey: "lastContacts") ?? [])
            guard Set(object.allKeys.map(\.stringValue)).isSubset(of: [
                "curve", "firstJunction", "lastJunction", "firstContacts", "lastContacts", "shape"
            ]) else { throw SketchError.invalid("Invalid sketch region span.") }
            if shape == .circle {
                guard first.curves.isEmpty, last.curves.isEmpty, first.contacts.isEmpty, last.contacts.isEmpty else {
                    throw SketchError.invalid("A whole circle cannot have sketch region junctions.")
                }
                self.init(circle: curve)
                return
            }
            guard first.isValid(for: curve), last.isValid(for: curve), first != last,
                  shape == nil || first < last else {
                throw SketchError.invalid("Invalid sketch region junction.")
            }
            let (start, end) = shape == .clockwise ? (last, first) : (first, last)
            self.init(curve: curve, from: start, to: end, circular: shape != nil)
        }

        fileprivate func remapping(_ remap: (CADID) throws -> CADID) rethrows -> Self {
            if shape == .circle { return try Self(circle: remap(curve)) }
            let a = try first.remapping(remap), b = try last.remapping(remap)
            let (start, end) = shape == .clockwise ? (b, a) : (a, b)
            return try Self(curve: remap(curve), from: start, to: end, circular: shape != nil)
        }

        public static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.curve != rhs.curve { return lhs.curve < rhs.curve }
            if lhs.first != rhs.first { return lhs.first < rhs.first }
            if lhs.last != rhs.last { return lhs.last < rhs.last }
            return (lhs.shape?.rawValue ?? "") < (rhs.shape?.rawValue ?? "")
        }

        fileprivate var fragmentID: CADID {
            let signature = "\(curve)/\(first.signature)/\(last.signature)"
            let suffix = shape.map { "/\($0.rawValue)" } ?? ""
            return .derived(from: "org.maccad.sketch-region-span/\(signature)\(suffix)")
        }
    }

    public let spans: [Span]

    fileprivate init(spans: [Span]) { self.spans = spans.sorted() }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        let spans = try object.decode([Span].self, forKey: "spans")
        guard object.allKeys.map(\.stringValue) == ["spans"],
              (1...SketchRegions.maximumFragments).contains(spans.count), Set(spans).count == spans.count,
              spans.count > 1 || spans[0].shape == .circle,
              spans.count > 2 || spans.contains(where: { $0.shape != nil }) else {
            throw SketchError.invalid("Invalid sketch region boundary.")
        }
        self.init(spans: spans)
    }

    public func remappingCurves(_ remap: (CADID) throws -> CADID) rethrows -> Self {
        try Self(spans: spans.map { try $0.remapping(remap) })
    }
}

public struct SketchRegion: Identifiable, Sendable {
    public var id: SketchRegionReference { reference }
    public let reference: SketchRegionReference
    /// Sampled outlines in boundary order, with exact extrema included and the exterior first.
    public let boundaries: [[Point2]]
    public let area: Double
    public let draft: SketchDraft
    fileprivate let outlines: [SketchRegions.Outline]

    public func contains(_ point: Point2) -> Bool {
        outlines[0].contains(point, includingBoundary: false)
            && !outlines.dropFirst().contains { $0.contains(point, includingBoundary: true) }
    }
}

/// Enumerates bounded faces without modifying the authored sketch.
public enum SketchRegions {
    public static let maximumSourceCurves = 750
    public static let maximumFragments = 2_048
    fileprivate static let maximumJunctionCurves = 24
    private static let tolerance = SketchSolver.linearTolerance
    private static let turn = 2 * Double.pi

    private struct Line {
        let start: Point2
        let end: Point2
        let length: Double
        let unit: Point2

        init(start: Point2, end: Point2) {
            self.start = start
            self.end = end
            length = simd_distance(start, end)
            unit = (end - start) / length
        }
    }

    fileprivate struct Circular: Sendable {
        let center: Point2
        let radius: Double
        let start: Double
        let sweep: Double

        func point(_ progress: Double) -> Point2 {
            let angle = start + sweep * progress
            return center + radius * Point2(cos(angle), sin(angle))
        }

        func progress(at angle: Double) -> Double {
            Curve.positiveAngle(sweep > 0 ? angle - start : start - angle) / abs(sweep)
        }

        var reversed: Self { Self(center: center, radius: radius, start: start + sweep, sweep: -sweep) }
    }

    private struct Source {
        let id: CADID
        let curve: Curve
        let line: Line?
        let circle: Circular?

        init(_ entity: SketchEntity, in space: SketchCoordinateSpace) throws {
            id = entity.id
            guard entity.curve.isValid(in: space) else {
                throw SketchError.invalid("A profile curve has invalid dimensions or coordinates.")
            }
            switch entity.curve {
            case .line(let a, let b):
                let line = Line(start: a, end: b)
                guard line.length.isFinite, line.length > tolerance else {
                    throw SketchError.invalid("A profile line is too short to form a sketch region.")
                }
                self.line = line
                circle = nil
                curve = entity.curve
            case .circle(let center, let radius):
                line = nil
                circle = Circular(center: center, radius: radius, start: 0, sweep: turn)
                curve = entity.curve
            case .arc(let center, let radius, let start, let sweep):
                let angle = Curve.positiveAngle(sweep < 0 ? start + sweep : start)
                let arc = Circular(center: center, radius: radius, start: angle, sweep: abs(sweep))
                guard simd_distance(arc.point(0), arc.point(1)) > tolerance else {
                    throw SketchError.invalid("The endpoints of a profile arc are too close to separate.")
                }
                line = nil
                circle = arc
                curve = .arc(center: center, radius: radius, startAngle: angle, sweep: arc.sweep)
            case .point, .spline:
                throw SketchError.invalid("Selected Region supports lines, circles, and arcs. Use Whole Sketch or Selected Contours for splines.")
            }
        }

        var isWholeCircle: Bool { curve.kind == .circle }

        func endpoint(at progress: Double) -> Bool { !isWholeCircle && (progress == 0 || progress == 1) }

        func fragment(from first: Double, to last: Double, start: Point2, end: Point2, closed: Bool) -> Side {
            let arc = circle.map { Circular(center: $0.center, radius: $0.radius, start: $0.start + $0.sweep * first,
                                             sweep: closed ? turn : $0.sweep * (last - first)) }
            return Side(start: start, end: end, arc: arc)
        }
    }

    private struct Junction {
        let point: Point2
        var curves: Set<CADID>
        var contacts: Set<SketchRegionReference.Contact> = []

        var key: SketchRegionReference.Junction { .init(curves: curves.sorted(), contacts: contacts.sorted()) }
    }

    private struct Intersection {
        let point: Point2
        let contact: SketchRegionReference.Contact?
    }

    fileprivate struct Side: Sendable {
        let start: Point2
        let end: Point2
        let arc: Circular?

        var reversed: Self { Side(start: end, end: start, arc: arc?.reversed) }

        var tangent: Point2 {
            guard let arc else { return end - start }
            return (arc.sweep > 0 ? 1.0 : -1.0) * Point2(-sin(arc.start), cos(arc.start))
        }

        var curvature: Double { arc.map { ($0.sweep > 0 ? 1.0 : -1.0) / $0.radius } ?? 0 }

        var curve: Curve {
            guard let arc else { return .line(start, end) }
            if abs(arc.sweep) == turn { return .circle(center: arc.center, radius: arc.radius) }
            return .arc(center: arc.center, radius: arc.radius, startAngle: Curve.positiveAngle(arc.start), sweep: arc.sweep)
        }

        func twiceArea(relativeTo origin: Point2) -> Double {
            let chord = cross(start - origin, end - origin)
            guard let arc else { return chord }
            let sweep = arc.sweep, square = sweep * sweep
            let segment = abs(sweep) < 0.001 ? sweep * square / 6 * (1 - square / 20) : sweep - sin(sweep)
            return chord + arc.radius * arc.radius * segment
        }

        func stops(at angles: [Double]) -> [Double] {
            guard let arc else { return [0, 1] }
            return [0] + angles.map(arc.progress).filter { $0 > 0 && $0 < 1 }.sorted() + [1]
        }

        func point(_ progress: Double) -> Point2 {
            if progress == 0 { return start }
            if progress == 1 { return end }
            if let arc { return arc.point(progress) }
            return start + progress * (end - start)
        }

        var sample: [Point2] {
            guard arc != nil else { return [start] }
            let extrema = stops(at: [0, .pi / 2, .pi, 3 * .pi / 2])
            return zip(extrema, extrema.dropFirst()).flatMap { a, b in [point(a), point((a + b) / 2)] }
        }

        var crossings: [RayCrossing] {
            let spans = stops(at: [.pi / 2, 3 * .pi / 2])
            return zip(spans, spans.dropFirst()).map { a, b in
                let right = arc.map { cos($0.start + $0.sweep * (a + b) / 2) > 0 } ?? false
                return RayCrossing(start: point(a), end: point(b), arc: arc, right: right)
            }
        }
    }

    fileprivate struct RayCrossing: Sendable {
        let start: Point2
        let end: Point2
        let arc: Circular?
        let right: Bool

        func isRight(of point: Point2) -> Bool {
            guard (start.y > point.y) != (end.y > point.y) else { return false }
            if let arc {
                let height = abs(point.y - arc.center.y)
                let offset = sqrt(max(0, (arc.radius - height) * (arc.radius + height)))
                return point.x < arc.center.x + (right ? offset : -offset)
            }
            return point.x < start.x + (point.y - start.y) * (end.x - start.x) / (end.y - start.y)
        }
    }

    fileprivate struct Outline: Sendable {
        let curves: [Curve]
        let crossings: [RayCrossing]

        func contains(_ point: Point2, includingBoundary: Bool) -> Bool {
            if curves.contains(where: { $0.distance(to: point) <= tolerance }) { return includingBoundary }
            return crossings.reduce(false) { $0 != $1.isRight(of: point) }
        }
    }

    private struct Fragment {
        let curve: CADID
        let start: Int
        let end: Int
        let side: Side

        func start(of half: Int) -> Int { half.isMultiple(of: 2) ? start : end }
        func end(of half: Int) -> Int { half.isMultiple(of: 2) ? end : start }
        func side(of half: Int) -> Side { half.isMultiple(of: 2) ? side : side.reversed }
    }

    private struct Ring {
        let edges: [Int]
        let points: [Point2]
        let area: Double
        let fragments: Set<Int>
        let minimum: Point2
        let maximum: Point2
        let outline: Outline

        init?(edges: [Int], fragments graph: [Fragment]) {
            let sides = edges.map { graph[$0 / 2].side(of: $0) }
            guard let origin = sides.first?.start else { return nil }
            let twiceArea = sides.reduce(0) { $0 + $1.twiceArea(relativeTo: origin) }
            guard abs(twiceArea) > tolerance * tolerance else { return nil }
            self.edges = edges
            points = sides.flatMap(\.sample)
            area = twiceArea / 2
            fragments = Set(edges.map { $0 / 2 })
            minimum = points.reduce(origin, simd_min)
            maximum = points.reduce(origin, simd_max)
            outline = Outline(curves: sides.map(\.curve), crossings: sides.flatMap(\.crossings))
        }
    }

    public static func find(in draft: SketchDraft) throws -> [SketchRegion] {
        let entities = draft.entities.filter(\.contributesToProfile).sorted { $0.id < $1.id }
        guard entities.count <= maximumSourceCurves else {
            throw SketchError.invalid("Selected Region supports at most \(maximumSourceCurves) source curves.")
        }
        let sources = try entities.map { try Source($0, in: draft.coordinateSpace) }

        var junctions: [Junction] = []
        var cells: [SIMD2<Int64>: [Int]] = [:]
        func vertex(_ point: Point2, on curve: CADID, joining other: CADID? = nil,
                    contact: SketchRegionReference.Contact? = nil) throws -> Int {
            let cell = SIMD2(Int64(floor(point.x / tolerance)), Int64(floor(point.y / tolerance)))
            var nearest: Int?
            var bestDistance = tolerance
            for y in -1...1 as ClosedRange<Int64> {
                for x in -1...1 as ClosedRange<Int64> {
                    for index in cells[cell &+ SIMD2(x, y)] ?? [] {
                        let distance = simd_distance(point, junctions[index].point)
                        if distance < bestDistance || (distance == bestDistance && index < (nearest ?? Int.max)) {
                            nearest = index
                            bestDistance = distance
                        }
                    }
                }
            }
            let index: Int
            if let nearest {
                index = nearest
                junctions[index].curves.insert(curve)
            } else {
                index = junctions.count
                junctions.append(Junction(point: point, curves: [curve]))
                cells[cell, default: []].append(index)
            }
            if let other { junctions[index].curves.insert(other) }
            guard junctions[index].curves.count <= maximumJunctionCurves else {
                throw SketchError.invalid("Too many profile curves meet at one sketch-region junction.")
            }
            if let contact { junctions[index].contacts.insert(contact) }
            return index
        }

        var cuts: [Set<Int>] = try sources.map { source in
            guard let start = source.curve.point(.start), let end = source.curve.point(.end) else { return [] }
            func mark(_ end: Bool) -> SketchRegionReference.Contact? {
                guard source.circle != nil else { return nil }
                return .init(kind: .arcEndpoint, first: source.id, second: source.id, positive: end)
            }
            return try Set([vertex(start, on: source.id, contact: mark(false)), vertex(end, on: source.id, contact: mark(true))])
        }
        var fragmentCount = sources.count
        for i in sources.indices {
            try Task.checkCancellation()
            for j in (i + 1)..<sources.count {
                for hit in try intersections(sources[i], sources[j]) {
                    let index = try vertex(hit.point, on: sources[i].id, joining: sources[j].id, contact: hit.contact)
                    for source in [i, j] {
                        let hadFragment = !cuts[source].isEmpty
                        if cuts[source].insert(index).inserted, hadFragment { fragmentCount += 1 }
                    }
                    guard fragmentCount <= maximumFragments else {
                        throw SketchError.invalid("The sketch exceeds \(maximumFragments) region boundary fragments.")
                    }
                }
            }
        }

        var fragments: [Fragment] = []
        for (source, vertices) in zip(sources, cuts) {
            var ordered: [(index: Int, progress: Double)] = try vertices.map { index in
                let point = junctions[index].point
                guard let parameter = source.curve.trimParameter(at: point) else {
                    throw SketchError.invalid("Two sketch-region junctions are too close to distinguish.")
                }
                return (index, parameter)
            }.sorted { ($0.progress, $0.index) < ($1.progress, $1.index) }
            if source.isWholeCircle {
                if ordered.isEmpty, let circle = source.circle {
                    ordered.append((junctions.count, 0))
                    junctions.append(Junction(point: circle.point(0), curves: [source.id]))
                }
                if let first = ordered.first { ordered.append((first.index, first.progress + 1)) }
            }
            for (first, next) in zip(ordered, ordered.dropFirst()) {
                let start = junctions[first.index].point, end = junctions[next.index].point
                guard first.progress < next.progress,
                      first.index == next.index || simd_distance(start, end) > tolerance else {
                    throw SketchError.invalid("Two sketch-region junctions are too close to distinguish.")
                }
                let side = source.fragment(from: first.progress, to: next.progress, start: start, end: end,
                                           closed: first.index == next.index)
                fragments.append(Fragment(curve: source.id, start: first.index, end: next.index, side: side))
            }
        }
        let rings = faceRings(fragments: fragments, junctionCount: junctions.count)
        return try makeRegions(from: rings, fragments: fragments, junctions: junctions, coordinates: draft.coordinateSpace)
    }

    private static func intersections(_ a: Source, _ b: Source) throws -> [Intersection] {
        if let first = a.line, let second = b.line {
            return try intersection(first, second).map { [Intersection(point: $0, contact: nil)] } ?? []
        }
        if let first = a.circle, let second = b.circle {
            let delta = second.center - first.center
            let distance = simd_length(delta), difference = abs(first.radius - second.radius)
            let radiusSum = first.radius + second.radius
            guard distance <= radiusSum + tolerance, distance >= difference - tolerance else { return [] }
            if distance <= tolerance, difference <= tolerance {
                if overlaps(first, second) { throw SketchError.invalid("Overlapping circular profile curves cannot define a unique sketch region.") }
                return []
            }
            if distance > tolerance, abs(distance - difference) <= tolerance || abs(distance - radiusSum) <= tolerance {
                let along = ((first.radius - second.radius) * radiusSum + distance * distance) / (2 * distance)
                if try joinsAtTangency(first.center + along * (delta / distance), between: a, and: b) { return [] }
            }
            return try crossings(a, b, kind: .circleCircle)
        }
        // Put the line first so the two roots follow the authored endpoint roles.
        let (lineSource, circleSource) = a.line != nil ? (a, b) : (b, a)
        if let line = lineSource.line, let circle = circleSource.circle {
            let unit = line.unit
            let offset = cross(unit, circle.center - line.start)
            if abs(abs(offset) - circle.radius) <= tolerance {
                let foot = circle.center - offset * Point2(-unit.y, unit.x)
                if try joinsAtTangency(foot, between: lineSource, and: circleSource) { return [] }
            }
        }
        return try crossings(lineSource, circleSource, kind: .lineCircle)
    }

    private static func overlaps(_ a: Circular, _ b: Circular) -> Bool {
        let first = a.start...(a.start + a.sweep)
        return [-turn, 0, turn].contains { shift in
            let lower = b.start + shift, upper = lower + b.sweep
            return min(first.upperBound, upper) - max(first.lowerBound, lower) > tolerance / min(a.radius, b.radius)
        }
    }

    private static func joinsAtTangency(_ point: Point2, between a: Source, and b: Source) throws -> Bool {
        guard let first = a.curve.trimParameter(at: point), let second = b.curve.trimParameter(at: point) else { return false }
        guard a.endpoint(at: first), b.endpoint(at: second) else {
            throw SketchError.invalid("Circular profile curves touch tangentially or too closely to form a unique region. Separate the curves or use a shared endpoint.")
        }
        return true // Both authored endpoints already share a junction.
    }

    private static func crossings(_ a: Source, _ b: Source, kind: SketchRegionReference.Contact.Kind) throws -> [Intersection] {
        let points = try a.curve.supportIntersections(with: b.curve)
        return try points.enumerated().compactMap { index, point in
            guard let first = a.curve.trimParameter(at: point), let second = b.curve.trimParameter(at: point) else {
                return nil
            }
            if a.endpoint(at: first), b.endpoint(at: second) { return nil }
            if points.count == 2, simd_distance(points[0], points[1]) > tolerance {
                return Intersection(point: point, contact: .init(kind: kind, first: a.id, second: b.id, positive: index == 1))
            }
            throw SketchError.invalid("A circular profile contact is too close to distinguish.")
        }
    }

    private static func intersection(_ a: Line, _ b: Line) throws -> Point2? {
        let between = b.start - a.start, u = a.unit, v = b.unit, denominator = cross(u, v)
        if abs(denominator) <= 1e-12 {
            if abs(cross(between, u)) <= tolerance, abs(cross(b.end - a.start, u)) <= tolerance {
                let first = simd_dot(between, u), last = simd_dot(b.end - a.start, u)
                if min(a.length, max(first, last)) - max(0, min(first, last)) > tolerance {
                    throw SketchError.invalid("Overlapping profile lines cannot define a unique sketch region.")
                }
            }
            return nil
        }
        let first = cross(between, v) / denominator, second = cross(between, u) / denominator
        guard (-tolerance...(a.length + tolerance)).contains(first),
              (-tolerance...(b.length + tolerance)).contains(second) else { return nil }
        return a.start + min(a.length, max(0, first)) * u
    }

    private static func faceRings(fragments: [Fragment], junctionCount: Int) -> [Ring] {
        var outgoing = Array(repeating: [Int](), count: junctionCount)
        for (index, fragment) in fragments.enumerated() {
            outgoing[fragment.start].append(index * 2)
            outgoing[fragment.end].append(index * 2 + 1)
        }
        var successor = Array(repeating: -1, count: fragments.count * 2)
        let angleResolution = 1e12
        let fullTurn = (turn * angleResolution).rounded()
        for edges in outgoing where !edges.isEmpty {
            let sorted = edges.map { half in
                let side = fragments[half / 2].side(of: half)
                let direction = side.tangent
                let bearing = (Curve.positiveAngle(atan2(direction.y, direction.x)) * angleResolution).rounded()
                return (bearing == fullTurn ? 0 : bearing, side.curvature, half)
            }.sorted { $0 < $1 }.map(\.2)
            for index in sorted.indices {
                successor[sorted[index] ^ 1] = sorted[(index + sorted.count - 1) % sorted.count]
            }
        }

        var visited = Array(repeating: false, count: successor.count)
        var rings: [Ring] = []
        for first in successor.indices where !visited[first] {
            let start = fragments[first / 2].start(of: first)
            var path: [Int] = []
            var junctionPath = [start]
            var offsets = [start: 0]
            var half = first
            while !visited[half] {
                visited[half] = true
                path.append(half)
                let end = fragments[half / 2].end(of: half)
                if let split = offsets[end] {
                    // A bridge or articulation can repeat a junction on the same face.
                    if let ring = Ring(edges: Array(path[split...]), fragments: fragments) { rings.append(ring) }
                    for vertex in junctionPath.dropFirst(split + 1) { offsets[vertex] = nil }
                    path.removeSubrange(split...)
                    junctionPath.removeSubrange((split + 1)...)
                } else {
                    offsets[end] = path.count
                    junctionPath.append(end)
                }
                half = successor[half]
            }
        }
        return rings
    }

    private static func makeRegions(from rings: [Ring], fragments: [Fragment], junctions: [Junction],
                                    coordinates: SketchCoordinateSpace) throws -> [SketchRegion] {
        let outers = rings.filter { $0.area > 0 }.sorted { $0.area < $1.area }
        var holes: [Int: [Ring]] = [:]
        for hole in rings where hole.area < 0 {
            let owner = outers.firstIndex { outer in
                outer.fragments != hole.fragments && outer.area > abs(hole.area)
                    && outer.minimum.x <= hole.minimum.x && outer.minimum.y <= hole.minimum.y
                    && outer.maximum.x >= hole.maximum.x && outer.maximum.y >= hole.maximum.y
                    && hole.points.allSatisfy { outer.outline.contains($0, includingBoundary: true) }
            }
            if let owner {
                let outer = outers[owner]
                guard hole.points.allSatisfy({ outer.outline.contains($0, includingBoundary: false) }) else {
                    throw SketchError.invalid("An opening touches its outer sketch-region boundary.")
                }
                holes[owner, default: []].append(hole)
            }
        }
        let keys = junctions.map(\.key)
        let regions = try outers.enumerated().map { index, outline in
            let boundaries = [outline] + (holes[index] ?? [])
            let spans = try boundaries.flatMap(\.edges).map { half -> (SketchRegionReference.Span, SketchEntity) in
                let fragment = fragments[half / 2]
                let first = keys[fragment.start], last = keys[fragment.end]
                let side = fragment.side
                if fragment.start == fragment.end {
                    let span = SketchRegionReference.Span(circle: fragment.curve)
                    return (span, SketchEntity(side.curve, id: span.fragmentID))
                }
                guard first != last else { throw SketchError.invalid("Two sketch-region junctions cannot be identified separately.") }
                let span = SketchRegionReference.Span(curve: fragment.curve, from: first, to: last, circular: side.arc != nil)
                let curve = side.arc != nil || first < last ? side.curve : side.reversed.curve
                return (span, SketchEntity(curve, id: span.fragmentID))
            }.sorted { $0.0 < $1.0 }
            return (outline.minimum, SketchRegion(reference: SketchRegionReference(spans: spans.map(\.0)),
                                                  boundaries: boundaries.map(\.points), area: boundaries.reduce(0) { $0 + $1.area },
                                                  draft: SketchDraft(entities: spans.map(\.1), coordinateSpace: coordinates),
                                                  outlines: boundaries.map(\.outline)))
        }
        return regions.sorted { lhs, rhs in
            if lhs.0.x != rhs.0.x { return lhs.0.x < rhs.0.x }
            if lhs.0.y != rhs.0.y { return lhs.0.y < rhs.0.y }
            return lhs.1.reference.spans.lexicographicallyPrecedes(rhs.1.reference.spans)
        }.map(\.1)
    }

    private static func cross(_ a: Point2, _ b: Point2) -> Double { a.x * b.y - a.y * b.x }
}
