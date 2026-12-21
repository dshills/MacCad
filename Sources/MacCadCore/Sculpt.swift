import Foundation
import simd
import MacCadSketch
import MacCadGeometry

/// Persistent control cage and ordered modifiers in the component frame.
/// Stored vertex indices are zero based. Regeneration never depends on dictionary order.
public struct SculptDesign: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>
    public enum Axis: String, Codable, CaseIterable, Sendable {
        case x, y, z
        public var index: Int { switch self { case .x: 0; case .y: 1; case .z: 2 } }
    }
    public enum Seed: String, Codable, CaseIterable, Sendable { case cube, sphere, cylinder, plane, custom, body }
    public struct Operation: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, CaseIterable, Sendable { case bend, twist, taper, bulge, stretch, lattice, path }
        public var kind: Kind; public var axis: Axis; public var amount: Double
        /// Normalized active interval. Omitted bounds use the full axis.
        public var start, end: Double?
        /// XYZ offset field, triquadratic 3×3×3, x fastest.
        public var offsets: [Point]?
        /// Ordered centerline stations in component space.
        public var path: [Point]?
        public init(kind: Kind, axis: Axis = .x, amount: Double = 0) { self.kind = kind; self.axis = axis; self.amount = amount }
    }
    public struct Cage: Codable, Equatable, Sendable {
        public var vertices: [Point]; public var faces: [[Int]]; public var creases: [[Int]]?
        public init(vertices: [Point], faces: [[Int]], creases: [[Int]]? = nil) {
            self.vertices = vertices; self.faces = faces; self.creases = creases
        }
    }
    public var seed: Seed; public var size, center: Point?; public var divisions: Int?
    public var sharpness: Double?; public var cage: Cage?; public var operations: [Operation]?
    /// Fixed in the same coordinate frame as the cage. Deformations act on the
    /// outside only, so reshaping a grip never bends its mating surfaces.
    public struct Pocket: Codable, Equatable, Sendable {
        public var low, high: Point
        fileprivate func validate() throws {
            guard low.isFiniteSculpt, high.isFiniteSculpt, (high-low).min() >= 0.001,
                  (high-low).max() <= 100_000, simd_abs(low).max() < 1e6, simd_abs(high).max() < 1e6 else {
                throw SketchError.invalid("Check the lower and upper corners of the cover pocket.")
            }
        }
    }
    public var pocket: Pocket?
    public init(seed: Seed = .cube) { self.seed = seed }

    public func validate(inputs: [FeatureInput]) throws {
        try pocket?.validate()
        if seed == .body {
            guard inputs.count == 1, case .target = inputs[0], cage == nil, size == nil, center == nil, pocket == nil,
                  sharpness == nil, operations?.isEmpty == false else {
                throw SketchError.invalid("Choose one original solid and a deformation without cage settings.")
            }
        } else {
            guard inputs.isEmpty else { throw SketchError.invalid("A subdivision cage cannot also use a solid.") }
            _ = try controls()
        }
        guard (0...3).contains(divisions ?? 2), (operations?.count ?? 0) <= 12 else {
            throw SketchError.invalid("Use 0–3 subdivisions and up to 12 modifiers.")
        }
        for op in operations ?? [] { try op.validate() }
    }

    /// Snapshot a group of component-space bounding boxes. Support loops next
    /// to each rim isolate the corner rounding from the long stretches of wall.
    public static func cover(low: Point, high: Point, gap: Double, stock: Double) throws -> Self {
        guard (high-low).min() > 0, (0...1000).contains(gap), (0.1...1000).contains(stock) else {
            throw SketchError.invalid("Use a gap of 0–1000 mm and cover stock of 0.1–1000 mm.")
        }
        let pocket = Pocket(low: low - gap, high: high + gap)
        try pocket.validate()
        let lo = pocket.low - stock, hi = pocket.high + stock
        var vertices = [Point](), faces = [[Int]](), ids = [SIMD3<Int>:Int]()
        func index(_ ix: SIMD3<Int>) -> Int {
            if let i = ids[ix] { return i }
            var v = Point.zero
            for d in 0..<3 { v[d] = [lo[d],pocket.low[d],pocket.high[d],hi[d]][ix[d]] }
            ids[ix] = vertices.count
            vertices.append(v)
            return vertices.count - 1
        }
        for d in 0..<3 {
            for side in [0,3] {
                for u in 0..<3 {
                    for v in 0..<3 {
                        var face = [Int]()
                        for (a,b) in [(u,v),(u+1,v),(u+1,v+1),(u,v+1)] {
                            var p = SIMD3<Int>.zero
                            p[d] = side; p[(d+1)%3] = a; p[(d+2)%3] = b
                            face.append(index(p))
                        }
                        if side == 0 { face.reverse() }
                        faces.append(face)
                    }
                }
            }
        }
        var design = Self(seed: .custom)
        design.cage = Cage(vertices: vertices, faces: faces)
        design.pocket = pocket
        design.divisions = 1
        design.sharpness = 0.15
        try design.validate(inputs: [])
        return design
    }

    public func controls() throws -> Cage {
        let extent=size ?? [100,60,30], origin=center ?? .zero
        guard (0...1).contains(sharpness ?? 0), extent.min() > 0.001, extent.max() <= 100_000,
              extent.isFiniteSculpt, origin.isFiniteSculpt else { throw SketchError.invalid("Check cage size, center and sharpness.") }
        if seed == .custom {
            guard let cage, size == nil, center == nil else { throw SketchError.invalid("Supply just the custom cage in component coordinates.") }
            try cage.validate()
            return cage
        }
        guard cage == nil, seed != .body else { throw SketchError.invalid("Choose Custom to use cage data.") }
        var v = [Point](), f = [[Int]]()
        if seed == .cylinder {
            for z in [-1.0,1.0] {
                for i in 0..<12 {
                    let a = Double(i) * .pi / 6
                    v.append([cos(a),sin(a),z])
                }
            }
            f=[Array((0..<12).reversed()),Array(12..<24)]
            for i in 0..<12 {
                let j=(i+1)%12
                f.append([i,j,j+12,i+12])
            }
        } else {
            v=[[-1,-1,-1],[1,-1,-1],[1,1,-1],[-1,1,-1],[-1,-1,1],[1,-1,1],[1,1,1],[-1,1,1]]
            f=[[0,3,2,1],[4,5,6,7],[0,1,5,4],[1,2,6,5],[2,3,7,6],[3,0,4,7]]
            if seed == .sphere || seed == .plane {
                let more = try Cage(vertices:v,faces:f).refined(sharpness:1)
                v = seed == .sphere ? more.vertices.map(simd_normalize) : more.vertices
                f = more.faces
            }
        }
        let scaled = v.map { origin + $0 * extent * 0.5 }
        return Cage(vertices:scaled, faces:f)
    }

    /// Primitive seeds fit the refined cage to their requested extents. Carry
    /// that transform into editable coordinates before switching to Custom.
    /// Otherwise the first tiny drag would also shrink every untouched side.
    public func editableControls() throws -> Cage {
        var raw = try controls()
        guard seed != .custom else { return raw }
        let levels = divisions ?? 2
        guard (0...3).contains(levels) else { throw SketchError.invalid("Use 0–3 subdivisions.") }
        var limit = raw
        for _ in 0..<levels { limit = try limit.refined(sharpness: sharpness ?? 0) }
        let fit = try SculptBounds(limit.vertices)
        let origin = center ?? .zero, requested = size ?? [100,60,30]
        raw.vertices = raw.vertices.map { origin + ($0 - fit.middle) * requested / fit.extent }
        return raw
    }

    /// A preview polyhedron. The B-rep interpolates its corners with shared cubic boundary curves.
    public func resolved(source: DisplayMesh? = nil) throws -> Cage {
        let n=divisions ?? (seed == .body ? 1 : 2)
        guard (0...3).contains(n) else { throw SketchError.invalid("Use 0–3 subdivisions.") }
        var mesh:Cage
        if seed == .body {
            guard let source else { throw SketchError.invalid("Select a source solid.") }
            mesh = try Cage.triangles(source, levels:n)
        } else {
            mesh = try controls()
            for _ in 0..<n {
                mesh = try mesh.refined(sharpness: sharpness ?? 0)
            }
            guard mesh.faces.count <= 512, mesh.faces.allSatisfy({$0.count==4}) else {
                throw SketchError.invalid("Use at most 512 final patches and subdivide non-quad cages at least once.")
            }
            if seed != .custom {
                let bounds = try SculptBounds(mesh.vertices)
                let requested = size ?? [100,60,30]
                let origin = center ?? .zero
                mesh.vertices = mesh.vertices.map { origin + ($0 - bounds.middle) * requested / bounds.extent }
            }
        }
        for op in operations ?? [] { mesh.vertices = try op.apply(to:mesh.vertices) }
        return mesh
    }
}

