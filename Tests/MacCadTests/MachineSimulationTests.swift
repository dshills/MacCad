import AppKit
import XCTest
@testable import MacCad
@testable import MacCadCore

final class MachineSimulationTests: XCTestCase {
    func testImperialFlankContactAndDetent() throws {
        let g = try MotorDrive.IndexGeometry(slots: 6, centersMM: 81, rollerRadiusMM: 4, slotWidthMM: 8.8)
        let back = try MotorDrive.IndexGeometry(slots: 6, centersMM: 81, rollerRadiusMM: 4, slotWidthMM: 8.8, reverse: true)
        XCTAssertEqual(g.phase(at: 0.34), "takeUp")
        XCTAssertEqual(g.angle(at: 0.5), -Double.pi / 6 + 2 * asin(0.4 / 81), accuracy: 1e-10)
        XCTAssertEqual(g.angle(at: 0.7), -Double.pi / 3, accuracy: 1e-10)
        var previous = 0.0
        for i in 0...1000 {
            let t = Double(i) / 1000, a = g.angle(at: t)
            XCTAssertEqual(a, -back.angle(at: t)); XCTAssertLessThanOrEqual(a, previous)
            previous = a
            if (g.entry...g.exit).contains(t) {
                let theta = t * 2 * Double.pi, slot = a + g.halfPitch
                let offset = (81 + 40.5 * cos(theta)) * sin(slot) - 40.5 * sin(theta) * cos(slot)
                XCTAssertLessThanOrEqual(abs(offset), 0.4000001)
                if g.phase(at: t) == "driving" {
                    let along = (81 + 40.5 * cos(theta)) * cos(slot) + 40.5 * sin(theta) * sin(slot)
                    XCTAssertEqual(hypot(offset, min(0, along - 40.5)), 0.4, accuracy: 1e-9)
                }
            }
        }
        XCTAssertThrowsError(try MotorDrive.IndexGeometry(slots: 6, centersMM: 81, rollerRadiusMM: 4.41, slotWidthMM: 8.8))
        XCTAssertThrowsError(try MotorDrive.IndexGeometry(slots: 6, centersMM: 10, rollerRadiusMM: 4, slotWidthMM: 8.8))
    }
}

extension MachineSimulationTests {
    func testTorqueRampAndBlockedMotor() {
        let clock = MotorDrive.Clock(rpm: 60, turns: 2, load: .init(torqueNm: 1.5, resistanceNm: 0.5, inertiaKgM2: 0.1))
        XCTAssertEqual(clock.ramp, .pi / 5, accuracy: 1e-10)
        XCTAssertEqual(clock.duration, 2 + .pi / 10, accuracy: 1e-10)
        for f in [0.01,0.25,0.5,1.0] {
            XCTAssertEqual(clock.position(clock.seconds(at: f) / clock.duration), f, accuracy: 1e-10)
        }
        let blocked = MotorDrive.Clock(rpm: -5, turns: 1, load: .init(torqueNm: 0.2, resistanceNm: 0.21))
        XCTAssertTrue(blocked.stalled); XCTAssertEqual(blocked.position(1), 0)
    }

    func testGravitySpringEquilibriumStictionAndStops() throws {
        let clock = MotorDrive.Clock(rpm: 30, turns: 1, load: nil)
        let track = MotorDrive.Track(keys: [.init(fraction: 0, value: 0), .init(fraction: 1, value: 0)])
        var slider = MotorDrive.Slider(massKg: 1, stiffnessNPerMM: 1, dampingNsPerM: 45, frictionN: 0, gravityMPerS2: -9.81)
        func solve() throws -> MotorDrive.Response { try .integrate(slider, anchor: track, clock: clock) }
        let free = try solve()
        XCTAssertEqual(free.track.value(at: 1), -9.81, accuracy: 0.001)
        XCTAssertEqual(free.force(at: 1), 9.81, accuracy: 0.001)
        slider.lowerMM = -4
        XCTAssertEqual(try solve().track.value(at: 1), -4, accuracy: 1e-8)
        slider.frictionN = 12
        XCTAssertEqual(try solve().track.value(at: 1), 0)
        slider.massKg = 0
        XCTAssertThrowsError(try solve())
    }

