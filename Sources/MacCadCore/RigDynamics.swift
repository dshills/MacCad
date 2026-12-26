import Foundation
import MacCadSketch
import simd

/// MOD-156–161. A prescribed move is specified in document units. All internal
/// rigid-body, gravity and support equations use kg, m, rad and seconds.
public struct RigDynamics: Codable, Equatable, Sendable {
    public typealias V = SIMD3<Double>
    public struct Material: Codable, Equatable, Sendable {
        public var name: String
        public var density, youngMPa, yieldMPa: Double
        public init(_ name: String, _ density: Double, _ youngMPa: Double, _ yieldMPa: Double) {
            self.name = name
            self.density = density
            self.youngMPa = youngMPa
            self.yieldMPa = yieldMPa
        }
        public static let library = [
            Material("Aluminum", 2700, 69000, 276), Material("Steel", 7850, 200000, 250),
            Material("Titanium", 4500, 114000, 880), Material("Acetal", 1410, 3000, 60),
            Material("Carbon tube · axial", 1550, 110000, 550), Material("Brass", 8500, 100000, 200),
        ]
        func validate() throws {
            guard !name.isEmpty, name.count <= 80, (0.01...50000).contains(density),
                (0.1...1e7).contains(youngMPa), (0.001...1e6).contains(yieldMPa)
            else {
                throw ModelInputError("Name the material and check density in kg/m³, modulus and allowable stress in MPa.")
            }
        }
    }
    public struct Beam: Codable, Equatable, Sendable {
        public var lengthMM, widthMM, heightMM, wallMM, maxDeflectionMM: Double
        public var direction: V
        public init(
            lengthMM: Double, widthMM: Double, heightMM: Double, wallMM: Double, maxDeflectionMM: Double, direction: V
        ) {
            self.lengthMM = lengthMM
            self.widthMM = widthMM
            self.heightMM = heightMM
            self.wallMM = wallMM
            self.maxDeflectionMM = maxDeflectionMM
            self.direction = direction
        }
    }
    public struct Axis: Codable, Equatable, Sendable {
        public var start = 0.0, end = 0.0
        public var maxEffort, maxBearingN, maxPowerW: Double?
        public var material: Material?
        public var beam: Beam?
        /// Optional point load fixed in this link's rest frame.
        public var springRate, neutral: Double?
        public var payloadKg: Double?
        public var payloadAt: V?
        public init(start: Double = 0, end: Double = 0) {
            self.start = start
            self.end = end
        }
    }
    public struct Footprint: Codable, Equatable, Sendable {
        public var center: V
        public var widthMM, depthMM, marginMM: Double
        public init(center: V, widthMM: Double, depthMM: Double, marginMM: Double) {
            self.center = center
            self.widthMM = widthMM
            self.depthMM = depthMM
            self.marginMM = marginMM
        }
    }
    public var seconds: Double
    public var gravity: Double?
    public var axes: [Axis]
    public var fallback: Material
    public var footprint: Footprint?
    public init(joints: Int) {
        seconds = 4
        axes = Array(repeating: Axis(), count: joints)
        fallback = Material.library[0]
    }
    public func validate(_ rig: CompoundMotion) throws {
        try fallback.validate()
        guard (1...32).contains(axes.count), axes.count == rig.joints.count, (0.05...120).contains(seconds),
            (0.001...100).contains(gravity ?? 9.81), rig.machine == nil, rig.toolroom == nil,
            rig.roseEngine == nil, rig.writingBank == nil, rig.flexibleMotion == nil, rig.mechanicalScore == nil
        else {
            throw ModelInputError(
                "Use an ordinary tree of 1–32 joints, one row per joint, a positive gravity magnitude and 0.05–120 seconds.")
        }
        if let j = pivotJoint {
            guard axes.indices.contains(j), !rig.joints[j].linear, let shift = pivotShiftMM, simd_length(shift) <= 1e6 else {
                throw ModelInputError("Specify a rotary pivot and finite shift.")
            }
        } else if pivotShiftMM != nil {
            throw ModelInputError("Select a pivot for the study shift.")
        }
        if let s = search {
            let weights = s.ballastKg ?? [0]
            let offsets = s.pivotOffsetsMM ?? [0]
            guard axes.indices.contains(s.drive), axes.indices.contains(s.slide),
                !rig.joints[s.drive].linear, rig.joints[s.slide].linear, (2...101).contains(s.steps),
                abs(s.lowMM) <= 1e6, abs(s.highMM) <= 1e6, s.lowMM < s.highMM,
                (1...32).contains(weights.count), (1...32).contains(offsets.count),
                s.steps * weights.count * offsets.count <= 256, weights.allSatisfy({ (0...1e6).contains($0) }),
                offsets.allSatisfy({ abs($0) <= 1e6 }),
                s.pivotOffsetsMM == nil || (1e-8...1e6).contains(simd_length(s.pivotDirection ?? .zero))
            else {
                throw ModelInputError(
                    "Select a slide and hinge, increasing travel bounds, nonnegative masses and at most 256 trials.")
            }
        }
        if let f = footprint {
            guard simd_length(f.center) <= 1e7, (0.1...1e7).contains(f.widthMM),
                (0.1...1e7).contains(f.depthMM), (0...1e7).contains(f.marginMM)
            else {
                throw ModelInputError("Enter a positive support width and depth and a nonnegative margin.")
            }
        }
        for (i, a) in axes.enumerated() {
            let j = rig.joints[i]
            try a.material?.validate()
            guard j.parent.map({ (0..<i).contains($0) }) ?? true, simd_length(j.axis) > 1e-9,
                (0...1e10).contains(a.springRate ?? 0), abs(a.neutral ?? 0) <= 1e6,
                (1e-9...1e9).contains(simd_length(j.axis)), simd_length(j.pivot) <= 1e7,
                j.pickup == nil, j.indicator == nil, j.liftLever == nil, j.stepDegrees == nil, j.track == nil, j.swing == nil,
                abs(a.start) <= 1e6, abs(a.end) <= 1e6, (0...1e6).contains(a.payloadKg ?? 0),
                a.payloadKg == nil || a.payloadAt != nil, simd_length(a.payloadAt ?? .zero) <= 1e7,
                [a.maxEffort, a.maxBearingN, a.maxPowerW].compactMap({ $0 }).allSatisfy({ (1e-9...1e12).contains($0) })
            else {
                throw ModelInputError(
                    "Check joint \(i). Use parent-first slides or hinges, positive ratings and a point for the payload.")
            }
            if let b = a.beam {
                guard (0.1...1e6).contains(b.lengthMM), (0.1...1e6).contains(b.widthMM),
                    (0.1...1e6).contains(b.heightMM), (0.001...1e6).contains(b.maxDeflectionMM),
                    (0...min(b.widthMM, b.heightMM) / 2).contains(b.wallMM), b.wallMM == 0 || b.wallMM >= 0.0001,
                    (1e-9...1e7).contains(simd_length(b.direction))
                else {
                    throw ModelInputError(
                        "Use a solid section (zero wall) or a rectangular tube with valid wall, span and beam direction.")
                }
            }
        }
    }

