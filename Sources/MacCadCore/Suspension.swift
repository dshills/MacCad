import Foundation
import MacCadSketch
import os
import simd

/// One symmetric axle. X spans the car, Y points aft, and Z points up.
/// Hardpoints are supplied for +X, with the other side reflected in the YZ plane.
/// A study is a preview over neutral solids. It never changes the authored bodies.
public struct SuspensionStudy: Codable, Sendable, Equatable {
    public typealias P = SIMD3<Double>
    public enum Member: String, Codable, Sendable, CaseIterable {
        case lower, upper, upright, tieRod, tieRodOuter, pushrod, rocker, damperCylinder, damperPiston, rack
    }
    public struct Binding: Codable, Sendable, Equatable {
        public var side: Int
        public var member: Member
        public var bodies: [CADID]
        public init(side:Int, member:Member, bodies:[CADID]) {
            self.side=side; self.member=member; self.bodies=bodies
        }
    }
    public struct Hardpoints: Codable, Sendable, Equatable {
        public var lowerFront = P(215,-240,220), lowerRear = P(215,240,220), lowerBall = P(680,0,210)
        public var upperFront = P(240,-174,470), upperRear = P(240,194,470), upperBall = P(650,30,505)
        public var wheelCenter = P(800,0,360), rack = P(196,132,315), steeringArm = P(648,133,315)
        public var pushrodFoot = P(593,0,211.8709677419355), rocker = P(179,0,577)
        public var rockerInput = P(241,0,618), damperEye = P(142,0,643), damperMount = P(31,0,521)
        public init() {}
        public static var controls: [(String, WritableKeyPath<Self, P>)] { [
            ("lowerFront",\.lowerFront), ("lowerRear",\.lowerRear), ("lowerBall",\.lowerBall),
            ("upperFront",\.upperFront), ("upperRear",\.upperRear), ("upperBall",\.upperBall),
            ("wheelCenter",\.wheelCenter), ("rack",\.rack), ("steeringArm",\.steeringArm),
            ("pushrodFoot",\.pushrodFoot), ("rocker",\.rocker), ("rockerInput",\.rockerInput),
            ("damperEye",\.damperEye), ("damperMount",\.damperMount)
        ] }
    }
    public struct Setup: Codable, Sendable, Equatable {
        public var tireRadius = 360.0, tireWidth = 305.0, chassisHalfWidth = 245.0
        public var springNPerMM = 75.0, preloadN = 1800.0, dampingNsPerMM = 2.0
        public var obstacleCenter: P?
        public var obstacleRadius = 0.0
        public var minimumGap = 3.0
        /// Omitted by earlier packages. These dimensions affect the anti-dive estimate only.
        public var wheelbaseMM, cgHeightMM, frontBrakePercent: Double?
        public var wheelbase: Double { wheelbaseMM ?? 3200 }
        public var cgHeight: Double { cgHeightMM ?? 320 }
        public var brakeShare: Double { frontBrakePercent ?? 58 }
        public init() {}
    }
    /// The neutral positions of the actual solids, retained across edits to the study.
    /// Nil means they are already modeled at the current hardpoints.
    public var authored: Hardpoints?
    public var points = Hardpoints()
    public var tieRodLengthChangeMM: Double {
        guard let authored else { return 0 }
        return simd_distance(points.rack,points.steeringArm) - simd_distance(authored.rack,authored.steeringArm)
    }
    public var setup = Setup()
    public var bindings: [Binding] = []
    public init() {}
    public var members: Set<CADID> { Set(bindings.flatMap(\.bodies)) }

    public func validate() throws {
        if let authored {
            var reference = SuspensionStudy()
            reference.points = authored
            try reference.validate()
        }
        let h = points, p = setup
        let validLengths = [(h.lowerFront,h.lowerRear),(h.upperFront,h.upperRear),(h.lowerBall,h.upperBall),
                            (h.rack,h.steeringArm),(h.pushrodFoot,h.rockerInput),(h.damperMount,h.damperEye)]
        guard Hardpoints.controls.allSatisfy({simd_length(h[keyPath:$0.1]) < 1e5}),
              validLengths.allSatisfy({simd_distance($0.0,$0.1) > 1e-5}),
              [p.tireRadius,p.tireWidth].allSatisfy({(0.01...100_000).contains($0)}),
              [p.springNPerMM,p.preloadN,p.dampingNsPerMM,p.obstacleRadius,p.minimumGap,p.chassisHalfWidth]
                .allSatisfy({(0...1e7).contains($0)}),
              p.obstacleCenter.map({ simd_length($0) < 1e5 }) ?? (p.obstacleRadius == 0),
              (1...100_000).contains(p.wheelbase), (1...100_000).contains(p.cgHeight),
              (0...100).contains(p.brakeShare),
              h.wheelCenter.x > 0 else { throw SketchError.invalid("Check suspension dimensions, spring rates and distinct pivot points.") }
        var seen = Set<CADID>()
        guard bindings.count <= Member.allCases.count*2,
              bindings.allSatisfy({ ($0.side == 1 || $0.side == -1) && !$0.bodies.isEmpty && $0.bodies.allSatisfy { seen.insert($0).inserted } })
        else { throw SketchError.invalid("Use side 1 or −1 and assign each moving body to just one suspension member.") }
        _ = try frame(lower:0, rack:0)
    }

    public struct Corner: Encodable, Sendable {
        public let side: Int
        public let travelMM, toeDegrees, camberDegrees, casterDegrees, rockerDegrees: Double
        public let damperLengthMM, compressionMM, motionRatio, springN, dampingN, wheelForceN: Double
        public let tireGapMM, camberGainDegreesPerMM, wheelRateNPerMM: Double
        public let wheelCenter, normal, lowerBall, upperBall, rack, steeringArm, pushrodFoot, rockerInput, damperEye: P

