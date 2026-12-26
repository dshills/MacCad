import Foundation
import MacCadSketch

extension Experience {
    /// MOD-155. Lock the actuators riding a moving platform. For fixed stands
    /// hold voltage at zero so the mechanical load is still free to move.
    public func uncontrolled() -> Self {
        var p = self
        for i in axes.indices where axes[i].control != nil {
            p.axes[i].control?.kp = 0
            p.axes[i].control?.ki = 0
            p.axes[i].control?.kd = 0
            p.axes[i].volts = 0
            if (axes[i].disturbance?.amplitude ?? 0) != 0 { p.axes[i].locked = true }
        }
        return p
    }

    public struct DriveOption: Codable, Equatable, Sendable {
        public var name: String
        public var travel, pitchDiameterMM: Double?
        public var motor: Motor?
        public init(name: String, travel: Double? = nil, pitchDiameterMM: Double? = nil, motor: Motor? = nil) {
            self.name = name; self.travel = travel; self.pitchDiameterMM = pitchDiameterMM; self.motor = motor
        }
    }

    public struct Score: Codable, Equatable, Sendable {
        public let name: String
        public let motor: Motor
        public let travel, kp, ki, kd, rms, peak, peakAmps, suppliedJ: Double
        public let overshoot: Double?
        public let reasons: [String]
        public let passed: Bool
    }

    public struct Study: Codable, Sendable {
        public let trials: [Score]
        public let bestIndex: Int?
        public let best: Experience?
    }

    /// MOD-153. The current design always comes first. Compare hand-selected
    /// gain scales with estimates from the reflected mechanical plant.
    public func tune(in rig: CompoundMotion, axis i: Int, maxAmps: Double = 10, maxError: Double = 1e6,
                     varyDrive: Bool = false, choices: [DriveOption] = []) throws -> Study {
        try validate(rig)
        guard axes.indices.contains(i), let c = axes[i].control, let current = axes[i].motor,
              let travel = axes[i].travel, axes[i].locked != true, choices.count <= 6,
              (0...1e7).contains(maxAmps), (0...1e9).contains(maxError) else {
            throw ModelInputError("Choose an unlocked controlled motor, up to six alternatives and nonnegative limits.")
        }
        let linear = rig.joints[axes[i].joint].linear
        var options = [DriveOption(name:"Original")]
        if varyDrive {
            var alternate = current
            alternate.ke *= 1.25
            alternate.resistance *= 1.25
            options += [.init(name:"Shorter travel",travel:travel * 0.8),
                        .init(name:"Longer travel",travel:travel * 1.2)]
            if alternate.ke <= 100 && alternate.resistance <= 1e5 {
                options.append(.init(name:"Higher torque constant",motor:alternate))
            }
        }
        options += choices
        var scores = [Score](), best: Experience?, winner: Int?
        let samples = min(3601,max(241,Int(ceil(seconds * 240)) + 1))
        for (index, option) in options.enumerated() {
            guard !option.name.isEmpty, option.name.count <= 80,
                  option.pitchDiameterMM == nil || (linear && option.travel == nil) else {
                throw ModelInputError("Name each option. Use pitch diameter only for a slide, instead of travel.")
            }
            let motor = option.motor ?? current
            let advance = option.pitchDiameterMM.map { $0 * Double.pi } ?? option.travel ?? travel
            try motor.validate()
            guard (0.001...1e6).contains(advance) else {
                if varyDrive && (1...2).contains(index) { continue }
                throw ModelInputError("Each drive needs positive travel within the supported range.")
            }
            let unit = linear ? 0.001 : Double.pi / 180
            let ratio = 2 * Double.pi / (unit * advance)
            let mass = axes[i].inertia + motor.inertia * ratio * ratio
            let drag = (axes[i].damping ?? 0) + ratio * ratio * (motor.drag + motor.load + motor.ke * motor.ke / motor.resistance)
            let conversion = unit * motor.resistance / (ratio * motor.ke)
            var gains = [c]
            for scale in [0.5, 1.5, 2.5] {
                var v = c
                v.kp *= scale; v.ki *= scale; v.kd *= sqrt(scale)
                gains.append(v)
            }
            for w in [10.0, 25.0, 50.0, 90.0] {
                var v = c
                let stiffness = mass * w * w
                let damping = max(0,1.8 * mass * w - drag)
                if c.mode == "velocity" {
                    v.kp = conversion * damping; v.ki = conversion * stiffness; v.kd = 0
                } else {
                    v.kp = conversion * stiffness; v.ki = v.kp * w * 0.08; v.kd = conversion * damping
                }
                gains.append(v)
            }
            for (n,gain) in gains.enumerated() {
                try Task.checkCancellation()
                guard max(gain.kp,gain.ki,gain.kd) <= 1e6, !gains.prefix(n).contains(gain) else { continue }
                var p = self
                p.axes[i].control = gain; p.axes[i].motor = motor; p.axes[i].travel = advance
                // Preserve the direct winding relation on a drum-driven slide.
                // Leave followers with other ratios (cams, arms) alone.
                if linear, advance != travel, let followers {
                    for (j,link) in followers.enumerated() where link.driver == axes[i].joint &&
                        !rig.joints[link.joint].linear && abs(abs(link.gain) * travel - 360) < 1e-7 {
                        p.followers?[j].gain = copysign(360 / advance,link.gain)
                    }
                }
                let run = try p.simulate(in:rig,samples:samples)
                let errors = run.frames.compactMap { $0.states[i].feedback?.error }
                guard errors.count == samples, let first = errors.first else { throw ModelInputError("Missing axis feedback.") }
                let rms = sqrt(errors.reduce(0) { $0 + $1 * $1 } / Double(samples))
                let peak = errors.reduce(0) { max($0,abs($1)) }
                let overshoot = (c.targets ?? []).isEmpty && first != 0
                    ? errors.reduce(0.0) { max($0, first > 0 ? -$1 : $1) } : nil
                var reasons = [String]()
                if peak > maxError { reasons.append("Peak tracking error exceeds limit") }
                if run.peakAmps > maxAmps { reasons.append("Peak winding current exceeds limit") }
                if (run.minimumSlackMM ?? 0) < 0 { reasons.append("Cable too short") }
                let score = Score(name:option.name,motor:motor,travel:advance,kp:gain.kp,ki:gain.ki,kd:gain.kd,
                                  rms:rms,peak:peak,peakAmps:run.peakAmps,suppliedJ:run.suppliedJ,
                                  overshoot:overshoot,reasons:reasons,passed:reasons.isEmpty)
                if score.passed && (winner.map { (rms,run.suppliedJ) < (scores[$0].rms,scores[$0].suppliedJ) } ?? true) {
                    best = p; winner = scores.count
                }
                scores.append(score)
            }
        }
        return Study(trials:scores,bestIndex:winner,best:best)
    }
}