private typealias P = SculptDesign.Point
private extension SIMD3 where Scalar == Double {
    var isFiniteSculpt: Bool { x.isFinite && y.isFinite && z.isFinite }
}
private struct SculptBounds {
    let low, middle, extent: P
    init(_ points:[P]) throws {
        var lo=P(repeating:.infinity), hi=P(repeating:-.infinity)
        for v in points {
            guard v.isFiniteSculpt else { throw SketchError.invalid("Check the sculpt coordinates.") }
            lo=simd_min(lo,v); hi=simd_max(hi,v)
        }
        low=lo; middle=(lo+hi)/2; extent=hi-lo
        guard extent.min() > 1e-6, simd_abs(lo).max() < 1e6, simd_abs(hi).max() < 1e6 else {
            throw SketchError.invalid("The sculpt must enclose a volume inside the modeling envelope.")
        }
    }
}

private struct Edge: Hashable {
    let a,b:Int
    init(_ a:Int,_ b:Int) {self.a=min(a,b);self.b=max(a,b)}
    var pair:[Int] {[a,b]}
}
private func edges(_ f:[Int])->[Edge] { f.indices.map { Edge(f[$0], f[($0+1)%f.count]) } }

extension SculptDesign.Cage {
    /// Use the selected polygon's own normal for a face. For an edge or vertex,
    /// blend neighboring unit normals with equal weight, independent of area.
    public func direction(of selection: [Int]) throws -> SIMD3<Double> {
        try validate()
        let selected = Set(selection)
        guard !selected.isEmpty, selected.count == selection.count else {
            throw SketchError.invalid("Choose one vertex, edge or face.")
        }
        var direction = P.zero
        for f in faces where selected.isSubset(of: f) {
            if selection.count > 2 && selection.count != f.count { continue }
            if selection.count == 2 && !edges(f).contains(Edge(selection[0],selection[1])) { continue }
            var n = P.zero
            for i in 1..<(f.count-1) {
                n += simd_cross(vertices[f[i]] - vertices[f[0]], vertices[f[i+1]] - vertices[f[0]])
            }
            if simd_length(n) > 1e-10 { direction += simd_normalize(n) }
        }
        guard simd_length(direction) > 1e-8 else { throw SketchError.invalid("Select one cage element with a clear normal.") }
        return simd_normalize(direction)
    }

