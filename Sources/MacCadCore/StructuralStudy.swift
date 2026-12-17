import Accelerate
import Foundation
import simd

/// Small-strain, isotropic linear elasticity on a regular grid fitted to one solid.
/// Coordinates and displacements are in mm, loads in N, stresses and moduli in MPa.
public enum StructuralStudy {
    public typealias Point = SIMD3<Double>

    public struct Material: Sendable {
        public let youngMPa, poisson, yieldMPa: Double
        public init(youngMPa: Double, poisson: Double, yieldMPa: Double) {
            self.youngMPa = youngMPa
            self.poisson = poisson
            self.yieldMPa = yieldMPa
        }
        public static let aluminum = Material(youngMPa: 69_000, poisson: 0.33, yieldMPa: 276)
        public static let steel = Material(youngMPa: 200_000, poisson: 0.30, yieldMPa: 250)
        public static let titanium = Material(youngMPa: 114_000, poisson: 0.34, yieldMPa: 880)
    }

    public struct Result: Sendable {
        public let maxStressMPa, maxDisplacementMM, minSafetyFactor, volumeMM3, volumeError: Double
        public let reactionN, forceN, pitch: Point
        public let positions, displacements: [Point]
        public let elements: [[Int]]
        public let stressMPa: [Double]
        public let fixed, loaded: [Int]
        public let yieldMPa: Double
        public var defaultScale: Double { min(1e6, pitch.max() / max(maxDisplacementMM, 1e-20)) }
    }

