import Foundation
import simd
import MacCadGeometry
import MacCadSketch

/// Tensor grid of bicubic Bézier patches in a common local frame.
public struct SurfaceDesign: Equatable, Codable, Sendable {
    public enum Continuity: String, Codable, CaseIterable, Sendable { case G0, G1, G2 }

    /// Span is U, chord V. The mid-chord locus carries sweep and rise.
    /// Tip chord endpoints rotate around it. Camber and pole displacements
    /// stay additive so the designer can tune the planform independently.
    public struct Wing: Equatable, Codable, Sendable {
        public var sweepMM, riseMM, tipScale, twistDegrees: Double
        public var symmetric: Bool

        public init(sweepMM: Double = 0, riseMM: Double = 0, tipScale: Double = 1,
                    twistDegrees: Double = 0, symmetric: Bool = true) {
            self.sweepMM = sweepMM; self.riseMM = riseMM
            self.tipScale = tipScale; self.twistDegrees = twistDegrees; self.symmetric = symmetric
        }
    }

    public struct Patch: Equatable, Codable, Sendable {
        /// U columns of four V ordinates in the working frame, millimeters.
        public var heights: [Double]
        public var fill: Bool
        /// Local span/chord offsets from the nominal lattice, in the same order as heights.
        public var offsets: [SIMD2<Double>]?
        public init(heights: [Double], fill: Bool = false, offsets: [SIMD2<Double>]? = nil) {
            self.offsets = offsets
            self.heights = heights
            self.fill = fill
        }

