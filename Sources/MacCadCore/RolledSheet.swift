import Foundation
import MacCadSketch
import simd

/// The skeleton spans the inside edges. The wall and the cut at each
/// end are normal to the inside generatrix, including on a taper.
public struct RolledSheet: Equatable, Codable, Sendable {
    public var from, to: Int
    public var startDiameter, endDiameter, thickness, kFactor, sweepDegrees, seamDegrees: Double

    public init(from: Int = 1, to: Int = 2, startDiameter: Double = 120, endDiameter: Double = 60,
                thickness: Double = 1, kFactor: Double = 0.5, sweepDegrees: Double = 360, seamDegrees: Double = 0) {
        self.from = from; self.to = to
        self.startDiameter = startDiameter; self.endDiameter = endDiameter; self.thickness = thickness
        self.kFactor = kFactor; self.sweepDegrees = sweepDegrees; self.seamDegrees = seamDegrees
    }

    public enum Dimension: String, Codable, CaseIterable, Sendable {
        case startDiameter, endDiameter, thickness, kFactor, sweepDegrees, seamDegrees
        public var kind: ParameterKind {
            switch self {
            case .sweepDegrees, .seamDegrees: .angle
            case .kFactor: .number
            default: .length
            }
        }
        public var title: String {
            switch self {
            case .startDiameter: "Start inside Ø"
            case .endDiameter: "End inside Ø"
            case .thickness: "Thickness"
            case .kFactor: "K-factor"
            case .sweepDegrees: "Sweep °"
            case .seamDegrees: "Seam start °"
            }
        }
        public var key: WritableKeyPath<RolledSheet,Double> {
            switch self {
            case .startDiameter: \.startDiameter
            case .endDiameter: \.endDiameter
            case .thickness: \.thickness
            case .kFactor: \.kFactor
            case .sweepDegrees: \.sweepDegrees
            case .seamDegrees: \.seamDegrees
            }
        }
    }

    public mutating func set(_ dimension: Dimension, to value: Double) {
        self[keyPath:dimension.key] = dimension.kind == .angle ? value * (180 / .pi) : value
    }

    func validate() throws {
        guard (1...64).contains(from), (1...64).contains(to), from != to else {
            throw SketchError.invalid("Choose two distinct stations for the roll axis.")
        }
        guard [startDiameter,endDiameter].allSatisfy({ (0.1...50000).contains($0) }),
              (0.01...1000).contains(thickness), (0...1).contains(kFactor),
              (0.1...360).contains(sweepDegrees), abs(seamDegrees) <= 360 else {
            throw SketchError.invalid("Use 0.1–50,000 mm diameters, 0.01–1,000 mm thickness, K from 0 to 1, sweep 0.1–360° and seam start within ±360°.")
        }
        guard sweepDegrees == 360 || min(startDiameter,endDiameter) * (360-sweepDegrees) * .pi / 360 >= 0.001 else {
            throw SketchError.invalid("Leave at least 0.001 mm at the smaller inside rim or use a closed 360° roll.")
        }
    }

    public struct Development: Encodable, Sendable {
        public let origin, axis, seam: SIMD3<Double>
        public let heightMM, slantMM, taperDegrees: Double
        public let startLengthMM, endLengthMM, areaMM2, volumeMM3: Double
        public let sectorDegrees, innerRadiusMM, outerRadiusMM: Double?
        public let outsideShiftMM, radialBuildMM: Double

        // Center the sector on the horizontal axis. Evaluate cos(a) - 1
        // using the half-angle identity for shallow tapers.
        public func point(large: Bool, fraction t: Double) -> Point2 {
            let width = large ? max(startLengthMM,endLengthMM) : min(startLengthMM,endLengthMM)
            let base = large ? slantMM : 0
            guard let sectorDegrees else { return [base,(t-0.5)*width] }
            let angle = sectorDegrees * .pi / 180, a = angle*(t-0.5)
            let r = width/angle, h = sin(a/2)
            return [base - 2*r*h*h,r*sin(a)]
        }

