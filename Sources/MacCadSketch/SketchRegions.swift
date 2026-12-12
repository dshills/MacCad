import CryptoKit
import Foundation
import simd

/// A cell is identified by complete source spans and their junctions, independent of drawing order and winding.
public struct SketchRegionReference: Codable, Hashable, Sendable {
    public struct Span: Codable, Hashable, Sendable, Comparable {
        public let curve: CADID
        public let firstJunction: [CADID]
        public let lastJunction: [CADID]

        fileprivate init(curve: CADID, one: [CADID], other: [CADID]) {
            self.curve = curve
            (firstJunction, lastJunction) = one.lexicographicallyPrecedes(other) ? (one, other) : (other, one)
        }

        public init(from decoder: Decoder) throws {
            let object = try decoder.container(keyedBy: WireKey.self)
            let curve = try object.decode(CADID.self, forKey: "curve")
            let first = try object.decode([CADID].self, forKey: "firstJunction")
            let last = try object.decode([CADID].self, forKey: "lastJunction")
            guard Set(object.allKeys.map(\.stringValue)) == ["curve", "firstJunction", "lastJunction"],
                  Self.validJunction(first, for: curve), Self.validJunction(last, for: curve), first != last else {
                throw SketchError.invalid("Invalid sketch region junction.")
            }
            self.init(curve: curve, one: first, other: last)
        }

        private static func validJunction(_ curves: [CADID], for source: CADID) -> Bool {
            (2...SketchRegions.maximumJunctionCurves).contains(curves.count) && curves.contains(source)
                && curves == Array(Set(curves)).sorted()
        }

        public static func < (lhs: Self, rhs: Self) -> Bool {
            if lhs.curve != rhs.curve { return lhs.curve < rhs.curve }
            if lhs.firstJunction != rhs.firstJunction { return lhs.firstJunction.lexicographicallyPrecedes(rhs.firstJunction) }
            return lhs.lastJunction.lexicographicallyPrecedes(rhs.lastJunction)
        }

        fileprivate var signature: String {
            curve.description + "/" + firstJunction.map(\.description).joined(separator: ",")
                + "/" + lastJunction.map(\.description).joined(separator: ",")
        }

        fileprivate var fragmentID: CADID {
            var bytes = Array(SHA256.hash(data: Data("org.maccad.sketch-region-span/\(signature)".utf8)).prefix(16))
            bytes[6] = (bytes[6] & 0x0f) | 0x80
            bytes[8] = (bytes[8] & 0x3f) | 0x80
            return CADID(uuid: UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15])))
        }
    }

    public let spans: [Span]

    fileprivate init(spans: [Span]) { self.spans = spans.sorted() }

    public init(from decoder: Decoder) throws {
        let object = try decoder.container(keyedBy: WireKey.self)
        let spans = try object.decode([Span].self, forKey: "spans")
        guard object.allKeys.map(\.stringValue) == ["spans"],
              (3...SketchRegions.maximumFragments).contains(spans.count), Set(spans).count == spans.count else {
            throw SketchError.invalid("Invalid sketch region boundary.")
        }
        self.init(spans: spans)
    }

    public func remappingCurves(_ remap: (CADID) throws -> CADID) rethrows -> Self {
        try Self(spans: spans.map {
            try Span(curve: remap($0.curve), one: $0.firstJunction.map(remap).sorted(), other: $0.lastJunction.map(remap).sorted())
        })
    }
}

public struct SketchRegion: Identifiable, Sendable {
    public var id: SketchRegionReference { reference }
    public let reference: SketchRegionReference
    /// The outer boundary comes first. Each polygon is implicitly closed.
    public let boundaries: [[Point2]]
    public let area: Double
    public let draft: SketchDraft

    public func contains(_ point: Point2) -> Bool {
        guard let outline = boundaries.first, SketchRegions.contains(point, in: outline, includingBoundary: false) else { return false }
        return !boundaries.dropFirst().contains { SketchRegions.contains(point, in: $0, includingBoundary: true) }
    }
}

/// Enumerates the bounded faces of the planar graph without modifying the authored sketch.
public enum SketchRegions {
    public static let maximumSourceCurves = 750
    public static let maximumFragments = 2_048
    fileprivate static let maximumJunctionCurves = 24
    private static let tolerance = SketchSolver.linearTolerance

    private struct Line {
        let id: CADID
        let start: Point2
        let unit: Point2
        let length: Double
        var end: Point2 { start + length * unit }
    }
    private struct Junction {
        let point: Point2
        var curves: Set<CADID>
    }
    private struct Fragment {
        let curve: CADID
        let start: Int
        let end: Int

        func start(of half: Int) -> Int { half.isMultiple(of: 2) ? start : end }
        func end(of half: Int) -> Int { half.isMultiple(of: 2) ? end : start }
    }
    private struct Ring {
        let edges: [Int]
        let points: [Point2]
        let area: Double
        let fragments: Set<Int>
        let minimum: Point2
        let maximum: Point2
    }