        private enum CodingKeys: CodingKey { case heights, fill, offsets }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            offsets = try c.decodeIfPresent([SIMD2<Double>].self, forKey: .offsets)
            heights = try c.decode([Double].self, forKey: .heights)
            fill = try c.decodeIfPresent(Bool.self, forKey: .fill) ?? false
        }
    }

    public var origin, axisU, axisV: SIMD3<Double>
    public var width, height, depth: Double
    public var patches: [Patch]
    public var wing: Wing?
    /// Row-major patch order, U first. Default to legacy single-row panels.
    public var rows: Int
    public var columns: Int { rows > 0 ? patches.count / rows : 0 }
    public var continuity: Continuity
    public var seamsU, seamsV: [Continuity]?
    /// U end, V end, opposite corner. The base depth is at U = V = 0.
    public var endDepths: SIMD3<Double>?
    public var trimU, trimV: SIMD2<Double>

    public init(origin: SIMD3<Double> = .zero, axisU: SIMD3<Double> = [1,0,0], axisV: SIMD3<Double> = [0,1,0],
                width: Double = 120, height: Double = 80, depth: Double = 4, patches: [Patch],
                continuity: Continuity = .G2, trimU: SIMD2<Double> = [0,1], trimV: SIMD2<Double> = [0,1],
                rows: Int = 1, seamsU: [Continuity]? = nil, seamsV: [Continuity]? = nil,
                endDepths: SIMD3<Double>? = nil, wing: Wing? = nil) {
        self.wing = wing
        self.origin = origin
        self.axisU = axisU
        self.axisV = axisV
        self.width = width
        self.height = height
        self.depth = depth
        self.patches = patches
        self.rows = rows
        self.seamsU = seamsU
        self.seamsV = seamsV
        self.endDepths = endDepths
        self.continuity = continuity
        self.trimU = trimU
        self.trimV = trimV
    }

    private enum CodingKeys: CodingKey { case origin, axisU, axisV, width, height, depth, patches, continuity, trimU, trimV, rows, seamsU, seamsV, endDepths, wing }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(origin: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .origin) ?? .zero,
                  axisU: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .axisU) ?? [1,0,0],
                  axisV: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .axisV) ?? [0,1,0],
                  width: try c.decodeIfPresent(Double.self, forKey: .width) ?? 120,
                  height: try c.decodeIfPresent(Double.self, forKey: .height) ?? 80,
                  depth: try c.decodeIfPresent(Double.self, forKey: .depth) ?? 4,
                  patches: try c.decode([Patch].self, forKey: .patches),
                  continuity: try c.decodeIfPresent(Continuity.self, forKey: .continuity) ?? .G2,
                  trimU: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .trimU) ?? [0,1],
                  trimV: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .trimV) ?? [0,1],
                  rows: try c.decodeIfPresent(Int.self, forKey: .rows) ?? 1,
                  seamsU: try c.decodeIfPresent([Continuity].self, forKey: .seamsU),
                  seamsV: try c.decodeIfPresent([Continuity].self, forKey: .seamsV),
                  endDepths: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .endDepths),
                  wing: try c.decodeIfPresent(Wing.self, forKey:.wing))
        try validate()
    }

    public func validate() throws {
        guard (1...8).contains(rows), (1...8).contains(columns), columns*rows == patches.count,
              patches.allSatisfy({ $0.heights.count == 16 && $0.heights.allSatisfy { abs($0) <= 10000 } }) else {
            throw SketchError.invalid("Use 1–8 rows and columns with 16 heights per patch within ±10,000 mm.")
        }
        if let wing {
            guard (0.01...10).contains(wing.tipScale), abs(wing.sweepMM) <= 10000,
                  abs(wing.riseMM) <= 10000, abs(wing.twistDegrees) < 90 else {
                throw SketchError.invalid("Use a tip scale of 0.01–10, twist under 90° and sweep and rise within ±10,000 mm.")
            }
        }
        for patch in patches {
            if let offsets = patch.offsets {
                guard offsets.count == 16, offsets.allSatisfy({ abs($0.x) <= 10000 && abs($0.y) <= 10000 }) else {
                    throw SketchError.invalid("Each freeform patch needs 16 finite offset pairs within ±10,000 mm.")
                }
            }
        }
        guard seamsU == nil || seamsU?.count == columns-1, seamsV == nil || seamsV?.count == rows-1 else {
            throw SketchError.invalid("Use one continuity setting at each internal boundary along the chosen axis.")
        }
        guard [width,height,depth].allSatisfy({ (0.05...10000).contains($0) }),
              abs(simd_length(axisU)-1) < 1e-9, abs(simd_length(axisV)-1) < 1e-9,
              abs(simd_dot(axisU, axisV)) < 1e-9, origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else {
            throw SketchError.invalid("Use perpendicular unit axes, a finite origin and dimensions from 0.05 to 10,000 mm.")
        }
        for (bounds, span) in [(trimU, 1 / Double(columns)), (trimV, 1 / Double(rows))] {
            guard bounds.x >= -span/2, bounds.y <= 1 + span/2,
                  bounds.x < span-0.01, bounds.y > 1-span+0.01, bounds.y-bounds.x >= 0.01 else {
                throw SketchError.invalid("Keep part of every span. Extend at most half an end patch using the normalized U and V limits.")
            }
        }
        if let d = endDepths {
            let corners = [d.x, d.y, d.z, depth(atU:trimU.x, atV:trimV.x), depth(atU:trimU.y, atV:trimV.x),
                           depth(atU:trimU.x, atV:trimV.y), depth(atU:trimU.y, atV:trimV.y)]
            guard corners.allSatisfy({ (0.05...10000).contains($0) }) else {
                throw SketchError.invalid("Keep depths between 0.05 and 10,000 mm, including the extended corners.")
            }
        }
        guard controlHeights().joined().allSatisfy({ abs($0) <= 20000 }) else {
            throw SketchError.invalid("The continuity constraints drive a pole outside ±20,000 mm. Reduce the end tangent or curvature.")
        }
        if wing != nil || patches.contains(where: { $0.offsets != nil }) {
            try validateProjection()
        }
    }

    public func depth(atU u: Double, atV v: Double) -> Double {
        guard let d = endDepths else { return depth }
        return (1-v)*((1-u)*depth + u*d.x) + v*((1-u)*d.y + u*d.z)
    }

    public func seam(alongU: Bool, after index: Int) -> Continuity {
        let options = alongU ? seamsU : seamsV
        guard let options, options.indices.contains(index) else { return continuity }
        return options[index]
    }

    public mutating func setSeam(_ value: Continuity, alongU: Bool, after index: Int) {
        let count = (alongU ? columns : rows) - 1
        guard index >= 0 && index < count else { return }
        var values = (0..<count).map { seam(alongU:alongU, after:$0) }
        values[index] = value
        let overrides = values.allSatisfy { $0 == continuity } ? nil : values
        if alongU { seamsU = overrides } else { seamsV = overrides }
    }

    private func driven(_ span: Int, alongU: Bool) -> Int {
        guard span > 0 else { return 0 }
        switch seam(alongU:alongU,after:span-1) {
        case .G0: return 1
        case .G1: return 2
        case .G2: return 3
        }
    }

    public func isDriven(patch: Int, column: Int, row: Int) -> Bool {
        guard columns > 0, patches.indices.contains(patch) else { return true }
        if column < driven(patch % columns, alongU:true) || row < driven(patch / columns, alongU:false) { return true }
        return patches[patch].fill && (1...2).contains(column) && (1...2).contains(row)
    }

    /// Each boundary constraint spans the entire grid. At intersections the
    /// U and V extensions commute because they act on separate tensor axes.
    public func controlHeights() -> [[Double]] { resolve { $0.heights } }

    private func resolve(_ values: (Patch) -> [Double]) -> [[Double]] {
        guard columns > 0, patches.allSatisfy({ $0.heights.count == 16 }) else { return [] }
        var strips: [[Double]] = []
        for (k,patch) in patches.enumerated() {
            var z = values(patch)
            let uCount = driven(k % columns, alongU:true), vCount = driven(k / columns, alongU:false)
            func join(_ previous: [Double], stride: Int, run: Int, count: Int) {
                for i in 0..<4 {
                    let j = i*run
                    z[j] = previous[j+3*stride]
                    if count > 1 { z[j+stride] = 2*z[j] - previous[j+2*stride] }
                    if count > 2 { z[j+2*stride] = 4*z[j] - 4*previous[j+2*stride] + previous[j+stride] }
                }
            }
            if uCount > 0 { join(strips[k-1],stride:4,run:1,count:uCount) }
            if vCount > 0 { join(strips[k-columns],stride:1,run:4,count:vCount) }
            if patch.fill {
                // Coons blend in Bernstein form, excluding constrained poles.
                for i in 1...2 where i >= uCount {
                    let u = Double(i)/3
                    for j in 1...2 where j >= vCount {
                        let v = Double(j)/3
                        let bottom = z[4*i] - (1-u)*z[0] - u*z[12]
                        let top = z[4*i+3] - (1-u)*z[3] - u*z[15]
                        z[4*i+j] = (1-u)*z[j] + u*z[12+j] + (1-v)*bottom + v*top
                    }
                }
            }
            strips.append(z)
        }
        return strips
    }

    /// Split every span of one direction at its midpoint without moving the
    /// surface. Materialize Coons controls because new edges are interior cuts.
    public func subdividing(alongU: Bool) throws -> Self {
        try validate()
        let count = alongU ? columns : rows
        guard count <= 4 else { throw SketchError.invalid("Subdivision would exceed eight spans on this axis.") }
        let controls = controlHeights()
        let offset = resolvedOffsets()
        var result = self
        let half = [Self.restriction(0,0.5),Self.restriction(0.5,1)]
        let full = Self.restriction(0,1)
        result.patches = []
        for r in 0..<(alongU ? rows : rows*2) {
            for c in 0..<(alongU ? columns*2 : columns) {
                let index = alongU ? r*columns+c/2 : (r/2)*columns+c
                let basisU = alongU ? half[c%2] : full
                let basisV = alongU ? full : half[r%2]
                func split(_ z: [Double]) -> [Double] {
                    basisU.flatMap { u in basisV.map { v in simd_dot(Self.columns(z,v),u) } }
                }
                let xy = offset.map { values in
                    zip(split(values.x[index]),split(values.y[index])).map { SIMD2($0,$1) }
                }
                result.patches.append(Patch(heights:split(controls[index]), offsets:xy))
            }
        }
        let joins = (0..<(2*count-1)).map { $0%2 == 0 ? Continuity.G2 : seam(alongU:alongU,after:$0/2) }
        if alongU { result.seamsU = joins }
        else { result.rows *= 2; result.seamsV = joins }
        try result.validate()
        return result
    }

    /// Append a copy of the outer strip, or drop it. Keep internal join settings.
    public mutating func resize(alongU: Bool, adding: Bool) {
        let oldCount = alongU ? columns : rows
        let count = oldCount + (adding ? 1 : -1)
        guard (1...8).contains(count), columns > 0, rows > 0 else { return }
        let newColumns = alongU ? count : columns, newRows = alongU ? rows : count
        var grid: [Patch] = []
        for r in 0..<newRows {
            for c in 0..<newColumns {
                grid.append(patches[min(r,rows-1)*columns+min(c,columns-1)])
            }
        }
        let joins = (0..<(count-1)).map { seam(alongU:alongU,after:$0) }
        if alongU, seamsU != nil { seamsU = joins }
        if !alongU, seamsV != nil { seamsV = joins }
        patches = grid
        rows = newRows
    }

    static func weights(_ t: Double) -> SIMD4<Double> {
        let r = 1-t
        return [r*r*r, 3*r*r*t, 3*r*t*t, t*t*t]
    }

    /// Cubic blossom restricted to [a,b]. Negative/oversize bounds are
    /// polynomial extensions, not extrapolated straight edges.
    static func restriction(_ a: Double, _ b: Double) -> [SIMD4<Double>] {
        func blend(_ x: Double, _ y: Double) -> SIMD4<Double> {
            let s = 1-x, t = 1-y
            return [s*s*t, s*s*y + 2*x*s*t, x*x*t + 2*x*s*y, x*x*y]
        }
        return [weights(a), blend(a,b), blend(b,a), weights(b)]
    }

    var normal: SIMD3<Double> { simd_cross(axisU,axisV) }

    func bounds(_ span: Int, alongU: Bool = true) -> SIMD2<Double> {
        let count = alongU ? columns : rows, trim = alongU ? trimU : trimV
        return [span == 0 ? trim.x*Double(count) : 0, span == count-1 ? 1+(trim.y-1)*Double(count) : 1]
    }

    private typealias Point = SIMD3<Double>
    private func resolvedOffsets() -> (x:[[Double]],y:[[Double]])? {
        guard patches.contains(where:{ $0.offsets != nil }) else { return nil }
        let zero = Array(repeating:0.0,count:16)
        func axis(_ index:Int) -> [[Double]] {
            resolve { patch in
                guard let xy = patch.offsets, xy.count == 16 else { return zero }
                return xy.map { $0[index] }
            }
        }
        return (axis(0),axis(1))
    }

    /// Coefficients of the exact (quadratic × linear) wing deformation in the
    /// cubic Bernstein basis. Sampling the wing at the pole abscissas would
    /// alter both the center section and the shape after splitting a span.
    public func localPoles() -> [[SIMD3<Double>]] {
        let offsets = resolvedOffsets()
        let angle = (wing?.twistDegrees ?? 0) * .pi / 180
        let scale = wing?.tipScale ?? 1
        let delta = Point(0,scale*cos(angle)-1,scale*sin(angle))
        let tip = Point(0,wing?.sweepMM ?? 0,wing?.riseMM ?? 0)
        return controlHeights().enumerated().map { k, heights in
            let a = Double(k%columns)/Double(columns), b = 1/Double(columns)
            let c = 2*a-1, d = 2*b
            return (0..<16).map { index in
                let i = Double(index/4)
                let u = a + b*i/3
                let v = (Double(k/columns)+Double(index%4)/3)/Double(rows)
                let blend = wing?.symmetric == true ? c*c + (2*c*d*i)/3 + d*d*i*(i-1)/6 : u
                let x = width*u + (offsets?.x[k][index] ?? 0)
                let y = height*v + (offsets?.y[k][index] ?? 0)
                let shift = tip + delta*((v-0.5)*height)
                return Point(x,y,heights[index]) + blend*shift
            }
        }
    }

    /// Update an independent pole in local XYZ. Derived seam and Coons
    /// controls must be edited at their sources.
    public mutating func movePole(patch k:Int, column:Int, row:Int, by delta:SIMD3<Double>) throws {
        guard patches.indices.contains(k), (0..<4).contains(column), (0..<4).contains(row),
              !isDriven(patch:k,column:column,row:row) else {
            throw SketchError.invalid("Select an independent pole. Filled or joined poles follow their source controls.")
        }
        try validate()
        var candidate = self
        let i = 4*column+row
        candidate.patches[k].heights[i] += delta.z
        if delta.x != 0 || delta.y != 0 {
            var xy = patches[k].offsets ?? Array(repeating:.zero,count:16)
            xy[i] += SIMD2(delta.x,delta.y)
            candidate.patches[k].offsets = xy
        }
        try candidate.validate()
        self = candidate
    }

    /// Shared boundary vertices are evaluated once for the editor wireframe.
    public func lattice(intervalsU: Int = 10, intervalsV: Int = 8) throws -> [[SIMD3<Double>]] {
        try validate()
        guard (1...32).contains(intervalsU), (1...32).contains(intervalsV) else {
            throw SketchError.invalid("Choose 1–32 intervals per direction.")
        }
        let controls = localPoles().map(Net.init)
        func basis(count:Int, steps:Int, alongU:Bool) -> [(Int,SIMD4<Double>)] {
            (0...count*steps).map { index in
                let span = min(count-1,index/steps), range = bounds(span,alongU:alongU)
                let t = Double(index-span*steps)/Double(steps)
                return (span,Self.weights(range.x + t*(range.y-range.x)))
            }
        }
        let u = basis(count:columns,steps:intervalsU,alongU:true)
        return basis(count:rows,steps:intervalsV,alongU:false).map { r,v in
            u.map { c,u in controls[r*columns+c].value(u,v) }
        }
    }

    private func restricted(_ poles:[Point], _ col:Int, _ row:Int) -> [Point] {
        let u = bounds(col), v = bounds(row,alongU:false)
        let uBasis = Self.restriction(u.x,u.y), vBasis = Self.restriction(v.x,v.y)
        if u == [0,1] && v == [0,1] { return poles }
        let net = Net(poles)
        return uBasis.flatMap { a in vBasis.map { b in net.value(a,b) } }
    }

    /// Every projected U/V derivative is a positive combination of control
    /// differences. Bound the two slope cones over the entire trimmed grid.
    /// Positive component advances and a positive determinant for every pair
    /// also apply to integrals between any two points, ruling out foldovers.
    private func validateProjection() throws {
        var uLo = 0.0, uHi = 0.0, vLo = 0.0, vHi = 0.0
        for (k,poles) in localPoles().enumerated() {
            let p = restricted(poles,k%columns,k/columns)
            for i in p.indices {
                if i < 12 {
                    let d = p[i+4]-p[i]
                    guard d.x > 1e-7 else { throw SketchError.invalid("Keep U controls ordered in patch \(k+1).") }
                    uLo = min(uLo,d.y/d.x); uHi = max(uHi,d.y/d.x)
                }
                if i%4 < 3 {
                    let d = p[i+1]-p[i]
                    guard d.y > 1e-7 else { throw SketchError.invalid("Keep V controls ordered in patch \(k+1).") }
                    vLo = min(vLo,d.x/d.y); vHi = max(vHi,d.x/d.y)
                }
            }
        }
        guard max(uLo*vLo,uHi*vHi) < 1-1e-7 else {
            throw SketchError.invalid("The projected control grid risks folding. Reduce lateral offsets, sweep or extension.")
        }
    }

    func nets() -> (front:[MCGPoint], rear:[MCGPoint]) {
        var front = [MCGPoint](), rear = [MCGPoint]()
        for (k,poles) in localPoles().enumerated() {
            let col = k % columns, row = k / columns
            let u = bounds(col), v = bounds(row,alongU:false)
            let local = restricted(poles,col,row)
            for i in 0..<4 {
                let x = (Double(col)+u.x+(u.y-u.x)*Double(i)/3) / Double(columns)
                for j in 0..<4 {
                    let y = (Double(row)+v.x+(v.y-v.x)*Double(j)/3) / Double(rows)
                    let a = local[4*i+j]
                    let p = origin + a.x*axisU + a.y*axisV + a.z*normal
                    let q = p - depth(atU:x, atV:y)*normal
                    front.append(MCGPoint(x:p.x,y:p.y,z:p.z))
                    rear.append(MCGPoint(x:q.x,y:q.y,z:q.z))
                }
            }
        }
        return (front,rear)
    }

    /// Scalar coordinate planes let us use SIMD Bernstein contractions.
    private struct Net {
        let x,y,z: [Double]
        init(_ pts: [Point]) {
            x = pts.map(\.x); y = pts.map(\.y); z = pts.map(\.z)
        }
        func value(_ u: SIMD4<Double>, _ v: SIMD4<Double>) -> Point {
            Point(simd_dot(columns(x,v),u),simd_dot(columns(y,v),u),simd_dot(columns(z,v),u))
        }
    }

    static func columns(_ z: [Double], _ weights: SIMD4<Double>) -> SIMD4<Double> {
        var result = SIMD4<Double>.zero
        for i in 0..<4 {
            result[i] = simd_dot(SIMD4<Double>(z[(i*4)..<(i*4+4)]),weights)
        }
        return result
    }
}

