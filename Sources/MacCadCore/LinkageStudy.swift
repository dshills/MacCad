import Accelerate
import Foundation
@_spi(Spatial) import MacCadSketch
import simd

/// Prescribe the relative rotations of independent hinges. The authored
/// mechanism pose supplies their phase offsets and assembly branch.
public struct LinkageStudy: Codable, Equatable, Sendable {
    public typealias Point = SIMD3<Double>

    /// One smooth rise and return per cam revolution, with zero speed
    /// and acceleration where the follower joins the dwell.
    public struct Cam: Codable, Equatable, Sendable {
        public var startDegrees: Double
        public var durationDegrees: Double
        public var liftDegrees: Double

        public init(startDegrees: Double, durationDegrees: Double, liftDegrees: Double) {
            self.startDegrees = startDegrees
            self.durationDegrees = durationDegrees
            self.liftDegrees = liftDegrees
        }

        /// Angular position and its first two derivatives per cam radian.
        fileprivate func sample(_ phase: Double) -> (angle: Double, rate: Double, curvature: Double) {
            let duration = durationDegrees * .pi / 180
            var offset = (phase - startDegrees * .pi / 180).truncatingRemainder(dividingBy: 2 * .pi)
            if offset < 0 { offset += 2 * .pi }
            guard offset < duration else { return (0, 0, 0) }
            let k = Double.pi / duration
            let s = sin(k * offset), c = cos(k * offset)
            let a = liftDegrees * .pi / 180
            return (a * s * s * s * s, 4 * a * k * s * s * s * c,
                    4 * a * k * k * s * s * (3 * c * c - s * s))
        }
    }

    public struct Driver: Codable, Equatable, Sendable {
        public var constraint: Int
        public var ratio: Double
        public var cam: Cam?

        public init(constraint: Int, ratio: Double = 1, cam: Cam? = nil) {
            self.constraint = constraint
            self.ratio = ratio
            self.cam = cam
        }

        /// Relative hinge displacement from the authored pose.
        public func angleDegrees(at inputDegrees: Double) -> Double {
            motion(inputDegrees * .pi / 180).angle * 180 / .pi
        }

        fileprivate func motion(_ phase: Double) -> (angle: Double, rate: Double, curvature: Double) {
            guard let cam else { return (phase * ratio, ratio, 0) }
            let follower = cam.sample(phase * ratio)
            return (follower.angle - cam.sample(0).angle, follower.rate * ratio, follower.curvature * ratio * ratio)
        }

        /// Never step over a narrow lobe during a long dwell. Approach the
        /// nearest crest in either direction and solve at the reversal, even
        /// if the caller requested no output samples inside this excursion.
        fileprivate func camStepLimit(_ phase: Double, direction: Double) -> Double {
            guard let cam, cam.liftDegrees != 0 else { return .infinity }
            let peak = (cam.startDegrees + cam.durationDegrees / 2) * .pi / 180
            let lead = (peak - phase * ratio).remainder(dividingBy: 2 * .pi) / ratio * direction
            let half = cam.durationDegrees * .pi / (360 * abs(ratio))
            if lead < -half { return .infinity }
            if lead > half { return lead - half + half / 4 }
            return lead > 1e-9 ? min(lead, half / 4) : half / 4
        }
    }

    public struct Load: Codable, Equatable, Sendable {
        public var body: CADID
        public var center: Point
        public var massKG: Double
        public var inertiaKGMM2: Point
        public var forceN: Point
        public var point: Point?

        public init(body: CADID, center: Point, massKG: Double, inertiaKGMM2: Point = .zero,
                    forceN: Point = .zero, point: Point? = nil) {
            self.body = body
            self.center = center
            self.massKG = massKG
            self.inertiaKGMM2 = inertiaKGMM2
            self.forceN = forceN
            self.point = point
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(body: c.decode(CADID.self, forKey: .body), center: c.decode(Point.self, forKey: .center),
                          massKG: c.decode(Double.self, forKey: .massKG),
                          inertiaKGMM2: c.decodeIfPresent(Point.self, forKey: .inertiaKGMM2) ?? .zero,
                          forceN: c.decodeIfPresent(Point.self, forKey: .forceN) ?? .zero,
                          point: c.decodeIfPresent(Point.self, forKey: .point))
        }
    }