    /// Maximum normal change per mm between adjacent face centers. This is a
    /// discrete preview diagnostic, not a differential property of the B-rep.
    public func bending() -> [Double] {
        var owners = [Edge:Int](), normals = [P](), centers = [P]()
        var values = [Double](repeating: 0, count: faces.count)
        for (i,f) in faces.enumerated() {
            guard f.count >= 3, f.allSatisfy(vertices.indices.contains) else { return [] }
            let center = f.reduce(P.zero) { $0 + vertices[$1] } / Double(f.count)
            var n = P.zero
            for j in f.indices { n += simd_cross(vertices[f[j]] - center, vertices[f[(j+1)%f.count]] - center) }
            normals.append(n / max(1e-12, simd_length(n)))
            centers.append(center)
            for edge in edges(f) {
                if let j = owners[edge] {
                    let angle = acos(max(-1,min(1,simd_dot(normals[i],normals[j]))))
                    let rate = angle / max(1e-9,simd_distance(center,centers[j]))
                    values[i] = max(values[i],rate); values[j] = max(values[j],rate)
                } else { owners[edge] = i }
            }
        }
        return values
    }
    public var edgePairs:[[Int]] {
        var seen=Set<Edge>()
        return faces.flatMap(edges).filter { seen.insert($0).inserted }.map(\.pair)
    }
    fileprivate func validate() throws {
        guard (4...512).contains(vertices.count), (4...512).contains(faces.count), (creases?.count ?? 0) <= 1024 else {
            throw SketchError.invalid("Supply 4–512 vertices and faces.")
        }
        _ = try SculptBounds(vertices)
        var balance=[Edge:Int](), degree=[Edge:Int](), used=Set<Int>()
        for f in faces {
            guard (3...32).contains(f.count), Set(f).count == f.count, f.allSatisfy(vertices.indices.contains) else {
                throw SketchError.invalid("Supply 3–32 distinct zero-based cage vertex indices per face.")
            }
            for (i,e) in edges(f).enumerated() {
                guard simd_distance(vertices[e.a],vertices[e.b])>1e-6 else {throw SketchError.invalid("A cage edge collapsed.")}
                balance[e,default:0] += f[i] == e.a ? 1 : -1
                degree[e,default:0] += 1
                used.insert(f[i])
            }
        }
        guard used.count == vertices.count, degree.values.allSatisfy({$0==2}), balance.values.allSatisfy({$0==0}),
              (creases ?? []).allSatisfy({$0.count==2 && degree[Edge($0[0],$0[1])] != nil}) else {
            throw SketchError.invalid("Close the cage, orient adjacent faces consistently and crease only existing edges.")
        }
    }

