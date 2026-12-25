import Foundation
import MacCadSketch
import simd

extension ScanRecognition {
    /// Recover the material between a straight outer wall and circular through walls.
    /// A pair of matching rings alone is insufficient: a blind hole or countersink
    /// must not become a plain bore by ignoring the intermediate facets.
    static func plate(_ points: [Point], triangles: [SIMD3<Int>], view: View) throws -> [Candidate] {
        let tolerance = view.tolerance
        let span = view.project(view.high-view.low)
        guard view.depth > 2*tolerance, span.min() > 4*tolerance, span.max() <= 200_000 else { return [] }
        let walls = try wallGroups(points, triangles, view)
        guard let exterior = walls.first, walls.count <= 65 else { return [] }
        let half = span / 2, center = view.project(view.mid)
        let offsets = exterior.map { view.project(points[$0])-center }
        let radius: Double
        if let r = cornerRadius(offsets, half: half, tolerance: tolerance) {
            radius = r
        } else { return [] }
        func distance(_ offset: Point2) -> Double {
            let q = simd_abs(offset) - half + Point2(repeating: radius)
            return simd_length(simd_max(q, .zero)) + min(0, q.max()) - radius
        }
        var errors = offsets.map(distance)
        guard errors.allSatisfy({ abs($0) <= tolerance }) else { return [] }
        let corners = ScanModeling.Deviation(errors)
        var details = [Candidate]()
        if radius > 0 {
            details.append(Candidate(kind: "fillet", summary: "4 corner rounds · R \(mm(radius)) mm", centerMM: view.mid,
                                     axis: view.normal, radiusMM: radius, rmsMM: corners.rmsMM,
                                     peakMM: corners.maxAbsMM, support: offsets.count))
        }
        var holes = [Bore]()
        for wall in walls.dropFirst() {
            try Task.checkCancellation()
            let projected = wall.map { view.project(points[$0]) }
            guard let circle = Circle(projected, tolerance: tolerance),
                  distance(circle.center-center) + circle.radius < -tolerance,
                  holes.allSatisfy({ simd_distance(view.project($0.centerMM), circle.center) >
                      $0.radiusMM + circle.radius + tolerance }) else { return [] }
            let position = view.position(circle.center)
            holes.append(Bore(centerMM: position, radiusMM: circle.radius))
            errors += projected.map { simd_distance($0, circle.center) - circle.radius }
            let d = circle.deviation
            let label = "Hole · Ø\(mm(2*circle.radius)) at (\(mm(circle.center.x)), \(mm(circle.center.y))) mm"
            details.append(Candidate(kind: "hole", summary: label, centerMM: position,
                                     axis: view.normal, radiusMM: circle.radius, rmsMM: d.rmsMM,
                                     peakMM: d.maxAbsMM, support: d.samples, depthMM: view.depth))
        }
        if let pattern = pattern(holes, view: view) { details.append(pattern) }
        let d = ScanModeling.Deviation(errors)
        let label = "Plate · \(mm(span.x)) × \(mm(span.y)) × \(mm(view.depth)) mm · \(holes.count) holes"
        let fit = Candidate(kind: "plate", summary: label, centerMM: view.mid, axis: view.normal,
                            radiusMM: radius > 0 ? radius : nil, rmsMM: d.rmsMM, peakMM: d.maxAbsMM,
                            support: d.samples, canCreate: true, depthMM: view.depth, sizeMM: view.high-view.low, holes: holes)
        return [fit] + details
    }

    /// Identify connected wall strips after removing end faces. Every boundary
    /// must be a closed ring at one of the two ends. Deliberately no gap welding.
    private static func wallGroups(_ points: [Point], _ triangles: [SIMD3<Int>], _ view: View) throws -> [[Int]] {
        let levels: [Int] = points.map { p in
            if p[view.axis]-view.low[view.axis] <= view.tolerance { return -1 }
            if view.high[view.axis]-p[view.axis] <= view.tolerance { return 1 }
            return 0
        }
        var adjacency = [[Int]](repeating: [], count: points.count)
        var incidence = [MeshReference.Edge: Int]()
        for (i,t) in triangles.enumerated() {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            if levels[t.x] != 0, levels[t.x] == levels[t.y], levels[t.y] == levels[t.z] { continue }
            for (a,b) in [(t.x,t.y), (t.y,t.z), (t.z,t.x)] {
                let edge = MeshReference.Edge(a,b)
                let count = incidence[edge, default: 0]
                if count > 1 { return [] }
                if count == 0 {
                    adjacency[a].append(b)
                    adjacency[b].append(a)
                }
                incidence[edge] = count+1
            }
        }
        var boundary = [Int: Int]()
        for (edge, count) in incidence where count == 1 {
            guard levels[edge.a] != 0, levels[edge.a] == levels[edge.b] else { return [] }
            boundary[edge.a, default: 0] += 1
            boundary[edge.b, default: 0] += 1
        }
        guard boundary.values.allSatisfy({ $0 == 2 }) else { return [] }
        var groups = [[Int]]()
        var visited = [Bool](repeating: false, count: points.count)
        for i in points.indices where !visited[i] && !adjacency[i].isEmpty {
            try Task.checkCancellation()
            var strip = [i], k = 0, topCount = 0, bottomCount = 0
            visited[i] = true
            while k < strip.count {
                let id = strip[k]
                if boundary[id] != nil {
                    if levels[id] == 1 { topCount += 1 } else { bottomCount += 1 }
                }
                for next in adjacency[id] where !visited[next] {
                    visited[next] = true
                    strip.append(next)
                }
                k += 1
            }
            guard min(topCount,bottomCount) >= 4, groups.count <= 64 else { return [] }
            groups.append(strip)
        }
        // The exterior must span the entire projection. A plate can have many
        // more vertices on its hole walls than on its outer rim.
        if let outer = groups.firstIndex(where: { strip in
            strip.contains { points[$0][view.u] == view.low[view.u] } &&
            strip.contains { points[$0][view.u] == view.high[view.u] } &&
            strip.contains { points[$0][view.v] == view.low[view.v] } &&
            strip.contains { points[$0][view.v] == view.high[view.v] }
        }) {
            groups.swapAt(0, outer)
            return groups
        }
        return []
    }

