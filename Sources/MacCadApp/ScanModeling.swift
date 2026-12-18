import Foundation
import MacCadCore
import simd

/// All fits are snapshots in the active component's millimetre coordinates.
enum ScanModeling {
    typealias Point = SIMD3<Double>
    enum Axis: String, CaseIterable, Sendable, Codable {
        case x, y, z
        var index: Int { self == .x ? 0 : self == .y ? 1 : 2 }
        var normal: Point { var p = Point.zero; p[index] = 1; return p }
        var u: Int { (index + 1) % 3 }
        var v: Int { (index + 2) % 3 }
    }

    struct Contour: Sendable {
        let points: [Point] // includes the repeated endpoint of a loop
        let length: Double
        var closed: Bool { points.first == points.last }

        /// Redistribute by arc length, independent of the mesher's facet density.
        func fit(stations: Int, smooth: Bool) throws -> SpatialSketch {
            guard ((closed ? 3 : 2)...64).contains(stations) else {
                throw MCPFailure("Use up to 64 stations and at least three on a closed contour.")
            }
            var lower = 0.0, i = 0
            var rows: [SpatialSketch.Station] = []
            for k in 0..<stations {
                let target = length * Double(k) / Double(closed ? stations : stations - 1)
                var len = simd_distance(points[i], points[i+1])
                while i + 2 < points.count && target > lower + len {
                    lower += len
                    i += 1
                    len = simd_distance(points[i], points[i+1])
                }
                let t = min(1, max(0, (target-lower)/len))
                rows.append(.init(points[i] + (points[i+1]-points[i]) * t))
            }
            let sketch = SpatialSketch(rows, smooth:smooth, closed:closed)
            _ = try sketch.samples()
            return sketch
        }
    }

    /// Walk each intersection graph once. Do not guess the continuation at a fork.
    static func contours(_ mesh: MeshReference, axis: Axis, offset: Double) throws -> [Contour] {
        let lines = mesh.section(z:offset, axis:axis.index)
        var adj: [Point:[Point]] = [:]
        for l in lines {
            guard adj[l.a,default:[]].count < 2, adj[l.b,default:[]].count < 2 else {
                throw MCPFailure("The cut branches. Move the section slightly or repair the non-manifold region.")
            }
            adj[l.a,default:[]].append(l.b)
            adj[l.b,default:[]].append(l.a)
        }
        var paths: [Contour] = []
        func ordered(_ a: Point, _ b: Point) -> Bool {
            a.x == b.x ? (a.y == b.y ? a.z < b.z : a.y < b.y) : a.x < b.x
        }
        let sorted = adj.keys.sorted(by:ordered)
        for start in sorted.filter({ adj[$0]?.count == 1 }) + sorted {
            guard adj[start] != nil else { continue }
            var path = [start], length = 0.0, current = start
            while let choices = adj.removeValue(forKey: current) {
                guard let next = choices.sorted(by:ordered).first(where:{ $0 != path.dropLast().last }) else { break }
                path.append(next)
                length += simd_distance(current,next)
                current = next
            }
            if length > 1e-6 { paths.append(Contour(points:path,length:length)) }
        }
        guard !paths.isEmpty else { throw MCPFailure("No usable contour. Move the cut inside the mesh.") }
        return paths.sorted { $0.length > $1.length }
    }

    // Small linear least-squares problems on centred, scaled data. Refuse an
    // underdetermined model instead of regularising an unsupported dimension.
    private struct Fit {
        var gram: [[Double]]
        let size: Int
        init(_ n: Int) { size = n; gram = .init(repeating:.init(repeating:0,count:n+1), count:n) }
        mutating func add(_ row: [Double], _ y: Double) {
            for i in 0..<size {
                for j in i..<size { gram[i][j] += row[i] * row[j] }
                gram[i][size] += row[i] * y
            }
        }
        func solve() -> [Double]? {
            var a = gram
            for i in 0..<size { for j in 0..<i { a[i][j] = a[j][i] } }
            for i in 0..<size {
                let pivot = (i..<size).max { abs(a[$0][i]) < abs(a[$1][i]) }!
                a.swapAt(i,pivot)
                let d = a[i][i]
                guard abs(d) > 1e-10 else { return nil }
                for j in i...size { a[i][j] /= d }
                for k in 0..<size where k != i {
                    let f = a[k][i]
                    for j in i...size { a[k][j] -= f * a[i][j] }
                }
            }
            return a.map { $0[size] }
        }
    }

