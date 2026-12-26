import Foundation
import MacCadSketch
import simd

/// MOD-147. Inputs in mm or degrees, dynamics in SI. A transport is the
/// output displacement (mm or degrees) per motor revolution, after gearing.
public struct Experience: Codable, Equatable, Sendable {
    public struct Motor: Codable, Equatable, Sendable {
        public var resistance = 8.0, inductance = 0.01, ke = 0.02
        public var inertia = 1e-6, drag = 1e-5, load = 0.0
        public init() {}
        public func validate() throws {
            guard (0.001...1e5).contains(resistance), (1e-9...10).contains(inductance),
                  (1e-6...100).contains(ke), (1e-12...100).contains(inertia),
                  (0...100).contains(drag), (0...100).contains(load) else {
                throw ModelInputError("Check winding resistance, inductance, motor constant, inertia and drag.")
            }
        }
    }

    public struct Reading: Codable, Equatable, Sendable {
        public let label: String
        public let speed, volts, predicted, drag: Double
    }

    public struct Axis: Codable, Equatable, Sendable {
        public var joint: Int
        public var lower, upper, inertia: Double
        public var start, speed, load, friction, damping, spring, neutral, bounce: Double?
        public var motor: Motor?
        public var travel, volts, sensor: Double?
        public var control: Controller?
        public var disturbance: Disturbance?
        public var proximity: Double?
        public var locked: Bool?
        public var readings: [Reading]?
        public init(joint: Int, lower: Double, upper: Double, inertia: Double) {
            self.joint = joint; self.lower = lower; self.upper = upper; self.inertia = inertia
        }
        public mutating func calibrate(label: String, speed measured: Double, linear: Bool, gravity: Double) throws {
            guard let m = motor, let travel, let volts, control == nil, locked != true, disturbance == nil,
                  (spring ?? 0) == 0, (readings?.count ?? 0) < 32,
                  !label.isEmpty, label.count <= 80, abs(measured) >= 1e-6, abs(measured) <= 1e6 else {
                throw ModelInputError("Record a nonzero steady speed on a free motorized axis at constant voltage without a spring or disturbance. Keep up to 32 labeled readings.")
            }
            let unit = linear ? 0.001 : Double.pi / 180
            let ratio = 2 * Double.pi / (travel * unit)
            let drive = m.ke * ratio * volts / m.resistance + (load ?? 0) + inertia * gravity - copysign(friction ?? 0, measured)
            let drag = (m.drag + m.load + m.ke * m.ke / m.resistance) * ratio * ratio
            let predicted = drive / ((drag + (damping ?? 0)) * unit)
            let inferred = drive / (measured * unit) - drag
            guard (0...1e6).contains(inferred) else {
                throw ModelInputError("That speed would require invalid drag. Check load, direction, voltage and transmission.")
            }
            var history = readings ?? []
            history.append(Reading(label: label, speed: measured, volts: volts, predicted: predicted, drag: inferred))
            readings = history
            damping = inferred
        }
    }

    public struct Cue: Codable, Equatable, Sendable {
        public var time: Double
        public var joint: Int
        public var volts: Double
        public init(time: Double, joint: Int, volts: Double) {
            self.time = time; self.joint = joint; self.volts = volts
        }
    }
    public struct Follower: Codable, Equatable, Sendable {
        public var joint, driver: Int
        public var gain: Double
    }
    public struct Contact: Codable, Equatable, Sendable {
        public var left, right: Int
        public var gapMM, bounce: Double
        public init(left: Int, right: Int, gapMM: Double, bounce: Double) {
            self.left = left; self.right = right; self.gapMM = gapMM; self.bounce = bounce
        }
    }
    public struct Lead: Codable, Equatable, Sendable {
        public var joint: Int
        public var anchor, tip: SIMD3<Double>
        public var lengthMM: Double
    }
    public var seconds: Double
    public var axes: [Axis]
    public var gravity: Double?
    public var cues: [Cue]?
    public var followers: [Follower]?
    public var contacts: [Contact]?
    public var lead: Lead?
    public var cameraJoint: Int?
    public init(seconds: Double, axes: [Axis]) { self.seconds = seconds; self.axes = axes }

