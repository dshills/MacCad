import XCTest
import MacCadCore
import simd
@testable import MacCad

final class DynamicDriveTests: XCTestCase {
    // MOD-84. A split sample at contact must agree with arbitrary-step playback.
    func testAnalyticStopStaticFrictionAndPoweredReversal() {
        let stop = DynamicDrive.step(startRadS: 3,seconds: 9,inertiaKgM2: 2,torqueNM: 0,frictionNM: 2)
        XCTAssertEqual(stop.deltaRad,4.5,accuracy:1e-10)
        XCTAssertEqual(stop.speedRadS,0)
        let held = DynamicDrive.step(startRadS: 0,seconds: 2,inertiaKgM2: 1,torqueNM: -1,frictionNM: 1)
        XCTAssertEqual(held.travelRad,0)
        let reverse = DynamicDrive.step(startRadS: 3,seconds: 3,inertiaKgM2: 1,torqueNM: -2,frictionNM: 1)
        XCTAssertEqual(reverse.speedRadS,-2,accuracy:1e-10)
        XCTAssertEqual(reverse.travelRad,3.5,accuracy:1e-10)
        XCTAssertEqual(reverse.deltaRad,-0.5,accuracy:1e-10)
        let drag = DynamicDrive.step(startRadS: 10,seconds: 2,inertiaKgM2: 2,torqueNM: 0,frictionNM: 0,dampingNMS: 1)
        XCTAssertEqual(drag.speedRadS,10/exp(1.0),accuracy:1e-10)
        XCTAssertEqual(drag.deltaRad,20*(1-exp(-1.0)),accuracy:1e-10)
    }

    func testOffsetPolarInertiaInTiltedPlane() async throws {
        let box = try await geometry.box(width:6,depth:6,height:6)
        let scene = try await geometry.scene(for:box)
        let center = (scene.properties.minimum + scene.properties.maximum) / 2
        let axis = simd_normalize(SIMD3<Double>(1,1,1))
        // A 6 mm cube has a 6 mm² polar moment per unit mass on any centered axis.
        let radius = try DynamicDrive.meanRadiusSquared(scene,axis:axis,pivot:center + [2,-2,0])
        XCTAssertEqual(radius,6 + 8,accuracy:1e-8)
    }

    func testReflectedInertiaPowerAndCoast() throws {
        let input = DynamicDrive.Shaft(joint:0,gain:1,massKg:1,inertiaKgM2:1,loadNM:0,fallbackBodies:0)
        let output = DynamicDrive.Shaft(joint:1,gain:-0.5,massKg:1,inertiaKgM2:4,loadNM:2,fallbackBodies:0)
        let model = try DynamicDrive(.init(motorNM:5,duration:12,motorSeconds:2,loadNM:2,dragNM:0,dampingNMS:0),
                                     shafts:[input,output])
        XCTAssertEqual(model.inertiaKgM2,2)
        let end = model.sample(2)
        XCTAssertEqual(end.phase,"coasting")
        XCTAssertEqual(end.kineticJ,16,accuracy:1e-10)
        XCTAssertEqual(end.motorWorkJ,20,accuracy:1e-10)
        XCTAssertEqual(end.momentumNMS,8,accuracy:1e-10)
        let rest = model.sample(12)
        XCTAssertEqual(rest.phase,"stopped")
        XCTAssertEqual(rest.outputWorkJ,20,accuracy:1e-10)
        XCTAssertEqual(rest.frictionJ,0,accuracy:1e-10)
        var train = try ConnectedDrive.Session(.init(shafts:[
            .init(joint:0,name:"Motor",parent:nil,ratio:1,lash:0),
            .init(joint:1,name:"Wheel",parent:0,ratio:-0.5,lash:0)
        ]), .init())
        train.dynamics = model
        train.tick(seconds:1)
        XCTAssertEqual(train.frame.inputW,10,accuracy:1e-10)
        XCTAssertEqual(train.frame.outputW,2,accuracy:1e-10)
        XCTAssertEqual(train.frame.shafts[1].rpm,-30/Double.pi,accuracy:1e-10)
        train.tick(seconds:10)
        XCTAssertEqual(train.frame.shafts[1].rpm,0)
        train.seek(1)
        XCTAssertEqual(train.frame.shafts[1].rpm,-30/Double.pi,accuracy:1e-10)
        XCTAssertThrowsError(try DynamicDrive(.init(duration:1,motorSeconds:2),shafts:[input,output]))
    }
}
