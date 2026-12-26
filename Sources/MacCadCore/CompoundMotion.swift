import Foundation
import MacCadSketch
import simd
import os

/// Articulated preview driven by three independent angular inputs. Each joint
/// is authored in assembly coordinates at rest, before its ancestors move.
public struct CompoundMotion: Codable, Equatable, Sendable {
    public enum Indicator: String, CaseIterable, Codable, Sendable {
        case day, month, leap, moon, equation
    }

    /// Mean lunar period and a low-order equation of time for dial previews.
    /// Epoch is 2000-01-01 UTC. Positive rotation is clockwise about +Y.
    public struct Almanac: Codable, Sendable {
        public let year, month, day: Int
        public let moonAgeDays, equationMinutes: Double
        public static let lunation = 29.530588853

        public init(_ input: SIMD3<Double>) {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(secondsFromGMT: 0)!
            let epoch = Date(timeIntervalSince1970: 946684800)
            let years = input.z.isFinite ? min(999, max(-999, input.z)) : 0
            let start = cal.date(byAdding: .year, value: Int(floor(years)), to: epoch)!
            let end = cal.date(byAdding: .year, value: 1, to: start)!
            let offset = input.x / 36 + input.y * 86400 + (years - floor(years)) * end.timeIntervalSince(start)
            let date = start.addingTimeInterval(offset.isFinite ? max(-1e10, min(1e10, offset)) : 0)
            let elapsed = date.timeIntervalSince(epoch) / 86400
            let parts = cal.dateComponents([.year, .month, .day], from: date)
            year = parts.year!; month = parts.month!; day = parts.day!
            let b = 2 * Double.pi * Double((cal.ordinality(of: .day, in: .year, for: date) ?? 1) - 81) / 364
            equationMinutes = 9.87 * sin(2*b) - 7.53 * cos(b) - 1.5 * sin(b)
            let age = elapsed - (5 + 18.0/24 + 14.0/1440)
            moonAgeDays = age - floor(age / Self.lunation) * Self.lunation
        }

        public func angle(_ indicator: Indicator) -> Double {
            switch indicator {
            case .day: Double(day - 1) * 360 / 31
            case .month: Double(month - 1) * 30
            case .leap: Double(year % 4) * 90
            case .moon: moonAgeDays * 360 / Self.lunation
            case .equation: equationMinutes * 5
            }
        }
    }

    public var hasAlmanac: Bool { joints.contains { $0.indicator != nil } }

    /// Displacement in mm (slide) or degrees (rotary) over one input revolution.
    public struct Key: Codable, Equatable, Sendable {
        public var phase, value: Double
        public init(phase: Double, value: Double) { self.phase = phase; self.value = value }
    }

    /// An indexed carrier hands one payload to a second, independently driven frame.
    public struct Pickup: Codable, Equatable, Sendable {
        public var station, transfer: Int
    }

    public struct Joint: Codable, Equatable, Sendable {
        public var name: String
        public var parent: Int?
        public var axis, pivot, ratios: SIMD3<Double>
        public var linear: Bool
        public var bodies: [CADID]
        public var swing: Double? = nil
        public var indicator: Indicator? = nil
        public var stepDegrees: Double? = nil
        public var track: [Key]? = nil
        public var pickup: Pickup? = nil
        /// Angular travel per mm of the writing machine's lift follower.
        public var liftLever: Double? = nil

        public init(name: String, parent: Int? = nil, axis: SIMD3<Double>, pivot: SIMD3<Double>,
                    ratios: SIMD3<Double>, linear: Bool, bodies: [CADID], swing: Double? = nil,
                    indicator: Indicator? = nil, stepDegrees: Double? = nil, track: [Key]? = nil,
                    pickup: Pickup? = nil) {
            self.name = name
            self.parent = parent
            self.axis = axis
            self.pivot = pivot
            self.ratios = ratios
            self.linear = linear
            self.bodies = bodies
            self.swing = swing
            self.indicator = indicator
            self.stepDegrees = stepDegrees
            self.track = track
            self.pickup = pickup
        }