    func testLostMotionOnReversalAndRatchetHold() throws {
        let input = MotorDrive.Track(keys: [.init(fraction: 0,value: 0), .init(fraction: 0.5,value: 93),
                                            .init(fraction: 1,value: 0)], curve: .linear)
        let output = try MotorDrive.Response.transmit(.init(backlashDegrees: 5), command: input).track
        XCTAssertEqual(output.value(at: 0.51), 93, accuracy: 1e-9); XCTAssertEqual(output.value(at: 1), 5)
        let latched = try MotorDrive.Response.transmit(.init(ratchetTeeth: 12), command: input).track
        XCTAssertEqual(latched.value(at: 1), 90)
        let disk = MotorDrive.Cam(command: input, radius: 10, a: -10, b: 0)
        XCTAssertEqual(disk.lift(at: 0.5), 10 - 10 * cos(93 * Double.pi / 180), accuracy: 1e-10)
    }
}


extension MachineSimulationTests {
    @MainActor func testLoadedMotionAndIndexRanking() async throws {
        let goal = MotorDrive.Intent(), choices = try IndexAlternative.rank(goal, objective: "precision")
        XCTAssertGreaterThanOrEqual(choices.count, 3)
        XCTAssertTrue(zip(choices, choices.dropFirst()).allSatisfy { $0.lostDegrees <= $1.lostDegrees })
        XCTAssertTrue(choices.allSatisfy { $0.span <= 150 && $0.geometry.clearanceMM >= 0.099999 })
        let compact = try IndexAlternative.rank(goal, objective: "compact")
        XCTAssertLessThan(try XCTUnwrap(compact.first).span, try XCTUnwrap(choices.first).span)
        XCTAssertTrue(try IndexAlternative.rank(.init(envelopeMM: 20, minimumPlayMM: 10), objective: "compact").isEmpty)

        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.changeGearTrain).value
        let bodies = doc.part.assembledBodies.map(\.id)
        guard bodies.count >= 3 else { return XCTFail("Expected gear train") }
        var drive = MotorDrive(rpm: 15, turns: 1, stages: [
            .init(body:bodies[0],kind:.motor,axis:.z),
            .init(body:bodies[1],kind:.rotateTrack,axis:.z),
            .init(body:bodies[2],kind:.slideTrack,axis:.x,track:.init(keys:[.init(fraction:0,value:0),.init(fraction:1,value:20)]))
        ])
        drive.stages[1].independentRPM = 30
        drive.stages[2].crossTravel = .init(keys:[.init(fraction:0,value:0),.init(fraction:1,value:-7)])
        let ideal = try drive.resolve(in: doc.part)
        XCTAssertEqual(try XCTUnwrap(ideal.pose(at:1)[bodies[1]]).angle,4 * .pi,accuracy:1e-10)
        XCTAssertEqual(ideal.pose(at:1)[bodies[2]]?.translation,SIMD3(20,0,-7))
        drive.load = .init(torqueNm:1,resistanceNm:2)
        let blocked = try drive.resolve(in: doc.part)
        XCTAssertFalse(try XCTUnwrap(blocked.findings.first).passed)
        XCTAssertEqual(blocked.pose(at:1), blocked.pose(at:0))
        drive.stages[2].axis = .z
        XCTAssertThrowsError(try drive.resolve(in:doc.part))
    }

    @MainActor func testSimulationWorkspaceOnLocalCopy() async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_SIMULATION_CAPTURE"] else {
            throw XCTSkip("Opt in with a local example package path.")
        }
        let folder = try temporaryFolder(), copy = folder.appendingPathComponent("Index.maccad")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
        let app = Application(documentRecoveryRoot:folder.appendingPathComponent("Recovery"))
        defer { for c in app.mcpWindows { c.window?.close() } }
        let controller = try await app.mcpOpen(copy), window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named:.darkAqua)
        window.setContentSize(NSSize(width:1450,height:1010))
        let doc = controller.sceneDocument
        await doc.waitUntilIdle()
        let motion = try XCTUnwrap(doc.part.package.manifest.motorDrive).resolve(in:doc.part)
        let wheel = try XCTUnwrap(motion.steps.compactMap { $0.stage.contact?.wheel }.first)
        doc.beginMotor()
        doc.simulationTrail = wheel
        doc.simulationDrive = motion
        doc.positionMotor(motion, at:0.5)
        try await Task.sleep(for:.milliseconds(800))
        let viewport = try XCTUnwrap(doc.solidViewport), content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        viewport.update(increasedContrast:false,light:false)
        let bodies = doc.visibleGeometry, renderer = try ViewportRenderer()
        try renderer.setMeshes(bodies.map(\.scene.mesh))
        var rotations = [Int:ViewportRenderer.BodyRotation]()
        for (i,b) in bodies.enumerated() {
            guard let m = doc.motorPose[b.id],m.angle != 0 else { continue }
            rotations[i] = .init(pivot:m.pivot,axis:m.axis,angle:m.angle)
        }
        renderer.setBodyTransforms(offsets:bodies.map { doc.motorPose[$0.id]?.translation ?? .zero }, rotations:rotations)
        let presets = doc.viewportAppearancePresets
        renderer.bodyAppearance = .init(increasedContrast:false, light:false, showsTangentEdges:doc.viewportShowsTangentEdges,
            presets:Dictionary(uniqueKeysWithValues:bodies.enumerated().map { ($0.offset,presets[$0.element.id] ?? .default) }),
            sources:bodies.map { ($0.id,$0.scene.mesh) })
        let frame = try await renderer.captureViewport(width:Int(viewport.bounds.width),height:Int(viewport.bounds.height),
            camera:doc.camera, framing:nil, blueprintSplit:nil, section:nil, clearColor:ViewportRenderer.background, contourWidth:1)
        defer { doc.closeMotor() }
        let data = try captureHostWithViewport(content, viewport: viewport, model: frame)
        let image = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        image.name = "Simulation workspace"
        image.lifetime = .keepAlways
        add(image)
        XCTAssertNotNil(doc.simulationTrail); XCTAssertTrue(motion.findings.allSatisfy(\.passed))
    }
}