extension GeometryService {
    public func surfaceDesign(_ p: SurfaceDesign, id: CADID) async throws -> Solid {
        try p.validate()
        return try await runSolid { result in
            let nets = p.nets()
            return nets.front.withUnsafeBufferPointer { front in
                nets.rear.withUnsafeBufferPointer { rear in
                    id.description.withCString { seed in
                        mcg_surface_design(front.baseAddress, rear.baseAddress, front.count, p.columns, seed, result)
                    }
                }
            }
        }
    }
}

extension SurfaceDesign {
    /// Exact derivatives along a constant-U or constant-V section, including both one-sided
    /// values at every join. Curvature is signed relative to the frame normal.
    public struct Station: Encodable, Sendable {
        public let alongMM, liftMM, slope, curvaturePerMM: Double
        public let localMM: SIMD3<Double>
    }
    public struct Seam: Encodable, Sendable {
        public let afterPatch: Int
        public let gapMM, turnDegrees, normalTurnDegrees, curvatureJumpPerMM: Double
        public let continuity: Continuity
    }
    public struct Section: Encodable, Sendable {
        public let atV, atU: Double?
        public let spans: [[Station]]
        public let seams: [Seam]
    }

    public struct Probe: Encodable, Sendable {
        public let atU, atV: Double
        public let positionMM, normal: SIMD3<Double>
        public let depthMM, minimumCurvaturePerMM, maximumCurvaturePerMM, gaussianPerMM2: Double
    }