        public func displacement(at phase: Double) -> Double? {
            guard let track else { return nil }
            let r = phase.truncatingRemainder(dividingBy: 360)
            let position = r < 0 ? r + 360 : r
            for (a,b) in zip(track, track.dropFirst()) where position <= b.phase && b.phase > a.phase {
                let t = (position - a.phase) / (b.phase - a.phase)
                return a.value + (b.value - a.value) * t * t * (3 - 2 * t)
            }
            return 0
        }
    }
    public var experience: Experience?
    public var dynamics: RigDynamics?
    // Share the immutable body layout between frames and value copies. An edit,
    // including a nested change to a body's joint, detaches only the edited copy.
    @propertyWrapper public struct IndexedJoints: Codable, Equatable, Sendable {
        public var wrappedValue: [Joint] {
            didSet { lookup = .init(initialState: nil) }
        }
        private var lookup = OSAllocatedUnfairLock<[CADID:Int]?>(initialState: nil)

        public init(wrappedValue: [Joint]) { self.wrappedValue = wrappedValue }
        public init(from decoder: Decoder) throws { wrappedValue = try [Joint](from: decoder) }
        public func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
        public static func == (lhs: Self, rhs: Self) -> Bool { lhs.wrappedValue == rhs.wrappedValue }

        func slots(capacity: Int) -> [CADID:Int] {
            lookup.withLock { cache in
                if let cache { return cache }
                var slots = [CADID:Int](minimumCapacity: capacity)
                for (i, joint) in wrappedValue.enumerated() {
                    for id in joint.bodies { slots[id] = i }
                }
                cache = slots
                return slots
            }
        }
    }
    @IndexedJoints public var joints: [Joint]
    public var writingBank: WritingBank?
    public var roseEngine: RoseEngine?
    public var flexibleMotion: FlexibleMotion?
    public var mechanicalScore: MechanicalScore?
    public var machine: FiveAxisMachine?
    public var toolroom: ToolroomDrive?
    public var turning: ToolroomTurning?
    public var readout: [ToolroomReadout]?
    public init(joints: [Joint]) { self.joints = joints }

