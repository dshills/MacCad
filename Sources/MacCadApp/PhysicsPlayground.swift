import Foundation
import MacCadCore
import MacCadSketch
import simd

/// MOD-144. One generalized coordinate. Public positions and speeds use the saved joint's
/// mm or radians. The integrator uses SI throughout, including helical leads.
struct PhysicsPlayground: Sendable {
    struct Setup: Codable, Equatable, Sendable {
        enum Axis: String, Codable, CaseIterable, Sendable { case x, y, z }
        var gravity = -9.80665
        var gravityAxis = Axis.z
        var densityKgM3: Double?
        var load = 0.0
        var friction = 0.0
        var damping: Double?
        var stiffness: Double?
        var neutral: Double?
        var restitution = 0.15
        var stopAtContact = false
        var linkedRotors = true
        var continuous = false

        func validate() throws {
            guard (-100...100).contains(gravity), (0.1...100_000).contains(densityKgM3 ?? 1),
                  abs(load) <= 1e6, (0...1e6).contains(friction), (0...1e9).contains(damping ?? 0),
                  (0...1e12).contains(stiffness ?? 0), abs(neutral ?? 0) <= 1e6,
                  (0...1).contains(restitution) else {
                throw MCPFailure("Check gravity, density, load and resistance. Use 0–1 for rebound.")
            }
        }
    }

    struct Rotor: Sendable {
        let bodies: Set<CADID>
        let name: String
        let axis, pivot: SIMD3<Double>
        let gain: Double
    }

    /// Gravity torque components in the plane normal to a rotor.
    struct Couple: Sendable {
        let gain, cosine, sine: Double
    }

    struct Inertia: Sendable {
        var mass = 0.0
        var effective = 0.0
        var fallbackCount = 0
        var axialGravity = 0.0
        var couples = [Couple]()

        mutating func add(_ properties: PhysicalMassProperties, axis n: SIMD3<Double>, pivot: SIMD3<Double>,
                          gain: Double, lead: Double, gravity g: SIMD3<Double>) {
            let kg = properties.mass
            mass += kg
            effective += kg * lead * lead
            axialGravity += kg * lead * simd_dot(g, n)
            guard gain != 0 else { return }
            let r = (properties.centroid - pivot) / 1000
            let tangent = simd_cross(n, r)
            let products = SIMD3(n.x * n.y, n.x * n.z, n.y * n.z)
            let polar = simd_dot(n * n, properties.diagonal) + 2 * simd_dot(products, properties.offDiagonal)
            effective += gain * gain * (polar + kg * simd_length_squared(tangent))
            couples.append(Couple(gain: gain, cosine: gain * kg * simd_dot(tangent, g),
                                  sine: gain * kg * simd_dot(simd_cross(n, tangent), g)))
        }
    }

    /// Only fixed, constant-ratio shafts driven by the same input qualify.
    /// Reversing the authored hinge reverses the sign of all dependent drives.
    static func rotors(_ m: InteractiveMotion, in part: PartEvaluation) throws -> [Rotor] {
        let n = m.axis.direction
        guard m.kind == .hinge, let rig = part.package.manifest.compoundMotion,
              let master = rig.joints.first(where: { $0.bodies.contains(m.primary) }),
              simd_length(simd_cross(master.pivot - m.axis.origin, n)) < 0.1,
              abs(simd_dot(simd_normalize(master.axis), n)) > 0.999999,
              let input = (0..<3).first(where: { abs(master.ratios[$0]) > 1e-10 }) else { return [] }
        func eligible(_ joint: CompoundMotion.Joint) -> Bool {
            joint.parent == nil && !joint.linear && joint.swing == nil && joint.indicator == nil &&
                joint.track == nil && joint.stepDegrees == nil && joint.pickup == nil && joint.liftLever == nil &&
                (0..<3).allSatisfy { $0 == input || joint.ratios[$0] == 0 }
        }
        guard eligible(master) else { return [] }
        let ratio = master.ratios[input] * (simd_dot(master.axis, n) < 0 ? -1 : 1)
        var result = [Rotor](), seen = Set<CADID>()
        for joint in rig.joints where eligible(joint) && joint.ratios[input] != 0 {
            let primary = joint.bodies.contains(m.primary)
            let bodies = primary ? m.members.union(joint.bodies) : Set(joint.bodies)
            let gain = primary ? 1 : joint.ratios[input] / ratio
            guard seen.isDisjoint(with: bodies), abs(gain) <= 10000 else {
                throw MCPFailure("Check the rotor ratios and duplicate bodies or turn off Linked rotors.")
            }
            seen.formUnion(bodies)
            result.append(.init(bodies: bodies, name: joint.name,
                                axis: primary ? n : simd_normalize(joint.axis), pivot: primary ? m.axis.origin : joint.pivot,
                                gain: gain))
        }
        return seen == m.members ? [] : result
    }