    public struct Mass: Codable, Equatable, Sendable {
        public let kg: Double
        public let centerMM, diagonal, offDiagonal: V
        public let fallbackCount: Int
        public init(kg: Double, centerMM: V, diagonal: V, offDiagonal: V = .zero, fallbackCount: Int = 0) {
            self.kg = kg
            self.centerMM = centerMM
            self.diagonal = diagonal
            self.offDiagonal = offDiagonal
            self.fallbackCount = fallbackCount
        }
        public static let empty = Mass(kg: 0, centerMM: .zero, diagonal: .zero)
        var tensor: simd_double3x3 {
            let d = diagonal
            let p = offDiagonal
            return .init(V(d.x, p.x, p.y), V(p.x, d.y, p.z), V(p.y, p.z, d.z))
        }
    }
    public struct Inertias: Codable, Equatable, Sendable {
        public let fixed: Mass
        public let links: [Mass]
        public init(fixed: Mass, links: [Mass]) {
            self.fixed = fixed
            self.links = links
        }
    }

    public struct Reaction: Codable, Equatable, Sendable {
        public let forceN, momentNm: V
        public let springEffort, effort, powerW, bearingN, axialN, radialN: Double
        public var stressMPa, deflectionMM: Double?
        public var utilization: Double?
        public var warnings = [String]()
    }
    public struct Sample: Codable, Equatable, Sendable {
        public let time: Double
        public let positions: [Double]
        public let reactions: [Reaction]
        public let massKg: Double
        public let centerMM, supportN, supportNm: V
        public var pressureMM: V?
        public var marginMM: Double?
        public var liftOff = false
        public var outside = false
        public var passed: Bool { !outside && !liftOff && reactions.allSatisfy { $0.warnings.isEmpty } }
    }
    public struct Report: Codable, Equatable, Sendable {
        public let inertias: Inertias
        public let frames: [Sample]
        public let passed: Bool
        public let firstIssue: Int?
        public let worstMarginMM: Double?
        public let peakEfforts: [Double]
        public let peakBearingN: [Double]
        public let peakPowerW: [Double]
        public let peakUse: Double?
    }