    public func validate(members: Set<CADID>) throws {
        guard (1...256).contains(joints.count) else {
            throw ModelInputError("Define between one and 256 motion joints.")
        }
        var assigned: Set<CADID> = []
        for (index, joint) in joints.enumerated() {
            guard joint.parent.map({ (0..<index).contains($0) }) ?? true,
                  !joint.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, joint.name.count <= 128,
                  (1e-9...1e9).contains(simd_length(joint.axis)), simd_length(joint.pivot) <= 1e7,
                  simd_length(joint.ratios) <= 1e4 else {
                throw ModelInputError("Joint \(index) needs a name, a nonzero axis, finite pivot and ratios, and an earlier parent or no parent.")
            }
            if let lever = joint.liftLever {
                guard writingBank != nil, index >= 7, joint.parent == 6, !joint.linear,
                      (0.001...45).contains(abs(lever)), joint.ratios == .zero,
                      joint.swing == nil, joint.stepDegrees == nil, joint.track == nil,
                      joint.pickup == nil, joint.indicator == nil else {
                    throw ModelInputError("A lift lever needs a rotary joint on the pen slide with no other inputs and up to 45°/mm.")
                }
            }
            if let pick = joint.pickup {
                guard let parent = joint.parent, let step = joints[parent].stepDegrees, step >= 0.1,
                      abs((360 / step).rounded() * step - 360) < 1e-7,
                      (0..<Int((360 / step).rounded())).contains(pick.station),
                      (0..<index).contains(pick.transfer), pick.transfer != parent else {
                    throw ModelInputError("Give \(joint.name) an indexed parent dividing a full turn, a zero-based station and a separate earlier transfer joint.")
                }
            }
            if let keys = joint.track {
                guard (2...32).contains(keys.count), joint.swing == nil, joint.stepDegrees == nil,
                      joint.indicator == nil, joint.ratios != .zero,
                      keys.first == Key(phase: 0, value: 0), let end = keys.last, end.phase == 360,
                      joint.linear ? end.value == 0 : end.value.remainder(dividingBy: 360) == 0,
                      keys.allSatisfy({ abs($0.value) <= 100_000 }),
                      zip(keys,keys.dropFirst()).allSatisfy({ $0.phase < $1.phase }) else {
                    throw ModelInputError("Give \(joint.name) a drive ratio and 2–32 increasing keys from (0°, 0) to 360° at home or whole turns. Omit swing, indexing and calendar settings.")
                }
            }
            if let amplitude = joint.swing, !(0.001...360).contains(amplitude) {
                throw ModelInputError("Choose an oscillation amplitude from 0.001 to 360 degrees or mm.")
            }
            if let step = joint.stepDegrees,
               (!(0.001...360).contains(step) || joint.linear || joint.swing != nil || joint.indicator != nil) {
                throw ModelInputError("Use an angular step from 0.001 to 360 degrees on a continuously driven rotary joint.")
            }
            if joint.indicator != nil && (joint.swing != nil || joint.linear || joint.ratios != .zero) {
                throw ModelInputError("A calendar dial needs zero ratios, no swing and a rotary axis.")
            }
            for id in joint.bodies {
                guard members.contains(id), assigned.insert(id).inserted else {
                    throw ModelInputError("Use an existing body in just one motion joint. Check \(joint.name).")
                }
            }
        }
        if let toolroom {
            guard machine == nil, writingBank == nil, roseEngine == nil, flexibleMotion == nil,
                  mechanicalScore == nil, !hasAlmanac else {
                throw ModelInputError("Use a dedicated joint tree for the toolroom drive.")
            }
            try toolroom.validate(joints)
            let covers = toolroom.covers ?? []
            guard members.isSuperset(of: covers), Set(covers).count == covers.count else {
                throw ModelInputError("Use each existing cover body only once.")
            }
            if let readout { try ToolroomReadout.validate(readout, drive: toolroom, members: members) }
            try turning?.validate(members: members)
        } else if turning != nil || readout != nil {
            throw ModelInputError("Attach the transmission before saving a turning program.")
        }
        try experience?.validate(self)
        try dynamics?.validate(self)
        try writingBank?.validate(self)
        if flexibleMotion != nil || mechanicalScore != nil {
            guard roseEngine == nil, writingBank == nil, machine == nil, !hasAlmanac,
                  flexibleMotion == nil || mechanicalScore == nil else {
                throw ModelInputError("Use a single specialized drive on this assembly.")
            }
        }
        try flexibleMotion?.validate(self)
        try mechanicalScore?.validate(self)
        try roseEngine?.validate(self)
        try machine?.validate(joints)
        guard !assigned.isEmpty else { throw ModelInputError("Attach a body to the motion study.") }
    }

    /// Compose each child with its parent's full rigid transform. Input in degrees,
    /// joint gains in degrees/degree or millimeters/degree for a slide.
    public func pose(_ input: SIMD3<Double>, axes: FiveAxisMachine.Position? = nil) -> [CADID: MotorDrive.Motion] {
        pose(input, axes: axes, positions: [:])
    }

    /// Explicit displacements use the same rest frames and parent chain as Compound Motion.
    public func pose(_ input: SIMD3<Double>, axes: FiveAxisMachine.Position? = nil,
                     positions: [Int:Double]) -> [CADID: MotorDrive.Motion] {
        frame(input, axes: axes, positions: positions).byBody
    }

    /// Read individual transforms directly, expanding only for dictionary clients.
    public struct Frame: Sendable, Equatable {
        private enum Storage: Sendable, Equatable {
            case grouped([CADID:Int], [MotorDrive.Motion])
            case individual([CADID:MotorDrive.Motion])
        }
        private let storage: Storage

        public init(_ poses: [CADID:MotorDrive.Motion] = [:]) { storage = .individual(poses) }
        fileprivate init(_ slots: [CADID:Int], _ motions: [MotorDrive.Motion]) { storage = .grouped(slots, motions) }

        public var isEmpty: Bool { count == 0 }
        public var count: Int {
            switch storage {
            case .grouped(let slots, _): slots.count
            case .individual(let poses): poses.count
            }
        }
        public subscript(_ body: CADID) -> MotorDrive.Motion? {
            switch storage {
            case .grouped(let slots, let motions): slots[body].map { motions[$0] }
            case .individual(let poses): poses[body]
            }
        }
        public var byBody: [CADID:MotorDrive.Motion] {
            switch storage {
            case .grouped(let slots, let motions): slots.mapValues { motions[$0] }
            case .individual(let poses): poses
            }
        }
    }

