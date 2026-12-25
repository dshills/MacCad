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
        public var readings: [Reading]?
        public init(joint: Int, lower: Double, upper: Double, inertia: Double) {
            self.joint = joint; self.lower = lower; self.upper = upper; self.inertia = inertia
        }
        public mutating func calibrate(label: String, speed measured: Double, linear: Bool, gravity: Double) throws {
            guard let m = motor, let travel, let volts, (spring ?? 0) == 0, (readings?.count ?? 0) < 32,
                  !label.isEmpty, label.count <= 80, abs(measured) >= 1e-6, abs(measured) <= 1e6 else {
                throw ModelInputError("Record a nonzero steady speed on a powered, spring-free axis. Keep up to 32 labeled readings.")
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
        var paired = Set<Int>()
        for c in contacts ?? [] {
            guard let l = axes.first(where: { $0.joint == c.left }), let r = axes.first(where: { $0.joint == c.right }),
                  paired.insert(c.left).inserted, paired.insert(c.right).inserted,
                  (0...1e6).contains(c.gapMM), (0...1).contains(c.bounce), l.lower <= r.lower + c.gapMM,
                  r.upper + c.gapMM >= l.upper, (l.start ?? 0) <= c.gapMM + (r.start ?? 0) else {
                throw ModelInputError("Choose disjoint slide pairs with compatible end stops and a nonnegative rest gap.")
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
    }
    public struct Frame: Codable, Equatable, Sendable {
        public let time: Double
        public let states: [State]
        public let cableSlackMM: Double?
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
        public var contactCount = 0
        public func at(_ fraction: Double) -> Frame {
            frames[Int((min(1,max(0,fraction)) * Double(frames.count-1)).rounded())]
        }
    }
    public func pose(_ states: [State], in rig: CompoundMotion) -> [CADID:MotorDrive.Motion] {
        var positions = [Int:Double]()
        for s in states { positions[s.joint] = s.position }
        for f in followers ?? [] { positions[f.joint] = (positions[f.driver] ?? 0) * f.gain }
        return rig.pose(.zero, positions: positions)
    }

    private struct Moving {
        let a: Axis
        let unit, ratio, mass, gravity: Double
        var x, v, voltage: Double
        var current = 0.0, tripped = false, stopped = false
        init(_ axis: Axis, joint: CompoundMotion.Joint, g: Double) {
            a = axis
            unit = joint.linear ? 0.001 : .pi/180
            ratio = axis.motor == nil ? 0 : (2 * .pi / (unit * (axis.travel ?? 1)))
            mass = axis.inertia + (axis.motor?.inertia ?? 0) * ratio * ratio
            gravity = joint.linear ? axis.inertia * g * simd_normalize(joint.axis).z : 0
            x = (axis.start ?? 0) * unit
            v = (axis.speed ?? 0) * unit
            voltage = axis.volts ?? 0
        }
        var state: State {
            State(joint: a.joint, position: x / unit, velocity: v / unit, currentA: current,
                  volts: voltage, motorRPM: v * ratio * 30 / .pi, tripped: tripped, stopped: stopped)
        }
        mutating func step(_ h: Double, _ time: Double, _ result: inout Run) throws {
            // Backward Euler. Eliminate armature current before solving for speed.
            let k = a.spring ?? 0
            var rhs = mass * v / h + gravity + (a.load ?? 0) - k * (x - (a.neutral ?? 0) * unit)
            var lhs = mass / h + (a.damping ?? 0) + k * h
            var source = 0.0, coupling = 0.0
            if let m = a.motor {
                let l = m.inductance / h
                source = (voltage + l * current) / (m.resistance + l)
                coupling = m.ke * ratio / (m.resistance + l)
                rhs += ratio * m.ke * source
                lhs += ratio * ratio * (m.drag + m.load) + m.ke * ratio * coupling
            }
            v = copysign(max(0,abs(rhs) - (a.friction ?? 0)),rhs) / lhs
            x += h * v
            if let sensor = a.sensor, !tripped,
               (sensor > (a.start ?? 0) ? x >= sensor * unit : x <= sensor * unit) {
                tripped = true
                result.record(time,a.joint,"sensor")
            }
            let hit = x <= a.lower * unit && v < 0 || x >= a.upper * unit && v > 0
            if hit {
                x = min(a.upper * unit,max(a.lower * unit,x))
                v *= -(a.bounce ?? 0)
                if !stopped { result.record(time,a.joint,"endStop") }
            }
            stopped = hit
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
        try validate(rig)
        guard (2...3601).contains(samples) else { throw ModelInputError("Request 2–3601 frames.") }
        var moving = axes.map { Moving($0, joint: rig.joints[$0.joint], g: gravity ?? 0) }
        let indices = Dictionary(uniqueKeysWithValues: axes.enumerated().map { ($0.element.joint, $0.offset) })
        let pairs = (contacts ?? []).map { (indices[$0.left]!,indices[$0.right]!,$0) }
        let commands = cues ?? []
        var cue = 0, time = 0.0, result = Run(), touching = Set<Int>()
        // The instrument sampling rate must not change motor integration,
        // contact impulses or cutoff timing. Interpolate within the last step.
        var previous = [State](), previousTime = 0.0
        for frame in 0..<samples {
            try Task.checkCancellation()
            let target = frame == samples-1 ? seconds : seconds * Double(frame) / Double(samples - 1)
            while true {
                while cue < commands.count && commands[cue].time <= time {
                    let c = commands[cue], index = indices[c.joint]!
                    if !moving[index].tripped { moving[index].voltage = c.volts }
                    cue += 1
                }
                if time >= target { break }
                let boundary = cue < commands.count ? commands[cue].time : seconds
                let next = min(boundary,time + 0.001)
                let h = next - time
                if h < 1e-12 { time = next; continue }
                if next > target {
                    previousTime = time
                    previous = moving.map(\.state)
                }
                time = next
                for i in moving.indices { try moving[i].step(h,time,&result) }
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
            var slack: Double?
            if let lead {
                let joint = rig.joints[lead.joint]
                guard let id = joint.bodies.first, let p = pose(states,in:rig)[id] else {
                    throw ModelInputError("Attach the cable tip to a joint with a body.")
                }
                let rotation = simd_quatd(angle:p.angle,axis:p.axis)
                let end = rotation.act(lead.tip - p.pivot) + p.pivot + p.translation
                let remaining = lead.lengthMM - simd_length(end - lead.anchor)
                if remaining < 0 && (result.minimumSlackMM ?? 0) >= 0 { result.record(target,lead.joint,"cable") }
                result.minimumSlackMM = min(remaining,result.minimumSlackMM ?? .infinity)
                slack = remaining
            }
            result.frames.append(Frame(time:target,states:states,cableSlackMM:slack))
        }
        return result
    }
}

private extension Experience.Run {
    mutating func record(_ time: Double, _ joint: Int, _ reason: String) {
        if events.count < 256 { events.append(.init(time:time,joint:joint,reason:reason)) }
    }
}