    public static func find(in draft: SketchDraft) throws -> [SketchRegion] {
        let curves = draft.entities.filter(\.contributesToProfile).sorted { $0.id < $1.id }
        guard curves.count <= maximumSourceCurves else {
            throw SketchError.invalid("Selected Region supports at most \(maximumSourceCurves) source curves.")
        }
        guard curves.count >= 3 else { return [] }
        let lines = try curves.map { entity in
            guard case .line(let start, let end) = entity.curve else {
                throw SketchError.invalid("Selected Region currently uses straight profile lines. Use Whole Sketch or Selected Contours for curved profiles.")
            }
            let length = simd_distance(start, end)
            guard length.isFinite, length > tolerance else {
                throw SketchError.invalid("A profile line is too short to form a sketch region.")
            }
            return Line(id: entity.id, start: start, unit: (end - start) / length, length: length)
        }

        var junctions: [Junction] = []
        var cells: [SIMD2<Int64>: [Int]] = [:]
        func vertex(_ point: Point2, on curve: CADID) throws -> Int {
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
            if let nearest {
                junctions[nearest].curves.insert(curve)
                guard junctions[nearest].curves.count <= maximumJunctionCurves else {
                    throw SketchError.invalid("Too many profile lines meet at one sketch-region junction.")
                }
                return nearest
            }
            let index = junctions.count
            junctions.append(Junction(point: point, curves: [curve]))
            cells[cell, default: []].append(index)
            return index
        }

        var cuts: [Set<Int>] = try lines.map { line in
            try Set([vertex(line.start, on: line.id), vertex(line.end, on: line.id)])
        }
        var cutCount = cuts.reduce(0) { $0 + $1.count }
        for i in lines.indices {
            try Task.checkCancellation()
            for j in (i + 1)..<lines.count {
                guard let point = try intersection(lines[i], lines[j]) else { continue }
                cutCount += try cuts[i].insert(vertex(point, on: lines[i].id)).inserted ? 1 : 0
                cutCount += try cuts[j].insert(vertex(point, on: lines[j].id)).inserted ? 1 : 0
                guard cutCount <= maximumFragments + lines.count else {
                    throw SketchError.invalid("The sketch exceeds \(maximumFragments) region boundary fragments.")
                }
            }
        }

        var fragments: [Fragment] = []
        var outgoing = Array(repeating: [Int](), count: junctions.count)
        for (line, vertices) in zip(lines, cuts) {
            let ordered = vertices.sorted {
                let first = simd_dot(junctions[$0].point - line.start, line.unit)
                let next = simd_dot(junctions[$1].point - line.start, line.unit)
                return first == next ? $0 < $1 : first < next
            }
            for (first, next) in zip(ordered, ordered.dropFirst()) {
                guard simd_distance(junctions[first].point, junctions[next].point) > tolerance else {
                    throw SketchError.invalid("Two sketch-region junctions are too close to distinguish.")
                }
                outgoing[first].append(fragments.count * 2)
                outgoing[next].append(fragments.count * 2 + 1)
                fragments.append(Fragment(curve: line.id, start: first, end: next))
            }
        }
        let rings = faceRings(fragments: fragments, junctions: junctions, outgoing: outgoing)
        return try makeRegions(from: rings, fragments: fragments, junctions: junctions, coordinates: draft.coordinateSpace)
    }

    private static func intersection(_ a: Line, _ b: Line) throws -> Point2? {
        let between = b.start - a.start, denominator = cross(a.unit, b.unit)
        if abs(denominator) <= 1e-12 {
            if abs(cross(between, a.unit)) <= tolerance, abs(cross(b.end - a.start, a.unit)) <= tolerance {
                let first = simd_dot(between, a.unit), last = simd_dot(b.end - a.start, a.unit)
                if min(a.length, max(first, last)) - max(0, min(first, last)) > tolerance {
                    throw SketchError.invalid("Overlapping profile lines cannot define a unique sketch region.")
                }
            }
            return nil
        }
        let first = cross(between, b.unit) / denominator, second = cross(between, a.unit) / denominator
        guard (-tolerance...(a.length + tolerance)).contains(first),
              (-tolerance...(b.length + tolerance)).contains(second) else { return nil }
        return a.start + min(a.length, max(0, first)) * a.unit
    }