    /// Catmull–Clark face, edge and vertex stencils with hard creases and semi-sharp blending.
    public func refined(sharpness s:Double) throws -> Self {
        try validate()
        guard (0...1).contains(s), faces.reduce(0,{$0+$1.count}) <= 512 else {
            throw SketchError.invalid("Reduce the subdivision level to stay within 512 patches.")
        }
        let fp = faces.map { f in f.reduce(P.zero) { $0+vertices[$1] } / Double(f.count) }
        var neighbors=[Edge:[Int]]()
        var ring=Array(repeating:[Int](),count:vertices.count)
        var around=ring
        let hard = Set((creases ?? []).map { Edge($0[0],$0[1]) })
        for (i,f) in faces.enumerated() {
            for e in edges(f) { neighbors[e,default:[]].append(i) }
            for v in f { around[v].append(i) }
        }
        var pts=vertices+fp, ids=[Edge:Int](), sharp=[[Int]](), quads=[[Int]]()
        for pair in edgePairs {
            let a=pair[0], b=pair[1], e=Edge(a,b), idx=pts.count
            guard let pair=neighbors[e], pair.count==2 else {throw SketchError.invalid("A cage edge is open.")}
            ring[a].append(b);ring[b].append(a)
            let mid=(vertices[a]+vertices[b])/2
            let smooth=(mid*2+fp[pair[0]]+fp[pair[1]])/4
            ids[e]=idx
            pts.append(hard.contains(e) ? mid : smooth+(mid-smooth)*s)
            if hard.contains(e) {sharp += [[a,idx],[b,idx]]}
        }
        for i in vertices.indices {
            let corner=vertices[i]
            let pins=ring[i].filter {hard.contains(Edge(i,$0))}
            let n=Double(ring[i].count)
            guard n >= 3 else {throw SketchError.invalid("A cage vertex needs at least three neighbors.")}
            if pins.count>=3 {continue}
            let avg=around[i].reduce(P.zero) {$0+fp[$1]}/n
            let outer=ring[i].reduce(P.zero) {$0+vertices[$1]}/n
            var smooth=(avg+outer+corner*(n-2))/n
            if pins.count==2 {smooth=(corner*6+vertices[pins[0]]+vertices[pins[1]])/8}
            pts[i]=smooth+(corner-smooth)*s
        }
        for (i,f) in faces.enumerated() {
            let rim=edges(f).map {ids[$0]!}
            for (j,v) in f.enumerated() {
                quads.append([v,rim[j],vertices.count+i,rim[(j+f.count-1)%f.count]])
            }
        }
        return Self(vertices:pts,faces:quads,creases:sharp)
    }

