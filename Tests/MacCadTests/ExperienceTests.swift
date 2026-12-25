import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class ExperienceTests: XCTestCase {
    private func rig() -> CompoundMotion {
        .init(joints:(0...1).map { .init(name:"Rail \($0)",axis:[1,0,0],pivot:.zero,ratios:.zero,linear:true,bodies:[]) })
    }
    func testContactConservesMomentumAndStopsDoNotCreateEnergy() throws {
        var x = Experience.Axis(joint:0,lower:-100,upper:100,inertia:1)
        x.speed = 100
        let y = Experience.Axis(joint:1,lower:-100,upper:100,inertia:1)
        var p = Experience(seconds:1, axes:[x,y])
        p.contacts = [.init(left:0,right:1,gapMM:25,bounce:1)]
        let r = try p.simulate(in:rig())
        XCTAssertEqual(r.contactCount,1)
        let final = try XCTUnwrap(r.frames.last?.states)
        XCTAssertEqual(final[0].velocity,0,accuracy:1e-6)
        XCTAssertEqual(final[1].velocity,100,accuracy:1e-6)
        XCTAssertEqual(final[1].position,75,accuracy:0.11)
        p.axes[0].joint = 1
        XCTAssertThrowsError(try p.simulate(in:rig()))
    }
    func testSensorCutsPowerWhileOtherChannelRuns() throws {
        var a = Experience.Axis(joint:0,lower:0,upper:600,inertia:3)
        a.motor = .init(); a.volts = 12; a.travel = 1; a.sensor = 50
        var b = a; b.joint = 1; b.sensor = nil
        let setup = Experience(seconds:2,axes:[a,b])
        let run = try setup.simulate(in:rig())
        let last = try XCTUnwrap(run.frames.last?.states)
        XCTAssertEqual(last[0].volts,0)
        XCTAssertTrue(last[0].tripped)
        XCTAssertFalse(last[1].tripped)
        XCTAssertGreaterThan(last[1].position,last[0].position)
        XCTAssertEqual(last[1].motorRPM,500 * 30 / .pi,accuracy:0.01)
        XCTAssertGreaterThan(run.suppliedJ,run.heatJ)
        try b.calibrate(label:"Bench",speed:60,linear:true,gravity:0)
        let calibrated = try Experience(seconds:1,axes:[b]).simulate(in:rig())
        XCTAssertEqual(try XCTUnwrap(calibrated.frames.last?.states.first?.velocity),60,accuracy:0.01)
    }
}