    public var drivers: [Driver]
    public var sweepDegrees: Double
    public var steps: Int
    public var tracer: AssemblyMechanism.Anchor?
    public var rpm: Double
    public var inputRadiusMM: Double
    public var gravity: Point
    public var loads: [Load]

    public init(drivers: [Driver], sweepDegrees: Double = 360, steps: Int = 72,
                tracer: AssemblyMechanism.Anchor? = nil, rpm: Double = 30, inputRadiusMM: Double = 25,
                gravity: Point = [0,0,-9.80665], loads: [Load] = []) {
        self.drivers = drivers
        self.sweepDegrees = sweepDegrees
        self.steps = steps
        self.tracer = tracer
        self.rpm = rpm
        self.inputRadiusMM = inputRadiusMM
        self.gravity = gravity
        self.loads = loads
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(drivers: c.decode([Driver].self, forKey: .drivers),
                      sweepDegrees: c.decodeIfPresent(Double.self, forKey: .sweepDegrees) ?? 360,
                      steps: c.decodeIfPresent(Int.self, forKey: .steps) ?? 72,
                      tracer: c.decodeIfPresent(AssemblyMechanism.Anchor.self, forKey: .tracer),
                      rpm: c.decodeIfPresent(Double.self, forKey: .rpm) ?? 30,
                      inputRadiusMM: c.decodeIfPresent(Double.self, forKey: .inputRadiusMM) ?? 25,
                      gravity: c.decodeIfPresent(Point.self, forKey: .gravity) ?? [0,0,-9.80665],
                      loads: c.decodeIfPresent([Load].self, forKey: .loads) ?? [])
    }

    func validate(in graph: AssemblyMechanism) throws {
        guard (1...32).contains(drivers.count), Set(drivers.map(\.constraint)).count == drivers.count,
              (1...720).contains(steps), (0.001...1440).contains(abs(sweepDegrees)),
              (0.001...1e5).contains(rpm), (0.001...1e6).contains(inputRadiusMM),
              simd_length(gravity) <= 1e4, loads.count <= 128 else {
            throw SketchError.invalid("Use distinct hinge drives, a sweep up to four turns, 1–720 steps, positive speed and radius, and at most 128 loads.")
        }
        for drive in drivers {
            guard drive.constraint > 0, drive.constraint <= graph.constraints.count,
                  graph.constraints[drive.constraint-1].kind == .hinge,
                  (0.001...100).contains(abs(drive.ratio)), abs(sweepDegrees * drive.ratio) <= 2880 else {
                throw SketchError.invalid("Choose an existing hinge and a signed ratio of 0.001–100. Each drive may turn up to eight times.")
            }
            if let cam = drive.cam {
                guard (0..<360).contains(cam.startDegrees), (1...360).contains(cam.durationDegrees),
                      abs(cam.liftDegrees) <= 180 else {
                    throw SketchError.invalid("Start the cam at 0° to under 360°, with a 1–360° duration and a signed lift of at most 180°.")
                }
            }
        }
        let members = graph.members
        if let tracer {
            guard let body = tracer.body, members.contains(body), simd_length(tracer.point) < 1e6 else {
                throw SketchError.invalid("Choose a trace point on a moving link.")
            }
        }
        for load in loads {
            let m = load.inertiaKGMM2
            guard members.contains(load.body), simd_length(load.center) < 1e6,
                  simd_length(load.point ?? .zero) < 1e6, simd_length(load.forceN) <= 1e10,
                  (0...1e8).contains(load.massKG), m.min() >= 0, simd_length(m) <= 1e20,
                  2 * m.max() <= m.sum() + 1e-10, load.massKG > 0 || m == .zero else {
                throw SketchError.invalid("Check the moving link, load positions and mass. Each principal moment must be nonnegative and at most the sum of the other two.")
            }
        }
    }

