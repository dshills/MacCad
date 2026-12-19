import Accelerate
import Foundation
import simd

/// Small-strain, isotropic linear elasticity on a regular grid fitted to one solid.
/// Coordinates and displacements are in mm, loads in N, stresses and moduli in MPa.
public enum StructuralStudy {
    public typealias Point = SIMD3<Double>

    public enum Element: String, CaseIterable, Sendable {
        case hexa8, tetra4
    }

    public struct Material: Sendable {
        public let youngMPa, poisson, yieldMPa, expansionPPM, densityKgM3: Double
        public init(youngMPa: Double, poisson: Double, yieldMPa: Double, expansionPPM: Double = 0, densityKgM3: Double = 0) {
            self.youngMPa = youngMPa; self.poisson = poisson; self.yieldMPa = yieldMPa
            self.expansionPPM = expansionPPM; self.densityKgM3 = densityKgM3
        }
        public static let aluminum = Material(youngMPa: 69_000, poisson: 0.33, yieldMPa: 276, expansionPPM: 23, densityKgM3: 2700)
        public static let steel = Material(youngMPa: 200_000, poisson: 0.30, yieldMPa: 250, expansionPPM: 12, densityKgM3: 7850)
        public static let titanium = Material(youngMPa: 114_000, poisson: 0.34, yieldMPa: 880, expansionPPM: 8.6, densityKgM3: 4500)
        fileprivate var valid: Bool {
            (1...1e7).contains(youngMPa) && (-0.95...0.49).contains(poisson)
                && (0.001...1e6).contains(yieldMPa) && (-500...500).contains(expansionPPM)
        }
    }

    /// Perfect bond at a grid plane. The material applies on its high-coordinate side.
    public struct Layer: Sendable {
        public let axis: Int, fraction: Double, material: Material
        public init(axis: Int, fraction: Double, material: Material) {
            self.axis = axis; self.fraction = fraction; self.material = material
        }
    }

    public struct Result: Sendable {
        public let maxStressMPa, maxDisplacementMM, minSafetyFactor, volumeMM3, volumeError: Double
        public let reactionN, forceN, pitch: Point; public let positions, displacements: [Point]
        public let elements: [[Int]]; public let stressMPa: [Double]; public let fixed, loaded: [Int]
        public let yieldMPa: Double
        public let element: Element, divisions: Int, temperatureChangeC: Double
        public let cellYieldMPa: [Double], layerStartMM: Double?, strainEnergyNMM: Double
        public let relativeResidual: Double
        public let firstMode: Mode?
        public var defaultScale: Double { min(1e6, pitch.max() / max(maxDisplacementMM, 1e-20)) }
    }

    private struct Failure: LocalizedError { let errorDescription: String?; init(_ s: String) { errorDescription = s } }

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

    public struct Mode: Sendable {
        public let frequencyHz, residual, massKg: Double
        public let iterations: Int
        /// Nodal directions scaled to unit peak magnitude. No physical amplitude is implied.
        public let shape: [Point]
    }

