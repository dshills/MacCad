import Foundation
import MacCadSketch
import os
import simd

/// A kinematic study relative to the saved assembly. Stages are in transmission order.
public struct MotorDrive: Codable, Equatable, Sendable {
    public enum Kind: String, CaseIterable, Codable, Sendable {
        case motor, gear, worm, belt, crossedBelt, rack, feed, orbit, carrier, lockedCarrier, planet, rotateTrack, slideTrack
        public var isCarrier: Bool { self == .carrier || self == .lockedCarrier }
        public var keyed: Bool { self == .rotateTrack || self == .slideTrack }
        public var linear: Bool { self == .rack || self == .feed || self == .slideTrack }
        public var canDrive: Bool { !linear && self != .orbit && self != .planet && !keyed }
    }

    /// Independent, synchronized travel relative to the authored pose, in degrees or mm.
    public struct Track: Codable, Equatable, Sendable {
        public enum Curve: String, Codable, CaseIterable, Sendable { case linear, smooth }
        public struct Key: Codable, Equatable, Sendable {
            public var fraction, value: Double
            public init(fraction: Double, value: Double) { self.fraction = fraction; self.value = value }
        }
        public var keys: [Key]; public var cycles: Int; public var curve: Curve
        public init(keys: [Key], cycles: Int = 1, curve: Curve = .smooth) {
            self.keys = keys; self.cycles = cycles; self.curve = curve
        }

        fileprivate func validate(linear: Bool) throws {
            guard (2...128).contains(keys.count), (1...1000).contains(cycles),
                  keys.first == Key(fraction: 0, value: 0), keys.last?.fraction == 1,
                  zip(keys, keys.dropFirst()).allSatisfy({ $0.fraction < $1.fraction }),
                  keys.allSatisfy({ abs($0.value) <= (linear ? 100000 : 36000000) }) else {
                throw SketchError.invalid("Use 2–128 increasing keys from 0 to 1, starting at zero travel, and 1–1,000 cycles.")
            }
            if cycles > 1, let end = keys.last?.value, end != 0, linear || end.truncatingRemainder(dividingBy: 360) != 0 {
                throw SketchError.invalid("A repeated track must return to its start or finish on a whole turn.")
            }
        }

        public func value(at fraction: Double) -> Double {
            let time = fraction * Double(cycles)
            let t = fraction == 1 ? 1 : time - floor(time)
            // Dynamics can resolve thousands of keys. Locate the segment
            // without walking the entire response for each animation frame.
            var low = 1, high = keys.count
            while low < high {
                let mid = (low + high) / 2
                if keys[mid].fraction < t { low = mid + 1 } else { high = mid }
            }
            guard low < keys.count else { return 0 }
            let a = keys[low-1], b = keys[low]
            let u = (t - a.fraction) / (b.fraction - a.fraction)
            let scale = curve == .smooth ? u * u * (3 - 2 * u) : u
            return a.value + (b.value - a.value) * scale
        }

        /// Bound distance along the track, including excursions that return to the same value.
        /// Each smooth segment has normalized slope at most 1.5 and never overshoots.
        fileprivate func travel(in range: ClosedRange<Double>) -> Double {
            let start = (range.lowerBound * Double(cycles)).nextDown
            let end = (range.upperBound * Double(cycles)).nextUp
            let first = floor(start), last = floor(end)
            var distance = 0.0
            for (a, b) in zip(keys, keys.dropFirst()) {
                func portion(_ lower: Double, _ upper: Double) -> Double {
                    let length = max(0, min(upper, b.fraction) - max(lower, a.fraction))
                    return min(1, (curve == .smooth ? 1.5 : 1) * length / (b.fraction - a.fraction))
                }
                let scale = first == last ? portion(start - first, end - last)
                    : portion(start - first, 1) + (last - first - 1) + portion(0, end - last)
                distance += scale * abs(b.value - a.value)
            }
            return distance
        }
    }
    public enum Axis: String, CaseIterable, Codable, Sendable {
        case x, y, z
        public var vector: SIMD3<Double> {
            switch self { case .x: return .init(1,0,0); case .y: return .init(0,1,0); case .z: return .init(0,0,1) }
        }
    }
    public struct Stage: Codable, Equatable, Sendable {
        public var body: CADID; public var kind: Kind; public var axis: Axis
        public var driver: CADID?
        /// Internal ring, fixed in reduction or clutched to the sun in direct drive.
        public var fixedRing: CADID?; public var followers: [CADID]?; public var pivot: SIMD3<Double>?
        /// Optional pitch diameter for non-gear wheels. Native gear diameters come from the feature.
        public var diameterMM, feedMM: Double?
        /// Absolute spin turns about a moving pivot per carrier revolution.
        public var spinTurns: Double?; public var track: Track?; public var contact: IndexContact?
        /// Travel of a spring-loaded carriage relative to its commanded anchor.
        public var slider: Slider?; public var transmission: Transmission?; public var independentRPM: Double?
        public var rotor: Rotor?
        public var crossTravel: Track?
        /// Circular cam on a previous rotation track acting on this flat slide.
        public var eccentric: CADID?; public var reverse: Bool?
        public init(body: CADID, kind: Kind, axis: Axis, driver: CADID? = nil, fixedRing: CADID? = nil, followers: [CADID]? = nil,
                    pivot: SIMD3<Double>? = nil, diameterMM: Double? = nil, feedMM: Double? = nil,
                    spinTurns: Double? = nil, reverse: Bool? = nil, track: Track? = nil, contact: IndexContact? = nil) {
            self.body = body; self.kind = kind; self.axis = axis; self.driver = driver; self.fixedRing = fixedRing; self.followers = followers
            self.pivot = pivot; self.diameterMM = diameterMM; self.feedMM = feedMM; self.reverse = reverse
            self.spinTurns = spinTurns; self.track = track; self.contact = contact
        }
        public var members: [CADID] {
            [body] + (followers ?? []) + (kind == .lockedCarrier ? fixedRing.map { [$0] } ?? [] : [])
        }
    }

    public var rpm, turns: Double; public var stages: [Stage]; public var load: Load?; public var intent: Intent?
    public var clock: Clock { Clock(rpm: rpm, turns: turns, load: load) }
    public init(rpm: Double, turns: Double, stages: [Stage]) { self.rpm = rpm; self.turns = turns; self.stages = stages }

