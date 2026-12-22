import Foundation
import MacCadSketch

/// Selectable transmission on a CompoundMotion joint tree. A binding expresses
/// motion per turn of a shaft, per mm of a slide, or per selector detent.
public struct ToolroomDrive: Codable, Equatable, Sendable {
    public enum Direction: String, Codable, CaseIterable, Sendable {
        case forward, neutral, reverse
        var sign: Double { self == .forward ? 1 : self == .reverse ? -1 : 0 }
    }
    public enum Engagement: String, Codable, CaseIterable, Sendable {
        case free, feed, cross, thread
        var powered: Axis? {
            switch self {
            case .free: nil
            case .feed, .thread: .carriage
            case .cross: .cross
            }
        }
    }
    public enum Chuck: String, Codable, CaseIterable, Sendable { case scroll, independent, collet }
    public enum Axis: String, Codable, CaseIterable, Sendable { case carriage, cross, compound, quill }
    public enum Channel: String, Codable, CaseIterable, Sendable {
        case input, spindle, leadScrew, feedRod
        case carriage, cross, compound, quill
        case carriageWheel, crossWheel, compoundWheel, quillWheel
        case jaw1, jaw2, jaw3, jaw4
        case gear, feed, thread, lever, clutch, engagement, halfNut

        public var axis: Axis? {
            switch self {
            case .carriage, .carriageWheel: .carriage
            case .cross, .crossWheel: .cross
            case .compound, .compoundWheel: .compound
            case .quill, .quillWheel: .quill
            default: nil
            }
        }
        public var jaw: Int? {
            switch self {
            case .jaw1: 1
            case .jaw2: 2
            case .jaw3: 3
            case .jaw4: 4
            default: nil
            }
        }
    }

    public struct Gear: Codable, Equatable, Sendable {
        public var name: String
        public var ratio: Double
    }
    public struct Pitch: Codable, Equatable, Sendable {
        public var name: String
        public var mmPerTurn, tpi: Double?
        public var value: Double { mmPerTurn ?? 25.4 / (tpi ?? 0) }
    }
    public struct Slide: Codable, Equatable, Sendable {
        public var axis: Axis
        public var pitch, minimum, maximum, backlash: Double
        public var divisions: Int
    }
    public struct Binding: Codable, Equatable, Sendable {
        public var joint: Int
        public var channel: Channel
        public var gain: Double?
    }
    public struct ChuckSet: Codable, Equatable, Sendable {
        public var chuck: Chuck
        public var joints: [Int]
    }

    public var bindings: [Binding]
    public var axes: [Slide]
    public var gears: [Gear]
    public var feeds, threads: [Pitch]
    public var screwPitch, feedPitch: Double
    public var chuck: Chuck
    public var jawMinimum, jawMaximum: Double
    public var chuckSets: [ChuckSet]?
    public var covers: [CADID]?

    /// Selection precedes travel. Turns are incremental, the jaw offset is
    /// absolute and radial, and the DRO can be zeroed at the end of a move.
    public struct Command: Codable, Equatable, Sendable {
        public var gear, feed, thread: Int?
        public var direction: Direction?
        public var clutch: Bool?
        public var engagement: Engagement?
        public var turns: Double?
        public var wheel: Axis?
        public var wheelTurns: Double?
        public var jaw: Int?
        public var openingMM: Double?
        public var zero: Axis?
        public var chuck: Chuck?

        public init(gear: Int? = nil, feed: Int? = nil, thread: Int? = nil, direction: Direction? = nil,
                    clutch: Bool? = nil, engagement: Engagement? = nil, turns: Double? = nil,
                    wheel: Axis? = nil, wheelTurns: Double? = nil, jaw: Int? = nil, openingMM: Double? = nil,
                    zero: Axis? = nil, chuck: Chuck? = nil) {
            self.gear = gear; self.feed = feed; self.thread = thread; self.direction = direction
            self.clutch = clutch; self.engagement = engagement; self.turns = turns; self.wheel = wheel
            self.wheelTurns = wheelTurns; self.jaw = jaw; self.openingMM = openingMM; self.zero = zero
            self.chuck = chuck
        }
    }

    fileprivate struct Travel: Codable, Equatable, Sendable {
        var position = 0.0, origin = 0.0, wheelTurns = 0.0
        /// Distance from the negative flank. Nil until the first move seats the nut.
        var offset: Double?
    }