    // Block inverse iteration on H = sqrt(M) K⁻¹ sqrt(M). Three translational
    // seeds and a nonsymmetric seed cover bending and torsional modes. A small
    // Rayleigh–Ritz projection avoids slow scalar iteration for paired modes.
    private static func fundamental(base: [Int], massKg: [Double], count: Int,
                                    solve: (inout [Double]) -> Void) throws -> Mode {
        let width = 4
        var root = [Double](repeating:0,count:count)
        for (id,b) in base.enumerated() where b >= 0 {
            // K is N/mm, so M must be N·s²/mm.
            for r in 0..<3 { root[b+r] = sqrt(massKg[id]*0.001) }
        }
        var basis = (0..<width).map { i in
            root.indices.map { j in
                let noise = sin(Double((i+2)*(j+1))*1.234567)
                return root[j] * ((j%3 == i ? 1 : 0) + 0.1*noise)
            }
        }
        for step in 1...48 {
            try Task.checkCancellation()
            // Modified Gram-Schmidt, in mass-weighted coordinates.
            for i in basis.indices {
                for j in 0..<i {
                    let d = vDSP.dot(basis[i],basis[j])
                    basis[i] = vDSP.add(multiplication:(basis[j],-d),basis[i])
                }
                let length = sqrt(vDSP.dot(basis[i],basis[i]))
                guard length.isFinite, length > 0 else { throw Failure("The vibration basis collapsed. Change the mesh.") }
                basis[i] = vDSP.divide(basis[i],length)
            }
            let images = basis.map { q -> [Double] in
                var b = vDSP.multiply(q,root)
                solve(&b)
                return vDSP.multiply(b,root)
            }
            var projection = basis.map { q in images.map { h in vDSP.dot(q,h) } }
            var rotation = (0..<width).map { i in (0..<width).map { j in i == j ? 1.0 : 0.0 } }
            // Orthogonal Jacobi rotations on the 4 × 4 symmetric projection.
            for _ in 0..<10 {
                for i in 0..<width {
                    for j in (i+1)..<width {
                        let cross = projection[i][j]
                        let a = projection[i][i], b = projection[j][j]
                        if abs(cross) <= 1e-14*max(abs(a),abs(b)) { continue }
                        let theta = 0.5 * atan2(2*cross,a-b)
                        let c = cos(theta), s = sin(theta)
                        func rotate(_ x: Double, _ y: Double) -> (Double,Double) { (c*x + s*y, c*y - s*x) }
                        for k in 0..<width {
                            if k != i && k != j {
                                let (x,y) = rotate(projection[i][k],projection[j][k])
                                projection[i][k] = x; projection[k][i] = x
                                projection[j][k] = y; projection[k][j] = y
                            }
                            let (x,y) = rotate(rotation[i][k],rotation[j][k])
                            rotation[i][k] = x; rotation[j][k] = y
                        }
                        projection[i][i] = c*c*a + s*s*b + 2*c*s*cross
                        projection[j][j] = c*c*b + s*s*a - 2*c*s*cross
                        projection[i][j] = 0; projection[j][i] = 0
                    }
                }
            }
            let index = (0..<width).max { projection[$0][$0] < projection[$1][$1] }!
            let mu = projection[index][index]
            guard mu.isFinite, mu > 0 else { throw Failure("The vibration eigenvalue is invalid.") }
            func combine(_ vectors: [[Double]]) -> [Double] {
                var sum = [Double](repeating:0,count:count)
                for (i,weight) in rotation[index].enumerated() {
                    sum = vDSP.add(multiplication:(vectors[i],weight),sum)
                }
                return sum
            }
            let image = combine(images)
            // For x=M⁻¹/² Hq, Kx=M¹/² q. Check the force residual against λMx.
            let kx = vDSP.multiply(root,combine(basis))
            let diff = vDSP.add(multiplication:(vDSP.multiply(root,image),-1/mu),kx)
            let residual = sqrt(vDSP.dot(diff,diff)/vDSP.dot(kx,kx))
            if residual < 1e-6 {
                let x = vDSP.divide(image,root)
                let shape = base.map { b -> Point in b < 0 ? .zero : [x[b],x[b+1],x[b+2]] }
                let peak = shape.map { simd_length($0) }.max() ?? 0
                guard peak.isFinite, peak > 0 else { throw Failure("Invalid modal displacement.") }
                return Mode(frequencyHz:1/(2*Double.pi*sqrt(mu)),residual:residual,
                            massKg:massKg.reduce(0,+),iterations:step,shape:shape.map { $0/peak })
            }
            basis = images
        }
        throw Failure("The first vibration mode did not converge. Change divisions or disable vibration.")
    }

    /// The six positive-volume tetrahedra around diagonal 0–7 induce the same
    /// diagonal on either side of every shared face, including across a bond.
    private static let tetrahedra = [[0,1,3,7], [0,3,2,7], [0,2,6,7], [0,6,4,7], [0,4,5,7], [0,5,1,7]]

