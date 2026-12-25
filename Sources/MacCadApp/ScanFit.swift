import Foundation
import simd

/// MOD-139. One-sided sampled deviation from observations to a triangulated
/// design. Neither unobserved surfaces nor positions between stations are tested.
enum ScanFit {
    typealias Point = SIMD3<Double>
    struct Sample: Sendable, Codable {
        let point: Point
        let distanceMM: Double
    }
    struct Station: Sendable, Codable {
        let fraction, minimumMM: Double
    }
    struct Patch: Sendable, Codable {
        let center: Point
        let count: Int
    }
    struct Report: Sendable, Codable {
        let samples: [Sample]
        let patches: [Patch]
        let path: [Station]
        let minimumMM, maximumMM, rmsMM, worstMM, worstFraction: Double
        let signed: Bool
        let contactCount, uncertainCount, intrusionCount: Int
    }
    private static let budgetError = MCPFailure("Reduce the scan sample limit or use fewer insertion steps for this mesh.")

    static func analyze(scan: ScanCloud, body: ScanCloud, toleranceMM: Double = 0.2,
                        uncertaintyMM: Double = 0, insertionMM: Point = .zero, steps: Int = 8,
                        sampleLimit: Int = 10_000) throws -> Report {
        guard (0...1e7).contains(toleranceMM), (0...1e7).contains(uncertaintyMM),
              (0..<3).allSatisfy({ abs(insertionMM[$0]) <= 1e7 }),
              (1...128).contains(steps), (1...40_000).contains(sampleLimit) else {
            throw MCPFailure("Use nonnegative tolerance and uncertainty, finite insertion travel, 1…128 steps and 1…40,000 samples.")
        }
        guard !body.triangles.isEmpty else { throw MCPFailure("Choose a body with a triangulated surface to compare.") }
        _ = try scan.validated()
        _ = try body.validated()
        let count = min(sampleLimit, scan.points.count)
        let start = insertionMM == .zero ? steps : 0
        guard count * (steps - start + 1) <= 500_000 else { throw budgetError }
        let tree = try Tree(body)
        let observations = (0..<count).map { i in
            scan.points[count == 1 ? 0 : i * (scan.points.count - 1) / (count - 1)]
        }
        var path = [Station](), samples = [Sample](), contacts = [Point]()
        var uncertain = 0, intrusions = 0, budget = 50_000_000
        var squared = 0.0, maximum = -Double.infinity
        for i in start...steps {
            let fraction = Double(i) / Double(steps)
            let offset = insertionMM * (1 - fraction)
            var minimum = Double.infinity
            for (j, point) in observations.enumerated() {
                if j.isMultiple(of: 128) { try Task.checkCancellation() }
                let distance = try tree.distance(point - offset, budget: &budget)
                minimum = min(minimum, distance)
                guard i == steps else { continue }
                maximum = max(maximum, distance)
                squared += distance * distance
                samples.append(Sample(point: point, distanceMM: distance))
                if abs(distance) + uncertaintyMM <= toleranceMM { contacts.append(point) }
                else if distance + uncertaintyMM < -toleranceMM { intrusions += 1 }
                else if distance - uncertaintyMM <= toleranceMM { uncertain += 1 }
            }
            path.append(Station(fraction: fraction, minimumMM: minimum))
        }
        let worst = path.min { $0.minimumMM < $1.minimumMM }!
        return Report(samples: samples, patches: try patches(contacts, radius: max(1e-6, 2 * toleranceMM)), path: path,
                      minimumMM: path.last!.minimumMM, maximumMM: maximum, rmsMM: sqrt(squared / Double(count)),
                      worstMM: worst.minimumMM, worstFraction: worst.fraction, signed: tree.signed,
                      contactCount: contacts.count, uncertainCount: uncertain, intrusionCount: intrusions)
    }