    public func validate(_ rig: CompoundMotion) throws {
        guard (0.001...60).contains(seconds), (1...12).contains(axes.count),
              abs(gravity ?? 0) <= 100, rig.flexibleMotion == nil, rig.machine == nil, rig.writingBank == nil,
              rig.roseEngine == nil, rig.toolroom == nil, rig.mechanicalScore == nil,
              (cues?.count ?? 0) <= 128, (followers?.count ?? 0) <= 128, (contacts?.count ?? 0) <= 6 else {
            throw ModelInputError("Use 1–12 axes, up to 60 seconds and an ordinary compound motion rig.")
        }
        var used = Set<Int>()
        for a in axes {
            guard rig.joints.indices.contains(a.joint), used.insert(a.joint).inserted,
                  (-1e6...1e6).contains(a.lower), (a.lower...1e6).contains(a.upper), a.lower < a.upper,
                  (a.lower...a.upper).contains(a.start ?? 0), abs(a.speed ?? 0) <= 1e6,
                  (1e-9...1e6).contains(a.inertia), abs(a.load ?? 0) <= 1e6,
                  (0...1e6).contains(a.friction ?? 0), (0...1e6).contains(a.damping ?? 0),
                  (0...1e6).contains(a.spring ?? 0), abs(a.neutral ?? 0) <= 1e6,
                  (0...1).contains(a.bounce ?? 0), (a.readings?.count ?? 0) <= 32,
                  a.readings?.allSatisfy({ !$0.label.isEmpty && $0.label.count <= 80 && (0...1e6).contains($0.drag) }) ?? true else {
                throw ModelInputError("Each axis needs a distinct joint, positive inertia, ordered stops and a start within travel.")
            }
            if let m = a.motor {
                try m.validate()
                guard (0.001...1e6).contains(a.travel ?? 0), abs(a.volts ?? 0) <= 1000,
                      a.sensor.map({ (a.lower...a.upper).contains($0) && $0 != (a.start ?? 0) }) ?? true else {
                    throw ModelInputError("Use positive travel per motor turn, up to 1000 V and a sensor away from the start.")
                }
            } else if a.travel != nil || a.volts != nil || a.sensor != nil {
                throw ModelInputError("Set a motor before configuring a drive or its cutoff switch.")
            }
        }
        var t = 0.0
        for c in cues ?? [] {
            guard (t...seconds).contains(c.time), abs(c.volts) <= 1000, axes.contains(where: { $0.joint == c.joint && $0.motor != nil }) else {
                throw ModelInputError("Sequence motor commands in time order, within the run.")
            }
            t = c.time
        }
        for f in followers ?? [] {
            guard axes.contains(where: { $0.joint == f.driver }), rig.joints.indices.contains(f.joint),
                  used.insert(f.joint).inserted, abs(f.gain) <= 1e5 else { throw ModelInputError("Choose a separate follower and a driven axis.") }
        }
        try validateFeedback(rig, used: &used)
        var paired = Set<Int>()
        for c in contacts ?? [] {
            guard let l = axes.first(where: { $0.joint == c.left }), let r = axes.first(where: { $0.joint == c.right }),
                  l.locked != true, r.locked != true, (l.disturbance?.amplitude ?? 0) == 0, (r.disturbance?.amplitude ?? 0) == 0,
                  paired.insert(c.left).inserted, paired.insert(c.right).inserted,
                  (0...1e6).contains(c.gapMM), (0...1).contains(c.bounce), l.lower <= r.lower + c.gapMM,
                  r.upper + c.gapMM >= l.upper, (l.start ?? 0) <= c.gapMM + (r.start ?? 0) else {
                throw ModelInputError("Choose disjoint unlocked slides on a common fixed base with compatible end stops and a nonnegative rest gap.")
            }
            let a = rig.joints[l.joint], b = rig.joints[r.joint]
            guard a.linear && b.linear && a.parent == b.parent && simd_dot(simd_normalize(a.axis),simd_normalize(b.axis)) > 0.999999 else {
                throw ModelInputError("Contact requires two slides along the same direction in the same frame.")
            }
        }
        if let lead {
            guard used.contains(lead.joint), (0.001...1e6).contains(lead.lengthMM), simd_length(lead.anchor) < 1e6,
                  simd_length(lead.tip) < 1e6 else { throw ModelInputError("Choose a moving cable termination and available length.") }
        }
        if let cameraJoint, !used.contains(cameraJoint) { throw ModelInputError("Mount the camera on a moving joint.") }
    }
}