    public struct Reaction: Codable, Sendable {
        public let constraint: Int
        public let forceN: Point
        public let momentNM: Point
    }

    public struct Dynamics: Codable, Sendable {
        public let torqueNM, kineticJ, potentialJ, equivalentInertiaKGM2: Double
        public let mechanicalAdvantage: Double?
        public let driverTorquesNM: [Double]
        public let reactions: [Reaction]
    }

    public struct Frame: Sendable {
        public let degrees: Double
        public let poses: [AssemblyMechanism.Pose]
        public let trace: Point?
        public let dynamics: Dynamics?
    }

    public struct Report: Sendable {
        public let frames: [Frame]
        public let stop: String?
    }
}

extension AssemblyMechanism {
    public func at(_ frame: LinkageStudy.Frame) -> Self {
        var updated = self
        for i in groups.indices where frame.poses.indices.contains(i) {
            updated.groups[i].pose = frame.poses[i]
        }
        return updated
    }

    public func run(_ study: LinkageStudy) throws -> LinkageStudy.Report {
        try study.validate(in: self)
        let start = try solve()
        guard start.degreesOfFreedom == study.drivers.count else {
            throw SketchError.invalid("This pose has \(start.degreesOfFreedom) freedoms. Use one independent hinge per freedom or move away from a dead center.")
        }
        let system = MechanismSystem(start.mechanism)
        return try system.sweep(study)
    }
}

extension MechanismSystem {
    struct Motor {
        let a, b: Int?
        let axis: Point
        let inverseReference: simd_quatd
        let scale: Double
        let drive: LinkageStudy.Driver

        func row(_ poses: [Pose], _ phase: Double, scales: [Double]) -> Row {
            let left = a.map { poses[$0].rotation } ?? Pose.identity.rotation
            let right = b.map { poses[$0].rotation } ?? Pose.identity.rotation
            let delta = left.inverse * right * inverseReference
            let angle = 2 * atan2(simd_dot(delta.imag,axis), delta.real)
            let error = (angle - drive.motion(phase).angle).remainder(dividingBy: 2 * .pi)
            let axisWorld = left.act(axis) * scale
            return Row(value: error * scale, index: -1,
                       first: Twist(group: a, linear: .zero, angular: -axisWorld / (a.map { scales[$0] } ?? 1)),
                       second: Twist(group: b, linear: .zero, angular: axisWorld / (b.map { scales[$0] } ?? 1)))
        }
    }

    struct State {
        let phase: Double
        let poses: [Pose]
        let rows: [Row]
        let svd: SketchFactorization
        /// World translation (mm) and scaled angular increments per input radian.
        let tangent: [Double]
    }

    func sweep(_ study: LinkageStudy) throws -> LinkageStudy.Report {
        let initial = model.groups.map { $0.pose?.placement ?? .identity }
        let motors = study.drivers.map { drive -> Motor in
            let c = model.constraints[drive.constraint-1]
            let a = c.a.body.flatMap { owner[$0] }, b = c.b.body.flatMap { owner[$0] }
            let left = a.map { initial[$0].rotation } ?? Pose.identity.rotation
            let right = b.map { initial[$0].rotation } ?? Pose.identity.rotation
            return Motor(a: a, b: b, axis: simd_normalize(c.a.axis!),
                         inverseReference: right.inverse * left,
                         scale: max(a.map { scales[$0] } ?? 1, b.map { scales[$0] } ?? 1), drive: drive)
        }
        let tracer = study.tracer
        let tracked = tracer?.body.flatMap { owner[$0] }
        let span = study.sweepDegrees * .pi / 180
        var frames = [LinkageStudy.Frame]()
        var state: State?
        for i in 0...study.steps {
            let target = span * Double(i) / Double(study.steps)
            let next: State?
            if let state {
                next = try advance(state, to: target, motors: motors)
            } else {
                next = try close(initial, phase: 0, motors: motors)
            }
            guard let next else {
                let start = frames.last?.degrees ?? 0
                let end = target * 180 / .pi
                let reason = String(format:"Dead center, dependent drives or a travel limit between %.4f° and %.4f°. Check the driven hinges or shorten the sweep.", start, end)
                if frames.isEmpty { throw SketchError.invalid(reason) }
                return .init(frames: frames, stop: reason)
            }
            let trace = tracked.flatMap { j in tracer.map { next.poses[j].point($0.point) } }
            let dynamics = try dynamics(next, motors: motors, study: study)
            frames.append(.init(degrees: study.sweepDegrees * Double(i) / Double(study.steps),
                                poses: next.poses.map(AssemblyMechanism.Pose.init), trace: trace, dynamics: dynamics))
            state = next
        }
        return .init(frames: frames, stop: nil)
    }