    struct Deviation: Encodable, Sendable {
        let rmsMM, maxAbsMM, meanMM: Double
        let samples: Int
        init(_ values: [Double]) {
            samples = values.count
            rmsMM = sqrt(values.reduce(0){ $0+$1*$1 } / Double(samples))
            meanMM = values.reduce(0,+) / Double(samples)
            maxAbsMM = values.map(abs).max() ?? 0
        }
    }

    struct Primitive: Encodable, Sendable {
        let kind: String
        let originMM: Point
        var direction: Point?
        var radiusMM, halfAngleDegrees: Double?
        let deviation: Deviation
    }

    /// Plane normal is the least-variance direction. For a cylinder or cone,
    /// the smallest eigenvector of the centred *normals* is its axis.
    private static func leastAxis(_ vectors: [Point]) -> Point {
        let mean = vectors.reduce(.zero,+) / Double(vectors.count)
        var a = simd_double3x3(diagonal:.zero)
        for v in vectors {
            let d = v - mean
            a[0] += d*d.x; a[1] += d*d.y; a[2] += d*d.z
        }
        var basis = matrix_identity_double3x3
        for _ in 0..<10 {
            for (i,j) in [(0,1),(1,2),(0,2)] where abs(a[i][j]) > 1e-14 {
                let angle = 0.5 * atan2(2*a[i][j],a[j][j]-a[i][i])
                var rot = matrix_identity_double3x3
                rot[i][i] = cos(angle); rot[j][j] = cos(angle)
                rot[i][j] = -sin(angle); rot[j][i] = sin(angle)
                a = rot.transpose * a * rot
                basis = basis * rot
            }
        }
        return basis[(0..<3).min { a[$0][$0] < a[$1][$1] }!]
    }

    struct Region: Sendable, Equatable {
        var minimum, maximum: Point

        func contains(_ p: Point) -> Bool {
            (p-minimum).min() >= 0 && (maximum-p).min() >= 0
        }

        var outline: [InspectionLine] {
            var edges: [InspectionLine] = []
            for axis in Axis.allCases {
                for u in [minimum[axis.u], maximum[axis.u]] {
                    for v in [minimum[axis.v], maximum[axis.v]] {
                        var p = minimum
                        p[axis.u] = u
                        p[axis.v] = v
                        var q = p
                        q[axis.index] = maximum[axis.index]
                        edges.append(InspectionLine(p,q))
                    }
                }
            }
            return edges
        }
    }

    struct Recognition: Sendable {
        let fits: [Primitive]
        let facets, vertices: Int
    }

    /// Keep only complete triangles. A cut across a cap or fillet must not add
    /// synthetic boundary vertices that bias the primitive fit.
    static func recognize(_ mesh: MeshReference, region: Region? = nil) throws -> Recognition {
        let triangles: [SIMD3<Int>]
        let vertices: [Point]
        if let region {
            guard (0..<3).allSatisfy({ region.minimum[$0].isFinite && region.maximum[$0].isFinite &&
                                        region.minimum[$0] <= region.maximum[$0] }) else {
                throw MCPFailure("Choose finite region bounds with each minimum at or below its maximum.")
            }
            var selected = Set<Int>()
            triangles = try mesh.triangles.filter { t in
                try Task.checkCancellation()
                guard region.contains(mesh.points[t.x]), region.contains(mesh.points[t.y]),
                      region.contains(mesh.points[t.z]) else { return false }
                selected.insert(t.x); selected.insert(t.y); selected.insert(t.z)
                return true
            }
            guard !triangles.isEmpty else {
                throw MCPFailure("No complete triangles inside the selected box. Expand the region.")
            }
            vertices = selected.sorted().map { mesh.points[$0] }
        } else {
            triangles = mesh.triangles
            vertices = mesh.points
        }
        let fits = try primitives(mesh, triangles:triangles, vertices:vertices)
        return Recognition(fits:fits, facets:triangles.count, vertices:vertices.count)
    }

