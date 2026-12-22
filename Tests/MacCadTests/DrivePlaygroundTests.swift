import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

/// MOD-73 · Contact is derived from the cubic geometry, not driven lift keys.
/// MOD-75 · Hand input and release, stops and clutch slip are transient.
final class DrivePlaygroundTests: XCTestCase {
    typealias Drive = DrivePlayground

    func testContactAndReturnForce() throws {
        let shape = try CamDesigner.solve(.init()).shapes[0]
        let profile = try Drive.Profile(curves:shape.curves,groove:false,pitch:26,roller:4)
        let slow = try Drive.sweep([profile],.init())
        XCTAssertNil(slow.firstStop)
        XCTAssertEqual(slow.frames[0].followers[0].liftMM,-0.04,accuracy:0.0001)
        XCTAssertEqual(slow.frames[240].followers[0].liftMM,11.96,accuracy:0.0001)
        XCTAssertTrue(slow.frames.allSatisfy { $0.followers[0].state == .inner })
        XCTAssertGreaterThan(slow.peakTorqueNM,0.01)
        let fast = try Drive.sweep([profile],.init(rpm:600, massKG:0.5, springNPerMM:0.01, preloadN:0))
        XCTAssertTrue(fast.frames.contains { $0.followers[0].gapMM > 1 })
        let heavy = try Drive.sweep([profile],.init(springNPerMM:10,torqueLimitNM:0.1))
        XCTAssertEqual(heavy.firstStop?.stop,"Insufficient torque")
        XCTAssertEqual(try Drive.sweep([profile],.init(travelLimitMM:8)).firstStop?.stop,"Travel stop")
        XCTAssertThrowsError(try Drive.sweep([profile],.init(massKG:0)))
    }

    func testDevicesUnderHandInput() throws {
        var s = try Drive.Session([],.init(device:.ratchet))
        s.move(74)
        s.move(0)
        XCTAssertEqual(s.frame.degrees,60)
        s.move(30)
        XCTAssertEqual(s.frame.degrees,90)
        var e = try Drive.Session([],.init(device:.escapement))
        e.move(29)
        XCTAssertEqual(e.frame.degrees,0)
        e.move(30)
        XCTAssertEqual(e.frame.degrees,30)
        var c = try Drive.Session([],.init(torqueLimitNM:0,device:.clutch))
        c.move(90)
        XCTAssertEqual(c.frame.degrees,0)
        XCTAssertEqual(c.note,"Clutch slipping")
        var spring = try Drive.Session([],.init(loadNM:0.01,windDegrees:180,stiffnessNMPerRad:0.01,device:.spring))
        spring.move(360)
        XCTAssertEqual(spring.note,"Wind the spring")
        XCTAssertEqual(spring.frame.degrees,122.5)
        var slow = try Drive.Session([],.init(teeth:7,device:.ratchet))
        for i in 0...721 { slow.move(Double(i)/10) }
        slow.move(0)
        XCTAssertEqual(slow.frame.degrees,51.5)
    }

    @MainActor func testNativeCamWithoutLiftTracks() async throws {
        let (doc,_) = try await openExampleDocument("317 Doppio Camshaft")
        defer { doc.cancelOperations() }
        let manifest = doc.part.package.manifest
        var rig = try XCTUnwrap(manifest.compoundMotion)
        rig.joints[1].track = nil
        rig.joints[2].track = nil
        let profiles = try Drive.profiles(manifest,rig:rig)
        XCTAssertEqual(profiles.count,2)
        var s = try Drive.Session(profiles,.init())
        s.move(120)
        let trace = try XCTUnwrap(s.trace(rig))
        XCTAssertEqual(trace.samples[240].point.y,37.96,accuracy:0.001)
        XCTAssertEqual(trace.samples[240].point.z,9)
        let roller = try XCTUnwrap(rig.joints[1].bodies.first)
        XCTAssertEqual(try XCTUnwrap(s.pose(rig)[roller]).translation.y,11.96,accuracy:0.001)
        let negative = try Drive.sweep(profiles,.init(springNPerMM:0,preloadN:0,gravity:-9.81))
        XCTAssertTrue(negative.frames.contains { $0.followers[1].state == .outer })
        XCTAssertTrue(s.result.frames.allSatisfy { $0.followers[1].state == .inner })
        doc.openDrivePlayground()
        XCTAssertNotNil(doc.driveStudy)
        doc.closeCompound()
        XCTAssertNil(doc.driveStudy)
        XCTAssertEqual(doc.part.package.manifest.revision,manifest.revision)
    }
}