    /// Predict along the null space of the unpowered mechanism, correct the
    /// closed loops and shorten the step if the solution departs from this branch.
    func advance(_ start: State, to target: Double, motors: [Motor]) throws -> State? {
        var current = start
        let fastest = motors.map { abs($0.drive.ratio) }.max() ?? 1
        let limit = min(0.18 / fastest, .pi / 4)
        var h = min(abs(target - start.phase), limit)
        var attempts = 0
        while abs(target - current.phase) > 1e-12 {
            attempts += 1
            guard attempts <= 2048, h >= 1e-9 else { return nil }
            let remaining = target - current.phase
            let direction = remaining > 0 ? 1.0 : -1.0
            var step = min(abs(remaining), h)
            for motor in motors {
                step = min(step, motor.drive.camStepLimit(current.phase, direction: direction))
            }
            let delta = step * direction
            let predicted = moved(current.poses, by: current.tangent, fraction: delta)
            if let solved = try close(predicted, phase: current.phase + delta, motors: motors),
               consistent(current, solved, predicted, delta) {
                current = solved
                h = min(h * 2, limit)
            } else {
                h = step * 0.5
            }
        }
        return current
    }

    private func consistent(_ previous: State, _ next: State, _ predicted: [Pose], _ h: Double) -> Bool {
        for i in pivots.indices {
            var error = 0.0
            for k in 0..<6 {
                let scale = scales[i]
                let v = previous.tangent[6*i+k]
                let w = next.tangent[6*i+k]
                if k >= 3 && max(abs(v),abs(w)) * abs(h) > scale * 0.35 { return false }
                error += pow((v-w) * h / scale, 2)
            }
            if error > 0.01 { return false }
            let correction = predicted[i].rotation.inverse * next.poses[i].rotation
            if simd_length(correction.imag) > 0.03 { return false }
            let distance = simd_distance(predicted[i].point(pivots[i]), next.poses[i].point(pivots[i]))
            if distance > 0.06 * scales[i] { return false }
        }
        // A parallelogram can cross a straight-line toggle with unchanged
        // tangent. Bound the Jacobian change relative to all previous modes.
        // ||ΔJ V Σ⁻¹||₂ ≤ ||ΔJ V Σ⁻¹||F < 1 guarantees that interpolating
        // the two Jacobians cannot lose rank, even for simultaneous toggles.
        // Subdivide if this sufficient condition is inconclusive.
        let m = previous.rows.count
        let size = m * columns
        let old = matrix(previous.rows), new = matrix(next.rows)
        var delta = [Double](repeating: 0, count: size)
        vDSP_vsubD(old,1,new,1,&delta,1,vDSP_Length(size))
        var vt = [Double](repeating: 0, count: columns * columns)
        let n = vDSP_Length(columns)
        vDSP_mtransD(previous.svd.right,1,&vt,1,n,n)
        var modes = [Double](repeating: 0, count: size)
        vDSP_mmulD(vt,1,delta,1,&modes,1,n,vDSP_Length(m),n)
        return modes.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return false }
            var bound = 0.0
            for j in 0..<columns {
                var sum = 0.0
                vDSP_svesqD(base + j*m,1,&sum,vDSP_Length(m))
                let sigma = previous.svd.singular[j]
                bound += sum / (sigma * sigma)
            }
            return bound < 1
        }
    }

    func powered(_ poses: [Pose], phase: Double, motors: [Motor]) -> [Row] {
        equations(poses) + motors.map { $0.row(poses,phase,scales: scales) }
    }

    private func close(_ guess: [Pose], phase: Double, motors: [Motor]) throws -> State? {
        var poses = guess
        for _ in 0..<12 {
            try Task.checkCancellation()
            let rows = powered(poses, phase: phase, motors: motors)
            let svd = try factor(rows)
            guard svd.rank == columns else { return nil }
            if rows.allSatisfy({abs($0.value) < 1e-9}) {
                let rate = [Double](repeating:0, count:rows.count - motors.count)
                    + motors.map { -$0.drive.motion(phase).rate * $0.scale }
                let tangent = svd.step(rate, damping: 0)
                guard compatible(rows, tangent, rate),
                      poses.allSatisfy({simd_length($0.translation) < 1e6}) else { return nil }
                return State(phase: phase, poses: poses, rows: rows, svd: svd, tangent: tangent)
            }
            poses = moved(poses, by: svd.step(rows.map(\.value), damping: 0), fraction: 1)
        }
        return nil
    }

    func product(_ row: Row, _ vector: [Double]) -> Double {
        var value = 0.0
        for twist in [row.first,row.second] {
            guard let i = twist.group else { continue }
            for k in 0..<3 {
                value += twist.linear[k] * vector[6*i+k] + twist.angular[k] * vector[6*i+k+3]
            }
        }
        return value
    }

    func compatible(_ rows: [Row], _ vector: [Double], _ offset: [Double]) -> Bool {
        rows.indices.allSatisfy {
            abs(product(rows[$0],vector) + offset[$0]) < 1e-6 * max(1,abs(offset[$0]))
        }
    }
}

