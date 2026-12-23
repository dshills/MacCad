import Foundation
import simd

extension FactoryStock.Result {
    /// MOD-103. Millimetres in the original blank frame. Cutter clipping can
    /// split one side of an edge more often than its neighbour. Resolve those
    /// junctions for STL and verify the actual single-precision output.
    public func binarySTL() throws -> Data {
        guard !indices.isEmpty, indices.count.isMultiple(of:3), indices.count <= 1_500_000,
              vertices.count <= 1_200_000, volumeMM3 > 0 else {
            throw ModelInputError("Choose nonempty stock with up to 500,000 display triangles.")
        }
        var soup = StockTriangles()
        var keys: [SIMD3<Float>: Int] = [:]
        keys.reserveCapacity(vertices.count/2)
        for i in stride(from: 0,to:indices.count,by:3) {
            if i.isMultiple(of:3072) { try Task.checkCancellation() }
            var ids = SIMD3<Int>.zero
            for j in 0..<3 {
                let index = Int(indices[i+j])
                guard vertices.indices.contains(index) else { throw StockTriangles.invalid }
                let p = vertices[index].position
                guard simd_length(p) <= 1e7 else { throw StockTriangles.invalid }
                // Collapse trigonometric ties at a seam before converting to Float.
                let vertex = SIMD3<Float>((p*1e9).rounded(.toNearestOrEven)/1e9)
                if let old = keys[vertex] { ids[j] = old }
                else {
                    ids[j] = soup.points.count
                    keys[vertex] = ids[j]
                    soup.points.append(p)
                }
            }
            if ids.x == ids.y || ids.x == ids.z || ids.y == ids.z { continue }
            soup.faces.append(ids)
        }
        try soup.conform()
        try soup.roundForSTL()
        return try soup.encode()
    }
}

private struct StockTriangles {
    typealias V = SIMD3<Double>
    typealias Edge = SIMD2<Int>
    typealias Face = SIMD3<Int>
    static var invalid: ModelInputError {
        ModelInputError("This cut leaves an open or degenerate STL surface. Adjust the cut position or choose a different resolution.")
    }
    var points = [V]()
    var faces = [Face]()

    /// Every directed edge must have a unique, oppositely oriented mate.
    func boundary() throws -> Set<Edge> {
        var edges = Set<Edge>()
        edges.reserveCapacity(faces.count*3)
        for f in faces {
            for j in 0..<3 {
                let edge = Edge(f[j],f[(j+1)%3])
                guard edges.insert(edge).inserted else { throw Self.invalid }
            }
        }
        return edges.filter { !edges.contains(Edge($0.y,$0.x)) }
    }

    mutating func conform() throws {
        let open = try boundary()
        if open.isEmpty { return }
        let ends = Set(open.map(\.x)).sorted()
        let sorted = (0..<3).map { k in ends.sorted { points[$0][k] < points[$1][k] } }
        var splits = [Edge:[Int]](), budget = 25_000_000
        for edge in open {
            let a = points[edge.x], v = points[edge.y]-a
            let k = abs(v.x) >= max(abs(v.y),abs(v.z)) ? 0 : (abs(v.y) > abs(v.z) ? 1 : 2)
            guard abs(v[k]) > 0 else { throw Self.invalid }
            let minX = min(a[k],points[edge.y][k]), maxX = max(a[k],points[edge.y][k])
            let list = sorted[k]
            var left = 0, right = list.count
            while left < right {
                let mid = (left+right)/2
                if points[list[mid]][k] <= minX { left = mid+1 } else { right = mid }
            }
            var ids = [Int]()
            while left < list.count {
                let i = list[left], p = points[i]
                if p[k] >= maxX { break }
                budget -= 1
                guard budget >= 0 else { throw Self.invalid }
                let t = (p[k]-a[k])/v[k]
                if simd_distance_squared(p,a+v*t) <= 1e-16 { ids.append(i) }
                left += 1
            }
            if !ids.isEmpty { splits[edge] = v[k] < 0 ? ids.reversed() : ids }
        }
        var triangles = [Face]()
        for f in faces {
            var path = [Int]()
            for j in 0..<3 {
                path.append(f[j])
                if let ids = splits[Edge(f[j],f[(j+1)%3])] { path += ids }
            }
            if path.count == 3 { triangles.append(f); continue }
            let i = points.count
            points.append((points[f.x]+points[f.y]+points[f.z])/3)
            for j in path.indices { triangles.append(Face(i,path[j],path[(j+1)%path.count])) }
            guard triangles.count <= 1_000_000 else { throw Self.invalid }
        }
        faces = triangles
        guard try boundary().isEmpty else { throw Self.invalid }
    }

    /// The two sides of a very thin cutter fragment can round to one line
    /// in an STL. Its triangles have no area there. Subdivide the surviving
    /// neighbour along that line and require a closed surface again.
    mutating func roundForSTL() throws {
        let p = points.map { V(SIMD3<Float>(($0*1e9).rounded(.toNearestOrEven)/1e9)) }
        let previous = faces.count
        faces.removeAll { f in
            simd_length_squared(simd_cross(p[f.y]-p[f.x],p[f.z]-p[f.x])) == 0
        }
        if previous != faces.count {
            points = p
            try conform()
        }
    }

    func encode() throws -> Data {
        guard !faces.isEmpty, faces.count <= 1_000_000 else { throw Self.invalid }
        let rounded = points.map { SIMD3<Float>(($0*1e9).rounded(.toNearestOrEven)/1e9) }
        guard Set(rounded).count == points.count else { throw Self.invalid }
        var data = Data("MacCad simulated stock in mm".utf8)
        data.count = 80
        data.reserveCapacity(84+50*faces.count)
        func word(_ v: UInt32) {
            withUnsafeBytes(of:v.littleEndian) { data.append(contentsOf:$0) }
        }
        func point(_ v: SIMD3<Float>) {
            word(v.x.bitPattern); word(v.y.bitPattern); word(v.z.bitPattern)
        }
        word(UInt32(faces.count))
        for f in faces {
            let a = rounded[f.x], b = rounded[f.y], c = rounded[f.z]
            let n = simd_cross(V(b)-V(a),V(c)-V(a))
            guard simd_length_squared(n) > 1e-24 else { throw Self.invalid }
            point(SIMD3<Float>(simd_normalize(n)))
            point(a); point(b); point(c)
            data.append(0); data.append(0)
        }
        return data
    }
}
