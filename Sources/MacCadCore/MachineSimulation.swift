import Foundation
import os
import MacCadSketch

extension MotorDrive {
    /// All torque and inertia values are reflected to the crank, in SI units.
    public struct Load: Codable, Sendable, Equatable {
        public var torqueNm, resistanceNm, inertiaKgM2: Double
        public init(torqueNm: Double = 1, resistanceNm: Double = 0.1, inertiaKgM2: Double = 0.015) {
            self.torqueNm = torqueNm
            self.resistanceNm = resistanceNm
            self.inertiaKgM2 = inertiaKgM2
        }
        func validate() throws {
            guard (0...1e6).contains(torqueNm), (0...1e6).contains(resistanceNm),
                  (1e-8...1e6).contains(inertiaKgM2) else {
                throw SketchError.invalid("Use positive reflected inertia and nonnegative torque and load.")
            }
        }
    }

    /// Constant torque launch followed by governed speed. A blocked crank
    /// stays still, including all positively driven cams and followers.
    public struct Clock: Sendable, Equatable {
        public let duration, ramp, speed, acceleration: Double
        public let stalled: Bool
        public init(rpm: Double, turns: Double, load: Load?) {
            let target = abs(rpm) * .pi / 30
            let travel = turns * 2 * .pi
            if let load {
                let a = (load.torqueNm - load.resistanceNm) / load.inertiaKgM2
                if a <= 0 {
                    duration = turns * 60 / abs(rpm)
                    ramp = 0; speed = 0; acceleration = 0; stalled = true
                    return
                }
                let v = min(target, sqrt(2 * a * travel))
                ramp = v / a
                speed = v
                acceleration = a
                duration = travel / v + ramp / 2
            } else {
                speed = target; acceleration = 0; ramp = 0; duration = turns * 60 / abs(rpm)
            }
            stalled = false
        }

        public func position(_ fraction: Double) -> Double {
            guard !stalled else { return 0 }
            let t = min(1, max(0, fraction))
            if t == 1 || ramp == 0 { return t }
            let s = t * duration
            return (s < ramp ? s * s / (2 * ramp) : s - ramp / 2) / (duration - ramp / 2)
        }

        public func seconds(at position: Double) -> Double {
            let d = position * (duration - ramp / 2)
            return d < ramp / 2 ? sqrt(2 * d * ramp) : d + ramp / 2
        }
    }

    /// Positive travel follows the stage axis before optional reversal.
    public struct Slider: Codable, Sendable, Equatable {
        public var massKg, stiffnessNPerMM, dampingNsPerM, frictionN, gravityMPerS2: Double
        public var lowerMM, upperMM: Double
        public init(massKg: Double = 0.1, stiffnessNPerMM: Double = 2, dampingNsPerM: Double = 15,
                    frictionN: Double = 0.1, gravityMPerS2: Double = 0, lowerMM: Double = -20, upperMM: Double = 20) {
            self.massKg = massKg; self.stiffnessNPerMM = stiffnessNPerMM; self.dampingNsPerM = dampingNsPerM
            self.frictionN = frictionN; self.gravityMPerS2 = gravityMPerS2; self.lowerMM = lowerMM; self.upperMM = upperMM
        }
        func validate() throws {
            guard (0.0001...10000).contains(massKg), (0.0001...1e5).contains(stiffnessNPerMM),
                  (0...1e6).contains(dampingNsPerM), (0...1e6).contains(frictionN), abs(gravityMPerS2) <= 100,
                  (-100000...0).contains(lowerMM), (0...100000).contains(upperMM), lowerMM < upperMM else {
                throw SketchError.invalid("Check spring mass and stiffness, damping, friction and axial gravity. Stops must straddle zero.")
            }
        }
    }

    public struct Transmission: Codable, Sendable, Equatable {
        public var backlashDegrees: Double
        public var ratchetTeeth: Int
        public init(backlashDegrees: Double = 0, ratchetTeeth: Int = 0) {
            self.backlashDegrees = backlashDegrees; self.ratchetTeeth = ratchetTeeth
        }
    }

    public struct Intent: Codable, Sendable, Equatable {
        public var indexSeconds, envelopeMM, minimumPlayMM: Double
        public var positions: Int
        public init(indexSeconds: Double = 0.4, envelopeMM: Double = 150, minimumPlayMM: Double = 0.1, positions: Int = 6) {
            self.indexSeconds = indexSeconds; self.envelopeMM = envelopeMM; self.minimumPlayMM = minimumPlayMM
            self.positions = positions
        }
        func validate() throws {
            guard (3...32).contains(positions), (0.001...600).contains(indexSeconds), (1...100000).contains(envelopeMM),
                  (0...1000).contains(minimumPlayMM) else {
                throw SketchError.invalid("Use 3–32 stations, a positive index time and housing span, and nonnegative side clearance.")
            }
        }
    }

    public struct Finding: Codable, Sendable, Equatable {
        public let name: String
        public let actual, limit, fraction: Double
        public let passed: Bool
        public let recommendation: String
    }

    public struct Response: Sendable {
        // Keep the small numerical results, never the bodies or a document.
        // A camera change or an edit on another shaft reuses unchanged strokes.
        private struct Input: Equatable, Sendable {
            let slider: Slider
            let anchor: Track
            let clock: Clock
        }
        private static let strokes = OSAllocatedUnfairLock(initialState: [(Input,Response)]())

        public let track: Track
        public let forces: [Double]

        public func force(at progress: Double) -> Double {
            guard forces.count > 1 else { return 0 }
            let u = progress * Double(forces.count - 1)
            let i = max(0, min(forces.count - 2, Int(u)))
            return forces[i] + (forces[i+1] - forces[i]) * (u - Double(i))
        }