        public var curves: [Curve] {
            let a = point(large:false,fraction:0), b = point(large:true,fraction:0)
            let c = point(large:true,fraction:1), d = point(large:false,fraction:1)
            guard let sectorDegrees, let innerRadiusMM, let outerRadiusMM else {
                return [.line(a,b),.line(b,c),.line(c,d),.line(d,a)]
            }
            let center = Point2(-innerRadiusMM,0), angle = sectorDegrees * .pi / 180
            return [.line(a,b),.arc(center:center,radius:outerRadiusMM,startAngle:-angle/2,sweep:angle),
                    .line(c,d),.arc(center:center,radius:innerRadiusMM,startAngle:angle/2,sweep:-angle)]
        }

        public func dxf() throws -> Data {
            try SketchDXF.encode(curves,unit:.mm,layers:Array(repeating:.cut,count:4))
        }
    }

    public func develop(on points: [SIMD3<Double>]) throws -> Development {
        try validate()
        guard max(from,to) <= points.count else { throw SketchError.invalid("A roll station is missing.") }
        let origin = points[from-1], delta = points[to-1] - origin
        let h = simd_length(delta)
        guard (0.01...50000).contains(h), simd_length(origin) < 1e6 else {
            throw SketchError.invalid("Set a roll axis length between 0.01 and 50,000 mm.")
        }
        let z = delta/h, ref: SIMD3<Double> = abs(z.x) < 0.999999 ? [1,0,0] : [0,1,0]
        let x = simd_normalize(ref - simd_dot(ref,z)*z)
        let seam = simd_quatd(angle:seamDegrees * .pi / 180,axis:z).act(x)
        let r0 = startDiameter/2, r1 = endDiameter/2, dr = r1-r0
        let l = hypot(h,dr), rise = thickness*h/l, shift = -thickness*dr/l
        let sweep = sweepDegrees * (.pi/180)
        let a = (r0 + kFactor*rise) * sweep, b = (r1 + kFactor*rise) * sweep
        let sector = sweep * abs(dr)/l
        guard min(a,b) >= 0.001, dr == 0 || abs(dr) >= 1e-6 else {
            throw SketchError.invalid("The rim is too short or the taper too small. For a cylinder, use equal diameters.")
        }
        return Development(origin:origin,axis:z,seam:seam,heightMM:h,slantMM:l,taperDegrees:atan2(dr,h)*180 / .pi,
            startLengthMM:a,endLengthMM:b,areaMM2:(a+b)*l/2,volumeMM3:sweep*l*thickness*(r0+r1+rise)/2,
            sectorDegrees:dr == 0 ? nil : sector*180 / .pi,innerRadiusMM:dr == 0 ? nil : min(a,b)/sector,
            outerRadiusMM:dr == 0 ? nil : max(a,b)/sector,outsideShiftMM:shift,radialBuildMM:rise)
    }
}

extension GeometryService {
    func rolledSheet(_ spec: RolledSheet, on points: [SIMD3<Double>], id: CADID) async throws -> Solid {
        let d = try spec.develop(on:points)
        let a = Point2(spec.startDiameter/2,0), b = Point2(spec.endDiameter/2,d.heightMM)
        let wall = Point2(d.radialBuildMM,d.outsideShiftMM)
        let ring = [a,a+wall,b+wall,b]
        let entities = ring.indices.map { i in
            SketchEntity(.line(ring[i],ring[(i+1)%4]), id:.derived(from:"org.maccad.roll/\(id)/\(i)"))
        }
        let frame = SketchFrame(origin:d.origin,xDirection:d.seam,yDirection:d.axis)
        let parts = try await revolve(SketchDraft(entities:entities),frame:frame,axis:(.zero,[0,d.heightMM]),
                                      angle:spec.sweepDegrees * (.pi/180),mode:.newBody,outputs:[])
        guard parts.count == 1 else { throw SketchError.invalid("Cannot form one rolled sheet from these dimensions.") }
        return parts[0].solid
    }
}