    public func frame(_ input: SIMD3<Double>, axes: FiveAxisMachine.Position? = nil,
                      positions: [Int:Double] = [:]) -> Frame {
        var frames: [(rotation: simd_quatd, translation: SIMD3<Double>)] = []
        var result: [CADID: MotorDrive.Motion] = [:]
        let count = joints.reduce(0) { $0 + $1.bodies.count }
        // Machine payloads, flexible rigs and scores can override individual bodies.
        let grouped = count >= 32 && machine == nil && flexibleMotion == nil && mechanicalScore == nil
        var motions = [MotorDrive.Motion]()
        if grouped { motions.reserveCapacity(joints.count) }
        else { result.reserveCapacity(count) }
        // A flexible rig owns every joint and supplies the complete set of poses.
        if let flexibleMotion {
            flexibleMotion.apply(input.x, to:self, poses:&result)
            return Frame(result)
        }
        frames.reserveCapacity(joints.count)
        let calendar = hasAlmanac ? Almanac(input) : nil
        let position = axes ?? machine?.programmed(input.x)
        let payload = Set(machine?.payload ?? [])
        let contacts = writingBank?.travel(input.x)
        for (index,joint) in joints.enumerated() {
            let phase = simd_dot(joint.ratios, input)
            let value: Double
            if let direct = positions[index] { value = direct }
            else if index == 1, let roseEngine { value = roseEngine.travel(input.x) }
            else if index == 4, let roseEngine, joint.pivot == [0,0,34], joint.ratios == .zero {
                value = atan2(roseEngine.travel(input.x),66) * 180 / .pi
            }
            else if let contacts, let bank = writingBank, (1...6).contains(index) {
                value = contacts[(index-1)%3] * ((4...5).contains(index) ? bank.gain : 1)
            } else if let contacts, let lever = joint.liftLever {
                value = contacts.z * lever
            } else if let channel = machine?.axes.firstIndex(of: index), let position { value = position.values[channel] }
            else if let indicator = joint.indicator, let calendar { value = calendar.angle(indicator) }
            else if let swing = joint.swing { value = swing * sin(phase.remainder(dividingBy: 360) * .pi / 180) }
            else if let step = joint.stepDegrees { value = (phase / step).rounded() * step }
            else { value = joint.displacement(at: phase) ?? phase }
            let axis = simd_normalize(joint.axis)
            var q = simd_quatd(angle: joint.linear ? 0 : value.remainder(dividingBy: 360) * .pi / 180, axis: axis)
            var t = joint.linear ? axis * value : joint.pivot - q.act(joint.pivot)
            if let parent = joint.parent {
                guard frames.indices.contains(parent) else { return Frame() }
                let base = frames[parent]
                t = base.translation + base.rotation.act(t)
                q = simd_normalize(base.rotation * q)
            }
            if let pick = joint.pickup, let parent = joint.parent, let step = joints[parent].stepDegrees,
               frames.indices.contains(pick.transfer) {
                let angle = simd_dot(joints[parent].ratios, input)
                // Compare whole steps. A rounded step size must not drift over many turns.
                let stop = (angle / step).rounded() + Double(pick.station)
                if stop.remainder(dividingBy: (360 / step).rounded()) == 0 {
                    let transfer = frames[pick.transfer]
                    t = transfer.translation + transfer.rotation.act(t)
                    q = simd_normalize(transfer.rotation * q)
                }
            }
            frames.append((q, t))
            let rotates = simd_length_squared(q.imag) > 1e-28
            let motion = MotorDrive.Motion(pivot: .zero, axis: rotates ? q.axis : .init(1,0,0),
                                           angle: rotates ? q.angle : 0, translation: t, carrierPivot: nil)
            if grouped { motions.append(motion); continue }
            for id in joint.bodies {
                if let position, payload.contains(id) {
                    result[id] = .init(pivot: .zero, axis: motion.axis, angle: motion.angle,
                                       translation: t + position.translation, carrierPivot: nil)
                } else { result[id] = motion }
            }
        }
        if grouped { return Frame(_joints.slots(capacity: count), motions) }
        mechanicalScore?.apply(input.x, poses:&result)
        return Frame(result)
    }
}