extension Experience {
    public struct State: Codable, Equatable, Sendable {
        public let joint: Int
        public var position, velocity, currentA, volts, motorRPM: Double
        public var tripped, stopped: Bool
        public var feedback: Feedback?
    }
    public struct Frame: Codable, Equatable, Sendable {
        public let time: Double
        public let states: [State]
        public let cableSlackMM: Double?
        /// Shortest angle between the composed mount orientation and its rest pose.
        public var mountDegrees: Double?
    }
    public struct Event: Codable, Equatable, Sendable {
        public let time: Double
        public let joint: Int
        public let reason: String
    }
    public struct Run: Codable, Equatable, Sendable {
        public var frames: [Frame] = []
        public var events: [Event] = []
        public var peakAmps = 0.0, suppliedJ = 0.0, heatJ = 0.0
        public var minimumSlackMM: Double?
        public var mountRMS: Double?
        public var contactCount = 0
        public func at(_ fraction: Double) -> Frame {
            frames[Int((min(1,max(0,fraction)) * Double(frames.count-1)).rounded())]
        }
    }
    public func pose(_ states: [State], in rig: CompoundMotion) -> [CADID:MotorDrive.Motion] {
        frame(states, in: rig).byBody
    }
    public func frame(_ states: [State], in rig: CompoundMotion) -> CompoundMotion.Frame {
        var positions = [Int:Double]()
        for s in states { positions[s.joint] = s.position }
        for f in followers ?? [] { positions[f.joint] = (positions[f.driver] ?? 0) * f.gain }
        for s in states {
            guard let base = s.feedback?.base, let axis = axes.first(where: { $0.joint == s.joint }),
                  let disturbance = axis.disturbance else { continue }
            if let joint = disturbance.baseJoint { positions[joint] = base }
            else { positions[s.joint] = s.position + base }
        }
        return rig.frame(.zero, positions: positions)
    }

