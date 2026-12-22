import XCTest
import simd
import MacCadSketch
@testable import MacCadCore

/// MOD-91…93. These checks use a small independent joint tree, not the shape,
/// axis directions or joint order of Torricelli.
final class ToolroomDriveTests: XCTestCase {
    typealias Drive = ToolroomDrive
    private func drive() throws -> Drive {
        let json = #"""
        {
          "bindings":[{"joint":0,"channel":"spindle"},{"joint":1,"channel":"jaw1"},
                      {"joint":2,"channel":"jaw2"},{"joint":3,"channel":"jaw1"},
                      {"joint":4,"channel":"lever","gain":0.125}],
          "axes":[{"axis":"carriage","pitch":4,"minimum":-5,"maximum":10,"backlash":0.1,"divisions":80},
                  {"axis":"cross","pitch":2,"minimum":-3,"maximum":12,"backlash":0,"divisions":40},
                  {"axis":"compound","pitch":1,"minimum":0,"maximum":5,"backlash":0,"divisions":100}],
          "gears":[{"name":"Direct","ratio":1},{"name":"Low","ratio":0.5}],
          "feeds":[{"name":"Fine","mmPerTurn":0.25},{"name":"Rough","mmPerTurn":0.5}],
          "threads":[{"name":"Metric","mmPerTurn":1.5},{"name":"Imperial","tpi":20}],
          "screwPitch":6,"feedPitch":2,"chuck":"scroll","jawMinimum":-1,"jawMaximum":4,
          "chuckSets":[{"chuck":"scroll","joints":[1]},{"chuck":"independent","joints":[2]},
                       {"chuck":"collet","joints":[3]}]
        }
        """#
        return try JSONDecoder().decode(Drive.self, from: Data(json.utf8))
    }

    private func joints() -> [CompoundMotion.Joint] {
        (0...4).map { i in
            let jaw = (1...3).contains(i)
            return CompoundMotion.Joint(name: "Joint \(i)", parent: jaw ? 0 : nil, axis: jaw ? [1,0,0] : [0,0,2],
                                        pivot: [3,0,0], ratios: .zero, linear: jaw, bodies: [CADID()])
        }
    }

    func testSelectionChangesOnlyFuturePhases() throws {
        let drive = try drive()
        var state = Drive.State()
        try drive.apply(.init(engagement: .feed, turns: 4), to: &state)
        try drive.apply(.init(gear: 1, feed: 1, turns: 2), to: &state)
        XCTAssertEqual(state.spindleTurns, 5)
        XCTAssertEqual(state.feedRodTurns, 0.75)
        XCTAssertEqual(state.position(.carriage), 1.5)
        try drive.apply(.init(direction: .neutral, turns: 8), to: &state)
        try drive.apply(.init(direction: .reverse, clutch: false, turns: 2), to: &state)
        XCTAssertEqual(state.inputTurns, 16)
        XCTAssertEqual(state.spindleTurns, 5)
        XCTAssertEqual(drive.value(for: .lever, state: state), 2)
        try drive.apply(.init(clutch: true, engagement: .cross, turns: 2), to: &state)
        XCTAssertEqual(state.spindleTurns, 4)
        XCTAssertEqual(state.feedRodTurns, 0.5)
        XCTAssertEqual(state.position(.cross), -0.5)
        XCTAssertEqual(state.position(.carriage), 1.5)
        try drive.apply(.init(direction: .forward, engagement: .thread, turns: 4), to: &state)
        try drive.apply(.init(thread: 1, turns: 2), to: &state)
        XCTAssertEqual(drive.report(state).threadMMPerTurn, 1.27, accuracy: 1e-12)
        XCTAssertEqual(state.leadScrewTurns, 4.27 / 6, accuracy: 1e-12)
        XCTAssertEqual(state.position(.carriage), 5.77, accuracy: 1e-12)
        XCTAssertEqual(state.feedRodTurns, 0.5)
        let before = state
        XCTAssertThrowsError(try drive.apply(.init(turns: 1, wheel: .carriage, wheelTurns: -1), to: &state))
        XCTAssertEqual(state, before)
        try drive.apply(.init(engagement: .free, turns: 1), to: &state)
        XCTAssertEqual(state.leadScrewTurns, before.leadScrewTurns)
        XCTAssertEqual(state.position(.carriage), before.position(.carriage))
    }

    func testPartialBacklashReversalRezeroAndAtomicLimits() throws {
        let drive = try drive()
        var state = Drive.State()
        try drive.apply(.init(wheel: .carriage, wheelTurns: 0.25, zero: .carriage), to: &state)
        try drive.apply(.init(wheel: .carriage, wheelTurns: -0.0125), to: &state)
        let readout = drive.report(state).axes[0]
        XCTAssertEqual(readout.positionMM, 1)
        XCTAssertEqual(readout.droMM, 0)
        XCTAssertEqual(readout.graduation, 19, accuracy: 1e-10)
        XCTAssertEqual(readout.freePlayMM, 0.05, accuracy: 1e-10)
        state = try JSONDecoder().decode(Drive.State.self, from: JSONEncoder().encode(state))
        try drive.apply(.init(wheel: .carriage, wheelTurns: 0.025), to: &state)
        XCTAssertEqual(drive.report(state).axes[0].droMM, 0.05, accuracy: 1e-10)
        try drive.apply(.init(wheel: .carriage, wheelTurns: -0.25), to: &state)
        XCTAssertEqual(state.position(.carriage), 0.15, accuracy: 1e-10)
        let before = state
        XCTAssertThrowsError(try drive.apply(.init(engagement: .thread, turns: 20), to: &state))
        XCTAssertEqual(state, before)
        try drive.apply(.init(wheel: .cross, wheelTurns: 6), to: &state)
        XCTAssertTrue(drive.report(state).axes[1].atLimit)
        XCTAssertThrowsError(try drive.apply(.init(wheel: .cross, wheelTurns: 0.001), to: &state))
        XCTAssertEqual(state.position(.cross), 12)
    }

    func testWorkholdingFollowsParentAndUsesOnlyActiveChuck() throws {
        let drive = try drive(), joints = joints(), bodies = joints.map { $0.bodies[0] }
        try drive.validate(joints)
        var state = Drive.State()
        try drive.apply(.init(turns: 0.25, openingMM: 2), to: &state)
        XCTAssertEqual(state.openings, [2,2,2,2])
        XCTAssertEqual(drive.hiddenBodies(state, joints: joints), [bodies[2],bodies[3]])
        XCTAssertEqual(drive.chuckBodies(joints: joints), Set(bodies[1...3]))
        let pose = try XCTUnwrap(drive.pose(state, joints: joints)[bodies[1]])
        let tip = simd_quatd(angle: pose.angle, axis: pose.axis).act([4,0,0]) + pose.translation
        XCTAssertLessThan(simd_distance(tip, [3,3,0]), 1e-10)
        XCTAssertEqual(drive.channel(for: bodies[4], joints: joints), .lever)
        try drive.apply(.init(jaw: 2, openingMM: -1, chuck: .independent), to: &state)
        XCTAssertEqual(state.openings, [0,-1,0,0])
        XCTAssertEqual(drive.hiddenBodies(state, joints: joints), [bodies[1],bodies[3]])
        XCTAssertThrowsError(try drive.apply(.init(openingMM: 1), to: &state))
        try drive.apply(.init(openingMM: 1, chuck: .collet), to: &state)
        XCTAssertEqual(state.openings, [1,1,1,1])
        XCTAssertThrowsError(try drive.apply(.init(jaw: 1, openingMM: 1), to: &state))
        XCTAssertThrowsError(try drive.apply(.init(openingMM: 5), to: &state))
    }

    func testCuttingPosePreservesShaftPhasesAcrossPasses() throws {
        let drive = try drive()
        var base = Drive.State()
        try drive.apply(.init(gear: 1, turns: 2, wheel: .compound, wheelTurns: 1), to: &base)
        let cut = try drive.cuttingState(carriageMM: 8, crossMM: 2, spindleTurns: 17, threaded: true,
                                         from: base, threadedTurns: 2, feedTurns: 12)
        XCTAssertEqual(cut.inputTurns, 36)
        XCTAssertEqual(cut.spindleTurns, 18)
        XCTAssertEqual(cut.leadScrewTurns, 0.5)
        XCTAssertEqual(cut.feedRodTurns, 1.5)
        XCTAssertEqual(cut.position(.compound), 0)
        XCTAssertEqual(cut.position(.carriage), 8)
        XCTAssertEqual(cut.wheelTurns(.cross), 1)
        XCTAssertThrowsError(try drive.cuttingState(carriageMM: -6, crossMM: 0, spindleTurns: 0, threaded: false))
    }

    func testInvalidSetupAndCommandCannotCorruptState() throws {
        let joints = joints(), original = try drive()
        var broken = original
        broken.bindings[1].joint = 0
        XCTAssertThrowsError(try broken.validate(joints))
        broken = original
        broken.threads[0].tpi = 10
        XCTAssertThrowsError(try broken.validate(joints))
        broken = original
        broken.chuckSets?[1].joints = [1]
        XCTAssertThrowsError(try broken.validate(joints))
        broken = original
        broken.axes[0].backlash = -1
        XCTAssertThrowsError(try broken.validate(joints))
        var state = Drive.State()
        for command in [Drive.Command(thread: 2), .init(feed: -1), .init(turns: .infinity),
                        .init(wheel: .cross), .init(wheelTurns: 1), .init(zero: .quill), .init(jaw: 6)] {
            XCTAssertThrowsError(try original.apply(command, to: &state))
            XCTAssertEqual(state, .init())
        }
    }
}

extension ToolroomDriveTests {
    func testMachineReadoutShowsSignedCoordinateIndependentOfWheelZeroAndDashesOnOverflow() throws {
        let drive = try drive(), sign = CADID()
        let digits = (0..<6).map { _ in (0..<7).map { _ in CADID() } }
        var panel = ToolroomReadout(axis: .cross, scale: -2, offset: 4, decimals: 2, digits: digits, minus: sign)
        let ids = Set(digits.joined()).union([sign])
        try ToolroomReadout.validate([panel], drive: drive, members: ids)
        func visible(_ state: Drive.State) -> [Int] {
            let hidden = panel.hiddenBodies(state)
            return digits.map { bars in
                bars.enumerated().reduce(0) { value, bar in
                    hidden.contains(bar.element) ? value : (value | (1 << bar.offset))
                }
            }
        }
        var state = Drive.State()
        XCTAssertEqual(visible(state), [0,0,0,0x66,0x3f,0x3f]) // 4.00
        XCTAssertTrue(panel.hiddenBodies(state).contains(sign))
        try drive.apply(.init(wheel: .cross, wheelTurns: 1.375, zero: .cross), to: &state)
        XCTAssertEqual(drive.report(state).axes[1].droMM, 0)
        XCTAssertEqual(panel.value(state), -1.5)
        XCTAssertEqual(visible(state), [0,0,0,0x06,0x6d,0x3f])
        XCTAssertFalse(panel.hiddenBodies(state).contains(sign))
        panel.offset = 10_005.499
        XCTAssertEqual(visible(state), Array(repeating: 0x40, count: 6))
        XCTAssertTrue(panel.hiddenBodies(state).contains(sign))
        XCTAssertThrowsError(try ToolroomReadout.validate([panel,panel], drive: drive, members: ids))
        panel.minus = digits[0][2]
        XCTAssertThrowsError(try ToolroomReadout.validate([panel], drive: drive, members: ids))
        panel.minus = nil
        panel.offset = .infinity
        XCTAssertThrowsError(try ToolroomReadout.validate([panel], drive: drive, members: ids))
        XCTAssertEqual(visible(state), Array(repeating: 0x40, count: 6))
    }
}
