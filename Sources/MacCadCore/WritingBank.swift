import Foundation
import MacCadSketch
import simd

/// MOD-74. One clockwise shaft, three radial knife-edge followers.
/// Only body references and lever gains are saved. Profiles are read from
/// the actual extruded sketch edges on each geometry evaluation.
public struct WritingBank: Codable, Equatable, Sendable {
    public typealias P = SIMD2<Double>
    public let cams: [CADID]
    public let nib: CADID
    public let gain: Double
    public static let restTip = SIMD3<Double>(0,-102,18)
    public static let paperZ = 16.0
    public private(set) var rims: [[P]] = []
    enum CodingKeys: CodingKey { case cams, nib, gain }

    public init(cams: [CADID], nib: CADID, gain: Double) {
        self.cams = cams
        self.nib = nib
        self.gain = gain
    }

    public static func radial(_ axis: Int, _ phase: Double) -> P {
        let theta = Double(axis) * .pi / 2 + phase * .pi / 180
        return [cos(theta),sin(theta)]
    }

    func validate(_ rig: CompoundMotion) throws {
        let j = rig.joints
        guard cams.count == 3, Set(cams).count == 3, (1...32).contains(gain),
              j.count >= 7, j[0].axis == [0,0,1], !j[0].linear, j[0].pivot == .zero,
              j[0].ratios == [-1,0,0], Set(cams).isSubset(of: j[0].bodies),
              j[6].bodies.contains(nib), rig.machine == nil,
              j.prefix(7).allSatisfy({ $0.track == nil && $0.swing == nil && $0.pickup == nil && $0.stepDegrees == nil && $0.indicator == nil })
        else { throw ModelInputError("The writing machine requires three cams on one shaft and a pen.") }
        let axes: [SIMD3<Double>] = [[1,0,0],[0,1,0],[-1,0,0],[1,0,0],[0,1,0],[0,0,1]]
        for i in 1...6 {
            guard j[i].linear, j[i].parent == (i > 4 ? i-1 : nil), j[i].axis == axes[i-1],
                  j[i].ratios == .zero else { throw ModelInputError("Restore the writing machine's guided slides.") }
        }
    }

    mutating func read(_ features: [Feature]) throws {
        rims = try cams.enumerated().map { axis, id in
            guard let f = features.last(where: { $0.outputs.contains { $0.bodyId == id } }),
                  f.enabled, case .extrude = f.parameters, let key = f.inputs.first?.producer,
                  let sketch = features.first(where: { $0.id == key }), sketch.enabled,
                  case .sketch(let s) = sketch.parameters, s.frame == SketchFrame(.xy), s.planeAngle == nil,
                  s.constraints.isEmpty, (49...721).contains(s.entities.count),
                  case .circle(let center, let bore) = s.entities.last?.curve, center == .zero, bore < 8
            else { throw ModelInputError("Restore the original XY writing cam and its bore or clear Compound Motion.") }
            let n = s.entities.count-1
            var polygon: [P] = []
            for i in 0..<n {
                guard case .line(let a,let b) = s.entities[i].curve,
                      case .line(let c,_) = s.entities[(i+1)%n].curve, simd_distance(b,c) < 1e-7,
                      (8...200).contains(simd_length(a)),
                      simd_distance(simd_normalize(a), Self.radial(axis,360*Double(i)/Double(n))) < 1e-7
                else { throw ModelInputError("Keep writing cam vertices on their original radial guides.") }
                polygon.append(a)
            }
            return polygon
        }
    }

    /// Intersect the fixed follower ray, in rotating stock coordinates,
    /// with its bounding straight edge. No target artwork participates.
    public static func radius(_ rim: [P], axis: Int, degrees: Double) -> Double {
        guard degrees.isFinite, rim.count >= 3 else { return 0 }
        let r = degrees.truncatingRemainder(dividingBy:360)
        let angle = r < 0 ? r + 360 : r
        let i = min(rim.count-1,Int(angle * Double(rim.count)/360))
        let a = rim[i], b = rim[(i+1)%rim.count], v = b-a
        let u = radial(axis,angle)
        return (a.x*v.y-a.y*v.x)/(u.x*v.y-u.y*v.x)
    }

    public func travel(_ degrees: Double) -> SIMD3<Double> {
        guard rims.count == 3 else { return .zero }
        var result = SIMD3<Double>.zero
        for i in 0..<3 {
            result[i] = Self.radius(rims[i],axis:i,degrees:degrees) - simd_length(rims[i][0])
        }
        return result
    }

    public func position(_ degrees: Double) -> SIMD3<Double> {
        Self.restTip + travel(degrees) * SIMD3(gain,gain,1)
    }
}