    /// Propagate a midpoint cut across opposite quadrilateral edges.
    public func loop(_ a:Int,_ b:Int) throws -> Self {
        try validate()
        let initial=Edge(a,b)
        guard edgePairs.contains(initial.pair) else {throw SketchError.invalid("Select a cage edge.")}
        var split:Set<Edge>=[initial], changed=true
        while changed {
            changed=false
            for f in faces {
                let rim=edges(f)
                for j in rim.indices where split.contains(rim[j]) {
                    guard f.count==4 else {throw SketchError.invalid("A loop needs a continuous ring of quads.")}
                    if split.insert(rim[(j+2)%4]).inserted {changed=true}
                }
            }
        }
        var v=vertices, fs=[[Int]](), points=[Edge:Int]()
        for pair in edgePairs {
            let e=Edge(pair[0],pair[1])
            if split.contains(e) {
                points[e]=v.count
                v.append((vertices[e.a]+vertices[e.b])/2)
            }
        }
        for f in faces {
            let rim=edges(f)
            guard let i=rim.firstIndex(where:split.contains) else {fs.append(f);continue}
            guard rim.filter(split.contains).count==2 else {throw SketchError.invalid("The loop crosses itself.")}
            let j=points[rim[i]]!, k=points[rim[(i+2)%4]]!
            fs += [[f[i],j,k,f[(i+3)%4]],[j,f[(i+1)%4],f[(i+2)%4],k]]
        }
        let hard = (creases ?? []).flatMap { pair -> [[Int]] in
            guard let m=points[Edge(pair[0],pair[1])] else{return [pair]}
            return [[pair[0],m],[pair[1],m]]
        }
        let result=Self(vertices:v,faces:fs,creases:hard)
        try result.validate()
        return result
    }
}

extension SculptDesign.Cage {
    /// Subdivide every triangle uniformly, so adjacent triangles always agree on edge stations.
    fileprivate static func triangles(_ mesh:DisplayMesh, levels:Int) throws -> Self {
        let count=mesh.indices.count / 3
        guard count>0, count <= (4096 >> (2*levels)) else {
            throw SketchError.invalid("Use a smaller source or fewer levels. Source deformations allow 4096 final triangles.")
        }
        var v=[P](), faces=[[Int]](), indices=[P:Int]()
        func add(_ p:P) -> Int {
            if let idx=indices[p] {return idx}
            indices[p]=v.count;v.append(p);return v.count-1
        }
        for i in stride(from:0,to:mesh.indices.count,by:3) {
            faces.append((i..<i+3).map { add(mesh.vertices[Int(mesh.indices[$0])].position+mesh.origin) })
        }
        for _ in 0..<levels {
            var refined=[[Int]]()
            for f in faces {
                let a=f[0], b=f[1], c=f[2]
                let ab=add((v[a]+v[b])/2), bc=add((v[b]+v[c])/2), ca=add((v[c]+v[a])/2)
                refined += [[a,ab,ca],[b,bc,ab],[c,ca,bc],[ab,bc,ca]]
            }
            faces=refined
        }
        return Self(vertices:v,faces:faces)
    }