    public struct State: Codable, Equatable, Sendable {
        public var gear = 0, feed = 0, thread = 0
        public var direction = Direction.forward
        public var clutch = true
        public var engagement = Engagement.free
        public var chuck: Chuck?
        public fileprivate(set) var openings = [Double](repeating: 0, count: 4)
        public fileprivate(set) var inputTurns = 0.0, spindleTurns = 0.0, feedRodTurns = 0.0, leadScrewTurns = 0.0
        fileprivate var slides: [String: Travel] = [:]
        public init() {}

        public func position(_ axis: Axis) -> Double { slides[axis.rawValue]?.position ?? 0 }
        public func wheelTurns(_ axis: Axis) -> Double { slides[axis.rawValue]?.wheelTurns ?? 0 }
    }

    public struct Reading: Codable, Equatable, Sendable {
        public let axis: Axis
        public let positionMM, droMM, wheelTurns, freePlayMM, graduation: Double
        public let atLimit: Bool
    }
    public struct Report: Codable, Equatable, Sendable {
        public let state: State
        public let chuck: Chuck
        public let gearName, feedName, threadName: String
        public let ratio, feedMMPerTurn, threadMMPerTurn: Double
        public let axes: [Reading]
    }

    public func validate(_ joints: [CompoundMotion.Joint]) throws {
        func selectors(_ names: [String]) -> Bool {
            let keys = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            return (1...128).contains(keys.count) && Set(keys).count == keys.count &&
                keys.allSatisfy { (1...80).contains($0.count) }
        }
        func validPitch(_ pitch: Double) -> Bool { (0.0001...10_000).contains(pitch) }
        guard selectors(gears.map(\.name)), gears.allSatisfy({ (0.0001...10_000).contains($0.ratio) }) else {
            throw ModelInputError("Name each gear uniquely and use a positive spindle-to-input ratio.")
        }
        for pitches in [feeds, threads] {
            guard selectors(pitches.map(\.name)), pitches.allSatisfy({
                ($0.mmPerTurn == nil) != ($0.tpi == nil) && validPitch($0.value)
            }) else {
                throw ModelInputError("Name each feed or thread uniquely. Set either mm per turn or threads per inch.")
            }
        }
        guard validPitch(screwPitch), validPitch(feedPitch),
              (-1e6...0).contains(jawMinimum), (0...1e6).contains(jawMaximum), jawMinimum <= jawMaximum else {
            throw ModelInputError("Use positive pitches for the leadscrew and feed rod, with jaw travel including zero.")
        }
        let available = Set(axes.map(\.axis))
        guard available.count == axes.count, axes.allSatisfy({
            validPitch($0.pitch) && (-1e6...0).contains($0.minimum) && (0...1e6).contains($0.maximum) &&
            $0.minimum < $0.maximum && (0...$0.pitch).contains($0.backlash) && (1...100_000).contains($0.divisions)
        }) else {
            throw ModelInputError("Define each slide once with a positive pitch, divisions, travel including home and backlash up to one turn.")
        }
        guard !bindings.isEmpty, Set(bindings.map(\.joint)).count == bindings.count else {
            throw ModelInputError("Bind at least one toolroom joint. Use each joint only once.")
        }
        for binding in bindings {
            guard joints.indices.contains(binding.joint), (1e-9...1e4).contains(abs(binding.gain ?? 1)),
                  binding.channel.axis.map(available.contains) ?? true else {
                throw ModelInputError("Check the joint, slide and nonzero gain for \(binding.channel.rawValue).")
            }
            let joint = joints[binding.joint]
            guard joint.swing == nil, joint.pickup == nil, joint.indicator == nil, joint.track == nil,
                  joint.stepDegrees == nil, joint.liftLever == nil else {
                throw ModelInputError("Drive \(joint.name) directly without another motion function.")
            }
            if binding.channel.jaw != nil && !joint.linear {
                throw ModelInputError("Use a radial slide for \(joint.name).")
            }
        }
        if let chuckSets {
            var seen = Set<Int>()
            guard Set(chuckSets.map(\.chuck)).count == chuckSets.count, chuckSets.contains(where: { $0.chuck == chuck }),
                  chuckSets.allSatisfy({ !$0.joints.isEmpty && $0.joints.allSatisfy { joints.indices.contains($0) && seen.insert($0).inserted } }) else {
                throw ModelInputError("Define one joint list per chuck, include the default chuck and keep the lists disjoint.")
            }
        }
    }