    /// Exact first and second Bernstein derivatives in physical coordinates.
    private static func gradients(_ t: Double, length: Double) -> (first: SIMD4<Double>, second: SIMD4<Double>) {
        let r = 1-t
        let first: SIMD4<Double> = [-r*r, r*r-2*t*r, 2*t*r-t*t, t*t]
        let second: SIMD4<Double> = [r, t-2*r, r-2*t, t]
        return (first * (3/length), second * (6/(length*length)))
    }

    // Use the high side of internal seams and the original end patch for extensions.
    private func locate(_ value: Double, count: Int) -> (index: Int, local: Double) {
        let scaled = value * Double(count)
        let index = min(count-1, max(0,Int(scaled)))
        return (index, scaled-Double(index))
    }

    public func probe(atU u: Double, atV v: Double) throws -> Probe {
        try validate()
        guard (trimU.x...trimU.y).contains(u), (trimV.x...trimV.y).contains(v) else {
            throw SketchError.invalid("Choose a probe inside the trimmed panel.")
        }
        let x = locate(u,count:columns), y = locate(v,count:rows)
        let net = Net(localPoles()[y.index*columns+x.index])
        return probe(u,v,x,y,net)
    }

    private struct Sample {
        let position, u, v, uu, uv, vv: Point
        var normal: Point { simd_normalize(simd_cross(u,v)) }
    }