    /// Interpolating cubic boundary handles projected into averaged tangent planes.
    /// The same endpoint handle is shared by both patches along every non-crease edge.
    fileprivate func bicubic(sharpness:Double) throws -> [P] {
        let hard=Set((creases ?? []).map { Edge($0[0],$0[1]) })
        var normals=[P](repeating:.zero,count:vertices.count)
        for f in faces {
            let n=simd_cross(vertices[f[2]]-vertices[f[0]],vertices[f[3]]-vertices[f[1]])
            guard simd_length(n)>1e-9 else {throw SketchError.invalid("A sculpt patch collapsed.")}
            for i in f { normals[i]+=simd_normalize(n) }
        }
        func delta(_ a:Int,_ b:Int)->P {
            let v=vertices[b]-vertices[a]
            if hard.contains(Edge(a,b)) || simd_length(normals[a])<1e-8 {return v/3}
            let n=simd_normalize(normals[a])
            return (v-n*(simd_dot(v,n)*(1-sharpness)))/3
        }
        var result=[P]()
        for f in faces {
            var net=[P](repeating:.zero,count:16)
            for i in 0..<4 {
                let a=f[i], v=vertices[a]
                let u=delta(a,f[(i+1)%4]), w=delta(a,f[(i+3)%4])
                let corner=[0,12,15,3][i], along=[4,1,-4,-1][i], cross=[1,-4,-1,4][i]
                net[corner]=v; net[corner+along]=v+u; net[corner+cross]=v+w
                net[corner+along+cross]=v+u+w
            }
            result += net
        }
        return result
    }

    public func moving(_ selection:[Int], by delta:SIMD3<Double>, radius:Double = 0, mirror:SculptDesign.Axis? = nil) throws -> Self {
        try validate()
        guard !selection.isEmpty, selection.allSatisfy(vertices.indices.contains), (0...1e6).contains(radius), delta.isFiniteSculpt else {
            throw SketchError.invalid("Choose existing vertices and a finite displacement.")
        }
        let center=try SculptBounds(vertices).middle
        var targets=selection.map { (vertices[$0],delta) }
        if let ax=mirror?.index {
            for i in selection {
                var v=vertices[i], d=delta
                v[ax]=2*center[ax]-v[ax];d[ax]*=(-1)
                targets.append((v,d))
            }
        }
        var result=self
        for (i,p) in vertices.enumerated() {
            var best=0.0, shift=P.zero
            for (point,offset) in targets {
                let d=simd_distance(p,point)
                let t=d<1e-8 ? 1 : (radius>0 ? max(0,1-d/radius) : 0)
                if t>best {best=t;shift=offset*(t*t*(3-2*t))}
            }
            if let ax=mirror?.index, abs(p[ax]-center[ax])<1e-8 {shift[ax]=0}
            result.vertices[i]+=shift
        }
        try result.validate()
        return result
    }
}

extension SculptDesign.Operation {
    public func validate() throws {
        let lo=start ?? 0, hi=end ?? 1
        guard lo>=0, hi<=1, hi-lo>=0.001, amount.isFinite,
              kind == .lattice || offsets == nil, kind == .path || path == nil else {
            throw SketchError.invalid("Use an increasing range inside 0–1 and fields appropriate for this modifier.")
        }
        switch kind {
        case .bend,.twist:
            guard abs(amount)<=360 else {throw SketchError.invalid("Use an angle within ±360°.") }
        case .stretch,.taper,.bulge:
            guard (-0.95...20).contains(amount) else {throw SketchError.invalid("Enter a fractional size change from −0.95 through 20.") }
        case .lattice:
            guard let offsets, offsets.count==27, offsets.allSatisfy({ $0.isFiniteSculpt && simd_abs($0).max()<=100000 }) else {
                throw SketchError.invalid("Supply 27 lattice displacement vectors in millimeters, X fastest.")
            }
        case .path:
            guard let path, (2...128).contains(path.count), path.allSatisfy({$0.isFiniteSculpt && simd_abs($0).max()<=100000}),
                  zip(path,path.dropFirst()).allSatisfy({simd_distance($0,$1)>1e-6}) else {
                throw SketchError.invalid("Choose 2–128 distinct consecutive path points.")
            }
        }
    }