        fileprivate var reflected: Corner {
            func mirror(_ v: P) -> P { [-v.x, v.y, v.z] }
            return Corner(side: -side, travelMM: travelMM, toeDegrees: toeDegrees, camberDegrees: camberDegrees,
                          casterDegrees: casterDegrees, rockerDegrees: rockerDegrees, damperLengthMM: damperLengthMM,
                          compressionMM: compressionMM, motionRatio: motionRatio, springN: springN, dampingN: dampingN,
                          wheelForceN: wheelForceN, tireGapMM: tireGapMM, camberGainDegreesPerMM: camberGainDegreesPerMM,
                          wheelRateNPerMM: wheelRateNPerMM, wheelCenter: mirror(wheelCenter),
                          normal: mirror(normal), lowerBall: mirror(lowerBall), upperBall: mirror(upperBall),
                          rack: mirror(rack), steeringArm: mirror(steeringArm), pushrodFoot: mirror(pushrodFoot),
                          rockerInput: mirror(rockerInput), damperEye: mirror(damperEye))
        }
    }
    public struct Pose: Sendable {
        public let positive, negative: Corner
        public let motion: [CADID:MotorDrive.Motion]
        public let geometry: AxleGeometry
        public var minimumGap: Double { min(positive.tireGapMM,negative.tireGapMM) }
    }
    public struct Sample: Encodable, Sendable {
        public let positive, negative: Corner
    }
    /// Contact patches are points on the wheel center plane, ignoring tire deflection.
    /// Instant centers are homogeneous, so parallel projected arms still define a direction.
    public struct AxleGeometry: Encodable, Sendable {
        public let positivePatch, negativePatch: P
        public let rollCenter: P?
        public let rollHeightMM, positiveAntiDivePercent, negativeAntiDivePercent: Double?
    }

    public func axleGeometry(_ a: Corner, _ b: Corner) -> AxleGeometry {
        func references(_ c: Corner) -> (patch: P, ray: P?, anti: Double?) {
            let vertical = P(0, 0, 1)
            let radial = vertical - c.normal * c.normal.z
            let wheel = c.wheelCenter
            let patch = simd_length(radial) > 1e-9 ? wheel - setup.tireRadius * simd_normalize(radial) : wheel
            guard simd_length(radial) > 1e-9 else { return (patch, nil, nil) }
            let flip = P(Double(c.side), 1, 1)
            let lower = simd_cross(flip * (points.lowerRear - points.lowerFront), c.lowerBall - flip * points.lowerFront)
            let upper = simd_cross(flip * (points.upperRear - points.upperFront), c.upperBall - flip * points.upperFront)
            // Slice both wishbone planes through the patch. In each projection,
            // center coordinates at the patch to obtain the force line directly.
            func direction(_ index: Int) -> P? {
                func line(_ n: P, _ ball: P) -> P {
                    let row = P(n[index], n.z, simd_dot(n, patch - ball))
                    return row / max(hypot(row.x, row.y), 1e-16)
                }
                let d = simd_cross(line(lower, c.lowerBall), line(upper, c.upperBall))
                let length = hypot(d.x, d.y)
                return length > 1e-9 ? d / length : nil
            }
            let front = direction(0).map { d in P(-d.y, d.x, d.y * patch.x - d.x * patch.z) }
            let side = direction(1)
            var brake: Double?
            if let d = side, abs(d.x) > 1e-9 {
                brake = setup.brakeShare * setup.wheelbase / setup.cgHeight * d.y / d.x
            }
            return (patch, front, brake)
        }
        let right = references(a), left = references(b)
        var center: P?, height: Double?
        let track = right.patch.x - left.patch.x
        if let r = right.ray, let l = left.ray, track > 1e-8 {
            let cross = simd_cross(r, l)
            if abs(cross.z) > 1e-9 {
                let x = cross.x / cross.z, z = cross.y / cross.z
                let axle = left.patch + (right.patch - left.patch) * ((x - left.patch.x) / track)
                center = P(x, axle.y, z)
                height = z - axle.z
            }
        }
        return AxleGeometry(positivePatch: right.patch, negativePatch: left.patch, rollCenter: center,
                            rollHeightMM: height, positiveAntiDivePercent: right.anti, negativeAntiDivePercent: left.anti)
    }

    private struct Frame {
        let low, high, upright, rocker: simd_quatd
        let wheel, normal, bottom, top, tie, steer, foot, input, eye: P
        let rockerAngle: Double
    }
    private struct WheelKinematics: Sendable {
        let low, high, upright: simd_quatd
        let wheel, normal, bottom, top, tie: P
    }
    private struct ArmBase: Sendable {
        let low, high, align: simd_quatd
        let bottom, top, kingpin, arm: P
    }
    private struct Prepared: Sendable {
        let h: Hardpoints
        let lowAxis, lowBallRel, upperAxis, upperBallRel: P
        let upperR, upperOrigin, upperCross: P
        let upperR2, kingpinLen2: Double
        let kingpinNeutral, steerArmRel, wheelRel: P
        let tieRodLen2: Double
        let footRel, rockerR, rockerOrigin, rockerCross, rockerInputRel, damperEyeRel: P
        let rockerR2, pushrodLen2, neutralDamperLen: Double

        init(_ h: Hardpoints) {
            self.h = h
            lowAxis = simd_normalize(h.lowerRear - h.lowerFront)
            lowBallRel = h.lowerBall - h.lowerFront
            upperAxis = simd_normalize(h.upperRear - h.upperFront)
            upperBallRel = h.upperBall - h.upperFront
            let ur = upperBallRel - upperAxis * simd_dot(upperAxis, upperBallRel)
            upperR = ur
            upperOrigin = h.upperBall - ur
            upperCross = simd_cross(upperAxis, ur)
            upperR2 = simd_length_squared(ur)
            let kpLen = simd_distance(h.lowerBall, h.upperBall)
            kingpinLen2 = kpLen * kpLen
            kingpinNeutral = simd_normalize(h.upperBall - h.lowerBall)
            steerArmRel = h.steeringArm - h.lowerBall
            wheelRel = h.wheelCenter - h.lowerBall
            let trLen = simd_distance(h.rack, h.steeringArm)
            tieRodLen2 = trLen * trLen
            footRel = h.pushrodFoot - h.lowerFront
            rockerInputRel = h.rockerInput - h.rocker
            let yAxis = P(0, 1, 0)
            let rr = rockerInputRel - yAxis * simd_dot(yAxis, rockerInputRel)
            rockerR = rr
            rockerOrigin = h.rockerInput - rr
            rockerCross = simd_cross(yAxis, rr)
            rockerR2 = simd_length_squared(rr)
            let prLen = simd_distance(h.pushrodFoot, h.rockerInput)
            pushrodLen2 = prLen * prLen
            damperEyeRel = h.damperEye - h.rocker
            neutralDamperLen = simd_distance(h.damperEye, h.damperMount)
        }

