import Foundation
import simd
import MacCadGeometry
import MacCadSketch

/// A grid of bicubic Bézier faces. XY is an affine parameterization, so
/// extending a span cannot fold the patch or create a self-intersection.
public struct SurfaceDesign: Equatable, Codable, Sendable {
    public enum Continuity: String, Codable, CaseIterable, Sendable { case G0, G1, G2 }

    public struct Patch: Equatable, Codable, Sendable {
        /// U columns of four V ordinates in the working frame, millimeters.
        public var heights: [Double]
        public var fill: Bool
        public init(heights: [Double], fill: Bool = false) {
            self.heights = heights
            self.fill = fill
        }

        private enum CodingKeys: CodingKey { case heights, fill }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            heights = try c.decode([Double].self, forKey: .heights)
            fill = try c.decodeIfPresent(Bool.self, forKey: .fill) ?? false
        }
    }

    public var origin, axisU, axisV: SIMD3<Double>
    public var width, height, depth: Double
    public var patches: [Patch]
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
                endDepths: SIMD3<Double>? = nil) {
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

    private enum CodingKeys: CodingKey { case origin, axisU, axisV, width, height, depth, patches, continuity, trimU, trimV, rows, seamsU, seamsV, endDepths }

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
                  endDepths: try c.decodeIfPresent(SIMD3<Double>.self, forKey: .endDepths))
        try validate()
    }

    public func validate() throws {
        guard (1...8).contains(rows), (1...8).contains(columns), columns*rows == patches.count,
              patches.allSatisfy({ $0.heights.count == 16 && $0.heights.allSatisfy { abs($0) <= 10000 } }) else {
            throw SketchError.invalid("Use 1–8 rows and columns with 16 heights per patch within ±10,000 mm.")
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
    public func controlHeights() -> [[Double]] {
        guard columns > 0, patches.allSatisfy({ $0.heights.count == 16 }) else { return [] }
        var strips: [[Double]] = []
        for (k,patch) in patches.enumerated() {
            var z = patch.heights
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
        var result = self
        let half = [Self.restriction(0,0.5),Self.restriction(0.5,1)]
        let full = Self.restriction(0,1)
        result.patches = []
        for r in 0..<(alongU ? rows : rows*2) {
            for c in 0..<(alongU ? columns*2 : columns) {
                let z = controls[alongU ? r*columns+c/2 : (r/2)*columns+c]
                let basisU = alongU ? half[c%2] : full
                let basisV = alongU ? full : half[r%2]
                var points = [Double]()
                for u in basisU {
                    for v in basisV { points.append(simd_dot(Self.columns(z,v),u)) }
                }
                result.patches.append(Patch(heights:points))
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

    func nets() -> (front:[MCGPoint], rear:[MCGPoint]) {
        var front = [MCGPoint](), rear = [MCGPoint]()
        for (k,z) in controlHeights().enumerated() {
            let col = k % columns, row = k / columns
            let u = bounds(col), v = bounds(row,alongU:false)
            let uBasis = Self.restriction(u.x,u.y), vBasis = Self.restriction(v.x,v.y)
            for i in 0..<4 {
                let x = (Double(col)+u.x+(u.y-u.x)*Double(i)/3) / Double(columns)
                for j in 0..<4 {
                    let y = (Double(row)+v.x+(v.y-v.x)*Double(j)/3) / Double(rows)
                    let elevation = simd_dot(Self.columns(z, vBasis[j]),uBasis[i])
                    let p = origin + (x*width)*axisU + (y*height)*axisV + elevation*normal
                    // Degree elevation of a bilinear depth field is exact at the pole fractions.
                    let q = p - depth(atU:x, atV:y)*normal
                    front.append(MCGPoint(x:p.x,y:p.y,z:p.z))
                    rear.append(MCGPoint(x:q.x,y:q.y,z:q.z))
                }
            }
        }
        return (front,rear)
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
        return probe(u, v, x, y, controlHeights()[y.index*columns+x.index])
    }

    private func probe(_ u: Double, _ v: Double, _ x: (index:Int,local:Double),
                       _ y: (index:Int,local:Double), _ z: [Double]) -> Probe {
        let du = Self.gradients(x.local,length:width/Double(columns))
        let dv = Self.gradients(y.local,length:height/Double(rows))
        let wu = Self.weights(x.local), wv = Self.weights(y.local)
        let heights = Self.columns(z,wv), slopes = Self.columns(z,dv.first)
        let lift = simd_dot(heights,wu), a = simd_dot(heights,du.first), b = simd_dot(slopes,wu)
        let xx = simd_dot(heights,du.second), xy = simd_dot(slopes,du.first)
        let yy = simd_dot(Self.columns(z,dv.second),wu)
        // Mean and Gaussian curvatures of z = f(x,y) with the upward frame normal.
        let g = 1+a*a+b*b
        let mean = ((1+b*b)*xx - 2*a*b*xy + (1+a*a)*yy)/(2*g*sqrt(g))
        let gaussian = (xx*yy-xy*xy)/(g*g)
        let spread = sqrt(max(0,mean*mean-gaussian))
        let position = origin + (u*width)*axisU + (v*height)*axisV + lift*normal
        return Probe(atU:u,atV:v,positionMM:position,normal:simd_normalize(normal-a*axisU-b*axisV),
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
        let length = (alongU ? width : height)/Double(n)
        let transverse = alongU ? rows : columns
        let fixed = locate(value,count:transverse)
        let fixedLength = (alongU ? height : width)/Double(transverse)
        let fixedDerivative = Self.gradients(fixed.local,length:fixedLength).first
        let controls = controlHeights()
        var spans = [[Station]](), seams = [Seam]()
        var priorNormal: SIMD3<Double>?
        for k in 0..<n {
            let net = controls[alongU ? fixed.index*columns+k : k*columns+fixed.index]
            // Transpose each net for V cuts so both cuts share one evaluation.
            let z = alongU ? net : (0..<16).map { net[($0%4)*4+$0/4] }
            let h = Self.columns(z,Self.weights(fixed.local))
            let crossSlope = Self.columns(z,fixedDerivative)
            func unitNormal(_ t: Double, slope: Double) -> SIMD3<Double> {
                simd_normalize(SIMD3(-slope, -simd_dot(crossSlope,Self.weights(t)),1))
            }
            let u = bounds(k,alongU:alongU)
            var stations = [Station]()
            for i in 0...steps {
                let t = i == steps ? u.y : u.x+(u.y-u.x)*Double(i)/Double(steps)
                let d = Self.gradients(t,length:length)
                let slope = simd_dot(h,d.first), second = simd_dot(h,d.second)
                stations.append(Station(alongMM:(Double(k)+t)*length, liftMM:simd_dot(h,Self.weights(t)),
                                        slope:slope, curvaturePerMM:second/pow(1+slope*slope,1.5)))
            }
            if let before = spans.last?.last, let after = stations.first, let lhs = priorNormal {
                let rhs = unitNormal(u.x,slope:after.slope)
                let normalTurn = atan2(simd_length(simd_cross(lhs,rhs)),simd_dot(lhs,rhs))
                seams.append(Seam(afterPatch:k, gapMM:abs(before.liftMM-after.liftMM),
                                  turnDegrees:abs(atan(before.slope)-atan(after.slope))*180 / .pi,
                                  normalTurnDegrees:normalTurn*180 / .pi,
                                  curvatureJumpPerMM:abs(before.curvaturePerMM-after.curvaturePerMM),
                                  continuity:seam(alongU:alongU,after:k-1)))
            }
            priorNormal = unitNormal(u.y,slope:stations[steps].slope)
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
        // Materialize fills just as subdivision does. Preserve the join settings.
        result.patches = controlHeights().enumerated().map { k, net in
            var values = net
            for i in 0..<16 {
                values[i] += liftMM * a[k % columns][i/4] * b[k / columns][i%4]
            }
            return Patch(heights:values)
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
        for (k,z) in controlHeights().enumerated() {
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