    public func validate(_ state: State) throws {
        guard gears.indices.contains(state.gear), feeds.indices.contains(state.feed), threads.indices.contains(state.thread) else {
            throw ModelInputError("Select an available gear, feed and thread by zero-based index.")
        }
        guard [state.inputTurns, state.spindleTurns, state.feedRodTurns, state.leadScrewTurns].allSatisfy({ abs($0) <= 1e9 }) else {
            throw ModelInputError("Reduce the requested turns or reset the drive.")
        }
        let activeChuck = state.chuck ?? chuck
        guard chuckSets?.contains(where: { $0.chuck == activeChuck }) ?? true,
              state.openings.count == 4, state.openings.allSatisfy({
                  $0 >= jawMinimum && $0 <= jawMaximum && (activeChuck == .independent || $0 == state.openings.first)
              }) else {
            throw ModelInputError("Select an available chuck and keep radial jaw offsets within \(jawMinimum)…\(jawMaximum) mm.")
        }
        if let axis = state.engagement.powered { _ = try slide(axis) }
        for (name, travel) in state.slides {
            guard let axis = Axis(rawValue: name) else { throw ModelInputError("Unknown slide \(name).") }
            let limits = try slide(axis)
            guard travel.position >= limits.minimum, travel.position <= limits.maximum,
                  travel.origin >= limits.minimum, travel.origin <= limits.maximum,
                  abs(travel.wheelTurns) <= 1e10,
                  travel.offset.map({ $0 >= 0 && $0 <= limits.backlash }) ?? (travel.wheelTurns == 0 && travel.position == 0),
                  abs(travel.wheelTurns * limits.pitch - travel.position) <= limits.backlash + 1e-7 else {
                throw ModelInputError("Keep \(name) inside travel and use the original wheel pitch and backlash.")
            }
        }
    }

    private func slide(_ axis: Axis) throws -> Slide {
        guard let limits = axes.first(where: { $0.axis == axis }) else {
            throw ModelInputError("Add a \(axis.rawValue) slide before using that control.")
        }
        return limits
    }

    /// The slide only follows the screw once a flank touches. A second reversal
    /// inside the gap therefore takes up just the offset already traversed.
    private func advance(_ axis: Axis, by distance: Double, in state: inout State) throws {
        let limits = try slide(axis)
        guard distance != 0 else { return }
        var travel = state.slides[axis.rawValue] ?? Travel()
        let raw = (travel.offset ?? (distance > 0 ? limits.backlash : 0)) + distance
        let flank = min(limits.backlash, max(0, raw))
        let target = travel.position + (raw - flank)
        guard target >= limits.minimum - 1e-9, target <= limits.maximum + 1e-9 else {
            throw ModelInputError("\(axis.rawValue.capitalized) would exceed \(limits.minimum)…\(limits.maximum) mm travel. Shorten or reverse the move.")
        }
        travel.position = max(limits.minimum, min(target, limits.maximum))
        travel.offset = flank
        travel.wheelTurns += distance / limits.pitch
        state.slides[axis.rawValue] = travel
    }

    /// A rejected edit leaves the entire state, including shaft phase and play, untouched.
    public func apply(_ command: Command, to state: inout State) throws {
        var next = state
        if let index = command.gear { next.gear = index }
        if let index = command.feed { next.feed = index }
        if let index = command.thread { next.thread = index }
        if let value = command.direction { next.direction = value }
        if let value = command.clutch { next.clutch = value }
        if let value = command.engagement { next.engagement = value }
        if let value = command.chuck, value != (next.chuck ?? chuck) {
            next.chuck = value
            next.openings = Array(repeating: 0, count: 4)
        }
        try validate(next)
        if let offset = command.openingMM {
            if (next.chuck ?? chuck) == .independent {
                guard let jaw = command.jaw, (1...4).contains(jaw) else {
                    throw ModelInputError("Choose independent jaw 1 through 4.")
                }
                next.openings[jaw - 1] = offset
            } else {
                guard command.jaw == nil else { throw ModelInputError("Select the independent chuck to move one jaw.") }
                next.openings = Array(repeating: offset, count: 4)
            }
        } else if command.jaw != nil { throw ModelInputError("Set a radial opening for that jaw.") }
        if let turns = command.turns {
            let spindle = next.clutch ? turns * gears[next.gear].ratio * next.direction.sign : 0
            next.inputTurns += turns
            next.spindleTurns += spindle
            if let axis = next.engagement.powered {
                let distance = driveShaft(for: spindle, threaded: next.engagement == .thread, state: &next)
                try advance(axis, by: distance, in: &next)
            }
        }
        if let axis = command.wheel, let turns = command.wheelTurns {
            guard next.engagement.powered != axis else {
                throw ModelInputError("Disengage the \(next.engagement.rawValue) drive before turning the \(axis.rawValue) handwheel.")
            }
            let distance = try turns * slide(axis).pitch
            try advance(axis, by: distance, in: &next)
        } else if command.wheel != nil || command.wheelTurns != nil {
            throw ModelInputError("Specify both the wheel and the number of turns.")
        }
        if let axis = command.zero {
            _ = try slide(axis)
            let here = next.position(axis)
            next.slides[axis.rawValue, default: Travel()].origin = here
        }
        try validate(next)
        state = next
    }