        private static func arcPrecomputed(r: P, origin: P, cross: P, r2: Double, end: P, len2: Double, label: String) throws -> Double {
            let d = end - origin
            let a = simd_dot(d, r), b = simd_dot(d, cross)
            let magnitude = hypot(a, b)
            let k = (simd_length_squared(d) + r2 - len2) / 2
            guard magnitude > 1e-8, abs(k) < magnitude * (1 - 1e-12) else {
                throw SketchError.invalid("The \(label) reaches a toggle or cannot close. Reduce the stroke or change its pivots.")
            }
            let middle = atan2(b, a), spread = acos(k / magnitude)
            let first = (middle - spread).remainder(dividingBy: 2 * .pi)
            let second = (middle + spread).remainder(dividingBy: 2 * .pi)
            return abs(first) <= abs(second) ? first : second
        }

        private static func arc(_ start: P, around center: P, axis: P, end: P, len2: Double, label: String) throws -> Double {
            let v = start - center, r = v - axis * simd_dot(axis, v)
            let d = end - (start - r)
            let a = simd_dot(d, r), b = simd_dot(d, simd_cross(axis, r))
            let magnitude = hypot(a, b)
            let k = (simd_length_squared(d) + simd_length_squared(r) - len2) / 2
            guard magnitude > 1e-8, abs(k) < magnitude * (1 - 1e-12) else {
                throw SketchError.invalid("The \(label) reaches a toggle or cannot close. Reduce the stroke or change its pivots.")
            }
            let middle = atan2(b, a), spread = acos(k / magnitude)
            let first = (middle - spread).remainder(dividingBy: 2 * .pi)
            let second = (middle + spread).remainder(dividingBy: 2 * .pi)
            return abs(first) <= abs(second) ? first : second
        }

        func armBase(lower angle: Double) throws -> ArmBase {
            let low = simd_quatd(angle: angle, axis: lowAxis)
            let bottom = h.lowerFront + low.act(lowBallRel)
            let highAngle = try Self.arcPrecomputed(r: upperR, origin: upperOrigin, cross: upperCross, r2: upperR2,
                                                    end: bottom, len2: kingpinLen2, label: "upper arm")
            let high = simd_quatd(angle: highAngle, axis: upperAxis)
            let top = h.upperFront + high.act(upperBallRel)
            let kingpin = simd_normalize(top - bottom)
            let align = simd_quatd(from: kingpinNeutral, to: kingpin)
            let arm = bottom + align.act(steerArmRel)
            return ArmBase(low: low, high: high, align: align, bottom: bottom, top: top, kingpin: kingpin, arm: arm)
        }

        func kinematics(from base: ArmBase, rack: Double, rackPoint: P, tieLen2: Double) throws -> WheelKinematics {
            let tie = rackPoint + P(rack, 0, 0)
            let steerAngle = try Self.arc(base.arm, around: base.bottom, axis: base.kingpin, end: tie,
                                          len2: tieLen2, label: "steering tie rod")
            let upright = simd_quatd(angle: steerAngle, axis: base.kingpin) * base.align
            let wheel = base.bottom + upright.act(wheelRel)
            return WheelKinematics(low: base.low, high: base.high, upright: upright, wheel: wheel,
                                   normal: upright.act([1, 0, 0]), bottom: base.bottom, top: base.top, tie: tie)
        }

        func kinematics(lower angle: Double, rack: Double, rackPoint: P? = nil, tieLen2: Double? = nil) throws -> WheelKinematics {
            let base = try armBase(lower: angle)
            return try kinematics(from: base, rack: rack, rackPoint: rackPoint ?? h.rack, tieLen2: tieLen2 ?? tieRodLen2)
        }

        func checkPushrodDamper(low: simd_quatd) throws {
            let foot = h.lowerFront + low.act(footRel)
            let rockerAngle = try Self.arcPrecomputed(r: rockerR, origin: rockerOrigin, cross: rockerCross, r2: rockerR2,
                                                      end: foot, len2: pushrodLen2, label: "pushrod")
            let rocker = simd_quatd(angle: rockerAngle, axis: P(0, 1, 0))
            let eye = h.rocker + rocker.act(damperEyeRel)
            guard simd_distance(eye, h.damperMount) > 1e-6 else {
                throw SketchError.invalid("The damper collapsed to zero length.")
            }
        }

        func complete(_ k: WheelKinematics) throws -> Frame {
            let steer = k.bottom + k.upright.act(steerArmRel)
            let foot = h.lowerFront + k.low.act(footRel)
            let rockerAngle = try Self.arcPrecomputed(r: rockerR, origin: rockerOrigin, cross: rockerCross, r2: rockerR2,
                                                      end: foot, len2: pushrodLen2, label: "pushrod")
            let rocker = simd_quatd(angle: rockerAngle, axis: P(0, 1, 0))
            let eye = h.rocker + rocker.act(damperEyeRel)
            guard simd_distance(eye, h.damperMount) > 1e-6 else {
                throw SketchError.invalid("The damper collapsed to zero length.")
            }
            return Frame(low: k.low, high: k.high, upright: k.upright, rocker: rocker, wheel: k.wheel, normal: k.normal,
                         bottom: k.bottom, top: k.top, tie: k.tie, steer: steer, foot: foot,
                         input: h.rocker + rocker.act(rockerInputRel), eye: eye, rockerAngle: rockerAngle)
        }

        func frame(lower angle: Double, rack: Double) throws -> Frame {
            try complete(try kinematics(lower: angle, rack: rack))
        }
    }
    private var yAxis: P { [0,1,0] }

