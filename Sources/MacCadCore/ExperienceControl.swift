import Foundation
import MacCadSketch
import simd

// MOD-150. Coordinates and controller gains use mm or degrees and seconds.
// Inertias, forces and torques in the plant remain in SI units.
extension Experience {
    public struct Target: Codable, Equatable, Sendable {
        public var time, target: Double
        public init(time: Double, target: Double) { self.time = time; self.target = target }
    }

    public struct Controller: Codable, Equatable, Sendable {
        public var mode: String
        public var target, kp, ki, kd, limitV: Double
        public var targets: [Target]?
        public init(mode: String = "position", target: Double = 0, kp: Double = 1, ki: Double = 0,
                    kd: Double = 0, limitV: Double = 12) {
            self.mode = mode; self.target = target; self.kp = kp; self.ki = ki; self.kd = kd; self.limitV = limitV
        }

        /// Step commands. The derivative follows measurement to avoid a kick at a target change.
        func demand(_ time: Double) -> Double {
            guard let targets else { return target }
            var low = 0, high = targets.count
            while low < high {
                let mid = (low + high) / 2
                if targets[mid].time <= time { low = mid + 1 } else { high = mid }
            }
            return low > 0 ? targets[low - 1].target : target
        }
    }

    public struct Disturbance: Codable, Equatable, Sendable {
        /// Attach to an otherwise free ancestor or combine with the actuator at the same pivot.
        public var baseJoint: Int?
        public var amplitude, frequencyHz, phaseDegrees: Double?
        /// Applied load in N or N·m and extra inertia in kg or kg·m², active on [startTime,endTime).
        public var force, payload, startTime, endTime: Double?
        public init() {}

        func active(_ time: Double) -> Bool { time >= (startTime ?? 0) && time < (endTime ?? .infinity) }
        func motion(_ time: Double) -> Base {
            guard let amplitude, amplitude != 0 else { return Base() }
            let omega = 2 * Double.pi * (frequencyHz ?? 1)
            let phase = omega * time + (phaseDegrees ?? 0) * Double.pi / 180
            return Base(position: amplitude * sin(phase), velocity: amplitude * omega * cos(phase))
        }
    }

    struct Base {
        var position = 0.0, velocity = 0.0
    }

    public struct Feedback: Codable, Equatable, Sendable {
        /// Encoder is relative to the bearing. Position, rate and acceleration include the moving base.
        public let base, position, velocity, acceleration, encoder, force, target, error: Double
        public let near, limit, saturated: Bool
    }

    /// Each sensor is projected on its joint in the rest assembly. This is a
    /// scalar axis model, not an inference of inertias or full-body dynamics.
    func validateFeedback(_ rig: CompoundMotion, used: inout Set<Int>) throws {
        for a in axes {
            if let proximity = a.proximity, !(0...1e6).contains(proximity) {
                throw ModelInputError("Enter a nonnegative distance to the nearest travel stop.")
            }
            if let c = a.control {
                let keys = c.targets ?? []
                guard a.motor != nil, c.mode == "position" || c.mode == "velocity",
                      abs(c.target) <= 1e6, (0.001...1000).contains(c.limitV),
                      [c.kp,c.ki,c.kd].allSatisfy({ (0...1e6).contains($0) }),
                      keys.count <= 128, keys.allSatisfy({ (0...seconds).contains($0.time) && abs($0.target) <= 1e6 }),
                      zip(keys, keys.dropFirst()).allSatisfy({ $0.time < $1.time }),
                      cues?.contains(where: { $0.joint == a.joint }) != true else {
                    throw ModelInputError("Use position or velocity control on a motor with nonnegative gains, 0.001–1000 V and up to 128 ordered targets. Remove its voltage cues.")
                }
            }
            guard let d = a.disturbance else { continue }
            let start = d.startTime ?? 0, end = d.endTime ?? seconds
            guard abs(d.amplitude ?? 0) <= 1e5, (0...100).contains(d.frequencyHz ?? 1),
                  abs(d.phaseDegrees ?? 0) <= 1e6, abs(d.force ?? 0) <= 1e6,
                  (0...1e6).contains(d.payload ?? 0), start >= 0, end <= seconds, start < end else {
                throw ModelInputError("Use a 0–100 Hz base, nonnegative payload and an ordered load interval within the run.")
            }
            if let index = d.baseJoint {
                let axis = rig.joints[a.joint]
                var parent = axis.parent
                while let p = parent, p > index, rig.joints.indices.contains(p),
                      let next = rig.joints[p].parent, next < p {
                    parent = next
                }
                guard rig.joints.indices.contains(index), index < a.joint, parent == index, used.insert(index).inserted,
                      rig.joints[index].linear == axis.linear,
                      simd_dot(simd_normalize(rig.joints[index].axis),simd_normalize(axis.axis)) > 0.999999 else {
                    throw ModelInputError("Choose an unused ancestor joint of the same kind and direction as the moving axis.")
                }
            }
        }
    }

    /// Feedback is sampled at solver steps even if the requested movie has only two frames.
    struct Servo {
        var integralV = 0.0, acceleration = 0.0, filtered = 0.0
        mutating func drive(_ c: Controller, time: Double, h: Double, position: Double, velocity: Double) -> Double {
            let rate = c.mode == "velocity"
            let error = c.demand(time) - (rate ? velocity : position)
            // Filter the differentiated rate over 10 ms for velocity control.
            filtered += h / (0.01 + h) * (acceleration - filtered)
            let pd = c.kp * error - c.kd * (rate ? filtered : velocity)
            let raw = pd + integralV
            // Integrate toward the supply rail, allowing immediate unwind after a reversal.
            let change = c.ki * error * h
            let allowed = change > 0 ? max(0, c.limitV - raw) : min(0, -c.limitV - raw)
            integralV += change > 0 ? min(change, allowed) : max(change, allowed)
            integralV = min(c.limitV, max(-c.limitV, integralV))
            return min(c.limitV, max(-c.limitV, pd + integralV))
        }
    }
}
