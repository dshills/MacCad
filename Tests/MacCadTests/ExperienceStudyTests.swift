import XCTest
import MacCadSketch
import simd
@testable import MacCad
@testable import MacCadCore

final class ExperienceStudyTests: XCTestCase {
    let rig = CompoundMotion(joints:[.init(name:"Drum",axis:[1,0,0],pivot:.zero,ratios:.zero,linear:true,bodies:[CADID()])])

    func testMOD153StudyRanksRealDrivesAndRejectsImpossibleBudget() throws {
        var a = Experience.Axis(joint:0,lower:-100,upper:100,inertia:0.4)
        a.motor = .init(); a.travel = 50; a.control = .init(target:24,kp:0.001)
        let p = Experience(seconds:1,axes:[a])
        let result = try p.tune(in:rig,axis:0,choices:[.init(name:"Drum",pitchDiameterMM:15)])
        let index = try XCTUnwrap(result.bestIndex)
        XCTAssertLessThan(result.trials[index].rms,result.trials[0].rms)
        XCTAssertEqual(result.best?.axes[0].travel,result.trials[index].travel)
        XCTAssertTrue(result.trials.contains { $0.name == "Drum" && $0.travel == 15 * Double.pi })
        let rejected = try p.tune(in:rig,axis:0,maxAmps:0)
        XCTAssertNil(rejected.best)
        XCTAssertTrue(rejected.trials.allSatisfy { !$0.passed && !$0.reasons.isEmpty })
        XCTAssertEqual(p.axes[0].control?.kp,0.001)
        XCTAssertThrowsError(try p.tune(in:rig,axis:0,choices:[.init(name:"Both",travel:1,pitchDiameterMM:2)]))
    }

    func testMOD154IrregularTraceFitAgainstKnownDragAndInvalidInput() throws {
        var a = Experience.Axis(joint:0,lower:-100,upper:100,inertia:1)
        a.speed = 60; a.damping = 1.8
        let actual = Experience(seconds:1,axes:[a])
        let data = try actual.simulate(in:rig,at:[0,0.0169,0.12,0.232,0.384,0.7,0.98])
        let csv = "time,position\r\n" + data.frames.map { "\($0.time),\($0.states[0].position)" }.joined(separator:"\r\n")
        var p = actual
        p.axes[0].damping = 0.25
        let result = try p.correlate(in:rig,axis:0,csv:csv,fit:true)
        XCTAssertEqual(result.damping,1.8,accuracy:0.003)
        XCTAssertLessThan(try XCTUnwrap(result.fittedRMS),result.rms * 0.001)
        XCTAssertEqual(result.points.count,7)
        XCTAssertNil(try actual.correlate(in:rig,axis:0,csv:csv,fit:true).fitted)
        for row in ["0.1,1","2,0","nan,2","0.9999,inf","0.99,1,2"] {
            XCTAssertThrowsError(try p.correlate(in:rig,axis:0,csv:csv+"\n"+row))
        }
    }

    func testMOD155MountedViewKeepsRollAndRigidReference() throws {
        var a = Experience.Axis(joint:0,lower:-90,upper:90,inertia:0.1)
        a.motor = .init(); a.travel = 90; a.control = .init()
        a.disturbance = .init()
        a.disturbance?.amplitude = 30
        a.disturbance?.frequencyHz = 1
        var p = Experience(seconds:1,axes:[a])
        p.cameraJoint = 0
        var rotating = rig
        rotating.joints[0].linear = false
        let rigid = p.uncontrolled()
        let run = try rigid.simulate(in:rotating,samples:5)
        XCTAssertEqual(run.frames[1].states[0].position,0)
        XCTAssertEqual(try XCTUnwrap(run.mountRMS),sqrt(360),accuracy:1e-6)
        XCTAssertEqual(try XCTUnwrap(run.frames[1].mountDegrees),30,accuracy:1e-6)
        var lens = Camera()
        lens.angles = .zero
        let mounted = rigid.mounted(lens,poses:rigid.frame(run.frames[1].states,in:rotating),rig:rotating)
        let offset = mounted.projectedOffset([0,1,0])
        XCTAssertEqual(offset.y,-0.5,accuracy:1e-5)
        XCTAssertEqual(offset.x,cos(Float.pi/6),accuracy:1e-5)
        XCTAssertEqual(lens.projectedOffset([0,1,0]),[1,0])
    }
}