    public func validate() throws {
        guard (0.1...3000).contains(abs(rpm)), (0.001...1000).contains(turns), (1...100).contains(stages.count) else {
            throw SketchError.invalid("Use 0.1–3,000 RPM in either direction, 0.001–1,000 turns and 1–100 stages.")
        }
        try load?.validate()
        try intent?.validate()
        if intent != nil && stages.filter({ $0.contact != nil }).count != 1 {
            throw SketchError.invalid("Choose one Geneva wheel for the indexing requirements.")
        }
        guard clock.duration.isFinite, clock.duration <= 600001 else {
            throw SketchError.invalid("Reduce the drive time or raise available torque.")
        }
        var used = Set<CADID>(), sources = Set<CADID>()
        for (index, stage) in stages.enumerated() {
            guard (stage.kind == .motor) == (index == 0),
                  (stage.kind == .motor || stage.kind.keyed) ? stage.driver == nil : stage.driver.map(sources.contains) == true else {
                throw SketchError.invalid("Begin with one motor. Add independent tracks or drive later stages from an earlier rotating wheel.")
            }
            if let contact = stage.contact {
                guard stage.kind == .rotateTrack, stage.track == nil, stage.reverse != true,
                      turns == 1, (3...32).contains(contact.slots),
                      stages[0].members.contains(contact.roller), stage.members.contains(contact.wheel) else {
                    throw SketchError.invalid("Use one crank revolution, a roller on the motor and a 3–32 slot wheel on the index stage. Remove angle keys and reverse only the motor.")
                }
            } else if let cam = stage.eccentric {
                guard stage.kind == .slideTrack, stage.track == nil, stage.reverse != true, used.contains(cam) else {
                    throw SketchError.invalid("Choose an eccentric on an earlier rotating shaft and remove slide keys and reverse.")
                }
            } else if let speed = stage.independentRPM {
                guard stage.kind == .rotateTrack, stage.track == nil, (0.001...30000).contains(abs(speed)),
                      clock.duration * abs(speed) <= 6000000 else {
                    throw SketchError.invalid("Choose an independent rotation speed up to 30,000 RPM and at most 100,000 turns.")
                }
            } else if stage.kind.keyed != (stage.track != nil) {
                throw SketchError.invalid("Supply keys only for rotation or slide tracks.")
            }
            guard stage.slider == nil || (stage.kind == .slideTrack && stage.track != nil),
                  stage.transmission == nil || (stage.kind == .rotateTrack && stage.track != nil),
                  stage.crossTravel == nil || (stage.kind == .slideTrack && stage.axis != .z && stage.track != nil),
                  stage.independentRPM == nil || (stage.contact == nil && stage.eccentric == nil),
                  stage.contact == nil || stage.eccentric == nil else {
                throw SketchError.invalid("Use a spring or Z transfer on a slide, and backlash or ratchet on a rotation track.")
            }
            if let rotor = stage.rotor {
                guard stage.kind == .rotateTrack, stage.track != nil, stage.reverse != true, stage.transmission == nil else {
                    throw SketchError.invalid("Use rotor dynamics with forward rotation keys and no separate pawl. Reverse the keys to reverse the input.")
                }
                try rotor.validate()
            }
            try stage.slider?.validate()
            try stage.crossTravel?.validate(linear: true)
            try stage.track?.validate(linear: stage.kind.linear)
            guard (stage.kind.isCarrier) == (stage.fixedRing != nil) else {
                throw SketchError.invalid("Choose a fixed internal ring only for a planet carrier.")
            }
            if stage.kind.isCarrier || stage.kind == .planet {
                guard stage.pivot == nil, stage.reverse != true else {
                    throw SketchError.invalid("The sun sets the carrier center and direction. Reverse the sun to reverse the drive.")
                }
            }
            if stage.kind.canDrive { sources.formUnion(stage.members) }
            guard stage.kind == .orbit ? (0...100000).contains(stage.spinTurns ?? -1) : stage.spinTurns == nil else {
                throw SketchError.invalid("Set 0–100,000 spin turns per carrier revolution only for an orbit.")
            }
            for id in stage.members where !used.insert(id).inserted {
                throw SketchError.invalid("Each moving body belongs to one stage only.")
            }
            if let diameter = stage.diameterMM, !(0.001...100000).contains(diameter) || !stage.kind.canDrive {
                throw SketchError.invalid("Use a positive pitch diameter on a rotating stage.")
            }
            if let p = stage.pivot, stage.kind.linear || !(0..<3).allSatisfy({ RigidTransform.pivotRange.contains(p[$0]) }) {
                throw SketchError.invalid("Choose a rotation center inside the modeling range.")
            }
            guard stage.kind == .feed ? (0.000001...100000).contains(stage.feedMM ?? 0) : stage.feedMM == nil else {
                throw SketchError.invalid("Supply a positive distance per revolution only for a feed.")
            }
        }
        guard used.isDisjoint(with: stages.filter { $0.kind == .carrier }.compactMap(\.fixedRing)) else {
            throw SketchError.invalid("Keep the fixed ring out of all moving stages and follower lists.")
        }
        guard used.count <= GeometryService.maximumAssemblyBodyCount else { throw SketchError.invalid("Too many moving bodies.") }
    }

    public struct Motion: Sendable, Equatable {
        public let pivot: SIMD3<Double>, axis: SIMD3<Double>, angle: Double, translation: SIMD3<Double>
        public let carrierPivot: SIMD3<Double>?
        public static func rotation(pivot: SIMD3<Double>, axis: SIMD3<Double>, angle: Double) -> Self {
            .init(pivot: pivot, axis: axis, angle: angle, translation: .zero, carrierPivot: nil)
        }
        public var transform: RigidTransform {
            // The viewport consumes an axis-angle. The kernel and MCP take
            // ordered world X/Y/Z angles, which differ for composite axes.
            let turn = angle.remainder(dividingBy: 2 * .pi)
            var rotation = axis * turn
            if turn != 0 && [axis.x,axis.y,axis.z].filter({ $0 != 0 }).count > 1 {
                let q = simd_quatd(angle: turn, axis: simd_normalize(axis))
                rotation = AssemblyRigidPose(rotation:q, translation:.zero).editableTransform.rotation
            }
            return .init(rotation: rotation, translation: translation, pivot: angle == 0 ? nil : .custom(pivot))
        }
    }
    public struct Resolved: Sendable {
        public struct Step: Sendable {
            public let stage: Stage; public let pivot: SIMD3<Double>
            /// Revolutions (or millimeters for linear stages) per motor revolution.
            public let ratio: Double; public let pitch: Double?; fileprivate let carrier: Int?
            public internal(set) var indexer: IndexGeometry? = nil
            public internal(set) var response: Response? = nil
            public internal(set) var cam: Cam? = nil
        }
        public let drive: MotorDrive; public let steps: [Step]; fileprivate let evaluationID: UUID
        public var duration: Double { drive.clock.duration }
        public internal(set) var envelopeMM: Double = 0
        fileprivate var stepIndices = [CADID: Int]()
        private func owner(of id: CADID) -> Step? { stepIndices[id].map { steps[$0] } }
        /// Signed angle swept by the input shaft over the entire study.
        public var inputAngle: Double { (drive.rpm < 0 ? -1 : 1) * drive.turns * steps[0].ratio * 2 * .pi }
        /// Monotone interpolation keeps each leg inside its two keys. A track
        /// can finish at zero and still need space on both sides of the origin.
        public var trackExtrema: [CADID: [Motion]] {
            var result = [CADID: [Motion]]()
            for step in steps {
                guard let track = step.stage.track else { continue }
                let values = track.keys.map(\.value)
                var extrema = [values.min(), values.max()].compactMap { $0 }.map { value in
                    let amount = value * step.ratio, axis = step.stage.axis.vector
                    return Motion(pivot: step.pivot, axis: axis, angle: step.stage.kind.linear ? 0 : amount * .pi / 180,
                                  translation: step.stage.kind.linear ? amount * axis : .zero, carrierPivot: nil)
                }
                if let transfer = step.stage.crossTravel {
                    let z = transfer.keys.map(\.value)
                    extrema = extrema.flatMap { motion in
                        [z.min(),z.max()].compactMap { $0 }.map { height in
                            Motion(pivot: motion.pivot, axis: motion.axis, angle: motion.angle,
                                   translation: motion.translation + SIMD3(0,0,height), carrierPivot: nil)
                        }
                    }
                }
                for id in step.stage.members { result[id] = extrema }
            }
            return result
        }
        public func pose(at fraction: Double) -> [CADID: Motion] {
            let progress = drive.clock.position(fraction)
            let input = (drive.rpm < 0 ? -1.0 : 1.0) * drive.turns * progress
            var result = Dictionary<CADID, Motion>(minimumCapacity:stepIndices.count)
            for step in steps {
                let axis = step.stage.axis.vector
                let amount: Double
                if let cam = step.cam {
                    amount = cam.lift(at: progress)
                } else if let indexer = step.indexer {
                    amount = indexer.angle(at: progress) / (2 * .pi)
                } else if let track = step.stage.track {
                    amount = step.ratio * track.value(at: progress) / (step.stage.kind.linear ? 1 : 360)
                } else {
                    amount = step.ratio * input
                }
                let parent = step.carrier.map { steps[$0] }
                let translation: SIMD3<Double>
                if let parent {
                    let offset = step.pivot - parent.pivot
                    let orbit = simd_quatd(angle: parent.ratio * input * 2 * .pi, axis: axis)
                    translation = orbit.act(offset) - offset
                } else {
                    let cross = step.stage.crossTravel?.value(at: progress) ?? 0
                    translation = step.stage.kind.linear ? amount * axis + SIMD3(0, 0, cross) : .zero
                }
                let motion = Motion(pivot: step.pivot, axis: axis, angle: step.stage.kind.linear ? 0 : amount * 2 * .pi,
                                    translation: translation, carrierPivot: parent?.pivot)
                for body in step.stage.members { result[body] = motion }
            }
            return result
        }