    private static func gradients(of tet: [Int], pitch h: Point) -> [Point] {
        let p = tet.map { Point(corners[$0])*h }
        let a = p[1]-p[0], b = p[2]-p[0], c = p[3]-p[0]
        let determinant = simd_dot(a, simd_cross(b,c))
        let x = simd_cross(b,c)/determinant, y = simd_cross(c,a)/determinant, z = simd_cross(a,b)/determinant
        return [-x-y-z, x, y, z]
    }

    /// Preintegrate each orientation/material once. TET4 has constant strain.
    /// HEXA8 uses 2 × 2 × 2 Gauss integration. Thermal strain is isotropic.
    private struct Kernel {
        let derivatives: [[Point]], stiffness: [Double], thermal: [Double]
        let lambda, mu, freeStrain, weight, yieldMPa: Double

        init(_ derivatives: [[Point]], volume: Double, material: Material, changeC: Double) {
            self.derivatives = derivatives
            weight = volume / Double(derivatives.count)
            yieldMPa = material.yieldMPa
            let nu = material.poisson
            mu = material.youngMPa/(2*(1+nu))
            lambda = 2*mu*nu/(1-2*nu)
            freeStrain = material.expansionPPM * 1e-6 * changeC
            let n = derivatives[0].count*3
            var k = Array(repeating: 0.0, count: n*n)
            var load = Array(repeating: 0.0, count: n)
            for g in derivatives {
                for i in 0..<n {
                    let a = g[i/3], r = i%3
                    load[i] += (3*lambda + 2*mu) * freeStrain * a[r] * weight
                    for j in 0..<n {
                        let b = g[j/3], s = j%3
                        let term = lambda*a[r]*b[s] + mu*a[s]*b[r]
                        k[i*n+j] += (term + (r == s ? mu*simd_dot(a,b) : 0)) * weight
                    }
                }
            }
            stiffness = k; thermal = load
        }

        func evaluate(_ u: [Point]) -> (peak: Double, energy: Double) {
            var peak = 0.0, energy = 0.0
            for g in derivatives {
                var ux = Point.zero, uy = Point.zero, uz = Point.zero
                for i in g.indices {
                    ux += u[i]*g[i].x
                    uy += u[i]*g[i].y
                    uz += u[i]*g[i].z
                }
                // Uniform thermal strain cancels out of the deviatoric stress.
                let normal = Point(ux.x-uy.y, uy.y-uz.z, uz.z-ux.x)
                let shear = Point(ux.y+uy.x, uy.z+uz.y, uz.x+ux.z)
                let vm = mu*sqrt(2*simd_length_squared(normal) + 3*simd_length_squared(shear))
                let direct = Point(ux.x, uy.y, uz.z) - freeStrain
                let trace = direct.x + direct.y + direct.z
                let norm = simd_length_squared(direct) + 0.5*simd_length_squared(shear)
                energy += (0.5*lambda*trace*trace + mu*norm)*weight
                peak = max(peak,vm)
            }
            return (peak,energy)
        }
    }

    public static func solve(_ scene: SolidScene, axis: Int, fixedMax: Bool, forceN: Point,
                             material: Material = .aluminum, divisions: Int = 16, element: Element = .hexa8,
                             layer: Layer? = nil, temperatureChangeC: Double = 0, vibration: Bool = false) throws -> Result {
        try solveCases(scene, axis: axis, fixedMax: fixedMax, loads: [forceN], material: material,
                       divisions: divisions, element: element, layer: layer, temperatureChangeC: temperatureChangeC, vibration:vibration)[0]
    }