    private static func primitives(_ mesh: MeshReference, triangles: [SIMD3<Int>], vertices: [Point]) throws -> [Primitive] {
        let low = vertices.reduce(vertices[0],simd_min)
        let high = vertices.reduce(vertices[0],simd_max)
        let span = simd_length(high-low)
        guard span > 1e-6 else { throw MCPFailure("Check the mesh scale.") }
        let sample = stride(from:0,to:vertices.count,by:max(1,(vertices.count+8191)/8192)).map { vertices[$0] }
        let mean = sample.reduce(.zero,+) / Double(sample.count)
        let pts = sample.map { ($0-mean)/span }
        let n = leastAxis(pts)
        var results = [Primitive(kind:"plane",originMM:mean,direction:n,
                                 deviation:Deviation(pts.map { simd_dot($0,n)*span }))]
        guard sample.count >= 8 else { return results }
        var sphere = Fit(4)
        for p in pts { sphere.add([2*p.x,2*p.y,2*p.z,1], simd_length_squared(p)) }
        if let x = sphere.solve() {
            let center = Point(x[0],x[1],x[2])
            let r = sqrt(max(0,x[3]+simd_length_squared(center)))
            if r > 1e-7 && r < 50 {
                results.append(Primitive(kind:"sphere",originMM:mean+center*span,radiusMM:r*span,
                                         deviation:Deviation(pts.map { (simd_distance($0,center)-r)*span })))
            }
        }
        var normals: [Point] = []
        for i in stride(from:0,to:triangles.count,by:max(1,(triangles.count+4095)/4096)) {
            let t = triangles[i], a = mesh.points[t.x]
            normals.append(simd_normalize(simd_cross(mesh.points[t.y]-a,mesh.points[t.z]-a)))
        }
        var axes = Axis.allCases.map(\.normal)
        axes.append(leastAxis(normals))
        // End caps give clusters of identical normals. Try the most frequent
        // as an additional axis, then filter cap-only vertices for that fit.
        var bins: [Point:Int] = [:]
        var mode = 1
        var frequent: Point?
        for n in normals {
            let k = (n*10000).rounded(.toNearestOrAwayFromZero)
            bins[k,default:0] += 1
            if let count = bins[k], count > mode { mode = count; frequent = n }
        }
        if let frequent { axes.append(frequent) }
        var best: [String:Primitive] = [:]
        for axis in axes {
            try Task.checkCancellation()
            let u = simd_normalize(simd_cross(axis,abs(axis.x)<0.8 ? Point(1,0,0) : Point(0,1,0)))
            let v = simd_cross(axis,u)
            var sides = Set<Int>()
            for t in triangles {
                let a = mesh.points[t.x]
                let normal = simd_normalize(simd_cross(mesh.points[t.y]-a,mesh.points[t.z]-a))
                if abs(simd_dot(normal,axis)) < 0.99999 {
                    sides.insert(t.x); sides.insert(t.y); sides.insert(t.z)
                }
            }
            guard sides.count >= 8 else { continue }
            let ids = sides.sorted()
            let section: [Point] = stride(from:0,to:ids.count,by:max(1,(ids.count+8191)/8192)).map {
                let p = (mesh.points[ids[$0]]-mean)/span
                return Point(simd_dot(p,u),simd_dot(p,v),simd_dot(p,axis))
            }
            guard let lo = section.map(\.z).min(), let hi = section.map(\.z).max(), hi-lo > 1e-5 else { continue }
            var circle = Fit(3)
            for p in section { circle.add([2*p.x,2*p.y,1],p.x*p.x+p.y*p.y) }
            guard let c = circle.solve() else { continue }
            for tapered in [false,true] {
                var x = c[0], y = c[1], radius = sqrt(max(0,c[2]+x*x+y*y)), slope = 0.0
                for _ in 0..<10 {
                    var fit = Fit(tapered ? 4 : 3)
                    for p in section {
                        let dx = p.x-x, dy = p.y-y, distance = hypot(dx,dy)
                        if distance < 1e-10 { continue }
                        var row = [dx/distance,dy/distance,1]
                        if tapered { row.append(p.z) }
                        fit.add(row,distance-radius-slope*p.z)
                    }
                    guard let shift = fit.solve() else { radius = -1; break }
                    x += shift[0]; y += shift[1]; radius += shift[2]
                    if tapered { slope += shift[3] }
                    if shift.map(abs).max()! < 1e-10 { break }
                }
                guard radius > 1e-6, radius < 50, radius + min(lo*slope,hi*slope) >= -1e-6,
                      !tapered || (abs(slope)>1e-5 && abs(slope)<50) else { continue }
                let values = section.map { (hypot($0.x-x,$0.y-y)-radius-slope*$0.z)*span/hypot(1,slope) }
                let fit = Primitive(kind:tapered ? "cone" : "cylinder", originMM:mean+(u*x+v*y)*span,
                                    direction:slope < 0 ? -axis : axis, radiusMM:radius*span,
                                    halfAngleDegrees:tapered ? atan(abs(slope))*180 / .pi : nil,
                                    deviation:Deviation(values))
                if fit.deviation.rmsMM < (best[fit.kind]?.deviation.rmsMM ?? .infinity) { best[fit.kind] = fit }
            }
        }
        results += best.values
        return results.sorted { a,b in
            if a.deviation.rmsMM == b.deviation.rmsMM { return a.kind < b.kind }
            return a.deviation.rmsMM < b.deviation.rmsMM
        }
    }