        /// In a frame rotating with either member of a coaxial pair, the other
        /// member only spins about the shared line. If either solid is unchanged
        /// by this spin, the distance (including its upper limit) is constant.
        public func invariantPair(between a: EvaluatedBody, and b: EvaluatedBody, using geometry: GeometryService)
            async throws -> (body: CADID, axis: Axis)? {
            let lhs = owner(of: a.id), rhs = owner(of: b.id)
            guard lhs?.stage.body != rhs?.stage.body, let reference = lhs ?? rhs else { return nil }
            let axis = reference.stage.axis
            for step in [lhs, rhs].compactMap({ $0 }) {
                guard !step.stage.kind.linear, step.carrier == nil, step.stage.axis == axis,
                      simd_cross(step.pivot - reference.pivot, axis.vector) == .zero else { return nil }
            }
            let line = AssemblyAxis(origin: reference.pivot, direction: axis.vector)
            for body in [a, b] {
                try Task.checkCancellation()
                if try await geometry.isRotationInvariant(body.scene.solid, about: line) { return (body.id, axis) }
            }
            return nil
        }

        /// A turned body about a parallel, displaced axis has the same occupied
        /// material as the original translated along its center's circle.
        public struct EccentricRotation: Sendable {
            public let body: CADID
            public let axis: Axis
            public let radius, turns: Double

            /// Over the entire interval the distance can change by at most the
            /// arc length. Between any two poses the displacement is at most 2r.
            public func variation(over fraction: Double) -> Double {
                radius * (2 * .pi * turns * fraction) * (1 + 1e-12)
            }
        }

        public func eccentricRotation(between a: EvaluatedBody, and b: EvaluatedBody, using geometry: GeometryService)
            async throws -> EccentricRotation? {
            let lhs = owner(of: a.id), rhs = owner(of: b.id)
            guard (lhs == nil) != (rhs == nil), let step = lhs ?? rhs else { return nil }
            return try await eccentricRotation(of: lhs == nil ? b : a, step: step, using: geometry)
        }

        fileprivate func eccentricRotation(of body: EvaluatedBody, step: Step, using geometry: GeometryService)
            async throws -> EccentricRotation? {
            guard drive.load == nil, !step.stage.kind.linear, step.carrier == nil, step.stage.track == nil else { return nil }
            let props = body.scene.properties, axis = step.stage.axis.vector
            let center = (props.minimum + props.maximum) * 0.5
            let radius = simd_length(simd_cross(center - step.pivot, axis))
            let turns = abs(step.ratio * drive.turns)
            guard radius > 1e-9, turns > 0, turns.isFinite,
                  try await geometry.isRotationInvariant(body.scene.solid,
                      about: AssemblyAxis(origin: center, direction: axis)) else { return nil }
            return EccentricRotation(body: body.id, axis: step.stage.axis, radius: radius, turns: turns)
        }

        /// Separation of projected solid bounds along an axis neither stage can change.
        /// A linear track preserves both transverse coordinates. Rotation and the
        /// optional carrier orbit preserve the coordinate parallel to their axis.
        public func fixedSeparation(between a: EvaluatedBody, and b: EvaluatedBody) -> (axis: Axis, distance: Double)? {
            let stages = [owner(of: a.id), owner(of: b.id)].compactMap { $0 }
            let x = a.scene.properties, y = b.scene.properties
            let separation = simd_max(x.minimum - y.maximum, y.minimum - x.maximum)
            var best: (axis: Axis, distance: Double)?
            for axis in Axis.allCases {
                guard stages.allSatisfy({ step in
                    if step.stage.crossTravel != nil && axis == .z { return false }
                    return step.stage.kind.linear ? step.stage.axis != axis : step.stage.axis == axis
                }) else { continue }
                let distance = simd_dot(separation, axis.vector)
                if distance > (best?.distance ?? 0) { best = (axis, distance) }
            }
            return best
        }

        /// Total variation of the separation cannot exceed the sum of both bodies'
        /// maximum point travel. Use unwrapped arc lengths, including a moving pivot.
        public func gapTravelBound(between a: EvaluatedBody, and b: EvaluatedBody,
                                   in range: ClosedRange<Double>) -> Double {
            let lhs = owner(of: a.id), rhs = owner(of: b.id)
            if lhs?.stage.body == rhs?.stage.body { return 0 }
            let clock = drive.clock
            let range = clock.position(range.lowerBound)...clock.position(range.upperBound)
            let turns = drive.turns * (range.upperBound - range.lowerBound)
            func travel(_ step: Step?, _ body: EvaluatedBody) -> Double {
                guard let step else { return 0 }
                let stage = step.stage
                let input: Double
                if let cam = step.cam {
                    return cam.radius * cam.command.travel(in: range) * .pi / 180
                } else if let indexer = step.indexer {
                    // Travel is monotonic through take-up, drive and seating.
                    input = abs(indexer.angle(at: range.upperBound) - indexer.angle(at: range.lowerBound)) / (2 * .pi)
                } else {
                    input = stage.track.map { $0.travel(in: range) / (stage.kind.linear ? 1 : 360) } ?? turns
                }
                let amount = abs(step.ratio) * input
                if stage.kind.linear { return amount + (stage.crossTravel?.travel(in: range) ?? 0) }
                let box = body.scene.properties, axis = stage.axis.vector
                let extent = simd_max(simd_abs(box.minimum - step.pivot), simd_abs(box.maximum - step.pivot))
                var arc = amount * simd_length(simd_cross(extent, axis))
                if let index = step.carrier {
                    let carrier = steps[index]
                    arc += turns * abs(carrier.ratio) * simd_length(simd_cross(step.pivot - carrier.pivot, axis))
                }
                return arc * 2 * .pi
            }
            return (travel(lhs, a) + travel(rhs, b)) * (1 + 1e-12)
        }