    private struct Moving {
        let a: Axis
        let unit, ratio, unloaded, gravity, gravityRate: Double
        var mass: Double
        var servo = Servo(), base = Base()
        var x, v, voltage: Double
        var current = 0.0, tripped = false, stopped = false
        init(_ axis: Axis, joint: CompoundMotion.Joint, g: Double) {
            a = axis
            unit = joint.linear ? 0.001 : .pi/180
            ratio = axis.motor == nil ? 0 : (2 * .pi / (unit * (axis.travel ?? 1)))
            unloaded = axis.inertia + (axis.motor?.inertia ?? 0) * ratio * ratio
            mass = unloaded
            gravityRate = joint.linear ? g * simd_normalize(joint.axis).z : 0
            gravity = joint.linear ? axis.inertia * g * simd_normalize(joint.axis).z : 0
            x = (axis.start ?? 0) * unit
            v = axis.locked == true ? 0 : (axis.speed ?? 0) * unit
            voltage = axis.locked == true ? 0 : axis.volts ?? 0
            if let d = axis.disturbance { base = d.motion(0) }
            if let c = axis.control, axis.locked != true {
                voltage = servo.drive(c,time:0,h:0,position:x / unit + base.position,velocity:v / unit + base.velocity)
            }
        }
        var state: State {
            State(joint: a.joint, position: x / unit, velocity: v / unit, currentA: current,
                  volts: voltage, motorRPM: v * ratio * 30 / .pi, tripped: tripped, stopped: stopped)
        }
        func feedback(_ s: State, at time: Double) -> Feedback? {
            guard a.control != nil || a.disturbance != nil || a.proximity != nil || a.locked == true else { return nil }
            let b = a.disturbance?.motion(time) ?? Base()
            let position = s.position + b.position, velocity = s.velocity + b.velocity
            let target = a.control?.demand(time) ?? 0
            let distance = min(s.position - a.lower, a.upper - s.position)
            let load = a.disturbance.flatMap { $0.active(time) ? $0 : nil }
            let motor = ratio * (a.motor?.ke ?? 0) * s.currentA
            let force = gravity + (load?.payload ?? 0) * gravityRate + (a.load ?? 0) + (load?.force ?? 0) + motor
            return Feedback(base:b.position,position:position,velocity:velocity,acceleration:servo.acceleration,
                            encoder:s.position,force:force,target:target,error:target - (a.control?.mode == "velocity" ? velocity : position),
                            near:a.proximity.map { distance <= $0 } ?? false,limit:s.tripped || distance <= 1e-9,
                            saturated:a.control.map { abs(s.volts) >= $0.limitV } ?? false)
        }
        mutating func step(_ h: Double, from start: Double, to time: Double, _ result: inout Run) throws {
            let oldRate = v / unit + base.velocity
            if let c = a.control, !tripped, a.locked != true {
                voltage = servo.drive(c,time:start,h:h,position:x / unit + base.position,velocity:oldRate)
            }
            // A passive spring needs a centered step. Backward Euler would
            // attribute numerical dissipation to the damper during trace fits.
            let centered = a.motor == nil && (a.spring ?? 0) > 0 && (a.friction ?? 0) == 0 && a.disturbance != nil
            var external = 0.0, correction = 0.0
            if let d = a.disturbance {
                let loaded = d.active(start)
                let payload = loaded ? d.payload ?? 0 : 0
                mass = unloaded + payload
                // Only the translated/rotated payload feels base acceleration.
                // Motor speed is relative to the bearing, so rotor inertia is excluded here.
                let next = d.motion(time)
                external = (loaded ? d.force ?? 0 : 0) + payload * gravityRate
                    - (a.inertia + payload) * unit * (next.velocity - base.velocity) / h
                // Use the exact base displacement, not h * terminal base speed.
                // Otherwise even a free mass picks up a spurious vibration.
                let rate = centered ? (base.velocity + next.velocity) / 2 : next.velocity
                correction = (a.inertia + payload) / mass * unit * (h * rate - (next.position - base.position))
                base = next
            }
            if a.locked == true {
                servo.acceleration = (base.velocity - oldRate) / h
                return
            }
            // Backward Euler. Eliminate armature current before solving for speed.
            let k = a.spring ?? 0
            var rhs = mass * v / h + gravity + (a.load ?? 0) - k * (x - (a.neutral ?? 0) * unit)
            let weight = centered ? 0.5 : 1.0
            let resistance = (a.damping ?? 0) + k * h * weight
            rhs += external - k * correction * weight
            if centered { rhs -= resistance * v * 0.5 }
            var lhs = mass / h + resistance * weight
            var source = 0.0, coupling = 0.0
            if let m = a.motor {
                let l = m.inductance / h
                source = (voltage + l * current) / (m.resistance + l)
                coupling = m.ke * ratio / (m.resistance + l)
                rhs += ratio * m.ke * source
                lhs += ratio * ratio * (m.drag + m.load) + m.ke * ratio * coupling
            }
            let previous = v
            v = copysign(max(0,abs(rhs) - (a.friction ?? 0)),rhs) / lhs
            if v != 0 || (a.friction ?? 0) == 0 { x += h * (centered ? 0.5 * (previous + v) : v) + correction }
            if let sensor = a.sensor, !tripped,
               (sensor > (a.start ?? 0) ? x >= sensor * unit : x <= sensor * unit) {
                tripped = true
                result.record(time,a.joint,"sensor")
            }
            let outward = x <= a.lower * unit && v < 0 || x >= a.upper * unit && v > 0
            let hit = outward || x < a.lower * unit || x > a.upper * unit
            if hit {
                x = min(a.upper * unit,max(a.lower * unit,x))
                if outward { v *= -(a.bounce ?? 0) }
                if !stopped { result.record(time,a.joint,"endStop") }
            }
            stopped = hit
            servo.acceleration = (v / unit + base.velocity - oldRate) / h
            if let m = a.motor {
                current = source - coupling * v
                result.peakAmps = max(result.peakAmps,abs(current))
                result.suppliedJ += max(0,voltage * current) * h
                result.heatJ += m.resistance * current * current * h
            }
            if tripped { voltage = 0 }
            guard abs(v / unit) <= 1e8, abs(current) <= 1e7 else {
                throw ModelInputError("Motion exceeds the supported speed or current. Check units, inertia and applied loads.")
            }
        }
    }

    public func simulate(in rig: CompoundMotion, samples: Int = 241) throws -> Run {
        guard (2...3601).contains(samples) else { throw ModelInputError("Request 2–3601 frames.") }
        return try simulate(in:rig,at:(0..<samples).map { $0 == samples - 1 ? seconds : seconds * Double($0) / Double(samples - 1) })
    }

