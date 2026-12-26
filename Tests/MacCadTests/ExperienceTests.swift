import AppKit
import XCTest
import simd
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class ExperienceTests: XCTestCase {
    private func rig() -> CompoundMotion {
        .init(joints:(0...1).map { .init(name:"Rail \($0)",axis:[1,0,0],pivot:.zero,ratios:.zero,linear:true,bodies:[]) })
    }
    func testCableOnNestedFollowerMatchesFullAssemblyPose() throws {
        let id = CADID()
        let assembly = CompoundMotion(joints:[
            .init(name:"Turn",axis:[0,0,1],pivot:[3,4,0],ratios:.zero,linear:false,bodies:[CADID()]),
            .init(name:"Slide",parent:0,axis:[1,0,0],pivot:.zero,ratios:.zero,linear:true,bodies:[id,CADID()]),
            .init(name:"Spare",axis:[0,1,0],pivot:.zero,ratios:.zero,linear:true,bodies:[CADID()])
        ])
        var axis = Experience.Axis(joint:0,lower:-180,upper:180,inertia:1)
        axis.speed = 90
        var program = Experience(seconds:1,axes:[axis])
        program.followers = [.init(joint:1,driver:0,gain:0.2)]
        let lead = Experience.Lead(joint:1,anchor:[-2,5,0],tip:[10,0,0],lengthMM:25)
        program.lead = lead
        for frame in try program.simulate(in:assembly,samples:17).frames {
            let m = try XCTUnwrap(program.pose(frame.states,in:assembly)[id])
            let end = simd_quatd(angle:m.angle,axis:m.axis).act(lead.tip-m.pivot) + m.pivot + m.translation
            XCTAssertEqual(try XCTUnwrap(frame.cableSlackMM),lead.lengthMM-simd_distance(lead.anchor,end),accuracy:1e-10)
        }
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

extension ExperienceTests {
    func testInstrumentRateDoesNotChangePhysicsOrCueTiming() throws {
        var a = Experience.Axis(joint:0,lower:-5,upper:50,inertia:3)
        a.motor = .init(); a.travel = 0.65; a.volts = 12; a.damping = 2
        var p = Experience(seconds:0.41,axes:[a])
        p.cues = [.init(time:0.2005,joint:0,volts:-6)]
        let coarse = try p.simulate(in:rig(),samples:3)
        let detailed = try p.simulate(in:rig(),samples:977)
        XCTAssertEqual(coarse.frames.last,detailed.frames.last)
        XCTAssertEqual(coarse.peakAmps,detailed.peakAmps)
        XCTAssertEqual(coarse.suppliedJ,detailed.suppliedJ)
        XCTAssertEqual(coarse.frames[1].states[0].volts,-6)
        XCTAssertEqual(try XCTUnwrap(detailed.frames.last?.states.first?.velocity),-25.85,accuracy:0.03)
        p.seconds = 0.2; p.cues = nil
        let loaded = try p.simulate(in:rig(),samples:2)
        XCTAssertEqual(try XCTUnwrap(loaded.frames.last?.states.first?.motorRPM),4772.9,accuracy:0.1)
    }

    func testVoltageAndTravelLimitsRankUsableChoicesWithoutEditingTheSource() throws {
        var a = Experience.Axis(joint:0,lower:0,upper:200,inertia:2)
        a.motor = .init(); a.volts = 12; a.travel = 1
        let p = Experience(seconds:1,axes:[a])
        let trial = ExperienceTrial(travel:0.5,inertia:3,volts:10,costUSD:nil)
        let row = try trial.evaluate(p,rig(),axis:0,distance:40,current:0.1,budget:20)
        XCTAssertEqual(row.reasons,["Insufficient net travel","Motor current","Missing price"])
        XCTAssertEqual(p.axes[0],a)
        var invalid = p
        invalid.cues = [.init(time:0.2,joint:1,volts:1)]
        XCTAssertThrowsError(try invalid.simulate(in:rig()))
        invalid.cues = nil
        invalid.followers = [.init(joint:0,driver:0,gain:1)]
        XCTAssertThrowsError(try invalid.simulate(in:rig()))
    }
}

extension ExperienceTests {
    @MainActor func testExperienceRestoresCameraAndDoesNotEditTheDocument() async throws {
        let path = ProcessInfo.processInfo.environment["MACCAD_EXPERIENCE_SHOT"]
        let name = path == nil ? "369 Corsa Impact Bench.maccad" : "370 Carrello.maccad"
        let url = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at:repoRoot.appendingPathComponent("Examples/" + name),to:url)
        let doc = try await openDocument(at:url)
        defer { doc.cancelOperations() }
        let first = try XCTUnwrap(doc.part.package.manifest.savedCameraViews.first)
        doc.recallCameraView(first.id)
        let center = doc.camera.center
        let revision = doc.part.package.manifest.revision
        doc.openExperience()
        let p = try XCTUnwrap(doc.experienceSession?.program)
        doc.scrubExperience(0.42)
        XCTAssertFalse(doc.compoundPose.isEmpty)
        let (hostWindow, viewport) = try hostViewport(doc)
        defer { hostWindow.close() }
        viewport.update(increasedContrast: false, light: false)
        let frozen = doc.compoundPose
        doc.scrubExperience(0.8)
        func checkSnapshot(_ expected: CompoundMotion.Frame, freeze: Bool) throws {
            let bodies = try viewport.pngSnapshot(freezePose: freeze).bodies
            XCTAssertFalse(bodies.isEmpty)
            for body in bodies {
                let motion = expected[try XCTUnwrap(body.id)]
                XCTAssertEqual(body.motion, motion)
                XCTAssertEqual(body.offset, motion?.translation ?? .zero)
            }
        }
        XCTAssertNotEqual(frozen, doc.compoundPose)
        try checkSnapshot(frozen, freeze: true)
        try checkSnapshot(doc.compoundPose, freeze: false)
        doc.scrubExperience(0.42)
        if let path {
            let controller = makeDocumentWindow(doc,attachWorkspace:true)
            let window = try XCTUnwrap(controller.window)
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.appearance = NSAppearance(named:.darkAqua)
            window.setContentSize(NSSize(width:1540,height:960))
            window.orderBack(nil)
            defer { window.orderOut(nil); controller.close() }
            let host = try XCTUnwrap(window.contentView)
            try await Task.sleep(for:.milliseconds(650))
            try await captureLiveViewportHost(host,document:doc).write(to:URL(fileURLWithPath:path))
            try doc.presentExperience(p,fraction:0.3,mounted:true)
            XCTAssertNotEqual(doc.camera.center,center)
        }
        var revised = p
        revised.seconds += 0.1
        try doc.presentExperience(revised,fraction:0.3)
        XCTAssertEqual(doc.camera.center,center)
        XCTAssertEqual(doc.experienceSession?.run.frames.last?.time,revised.seconds)
        doc.closeCompound()
        viewport.update(increasedContrast: false, light: false)
        try checkSnapshot(.init(), freeze: true)
        XCTAssertNil(doc.experienceSession)
        XCTAssertTrue(doc.compoundPose.isEmpty)
        XCTAssertEqual(doc.camera.center,center)
        XCTAssertEqual(doc.part.package.manifest.revision,revision)
    }
}

// MOD-150–152. Sensor frames and physical geometry must describe the same motion.
extension ExperienceTests {
    func testSaturatedServoReversesAtScheduledTargetOnIrregularClock() throws {
        var a = Experience.Axis(joint:0,lower:-100,upper:100,inertia:1)
        a.motor = .init(); a.travel = 10; a.proximity = 10
        a.control = .init(target:100,kp:1,ki:8,kd:0.003,limitV:4)
        a.control?.targets = [.init(time:0.40025,target:-10)]
        let p = Experience(seconds:2,axes:[a])
        let times = [0,0.4,0.40025,0.402,2]
        let r = try p.simulate(in:rig(),at:times)
        XCTAssertEqual(r.frames.map(\.time),times)
        let states = r.frames.map { $0.states[0] }
        XCTAssertTrue(try XCTUnwrap(states[1].feedback).near)
        XCTAssertTrue(try XCTUnwrap(states[1].feedback).saturated)
        XCTAssertEqual(states[1].volts,4)
        XCTAssertEqual(states[2].feedback?.target,-10)
        XCTAssertEqual(states[3].volts,-4)
        XCTAssertEqual(states[4].position,-10,accuracy:0.02)
        let dense = try p.simulate(in:rig(),samples:1901)
        XCTAssertEqual(r.frames.last,dense.frames.last)
        XCTAssertEqual(r.suppliedJ,dense.suppliedJ)
        XCTAssertThrowsError(try p.simulate(in:rig(),at:[0,0.4,0.4]))
        XCTAssertEqual(try JSONDecoder().decode(Experience.self,from:JSONEncoder().encode(p)),p)
    }

    func testVelocityControlUsesRateAndRespectsCutoff() throws {
        var a = Experience.Axis(joint:0,lower:-100,upper:100,inertia:1)
        a.motor = .init(); a.travel = 10
        a.control = .init(mode:"velocity",target:50,kp:0.04,ki:0.4,kd:0.0002)
        a.sensor = 50
        let p = Experience(seconds:2,axes:[a])
        let run = try p.simulate(in:rig(),samples:3)
        let rate = try XCTUnwrap(run.frames[1].states[0].feedback)
        XCTAssertEqual(rate.velocity,50,accuracy:0.01)
        XCTAssertEqual(rate.error,50 - rate.velocity,accuracy:1e-10)
        XCTAssertEqual(run.events.map(\.reason),["sensor"])
        let last = run.frames[2].states[0]
        XCTAssertTrue(last.tripped)
        XCTAssertEqual(last.volts,0)
        XCTAssertTrue(try XCTUnwrap(last.feedback).limit)
        var invalid = p
        invalid.cues = [.init(time:0.5,joint:0,volts:10)]
        XCTAssertThrowsError(try invalid.simulate(in:rig()))
        invalid.cues = nil; invalid.axes[0].control?.kp = -.infinity
        XCTAssertThrowsError(try invalid.simulate(in:rig()))
    }

    func testMountedCameraRotatesByReportedAngleAndLockFollowsBase() throws {
        let camera = CADID(), base = CADID()
        let assembly = CompoundMotion(joints:[
            .init(name:"Base",axis:[1,0,0],pivot:.zero,ratios:.zero,linear:false,bodies:[base]),
            .init(name:"Tilt",parent:0,axis:[1,0,0],pivot:.zero,ratios:.zero,linear:false,bodies:[camera])])
        var a = Experience.Axis(joint:1,lower:-100,upper:100,inertia:0.006)
        a.motor = .init(); a.travel = 12; a.control = .init(kp:1,ki:1,kd:0.05)
        a.disturbance = .init(); a.disturbance?.baseJoint = 0; a.disturbance?.amplitude = 8
        var p = Experience(seconds:1,axes:[a])
        for locked in [false,true] {
            p.axes[0].locked = locked
            let run = try p.simulate(in:assembly,samples:5)
            let states = run.frames[1].states
            let f = try XCTUnwrap(states[0].feedback)
            let pose = p.pose(states,in:assembly)
            XCTAssertEqual(try XCTUnwrap(pose[base]).angle,8 * .pi/180,accuracy:1e-10)
            XCTAssertEqual(try XCTUnwrap(pose[camera]).angle,abs(f.position) * .pi/180,accuracy:1e-10)
            XCTAssertEqual(f.encoder,states[0].position)
            if locked {
                XCTAssertEqual(f.error,-8,accuracy:1e-9)
                XCTAssertEqual(run.heatJ,0)
            } else {
                XCTAssertLessThan(abs(f.error),0.1)
                XCTAssertGreaterThan(run.heatJ,0)
            }
        }
        p.axes[0].disturbance?.baseJoint = 1
        XCTAssertThrowsError(try p.simulate(in:assembly))
    }

    func testThreeAxisCameraCancelsAncestorsInReverseOrder() throws {
        // Cardano's physical hierarchy. Compare the final lens orientation, not
        // three independent angle errors, which cannot simply be added.
        let axes: [SIMD3<Double>] = [[1,0,0],[0,1,0],[0,0,1]]
        let directions = axes + axes.reversed()
        let joints: [CompoundMotion.Joint] = directions.enumerated().map { i, direction in
            .init(name:"J\(i)",parent:i == 0 ? nil : i-1,axis:direction,pivot:[2,0,32],
                  ratios:.zero,linear:false,bodies:[CADID()])
        }
        let rig = CompoundMotion(joints:joints)
        let camera = joints[5].bodies[0]
        let drives = (0..<3).map { i -> Experience.Axis in
            var a = Experience.Axis(joint:5-i,lower:-90,upper:90,inertia:0.006)
            a.motor = .init(); a.travel = 12; a.control = .init(kp:1,ki:1,kd:0.05)
            a.disturbance = .init(); a.disturbance?.baseJoint = i
            a.disturbance?.amplitude = 8 + Double(i)
            a.disturbance?.frequencyHz = 0.6 + Double(i) * 0.2
            return a
        }
        var p = Experience(seconds:2,axes:drives)
        func lensRMS() throws -> Double {
            let run = try p.simulate(in:rig,samples:121)
            var sum = 0.0
            for frame in run.frames {
                let m = try XCTUnwrap(p.frame(frame.states,in:rig)[camera])
                var expected = simd_quatd(angle:0,axis:axes[0])
                for i in axes.indices {
                    let base = (8 + Double(i)) * sin(2 * .pi * (0.6 + Double(i) * 0.2) * frame.time)
                    expected *= simd_quatd(angle:base * .pi/180,axis:axes[i])
                }
                for i in axes.indices.reversed() {
                    expected *= simd_quatd(angle:frame.states[i].position * .pi/180,axis:axes[i])
                }
                let actual = simd_quatd(angle:m.angle,axis:m.axis)
                XCTAssertEqual(abs(simd_dot(actual,expected)),1,accuracy:1e-10)
                sum += m.angle * m.angle
            }
            return sqrt(sum / Double(run.frames.count))
        }
        let active = try lensRMS()
        for i in p.axes.indices { p.axes[i].locked = true }
        let rigid = try lensRMS()
        XCTAssertGreaterThan(rigid,0.1)
        XCTAssertLessThan(active,rigid * 0.15)
    }

    func testPayloadStepOnVerticalSlideAndPassiveIsolation() throws {
        var z = rig()
        z.joints[0].axis = [0,0,1]
        var a = Experience.Axis(joint:0,lower:-100,upper:100,inertia:1)
        a.disturbance = .init()
        a.disturbance?.force = 4; a.disturbance?.payload = 1
        a.disturbance?.startTime = 0.01025; a.disturbance?.endTime = 0.02075
        var p = Experience(seconds:0.03,axes:[a]); p.gravity = -1
        let run = try p.simulate(in:z,at:[0,0.015,0.03])
        let active = try XCTUnwrap(run.frames[1].states[0].feedback)
        XCTAssertEqual(active.force,2,accuracy:1e-8)
        XCTAssertEqual(active.acceleration,1000,accuracy:1e-7)
        XCTAssertEqual(run.frames[2].states[0].velocity,-9,accuracy:1e-8)

        // Base-excited mass-spring-damper. Verify steady-state transmissibility
        // against |(k + i c w) / (k - m w² + i c w)| independently of the solver.
        a.spring = 100; a.damping = 3; a.disturbance = .init()
        a.disturbance?.amplitude = 1; a.disturbance?.frequencyHz = 8; a.disturbance?.phaseDegrees = 90
        let isolated = try Experience(seconds:6,axes:[a]).simulate(in:z,samples:1201)
        let readings = isolated.frames.suffix(200).compactMap { $0.states[0].feedback?.position }
        XCTAssertEqual(readings.count,200)
        let amplitude = sqrt(readings.reduce(0.0) { $0 + $1*$1 } / 100)
        let w = 16 * Double.pi
        XCTAssertEqual(amplitude,hypot(100,3*w) / hypot(100 - w*w,3*w),accuracy:0.003)
    }
}
