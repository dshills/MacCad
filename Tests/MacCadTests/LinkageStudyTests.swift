import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class LinkageStudyTests: XCTestCase {
    typealias M = AssemblyMechanism
    typealias P = M.Point
    private func hinge(_ a: CADID?, _ b: CADID?, _ p: P, axis: P = [0,0,1]) -> M.Constraint {
        .init(kind: .hinge, a: .init(body: a, point: p, axis: axis), b: .init(body: b, point: p, axis: axis))
    }

    private func fourBar(toggle: Bool = false) -> M {
        let a = CADID(), b = CADID(), c = CADID()
        let p: P = toggle ? [0,20,0] : [20,0,0]
        let q: P = toggle ? [40,20,0] : [80,50,0]
        let r: P = toggle ? [40,0,0] : [100,0,0]
        return M(groups: [.init(name:"Arm", bodies:[a]), .init(name:"Rod", bodies:[b]), .init(name:"Rocker", bodies:[c])],
                 constraints: [hinge(nil,a,.zero), hinge(a,b,p), hinge(b,c,q), hinge(c,nil,r)])
    }

    func testSynchronizedLoopsKeepBranchAndReverseFromSolvedPose() throws {
        let left = fourBar(), right = fourBar()
        let graph = M(groups: left.groups + right.groups, constraints: left.constraints + right.constraints)
        let drive = LinkageStudy(drivers:[.init(constraint:1),.init(constraint:5,ratio:-2)],
                                 steps:16, tracer:.init(body:left.groups[1].bodies[0],point:[20,0,0]))
        let result = try graph.run(drive)
        XCTAssertNil(result.stop)
        XCTAssertEqual(result.frames.count,17)
        for frame in result.frames {
            let theta = frame.degrees * .pi / 180
            let trace = try XCTUnwrap(frame.trace)
            XCTAssertLessThan(simd_distance(trace,[20*cos(theta),20*sin(theta),0]),1e-6)
            let pin = frame.poses[3].placement.point([20,0,0])
            XCTAssertLessThan(simd_distance(pin,[20*cos(-2*theta),20*sin(-2*theta),0]),1e-6)
            for j in [0,3] {
                let a = frame.poses[j].placement.point([20,0,0])
                let b = frame.poses[j+1].placement.point([80,50,0])
                let c = frame.poses[j+2].placement.point([80,50,0])
                XCTAssertLessThan(simd_distance(b,c),1e-6)
                XCTAssertGreaterThan(simd_cross(P(100,0,0)-a,b-a).z,0)
            }
        }
        let at = graph.at(result.frames[4])
        var backwards = drive
        backwards.sweepDegrees = -90
        let reversed = try XCTUnwrap(at.run(backwards).frames.last)
        for pose in reversed.poses {
            XCTAssertLessThan(simd_length(pose.translation),1e-6)
            XCTAssertLessThan(simd_length(pose.placement.rotation.imag),1e-6)
        }
    }

    func testToggleBetweenFramesStopsAndDependentInputFails() throws {
        let one = fourBar(toggle:true), two = fourBar(toggle:true)
        let pair = M(groups:one.groups + two.groups, constraints:one.constraints + two.constraints)
        var drive = LinkageStudy(drivers:[.init(constraint:1), .init(constraint:5)], steps:7)
        let result = try pair.run(drive)
        XCTAssertNotNil(result.stop)
        XCTAssertEqual(result.frames.count,2)
        drive.drivers[1].constraint = 3
        XCTAssertThrowsError(try pair.run(drive))
        drive.drivers[1].constraint = Int.min
        XCTAssertThrowsError(try pair.run(drive))
        drive.drivers.removeLast()
        XCTAssertThrowsError(try pair.run(drive))
    }

    func testSpatialUniversalJointTracksPerpendicularAxes() throws {
        let a = CADID(), b = CADID()
        let graph = M(groups:[.init(name:"Input",bodies:[a]),.init(name:"Output",bodies:[b])],
                      constraints:[hinge(nil,a,.zero),hinge(nil,b,.zero,axis:[0,0.6,0.8]),
                                   .init(kind:.universal,a:.init(body:a,point:.zero,axis:[1,0,0]),
                                         b:.init(body:b,point:.zero,axis:[0,0.8,-0.6]))])
        let result = try graph.run(.init(drivers:[.init(constraint:1)],steps:12))
        XCTAssertNil(result.stop)
        for frame in result.frames {
            let cross = frame.poses[1].placement.rotation.act([0,0.8,-0.6])
            let theta = frame.degrees * .pi / 180
            XCTAssertEqual(simd_dot(cross,[cos(theta),sin(theta),0]),0,accuracy:1e-7)
            XCTAssertEqual(simd_dot(cross,[0,0.6,0.8]),0,accuracy:1e-7)
        }
    }

    func testPowerAndReactionsAgreeWithAnalyticRotatingMass() throws {
        let id = CADID(), center: P = [100,0,0]
        let graph = M(groups:[.init(name:"Lever",bodies:[id])],constraints:[hinge(nil,id,.zero)])
        var drive = LinkageStudy(drivers:[.init(constraint:1)],steps:4,tracer:.init(body:id,point:center),
                                 rpm:60,gravity:[0,-10,0],
                                 loads:[.init(body:id,center:center,massKG:2,inertiaKGMM2:[100,200,200],
                                              forceN:[0,-3,0],point:[50,0,0])])
        let report = try graph.run(drive)
        let zero = try XCTUnwrap(report.frames.first?.dynamics)
        XCTAssertEqual(zero.torqueNM,2.15,accuracy:1e-7)
        XCTAssertEqual(zero.equivalentInertiaKGM2,0.0202,accuracy:1e-9)
        XCTAssertEqual(zero.kineticJ,0.0202 * 2 * Double.pi * Double.pi,accuracy:1e-7)
        XCTAssertEqual(try XCTUnwrap(zero.mechanicalAdvantage),0.25,accuracy:1e-8)
        XCTAssertEqual(zero.reactions[0].forceN.x,-0.8 * Double.pi * Double.pi,accuracy:1e-7)
        XCTAssertEqual(zero.reactions[0].forceN.y,23,accuracy:1e-7)
        let top = try XCTUnwrap(report.frames[1].dynamics)
        XCTAssertEqual(top.torqueNM,0,accuracy:1e-7)
        XCTAssertEqual(top.potentialJ,2,accuracy:1e-7)
        drive.loads[0].inertiaKGMM2 = [0,0,1]
        XCTAssertThrowsError(try graph.run(drive))
    }

    func testReturnCamTransmitsInstantaneousTorqueAndAcceleratesAtReversal() throws {
        let id = CADID(), center: P = [100,0,0]
        let graph = M(groups:[.init(name:"Follower", bodies:[id])], constraints:[hinge(nil,id,.zero)])
        let cam = LinkageStudy.Cam(startDegrees:0, durationDegrees:180, liftDegrees:-90)
        let drive = LinkageStudy(drivers:[.init(constraint:1, ratio:2, cam:cam)], sweepDegrees:180, steps:8,
                                 tracer:.init(body:id, point:center), rpm:30 / .pi, gravity:.zero,
                                 loads:[.init(body:id, center:center, massKG:2)])
        let result = try graph.run(drive)
        XCTAssertNil(result.stop)
        let d = result.frames.compactMap(\.dynamics)
        guard d.count == 9 else { return XCTFail("Missing cam dynamics") }
        // Hinge angle −π/2 sin⁴(2φ), input speed 1 rad/s, inertia 0.02 kg·m².
        let pi = Double.pi
        XCTAssertEqual(d[1].kineticJ, 0.01*pi*pi, accuracy:1e-8)
        XCTAssertEqual(d[1].driverTorquesNM[0], -0.08*pi, accuracy:1e-8)
        XCTAssertEqual(d[1].torqueNM, 0.08*pi*pi, accuracy:1e-8)
        XCTAssertEqual(d[3].torqueNM, -d[1].torqueNM, accuracy:1e-8)
        XCTAssertEqual(d[2].torqueNM, 0, accuracy:1e-8)
        XCTAssertEqual(d[2].driverTorquesNM[0], 0.16*pi, accuracy:1e-8)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(result.frames[2].trace), [0,-100,0]), 1e-7)
        for i in 4...8 {
            XCTAssertLessThan(simd_distance(try XCTUnwrap(result.frames[i].trace), center), 1e-7)
            XCTAssertEqual(d[i].driverTorquesNM[0], 0, accuracy:1e-8)
        }
    }

    func testCamWrapUsesAuthoredPoseAndChecksBetweenFramesInReverse() throws {
        var driver = LinkageStudy.Driver(constraint:1, ratio:-2,
                                        cam:.init(startDegrees:315, durationDegrees:180, liftDegrees:60))
        let decoded = try JSONDecoder().decode(LinkageStudy.Driver.self, from:JSONEncoder().encode(driver))
        XCTAssertEqual(decoded, driver)
        XCTAssertEqual(driver.angleDegrees(at:0), 0, accuracy:1e-9)
        XCTAssertEqual(driver.angleDegrees(at:22.5), -15, accuracy:1e-9)
        XCTAssertEqual(driver.angleDegrees(at:-22.5), 45, accuracy:1e-9)
        XCTAssertEqual(driver.angleDegrees(at:180), 0, accuracy:1e-9)

        // This 1° lobe passes through a straight linkage between two identical dwell poses.
        let graph = fourBar(toggle:true)
        driver.cam = .init(startDegrees:355, durationDegrees:1, liftDegrees:90)
        func solve() throws -> LinkageStudy.Report {
            try graph.run(.init(drivers:[driver], sweepDegrees:5, steps:1))
        }
        XCTAssertNotNil(try solve().stop)
        driver.cam?.liftDegrees = 0
        XCTAssertNil(try solve().stop)
        driver.cam?.durationDegrees = 0
        XCTAssertThrowsError(try solve())
    }

    func testLoadedFourBarTorqueMatchesWorkAlongConstrainedPath() throws {
        let graph = fourBar()
        let drive = LinkageStudy(drivers:[.init(constraint:1)],sweepDegrees:0.2,steps:2,rpm:120,
                                 gravity:[0,-10,0],loads:[.init(body:graph.groups[1].bodies[0],
                                 center:[50,25,0],massKG:2,inertiaKGMM2:[50,900,900])])
        let d = try graph.run(drive).frames.compactMap(\.dynamics)
        XCTAssertEqual(d.count,3)
        let change = (d[2].kineticJ + d[2].potentialJ) - (d[0].kineticJ + d[0].potentialJ)
        XCTAssertEqual(change / (0.2 * Double.pi / 180),d[1].torqueNM,accuracy:1e-5)
    }

    @MainActor func testSavedStudyAndAppliedPoseReopenOnRealBody() async throws {
        let (history,stock,_) = try await makeStockHistory(thickness:10)
        let drive = LinkageStudy(drivers:[.init(constraint:1)],sweepDegrees:90,steps:2)
        let graph = M(groups:[.init(name:"Lever",bodies:[stock.id])],
                      constraints:[hinge(nil,stock.id,.zero)],study:drive)
        var package = history.current.package
        package.manifest.mechanism = graph.at(try XCTUnwrap(graph.run(drive).frames.last))
        try history.commit(await history.prepare(package))
        let reopened = try await roundTrip(history,named:"Lever.maccad")
        let saved = try XCTUnwrap(reopened.package.manifest.mechanism)
        XCTAssertEqual(saved.study,drive)
        let placement = try XCTUnwrap(reopened.assembly.placements[stock.id])
        XCTAssertLessThan(simd_distance(placement.point([20,0,0]),[0,20,0]),1e-6)
        let next = try XCTUnwrap(saved.run(drive).frames.last)
        XCTAssertLessThan(simd_distance(next.poses[0].placement.point([20,0,0]),[-20,0,0]),1e-6)
        history.undo()
        XCTAssertNil(history.current.package.manifest.mechanism)
    }
}