extension Experience {
    public struct TracePoint: Codable, Equatable, Sendable {
        public let time, measured, predicted: Double
        public let fitted: Double?
    }
    public struct Correlation: Codable, Sendable {
        public let points: [TracePoint]
        public let rms, peak, damping: Double
        public let fitted: Experience?
        public let fittedRMS: Double?
    }

    /// MOD-154. Match each observation at its own timestamp. Fit viscous damping
    /// alone, holding the controller, applied load and transmission fixed.
    public func correlate(in rig: CompoundMotion, axis i: Int, csv: String, fit: Bool = false) throws -> Correlation {
        guard axes.indices.contains(i), csv.utf8.count <= 262144 else {
            throw ModelInputError("Select a drive axis and a CSV file up to 256 KiB.")
        }
        var rows = csv.trimmingCharacters(in:CharacterSet(charactersIn:"\u{feff}").union(.whitespacesAndNewlines))
            .split(omittingEmptySubsequences:false,whereSeparator:\.isNewline)[...]
        guard (4...3602).contains(rows.count), rows.removeFirst().trimmingCharacters(in:.whitespaces) == "time,position" else {
            throw ModelInputError("Start with time,position and include 3–3601 measured positions in mm or degrees.")
        }
        var times = [Double](), measured = [Double]()
        for (n,row) in rows.enumerated() {
            let cells = row.split(separator:",",omittingEmptySubsequences:false)
            guard cells.count == 2, let t = Double(cells[0].trimmingCharacters(in:.whitespaces)),
                  let position = Double(cells[1].trimmingCharacters(in:.whitespaces)), abs(position) <= 1e8,
                  t >= 0, t > (times.last ?? -1), t <= seconds else {
                throw ModelInputError("Check CSV row \(n+2). Use increasing seconds within the run and a finite position.")
            }
            times.append(t); measured.append(position)
        }
        func evaluate(_ p: Self) throws -> (rms: Double, peak: Double, values: [Double]) {
            let values = try p.simulate(in:rig,at:times).frames.map {
                let s = $0.states[i]
                return s.feedback?.position ?? s.position
            }
            var sum = 0.0, peak = 0.0
            for (v,m) in zip(values,measured) {
                let delta = abs(v - m)
                sum += delta * delta; peak = max(peak,delta)
            }
            return (sqrt(sum / Double(times.count)),peak,values)
        }
        let original = try evaluate(self)
        var candidate = self, best = original, damping = axes[i].damping ?? 0
        if fit {
            // Log spacing covers both light rotary damping and stiff linear
            // drives. Include zero and the incumbent for boundary solutions.
            let x0 = log10(damping + 1e-8)
            var center = x0, step = 1.0
            func trial(_ x: Double) throws {
                let b = min(1e6,max(0,pow(10,x) - 1e-8))
                candidate.axes[i].damping = b
                let trial = try evaluate(candidate)
                if trial.rms < best.rms {
                    best = trial; center = x; damping = b
                }
            }
            for exponent in -8...6 { try trial(Double(exponent)) }
            for _ in 0..<12 {
                step *= 0.5
                let x = center
                if x - step > -8 { try trial(x - step) }
                if x + step < 6 { try trial(x + step) }
            }
        }
        let improved = fit && original.rms - best.rms > max(1e-10,original.rms * 1e-8)
        candidate.axes[i].damping = damping
        let points = times.indices.map { j in
            TracePoint(time:times[j],measured:measured[j],predicted:original.values[j],fitted:improved ? best.values[j] : nil)
        }
        return Correlation(points:points,rms:original.rms,peak:original.peak,
                           damping:improved ? damping : axes[i].damping ?? 0,
                           fitted:improved ? candidate : nil,fittedRMS:improved ? best.rms : nil)
    }
}