    private struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ s: String) { errorDescription = s }
    }

    private typealias Index = SIMD3<Int>
    private static let corners: [Index] = (0..<8).map { [$0 & 1, ($0 >> 1) & 1, $0 >> 2] }

    /// Even/odd scanlines along X through grid centers. A sub-cell offset avoids
    /// vertex and coincident diagonal hits. Repeated hits are merged at roundoff.
    private static func sample(_ mesh: DisplayMesh, low: Point, pitch: Point, size: Index) throws -> [Index] {
        var rays = [[Double]](repeating: [], count: size.y * size.z)
        let eps = 1e-7
        let points = mesh.vertices.map { ($0.position - low) / pitch }
        for t in stride(from: 0, to: mesh.indices.count, by: 3) {
            if t % 3072 == 0 { try Task.checkCancellation() }
            let a = points[Int(mesh.indices[t])]
            let b = points[Int(mesh.indices[t+1])]
            let c = points[Int(mesh.indices[t+2])]
            let u = b-a, v = c-a
            let determinant = u.y*v.z - u.z*v.y
            if abs(determinant) < 1e-14 { continue }
            let first = simd_min(a,simd_min(b,c)), last = simd_max(a,simd_max(b,c))
            for z in Int(first.z)..<min(Int(last.z)+1,size.z) {
                let dz = Double(z) + 0.5 + eps*0.57 - a.z
                for y in Int(first.y)..<min(Int(last.y)+1,size.y) {
                    let dy = Double(y) + 0.5 + eps - a.y
                    let s = (dy*v.z - dz*v.y)/determinant
                    let r = (dz*u.y - dy*u.z)/determinant
                    if s >= -1e-12 && r >= -1e-12 && s+r <= 1+1e-12 {
                        rays[y + z*size.y].append(a.x + s*u.x + r*v.x)
                    }
                }
            }
        }
        var cells = [Index]()
        for (ray, hits) in rays.enumerated() where !hits.isEmpty {
            var unique = [Double]()
            for x in hits.sorted() where x - (unique.last ?? -.infinity) > 1e-9 { unique.append(x) }
            guard unique.count.isMultiple(of: 2) else {
                throw Failure("Open or ambiguous surface at a grid sample. Change divisions or repair the solid.")
            }
            var crossing = 0
            for x in 0..<size.x {
                while crossing < unique.count && unique[crossing] < Double(x)+0.5 { crossing += 1 }
                if !crossing.isMultiple(of: 2) {
                    cells.append([x,ray % size.y,ray / size.y])
                }
            }
        }
        guard let first = cells.first, cells.count <= 4096 else {
            throw Failure("Use a grid with 1–4096 occupied cells. Change the divisions or choose a thicker body.")
        }
        var remaining = Set(cells), pending = [first]
        remaining.remove(first)
        while let p = pending.popLast() {
            for i in 0..<3 {
                for sign in [-1,1] {
                    var q = p
                    q[i] += sign
                    if remaining.remove(q) != nil { pending.append(q) }
                }
            }
        }
        guard remaining.isEmpty else { throw Failure("The grid cuts a connection. Increase divisions to resolve thin sections.") }
        return cells
    }

    /// Derivatives of the eight trilinear shape functions in physical coordinates.
    private static func gradients(_ p: Point, _ h: Point) -> [Point] {
        corners.map { index in
            let sign = Point(index)*2 - 1
            let a = 1 + sign*p
            let products = Point(a.y*a.z, a.x*a.z, a.x*a.y)
            return sign*products/(4*h)
        }
    }

    // Integrate the isotropic stiffness at 2 × 2 × 2 Gauss points. A single
    // template suffices for all cells, including the partially exposed ones.
    private static func stiffness(_ derivatives: [[Point]], lambda: Double, mu: Double, volume: Double) -> [Double] {
        var k = Array(repeating: 0.0, count: 24*24)
        for g in derivatives {
            for i in 0..<24 {
                let a = g[i/3], r = i%3
                for j in 0..<24 {
                    let b = g[j/3], s = j%3
                    let term = lambda*a[r]*b[s] + mu*a[s]*b[r]
                    k[i*24+j] += (term + (r == s ? mu*simd_dot(a,b) : 0)) * volume/8
                }
            }
        }
        return k
    }

    private static func vonMises(_ gradients: [Point], _ u: [Point], mu: Double) -> Double {
        var ux = Point.zero, uy = Point.zero, uz = Point.zero
        for i in 0..<8 {
            ux += u[i]*gradients[i].x
            uy += u[i]*gradients[i].y
            uz += u[i]*gradients[i].z
        }
        // Hydrostatic stress cancels from von Mises.
        let normal = Point(ux.x-uy.y, uy.y-uz.z, uz.z-ux.x)
        let shear = Point(ux.y+uy.x, uy.z+uz.y, uz.x+ux.z)
        return mu*sqrt(2*simd_length_squared(normal) + 3*simd_length_squared(shear))
    }

    public static func solve(_ scene: SolidScene, axis: Int, fixedMax: Bool, forceN: Point,
                             material: Material = .aluminum, divisions: Int = 16) throws -> Result {
        try solveCases(scene, axis: axis, fixedMax: fixedMax, loads: [forceN], material: material, divisions: divisions)[0]
    }

    /// A load changes the right-hand side only. Reuse the sampled solid, integration
    /// points and Cholesky factorization within one bounded, independent load set.
    public static func solveCases(_ scene: SolidScene, axis: Int, fixedMax: Bool, loads: [Point],
                                  material: Material = .aluminum, divisions: Int = 16) throws -> [Result] {
        try Task.checkCancellation()
        guard (0...2).contains(axis), (6...28).contains(divisions),
              (1...4).contains(loads.count), loads.allSatisfy({ (1e-6...1e9).contains(simd_length($0)) }),
              (1...1e7).contains(material.youngMPa), (-0.95...0.49).contains(material.poisson),
              (0.001...1e6).contains(material.yieldMPa) else {
            throw Failure("Check the axis, nonzero force, elastic material and divisions (6–28).")
        }
        let mesh = scene.mesh
        guard scene.properties.solidCount == 1, scene.properties.volume > 0, !mesh.indices.isEmpty else {
            throw Failure("Select one closed solid with positive volume.")
        }
        var lo = Point(repeating: .infinity), hi = -lo
        for v in mesh.vertices {
            lo = simd_min(lo,v.position)
            hi = simd_max(hi,v.position)
        }
        let span = hi-lo
        guard span.min() > 1e-6, span.max().isFinite else { throw Failure("This solid is too thin for the analysis grid.") }
        var size = Index()
        for i in 0..<3 { size[i] = max(3,Int((Double(divisions)*span[i]/span.max()).rounded())) }
        let h = span/Point(size)
        let cells = try sample(mesh, low: lo, pitch: h, size: size)
        let volume = h.x*h.y*h.z
        let represented = Double(cells.count)*volume
        let error = represented / scene.properties.volume - 1
        guard abs(error) <= 0.15 else {
            throw Failure("Grid volume differs from exact volume by more than 15%. Change divisions or simplify the body.")
        }
        var ids = [Index:Int](), nodes = [Point]()
        var elements = [[Int]](), fixed = Set<Int>(), weights = [Int:Int]()
        let start = fixedMax ? size[axis] : 0
        let end = size[axis] - start
        for cell in cells {
            let idsForCell = corners.map { corner -> Int in
                let index = cell &+ corner
                if let id = ids[index] { return id }
                ids[index] = nodes.count
                nodes.append(mesh.origin + lo + Point(index)*h)
                return nodes.count-1
            }
            for (i, id) in idsForCell.enumerated() {
                let plane = cell[axis] + corners[i][axis]
                if plane == start { fixed.insert(id) }
                if plane == end { weights[id, default:0] += 1 }
            }
            elements.append(idsForCell)
        }
        guard !fixed.isEmpty, !weights.isEmpty else {
            throw Failure("The mesh missed a load or fixture plane. Increase divisions or choose another axis.")
        }
        let nu = material.poisson, mu = material.youngMPa/(2*(1+nu))
        let lambda = 2*mu*nu/(1-2*nu)
        let gauss = corners.map { gradients((Point($0)*2-1)/sqrt(3.0), h) }
        let k = stiffness(gauss,lambda:lambda,mu:mu,volume:volume)
        var rows = [Int32](), cols = [Int32](), values = [Double]()
        var count = 0
        let base = nodes.indices.map { id -> Int in
            if fixed.contains(id) { return -1 }
            count += 3
            return count-3
        }
        rows.reserveCapacity(elements.count*300)
        cols.reserveCapacity(elements.count*300)
        values.reserveCapacity(elements.count*300)
        for element in elements {
            try Task.checkCancellation()
            let b = element.map { base[$0] }
            for i in 0..<24 where b[i/3] >= 0 {
                for j in 0...i where b[j/3] >= 0 {
                    rows.append(Int32(b[i/3]+i%3))
                    cols.append(Int32(b[j/3]+j%3))
                    values.append(k[i*24+j])
                }
            }
        }
        var attr = SparseAttributes_t()
        attr.kind = SparseSymmetric
        attr.triangle = SparseLowerTriangle
        let matrix = SparseConvertFromCoordinate(Int32(count),Int32(count),rows.count,1,attr,rows,cols,values)
        defer { SparseCleanup(matrix) }
        try Task.checkCancellation()
        let factored = SparseFactor(SparseFactorizationCholesky,matrix)
        defer { SparseCleanup(factored) }
        guard factored.status == SparseStatusOK else { throw Failure("Unable to constrain the sampled body. Check the fixed end.") }
        let total = Double(weights.values.reduce(0,+))
        let fixedNodes = fixed.sorted(), loadedNodes = weights.keys.sorted()
        return try loads.map { forceN in
            try Task.checkCancellation()
            var rhs = Array(repeating: 0.0, count: count)
            for (id,w) in weights {
                for i in 0..<3 { rhs[base[id]+i] = forceN[i]*Double(w)/total }
            }
            rhs.withUnsafeMutableBufferPointer { buffer in
                SparseSolve(factored, DenseVector_Double(count:Int32(count), data:buffer.baseAddress!))
            }
            try Task.checkCancellation()
            let displacement = base.map { b -> Point in
                b < 0 ? .zero : Point(rhs[b],rhs[b+1],rhs[b+2])
            }
            var reaction = Point.zero
            var stress = [Double]()
            stress.reserveCapacity(elements.count)
            for element in elements {
                let u = element.map { displacement[$0] }
                var maximum = 0.0
                for g in gauss { maximum = max(maximum, vonMises(g,u,mu:mu)) }
                stress.append(maximum)
                for i in 0..<24 where base[element[i/3]] < 0 {
                    for j in 0..<24 { reaction[i%3] += k[i*24+j]*u[j/3][j%3] }
                }
            }
            let peak = stress.max() ?? 0
            let travel = displacement.map { simd_length($0) }.max() ?? 0
            guard peak.isFinite, peak > 0, travel.isFinite,
                  simd_length(reaction + forceN) < 1e-5*simd_length(forceN) else {
                throw Failure("Support reactions do not balance this load. Check the mesh and boundary conditions.")
            }
            return Result(maxStressMPa:peak, maxDisplacementMM:travel, minSafetyFactor:material.yieldMPa/peak,
                          volumeMM3:represented, volumeError:error, reactionN:reaction, forceN:forceN, pitch:h,
                          positions:nodes, displacements:displacement, elements:elements, stressMPa:stress,
                          fixed:fixedNodes, loaded:loadedNodes, yieldMPa:material.yieldMPa)
        }
    }
}