    private func sample(_ x:Double, _ y:Double, _ net:Net) -> Sample {
        let du = Self.gradients(x,length:width/Double(columns))
        let dv = Self.gradients(y,length:height/Double(rows))
        let wu = Self.weights(x), wv = Self.weights(y)
        return Sample(position:net.value(wu,wv),u:net.value(du.first,wv),v:net.value(wu,dv.first),
                      uu:net.value(du.second,wv),uv:net.value(du.first,dv.first),vv:net.value(wu,dv.second))
    }

    private func probe(_ u: Double, _ v: Double, _ x: (index:Int,local:Double),
                       _ y: (index:Int,local:Double), _ net: Net) -> Probe {
        let p = sample(x.local,y.local,net), n = p.normal
        // Both fundamental forms for a general parametric surface. No
        // assumption that the tangent vectors are orthogonal or unit.
        let E = simd_dot(p.u,p.u), F = simd_dot(p.u,p.v), G = simd_dot(p.v,p.v)
        let e = simd_dot(p.uu,n), f = simd_dot(p.uv,n), g = simd_dot(p.vv,n)
        let det = simd_length_squared(simd_cross(p.u,p.v))
        let mean = (E*g - 2*F*f + G*e)/(2*det)
        let gaussian = (e*g-f*f)/det
        let spread = sqrt(max(0,mean*mean-gaussian))
        let frame = simd_double3x3(columns:(axisU,axisV,normal))
        return Probe(atU:u,atV:v,positionMM:origin+frame*p.position,normal:frame*n,
                     depthMM:depth(atU:u,atV:v),minimumCurvaturePerMM:mean-spread,
                     maximumCurvaturePerMM:mean+spread,gaussianPerMM2:gaussian)
    }