    private func frame(lower angle:Double, rack:Double) throws -> Frame {
        try Prepared(points).frame(lower: angle, rack: rack)
    }

    private func tireGap(wheel: P, normal n: P) -> Double {
        let p = setup
        let lateralExtent = abs(n.x)*p.tireWidth/2 + hypot(n.y,n.z)*p.tireRadius
        var gap = wheel.x-lateralExtent-p.chassisHalfWidth
        if let obstacle = p.obstacleCenter {
            // Both tires are solved in the +X frame. Test the complete mirrored
            // pair even if the user supplied the sphere on the -X side.
            func sphereGap(_ center: P) -> Double {
                let d = center-wheel, x = simd_dot(d,n)
                let a = abs(x)-p.tireWidth/2, b = simd_length(d-x*n)-p.tireRadius
                return hypot(max(a,0),max(b,0))+min(max(a,b),0)-p.obstacleRadius
            }
            gap = min(gap, sphereGap(obstacle), sphereGap([-obstacle.x, obstacle.y, obstacle.z]))
        }
        return gap
    }

    // Each Newton solve starts on the authored branch. For a sweep the first
    // position and finite-difference probe depend on steering alone.
    private static let step = 1e-6
    private func solve(side:Int,travel:Double,rack:Double,speed:Double,
                       prepared: Prepared? = nil,
                       initial: (WheelKinematics, WheelKinematics)? = nil) throws -> (Frame, Corner) {
        guard abs(travel) <= 500, abs(rack) <= 500, abs(speed) <= 1e5 else {
            throw SketchError.invalid("Use travel and rack inputs within ±500 mm, and a finite wheel speed.")
        }
        let prep = prepared ?? Prepared(points)
        let h = prep.h, s = Double(side), rackX = s*rack, p = setup
        let target = h.wheelCenter.z + travel
        var angle = 0.0
        let step = Self.step
        for iteration in 0..<16 {
            let kf: WheelKinematics, knext: WheelKinematics
            if iteration == 0, let initial {
                (kf, knext) = initial
            } else {
                kf = try prep.kinematics(lower:angle,rack:rackX)
                knext = try prep.kinematics(lower:angle+step,rack:rackX)
            }
            let dz = knext.wheel.z-kf.wheel.z
            guard abs(dz) > 1e-10 else { throw SketchError.invalid("The wheel is at a vertical travel limit.") }
            if abs(kf.wheel.z-target) < 1e-7 {
                let f = try prep.complete(kf)
                let next = try prep.complete(knext)
                let length = simd_distance(f.eye,h.damperMount)
                let compression = prep.neutralDamperLen-length
                let ratio = (length-simd_distance(next.eye,h.damperMount))/dz
                let spring = max(0,p.preloadN+p.springNPerMM*compression)
                let damping = p.dampingNsPerMM*ratio*speed
                let n = f.normal, king = f.top-f.bottom
                let gap = tireGap(wheel: f.wheel, normal: n)
                func mirror(_ v:P) -> P { [s*v.x,v.y,v.z] }
                let deg = 180/Double.pi
                let camber = -atan2(n.z, hypot(n.x, n.y)) * deg
                let nextCamber = -atan2(next.normal.z, hypot(next.normal.x, next.normal.y)) * deg
                let sample = Corner(side:side,travelMM:travel,toeDegrees:-atan2(n.y,n.x)*deg,
                    camberDegrees:camber,casterDegrees:atan2(king.y,king.z)*deg,
                    rockerDegrees:f.rockerAngle*deg,damperLengthMM:length,compressionMM:compression,
                    motionRatio:ratio,springN:spring,dampingN:damping,wheelForceN:(spring+damping)*ratio,tireGapMM:gap,
                    camberGainDegreesPerMM:(nextCamber-camber)/dz, wheelRateNPerMM:spring > 0 ? p.springNPerMM*ratio*ratio : 0,
                    wheelCenter:mirror(f.wheel),normal:mirror(n),lowerBall:mirror(f.bottom),upperBall:mirror(f.top),
                    rack:mirror(f.tie),steeringArm:mirror(f.steer),pushrodFoot:mirror(f.foot),
                    rockerInput:mirror(f.input),damperEye:mirror(f.eye))
                return (f,sample)
            }
            let correction = (target-kf.wheel.z)*step/dz
            angle += max(-0.15,min(0.15,correction))
            if abs(angle) > .pi/2 { break }
        }
        throw SketchError.invalid("Wheel travel cannot be reached on the neutral branch. Reduce travel or adjust the arm lengths.")
    }

    private func solveLean(side: Int, travel: Double, rack: Double, prepared: Prepared,
                           rackPoint: P, tieLen2: Double,
                           initial: (WheelKinematics, WheelKinematics)) throws -> (toe: Double, gap: Double) {
        let rackX = Double(side) * rack
        let target = prepared.h.wheelCenter.z + travel
        var angle = 0.0
        let step = Self.step
        for iteration in 0..<16 {
            let kf: WheelKinematics, knext: WheelKinematics
            if iteration == 0 {
                (kf, knext) = initial
            } else {
                kf = try prepared.kinematics(lower: angle, rack: rackX, rackPoint: rackPoint, tieLen2: tieLen2)
                knext = try prepared.kinematics(lower: angle + step, rack: rackX, rackPoint: rackPoint, tieLen2: tieLen2)
            }
            let dz = knext.wheel.z - kf.wheel.z
            guard abs(dz) > 1e-10 else { throw SketchError.invalid("The wheel is at a vertical travel limit.") }
            if abs(kf.wheel.z - target) < 1e-7 {
                try prepared.checkPushrodDamper(low: kf.low)
                try prepared.checkPushrodDamper(low: knext.low)
                let n = kf.normal
                let deg = 180 / Double.pi
                return (-atan2(n.y, n.x) * deg, tireGap(wheel: kf.wheel, normal: n))
            }
            let correction = (target - kf.wheel.z) * step / dz
            angle += max(-0.15, min(0.15, correction))
            if abs(angle) > .pi / 2 { break }
        }
        throw SketchError.invalid("Wheel travel cannot be reached on the neutral branch. Reduce travel or adjust the arm lengths.")
    }