extension CompoundMotion {
    /// Assembled coordinates. A nil joint anchors the point to the fixed frame.
    public struct Mount: Codable, Equatable, Sendable {
        public var joint: Int?
        public var pointMM: SIMD3<Double>
        public init(joint: Int? = nil, pointMM: SIMD3<Double>) {
            self.joint = joint
            self.pointMM = pointMM
        }
    }

    public struct TravelStudy: Encodable, Sendable {
        public struct Reading: Encodable, Sendable {
            public let angleDegrees, distanceMM: Double
        }
        public let shortest, longest: Reading
        public let strokeMM: Double
        public let samples: [Reading]
        public let outsideCount: Int
        public let firstOutside: Reading?
        public let passed: Bool
    }

    // Attachments need the joint chain and pickup transfers, but just one
    // representative body per mount. Project once before sampling the path.
    func measuring(_ a: Int?, _ b: Int? = nil) throws -> Self {
        let mounts = [a,b].compactMap { $0 }
        for i in mounts {
            guard joints.indices.contains(i), !joints[i].bodies.isEmpty else {
                throw ModelInputError("Select a joint with an attached body or use the fixed frame.")
            }
        }
        // Joint dependencies always precede their consumers.
        var rig = self
        rig.joints = Array(joints.prefix((mounts.max() ?? -1) + 1))
        for i in rig.joints.indices {
            rig.joints[i].bodies = i == a || i == b ? [joints[i].bodies[0]] : []
        }
        return rig
    }

    func location(_ point: SIMD3<Double>, on joint: Int?, in poses: [CADID:MotorDrive.Motion]) throws -> SIMD3<Double> {
        guard let joint else { return point }
        guard let id = joints[joint].bodies.first, let m = poses[id] else {
            throw ModelInputError("The attachment frame is unavailable.")
        }
        return simd_quatd(angle:m.angle, axis:m.axis).act(point - m.pivot) + m.pivot + m.translation
    }

    /// MOD-143. Measure attachment distances, not swept clearances or member stresses.
    public func travel(from: Mount, to: Mount, steps: Int = 72,
                       minMM: Double? = nil, maxMM: Double? = nil,
                       steering: Double = 0, pitch: Double = 0) throws -> TravelStudy {
        guard machine == nil, flexibleMotion == nil, mechanicalScore == nil else {
            throw ModelInputError("Use ordinary compound joints for a travel study.")
        }
        guard (4...360).contains(steps), (-180...180).contains(steering), (-65...45).contains(pitch),
              minMM.map({ (0...1e8).contains($0) }) ?? true,
              maxMM.map({ (0...1e8).contains($0) }) ?? true, minMM ?? 0 <= maxMM ?? 1e8 else {
            throw ModelInputError("Use 4–360 intervals, supported steering and pitch, and ordered nonnegative limits.")
        }
        guard simd_length(from.pointMM) <= 1e7, simd_length(to.pointMM) <= 1e7 else { throw ModelInputError("Check mount coordinates.") }
        guard from.joint != to.joint else { throw ModelInputError("Choose mounts on two different frames.") }
        let rig = try measuring(from.joint, to.joint)
        var samples: [TravelStudy.Reading] = []
        for index in 0...steps {
            let phase = 360 * Double(index) / Double(steps)
            let pose = rig.pose([phase,steering,pitch])
            let length = try simd_distance(rig.location(from.pointMM,on:from.joint,in:pose),
                                           rig.location(to.pointMM,on:to.joint,in:pose))
            guard length.isFinite else { throw ModelInputError("Invalid motion at \(phase) degrees.") }
            samples.append(.init(angleDegrees:phase, distanceMM:length))
        }
        let shortest = samples.min { $0.distanceMM < $1.distanceMM }!
        let longest = samples.max { $0.distanceMM < $1.distanceMM }!
        let outside = samples.filter {
            $0.distanceMM < (minMM ?? 0) - 1e-8 || $0.distanceMM > (maxMM ?? .infinity) + 1e-8
        }
        return .init(shortest:shortest, longest:longest, strokeMM:longest.distanceMM-shortest.distanceMM,
                     samples:samples, outsideCount:outside.count, firstOutside:outside.first, passed:outside.isEmpty)
    }
}