    struct Patch: Sendable {
        let design: SurfaceDesign
        let cells: [Double?]
        let deviation: Deviation
        let resolution: Int
    }

    /// Sample the upper envelope by projected barycentric coordinates. A fixed
    /// world grid avoids weighting densely tessellated regions more heavily.
    static func patch(_ mesh: MeshReference, axis: Axis, depth: Double, compare: SurfaceDesign? = nil) throws -> Patch {
        let steps = 24, n = steps + 1
        let dims = mesh.maximum - mesh.minimum
        let w = dims[axis.u], h = dims[axis.v]
        guard w >= 0.05, h >= 0.05 else { throw MCPFailure("Choose a view with a wider projected footprint.") }
        let base = (mesh.minimum[axis.index]+mesh.maximum[axis.index])/2
        let vertices = mesh.points.map { p -> Point in
            Point((p[axis.u]-mesh.minimum[axis.u])/w*Double(steps),
                  (p[axis.v]-mesh.minimum[axis.v])/h*Double(steps),p[axis.index]-base)
        }
        var grid = [Double](repeating:-.infinity,count:n*n)
        var work = 0
        for (i,t) in mesh.triangles.enumerated() {
            if i.isMultiple(of:256) { try Task.checkCancellation() }
            let a = vertices[t.x], b = vertices[t.y], c = vertices[t.z]
            let u = b-a, v = c-a, det = u.x*v.y - u.y*v.x
            if abs(det) < 1e-12 { continue }
            let x0 = max(0, Int(min(a.x,b.x,c.x).rounded(.up)))
            let y0 = max(0, Int(min(a.y,b.y,c.y).rounded(.up)))
            let x1 = min(steps, Int(max(a.x,b.x,c.x)))
            let y1 = min(steps, Int(max(a.y,b.y,c.y)))
            if x1 < x0 || y1 < y0 { continue }
            work += (x1-x0+1)*(y1-y0+1)
            guard work < 10_000_000 else { throw MCPFailure("Too many overlapping facets. Isolate one skin.") }
            for y in y0...y1 {
                for x in x0...x1 {
                    let dx = Double(x)-a.x, dy = Double(y)-a.y
                    let s = (dx*v.y - dy*v.x)/det, t = (dy*u.x - dx*u.y)/det
                    if s >= -1e-9 && t >= -1e-9 && s+t <= 1+1e-9 {
                        grid[y*n+x] = max(grid[y*n+x], a.z + s*u.z + t*v.z)
                    }
                }
            }
        }
        func basis(_ k: Int) -> [Double] {
            let t = Double(k)/Double(steps), r = 1-t
            return [r*r*r,3*r*r*t,3*r*t*t,t*t*t]
        }
        let table = (0..<n).map(basis)
        func row(_ i: Int) -> [Double] {
            table[i%n].flatMap { a in table[i/n].map { b in a*b } }
        }
        let valid = grid.indices.filter { grid[$0].isFinite }
        guard valid.count*4 >= grid.count*3 else {
            throw MCPFailure("Less than 75% of the grid hits the mesh. Choose a flatter scan or another view.")
        }
        var fit = Fit(16)
        for i in valid { fit.add(row(i),grid[i]) }
        guard let heights = fit.solve() else { throw MCPFailure("Not enough independent samples to fit the scan.") }
        var origin = mesh.minimum
        origin[axis.index] = base
        let design = compare ?? SurfaceDesign(origin:origin,axisU:Axis.allCases[axis.u].normal,axisV:Axis.allCases[axis.v].normal,
                                              width:w,height:h,depth:depth,patches:[.init(heights:heights)])
        try design.validate()
        var cells = [Double?](repeating:nil,count:grid.count)
        for i in valid {
            let value: Double
            if compare != nil {
                let uv = SIMD2(Double(i%n),Double(i/n)) / Double(steps)
                let p = try design.probe(atU:uv.x,atV:uv.y).positionMM
                guard design.region == nil, abs(p[axis.u]-origin[axis.u]-uv.x*w) < 1e-5,
                      abs(p[axis.v]-origin[axis.v]-uv.y*h) < 1e-5 else {
                    throw MCPFailure("Compare an untrimmed surface over the same scan footprint, axis and orientation.")
                }
                value = p[axis.index]-base
            } else {
                value = zip(row(i),heights).reduce(0.0) { $0 + $1.0 * $1.1 }
            }
            cells[i] = value-grid[i]
        }
        return Patch(design:design,cells:cells,deviation:Deviation(cells.compactMap{$0}),resolution:n)
    }