        /// An orbit with spin equal to its carrier turns as a single rigid
        /// body about the carrier axis. Coaxial shafts with identical speed
        /// share that motion too, even across separate clutch stages.
        func rigidGroups() -> [CADID: Int] {
            struct Rotation: Hashable {
                let axis: Axis
                let offset: SIMD3<Double>
                let ratio: Double
            }
            var rotations = [Rotation: Int]()
            var groups = [CADID: Int]()
            for (i, step) in steps.enumerated() {
                var group = i
                let center = step.carrier.map { steps[$0] } ?? step
                if !step.stage.kind.linear, step.stage.track == nil, center.stage.track == nil,
                   step.ratio == center.ratio, center.carrier == nil, !center.stage.kind.linear,
                   step.stage.axis == center.stage.axis {
                    let rotation = Rotation(axis: step.stage.axis, offset: simd_cross(center.pivot, step.stage.axis.vector),
                                            ratio: step.ratio)
                    group = rotations[rotation] ?? i
                    rotations[rotation] = group
                }
                for id in step.stage.members { groups[id] = group }
            }
            return groups
        }

        /// Reuse checks only after an entire pose passed on this immutable assembly.
        public struct Sampler: Sendable {
            fileprivate let motion: Resolved
            fileprivate let part: PartEvaluation
            fileprivate var verifiedStages = [CADID: Int]()

            public mutating func check(at fraction: Double, using geometry: GeometryService) async throws -> AssemblyInterference.Report {
                let report = try await motion.check(at: fraction, in: part, verifiedStages: verifiedStages, using: geometry)
                if verifiedStages.isEmpty && report.isComplete && !report.hasViolation {
                    verifiedStages = motion.rigidGroups()
                }
                return report
            }
        }

        public func sampler(in part: PartEvaluation) -> Sampler { Sampler(motion: self, part: part) }

        /// Sample actual transformed OCCT solids. A missing body or exhausted check budget is never a clear result.
        public func check(at fraction: Double, in part: PartEvaluation, using geometry: GeometryService) async throws -> AssemblyInterference.Report {
            try await check(at: fraction, in: part, verifiedStages: [:], using: geometry)
        }

        private func check(at fraction: Double, in part: PartEvaluation, verifiedStages: [CADID: Int],
                           using geometry: GeometryService) async throws -> AssemblyInterference.Report {
            try Task.checkCancellation()
            guard evaluationID == part.evaluationID else {
                return .init(issues: [.poseUnavailable("The model changed. Resolve the motor drive again.")])
            }
            let assembled = part.assembledBodies
            var issues = part.rebuildIssues.map(AssemblyInterference.Issue.poseUnavailable)
            let unavailable = Set(part.active.keys).subtracting(assembled.map(\.id))
            issues += unavailable.sorted().map(AssemblyInterference.Issue.unavailableBody)
            guard issues.isEmpty else { return .init(issues: issues) }
            let poses = pose(at: fraction)
            let requests = assembled.map { body -> (body: EvaluatedBody, motion: MotorDrive.Motion?) in
                guard let pose = poses[body.id], pose.angle.remainder(dividingBy: 2 * .pi) != 0 || pose.translation != .zero else {
                    return (body, nil)
                }
                return (body, pose)
            }
            let bodies = try await geometry.interferencePoses(requests)
            return try await AssemblyInterference.check(solids: bodies, moving: Set(poses.keys),
                                                        gapRule: .init(minimum: 0, bodyID: nil),
                                                        verifiedStages: verifiedStages, using: geometry)
        }
    }

    private static let resolvedCache = OSAllocatedUnfairLock<[(evaluationID: UUID, drive: MotorDrive, resolved: Resolved)]>(initialState: [])