    static func prepare(motion m: InteractiveMotion, in part: PartEvaluation, geometry: GeometryService,
                        setup: Setup, start: Double? = nil, velocity: Double = 0) async throws -> Self {
        try setup.validate()
        let rotors = setup.linkedRotors ? try Self.rotors(m, in: part) : []
        guard !setup.stopAtContact || rotors.isEmpty else {
            throw MCPFailure("Contact checking follows a single assembly branch. Turn off Linked rotors first.")
        }
        guard !setup.continuous || (m.kind == .hinge && m.span + 1e-10 >= 2 * .pi && !setup.stopAtContact &&
                                     (setup.stiffness ?? 0) == 0) else {
            throw MCPFailure("Free spin needs a full-turn hinge with zero spring rate and contact checking off.")
        }
        let solids = Dictionary(uniqueKeysWithValues: part.assembledBodies.map { ($0.id, $0.scene.solid) })
        let densities = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0.densityKgM3) })
        var gravity = SIMD3<Double>.zero
        gravity[setup.gravityAxis == .x ? 0 : setup.gravityAxis == .y ? 1 : 2] = setup.gravity
        var inertia = Inertia()
        func add(_ ids: Set<CADID>, axis: SIMD3<Double>, pivot: SIMD3<Double>, gain: Double, lead: Double) async throws {
            guard !ids.isEmpty else { return }
            let members = ids.sorted()
            let shapes = members.compactMap { solids[$0] }
            guard shapes.count == members.count else { throw MCPFailure("Make every moving solid active in this configuration.") }
            let values = members.map { id -> Double in
                if let density = setup.densityKgM3 ?? (densities[id] ?? nil) { return density }
                inertia.fallbackCount += 1
                return 2700
            }
            let p = try await geometry.physicalMassProperties(of: shapes, densitiesKgM3: values)
            inertia.add(p, axis: axis, pivot: pivot, gain: gain, lead: lead, gravity: gravity)
        }
        if rotors.isEmpty {
            let lead = m.angular ? m.lead / (2000 * .pi) : 1
            try await add(m.members.subtracting(m.translating), axis: m.axis.direction, pivot: m.axis.origin,
                          gain: m.angular ? 1 : 0, lead: m.kind == .screw ? 0 : lead)
            try await add(m.translating, axis: m.axis.direction, pivot: m.axis.origin, gain: 0, lead: lead)
        } else {
            for rotor in rotors {
                try Task.checkCancellation()
                try await add(rotor.bodies, axis: rotor.axis, pivot: rotor.pivot, gain: rotor.gain, lead: 0)
            }
        }
        var stops = [Bool: InteractiveMotion.ContactLimit]()
        if setup.stopAtContact {
            for direction in [false, true] {
                try Task.checkCancellation()
                let end = direction ? m.limits.upperBound : m.limits.lowerBound
                stops[direction] = try await m.contactLimit(toward: end, in: part, using: geometry)
            }
        }
        let limits = (stops[false]?.position ?? m.limits.lowerBound)...(stops[true]?.position ?? m.limits.upperBound)
        let rate = setup.stiffness ?? (m.spring?.rateNPerMM ?? 0) * 1000
        var run = try Self(setup: setup, inertia: inertia, angular: m.angular, saved: m.saved,
                           limits: limits, stiffness: rate, neutral: setup.neutral ?? m.spring?.neutralMM ?? m.saved,
                           rotors: rotors, stops: stops)
        try run.release(at: start ?? m.saved, velocity: velocity)
        return run
    }

    struct Sample: Encodable, Sendable {
        let seconds, position, speed, kineticJ, springJ, gravityLoad, springLoad, travel: Double
        let impacts: Int
    }
    let setup: Setup
    let inertia: Inertia
    let angular: Bool
    let saved: Double
    let limits: ClosedRange<Double>
    let stiffness, neutral, damping: Double
    let rotors: [Rotor]
    let stops: [Bool: InteractiveMotion.ContactLimit]
    let scale: Double
    private let timeStep: Double
    private(set) var position: Double
    private(set) var seconds = 0.0, speed = 0.0, travel = 0.0, peakSpeed = 0.0
    private(set) var impacts = 0
    private(set) var trace = [Double]()

    init(setup: Setup, inertia: Inertia, angular: Bool, saved: Double, limits: ClosedRange<Double>,
         stiffness: Double = 0, neutral: Double = 0, rotors: [Rotor] = [],
         stops: [Bool: InteractiveMotion.ContactLimit] = [:]) throws {
        try setup.validate()
        self.setup = setup; self.inertia = inertia; self.angular = angular
        self.saved = saved; self.limits = limits; self.stiffness = stiffness; self.neutral = neutral
        self.rotors = rotors; self.stops = stops
        damping = setup.damping ?? inertia.effective * 0.65
        position = saved
        scale = angular ? 1 : 0.001
        let gravitySlope = inertia.couples.reduce(0.0) { $0 + abs($1.gain) * hypot($1.sine, $1.cosine) }
        let frequency = sqrt((stiffness + gravitySlope) / inertia.effective)
        guard (1e-14...1e14).contains(inertia.effective), frequency <= 5000 else {
            throw MCPFailure("Reduce the spring rate or increase the moving inertia to resolve this motion.")
        }
        timeStep = 1 / max(480, 12 * frequency)
    }

    mutating func release(at value: Double, velocity: Double) throws {
        guard (limits.contains(value) || (setup.continuous && abs(value) <= 1e9)), abs(velocity) <= speedLimit else {
            throw MCPFailure("Release within the verified travel and use a speed within ±\(Int(speedLimit)) \(angular ? "rad/s" : "mm/s").")
        }
        position = value; speed = velocity; seconds = 0; travel = 0; impacts = 0
        peakSpeed = abs(velocity); trace = [velocity]
    }

    var speedLimit: Double { angular ? 2000 : 100_000 }
    var peakEnergyJ: Double { 0.5 * inertia.effective * pow(peakSpeed * scale, 2) }
    var sample: Sample {
        let x = (position - neutral) * scale
        return Sample(seconds: seconds, position: position, speed: speed,
                      kineticJ: 0.5 * inertia.effective * pow(speed * scale, 2), springJ: stiffness * x * x / 2,
                      gravityLoad: gravity(at: position), springLoad: -stiffness * x, travel: travel, impacts: impacts)
    }

    private func gravity(at value: Double) -> Double {
        var force = inertia.axialGravity
        for term in inertia.couples {
            let phase = (value - saved) * term.gain
            force += term.cosine * cos(phase) + term.sine * sin(phase)
        }
        return force
    }

    func wrapped(_ value: Double) -> Double {
        guard setup.continuous && !limits.contains(value) else { return value }
        let period = 2 * Double.pi
        let t = (value - limits.lowerBound).truncatingRemainder(dividingBy: period)
        return limits.lowerBound + (t < 0 ? t + period : t)
    }

    /// Implicit midpoint for the spring and viscous load. The midpoint spring
    /// exactly exchanges kinetic and elastic energy in a free oscillator.
    /// Dry friction uses a static interval at rest and never launches a body.
    private mutating func step(_ h: Double, splits: Int = 8) throws {
        let v = speed * scale, mass = inertia.effective
        let mid = position + h * speed / 2
        let external = setup.load + gravity(at: mid) - stiffness * (position - neutral) * scale
        // A stationary load against a stop is a reaction, never a fictitious impact or speed peak.
        if v == 0 && !setup.continuous {
            if position == limits.lowerBound && external <= setup.friction { return }
            if position == limits.upperBound && external >= -setup.friction { return }
        }
        let viscous = damping + stiffness * h / 2
        let drag = viscous * h / (2 * mass)
        let denominator = mass + viscous * h / 2
        var next: Double
        var displacement: Double?
        if v == 0 && abs(external) <= setup.friction {
            next = 0
        } else if drag >= 1 || (stiffness == 0 && inertia.couples.isEmpty) {
            let exact = DynamicDrive.step(startRadS: v, seconds: h, inertiaKgM2: mass, torqueNM: external,
                                     frictionNM: setup.friction, dampingNMS: damping)
            next = exact.speedRadS; displacement = exact.deltaRad
        } else {
            let direction = (v == 0 ? external : v) < 0 ? -1.0 : 1.0
            next = v + h * (external - direction * setup.friction - viscous * v) / denominator
            if next * v < 0 && abs(external) <= setup.friction { next = 0 }
        }
        let trial = position + (displacement ?? (h * (v + next) / 2)) / scale
        let bounded = setup.continuous ? trial : min(limits.upperBound, max(limits.lowerBound, trial))
        // Resolve the impact near its actual time and integrate the remainder
        // on the rebound. Bound subdivision even for very short travel ranges.
        if bounded != trial, splits > 0, position != bounded {
            try step(h / 2, splits: splits - 1)
            try step(h / 2, splits: splits - 1)
            return
        }
        guard trial.isFinite, abs(next) / scale <= speedLimit else {
            throw MCPFailure("Speed exceeded the playback range. Reduce the load or increase resistance.")
        }
        peakSpeed = max(peakSpeed, abs(next / scale))
        if !setup.continuous && ((bounded == limits.upperBound && next > 0) || (bounded == limits.lowerBound && next < 0)) {
            impacts += 1
            next = -next * setup.restitution
            let pressing = (bounded == limits.upperBound && external > 0) || (bounded == limits.lowerBound && external < 0)
            if abs(next) < 1e-8 || limits.lowerBound == limits.upperBound ||
                (pressing && abs(next) < abs(external) * timeStep / (2 * mass)) { next = 0 }
        }
        travel += abs(bounded - position)
        position = bounded; speed = next / scale
    }

    /// Decouple the sampling cadence from the integration grid. Changing chart
    /// resolution never changes the measured peaks, impacts or final pose.
    mutating func test(seconds duration: Double, samples: Int) throws -> [Sample] {
        guard (0.001...60).contains(duration), (2...721).contains(samples) else {
            throw MCPFailure("Choose 0.001–60 seconds and 2–721 samples.")
        }
        let count = Int(ceil(duration / timeStep)), h = duration / Double(count)
        guard count * max(1, inertia.couples.count) <= 10_000_000 else {
            throw MCPFailure("Shorten the test or reduce the number of linked shafts.")
        }
        var rows = [sample]
        for index in 1...count {
            if index % 128 == 1 { try Task.checkCancellation() }
            let previous = self
            try step(h)
            seconds = Double(index) * h
            while rows.count < samples - 1 && rows.count * count <= index * (samples - 1) {
                var probe = previous
                let t = Double(rows.count) * duration / Double(samples - 1)
                try probe.step(max(0, t - previous.seconds))
                probe.seconds = t
                rows.append(probe.sample)
            }
        }
        seconds = duration
        rows.append(sample)
        return rows
    }

    mutating func advance(_ elapsed: Double) throws {
        guard elapsed.isFinite, (0...60).contains(elapsed) else { throw MCPFailure("Use up to 60 seconds per test.") }
        let steps = max(1, Int(ceil(elapsed / timeStep)))
        for i in 0..<steps {
            if i % 128 == 0 { try Task.checkCancellation() }
            try step(elapsed / Double(steps))
        }
        seconds += elapsed
        if trace.count == 160 { trace.removeFirst() }
        trace.append(speed)
    }
}