    private struct Link {
        var q = simd_quatd(real: 1, imag: .zero)
        var origin = V.zero, arm = V.zero, axis = V.zero
        var w = V.zero, alpha = V.zero, acceleration = V.zero
        var f = V.zero, moment = V.zero
    }
    /// World-frame recursive Newton–Euler. Origin is the moving bearing, not
    /// world zero. A slide's origin advances with its carriage.
    private func sample(_ rig: CompoundMotion, _ masses: Inertias, _ u: Double) -> Sample {
        let g = V(0, 0, -(gravity ?? 9.81))
        let s = u * u * u * (10 + u * (-15 + 6 * u))
        let ds = 30 * u * u * (1 - u) * (1 - u) / seconds
        let dds = 60 * u * (1 - u) * (1 - 2 * u) / (seconds * seconds)
        var links = Array(repeating: Link(), count: axes.count)
        var positions = [Double]()
        var rates = [Double]()
        var total = masses.fixed.kg
        var weighted = masses.fixed.centerMM * total / 1000
        for (i, j) in rig.joints.enumerated() {
            let a = axes[i]
            let m = masses.links[i]
            let parent = j.parent.map { links[$0] } ?? Link()
            let offset = j.parent.map { rig.joints[$0].pivot } ?? V.zero
            let delta = a.end - a.start
            let position = a.start + s * delta
            let scale = j.linear ? 0.001 : Double.pi / 180
            let rate = delta * ds * scale
            let accel = delta * dds * scale
            positions.append(position)
            rates.append(rate)
            var x = Link()
            x.axis = parent.q.act(simd_normalize(j.axis))
            x.arm = parent.q.act((j.pivot - offset) / 1000)
            if j.linear { x.arm += x.axis * (position * scale) }
            x.origin = parent.origin + x.arm
            x.q = j.linear ? parent.q : simd_normalize(simd_quatd(angle: position * scale, axis: x.axis) * parent.q)
            x.w = parent.w
            x.alpha = parent.alpha
            x.acceleration =
                parent.acceleration + simd_cross(parent.alpha, x.arm) + simd_cross(parent.w, simd_cross(parent.w, x.arm))
            if j.linear {
                x.acceleration += x.axis * accel + 2 * simd_cross(parent.w, x.axis * rate)
            } else {
                x.w += x.axis * rate
                x.alpha += x.axis * accel + simd_cross(parent.w, x.axis * rate)
            }
            let r = x.q.act((m.centerMM - j.pivot) / 1000)
            total += m.kg
            weighted += (x.origin + r) * m.kg
            x.f = (x.acceleration - g + simd_cross(x.alpha, r) + simd_cross(x.w, simd_cross(x.w, r))) * m.kg
            let local = m.tensor
            let inverse = x.q.inverse
            let spin = x.q.act(local * inverse.act(x.w))
            x.moment = simd_cross(r, x.f) + x.q.act(local * inverse.act(x.alpha)) + simd_cross(x.w, spin)
            if let kg = a.payloadKg, let at = a.payloadAt {
                let offset = x.q.act((at - j.pivot) / 1000)
                let load = (x.acceleration - g + simd_cross(x.alpha, offset) + simd_cross(x.w, simd_cross(x.w, offset))) * kg
                total += kg
                weighted += (x.origin + offset) * kg
                x.f += load
                x.moment += simd_cross(offset, load)
            }
            links[i] = x
        }
        var support = -g * masses.fixed.kg
        var torque = simd_cross(masses.fixed.centerMM / 1000, support)
        var rows = [Reaction]()
        for i in axes.indices.reversed() {
            let x = links[i]
            let j = rig.joints[i]
            let a = axes[i]
            let axial = simd_dot(x.axis, x.f)
            let radial = simd_length(x.f - axial * x.axis)
            let required = j.linear ? axial : simd_dot(x.axis, x.moment)
            let spring = (a.springRate ?? 0) * ((a.neutral ?? 0) - positions[i]) * (j.linear ? 0.001 : Double.pi / 180)
            let effort = required - spring
            var row = Reaction(
                forceN: x.f, momentNm: x.moment, springEffort: spring, effort: effort, powerW: effort * rates[i],
                bearingN: simd_length(x.f), axialN: axial, radialN: radial)
            func limit(_ value: Double, _ maxValue: Double?, _ warning: String) {
                guard let maxValue else { return }
                let use = abs(value) / maxValue
                row.utilization = max(row.utilization ?? 0, use)
                if use > 1 { row.warnings.append(warning) }
            }
            limit(effort, a.maxEffort, "Drive effort exceeds rating. Reduce reach or add counterbalance.")
            limit(row.bearingN, a.maxBearingN, "Bearing reaction exceeds rating. Reduce load or increase capacity.")
            limit(row.powerW, a.maxPowerW, "Drive power exceeds rating. Allow a longer move.")
            if let b = a.beam {
                let n = x.q.act(simd_normalize(b.direction))
                let h = min(b.widthMM, b.heightMM)
                let w = max(b.widthMM, b.heightMM)
                let inner = b.wallMM == 0 ? 0 : max(0, w - 2 * b.wallMM) * pow(max(0, h - 2 * b.wallMM), 3)
                let area = w * h - (b.wallMM == 0 ? 0 : (w - 2 * b.wallMM) * (h - 2 * b.wallMM))
                let second = (w * h * h * h - inner) / 12
                let moment = simd_length(simd_cross(n, x.moment)) * 1000
                let material = a.material ?? fallback
                let stress = moment * h / (2 * second) + abs(simd_dot(x.f, n)) / area
                let deflection = moment * b.lengthMM * b.lengthMM / (3 * material.youngMPa * second)
                row.stressMPa = stress
                row.deflectionMM = deflection
                limit(stress, material.yieldMPa, "Section stress exceeds allowable. Increase section or change material.")
                limit(deflection, b.maxDeflectionMM, "Tip estimate exceeds limit. Stiffen or shorten the span.")
            }
            rows.append(row)
            if let k = j.parent {
                links[k].f += x.f
                links[k].moment += x.moment + simd_cross(x.arm, x.f)
            } else {
                support += x.f
                torque += x.moment + simd_cross(x.origin, x.f)
            }
        }
        var frame = Sample(
            time: seconds * u, positions: positions, reactions: rows.reversed(), massKg: total,
            centerMM: weighted * (1000 / total), supportN: support, supportNm: torque)
        if let footprint {
            let wrench = torque - simd_cross(footprint.center / 1000, support)
            if support.z <= 1e-9 {
                frame.liftOff = true
            } else {
                let offset = V(-wrench.y, wrench.x, 0) * (1000 / support.z)
                frame.pressureMM = footprint.center + offset
                let margin = min(footprint.widthMM / 2 - abs(offset.x), footprint.depthMM / 2 - abs(offset.y))
                frame.marginMM = margin
                frame.outside = margin < footprint.marginMM
            }
        }
        return frame
    }

