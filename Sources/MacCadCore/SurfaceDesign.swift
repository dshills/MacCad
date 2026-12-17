import Foundation
import simd
import MacCadGeometry
import MacCadSketch

/// A strip of bicubic Bézier faces. XY is an affine parameterization, so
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
    public var continuity: Continuity
    public var trimU, trimV: SIMD2<Double>

    public init(origin: SIMD3<Double> = .zero, axisU: SIMD3<Double> = [1,0,0], axisV: SIMD3<Double> = [0,1,0],
                width: Double = 120, height: Double = 80, depth: Double = 4, patches: [Patch],
                continuity: Continuity = .G2, trimU: SIMD2<Double> = [0,1], trimV: SIMD2<Double> = [0,1]) {
        self.origin = origin
        self.axisU = axisU
        self.axisV = axisV
        self.width = width
        self.height = height
        self.depth = depth
        self.patches = patches
        self.continuity = continuity
        self.trimU = trimU
        self.trimV = trimV
    }

    private enum CodingKeys: CodingKey { case origin, axisU, axisV, width, height, depth, patches, continuity, trimU, trimV }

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
                  trimV: try c.decodeIfPresent(SIMD2<Double>.self, forKey: .trimV) ?? [0,1])
        try validate()
    }

    public func validate() throws {
        guard (1...8).contains(patches.count), patches.allSatisfy({ $0.heights.count == 16 && $0.heights.allSatisfy { abs($0) <= 10000 } }) else {
            throw SketchError.invalid("Use 1–8 surface patches with 16 heights each within ±10,000 mm.")
        }
        guard [width,height,depth].allSatisfy({ (0.05...10000).contains($0) }),
              abs(simd_length(axisU)-1) < 1e-9, abs(simd_length(axisV)-1) < 1e-9,
              abs(simd_dot(axisU, axisV)) < 1e-9, origin.x.isFinite, origin.y.isFinite, origin.z.isFinite else {
            throw SketchError.invalid("Use perpendicular unit axes, a finite origin and dimensions from 0.05 to 10,000 mm.")
        }
        for (bounds, span) in [(trimU, 1 / Double(patches.count)), (trimV, 1.0)] {
            guard bounds.x >= -span/2, bounds.y <= 1 + span/2,
                  bounds.x < span-0.01, bounds.y > 1-span+0.01, bounds.y-bounds.x >= 0.01 else {
                throw SketchError.invalid("Keep part of every span. Extend at most half an end patch using the normalized U and V limits.")
            }
        }
        guard controlHeights().joined().allSatisfy({ abs($0) <= 20000 }) else {
            throw SketchError.invalid("The continuity constraints drive a pole outside ±20,000 mm. Reduce the end tangent or curvature.")
        }
    }

    public func isDriven(patch: Int, column: Int, row: Int) -> Bool {
        if patch > 0 && column <= (continuity == .G2 ? 2 : continuity == .G1 ? 1 : 0) { return true }
        return patches[patch].fill && (1...2).contains(column) && (1...2).contains(row)
    }

    /// Resolve the shared rows in the untrimmed basis. Equal span lengths let
    /// us enforce the stronger parametric C1/C2 conditions for G1/G2.
    public func controlHeights() -> [[Double]] {
        guard patches.allSatisfy({ $0.heights.count == 16 }) else { return [] }
        var strips: [[Double]] = []
        for patch in patches {
            var z = patch.heights
            if let left = strips.last {
                for j in 0..<4 {
                    z[j] = left[12+j]
                    if continuity != .G0 { z[4+j] = 2 * z[j] - left[8+j] }
                    if continuity == .G2 { z[8+j] = 4 * z[j] - 4 * left[8+j] + left[4+j] }
                }
            }
            if patch.fill {
                // Coons blend in Bernstein form, excluding constrained poles.
                for i in 1...2 where strips.isEmpty || continuity == .G0 || (continuity == .G1 && i == 2) {
                    let u = Double(i)/3
                    for j in 1...2 {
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

    func bounds(_ patch: Int) -> SIMD2<Double> {
        let count = Double(patches.count)
        return [patch == 0 ? trimU.x*count : 0, patch == patches.count-1 ? 1+(trimU.y-1)*count : 1]
    }

    func net() -> [MCGPoint] {
        let vBasis = Self.restriction(trimV.x,trimV.y)
        var points = [MCGPoint]()
        for (k,z) in controlHeights().enumerated() {
            let u = bounds(k), uBasis = Self.restriction(u.x,u.y)
            for i in 0..<4 {
                let x = width * (Double(k)+u.x+(u.y-u.x)*Double(i)/3) / Double(patches.count)
                for j in 0..<4 {
                    let y = height * (trimV.x+(trimV.y-trimV.x)*Double(j)/3)
                    let elevation = simd_dot(Self.columns(z, vBasis[j]),uBasis[i])
                    let p = origin + x*axisU + y*axisV + elevation*normal
                    points.append(MCGPoint(x:p.x,y:p.y,z:p.z))
                }
            }
        }
        return points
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
        let back = -p.depth * p.normal
        return try await runSolid { result in
            p.net().withUnsafeBufferPointer { poles in
                id.description.withCString { seed in
                    mcg_surface_design(poles.baseAddress, poles.count, MCGPoint(x:back.x,y:back.y,z:back.z), seed, result)
                }
            }
        }
    }
}

extension SurfaceDesign {
    /// Exact derivatives along a constant-V section, including both one-sided
    /// values at every join. Curvature is signed relative to the frame normal.
    public struct Station: Encodable, Sendable {
        public let alongMM, liftMM, slope, curvaturePerMM: Double
    }
    public struct Seam: Encodable, Sendable {
        public let afterPatch: Int
        public let gapMM, turnDegrees, curvatureJumpPerMM: Double
    }
    public struct Section: Encodable, Sendable {
        public let atV: Double
        public let spans: [[Station]]
        public let seams: [Seam]
    }

    public func section(atV v: Double, steps: Int = 32) throws -> Section {
        try validate()
        guard (trimV.x...trimV.y).contains(v), (4...128).contains(steps) else {
            throw SketchError.invalid("Choose a V station inside the trimmed panel and 4–128 intervals per span.")
        }
        let length = width/Double(patches.count)
        var spans = [[Station]](), seams = [Seam]()
        for (k,z) in controlHeights().enumerated() {
            let h = Self.columns(z, Self.weights(v))
            let u = bounds(k)
            var stations = [Station]()
            for i in 0...steps {
                let t = u.x+(u.y-u.x)*Double(i)/Double(steps), r = 1-t
                let a = h.y-h.x, b = h.z-h.y, c = h.w-h.z
                let slope = (a*r*r + 2*b*t*r + c*t*t) * 3/length
                let second = ((b-a)*r + (c-b)*t) * 6/(length*length)
                stations.append(Station(alongMM:(Double(k)+t)*length, liftMM:simd_dot(h,Self.weights(t)),
                                        slope:slope, curvaturePerMM:second/pow(1+slope*slope,1.5)))
            }
            if let before = spans.last?.last, let after = stations.first {
                seams.append(Seam(afterPatch:k, gapMM:abs(before.liftMM-after.liftMM),
                                  turnDegrees:abs(atan(before.slope)-atan(after.slope))*180 / .pi,
                                  curvatureJumpPerMM:abs(before.curvaturePerMM-after.curvaturePerMM)))
            }
            spans.append(stations)
        }
        return Section(atV:v, spans:spans, seams:seams)
    }
}