    /// A corner sample at distances a,b from the two outside tangents gives
    /// (r-a)^2 + (r-b)^2 = r^2. Require a consistent round in all four corners.
    private static func cornerRadius(_ offsets: [Point2], half: Point2, tolerance: Double) -> Double? {
        var radii = [Double](), corners = Set<Int>()
        for p in offsets {
            let margin = half - simd_abs(p)
            let corner = (p.x >= 0 ? 1 : 0) + (p.y >= 0 ? 2 : 0)
            if margin.min() > tolerance {
                let r = margin.x + margin.y + sqrt(2*margin.x*margin.y)
                radii.append(r)
                corners.insert(corner)
            }
        }
        if radii.isEmpty {
            for p in offsets where (half-simd_abs(p)).max() <= tolerance {
                corners.insert((p.x >= 0 ? 1 : 0) + (p.y >= 0 ? 2 : 0))
            }
            return corners.count == 4 ? 0 : nil
        }
        guard corners.count == 4 else { return nil }
        radii.sort()
        let r = radii[radii.count/2]
        guard r >= 0.001, r < half.min()-tolerance else { return nil }
        return r
    }

    private static func pattern(_ holes: [Bore], view: View) -> Candidate? {
        guard holes.count >= 3 else { return nil }
        let centers = holes.map { view.project($0.centerMM) }
        let mean = centers.reduce(.zero, +) / Double(centers.count)
        let radius = holes.reduce(0.0) { $0 + $1.radiusMM } / Double(holes.count)
        guard holes.allSatisfy({ abs($0.radiusMM-radius) <= view.tolerance }) else { return nil }
        func levels(_ coordinates: [Double]) -> [Double] {
            var groups = [[Double]]()
            for x in coordinates.sorted() {
                if let last = groups.last?.first, x-last <= 2*view.tolerance {
                    groups[groups.count-1].append(x)
                } else { groups.append([x]) }
            }
            let values = groups.map { $0.reduce(0,+)/Double($0.count) }
            guard values.count > 1 else { return values }
            let step = (values.last!-values[0])/Double(values.count-1)
            return values.indices.map { values[0]+Double($0)*step }
        }
        let columns = levels(centers.map(\.x)), rows = levels(centers.map(\.y))
        let targets: [Point2], label: String
        if columns.count * rows.count == centers.count {
            targets = rows.flatMap { y in columns.map { x in Point2(x,y) } }
            let pitchU = columns.count == 1 ? 0 : columns[1]-columns[0]
            let pitchV = rows.count == 1 ? 0 : rows[1]-rows[0]
            label = "\(columns.count) × \(rows.count) holes · \(mm(pitchU)) × \(mm(pitchV)) mm pitch"
        } else {
            let pitchRadius = centers.reduce(0.0) { $0+simd_distance($1,mean) } / Double(centers.count)
            let phase = atan2(centers[0].y-mean.y, centers[0].x-mean.x)
            targets = centers.indices.map { i in
                let angle = phase + 2 * Double.pi * Double(i) / Double(centers.count)
                return mean + Point2(cos(angle), sin(angle))*pitchRadius
            }
            label = "\(centers.count) holes · Ø\(mm(2*pitchRadius)) mm bolt circle"
        }
        var available = centers, errors = [Double]()
        for p in targets {
            guard let i = available.firstIndex(where: { simd_distance($0,p) <= view.tolerance }) else { return nil }
            errors.append(simd_distance(available.remove(at:i),p))
        }
        let d = ScanModeling.Deviation(errors)
        return Candidate(kind: "pattern", summary: label, centerMM: view.position(mean), axis: view.normal,
                         radiusMM: radius, rmsMM: d.rmsMM, peakMM: d.maxAbsMM, support: holes.count, holes: holes)
    }
}