    enum Action: String, CaseIterable, Sendable { case section, recognize, patch, compare }
    struct Request: Sendable {
        var action: Action = .section
        var axis: Axis = .z
        var offset: Double = 0
        var contour = 1
        var stations = 16
        var smooth = true
        var depth: Double = 3
        var comparison: SurfaceDesign?
        var region: Region?

        func analyze(_ mesh: MeshReference) async throws -> Output {
            let job = Task.detached(priority:.userInitiated) { () throws -> Output in
                try Task.checkCancellation()
                switch action {
                case .recognize: return .primitives(try recognize(mesh,region:region))
                case .section:
                    let paths = try contours(mesh,axis:axis,offset:offset)
                    guard (1...paths.count).contains(contour) else {
                        throw MCPFailure("Choose a contour between 1 and \(paths.count).")
                    }
                    let path = paths[contour-1]
                    let sketch = try path.fit(stations:stations,smooth:smooth)
                    return .section(path, paths.count, sketch, try sketch.samples())
                case .compare, .patch:
                    guard (action == .compare) == (comparison != nil) else {
                        throw MCPFailure("Choose an enabled Surface for comparison only.")
                    }
                    return .patch(try patch(mesh,axis:axis,depth:depth,compare:comparison), comparing:action == .compare)
                }
            }
            return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
        }
    }

    enum Output: Sendable {
        case section(Contour, Int, SpatialSketch, [Point])
        case primitives(Recognition)
        case patch(Patch, comparing: Bool)

        @MainActor func create(in doc: SceneDocument, revision: UInt64, preview: Bool) async throws -> (String,Double?) {
            switch self {
            case .section(_,_,let sketch,_):
                let edit = SpatialEdit(.path(sketch), name:"Scan section")
                _ = try await edit.apply(doc,revision:revision,preview:preview)
                return (edit.id.description,nil)
            case .patch(let fit,false):
                let edit = SurfaceEdit(design:fit.design)
                let result = try await edit.run(in:doc,revision:revision,preview:preview)
                return (edit.id.description,result.scene.properties.volume)
            default:
                throw MCPFailure("Choose Section or Patch to create a feature.")
            }
        }
    }
}