    public func resolve(in part: PartEvaluation) throws -> Resolved {
        if let cached = Self.resolvedCache.withLock({ entries -> Resolved? in
            guard let index = entries.firstIndex(where: { $0.evaluationID == part.evaluationID && $0.drive == self }) else { return nil }
            let entry = entries[index]
            if index != entries.count - 1 {
                entries.remove(at: index)
                entries.append(entry)
            }
            return entry.resolved
        }) {
            return cached
        }
        try validate()
        let bodies = Dictionary(uniqueKeysWithValues: part.assembledBodies.map { ($0.id, $0) })
        var screws = [CADID: LeadScrewParameters]()
        var gears = [CADID: SpurGearParameters](), racks = [CADID: GearRackParameters]()
        for feature in part.package.manifest.features {
            for output in feature.outputs {
                switch feature.parameters {
                case .spurGear(let gear): gears[output.bodyId] = gear
                case .leadScrew(let screw): screws[output.bodyId] = screw
                case .gearRack(let rack): racks[output.bodyId] = rack
                default: break
                }
            }
        }
        func wheel(_ id: CADID?, axis: SIMD3<Double>, internalGear: Bool) throws -> (gear: SpurGearParameters, center: SIMD3<Double>) {
            guard let id, let gear = gears[id], let version = part.active[id], bodies[id] != nil,
                  !gear.crossAxis, gear.isInternal == internalGear, gear.profileShift == 0, !gear.herringbone else {
                throw SketchError.invalid(internalGear ? "Select a stationary spur or single-helical internal gear." :
                                            "Select an external spur or single-helical gear with zero profile shift for the sun or planet.")
            }
            let placement = part.resolvedPlacement(for: version)
            guard simd_length(simd_cross(placement.rotation.act(SIMD3(0, 0, 1)), axis)) < 1e-8 else {
                throw SketchError.invalid("Align all planetary gear axes with the carrier axis.")
            }
            return (gear, placement.point(SIMD3(0, 0, gear.faceWidth / 2)))
        }

        var steps = [Resolved.Step]()
        for stage in stages {
            guard let body = bodies[stage.body], stage.members.allSatisfy({ bodies[$0] != nil }) else {
                throw SketchError.invalid("A motor body is unavailable. Repair or remove the stage.")
            }
            let bounds = body.scene.properties
            let axis = stage.axis.vector
            let mesh = body.scene.mesh
            // A lightening hole may be larger than the bore. Prefer a concentric rim.
            let mid = (bounds.minimum + bounds.maximum) * 0.5
            func radialDistance(_ center: SIMD3<Double>) -> Double {
                simd_length(simd_cross(center + mesh.origin - mid, axis))
            }
            let rim = mesh.circularEdges.filter { abs(simd_dot($0.normal, axis)) > 0.999999 }
                .min { radialDistance($0.center) < radialDistance($1.center) }
            var center = mid
            if let rim, radialDistance(rim.center) < 0.05 * simd_length(bounds.maximum - bounds.minimum) {
                let delta = mesh.origin + rim.center - mid
                center += delta - axis * simd_dot(delta, axis)
            }
            if let native = gears[stage.body], native.crossAxis, let version = part.active[stage.body] {
                center = part.resolvedPlacement(for: version).point(SIMD3(0, 0, native.faceWidth / 2))
            }
            if let pivot = stage.pivot { center = pivot }
            let gear = gears[stage.body]
            let pitch = gear?.pitchDiameter ?? stage.diameterMM
            var ratio = 1.0
            var carrier: Int?
            if let driver = stage.driver, let index = steps.firstIndex(where: { $0.stage.members.contains(driver) }) {
                let source = steps[index]
                let drivingGear = gears[driver]
                guard driver == source.stage.body || drivingGear != nil else {
                    throw SketchError.invalid("Drive from a stage body or a native gear on that shaft.")
                }
                let bevel = stage.kind == .gear && (drivingGear?.bevelMateTeeth != nil || gear?.bevelMateTeeth != nil)
                if (stage.kind == .gear || stage.kind == .rack) && !bevel &&
                    (gear?.crossAxis == true || drivingGear?.crossAxis == true) {
                    throw SketchError.invalid("Use a Worm stage for a worm and wheel. A rack needs a cylindrical pinion.")
                }
                if (!stage.kind.linear && stage.kind != .worm && !bevel && stage.axis != source.stage.axis) ||
                    (stage.kind == .rack && stage.axis == source.stage.axis) {
                    throw SketchError.invalid("Use parallel wheel axes and a perpendicular rack direction.")
                }
                if stage.kind == .gear || stage.kind == .rack, let drivingGear,
                   let module = gear?.module ?? racks[stage.body]?.module, abs(module - drivingGear.module) > 1e-7 {
                    throw SketchError.invalid("Meshing teeth need matching modules.")
                }
                if bevel {
                    guard let a = drivingGear, let b = gear, a.bevelMateTeeth == b.teeth, b.bevelMateTeeth == a.teeth,
                          let va = part.active[driver], let vb = part.active[stage.body],
                          let da = a.apexDistance, let db = b.apexDistance,
                          abs(a.helixAngle + b.helixAngle) < 1e-8,
                          abs(a.pressureAngleRadians - b.pressureAngleRadians) < 1e-8 else {
                        throw SketchError.invalid("Use reciprocal bevel tooth counts, equal pressure angles and opposite spiral angles.")
                    }
                    let pa = part.resolvedPlacement(for: va), pb = part.resolvedPlacement(for: vb)
                    let sa = simd_dot(pa.rotation.act(SIMD3(0,0,1)), source.stage.axis.vector)
                    let sb = simd_dot(pb.rotation.act(SIMD3(0,0,1)), axis)
                    guard stage.axis != source.stage.axis, abs(sa) > 1 - 1e-9, abs(sb) > 1 - 1e-9,
                          simd_distance(pa.point(SIMD3(0,0,da)), pb.point(SIMD3(0,0,db))) < 1e-4 else {
                        throw SketchError.invalid("Align the two bevel shafts at right angles with a shared pitch cone apex.")
                    }
                    ratio = (sa * sb > 0 ? -1.0 : 1.0) * source.ratio * Double(a.teeth) / Double(b.teeth)
                } else if stage.kind == .worm {
                    let signedStarts = drivingGear?.wormStarts ?? screws[driver].map { $0.hand == .right ? $0.starts : -$0.starts }
                    guard let signedStarts, let gear, !gear.isInternal, !gear.crossAxis,
                          let wormVersion = part.active[driver], let wheelVersion = part.active[stage.body] else {
                        throw SketchError.invalid("Drive a cylindrical external gear from a native worm or lead screw.")
                    }
                    if let worm = drivingGear, worm.wormStarts != nil {
                        guard abs(worm.module - gear.module) < 1e-8, !gear.herringbone,
                              abs(worm.pressureAngleRadians - gear.pressureAngleRadians) < 1e-8,
                              abs(gear.helixAngle - atan(Double(signedStarts) / Double(worm.teeth))) < 1e-7 else {
                            throw SketchError.invalid("Match the worm module, pressure angle and signed lead angle on the wheel.")
                        }
                    }
                    let wormAxis = source.stage.axis.vector
                    func aligned(_ version: BodyVersion, _ axis: SIMD3<Double>) -> Bool {
                        let actual = part.resolvedPlacement(for: version).rotation.act(SIMD3(0,0,1))
                        return simd_length(simd_cross(actual,axis)) < 1e-8
                    }
                    guard stage.axis != source.stage.axis, aligned(wormVersion,wormAxis), aligned(wheelVersion,axis) else {
                        throw SketchError.invalid("Align the motor and wheel with their native axes and keep them perpendicular.")
                    }
                    // A right-hand helix advances toward the negative input axis on positive rotation.
                    let sense = simd_dot(simd_cross(axis, source.pivot-center),wormAxis)
                    guard abs(sense) > 1e-6 else {
                        throw SketchError.invalid("Offset the wheel axis from the worm axis.")
                    }
                    let sign = (sense > 0) == (signedStarts > 0) ? -1.0 : 1.0
                    ratio = sign * source.ratio * Double(abs(signedStarts)) / Double(gear.teeth)
                } else if stage.kind.isCarrier || stage.kind == .planet {
                    guard stage.kind.isCarrier || (source.stage.kind.isCarrier && source.stage.body == driver) else {
                        throw SketchError.invalid("Choose an earlier planet carrier to drive the planet.")
                    }
                    let arm = stage.kind.isCarrier ? stage : source.stage
                    let sun = try wheel(arm.driver, axis: axis, internalGear: false)
                    let ring = try wheel(arm.fixedRing, axis: axis, internalGear: true)
                    func radius(_ point: SIMD3<Double>) -> Double {
                        simd_length(simd_cross(point - sun.center, axis))
                    }
                    func compatible(_ gear: SpurGearParameters) -> Bool {
                        abs(gear.module - sun.gear.module) < 1e-8 &&
                        abs(gear.pressureAngleRadians - sun.gear.pressureAngleRadians) < 1e-8 &&
                        abs(gear.helixAngle + sun.gear.helixAngle) < 1e-8
                    }
                    let difference = ring.gear.teeth - sun.gear.teeth
                    guard difference > 0, difference.isMultiple(of: 2), compatible(ring.gear),
                          radius(ring.center) < 1e-6, radius(source.pivot) < 1e-6 else {
                        throw SketchError.invalid("Center the sun and fixed ring on the same shaft. Match module and pressure angle, use opposite sun and ring helices and choose a positive even tooth-count difference.")
                    }
                    if stage.kind.isCarrier {
                        center = sun.center
                        ratio = stage.kind == .lockedCarrier ? source.ratio :
                            source.ratio * Double(sun.gear.teeth) / Double(sun.gear.teeth + ring.gear.teeth)
                    } else {
                        let planet = try wheel(stage.body, axis: axis, internalGear: false)
                        let orbit = (sun.gear.pitchDiameter + planet.gear.pitchDiameter) / 2
                        guard planet.gear.teeth == difference / 2, compatible(planet.gear),
                              abs(radius(planet.center) - orbit) < 1e-6 else {
                            throw SketchError.invalid("Use a matching planet with \(difference / 2) teeth at the sum of the pitch radii. Match the ring helix.")
                        }
                        for other in [sun, ring] {
                            let separation = abs(simd_dot(planet.center - other.center, axis))
                            guard separation < (planet.gear.faceWidth + other.gear.faceWidth) / 2 else {
                                throw SketchError.invalid("Place the planet across the faces of both the sun and the ring.")
                            }
                        }
                        center = planet.center
                        carrier = index
                        // Relative to the carrier, the ring runs backwards.
                        // The renderer needs absolute spin in the fixed frame.
                        ratio = arm.kind == .lockedCarrier ? source.ratio :
                            source.ratio * (1 - Double(ring.gear.teeth) / Double(planet.gear.teeth))
                    }
                } else if stage.kind == .orbit {
                    carrier = index
                    ratio = source.ratio * (stage.spinTurns ?? 0)
                } else if stage.kind == .feed {
                    ratio = source.ratio * (stage.feedMM ?? 0)
                } else {
                    guard let diameter = drivingGear?.pitchDiameter ?? source.pitch else {
                        throw SketchError.invalid("Set the driving pitch diameter or use a native gear.")
                    }
                    if stage.kind == .rack {
                        ratio = source.ratio * .pi * diameter
                    } else {
                        guard let pitch else { throw SketchError.invalid("Set the driven pitch diameter or use a native gear.") }
                        let internalMesh = (gear?.rimThickness != nil) != (drivingGear?.rimThickness != nil)
                        let opposite = stage.kind == .crossedBelt || (stage.kind == .gear && !internalMesh)
                        ratio = source.ratio * diameter / pitch * (opposite ? -1 : 1)
                    }
                }
            }
            if stage.reverse == true { ratio = -ratio }
            guard ratio.isFinite, abs(ratio * turns) <= 100000, ratio != 0 || stage.kind == .orbit else {
                throw SketchError.invalid("Reduce the motor travel or transmission ratio.")
            }
            var resolvedStage = stage
            var indexer: IndexGeometry?
            var response: Response?
            var cam: Cam?
            if let id = stage.eccentric {
                guard let disk = bodies[id], let source = steps.first(where: { $0.stage.members.contains(id) }),
                      source.stage.kind == .rotateTrack, source.indexer == nil,
                      let command = source.stage.track, source.stage.axis != stage.axis else {
                    throw SketchError.invalid("Select a circular cam on a perpendicular independent rotation track.")
                }
                let n = source.stage.axis.vector
                let edges = disk.scene.mesh.circularEdges.filter { abs(simd_dot($0.normal,n)) > 0.999999 }
                guard let rim = edges.max(by: { $0.radius < $1.radius }) else {
                    throw SketchError.invalid("Select the eccentric disk with a circular outer edge.")
                }
                let v = disk.scene.mesh.origin + rim.center - source.pivot
                let offset = v - n * simd_dot(n, v)
                let r = simd_length(offset)
                guard r > 1e-6, r < rim.radius else { throw SketchError.invalid("Offset the cam center inside its rim.") }
                let u = stage.axis.vector
                let a = simd_dot(offset, u)
                cam = Cam(command: command, radius: r, a: a, b: simd_dot(simd_cross(n, offset),u) * source.ratio)
                resolvedStage.track = Track(keys: [.init(fraction: 0, value: 0), .init(fraction: 0.5, value: -r-a),
                                                    .init(fraction: 1, value: r-a)])
            } else if let speed = stage.independentRPM {
                let angle = speed * clock.duration * 6
                resolvedStage.track = Track(keys: [.init(fraction: 0,value: 0), .init(fraction: 1,value: angle)], curve: .linear)
            } else if let track = stage.track {
                if let rotor = stage.rotor { response = try rotor.solve(anchor: track, clock: clock, axis: stage.axis) }
                if let slider = stage.slider { response = try Response.integrate(slider, anchor: track, clock: clock) }
                if let coupling = stage.transmission { response = try Response.transmit(coupling, command: track) }
                if let response { resolvedStage.track = response.track }
            }
            if let contact = stage.contact, let crank = steps.first {
                let index = try contact.resolve(bodies: bodies, crank: crank, pivot: center, axis: stage.axis,
                                                direction: crank.ratio * rpm)
                // Occupancy and generic track inspectors need only the end
                // points of this monotone motion. Pose uses the constraint.
                resolvedStage.track = Track(keys: [.init(fraction: 0, value: 0),
                                                   .init(fraction: 1, value: index.angle(at: 1) * 180 / .pi)])
                indexer = index
            }
            steps.append(.init(stage: resolvedStage, pivot: center, ratio: ratio, pitch: pitch, carrier: carrier, indexer: indexer, response: response, cam: cam))
        }
        var result = Resolved(drive: self, steps: steps, evaluationID: part.evaluationID)
        for (index, step) in steps.enumerated() {
            for id in step.stage.members { result.stepIndices[id] = index }
        }
        if let first = bodies.values.first?.scene.properties {
            var lo = first.minimum, hi = first.maximum
            for body in bodies.values {
                lo = simd_min(lo, body.scene.properties.minimum)
                hi = simd_max(hi, body.scene.properties.maximum)
            }
            result.envelopeMM = (hi - lo).max()
        }
        Self.resolvedCache.withLock { [result] entries in
            if let index = entries.firstIndex(where: { $0.evaluationID == part.evaluationID && $0.drive == self }) {
                entries.remove(at: index)
            } else if entries.count >= 4 {
                entries.removeFirst()
            }
            entries.append((part.evaluationID, self, result))
        }
        return result
    }
}

