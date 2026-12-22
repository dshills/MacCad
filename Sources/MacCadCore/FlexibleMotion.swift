import Foundation
import MacCadSketch
import simd

/// MOD-85. The same ordered stations make the home solids and drive their
/// transforms. Distances are in mm and internal rotations are in radians.
public struct FlexibleMotion: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case belt, chain, spring, tine
    }
    public typealias P = SIMD2<Double>
    public var kind = Kind.belt
    public var travelMM = 6.0
    public var spacingMM = 130.0
    public var driverMM = 30.0
    public var drivenMM = 22.0
    public var idlerMM = 17.0
    public var liftMM = 62.0
    public var springRate = 0.8
    public var teeth = 20
    public var spanLinks = 16
    public var pitchMM = 8.0
    public var lengthMM = 70.0

    public init(kind: Kind = .belt) { self.kind = kind }

    public struct Station: Encodable, Sendable {
        public enum Shape: String, Encodable, Sendable {
            case sheave, carriage, belt, link, pin, fold, anchor, blade
        }
        public let shape: Shape
        public let center: P
        public let angle: Double
        /// Radius for a round body, length for a segment.
        public let size: Double

        init(_ shape: Shape, _ p: P, _ size: Double, _ angle: Double = 0) {
            self.shape = shape
            self.center = p
            self.size = size
            self.angle = angle
        }

        init(_ shape: Shape, _ a: P, _ b: P) {
            self.init(shape, (a+b)/2, simd_distance(a,b), atan2(b.y-a.y,b.x-a.x))
        }
    }

    public struct Frame: Encodable, Sendable {
        public var stations = [Station]()
        public var beltLengthMM, tensionN, driverWrapDegrees, idlerHeightMM: Double?
        public var chainLengthMM, springLengthMM, springForceN, tipTravelMM: Double?
    }

    private static let beltCount = 168
    private static let folds = 16
    private static let bladeCount = 24

    /// Construct a CCW outer belt from the right-hand tangent of each directed
    /// center line. An idler hidden inside a direct tangent has no wrap.
    private struct Route {
        struct Leg {
            let start: P
            let end: P
            let length: Double
            let heading: Double
            let arc: Double
            let offset: Double
        }
        let centers: [P]
        let radii: [Double]
        let legs: [Leg]
        let length: Double
        let gradient: Double

        init?(_ p: FlexibleMotion, _ x: Double, _ y: Double) {
            let c = [P(-p.spacingMM/2,0), P(p.spacingMM/2+x,0), P(0,y)]
            let r = [p.driverMM,p.drivenMM,p.idlerMM]
            var angles = [Double]()
            for i in 0..<3 {
                let j = (i+1)%3, v = c[j]-c[i]
                let d = simd_length(v)
                guard d > r[i]+r[j]+2 else { return nil }
                angles.append(atan2(v.y,v.x) - acos((r[i]-r[j])/d))
            }
            var sum = 0.0
            var result = [Leg]()
            for i in 0..<3 {
                let j = (i+1)%3, a = angles[i]
                let u = P(cos(a),sin(a))
                let start = c[i]+r[i]*u, end = c[j]+r[j]*u
                let line = simd_distance(start,end)
                let arc = (angles[j]-a).remainder(dividingBy:2 * .pi)
                guard arc > 0.005 else { return nil }
                result.append(Leg(start:start,end:end,length:line,heading:a,arc:arc,offset:sum))
                sum += line+r[j]*arc
            }
            centers = c
            radii = r
            legs = result
            length = sum
            // d(length)/d(idler height) from the two free span tangents.
            gradient = cos(angles[1])-cos(angles[2])
        }

        func point(_ distance: Double) -> P {
            let rem = distance.truncatingRemainder(dividingBy:length)
            let s = rem < 0 ? rem+length : rem
            let i = s >= legs[2].offset ? 2 : s >= legs[1].offset ? 1 : 0
            let leg = legs[i], j = (i+1)%3
            let u = s-leg.offset
            if u < leg.length { return leg.start + (leg.end-leg.start)*(u/leg.length) }
            let a = leg.heading+(u-leg.length)/radii[j]
            return centers[j] + P(cos(a),sin(a))*radii[j]
        }
    }

    private func route(_ x: Double, home: Route) throws -> Route {
        let failure = ModelInputError("Reduce travel or raise the idler. Keep three distinct contact arcs and the return spring in tension.")
        if x == 0 { return home }
        var lo = liftMM-18, hi = liftMM+18
        guard let a = Route(self,x,lo), let b = Route(self,x,hi),
              a.length <= home.length, b.length >= home.length, a.gradient > 0.05 else { throw failure }
        // The same tangent gradient used for tension gives Newton's step.
        // Retain the bracket for nearly flat or overshooting trials.
        var y = liftMM
        for iteration in 0..<46 {
            guard let trial = Route(self,x,y) else { throw failure }
            let error = trial.length-home.length
            if abs(error) < 1e-11 { return trial }
            if error > 0 { hi = y } else { lo = y }
            let next = y-error/trial.gradient
            y = iteration < 8 && next > lo && next < hi ? next : (lo+hi)/2
        }
        guard let result = Route(self,x,(lo+hi)/2) else { throw failure }
        return result
    }

    public func validate() throws {
        switch kind {
        case .belt:
            guard (100...200).contains(spacingMM), (15...42).contains(driverMM),
                  (15...42).contains(drivenMM), (12...28).contains(idlerMM),
                  (45...95).contains(liftMM), (0...12).contains(travelMM),
                  (0.01...20).contains(springRate), let home = Route(self,0,liftMM),
                  home.gradient > 0.05 else {
                throw ModelInputError("Check shaft spacing, pulley radii, stroke, spring rate and idler contact.")
            }
            _ = try route(-travelMM,home:home)
            _ = try route(travelMM,home:home)
        case .chain:
            guard (10...36).contains(teeth), teeth.isMultiple(of:2),
                  (8...36).contains(spanLinks), (4...20).contains(pitchMM),
                  Double(spanLinks) > 1/sin(Double.pi/Double(teeth))+1 else {
                throw ModelInputError("Use two equal wheels with 10–36 even teeth, 4–20 mm pitch and enough span links to separate the wheels.")
            }
        case .spring:
            guard (0...18).contains(travelMM), (0.01...20).contains(springRate) else {
                throw ModelInputError("Set spring stroke to 0–18 mm and rate to 0.01–20 N/mm.")
            }
        case .tine:
            guard (40...200).contains(lengthMM), (0...lengthMM/5).contains(travelMM) else {
                throw ModelInputError("Keep tine length within 40–200 mm and deflection within 20% of length.")
            }
        }
    }

    public func validate(_ rig: CompoundMotion) throws {
        guard rig.machine == nil, rig.roseEngine == nil, rig.writingBank == nil,
              rig.joints.count == (try frame(0).stations.count),
              rig.joints.allSatisfy({ !$0.bodies.isEmpty && $0.parent == nil && $0.axis == [0,0,1]
                  && !$0.linear && $0.track == nil && $0.swing == nil && $0.stepDegrees == nil
                  && $0.indicator == nil && $0.pickup == nil && $0.ratios == .zero }) else {
            throw ModelInputError("Restore the flexible motion assembly before running the study.")
        }
    }

    /// Sixteen constant-length folds change opening angle as a spring extends.
    private func spring(_ result: inout Frame, top: Double, length: Double) {
        let rise = length/Double(Self.folds)
        let width = sqrt(100-rise*rise)
        var v = P(-width/2,top)
        for i in 1...Self.folds {
            let q = P(i.isMultiple(of:2) ? -width/2 : width/2, top-rise*Double(i))
            result.stations.append(Station(.fold,v,q))
            v = q
        }
        result.stations.append(Station(.anchor,[0,top],7))
        result.springLengthMM = length
        result.springForceN = (length-30)*springRate
    }

    private func belt(_ result: inout Frame, angle: Double) throws {
        guard let home = Route(self,0,liftMM) else { throw ModelInputError("Check the three belt contact arcs.") }
        let active = try route(travelMM*sin(angle),home:home)
        let arc = driverMM*(angle+home.legs[0].heading-active.legs[0].heading)
        for i in 0..<3 {
            let a = active.legs[i], b = home.legs[i]
            let turn = a.heading-b.heading+(arc-a.offset+b.offset)/active.radii[i]
            result.stations.append(Station(.sheave,active.centers[i],active.radii[i],turn))
        }
        result.stations.append(Station(.carriage,active.centers[2],idlerMM))
        let step = active.length/Double(Self.beltCount)
        var last = active.point(arc)
        for k in 1...Self.beltCount {
            let v = active.point(arc+step*Double(k))
            result.stations.append(Station(.belt,last,v))
            last = v
        }
        let y = active.centers[2].y
        let springLength = 50+liftMM-y
        spring(&result,top:liftMM+idlerMM+50,length:springLength)
        result.beltLengthMM = active.length
        result.idlerHeightMM = y
        result.tensionN = springRate*(springLength-30)/active.gradient
        result.driverWrapDegrees = active.legs[2].arc*180 / .pi
    }

    /// Equal sprockets sharing one tooth phase. When the tangent tooth
    /// changes, shift the label of the first pin. This preserves chordal
    /// action and keeps the distance between every pair of pins exact.
    private func chain(_ result: inout Frame, angle: Double) {
        let tooth = 2 * Double.pi/Double(teeth)
        let radius = pitchMM/(2*sin(tooth/2))
        let span = Double(spanLinks)*pitchMM
        let left = P(-span/2,0), right = P(span/2,0)
        result.stations = [Station(.sheave,left,radius,angle),Station(.sheave,right,radius,angle)]
        let k = Int((angle/tooth).rounded())
        let start = angle-Double(k)*tooth - .pi/2
        func point(_ i: Int) -> P {
            let a = start+Double(i)*tooth
            return radius * P(cos(a),sin(a))
        }
        var pins = [P]()
        for i in 0..<spanLinks { pins.append(left+point(0)+P(Double(i)*pitchMM,0)) }
        for i in 0..<(teeth/2) { pins.append(right+point(i)) }
        for i in 0..<spanLinks { pins.append(right-point(0)-P(Double(i)*pitchMM,0)) }
        for i in 0..<(teeth/2) { pins.append(left-point(i)) }
        for i in pins.indices {
            let j = ((i+k)%pins.count + pins.count)%pins.count
            result.stations.append(Station(.link,pins[j],pins[(j+1)%pins.count]))
            result.stations.append(Station(.pin,pins[j],pitchMM*0.17))
        }
        result.chainLengthMM = Double(pins.count)*pitchMM
    }

    /// Use the normalized shear-free cantilever end-load slope to bend the
    /// neutral line. Solve its scale for the requested transverse tip offset.
    private func tine(_ result: inout Frame, angle: Double) {
        let step = lengthMM/Double(Self.bladeCount)
        let travel = travelMM*sin(angle)
        func shape(_ i: Int) -> Double {
            let u = (Double(i)+0.5)/Double(Self.bladeCount)
            return u*(2-u)
        }
        var lo = -0.5, hi = 0.5
        for _ in 0..<36 {
            let mid = (lo+hi)/2
            var tip = 0.0
            for i in 0..<Self.bladeCount { tip += step*sin(shape(i)*mid) }
            if tip < travel { lo = mid } else { hi = mid }
        }
        var v = P.zero
        for i in 0..<Self.bladeCount {
            let a = shape(i)*(lo+hi)/2
            let next = v + P(cos(a),sin(a))*step
            result.stations.append(Station(.blade,v,next))
            v = next
        }
        result.tipTravelMM = v.y
    }

    public func frame(_ degrees: Double) throws -> Frame {
        try validate()
        return try validatedFrame(degrees)
    }

    private func validatedFrame(_ degrees: Double) throws -> Frame {
        guard abs(degrees) <= 1e9 else { throw ModelInputError("Use a finite angle within ±1 billion degrees.") }
        let angle = degrees*Double.pi/180
        var result = Frame()
        switch kind {
        case .belt: try belt(&result,angle:angle)
        case .chain: chain(&result,angle:angle)
        case .spring:
            let length = 50 + travelMM*sin(angle)
            spring(&result,top:50,length:length)
            result.stations.append(Station(.anchor,[0,50-length],7))
        case .tine: tine(&result,angle:angle)
        }
        return result
    }

    public func apply(_ degrees: Double, to rig: CompoundMotion, poses: inout [CADID:MotorDrive.Motion]) {
        guard let home = try? frame(0), let sample = try? validatedFrame(degrees),
              rig.joints.count == home.stations.count else { return }
        for i in rig.joints.indices {
            let a = home.stations[i], b = sample.stations[i]
            let delta = (b.angle-a.angle).remainder(dividingBy:2 * .pi)
            let origin = SIMD3<Double>(a.center.x,a.center.y,0)
            let destination = SIMD3<Double>(b.center.x,b.center.y,0)
            let translation = destination-simd_quatd(angle:delta,axis:[0,0,1]).act(origin)
            let pose = MotorDrive.Motion(pivot:.zero,axis:[0,0,1],angle:delta,translation:translation,carrierPivot:nil)
            for id in rig.joints[i].bodies { poses[id] = pose }
        }
    }
}