        /// Backward Euler on spring and dashpot. Apply dry friction as a
        /// bounded impulse, then project onto perfectly inelastic stops.
        static func integrate(_ slider: Slider, anchor: Track, clock: Clock) throws -> Response {
            try slider.validate()
            guard anchor.cycles == 1, clock.duration <= 600 else {
                throw SketchError.invalid("Simulate one spring stroke in a cycle no longer than 600 seconds.")
            }
            let key = Input(slider: slider, anchor: anchor, clock: clock)
            if let existing = strokes.withLock({ $0.first(where: { $0.0 == key })?.1 }) { return existing }
            var x = 0.0, v = 0.0, time = 0.0
            var keys = [Track.Key(fraction: 0, value: 0)], forces = [0.0]
            let k = slider.stiffnessNPerMM * 1000
            // Store the same linear segments used by the viewer and sweep.
            for i in 1...120 {
                let fraction = Double(i) / 120
                let end = clock.seconds(at: fraction)
                let count = min(512, max(1, Int(ceil((end - time) * 1000))))
                let dt = (end - time) / Double(count)
                for j in 1...count {
                    let f = clock.position((time + Double(j) * dt) / clock.duration)
                    let target = anchor.value(at: f) / 1000
                    let impulse = slider.massKg * v + dt * (k * (target - x) + slider.massKg * slider.gravityMPerS2)
                    let remaining = max(0, abs(impulse) - dt * slider.frictionN)
                    v = copysign(remaining, impulse) / (slider.massKg + dt * (slider.dampingNsPerM + dt * k))
                    x += v * dt
                    if x * 1000 > slider.upperMM { x = slider.upperMM / 1000; v = 0 }
                    if x * 1000 < slider.lowerMM { x = slider.lowerMM / 1000; v = 0 }
                }
                time = end
                keys.append(.init(fraction: fraction, value: x * 1000))
                forces.append(slider.stiffnessNPerMM * (anchor.value(at: fraction) - x * 1000))
            }
            let response = Response(track: Track(keys: keys, curve: .linear), forces: forces)
            strokes.withLock {
                if $0.count == 24 { $0.removeFirst() }
                $0.append((key,response))
            }
            return response
        }

        /// Play operator with the drive flank engaged at the initial pose.
        /// Include every authored reversal, even a very short one.
        static func transmit(_ coupling: Transmission, command: Track) throws -> Response {
            guard command.cycles == 1, (0...360).contains(coupling.backlashDegrees), (0...1000).contains(coupling.ratchetTeeth) else {
                throw SketchError.invalid("Use one cycle, 0–360° backlash and 0–1000 ratchet teeth (0 disables the pawl).")
            }
            var last = 0.0, latch = 0.0
            var keys = [Track.Key(fraction: 0, value: 0)]
            for (a,b) in zip(command.keys, command.keys.dropFirst()) {
                let n = max(1, Int(ceil(120 * (b.fraction - a.fraction))))
                for j in 1...n {
                    let t = j == n ? b.fraction : a.fraction + (b.fraction - a.fraction) * Double(j) / Double(n)
                    let signal = command.value(at: t)
                    last = min(signal + coupling.backlashDegrees, max(last, signal))
                    if coupling.ratchetTeeth > 0 {
                        let pitch = 360 / Double(coupling.ratchetTeeth)
                        latch = max(latch, floor(last / pitch) * pitch)
                        last = max(last, latch)
                    }
                    keys.append(.init(fraction: t, value: last))
                }
            }
            return .init(track: Track(keys: keys, curve: .linear), forces: [])
        }
    }
}

extension MotorDrive {
    /// A flat tappet normal to the slide direction, with a return force
    /// sufficient to keep contact. Project the circular cam's rotating offset.
    public struct Cam: Sendable {
        let command: Track
        let radius, a, b: Double
        func lift(at progress: Double) -> Double {
            let angle = command.value(at: progress) * .pi / 180
            return a * (cos(angle) - 1) + b * sin(angle)
        }
    }
}

extension MotorDrive.Resolved {
    public var findings: [MotorDrive.Finding] {
        let clock = drive.clock
        var results = [MotorDrive.Finding]()
        if let load = drive.load {
            results.append(.init(name: "Starting torque (N·m)", actual: load.torqueNm, limit: load.resistanceNm,
                                 fraction: 0, passed: !clock.stalled, recommendation: "Increase crank torque above the reflected load."))
        }
        guard let spec = drive.intent, let g = steps.compactMap({ $0.indexer }).first else { return results }
        let index = clock.seconds(at: g.exit) - clock.seconds(at: g.entry)
        let onset = clock.seconds(at: g.entry) / duration
        let finish = clock.seconds(at: g.exit) / duration
        results.append(.init(name: "Stations", actual: Double(g.slots), limit: Double(spec.positions),
                             fraction: finish, passed: g.slots == spec.positions, recommendation: "Recalculate crank throw and station count together."))
        results.append(.init(name: "Index window (s)", actual: index, limit: spec.indexSeconds,
                             fraction: finish, passed: !clock.stalled && index <= spec.indexSeconds + 1e-8,
                             recommendation: "Check the available torque or raise input speed."))
        results.append(.init(name: "Rest span (mm)", actual: envelopeMM, limit: spec.envelopeMM,
                             fraction: 0, passed: envelopeMM <= spec.envelopeMM + 1e-5, recommendation: "Shorten center distance and scale the throw."))
        results.append(.init(name: "Slot side play (mm)", actual: g.clearanceMM, limit: spec.minimumPlayMM,
                             fraction: onset, passed: g.clearanceMM + 1e-7 >= spec.minimumPlayMM, recommendation: "Widen the slots or reduce roller diameter."))
        return results
    }
}