    public func section(atV v: Double, steps: Int = 32) throws -> Section {
        try section(v,alongU:true,steps:steps)
    }
    public func section(atU u: Double, steps: Int = 32) throws -> Section {
        try section(u,alongU:false,steps:steps)
    }

    private func section(_ value: Double, alongU: Bool, steps: Int) throws -> Section {
        try validate()
        let trim = alongU ? trimV : trimU
        guard (trim.x...trim.y).contains(value), (4...128).contains(steps) else {
            throw SketchError.invalid("Choose a section inside the trimmed panel and 4–128 intervals per span.")
        }
        let n = alongU ? columns : rows
        let transverse = alongU ? rows : columns
        let fixed = locate(value,count:transverse)
        let controls = localPoles()
        var spans = [[Station]](), seams = [Seam]()
        var prior: Sample?
        func angle(_ a:Point, _ b:Point) -> Double {
            atan2(simd_length(simd_cross(a,b)),simd_dot(a,b))*180 / .pi
        }
        func tangent(_ p:Sample) -> Point { alongU ? p.u : p.v }
        let axis = alongU ? 0 : 1
        for k in 0..<n {
            let net = Net(controls[alongU ? fixed.index*columns+k : k*columns+fixed.index])
            let u = bounds(k,alongU:alongU)
            var stations = [Station]()
            for i in 0...steps {
                let t = i == steps ? u.y : u.x+(u.y-u.x)*Double(i)/Double(steps)
                let p = alongU ? sample(t,fixed.local,net) : sample(fixed.local,t,net)
                let d = tangent(p), dd = alongU ? p.uu : p.vv
                let sign = d[axis]*dd.z - d.z*dd[axis] < 0 ? -1.0 : 1.0
                let bend = sign*simd_length(simd_cross(d,dd))/pow(simd_length(d),3)
                let station = Station(alongMM:p.position[axis],liftMM:p.position.z,
                                      slope:d.z/d[axis],curvaturePerMM:bend,localMM:p.position)
                if i == 0, let prior, let before = spans.last?.last {
                    seams.append(Seam(afterPatch:k,gapMM:simd_distance(prior.position,p.position),
                                      turnDegrees:angle(tangent(prior),d),normalTurnDegrees:angle(prior.normal,p.normal),
                                      curvatureJumpPerMM:abs(before.curvaturePerMM-station.curvaturePerMM),
                                      continuity:seam(alongU:alongU,after:k-1)))
                }
                stations.append(station)
                if i == steps { prior = p }
            }
            spans.append(stations)
        }
        return Section(atV:alongU ? value : nil, atU:alongU ? nil : value, spans:spans, seams:seams)
    }
}