    /// Compare an irregular trace without resampling the measurements or
    /// altering the solver clock. Integrate from zero to the final sample.
    public func simulate(in rig: CompoundMotion, at times: [Double]) throws -> Run {
        try validate(rig)
        guard (2...3601).contains(times.count), let first = times.first, let end = times.last,
              first >= 0, end <= seconds, zip(times,times.dropFirst()).allSatisfy({ $0 < $1 }) else {
            throw ModelInputError("Use 2–3601 strictly increasing timestamps within the run.")
        }
        var moving = axes.map { Moving($0, joint: rig.joints[$0.joint], g: gravity ?? 0) }
        let indices = Dictionary(uniqueKeysWithValues: axes.enumerated().map { ($0.element.joint, $0.offset) })
        let pairs = (contacts ?? []).map { (indices[$0.left]!,indices[$0.right]!,$0) }
        let cameraBody = cameraJoint.flatMap { rig.joints[$0].bodies.first }
        let measuring = try (lead != nil || cameraBody != nil) ? rig.measuring(lead?.joint, cameraBody == nil ? nil : cameraJoint) : nil
        var mountSum = 0.0
        let commands = cues ?? []
        var boundaries = axes.flatMap { $0.control?.targets?.map(\.time) ?? [] }
        for a in axes {
            if let start = a.disturbance?.startTime { boundaries.append(start) }
            if let end = a.disturbance?.endTime { boundaries.append(end) }
        }
        boundaries.sort(by: >)
        var cue = 0, time = 0.0, result = Run(), touching = Set<Int>()
        result.frames.reserveCapacity(times.count)
        // The instrument sampling rate must not change motor integration,
        // contact impulses or cutoff timing. Interpolate within the last step.
        var previous = [State](), previousTime = 0.0
        for target in times {
            try Task.checkCancellation()
            while true {
                while cue < commands.count && commands[cue].time <= time {
                    let c = commands[cue], index = indices[c.joint]!
                    if !moving[index].tripped, moving[index].a.locked != true { moving[index].voltage = c.volts }
                    cue += 1
                }
                if time >= target { break }
                while let t = boundaries.last, t <= time { boundaries.removeLast() }
                let boundary = cue < commands.count ? commands[cue].time : seconds
                let next = min(boundaries.last ?? end, boundary,time + 0.001,end)
                let h = next - time
                if h < 1e-12 { time = next; continue }
                if next > target {
                    previousTime = time
                    previous = moving.map(\.state)
                }
                for i in moving.indices { try moving[i].step(h,from:time,to:next,&result) }
                time = next
                for (l,r,c) in pairs {
                    var a = moving[l], b = moving[r]
                    let gap = c.gapMM * 0.001
                    let penetration = a.x - b.x - gap
                    guard penetration >= -1e-12 else { touching.remove(l); continue }
                    if touching.insert(l).inserted { result.record(time,c.left,"contact"); result.contactCount += 1 }
                    let left = b.mass / (a.mass + b.mass)
                    let impulse = (1 + c.bounce) * max(0,a.v - b.v)
                    a.v -= left * impulse
                    b.v += (1 - left) * impulse
                    a.servo.acceleration -= left * impulse / (a.unit * h)
                    b.servo.acceleration += (1 - left) * impulse / (b.unit * h)
                    a.x = max(a.a.lower * a.unit, min(b.a.upper * b.unit + gap,a.x - left * penetration))
                    b.x = a.x - gap
                    moving[l] = a; moving[r] = b
                }
            }
            var states = moving.map(\.state)
            if target + 1e-12 < time {
                let f = (target - previousTime) / (time - previousTime)
                for i in states.indices {
                    let b = states[i]
                    var a = previous[i]
                    a.position += f * (b.position - a.position)
                    a.velocity += f * (b.velocity - a.velocity)
                    a.currentA += f * (b.currentA - a.currentA)
                    a.motorRPM += f * (b.motorRPM - a.motorRPM)
                    states[i] = a
                }
            }
            for i in moving.indices {
                states[i].feedback = moving[i].feedback(states[i],at:target)
            }
            var slack: Double?, degrees: Double?
            let motions = measuring.map { pose(states,in:$0) }
            if let cameraBody, let m = motions?[cameraBody] {
                let angle = abs(m.angle.remainder(dividingBy: 2 * .pi)) * 180 / .pi
                degrees = angle
                mountSum += angle * angle
            }
            if let lead, let measuring, let motions {
                let end = try measuring.location(lead.tip,on:lead.joint,in:motions)
                let remaining = lead.lengthMM - simd_length(end - lead.anchor)
                if remaining < 0 && (result.minimumSlackMM ?? 0) >= 0 { result.record(target,lead.joint,"cable") }
                result.minimumSlackMM = min(remaining,result.minimumSlackMM ?? .infinity)
                slack = remaining
            }
            result.frames.append(Frame(time:target,states:states,cableSlackMM:slack,mountDegrees:degrees))
        }
        if cameraBody != nil { result.mountRMS = sqrt(mountSum / Double(result.frames.count)) }
        return result
    }
}

private extension Experience.Run {
    mutating func record(_ time: Double, _ joint: Int, _ reason: String) {
        if events.count < 256 { events.append(.init(time:time,joint:joint,reason:reason)) }
    }
}