    private static func faceRings(fragments: [Fragment], junctions: [Junction], outgoing: [[Int]]) -> [Ring] {
        var successor = Array(repeating: -1, count: fragments.count * 2)
        for (vertex, edges) in outgoing.enumerated() where !edges.isEmpty {
            let origin = junctions[vertex].point
            let angles: [(half: Int, angle: Double)] = edges.map { half in
                let end = fragments[half / 2].end(of: half)
                let direction = junctions[end].point - origin
                return (half, atan2(direction.y, direction.x))
            }
            let sorted = angles.sorted { $0.angle == $1.angle ? $0.half < $1.half : $0.angle < $1.angle }
            for index in sorted.indices {
                successor[sorted[index].half ^ 1] = sorted[(index + sorted.count - 1) % sorted.count].half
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
                    // A bridge or an articulation can repeat a junction on the same face.
                    // Split out closed walks and keep only those with nonzero area.
                    let boundary = Array(path[split...])
                    let points = junctionPath[split...].map { junctions[$0].point }
                    if let ring = ring(edges: boundary, points: points) { rings.append(ring) }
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

    private static func ring(edges: [Int], points: [Point2]) -> Ring? {
        guard points.count >= 3, let origin = points.first else { return nil }
        var twiceArea = 0.0, minimum = origin, maximum = origin
        for i in points.indices {
            twiceArea += cross(points[i] - origin, points[(i + 1) % points.count] - origin)
            minimum = simd_min(minimum, points[i])
            maximum = simd_max(maximum, points[i])
        }
        guard abs(twiceArea) > tolerance * tolerance else { return nil }
        return Ring(edges: edges, points: points, area: twiceArea / 2, fragments: Set(edges.map { $0 / 2 }),
                    minimum: minimum, maximum: maximum)
    }

    private static func makeRegions(from rings: [Ring], fragments: [Fragment], junctions: [Junction],
                                    coordinates: SketchCoordinateSpace) throws -> [SketchRegion] {
        let outers = rings.filter { $0.area > 0 }.sorted { $0.area < $1.area }
        var holes: [Int: [Ring]] = [:]
        for hole in rings where hole.area < 0 {
            let owner = outers.firstIndex { outline in
                outline.fragments != hole.fragments && outline.area > abs(hole.area)
                    && outline.minimum.x <= hole.minimum.x && outline.minimum.y <= hole.minimum.y
                    && outline.maximum.x >= hole.maximum.x && outline.maximum.y >= hole.maximum.y
                    && hole.points.allSatisfy { contains($0, in: outline.points, includingBoundary: true) }
            }
            if let owner {
                let outer = outers[owner]
                guard hole.points.allSatisfy({ contains($0, in: outer.points, includingBoundary: false) }) else {
                    throw SketchError.invalid("An opening touches its outer sketch-region boundary.")
                }
                holes[owner, default: []].append(hole)
            }
        }
        let curvesAtJunction = junctions.map { $0.curves.sorted() }
        return outers.enumerated().map { index, outline in
            let boundaries = [outline] + (holes[index] ?? [])
            let spans = boundaries.flatMap(\.edges).map { half -> (SketchRegionReference.Span, SketchEntity) in
                let fragment = fragments[half / 2]
                let first = curvesAtJunction[fragment.start], last = curvesAtJunction[fragment.end]
                let span = SketchRegionReference.Span(curve: fragment.curve, one: first, other: last)
                let p = junctions[fragment.start].point, q = junctions[fragment.end].point
                let curve = first.lexicographicallyPrecedes(last) ? Curve.line(p, q) : .line(q, p)
                return (span, SketchEntity(curve, id: span.fragmentID))
            }.sorted { $0.0 < $1.0 }
            return SketchRegion(reference: SketchRegionReference(spans: spans.map(\.0)),
                                boundaries: boundaries.map(\.points), area: boundaries.reduce(0) { $0 + $1.area },
                                draft: SketchDraft(entities: spans.map(\.1), coordinateSpace: coordinates))
        }.sorted { lhs, rhs in
            let a = lhs.boundaries[0].reduce(Point2(repeating: .infinity), simd_min)
            let b = rhs.boundaries[0].reduce(Point2(repeating: .infinity), simd_min)
            if a.x != b.x { return a.x < b.x }
            if a.y != b.y { return a.y < b.y }
            return lhs.reference.spans.lexicographicallyPrecedes(rhs.reference.spans)
        }
    }

    fileprivate static func contains(_ point: Point2, in polygon: [Point2], includingBoundary: Bool) -> Bool {
        var inside = false
        for i in polygon.indices {
            let a = polygon[i], b = polygon[(i + 1) % polygon.count]
            let span = b - a, relative = point - a
            let distanceAlong = simd_dot(relative, span), lengthSquared = simd_length_squared(span)
            if distanceAlong >= 0, distanceAlong <= lengthSquared,
               abs(cross(relative, span)) <= tolerance * sqrt(lengthSquared) { return includingBoundary }
            if (a.y > point.y) != (b.y > point.y), point.x < a.x + (point.y - a.y) * span.x / span.y { inside.toggle() }
        }
        return inside
    }

    private static func cross(_ a: Point2, _ b: Point2) -> Double { a.x * b.y - a.y * b.x }
}