extension SurfaceDesign {
    public enum Border: String, Codable, CaseIterable, Sendable { case free, position, tangent }

    /// Add a separable, C² displacement. Its clamped cubic basis lives on the
    /// visible interval, so edge locks hold even after trimming or extending.
    public func sculpted(atU u: Double, atV v: Double, liftMM: Double, spreadMM: SIMD2<Double>,
                         border: Border = .position, mirrorU: Bool = false, mirrorV: Bool = false) throws -> Self {
        let start = try probe(atU:u, atV:v)
        guard abs(liftMM) <= 10000, liftMM != 0, (0.01...10000).contains(spreadMM.x),
              (0.01...10000).contains(spreadMM.y) else {
            throw SketchError.invalid("Use a nonzero lift within ±10,000 mm and two spreads from 0.01 to 10,000 mm.")
        }
        let a = try brush(axisU:true, center:u, sigma:spreadMM.x/width, border:border, mirror:mirrorU)
        let b = try brush(axisU:false, center:v, sigma:spreadMM.y/height, border:border, mirror:mirrorV)
        var result = self
        let offsets = resolvedOffsets()
        // Materialize fills just as subdivision does. Preserve the join settings.
        result.patches = controlHeights().enumerated().map { k, net in
            var values = net
            for i in 0..<16 {
                values[i] += liftMM * a[k % columns][i/4] * b[k / columns][i%4]
            }
            let xy = offsets.map { grid in zip(grid.x[k],grid.y[k]).map { SIMD2($0,$1) } }
            return Patch(heights:values,offsets:xy)
        }
        let end = try result.probe(atU:u,atV:v)
        guard simd_distance(end.positionMM, start.positionMM + liftMM*normal) < 1e-5 else {
            throw SketchError.invalid("The lift is unstable on this grid. Reduce it or move farther from a locked edge.")
        }
        return result
    }

    private func brush(axisU: Bool, center: Double, sigma: Double, border: Border,
                       mirror: Bool) throws -> [SIMD4<Double>] {
        let trim = axisU ? trimU : trimV, count = axisU ? columns : rows
        if mirror && count > 1 && abs(trim.x+trim.y-1) > 1e-12 {
            throw SketchError.invalid("Use symmetric trim limits on the mirrored axis.")
        }
        let edge = border == .free ? 0 : (border == .position ? 1 : 2)
        let n = count+3
        guard n > 2*edge else {
            throw SketchError.invalid("Split both axes into at least two spans to lock border tangents.")
        }
        var knots = Array(repeating:trim.x,count:4)
        for i in 1..<count { knots.append(Double(i)/Double(count)) }
        knots += Array(repeating:trim.y,count:4)
        // Gaussian weights on Greville abscissae. Subtract the smallest
        // exponent so a narrow brush still picks out the closest control.
        var exponents = [Double]()
        for i in edge..<(n-edge) {
            let t = (knots[i+1]+knots[i+2]+knots[i+3])/3
            let d = (t-center)/sigma
            exponents.append(0.5*d*d)
        }
        let nearest = exponents.min() ?? 0
        var coefficients = Array(repeating:0.0,count:n)
        for (i,e) in exponents.enumerated() {
            coefficients[i+edge] += exp(nearest-e)
            if mirror { coefficients[n-i-edge-1] += exp(nearest-e) }
        }
        // De Boor on a specified span. Evaluate its polynomial continuation
        // back to the untrimmed ends to obtain the model's Bernstein controls.
        func value(_ t: Double, span: Int) -> Double {
            var d = SIMD4<Double>(coefficients[span...span+3])
            for r in 1...3 {
                for j in stride(from:3,through:r,by:-1) {
                    let i = span+j
                    let alpha = (t-knots[i])/(knots[i+4-r]-knots[i])
                    d[j] = (1-alpha)*d[j-1] + alpha*d[j]
                }
            }
            return d[3]
        }
        let norm = value(center,span:locate(center,count:count).index)
        guard norm >= 1e-5 else {
            throw SketchError.invalid("Move the brush away from the locked border or release the border lock.")
        }
        return (0..<count).map { k in
            func sample(_ x: Double) -> Double { value((Double(k)+x)/Double(count),span:k)/norm }
            let a = sample(0), b = sample(1)
            let left = 27*sample(1/3)-8*a-b, right = 27*sample(2/3)-a-8*b
            return [a,(2*left-right)/18,(2*right-left)/18,b]
        }
    }