    private func driveShaft(for spindle: Double, threaded: Bool, state: inout State) -> Double {
        if threaded {
            let distance = spindle * threads[state.thread].value
            state.leadScrewTurns += distance / screwPitch
            return distance
        }
        let distance = spindle * feeds[state.feed].value
        state.feedRodTurns += distance / feedPitch
        return distance
    }

    /// Place the tool on a programmed path at a known station. A separate pass
    /// has already taken up the screw lash, unlike an incremental wheel command.
    public func cuttingState(carriageMM: Double, crossMM: Double, spindleTurns: Double, threaded: Bool,
                             from base: State = .init(), threadedTurns: Double? = nil,
                             feedTurns: Double? = nil) throws -> State {
        try validate(base)
        var state = base
        state.engagement = threaded ? .thread : .feed
        state.clutch = true
        state.direction = .forward
        state.inputTurns += spindleTurns / gears[state.gear].ratio
        state.spindleTurns += spindleTurns
        let lead = threadedTurns ?? (threaded ? spindleTurns : 0)
        let feed = feedTurns ?? (spindleTurns - lead)
        _ = driveShaft(for: lead, threaded: true, state: &state)
        _ = driveShaft(for: feed, threaded: false, state: &state)
        state.slides.removeValue(forKey: Axis.compound.rawValue)
        for (axis, target) in [(Axis.carriage, carriageMM), (.cross, crossMM)] {
            let limits = try slide(axis)
            var travel = state.slides[axis.rawValue] ?? Travel()
            travel.position = target
            travel.wheelTurns = target / limits.pitch
            travel.offset = limits.backlash
            state.slides[axis.rawValue] = travel
        }
        try validate(state)
        return state
    }

    public func report(_ state: State) -> Report {
        let readings = axes.map { axis in
            let travel = state.slides[axis.axis.rawValue] ?? Travel()
            let fraction = travel.wheelTurns - floor(travel.wheelTurns)
            return Reading(axis: axis.axis, positionMM: travel.position, droMM: travel.position - travel.origin,
                           wheelTurns: travel.wheelTurns, freePlayMM: travel.offset ?? 0,
                           graduation: fraction * Double(axis.divisions),
                           atLimit: travel.position == axis.minimum || travel.position == axis.maximum)
        }
        let gear = gears[state.gear], feed = feeds[state.feed], thread = threads[state.thread]
        return Report(state: state, chuck: state.chuck ?? chuck, gearName: gear.name, feedName: feed.name,
                      threadName: thread.name, ratio: gear.ratio, feedMMPerTurn: feed.value,
                      threadMMPerTurn: thread.value, axes: readings)
    }

    public func value(for channel: Channel, state: State) -> Double {
        switch channel {
        case .input: state.inputTurns
        case .spindle: state.spindleTurns
        case .feedRod: state.feedRodTurns
        case .leadScrew: state.leadScrewTurns
        case .carriage: state.position(.carriage)
        case .cross: state.position(.cross)
        case .compound: state.position(.compound)
        case .quill: state.position(.quill)
        case .carriageWheel: state.wheelTurns(.carriage)
        case .crossWheel: state.wheelTurns(.cross)
        case .compoundWheel: state.wheelTurns(.compound)
        case .quillWheel: state.wheelTurns(.quill)
        case .jaw1: state.openings[0]
        case .jaw2: state.openings[1]
        case .jaw3: state.openings[2]
        case .jaw4: state.openings[3]
        case .gear: Double(state.gear)
        case .feed: Double(state.feed)
        case .thread: Double(state.thread)
        case .lever: 1 - state.direction.sign
        case .clutch: state.clutch ? 0 : 1
        case .engagement: Double(Engagement.allCases.firstIndex(of: state.engagement)!)
        case .halfNut: state.engagement == .thread ? 1 : 0
        }
    }

    public func channel(for body: CADID, joints: [CompoundMotion.Joint]) -> Channel? {
        bindings.first { joints.indices.contains($0.joint) && joints[$0.joint].bodies.contains(body) }?.channel
    }