    public func pose(positive:Double = 0, negative:Double = 0, rack:Double = 0, speed:Double = 0) throws -> Pose {
        try validate()
        let prep = Prepared(points)
        let right = try solve(side:1,travel:positive,rack:rack,speed:speed,prepared:prep)
        let left = try solve(side:-1,travel:negative,rack:rack,speed:speed,prepared:prep)
        var motion = [CADID:MotorDrive.Motion]()
        for group in bindings {
            let value = transform(group, at: group.side > 0 ? right.0 : left.0)
            for body in group.bodies { motion[body] = value }
        }
        return Pose(positive:right.1,negative:left.1,motion:motion,geometry:axleGeometry(right.1,left.1))
    }

    private func transform(_ group: Binding, at f: Frame) -> MotorDrive.Motion {
        let h = authored ?? points
        let sign = Double(group.side)
        func reflect(_ v:P) -> P { [v.x*sign,v.y,v.z] }
        func aim(_ a:P,_ b:P) -> simd_quatd { .init(from:simd_normalize(a),to:simd_normalize(b)) }
        // Keep each wishbone rigid. Align the hinge line, then match the plane
        // of the outer joint, even if the revised points need a new part length.
        func arm(_ front:P,_ rear:P,_ ball:P,_ nextFront:P,_ nextRear:P,_ nextBall:P) -> simd_quatd {
            let axis = simd_normalize(nextRear-nextFront)
            let hinge = aim(rear-front,axis)
            let original = simd_cross(axis,hinge.act(ball-front))
            let next = simd_cross(axis,nextBall-nextFront)
            guard simd_length(original)>1e-6, simd_length(next)>1e-6 else { return hinge }
            let turn = atan2(simd_dot(axis,simd_cross(original,next)),simd_dot(original,next))
            return simd_quatd(angle:turn,axis:axis)*hinge
        }
        let pivot:P, target:P, q:simd_quatd
        switch group.member {
        case .upper:
            pivot=h.upperFront; target=reflect(points.upperFront)
            q=f.high*arm(pivot,h.upperRear,h.upperBall,points.upperFront,points.upperRear,points.upperBall)
        case .lower:
            pivot=h.lowerFront; target=reflect(points.lowerFront)
            q=f.low*arm(pivot,h.lowerRear,h.lowerBall,points.lowerFront,points.lowerRear,points.lowerBall)
        case .upright:
            pivot=h.lowerBall; target=reflect(f.bottom)
            q=f.upright*aim(h.upperBall-h.lowerBall,points.upperBall-points.lowerBall)
        case .rack: pivot=h.rack; target=reflect(f.tie); q=simd_quatd(real:1,imag:.zero)
        case .tieRod, .tieRodOuter:
            let outer = group.member == .tieRodOuter
            pivot = outer ? h.steeringArm : h.rack
            target = outer ? reflect(f.steer) : reflect(f.tie)
            q = aim(h.steeringArm-h.rack,f.steer-f.tie)
        case .pushrod: pivot=h.pushrodFoot; target=reflect(f.foot); q=aim(h.rockerInput-pivot,f.input-f.foot)
        case .rocker:
            pivot=h.rocker; target=reflect(points.rocker)
            q=f.rocker*aim(h.rockerInput-h.rocker,points.rockerInput-points.rocker)
        case .damperCylinder, .damperPiston:
            let stationary = group.member == .damperCylinder
            pivot = stationary ? h.damperMount : h.damperEye
            target = stationary ? reflect(points.damperMount) : reflect(f.eye)
            q = aim(h.damperEye-h.damperMount,f.eye-points.damperMount)
        }
        // Rotation axes are pseudovectors under reflection across the YZ plane.
        let axis = simd_length(q.imag) < 1e-12 ? yAxis : reflect(simd_normalize(q.imag))*sign
        return MotorDrive.Motion(pivot:reflect(pivot),axis:axis,angle:q.angle,translation:target-reflect(pivot),carrierPivot:nil)
    }

    public func sweep(travel:Double = 25, rack:Double = 0, count:Int = 41, speed:Double = 0) throws -> [Sample] {
        guard (3...201).contains(count), (0.01...500).contains(travel) else {
            throw SketchError.invalid("Choose 3–201 samples over 0.01–500 mm of bump and droop.")
        }
        try validate()
        guard abs(rack) <= 500, abs(speed) <= 1e5 else {
            throw SketchError.invalid("Use rack inputs within ±500 mm and a wheel speed within ±100,000 mm/s.")
        }
        let prep = Prepared(points)
        let baseZero = try prep.armBase(lower: 0)
        let baseStep = try prep.armBase(lower: Self.step)
        let right = try (prep.kinematics(from: baseZero, rack: rack, rackPoint: prep.h.rack, tieLen2: prep.tieRodLen2),
                         prep.kinematics(from: baseStep, rack: rack, rackPoint: prep.h.rack, tieLen2: prep.tieRodLen2))
        let left = try rack == 0 ? right : (
            prep.kinematics(from: baseZero, rack: -rack, rackPoint: prep.h.rack, tieLen2: prep.tieRodLen2),
            prep.kinematics(from: baseStep, rack: -rack, rackPoint: prep.h.rack, tieLen2: prep.tieRodLen2)
        )
        // Check neutral pushrod/damper feasibility once (matches eager frame(lower:0/step)).
        try prep.checkPushrodDamper(low: baseZero.low)
        try prep.checkPushrodDamper(low: baseStep.low)
        if count < 16 && rack == 0 {
            return try (0..<count).map { i in
                try Task.checkCancellation()
                let dz = travel * (2*Double(i)/Double(count-1)-1)
                let a = try solve(side:1, travel:dz, rack:rack, speed:speed, prepared:prep, initial:right).1
                let b = a.reflected
                return Sample(positive:a, negative:b)
            }
        }
        let slots = OSAllocatedUnfairLock(initialState: Array<Result<Sample, Error>?>(repeating: nil, count: count))
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let study = self
        DispatchQueue.concurrentPerform(iterations: count) { i in
            if cancelled.withLock({ $0 }) || Task.isCancelled {
                cancelled.withLock { $0 = true }
                return
            }
            let outcome = Result<Sample, Error> {
                let dz = travel * (2 * Double(i) / Double(count - 1) - 1)
                let a = try study.solve(side: 1, travel: dz, rack: rack, speed: speed, prepared: prep, initial: right).1
                let b = try rack == 0 ? a.reflected : study.solve(side: -1, travel: dz, rack: rack, speed: speed, prepared: prep, initial: left).1
                return Sample(positive: a, negative: b)
            }
            slots.withLock { $0[i] = outcome }
        }
        if cancelled.withLock({ $0 }) || Task.isCancelled { throw CancellationError() }
        return try slots.withLock { results in try results.map { try $0!.get() } }
    }