    public enum Field: String, Codable, CaseIterable, Sendable { case bend, gaussian, slope, lift }
    public struct Peak: Encodable, Sendable {
        public let value, atU, atV: Double
        public let patch: Int
    }
    public struct JoinScan: Encodable, Sendable {
        public let axis: String
        public let afterSpan: Int
        public let continuity: Continuity
        public fileprivate(set) var normalTurnDegrees, principalJumpPerMM: Peak
    }
    public struct Analysis: Encodable, Sendable {
        public let field: Field
        public let intervals: Int
        public let minimum, maximum, maximumBendPerMM, maximumSlopeDegrees: Peak
        public let joins: [JoinScan]
        /// One (intervals + 1)² grid per patch, U varying fastest.
        public let values: [[Double]]
    }

    /// Sample both sides of every seam, including four limits at crossings.
    /// Extrema are sampled, derivatives at each point are analytic.
    public func analysis(field: Field, intervals: Int = 8) throws -> Analysis {
        try validate()
        guard (2...24).contains(intervals) else {
            throw SketchError.invalid("Use 2–24 analysis intervals per patch direction.")
        }
        var low = Peak(value:.infinity,atU:0,atV:0,patch:1)
        var high = Peak(value:-.infinity,atU:0,atV:0,patch:1)
        var sharpest = high, steepest = high
        var joins = [JoinScan]()
        for axis in [true,false] {
            for i in 1..<(axis ? columns : rows) {
                joins.append(JoinScan(axis:axis ? "U" : "V",afterSpan:i,continuity:seam(alongU:axis,after:i-1),
                                      normalTurnDegrees:high,principalJumpPerMM:high))
            }
        }
        var grids = [[Double]]()
        var top = Array(repeating:[Probe](),count:columns)
        var right = [Probe]()
        for (k,poles) in localPoles().enumerated() {
            let z = Net(poles)
            let c = k%columns, r = k/columns
            let a = bounds(c), b = bounds(r,alongU:false)
            var grid = [Double](), nextRight = [Probe](), nextTop = [Probe]()
            for j in 0...intervals {
                let y = j == intervals ? b.y : b.x+(b.y-b.x)*Double(j)/Double(intervals)
                for i in 0...intervals {
                    let x = i == intervals ? a.y : a.x+(a.y-a.x)*Double(i)/Double(intervals)
                    let u = (Double(c)+x)/Double(columns), v = (Double(r)+y)/Double(rows)
                    let p = probe(u,v,(c,x),(r,y),z)
                    func peak(_ value: Double) -> Peak { Peak(value:value,atU:u,atV:v,patch:k+1) }
                    let bend = max(abs(p.minimumCurvaturePerMM),abs(p.maximumCurvaturePerMM))
                    let slope = atan2(simd_length(simd_cross(p.normal,normal)),simd_dot(p.normal,normal))*180 / .pi
                    let value: Double
                    switch field {
                    case .bend: value = bend
                    case .gaussian: value = p.gaussianPerMM2
                    case .slope: value = slope
                    case .lift: value = simd_dot(p.positionMM-origin,normal)
                    }
                    if value < low.value { low = peak(value) }
                    if value > high.value { high = peak(value) }
                    if bend > sharpest.value { sharpest = peak(bend) }
                    if slope > steepest.value { steepest = peak(slope) }
                    grid.append(value)
                    func compare(_ q: Probe, _ index: Int) {
                        let angle = atan2(simd_length(simd_cross(q.normal,p.normal)),simd_dot(q.normal,p.normal))*180 / .pi
                        let jump = max(abs(q.minimumCurvaturePerMM-p.minimumCurvaturePerMM),
                                       abs(q.maximumCurvaturePerMM-p.maximumCurvaturePerMM))
                        if angle > joins[index].normalTurnDegrees.value { joins[index].normalTurnDegrees = peak(angle) }
                        if jump > joins[index].principalJumpPerMM.value { joins[index].principalJumpPerMM = peak(jump) }
                    }
                    if i == 0 && c > 0 { compare(right[j],c-1) }
                    if j == 0 && r > 0 { compare(top[c][i],columns-1+r-1) }
                    if i == intervals { nextRight.append(p) }
                    if j == intervals { nextTop.append(p) }
                }
            }
            right = nextRight
            top[c] = nextTop
            grids.append(grid)
        }
        return Analysis(field:field,intervals:intervals,minimum:low,maximum:high,
                        maximumBendPerMM:sharpest,maximumSlopeDegrees:steepest,joins:joins,values:grids)
    }
}