    public func chuckBodies(joints: [CompoundMotion.Joint]) -> Set<CADID> {
        var ids = Set<CADID>()
        for selection in chuckSets ?? [] {
            for index in selection.joints where joints.indices.contains(index) { ids.formUnion(joints[index].bodies) }
        }
        return ids
    }

    public func hiddenBodies(_ state: State, joints: [CompoundMotion.Joint]) -> Set<CADID> {
        var ids = Set<CADID>()
        for selection in chuckSets ?? [] where selection.chuck != (state.chuck ?? chuck) {
            for index in selection.joints where joints.indices.contains(index) { ids.formUnion(joints[index].bodies) }
        }
        return ids
    }

    /// Resolve the selected detents to degrees or mm, then use the same parent
    /// composition and pivot convention as every other compound motion.
    public func pose(_ state: State, joints: [CompoundMotion.Joint]) -> [CADID: MotorDrive.Motion] {
        var tree = joints
        for i in tree.indices { tree[i].ratios = .zero }
        for link in bindings where tree.indices.contains(link.joint) {
            let units = value(for: link.channel, state: state) * (link.gain ?? 1)
            tree[link.joint].ratios.x = tree[link.joint].linear ? units : units * 360
        }
        return CompoundMotion(joints: tree).pose([1,0,0])
    }
}

/// Physical seven-segment display, one body per bar, using the slide's machine
/// coordinate. Zeroing the handwheel DRO does not move this fixed reference.
public struct ToolroomReadout: Codable, Equatable, Sendable {
    public var axis: ToolroomDrive.Axis
    public var scale, offset: Double
    public var decimals: Int
    public var digits: [[CADID]]
    public var minus: CADID?

    public init(axis: ToolroomDrive.Axis, scale: Double, offset: Double, decimals: Int,
                digits: [[CADID]], minus: CADID? = nil) {
        self.axis = axis; self.scale = scale; self.offset = offset
        self.decimals = decimals; self.digits = digits; self.minus = minus
    }

    public static func validate(_ readouts: [Self], drive: ToolroomDrive, members: Set<CADID>) throws {
        guard (1...16).contains(readouts.count) else {
            throw ModelInputError("Use one to sixteen toolroom readouts.")
        }
        var seen = Set<CADID>()
        for display in readouts {
            guard drive.axes.contains(where: { $0.axis == display.axis }),
                  (1e-9...1e6).contains(abs(display.scale)), abs(display.offset) <= 1e9,
                  (1...12).contains(display.digits.count), (0...6).contains(display.decimals),
                  display.decimals < display.digits.count, display.digits.allSatisfy({ $0.count == 7 }) else {
                throw ModelInputError("Bind a slide to 1–12 seven-segment digits with a nonzero scale, finite offset and at least one whole digit.")
            }
            let ids = display.bodies
            guard ids.count == display.digits.count * 7 + (display.minus == nil ? 0 : 1),
                  members.isSuperset(of: ids), seen.isDisjoint(with: ids) else {
                throw ModelInputError("Choose a different existing body for every display segment and sign.")
            }
            seen.formUnion(ids)
        }
    }

    public var bodies: Set<CADID> {
        var result = Set(digits.joined())
        if let minus { result.insert(minus) }
        return result
    }

    public func value(_ state: ToolroomDrive.State) -> Double { offset + scale * state.position(axis) }

    // Bits a…g from least significant: top, upper right, lower right, bottom,
    // lower left, upper left, middle. A decimal point stays fixed on the panel.
    private static let masks = [0x3f, 0x06, 0x5b, 0x4f, 0x66, 0x6d, 0x7d, 0x07, 0x7f, 0x6f]

    public func hiddenBodies(_ state: ToolroomDrive.State) -> Set<CADID> {
        guard (1...12).contains(digits.count), (0...6).contains(decimals), decimals < digits.count,
              digits.allSatisfy({ $0.count == 7 }) else { return bodies }
        let fixed = (value(state) * pow(10.0, Double(decimals))).rounded()
        // Never wrap a reading or silently discard an unrepresentable sign.
        let overflow = !(abs(fixed) < pow(10.0, Double(digits.count))) || (fixed < 0 && minus == nil)
        var number = overflow ? 0 : Int(abs(fixed))
        var hidden = Set<CADID>()
        if let minus, overflow || fixed >= 0 { hidden.insert(minus) }
        for (place, bars) in digits.reversed().enumerated() {
            let blank = place > decimals && number == 0
            let mask = overflow ? 0x40 : (blank ? 0 : Self.masks[number % 10])
            for (bit, id) in bars.enumerated() where mask & (1 << bit) == 0 { hidden.insert(id) }
            number /= 10
        }
        return hidden
    }
}