    /// A load changes the right-hand side only. Reuse the sampled solid, integration
    /// points and Cholesky factorization within one bounded, independent load set.
    public static func solveCases(_ scene: SolidScene, axis: Int, fixedMax: Bool, loads: [Point],
                                  material: Material = .aluminum, divisions: Int = 16, element: Element = .hexa8,
                                  layer: Layer? = nil, temperatureChangeC: Double = 0, vibration: Bool = false) throws -> [Result] {
        try Task.checkCancellation()
        let materials = [material] + (layer.map { [$0.material] } ?? [])
        guard !vibration || materials.allSatisfy({ (1...100_000).contains($0.densityKgM3) }) else {
            throw Failure("First mode requires a density of 1–100000 kg/m³ for each material.")
        }
        let heated = materials.contains { abs($0.expansionPPM * 1e-6 * temperatureChangeC) > 1e-12 }
        guard (0...2).contains(axis), (6...28).contains(divisions), (1...4).contains(loads.count),
              loads.allSatisfy({ (1e-6...1e9).contains(simd_length($0)) || (heated && $0 == .zero) }),
              materials.allSatisfy({ $0.valid }), (-1000...1000).contains(temperatureChangeC) else {
            throw Failure("Check the axis, applied force or thermal expansion, elastic materials and divisions (6–28).")
        }
        if let layer {
            guard (0...2).contains(layer.axis), (0.05...0.95).contains(layer.fraction) else {
                throw Failure("Choose a layer axis and a split between 5% and 95%.")
            }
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
        let local = element == .hexa8 ? [Array(0..<8)] : tetrahedra
        let gradients: [[[Point]]] = element == .hexa8
            ? [corners.map { self.gradients((Point($0)*2-1)/sqrt(3.0), h) }]
            : tetrahedra.map { [self.gradients(of: $0, pitch: h)] }
        let kernels = materials.flatMap { alloy in
            gradients.map { Kernel($0, volume: volume/Double(local.count), material: alloy, changeC: temperatureChangeC) }
        }
        let split = layer.map { Int(($0.fraction * Double(size[$0.axis])).rounded()) } ?? 0
        var ids = [Index:Int](), nodes = [Point]()
        var elements = [[Int]](), fixed = Set<Int>(), weights = [Int:Int]()
        var templateIDs = [Int](), upperCells = 0
        let start = fixedMax ? size[axis] : 0
        let end = size[axis] - start
        for cell in cells {
            let upper = layer.map { cell[$0.axis] >= split } ?? false
            if upper { upperCells += 1 }
            let idsForCell = corners.map { corner -> Int in
                let index = cell &+ corner
                if let id = ids[index] { return id }
                ids[index] = nodes.count
                nodes.append(mesh.origin + lo + Point(index)*h)
                return nodes.count-1
            }
            for (i, id) in idsForCell.enumerated() where cell[axis] + corners[i][axis] == start {
                fixed.insert(id)
            }
            for (orientation, cornersInElement) in local.enumerated() {
                let cornersOnEnd = cornersInElement.filter { cell[axis] + corners[$0][axis] == end }
                // A full end quad contributes four equal shares. Each end
                // triangle contributes three equal shares of half that area.
                if cornersOnEnd.count >= 3 {
                    for corner in cornersOnEnd { weights[idsForCell[corner],default:0] += 1 }
                }
                templateIDs.append((upper ? local.count : 0) + orientation)
                elements.append(cornersInElement.map { idsForCell[$0] })
            }
        }
        guard layer == nil || (upperCells > 0 && upperCells < cells.count) else {
            throw Failure("The mesh missed one material. Refine it or move the layer split.")
        }
        guard !fixed.isEmpty, !weights.isEmpty else {
            throw Failure("The mesh missed a load or fixture plane. Increase divisions or choose another axis.")
        }
        var rows = [Int32](), cols = [Int32](), values = [Double]()
        var count = 0
        let base = nodes.indices.map { id -> Int in
            if fixed.contains(id) { return -1 }
            count += 3
            return count-3
        }
        let n = local[0].count*3
        let entries = elements.count*n*(n+1)/2
        rows.reserveCapacity(entries)
        cols.reserveCapacity(entries)
        values.reserveCapacity(entries)
        var thermal = Array(repeating: Point.zero, count: nodes.count)
        for (e, ids) in elements.enumerated() {
            try Task.checkCancellation()
            let kernel = kernels[templateIDs[e]]
            let b = ids.map { base[$0] }
            for i in 0..<n {
                thermal[ids[i/3]][i%3] += kernel.thermal[i]
                guard b[i/3] >= 0 else { continue }
                let row = Int32(b[i/3]+i%3)
                for j in 0...i where b[j/3] >= 0 {
                    let col = Int32(b[j/3]+j%3)
                    rows.append(max(row,col))
                    cols.append(min(row,col))
                    values.append(kernel.stiffness[i*n+j])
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
        func solveFree(_ rhs: inout [Double]) {
            rhs.withUnsafeMutableBufferPointer { buffer in
                SparseSolve(factored, DenseVector_Double(count:Int32(count), data:buffer.baseAddress!))
            }
        }
        let mode: Mode?
        if vibration {
            var mass = [Double](repeating:0,count:nodes.count)
            let volumePerNode = volume * 1e-9 / Double(local.count * local[0].count)
            for (e,elementNodes) in elements.enumerated() {
                let share = volumePerNode * materials[templateIDs[e]/local.count].densityKgM3
                for node in elementNodes { mass[node] += share }
            }
            mode = try fundamental(base:base, massKg:mass, count:count, solve:solveFree)
        } else {
            mode = nil
        }
        let total = Double(weights.values.reduce(0,+))
        let fixedNodes = fixed.sorted(), loadedNodes = weights.keys.sorted()
        let cellYield = templateIDs.map { kernels[$0].yieldMPa }
        let layerStart = layer.map { mesh.origin[$0.axis] + lo[$0.axis] + Double(split)*h[$0.axis] }
        return try loads.map { forceN in
            try Task.checkCancellation()
            var rhs = Array(repeating: 0.0, count: count)
            var applied = thermal
            for (id,w) in weights { applied[id] += forceN * (Double(w)/total) }
            for (id,b) in base.enumerated() where b >= 0 {
                for i in 0..<3 { rhs[b+i] = applied[id][i] }
            }
            solveFree(&rhs)
            try Task.checkCancellation()
            let displacement = base.map { b -> Point in
                b < 0 ? .zero : Point(rhs[b],rhs[b+1],rhs[b+2])
            }
            var residual = applied.map { -$0 }
            var stress = [Double](), energy = 0.0, factor = Double.infinity
            stress.reserveCapacity(elements.count)
            for (e, ids) in elements.enumerated() {
                if e.isMultiple(of: 256) { try Task.checkCancellation() }
                let u = ids.map { displacement[$0] }
                let kernel = kernels[templateIDs[e]]
                let state = kernel.evaluate(u)
                energy += state.energy
                stress.append(state.peak)
                if state.peak > 0 { factor = min(factor,kernel.yieldMPa / state.peak) }
                for i in 0..<n {
                    var f = 0.0
                    for j in 0..<n { f += kernel.stiffness[i*n+j]*u[j/3][j%3] }
                    residual[ids[i/3]][i%3] += f
                }
            }
            var reaction = Point.zero, unbalanced = 0.0, loadNorm = 0.0
            for (id,b) in base.enumerated() {
                if b < 0 { reaction += residual[id] }
                else {
                    unbalanced += simd_length_squared(residual[id])
                    loadNorm += simd_length_squared(applied[id])
                }
            }
            let relative = sqrt(unbalanced / loadNorm)
            let peak = stress.max() ?? 0
            let travel = displacement.map { simd_length($0) }.max() ?? 0
            guard peak.isFinite, peak > 0, travel.isFinite, factor.isFinite, energy.isFinite, energy > 0,
                  relative < 1e-6,
                  simd_length(reaction + forceN) < 1e-5 * max(simd_length(forceN), sqrt(loadNorm)) else {
                throw Failure("The mesh failed equilibrium checks. Check the load, geometry and constraints.")
            }
            return Result(maxStressMPa:peak, maxDisplacementMM:travel, minSafetyFactor:factor,
                          volumeMM3:represented, volumeError:error, reactionN:reaction, forceN:forceN, pitch:h,
                          positions:nodes, displacements:displacement, elements:elements, stressMPa:stress,
                          fixed:fixedNodes, loaded:loadedNodes, yieldMPa:material.yieldMPa,
                          element:element, divisions:divisions, temperatureChangeC:temperatureChangeC,
                          cellYieldMPa:cellYield, layerStartMM:layerStart, strainEnergyNMM:energy, relativeResidual:relative, firstMode:mode)
        }
    }
}
