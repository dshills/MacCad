import XCTest
import MacCadSketch
import MacCadCore
@testable import MacCad

/// MOD-78. Quasi-static drive, exact flank stops, branching loads and articulation.
final class ConnectedDriveTests: XCTestCase {
    typealias Drive = ConnectedDrive

    func train(branch:Bool = false) throws -> Drive.Network {
        try .init(shafts:[
            .init(joint:0,name:"Input",parent:nil,ratio:1,lash:0),
            .init(joint:1,name:"Counter",parent:0,ratio:-0.5,lash:2),
            .init(joint:2,name:"Spindle",parent:branch ? 0:1,ratio:-0.5,lash:1)
        ])
    }

    func testReversalAndLoadStopAreExactBetweenSamples() throws {
        let shafts = try train()
        var drive = try Drive.Session(shafts,.init(rpm:60,efficiency:1,dragNM:0,loadNM:4))
        drive.move(104)
        XCTAssertEqual(drive.frame.shafts.map(\.degrees),[104,-51,25])
        XCTAssertEqual(drive.frame.shafts.map(\.rpm),[60,-30,15])
        XCTAssertEqual(drive.frame.shafts.map(\.torqueNM),[1,2,4])
        XCTAssertEqual(drive.frame.inputW,2*Double.pi,accuracy:1e-12)
        XCTAssertEqual(drive.frame.lossW,0,accuracy:1e-12)
        drive.move(103)
        XCTAssertEqual(drive.frame.shafts.map(\.degrees),[103,-51,25])
        drive.move(98)
        XCTAssertEqual(drive.frame.shafts.map(\.degrees),[98,-50,25])
        drive.move(92)
        XCTAssertEqual(drive.frame.shafts.map(\.degrees),[92,-47,24])
        XCTAssertEqual(drive.frame.shafts.map(\.rpm),[-60,30,-15])

        drive.slow = true
        drive.reverse = true
        drive.tick(seconds:0.2)
        XCTAssertEqual(drive.frame.reachedDegrees,83)
        XCTAssertEqual(drive.frame.shafts[0].rpm,-60)
        XCTAssertTrue(drive.playing)

        var jammed = try Drive.Session(shafts,.init(efficiency:1,dragNM:0,loadNM:4,torqueLimitNM:0.99))
        jammed.tick(seconds:4)
        XCTAssertFalse(jammed.playing)
        XCTAssertEqual(jammed.frame.shafts.map(\.degrees),[4,-1,0])
        XCTAssertEqual(jammed.frame.inputW,0)
        XCTAssertEqual(jammed.frame.stop,"Input")
        jammed.move(-400)
        XCTAssertEqual(jammed.frame.shafts.map(\.degrees),[-4,1,0])
        jammed.move(-2)
        XCTAssertNil(jammed.frame.stop)
    }

    func testBranchReflectsBothLoadsAndHonorsLeafLimits() throws {
        let network = try train(branch:true)
        var settings = Drive.Settings(rpm:60,efficiency:0.8,dragNM:0.1,loadNM:2,
                                      torqueLimitNM:10,backlashDegrees:0,overrides:[.init(joint:2,loadNM:1)])
        var d = try Drive.Session(network,settings)
        d.move(-12)
        XCTAssertEqual(d.frame.shafts[0].torqueNM,2.1,accuracy:1e-10)
        XCTAssertEqual(d.frame.outputW,3*Double.pi,accuracy:1e-10)
        XCTAssertEqual(d.frame.lossW,1.2*Double.pi,accuracy:1e-10)
        settings.overrides[0].torqueLimitNM = 0.95
        var held = try Drive.Session(network,settings)
        held.move(90)
        XCTAssertEqual(held.frame.stop,"Spindle")
        XCTAssertEqual(held.frame.reachedDegrees,0)
        settings.overrides.append(.init(joint:2))
        XCTAssertThrowsError(try Drive.Session(network,settings))
        XCTAssertThrowsError(try Drive.Session(network,.init(efficiency:0)))
        XCTAssertThrowsError(try Drive.Session(network,.init(overrides:[.init(joint:8)])))
    }

    func testRoseRetainsSpindleRegistrationDuringLostMotion() throws {
        let ids = (0..<5).map { _ in CADID() }
        let pattern = RoseEngine.Pattern(petals:12,gearing:2,lanes:1,diameter:38,amplitude:1,
                                         width:0.2,depth:0.1,spacing:1,meanRadius:12,camRadius:30,harmonic:0)
        var rig = CompoundMotion(joints:(0..<4).map { i in
            .init(name:"Shaft \(i)",parent:i>1 ? 1:nil,axis:i==1 ? [1,0,0]:[0,1,0],
                  pivot:[0,0,100],ratios:[i==3 ? 2:1,0,0],linear:i==1,bodies:[ids[i]])
        })
        rig.joints.append(.init(name:"Rocker",axis:[0,1,0],pivot:[0,0,34],ratios:.zero,
                                linear:false,bodies:[ids[4]]))
        rig.roseEngine = .init(pattern:pattern,dial:ids[2],cam:ids[3])
        let network = try Drive.Network.read(rig,wheels:[],declared:false)
        var d = try Drive.Session(network,.init(loadNM:0.1,backlashDegrees:2))
        d.move(16)
        d.move(15)
        XCTAssertEqual(d.spindleDegrees,15)
        XCTAssertEqual(d.frame.shafts.last?.degrees,30)
        let slide = try XCTUnwrap(d.pose(rig)[ids[1]])
        XCTAssertEqual(slide.translation.x,pattern.travel(15),accuracy:1e-10)
        let rocker = try XCTUnwrap(d.pose(rig)[ids[4]])
        XCTAssertEqual(rocker.angle * rocker.axis.y,atan2(slide.translation.x,66),accuracy:1e-10)
    }
}