extension MachineSimulationTests {
    func testRotorTorqueFrictionAndGravity() throws {
        let still = MotorDrive.Track(keys: [.init(fraction: 0, value: 0), .init(fraction: 1, value: 0)], curve: .linear)
        let clock = MotorDrive.Clock(rpm: 60, turns: 1, load: nil)
        var rotor = MotorDrive.Rotor()
        rotor.inertiaKgM2 = 1
        rotor.driveNm = 2
        rotor.stiffnessNmPerRad = 0
        rotor.dampingNms = 0
        let free = try rotor.solve(anchor: still, clock: clock, axis: .x)
        XCTAssertEqual(free.track.value(at: 1), 180 / .pi, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(free.rotor(at: 1)).rpm, 60 / .pi, accuracy: 1e-8)
        rotor.frictionNm = 2
        XCTAssertEqual(try rotor.solve(anchor: still, clock: clock, axis: .x).track.value(at: 1), 0)
        rotor.frictionNm = 0
        rotor.dampingNms = 4
        let damped = try rotor.solve(anchor: still, clock: clock, axis: .x)
        XCTAssertEqual(try XCTUnwrap(damped.rotor(at: 1)).rpm, (1 - exp(-4.0)) * 15 / .pi, accuracy: 1e-5)

        // Small-angle pendulum, quarter period with the parallel-axis correction.
        rotor.dampingNms = 0
        rotor.driveNm = 0
        rotor.gravityMPerS2 = 9.81
        rotor.offsetMM = 1000
        rotor.clockingDegrees = 5
        let period = 2 * Double.pi * sqrt(2 / 9.81)
        let swing = try rotor.solve(anchor: still, clock: .init(rpm: 240 / period, turns: 1, load: nil), axis: .y)
        XCTAssertEqual(swing.track.value(at: 1), -5, accuracy: 0.01)
    }

    func testRotorBacklashBeltCapAndOverhungSupports() throws {
        let input = MotorDrive.Track(keys: [.init(fraction: 0, value: 0), .init(fraction: 1, value: 90)], curve: .linear)
        let clock = MotorDrive.Clock(rpm: 600, turns: 1, load: nil)
        var rotor = MotorDrive.Rotor()
        rotor.inertiaKgM2 = 1
        rotor.gravityMPerS2 = 9.81
        rotor.backlashDegrees = 20
        rotor.pitchRadiusMM = 10
        XCTAssertThrowsError(try rotor.solve(anchor: input, clock: clock, axis: .x))
        rotor.pretensionN = 2
        rotor.loadStationMM = 150
        let response = try rotor.solve(anchor: input, clock: clock, axis: .x)
        XCTAssertEqual(response.track.value(at: 0.1), 0)
        let end = try XCTUnwrap(response.rotor(at: 1))
        XCTAssertTrue(end.limited)
        XCTAssertEqual(end.springNm, 0.04, accuracy: 1e-9)
        XCTAssertEqual(end.beltTightN, 4)
        XCTAssertEqual(end.beltSlackN, 0)
        XCTAssertEqual(end.bearingAForceN.y, -2)
        XCTAssertEqual(end.bearingBForceN.y, 6)
        XCTAssertEqual(end.bearingAForceN.z + end.bearingBForceN.z, -9.81, accuracy: 1e-9)
        XCTAssertEqual(try JSONDecoder().decode(MotorDrive.Rotor.self, from: JSONEncoder().encode(rotor)), rotor)
        rotor.inertiaKgM2 = 1e-8
        XCTAssertThrowsError(try rotor.solve(anchor: input, clock: clock, axis: .x))
    }
}