extension MotorDrive.Resolved {
    /// World-aligned bounds for the full run. Key interpolation is monotone on each leg,
    /// so a track sweeps exactly the positions between its smallest and largest key.
    public func occupancy(in part: PartEvaluation, selecting ids: Set<CADID>,
                          intervals: Int? = nil, using geometry: GeometryService) async throws -> [InteractiveMotion.Occupancy] {
        guard evaluationID == part.evaluationID, part.rebuildIssues.isEmpty else {
            throw SketchError.invalid("Resolve the motor on a fully rebuilt assembly.")
        }
        let stages = Dictionary(uniqueKeysWithValues: steps.flatMap { step in step.stage.members.map { ($0, step) } })
        let bodies = part.assembledBodies.filter { ids.contains($0.id) }
        guard !ids.isEmpty, bodies.count == ids.count, ids.isSubset(of: stages.keys) else {
            throw SketchError.invalid("Select active moving bodies and followers from the motor.")
        }
        let spinning = ids.filter { stages[$0]?.stage.kind.linear == false }.count
        let count = intervals ?? min(32, 4096 / max(1, spinning) - 2)
        guard (1...128).contains(count), spinning * (count + 2) <= 4096 else {
            throw SketchError.invalid("Use 1–128 intervals within 4,096 rotated bounds. Omit intervals for automatic sizing.")
        }
        typealias Box = InteractiveMotion.Box
        let finish = pose(at: 1)
        let resolvedBodies = try bodies.map { body -> (body: EvaluatedBody, step: Step, final: MotorDrive.Motion) in
            guard let step = stages[body.id], let final = finish[body.id] else {
                throw SketchError.invalid("The selected body has no final motor pose.")
            }
            return (body, step, final)
        }

        // Batch rotation-invariance checks across all fixed-pivot spinning bodies in one parallel hop.
        var invarianceIndices = [Int]()
        var invarianceQueries = [(solid: Solid, axis: AssemblyAxis)]()
        if !drive.clock.stalled {
            for (index, item) in resolvedBodies.enumerated() where !item.step.stage.kind.linear && item.step.carrier == nil {
                invarianceIndices.append(index)
                invarianceQueries.append((item.body.scene.solid, AssemblyAxis(origin: item.step.pivot, direction: item.step.stage.axis.vector)))
            }
        }
        var isInvariant = Array(repeating: false, count: resolvedBodies.count)
        if !invarianceQueries.isEmpty {
            let flags = try await geometry.rotationInvarianceBatch(invarianceQueries)
            for (index, flag) in zip(invarianceIndices, flags) { isInvariant[index] = flag }
        }

        // Batch rotated-bounds sampling across all non-invariant spinning bodies in one parallel hop.
        struct SpinPlan {
            let bodyIndex: Int
            let positions: [Double]
            let span: Double
            let offset: SIMD3<Double>
            let carrierAngle: Double
        }
        let positions = (0...count).map { Double($0) / Double(count) }
        var spinPlans = [SpinPlan]()
        var boundsQueries = [(solid: Solid, axis: AssemblyAxis, angles: [Double])]()
        var spinSlot = Array<Int?>(repeating: nil, count: resolvedBodies.count)
        if !drive.clock.stalled {
            for (index, item) in resolvedBodies.enumerated()
                where !item.step.stage.kind.linear && !isInvariant[index] {
                let step = item.step, final = item.final
                let axis = step.stage.axis.vector
                let angles = step.stage.track?.keys.map { $0.value * step.ratio * .pi / 180 } ?? [0, final.angle]
                let low = angles.min() ?? 0, high = angles.max() ?? 0
                // A fixed pivot repeats after one turn. For a moving pivot keep orbital
                // phase and absolute spin synchronized, including counter-rotation.
                let orbit = step.carrier.map { steps[$0] }
                let origin = orbit?.pivot ?? step.pivot
                let offset = step.pivot - origin
                let carrierAngle = (orbit?.ratio ?? 0) * (drive.rpm < 0 ? -1 : 1) * drive.turns * 2 * .pi
                let span = orbit == nil ? min(high - low, 2 * .pi) : final.angle
                let start = orbit == nil ? low : 0
                let rotations = positions.map { start + span * $0 } + [final.angle]
                spinSlot[index] = spinPlans.count
                spinPlans.append(SpinPlan(bodyIndex: index, positions: positions, span: span,
                                          offset: offset, carrierAngle: carrierAngle))
                boundsQueries.append((item.body.scene.solid, AssemblyAxis(origin: step.pivot, direction: axis),
                                      rotations.map { $0.remainder(dividingBy: 2 * .pi) }))
            }
        }
        let allBoxes = boundsQueries.isEmpty ? [] : try await geometry.rotatedBoundsBatch(boundsQueries)

        var rows = [InteractiveMotion.Occupancy]()
        rows.reserveCapacity(resolvedBodies.count)
        func shifted(_ box: Box, by offset: SIMD3<Double>) -> Box {
            Box(minimum: box.minimum + offset, maximum: box.maximum + offset)
        }
        for (index, item) in resolvedBodies.enumerated() {
            let body = item.body, step = item.step, final = item.final
            let props = body.scene.properties
            let initial = Box(minimum: props.minimum, maximum: props.maximum)
            let axis = step.stage.axis.vector
            if drive.clock.stalled {
                rows.append(.init(id: body.id, start: initial, end: initial, sampled: initial, envelope: initial, curvatureAllowance: .zero, intervals: 1))
                continue
            }
            if step.stage.kind.linear {
                let end = shifted(initial, by: final.translation)
                var box = initial.including(end)
                for key in step.stage.track?.keys ?? [] {
                    box = box.including(shifted(initial, by: axis * (step.ratio * key.value)))
                }
                if let travel = step.stage.crossTravel {
                    let extent = box
                    for key in travel.keys { box = box.including(shifted(extent, by: SIMD3(0,0,key.value))) }
                }
                rows.append(.init(id: body.id, start: initial, end: end, sampled: box, envelope: box,
                                  curvatureAllowance: .zero, intervals: 1))
                continue
            }
            // A turned solid stays put only when the axis itself stays put.
            // A circular planet still sweeps its full orbit around the carrier.
            if isInvariant[index] {
                rows.append(.init(id: body.id, start: initial, end: initial, sampled: initial,
                                  envelope: initial, curvatureAllowance: .zero, intervals: 1))
                continue
            }
            let slot = spinSlot[index]!
            let plan = spinPlans[slot]
            let boxes = allBoxes[slot]
            let end = shifted(boxes[count + 1], by: final.translation)
            var sampled = initial.including(end)
            for (box, t) in zip(boxes, plan.positions) {
                let delta = simd_quatd(angle: plan.carrierAngle * t, axis: axis).act(plan.offset) - plan.offset
                sampled = sampled.including(shifted(box, by: delta))
            }
            // The maximum coordinate error from the chord is bounded by |x''|h²/8.
            // For very fast stages, the entire radial diameter is also a valid bound.
            let extent = simd_max(simd_abs(props.minimum - step.pivot), simd_abs(props.maximum - step.pivot))
            func allowance(_ vector: SIMD3<Double>, _ angle: Double) -> Double {
                let h = angle / Double(count)
                return simd_length(simd_cross(vector, axis)) * min(2, h * h / 8)
            }
            let pad = (SIMD3<Double>(repeating: 1) - axis) * (allowance(extent, plan.span) + allowance(plan.offset, plan.carrierAngle))
            rows.append(.init(id: body.id, start: initial, end: end, sampled: sampled, envelope: sampled.expanded(by: pad),
                              curvatureAllowance: pad, intervals: count))
        }
        return rows
    }
}