    public func apply(to points:[SIMD3<Double>]) throws -> [SIMD3<Double>] {
        try validate()
        let box=try SculptBounds(points)
        let a=axis.index, b=(a+1)%3, c=(a+2)%3
        let first=start ?? 0,last=end ?? 1
        var basis=P.zero; basis[a]=1
        var cumulative=[0.0], rotations=[simd_quatd]()
        if let path {
            var tangent=basis, rotation=simd_quatd(angle:0,axis:basis)
            for (p,q) in zip(path,path.dropFirst()) {
                let direction=simd_normalize(q-p)
                rotation=simd_quatd(from:tangent,to:direction)*rotation
                tangent=direction
                rotations.append(rotation)
                cumulative.append(cumulative.last!+simd_distance(p,q))
            }
        }
        let output=points.map { p -> P in
            let uvw=(p-box.low)/box.extent
            let t=uvw[a]
            guard t>=first && t<=last else {return p}
            let u=(t-first)/(last-first)
            let r=p-box.middle
            var q=p
            switch kind {
            case .twist:
                let angle=amount*u*Double.pi/180
                q=box.middle+simd_quatd(angle:angle,axis:basis).act(r)
            case .bend:
                let angle=amount*Double.pi/180
                guard abs(angle)>1e-9 else{return p}
                let radius=box.extent[a]*(last-first)/angle
                q[a]=box.low[a]+first*box.extent[a]+(radius-r[b])*sin(angle*u)
                q[b]=box.middle[b]+radius-(radius-r[b])*cos(angle*u)
            case .bulge,.taper:
                let factor=amount*(kind == .taper ? u : 4*u*(1-u))
                q[b]+=r[b]*factor;q[c]+=r[c]*factor
            case .stretch:
                q[a]+=box.extent[a]*(t-first)*amount
            case .lattice:
                func weights(_ v:Double)->P {[(1-v)*(1-v),2*v*(1-v),v*v]}
                let x=weights(uvw.x), y=weights(uvw.y), z=weights(uvw.z)
                for (i,offset) in offsets!.enumerated() {q+=offset*(x[i%3]*y[(i/3)%3]*z[i/9])}
            case .path:
                let distance=cumulative.last!*u
                let i=(1..<cumulative.count).first(where:{cumulative[$0]>=distance}) ?? cumulative.count-1
                let f=(distance-cumulative[i-1])/(cumulative[i]-cumulative[i-1])
                let center=path![i-1]*(1-f)+path![i]*f
                q=center+rotations[i-1].act(r-basis*r[a])
            }
            // Fade to the protected ends rather than tearing the cage at the limits.
            let fade=min(first>0 ? u*5 : 1,last<1 ? (1-u)*5 : 1,1)
            return p+(q-p)*(fade*fade*(3-2*fade))
        }
        _=try SculptBounds(output)
        return output
    }
}

extension GeometryService {
    public func sculpt(_ design:SculptDesign, source:DisplayMesh?=nil, id:CADID) async throws -> Solid {
        let cage=try design.resolved(source:source)
        let points:[P]
        if design.seed == .body {
            points=cage.faces.flatMap { face in face.map {cage.vertices[$0]} }
        } else {
            points=try cage.bicubic(sharpness:design.sharpness ?? 0)
        }
        let buffer=points.map { MCGPoint(x:$0.x,y:$0.y,z:$0.z) }
        let shell = try await runSolid { result in
            buffer.withUnsafeBufferPointer { ptr in
                mcg_sculpt(ptr.baseAddress,ptr.count,design.seed == .body ? 3 : 16,id.description,result)
            }
        }
        guard let pocket = design.pocket else { return shell }
        try pocket.validate()
        let extent = pocket.high - pocket.low
        let block = try await box(width: extent.x, depth: extent.y, height: extent.z)
        let core = try await transform(block, by: RigidTransform(translation: pocket.low))
        let required = extent.x * extent.y * extent.z
        let inside = try await overlapVolume(between: shell, and: core)
        guard abs(inside-required) <= max(1e-7,required*1e-6) else {
            throw SketchError.invalid("The cage cuts into the protected pocket. Move the wall outward or reduce the deformation.")
        }
        let floor = try await properties(of: shell).minimum.z - 1
        let tool = try await box(width: extent.x, depth: extent.y, height: pocket.high.z-floor)
        let cutter = try await transform(tool, by: RigidTransform(translation: [pocket.low.x,pocket.low.y,floor]))
        return try await combine(shell, tools: [cutter], operation: .cut, partition: false)
    }
}