    public struct Candidate: Encodable, Sendable {
        public let rack:P
        public let peakToeChangeDegrees, minimumGapMM:Double
    }
    public struct Search: Encodable, Sendable {
        public let baseline: Candidate?
        public let evaluated, unreachable, clearanceRejected: Int
        public let best: [Candidate]
    }

    /// Optimize signed rack height and fore/aft location, holding both wheel
    /// hardpoint sets fixed and resizing the tie rods at the straight-ahead pose.
    public func optimize(travel:Double = 25, rack:Double = 0, count:Int = 21, rangeY:Double = 15,
                         rangeZ:Double = 15, divisions:Int = 7, keep:Int = 5) throws -> Search {
        try validate()
        guard (1...20).contains(keep), (3...21).contains(divisions), !divisions.isMultiple(of:2),
              (0...500).contains(rangeY), (0...500).contains(rangeZ), rangeY+rangeZ > 0,
              (3...101).contains(count), (0.01...500).contains(travel), abs(rack) <= 500 else {
            throw SketchError.invalid("Use 1–20 results, 3–21 odd grid divisions, 3–101 samples, and nonzero search bounds up to 500 mm.")
        }
        func offsets(_ half:Double) -> [Double] {
            if half == 0 { return [0] }
            return (0..<divisions).map { half * (2*Double($0)/Double(divisions-1)-1) }
        }
        // Precompute shared non-rack geometry once for all grid candidates.
        let prep = Prepared(points)
        let baseZero = try prep.armBase(lower: 0)
        let baseStep = try? prep.armBase(lower: Self.step)
        let pushrodStepOK = baseStep.flatMap { try? prep.checkPushrodDamper(low: $0.low) } != nil
        var unbound = self
        unbound.bindings = []
        unbound.authored = nil
        let ys = offsets(rangeY), zs = offsets(rangeZ)
        let total = ys.count * zs.count
        let travels = (0..<count).map { travel * (2 * Double($0) / Double(count - 1) - 1) }

        enum Outcome: Sendable { case ok(Candidate), fail }
        let slots = OSAllocatedUnfairLock(initialState: Array<Outcome?>(repeating: nil, count: total))
        let cancelled = OSAllocatedUnfairLock(initialState: false)
        let study = unbound
        DispatchQueue.concurrentPerform(iterations: total) { slot in
            if cancelled.withLock({ $0 }) || Task.isCancelled {
                cancelled.withLock { $0 = true }
                return
            }
            let yi = slot / zs.count, zi = slot % zs.count
            let candidateRack = study.points.rack + P(0, ys[yi], zs[zi])
            let outcome: Outcome
            do {
                guard let baseStep, pushrodStepOK, simd_length(candidateRack) < 1e5 else { throw SketchError.invalid("") }
                let tieLen = simd_distance(candidateRack, prep.h.steeringArm)
                guard tieLen > 1e-5 else { throw SketchError.invalid("") }
                let tieLen2 = tieLen * tieLen
                if rack != 0 {
                    // Matches validate()'s neutral frame(lower:0, rack:0) check.
                    _ = try prep.kinematics(from: baseZero, rack: 0, rackPoint: candidateRack, tieLen2: tieLen2)
                }
                let rightInit = try (
                    prep.kinematics(from: baseZero, rack: rack, rackPoint: candidateRack, tieLen2: tieLen2),
                    prep.kinematics(from: baseStep, rack: rack, rackPoint: candidateRack, tieLen2: tieLen2)
                )
                let leftInit = try rack == 0 ? rightInit : (
                    prep.kinematics(from: baseZero, rack: -rack, rackPoint: candidateRack, tieLen2: tieLen2),
                    prep.kinematics(from: baseStep, rack: -rack, rackPoint: candidateRack, tieLen2: tieLen2)
                )
                var posToe = [Double](), negToe = [Double]()
                posToe.reserveCapacity(count)
                if rack != 0 { negToe.reserveCapacity(count) }
                var minGap = Double.infinity
                for i in 0..<count {
                    let a = try study.solveLean(side: 1, travel: travels[i], rack: rack, prepared: prep,
                                                rackPoint: candidateRack, tieLen2: tieLen2, initial: rightInit)
                    posToe.append(a.toe)
                    minGap = min(minGap, a.gap)
                    if rack != 0 {
                        let b = try study.solveLean(side: -1, travel: travels[i], rack: rack, prepared: prep,
                                                    rackPoint: candidateRack, tieLen2: tieLen2, initial: leftInit)
                        negToe.append(b.toe)
                        minGap = min(minGap, b.gap)
                    }
                }
                let zeroPosToe: Double, zeroNegToe: Double
                if count.isMultiple(of: 2) {
                    let zPos = try study.solveLean(side: 1, travel: 0, rack: rack, prepared: prep,
                                                   rackPoint: candidateRack, tieLen2: tieLen2, initial: rightInit)
                    zeroPosToe = zPos.toe
                    minGap = min(minGap, zPos.gap)
                    if rack != 0 {
                        let zNeg = try study.solveLean(side: -1, travel: 0, rack: rack, prepared: prep,
                                                       rackPoint: candidateRack, tieLen2: tieLen2, initial: leftInit)
                        zeroNegToe = zNeg.toe
                        minGap = min(minGap, zNeg.gap)
                    } else {
                        zeroNegToe = zeroPosToe
                    }
                } else {
                    let mid = count / 2
                    zeroPosToe = posToe[mid]
                    zeroNegToe = rack == 0 ? zeroPosToe : negToe[mid]
                }
                var peak = 0.0
                if rack == 0 {
                    for t in posToe { peak = max(peak, abs(t - zeroPosToe)) }
                } else {
                    for i in 0..<count {
                        peak = max(peak, abs(posToe[i] - zeroPosToe), abs(negToe[i] - zeroNegToe))
                    }
                }
                outcome = .ok(Candidate(rack: candidateRack, peakToeChangeDegrees: peak, minimumGapMM: minGap))
            } catch {
                outcome = .fail
            }
            slots.withLock { $0[slot] = outcome }
        }
        if cancelled.withLock({ $0 }) || Task.isCancelled { throw CancellationError() }

        var best = [Candidate](), fail = 0, clearance = 0
        var baseline: Candidate?
        let outcomes = slots.withLock { $0 }
        for slot in 0..<total {
            let yi = slot / zs.count, zi = slot % zs.count
            switch outcomes[slot]! {
            case .ok(let result):
                if ys[yi] == 0, zs[zi] == 0 { baseline = result }
                if result.minimumGapMM >= setup.minimumGap { best.append(result) } else { clearance += 1 }
            case .fail:
                fail += 1
            }
        }
        best.sort {
            if $0.peakToeChangeDegrees != $1.peakToeChangeDegrees { return $0.peakToeChangeDegrees < $1.peakToeChangeDegrees }
            return simd_distance_squared(points.rack,$0.rack) < simd_distance_squared(points.rack,$1.rack)
        }
        return Search(baseline:baseline,evaluated:total,unreachable:fail,clearanceRejected:clearance,best:Array(best.prefix(keep)))
    }
}