extension MotorDrive.Resolved {
    /// The first event is bracketed, never extrapolated from a pair of poses.
    /// A witness proves a violation even if the budget ran out before refinement.
    public struct Sweep: Sendable {
        public enum Status: String, Sendable { case clear, blocked, unresolved }
        public struct Witness: Sendable { public let first, second: CADID; public let fraction, distance, volume: Double }
        public let probes: Int; public let interval: ClosedRange<Double>?; public let witness: Witness?; public let diagnostic: String?
        public var status: Status { witness != nil ? .blocked : interval == nil ? .clear : .unresolved }
    }

    private struct Candidate { let i, j: Int; let orbit: EccentricRotation?; let left, right: Double }

    /// Certify a strictly positive running gap on every pair with relative motion.
    /// An internal mounting contact is allowed in a rigid group, but overlap is not.
    public func sweep(in part: PartEvaluation, watching bodyID: CADID? = nil, minimum: Double = 0, budget: Int = 4096,
                      using geometry: GeometryService) async throws -> Sweep {
        try Task.checkCancellation()
        guard (1...16384).contains(budget), (0...1000).contains(minimum) else {
            throw SketchError.invalid("Choose a 0–1,000 mm running gap and 1–16,384 pair probes.")
        }
        let bodies = part.assembledBodies
        guard part.evaluationID == evaluationID, part.rebuildIssues.isEmpty,
              bodies.allSatisfy({ AssemblyInterference.hasUsableBounds($0.scene.properties) }),
              Set(part.active.keys).isSubset(of: Set(bodies.map(\.id))) else {
            return Sweep(probes: 0, interval: 0...1, witness: nil,
                         diagnostic: "Rebuild the assembly and resolve the drive again.")
        }
        let groups = rigidGroups()
        if let bodyID, groups[bodyID] == nil {
            throw SketchError.invalid("Choose a moving body or follower to check against the assembly.")
        }
        let threshold = minimum + 1e-7
        var probes = 0
        var hit: Sweep.Witness?
        var certified = 0.0
        // Pairs share both endpoints and each midpoint.
        var poses = [Double: [CADID: MotorDrive.Motion]]()
        func motion(at fraction: Double) -> [CADID: MotorDrive.Motion] {
            if let known = poses[fraction] { return known }
            if poses.count == 3 { poses.removeAll(keepingCapacity: true) }
            let placed = pose(at: fraction)
            poses[fraction] = placed
            return placed
        }
        func stopped(_ reason: String? = nil) -> Sweep {
            Sweep(probes: probes, interval: certified...(hit?.fraction ?? 1), witness: hit, diagnostic: reason)
        }
        func measure(_ i: Int, _ j: Int, at fraction: Double, rigid: Bool = false) async throws -> Double {
            try Task.checkCancellation()
            guard probes < budget else { throw SketchError.invalid("Pair probe limit reached. Increase the budget.") }
            probes += 1
            let gap = try await geometry.clearance(between: bodies[i], and: bodies[j], in: motion(at: fraction))
            guard gap.distance >= 0, gap.distance.isFinite, gap.overlapVolume >= 0, gap.overlapVolume.isFinite else {
                throw SketchError.invalid("Could not measure a running gap.")
            }
            if (gap.overlapVolume > 0 || (!rigid && gap.distance <= threshold)),
               fraction < (hit?.fraction ?? .infinity) {
                hit = .init(first: bodies[i].id, second: bodies[j].id, fraction: fraction,
                            distance: gap.distance, volume: gap.overlapVolume)
            }
            return gap.distance
        }
        func travel(_ i: Int, _ j: Int, _ orbit: EccentricRotation?, _ range: ClosedRange<Double>) -> Double {
            orbit?.variation(over: range.upperBound - range.lowerBound)
                ?? gapTravelBound(between: bodies[i], and: bodies[j], in: range)
        }
        // A visit to the threshold must spend at least (left - threshold)
        // getting there and (right - threshold) getting back. This also works
        // across track reversals, whole turns and orbits of a moving carrier.
        func needsSplit(_ pair: Candidate, _ range: ClosedRange<Double>) -> Bool {
            pair.left <= threshold || pair.right <= threshold ||
                pair.left + pair.right <= 2 * threshold + travel(pair.i, pair.j, pair.orbit, range)
        }
        do {
            var root = [Candidate]()
            let group = bodies.map { groups[$0.id] }
            for i in bodies.indices where group[i] != nil && (bodyID == nil || bodies[i].id == bodyID) {
                try Task.checkCancellation()
                let a = bodies[i], x = a.scene.properties
                for j in bodies.indices where bodyID != nil ? i != j : (group[j] == nil || i < j) {
                    let b = bodies[j], y = b.scene.properties
                    let rigid = group[i] == group[j]
                    let lower = simd_reduce_max(simd_max(x.minimum - y.maximum, y.minimum - x.maximum))
                    if rigid {
                        if lower > 1e-7 { continue }
                    } else {
                        if let fixed = fixedSeparation(between: a, and: b), fixed.distance > threshold { continue }
                        if lower > threshold + travel(i, j, nil, 0...1) { continue }
                    }
                    let left = try await measure(i, j, at: 0, rigid: rigid)
                    if hit?.fraction == 0 { return stopped() }
                    if rigid || left > threshold + travel(i, j, nil, 0...1) { continue }
                    if try await invariantPair(between: a, and: b, using: geometry) != nil { continue }
                    let orbit = try await eccentricRotation(between: a, and: b, using: geometry)
                    if let orbit, left > threshold + 2 * orbit.radius + 1e-8 { continue }
                    let right = try await measure(i, j, at: 1)
                    let pair = Candidate(i: i, j: j, orbit: orbit, left: left, right: right)
                    if needsSplit(pair, 0...1) { root.append(pair) }
                }
            }
            // Visit earlier intervals first across ALL pairs. A later observed
            // collision must not hide an earlier one on a different mechanism.
            var pending: [(ClosedRange<Double>, [Candidate])] = [(0...1, root)]
            while let (range, pairs) = pending.popLast() {
                try Task.checkCancellation()
                if pairs.isEmpty {
                    certified = range.upperBound
                    continue
                }
                if let hit, hit.fraction - certified <= 1e-6 { return stopped() }
                let mid = range.lowerBound + (range.upperBound - range.lowerBound) * 0.5
                guard mid > range.lowerBound, mid < range.upperBound else {
                    return stopped("The remaining interval is below time resolution.")
                }
                let early = range.lowerBound...mid, late = mid...range.upperBound
                var first = [Candidate](), second = [Candidate]()
                for pair in pairs {
                    let gap = try await measure(pair.i, pair.j, at: mid)
                    let a = Candidate(i: pair.i, j: pair.j, orbit: pair.orbit, left: pair.left, right: gap)
                    if needsSplit(a, early) { first.append(a) }
                    if mid < (hit?.fraction ?? .infinity) {
                        let b = Candidate(i: pair.i, j: pair.j, orbit: pair.orbit, left: gap, right: pair.right)
                        if needsSplit(b, late) { second.append(b) }
                    }
                }
                if mid < (hit?.fraction ?? .infinity) { pending.append((late, second)) }
                pending.append((early, first))
            }
            try Task.checkCancellation()
            return Sweep(probes: probes, interval: nil, witness: nil, diagnostic: nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try Task.checkCancellation()
            return stopped(error.localizedDescription)
        }
    }
}