extension MechanismSystem {
    /// Differentiate J(q) q' = drive with respect to the master shaft angle.
    /// The directional derivative uses world increments about moving pivots.
    /// It works at both endpoints and is independent of the output frame rate.
    private func curvature(_ state: State, _ motors: [Motor]) throws -> [Double] {
        let rate = state.tangent
        let fastest = pivots.indices.map { i in
            simd_length(Point(rate[6*i+3], rate[6*i+4], rate[6*i+5])) / scales[i]
        }.max() ?? 1
        let h = 1e-5 / max(1, fastest)
        func derivative(at delta: Double) -> [Double] {
            let poses = moved(state.poses, by: rate, fraction: delta)
            return powered(poses, phase: state.phase + delta, motors: motors).map { product($0, rate) }
        }
        let positive = derivative(at: h), negative = derivative(at: -h)
        var change = positive.indices.map { (positive[$0] - negative[$0]) / (2*h) }
        // J q'' = drive'' − J' q'. The cam can accelerate even at zero lift rate.
        for (i, motor) in motors.enumerated() {
            change[positive.count - motors.count + i] -= motor.drive.motion(state.phase).curvature * motor.scale
        }
        let curve = state.svd.step(change, damping: 0)
        guard compatible(state.rows, curve, change) else {
            throw SketchError.invalid("The linkage acceleration is indeterminate near \(state.phase * 180 / .pi)°. Check for a toggle or a locked joint.")
        }
        return curve
    }