    public func solve(_ rig: CompoundMotion, _ masses: Inertias, samples: Int = 121) throws -> Report {
        try validate(rig)
        let all = masses.links + [masses.fixed]
        guard (3...601).contains(samples), masses.links.count == axes.count,
            all.allSatisfy({
                (0...1e12).contains($0.kg) && simd_length($0.centerMM) <= 1e9 && simd_length($0.diagonal) <= 1e24
                    && simd_length($0.offDiagonal) <= 1e24
            }),
            all.contains(where: { $0.kg > 0 })
        else { throw ModelInputError("Supply matching positive assembly mass and 3–601 samples.") }
        let geometry = adjusted(rig)
        var frames = [Sample]()
        var effort = axes.map { _ in 0.0 }
        var bearing = effort
        var power = effort
        var peak: Double?
        for index in 0..<samples {
            try Task.checkCancellation()
            let frame = sample(geometry, masses, Double(index) / Double(samples - 1))
            for (i, r) in frame.reactions.enumerated() {
                effort[i] = max(effort[i], abs(r.effort))
                power[i] = max(power[i], abs(r.powerW))
                bearing[i] = max(bearing[i], r.bearingN)
                if let use = r.utilization { peak = max(peak ?? 0, use) }
            }
            frames.append(frame)
        }
        let issue = frames.firstIndex { !$0.passed }
        return Report(
            inertias: masses, frames: frames, passed: issue == nil, firstIssue: issue,
            worstMarginMM: frames.compactMap(\.marginMM).min(), peakEfforts: effort,
            peakBearingN: bearing, peakPowerW: power, peakUse: peak)
    }