// MARK: - Continuous rigid-body clearance
extension SuspensionStudy {
    public struct ContactProbe: Encodable, Sendable {
        public let travelMM, positiveMM, negativeMM, gapMM, overlapMM3: Double
        public let firstPoint, secondPoint: P
    }
    public struct ContinuousClearance: Encodable, Sendable {
        public enum Status: String, Encodable, Sendable { case clear, contact, unresolved }
        public let status: Status
        public let bodyIDs: [CADID]
        public let clearanceMM: Double
        public let probes, certifiedIntervals: Int
        public let fromMM, toMM: Double
        /// The path before this value is certified. Nil when no interval was excluded.
        public let clearThroughMM: Double?
        public let hit, closestProbe: ContactProbe?
        public let reason: String?
    }

    /// Bound angular deviation of a rigid link swinging on a circle. The opposite
    /// joint can move within a ball of radius drift. Half the difference of
    /// squared lengths with this joint held fixed is a(1-cos t) - b sin t.
    /// Find a symmetric interval where its boundary exceeds the perturbation.
    /// The branch nearest neutral stays unique unless the neutral b changes sign.
    private func arcLimit(start: P, center: P, axis: P, at joint: P, end: P, drift: Double) -> Double? {
        let r = joint - center - axis * simd_dot(joint - center, axis)
        let d = end - joint + r
        let a = abs(simd_dot(d,r)), b = abs(simd_dot(d,simd_cross(axis,r)))
        let radius = simd_length(r), length = simd_distance(joint,end)
        let magnitude = hypot(a,b)
        let neutral = abs(simd_dot(end - center,simd_cross(axis,start - center)))
        let perturbation = drift * (length + drift/2) + max(1e-8, 1e-10 * (magnitude + length*length))
        guard neutral > radius*drift + 1e-8, a + perturbation < magnitude else { return nil }
        let angle = asin((a + perturbation)/magnitude) - atan2(a,b) + 1e-10
        guard angle > 0, angle < atan2(b,a) else { return nil }
        return angle
    }

    /// Rotation from one direction to another uses the normalized bisector.
    /// A ball perturbation subtends asin(radius / distance) on the unit sphere.
    private func aimLimit(_ source: P, _ target: P, drift: Double, rigid: Bool = true) -> Double? {
        let length = simd_length(target)
        guard length > drift, simd_length(source) > 1e-6 else { return nil }
        let delta = (rigid ? 1.0 : 2.0) * drift / length
        let sum = simd_length(simd_normalize(source) + simd_normalize(target))
        guard sum > delta + 1e-6 else { return nil }
        return 2 * asin(delta / sum) + 1e-10
    }

    /// Maximum displacement from this solved frame anywhere in ±swing of
    /// the lower pivot. Each link's angular bound propagates to its children.
    private func motionLimit(_ member: Member, frame f: Frame, swing: Double, radius: Double) -> Double? {
        let h = points, ref = authored ?? h
        func reach(_ point: P, _ origin: P, _ axis: P) -> Double {
            simd_length(simd_cross(axis,point-origin))
        }
        if member == .rack { return 0 }
        if member == .lower { return swing * radius }
        let low = simd_normalize(h.lowerRear-h.lowerFront)
        switch member {
        case .pushrod, .rocker, .damperCylinder, .damperPiston:
            let foot = swing * reach(h.pushrodFoot,h.lowerFront,low)
            guard let rocker = arcLimit(start:h.rockerInput,center:h.rocker,axis:yAxis,at:f.input,end:f.foot,drift:foot) else { return nil }
            if member == .rocker { return rocker * radius }
            if member == .pushrod {
                let input = rocker * reach(h.rockerInput,h.rocker,yAxis)
                guard let turn = aimLimit(ref.rockerInput-ref.pushrodFoot,f.input-f.foot,drift:input+foot) else { return nil }
                return foot + turn * radius
            }
            let eye = rocker * reach(h.damperEye,h.rocker,yAxis)
            guard let turn = aimLimit(ref.damperEye-ref.damperMount,f.eye-h.damperMount,drift:eye,rigid:false) else { return nil }
            return (member == .damperPiston ? eye : 0) + turn * radius
        default:
            let bottom = swing * reach(h.lowerBall,h.lowerFront,low)
            let high = simd_normalize(h.upperRear-h.upperFront)
            guard let upper = arcLimit(start:h.upperBall,center:h.upperFront,axis:high,at:f.top,end:f.bottom,drift:bottom) else { return nil }
            if member == .upper { return upper * radius }
            let top = upper * reach(h.upperBall,h.upperFront,high)
            let king = h.upperBall-h.lowerBall
            guard let tilt = aimLimit(king,f.top-f.bottom,drift:top+bottom) else { return nil }
            // In the un-tilted kingpin frame the steering arm turns on a
            // fixed circle, while the rack endpoint moves with the frame.
            let axis = simd_normalize(king)
            let inverse = simd_quatd(from:axis,to:simd_normalize(f.top-f.bottom)).inverse
            let arm = h.steeringArm-h.lowerBall
            let drift = bottom + tilt * simd_distance(f.tie,f.bottom)
            guard let steer = arcLimit(start:arm,center:.zero,axis:axis,at:inverse.act(f.steer-f.bottom),
                                       end:inverse.act(f.tie-f.bottom),drift:drift) else { return nil }
            if member == .upright { return bottom + (tilt + steer) * radius }
            let end = bottom + tilt * simd_length(arm) + steer * simd_length(simd_cross(axis,arm))
            guard let twist = aimLimit(ref.steeringArm-ref.rack,f.steer-f.tie,drift:end) else { return nil }
            return (member == .tieRodOuter ? end : 0) + twist * radius
        }
    }