    /// Inverse dynamics at constant input speed. Translational quantities are
    /// converted from mm to m before applying Newton–Euler at each load center.
    func dynamics(_ state: State, motors: [Motor], study: LinkageStudy) throws -> LinkageStudy.Dynamics {
        let speed = study.rpm * .pi / 30
        let curve = study.loads.isEmpty ? [] : try curvature(state, motors)
        var effort = [Double](repeating: 0, count: columns)
        var inertia = 0.0, potential = 0.0
        func vector(_ values: [Double], _ j: Int) -> Point {
            Point(values[j], values[j+1], values[j+2])
        }
        func velocity(_ i: Int, _ armMM: Point) -> Point {
            let spin = vector(state.tangent, 6*i+3) / scales[i]
            return vector(state.tangent, 6*i) + simd_cross(spin, armMM)
        }
        for load in study.loads {
            guard let i = owner[load.body] else { continue }
            let pose = state.poses[i]
            let rotation = pose.rotation
            let arm = rotation.act(load.center - pivots[i]) / 1000
            let forceArm = rotation.act((load.point ?? load.center) - pivots[i]) / 1000
            let spin = vector(state.tangent, 6*i+3) / scales[i]
            let omega = spin * speed
            let alpha = vector(curve, 6*i+3) * (speed * speed / scales[i])
            let base = vector(curve, 6*i) * (speed * speed / 1000)
            let acceleration = base + simd_cross(alpha,arm) + simd_cross(omega,simd_cross(omega,arm))
            func momentum(_ angular: Point) -> Point {
                rotation.act(load.inertiaKGMM2 * rotation.inverse.act(angular)) / 1e6
            }

            let net = load.massKG * (acceleration - study.gravity)
            let force = net - load.forceN
            let angular = momentum(alpha) + simd_cross(omega, momentum(omega))
            let moment = angular + simd_cross(arm,net) - simd_cross(forceArm, load.forceN)
            for k in 0..<3 {
                effort[6*i+k] += force[k]
                effort[6*i+k+3] += moment[k] * 1000 / scales[i]
            }
            let rate = velocity(i, arm * 1000) / 1000
            inertia += load.massKG * simd_length_squared(rate) + simd_dot(spin, momentum(spin))
            potential -= load.massKG * simd_dot(study.gravity, pose.point(load.center)) / 1000
        }

        // Solve Jᵀ λ = effort using the same SVD as the velocity solve.
        // Redundant support reactions use the minimum norm in scaled rows.
        var multipliers = [Double](repeating: 0, count: state.rows.count)
        if !study.loads.isEmpty {
            let f = state.svd
            for k in 0..<columns {
                var projection = 0.0
                for j in 0..<columns { projection += f.right[j*columns+k] * effort[j] }
                let weight = projection / f.singular[k]
                for j in state.rows.indices { multipliers[j] += f.left[k*state.rows.count+j] * weight }
            }
        }
        var forces = [Point](repeating: .zero, count: model.constraints.count), moments = forces
        for (i,row) in state.rows.enumerated() where row.index >= 0 {
            let wrench = row.second.group == nil ? row.first : row.second
            guard let g = wrench.group else { continue }
            let joint = model.constraints[row.index]
            let arm = row.second.group == nil ? joint.b.point - state.poses[g].point(pivots[g])
                : state.poses[g].rotation.act(joint.b.point - pivots[g])
            let torque = wrench.angular * scales[g] - simd_cross(arm, wrench.linear)
            let factor = row.second.group == nil ? -multipliers[i] : multipliers[i]
            forces[row.index] += factor * wrench.linear
            moments[row.index] += factor * torque / 1000
        }
        let reactions = forces.indices.map {
            LinkageStudy.Reaction(constraint: $0+1, forceN: forces[$0], momentNM: moments[$0])
        }
        let driverTorques = motors.indices.map {
            multipliers[state.rows.count - motors.count + $0] * motors[$0].scale / 1000
        }
        var total = 0.0
        for i in motors.indices { total += motors[i].drive.motion(state.phase).rate * driverTorques[i] }
        var gain: Double?
        if let tracer = study.tracer, let id = tracer.body, let i = owner[id] {
            let arm = state.poses[i].rotation.act(tracer.point - pivots[i])
            let travel = simd_length(velocity(i, arm))
            if travel > 1e-8 { gain = study.inputRadiusMM / travel }
        }
        return .init(torqueNM: total, kineticJ: inertia * speed * speed / 2, potentialJ: potential,
                     equivalentInertiaKGM2: inertia, mechanicalAdvantage: gain,
                     driverTorquesNM: driverTorques, reactions: reactions)
    }
}