    public struct Search: Codable, Equatable, Sendable {
        public var slide, drive: Int
        public var lowMM, highMM: Double
        public var steps: Int
        public var minimizeBearing: Bool?
        public var ballastKg: [Double]?
        public var pivotOffsetsMM: [Double]?
        public var pivotDirection: V?
        public init(slide: Int, drive: Int, lowMM: Double, highMM: Double, steps: Int = 9) {
            self.slide = slide
            self.drive = drive
            self.lowMM = lowMM
            self.highMM = highMM
            self.steps = steps
        }
    }
    public struct Trial: Codable, Sendable {
        public let locationMM, ballastKg, pivotOffsetMM, peakEffort, peakBearingN: Double
        public let worstMarginMM: Double?
        public let passed: Bool
        public let firstIssue: Int?
    }
    public struct Balance: Codable, Sendable {
        public let trials: [Trial]
        public let bestIndex: Int?
        public let best: RigDynamics?
    }
    public var search: Search?
    /// The pivot adjustment is a study offset in the rest assembly. It changes
    /// rotation and reactions together. It never stretches or cuts a bearing.
    public var pivotJoint: Int?
    public var pivotShiftMM: V?

    public func adjusted(_ rig: CompoundMotion) -> CompoundMotion {
        guard let pivotJoint, let pivotShiftMM, rig.joints.indices.contains(pivotJoint) else { return rig }
        var r = rig
        r.joints[pivotJoint].pivot += pivotShiftMM
        return r
    }

    public func balance(_ rig: CompoundMotion, _ masses: Inertias, samples: Int = 121) throws -> Balance {
        try validate(rig)
        guard masses.links.count == axes.count, let s = search else {
            throw ModelInputError("Set counterweight slide, drive and search bounds.")
        }
        let weights = s.ballastKg ?? [axes[s.slide].payloadKg ?? 0]
        let offsets = s.pivotOffsetsMM ?? [0]
        var best: Self?
        var index: Int?
        var trials = [Trial]()
        for kg in weights {
            for offset in offsets {
                for step in 0..<s.steps {
                    let x = s.lowMM + (s.highMM - s.lowMM) * Double(step) / Double(s.steps - 1)
                    var p = self
                    p.axes[s.slide].start = x
                    p.axes[s.slide].end = x
                    if s.ballastKg != nil {
                        p.axes[s.slide].payloadKg = kg
                        if p.axes[s.slide].payloadAt == nil { p.axes[s.slide].payloadAt = masses.links[s.slide].centerMM }
                    }
                    if let direction = s.pivotDirection, s.pivotOffsetsMM != nil {
                        p.pivotJoint = s.drive
                        p.pivotShiftMM = simd_normalize(direction) * offset
                    }
                    let r = try p.solve(rig, masses, samples: samples)
                    let score = r.peakEfforts[s.drive]
                    let bearing = r.peakBearingN[s.drive]
                    let trial = Trial(
                        locationMM: x, ballastKg: kg, pivotOffsetMM: offset, peakEffort: score, peakBearingN: bearing,
                        worstMarginMM: r.worstMarginMM, passed: r.passed, firstIssue: r.firstIssue)
                    func rank(_ trial: Trial) -> (Double, Double, Double) {
                        s.minimizeBearing == true
                            ? (trial.ballastKg, trial.peakBearingN, trial.peakEffort)
                            : (trial.ballastKg, trial.peakEffort, trial.peakBearingN)
                    }
                    if r.passed && (index.map { rank(trial) < rank(trials[$0]) } ?? true) {
                        best = p
                        index = trials.count
                    }
                    trials.append(trial)
                }
            }
        }
        return Balance(trials: trials, bestIndex: index, best: best)
    }
}