    /// Each travel key solves wheel height. Between keys, both lower-arm
    /// angles advance linearly and the complete linkage closes analytically.
    /// A small or ill-conditioned interval is never accepted on sample count.
    public func continuousClearance(between first: EvaluatedBody, and second: EvaluatedBody,
                                    using geometry: GeometryService, travel: Double = 25, rack: Double = 0,
                                    count: Int = 21, clearanceMM: Double = 0, budget: Int = 150) async throws -> ContinuousClearance {
        try validate()
        guard first.id != second.id, (3...41).contains(count), (3...1000).contains(budget),
              (0...100_000).contains(clearanceMM), (0.01...500).contains(travel), abs(rack) <= 500 else {
            throw SketchError.invalid("Choose two bodies, 3–41 keys, 3–1000 probes, 0–100000 mm clearance and travel within 0.01–500 mm.")
        }
        let bodies = [first,second]
        let groups = bodies.map { b in bindings.first { $0.bodies.contains(b.id) } }
        let axis = simd_normalize(points.lowerRear-points.lowerFront)
        struct Key {
            let z, right, left: Double
        }
        let keys = try (0..<count).map { i -> Key in
            let z = travel * (2*Double(i)/Double(count-1)-1)
            func angle(_ side: Int) throws -> Double {
                let q = try solve(side:side,travel:z,rack:rack,speed:0).0.low
                return 2 * atan2(simd_dot(q.imag,axis),q.real)
            }
            return try Key(z:z, right:angle(1), left:angle(-1))
        }
        var pending = Array(zip(keys,keys.dropFirst()).reversed())
        // Probe both endpoints explicitly. A grazing touch can occur exactly
        // at a travel limit even when all interior samples are separated.
        pending.append((keys[count-1],keys[count-1]))
        pending.append((keys[0],keys[0]))
        var probes = 0, certified = 0
        var clear: Double?, hit: ContactProbe?, closest: ContactProbe?
        func report(_ reason: String? = nil) -> ContinuousClearance {
            ContinuousClearance(status:hit != nil ? .contact : reason == nil ? .clear : .unresolved,
                bodyIDs:[first.id,second.id],clearanceMM:clearanceMM,probes:probes,certifiedIntervals:certified,
                fromMM:-travel,toMM:travel,clearThroughMM:clear,hit:hit,closestProbe:closest,reason:reason)
        }
        while let (a,b) = pending.popLast() {
            try Task.checkCancellation()
            if let hit, hit.travelMM - a.z <= 0.001 { return report() }
            guard probes < budget else { return report("Probe budget reached. Increase the budget or reduce travel.") }
            let key = Key(z:(a.z+b.z)/2, right:(a.right+b.right)/2, left:(a.left+b.left)/2)
            let right = try frame(lower:key.right,rack:rack)
            let left = try frame(lower:key.left,rack:-rack)
            var motion = [CADID:MotorDrive.Motion]()
            var bound = 0.0
            for i in bodies.indices {
                guard let group = groups[i] else { continue }
                let current = group.side > 0 ? right : left
                let value = transform(group,at:current)
                motion[bodies[i].id] = value
                let p = bodies[i].scene.properties
                let radius = simd_length(simd_max(simd_abs(p.minimum-value.pivot), simd_abs(p.maximum-value.pivot)))
                let range = group.side > 0 ? b.right-a.right : b.left-a.left
                bound += motionLimit(group.member,frame:current,swing:abs(range)/2 + 1e-12,radius:radius) ?? .infinity
            }
            let gap = try await geometry.clearance(between:first,and:second,in:motion)
            probes += 1
            let sample = ContactProbe(travelMM:key.z,positiveMM:right.wheel.z-points.wheelCenter.z,
                negativeMM:left.wheel.z-points.wheelCenter.z,gapMM:gap.distance,overlapMM3:gap.overlapVolume,
                firstPoint:gap.firstPoint,secondPoint:gap.secondPoint)
            if gap.distance < (closest?.gapMM ?? .infinity) { closest = sample }
            let reached = gap.distance <= clearanceMM || gap.overlapVolume > 0
            if a.z == b.z {
                if reached { hit = sample }
                if groups[0]?.member == groups[1]?.member && groups[0]?.side == groups[1]?.side {
                    if !reached && gap.distance > clearanceMM + 1e-6 {
                        certified = count-1
                        clear = travel
                        return report()
                    }
                }
                continue
            }
            if reached {
                hit = sample
            } else if gap.distance > clearanceMM + bound + 1e-6 {
                certified += 1
                clear = b.z
                continue
            } else {
                pending.append((key,b))
            }
            if b.z-a.z <= 1e-5 { return report(hit == nil ? "Possible grazing contact within travel resolution." : nil) }
            pending.append((a,key))
        }
        return report()
    }
}