    /// Connected components of contact samples at most two tolerances apart.
    /// Each half-radius cell is itself connected, so only one successful edge
    /// between any two occupied cells is necessary.
    private static func patches(_ points: [Point], radius: Double) throws -> [Patch] {
        typealias Key = SIMD3<Int>
        var bins = [Key: [Int]](), keys = [Key]()
        for (i, p) in points.enumerated() {
            let k = Key(Int(floor(2 * p.x / radius)), Int(floor(2 * p.y / radius)), Int(floor(2 * p.z / radius)))
            if bins[k] == nil { keys.append(k) }
            bins[k, default: []].append(i)
        }
        var parents = Array(points.indices)
        func root(_ index: Int) -> Int {
            var i = index
            while parents[i] != i { parents[i] = parents[parents[i]]; i = parents[i] }
            return i
        }
        var budget = 10_000_000
        var offsets = [Key]()
        for x in -2...0 { for y in -2...2 { for z in -2...2 where x < 0 || y < 0 || (y == 0 && z < 0) {
            offsets.append(Key(x, y, z))
        } } }
        for (index, k) in keys.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            let group = bins[k]!
            for i in group { parents[i] = root(group[0]) }
            next: for d in offsets {
                guard let other = bins[k &+ d] else { continue }
                let first = root(group[0]), second = root(other[0])
                guard first != second else { continue }
                for i in group { for j in other {
                    budget -= 1
                    guard budget >= 0 else { throw budgetError }
                    if simd_distance_squared(points[i], points[j]) <= radius * radius {
                        parents[max(first, second)] = min(first, second)
                        continue next
                    }
                } }
            }
        }
        var stats = [Int: (sum: Point, count: Int)]()
        for (i, p) in points.enumerated() {
            let parent = root(i)
            let previous = stats[parent] ?? (.zero, 0)
            stats[parent] = (previous.0 + p, previous.1 + 1)
        }
        return stats.sorted { a, b in a.value.count == b.value.count ? a.key < b.key : a.value.count > b.value.count }
            .map { Patch(center: $0.value.sum / Double($0.value.count), count: $0.value.count) }
    }

    private struct Tree {
        struct Node {
            var low = Point(repeating: .infinity), high = Point(repeating: -.infinity)
            var begin = 0, end = 0, right = 0
            func lowerBound(_ p: Point) -> Double {
                simd_length_squared(simd_max(.zero, simd_max(low - p, p - high)))
            }
            func rayMayHit(_ p: Point) -> Bool {
                p.x <= high.x && low.y <= p.y && p.y <= high.y && low.z <= p.z && p.z <= high.z
            }
        }
        let cloud: ScanCloud
        let signed: Bool
        var nodes = [Node]()
        var order: [Int]

        init(_ cloud: ScanCloud) throws {
            self.cloud = cloud
            signed = try Self.isClosed(cloud)
            order = Array(cloud.triangles.indices)
            try build(0..<order.count)
        }

        /// CAD tessellators split vertices along face seams. Weld exact positions
        /// for the incidence check only, never across a real measured gap.
        static func isClosed(_ mesh: ScanCloud) throws -> Bool {
            var ids = [Point: Int](), index = [Int]()
            for p in mesh.points {
                if let id = ids[p] { index.append(id) }
                else { index.append(ids.count); ids[p] = ids.count }
            }
            var edges = [SIMD2<Int>: Int8]()
            let anchor = mesh.points[mesh.triangles[0].x]
            var volume6 = 0.0, magnitude = 0.0
            for (i, f) in mesh.triangles.enumerated() {
                if i.isMultiple(of: 4096) { try Task.checkCancellation() }
                let cross = simd_cross(mesh.points[f.y] - anchor, mesh.points[f.z] - anchor)
                let signedTerm = simd_dot(mesh.points[f.x] - anchor, cross)
                volume6 += signedTerm
                magnitude += abs(signedTerm)
                for j in 0..<3 {
                    let a = index[f[j]], b = index[f[(j+1)%3]]
                    let key = SIMD2(min(a,b), max(a,b))
                    let direction: Int8 = a < b ? 1 : -1
                    if let prior = edges[key] {
                        guard prior == -direction else { return false }
                        edges[key] = 0
                    } else { edges[key] = direction }
                }
            }
            // Opposing copies of a sheet also pair all edges. Avoid reporting
            // an interior when the enclosed volume vanishes or cancels out.
            return abs(volume6) > magnitude * 1e-12 && edges.values.allSatisfy { $0 == 0 }
        }

        mutating func build(_ range: Range<Int>) throws {
            if nodes.count.isMultiple(of: 1024) { try Task.checkCancellation() }
            let slot = nodes.count
            var node = Node(begin: range.lowerBound, end: range.upperBound)
            for i in range {
                let f = cloud.triangles[order[i]]
                let a = cloud.points[f.x], b = cloud.points[f.y], c = cloud.points[f.z]
                node.low = simd_min(node.low, simd_min(a, simd_min(b, c)))
                node.high = simd_max(node.high, simd_max(a, simd_max(b, c)))
            }
            nodes.append(node)
            guard range.count > 10 else { return }
            let extent = node.high - node.low
            let axis = extent.x >= max(extent.y, extent.z) ? 0 : (extent.y >= extent.z ? 1 : 2)
            let split = 1.5 * (node.low[axis] + node.high[axis])
            let mesh = cloud
            var mid = order[range].partition { i in
                let f = mesh.triangles[i]
                return mesh.points[f.x][axis] + mesh.points[f.y][axis] + mesh.points[f.z][axis] >= split
            }
            if min(mid - range.lowerBound, range.upperBound - mid) < range.count / 5 {
                mid = range.lowerBound + range.count / 2
            }
            try build(range.lowerBound..<mid)
            nodes[slot].right = nodes.count
            try build(mid..<range.upperBound)
        }

        func distance(_ p: Point, budget: inout Int) throws -> Double {
            var nearest = Double.infinity, inside = false
            let testSign = signed && nodes[0].lowerBound(p) == 0
            func visit(_ i: Int, bound: Double) throws {
                let node = nodes[i]
                let ray = testSign && node.rayMayHit(p)
                guard bound < nearest || ray else { return }
                if node.right != 0 {
                    let a = nodes[i + 1].lowerBound(p), b = nodes[node.right].lowerBound(p)
                    if a < b { try visit(i + 1, bound: a); try visit(node.right, bound: b) }
                    else { try visit(node.right, bound: b); try visit(i + 1, bound: a) }
                    return
                }
                budget -= node.end - node.begin
                guard budget >= 0 else { throw budgetError }
                for j in node.begin..<node.end {
                    let f = cloud.triangles[order[j]]
                    let a = cloud.points[f.x] - p, b = cloud.points[f.y] - p, c = cloud.points[f.z] - p
                    if ray && Self.crosses(a, b, c) { inside.toggle() }
                    if bound < nearest { nearest = min(nearest, Self.squared(a, b, c)) }
                }
            }
            try visit(0, bound: 0)
            return inside && nearest > 0 ? -sqrt(nearest) : sqrt(nearest)
        }

        /// Even-odd containment. Use a half-open raster rule on the YZ projection
        /// so a +X ray falling on an internal tessellation edge crosses only once.
        static func crosses(_ a: Point, _ b: Point, _ c: Point) -> Bool {
            func area(_ u: Point, _ v: Point) -> Double { u.y * v.z - u.z * v.y }
            let x = area(b,c), y = area(c,a), z = area(a,b)
            let sum = x + y + z
            guard sum != 0 else { return false }
            let positive = sum > 0
            func accepts(_ s: Double, _ u: Point, _ v: Point) -> Bool {
                if s != 0 { return (s > 0) == positive }
                return (u.y == v.y ? u.z < v.z : u.y < v.y) == positive
            }
            return accepts(x,b,c) && accepts(y,c,a) && accepts(z,a,b) && (a.x*x + b.x*y + c.x*z) / sum > 0
        }

        /// Squared distance from the origin to a triangle, including its boundary.
        static func squared(_ a: Point, _ b: Point, _ c: Point) -> Double {
            let ab = b - a, bc = c - b, ca = a - c
            let n = simd_cross(ab, c - a)
            let n2 = simd_length_squared(n)
            if n2 > 0, simd_dot(simd_cross(a, b), n) >= 0, simd_dot(simd_cross(b, c), n) >= 0,
               simd_dot(simd_cross(c, a), n) >= 0 {
                let d = simd_dot(n, a)
                return d * d / n2
            }
            func segment(_ p: Point, _ edge: Point) -> Double {
                let len = simd_length_squared(edge)
                guard len > 0 else { return simd_length_squared(p) }
                let t = min(1, max(0, -simd_dot(p, edge) / len))
                return simd_length_squared(p + t * edge)
            }
            return min(segment(a, ab), segment(b, bc), segment(c, ca))
        }
    }
}
