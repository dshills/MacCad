import AppKit
import AVFoundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class MotorDriveTests: XCTestCase {
    func testTimedExchangeDwellsAndReversesAcrossCycleBoundary() throws {
        let tool = CADID()
        var rig = CompoundMotion(joints: [
            .init(name: "Withdraw", axis: .init(0,0,1), pivot: .zero, ratios: .init(1,0,0), linear: true, bodies: [],
                  track: [.init(phase: 0,value: 0), .init(phase: 60,value: -140), .init(phase: 300,value: -140), .init(phase: 360,value: 0)]),
            .init(name: "Swap", parent: 0, axis: .init(0,0,1), pivot: .init(100,0,0), ratios: .init(1,0,0), linear: false,
                  bodies: [tool], track: [.init(phase: 0,value: 0), .init(phase: 60,value: 0),
                  .init(phase: 300,value: 360), .init(phase: 360,value: 360)])])
        try rig.validate(members: [tool])
        func at(_ angle: Double) throws -> SIMD3<Double> { try XCTUnwrap(rig.pose(.init(angle,0,0))[tool]).translation }
        XCTAssertEqual(try at(15).z, -21.875, accuracy: 1e-8)
        XCTAssertEqual(try at(180).x, 200, accuracy: 1e-8)
        XCTAssertEqual(try at(-180).z, -140, accuracy: 1e-8)
        XCTAssertEqual(try at(360), .zero)
        rig.joints[0].track?[2].phase = 60
        XCTAssertThrowsError(try rig.validate(members: [tool]))
        rig.joints[0].track = [.init(phase: 0,value: 0), .init(phase: 360,value: 1)]
        XCTAssertThrowsError(try rig.validate(members: [tool]))
    }

    func testRotorAndThermalAndContactLimits() throws {
        func sample(_ kind: MechanicalCalculation, _ edits: [String:Double] = [:]) throws -> [String: Double] {
            let values = Dictionary(uniqueKeysWithValues: kind.fields.map { ($0.key,$0.sample) })
            return try kind.evaluate(values.merging(edits) { _,new in new }).values
        }
        let mid = try sample(.rotor, ["positionMM":120, "torqueNm":0])
        let beam = try sample(.shaft, ["spanMM":240, "diameterMM":30, "boreMM":0, "loadN":900])
        XCTAssertEqual(mid["leftN"],450); XCTAssertEqual(mid["rightN"],450)
        XCTAssertEqual(try XCTUnwrap(mid["loadDeflectionMM"]),try XCTUnwrap(beam["midspanMM"]),accuracy:1e-10)
        XCTAssertEqual(mid["vonMisesMPa"],mid["bendingMPa"])
        XCTAssertThrowsError(try sample(.rotor, ["positionMM":240]))
        XCTAssertEqual(try sample(.runningFit, ["shaftDeltaC":0,"boreMM":40])["interferencePercent"],50)
        XCTAssertEqual(try sample(.runningFit, ["shaftSigmaMM":0,"boreSigmaMM":0,"boreMM":40])["interferencePercent"],100)
        let narrow = try XCTUnwrap(sample(.toothContact)["peakContactMPa"])
        let wide = try XCTUnwrap(sample(.toothContact, ["faceWidthMM":20])["peakContactMPa"])
        XCTAssertEqual(narrow/wide,sqrt(2.0),accuracy:1e-10)
        XCTAssertThrowsError(try sample(.toothContact, ["pressureDegrees":90]))
    }

    @MainActor func testIndependentTracksShareMotorClockAndRetainTheirExtremaAfterReopen() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.changeGearTrain).value
        let ids = Array(doc.part.assembledBodies.prefix(4).map(\.id))
        guard ids.count == 4 else { return XCTFail("Missing gear fixtures") }
        let balance = MotorDrive.Track(keys: [.init(fraction: 0, value: 0), .init(fraction: 0.5, value: 60),
                                              .init(fraction: 1, value: 0)], cycles: 2)
        let slide = MotorDrive.Track(keys: [.init(fraction: 0, value: 0), .init(fraction: 0.25, value: -20),
                                            .init(fraction: 0.5, value: -20), .init(fraction: 1, value: 0)], curve: .linear)
        var drive = MotorDrive(rpm: 15, turns: 1, stages: [
            .init(body: ids[0], kind: .motor, axis: .z),
            .init(body: ids[1], kind: .rotateTrack, axis: .z, followers: [ids[3]], pivot: .zero, track: balance),
            .init(body: ids[2], kind: .slideTrack, axis: .x, track: slide)
        ])
        try doc.saveMotor(drive)
        let (restored, _) = try await saveAndReopenDocument(doc, named: "Timing.maccad")
        defer { restored.cancelOperations() }
        let motion = try XCTUnwrap(restored.part.package.manifest.motorDrive).resolve(in: restored.part)
        XCTAssertEqual(motion.duration, 4)
        let pose = motion.pose(at: 0.25)
        XCTAssertEqual(try XCTUnwrap(pose[ids[0]]).angle, .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(pose[ids[1]]).angle, .pi / 3, accuracy: 1e-9)
        XCTAssertEqual(pose[ids[1]], pose[ids[3]]); XCTAssertEqual(pose[ids[1]], motion.pose(at: 0.75)[ids[1]])
        XCTAssertEqual(motion.pose(at: 0.5)[ids[1]]?.angle, 0)
        XCTAssertEqual(motion.pose(at: 0.5)[ids[2]]?.translation.x, -20)
        XCTAssertEqual(motion.pose(at: 1)[ids[2]]?.translation.x, 0)
        XCTAssertEqual(motion.trackExtrema[ids[2]]?.first?.translation.x, -20)
        let arm = try XCTUnwrap(restored.part.assembledBodies.first { $0.id == ids[1] })
        let pin = try XCTUnwrap(restored.part.assembledBodies.first { $0.id == ids[3] })
        let slideBody = try XCTUnwrap(restored.part.assembledBodies.first { $0.id == ids[2] })
        XCTAssertEqual(motion.gapTravelBound(between: arm, and: pin, in: 0...1), 0)
        // A repeated rotation and a returning slide have nonzero travel despite identical endpoints.
        let complete = motion.gapTravelBound(between: arm, and: slideBody, in: 0...1)
        XCTAssertGreaterThan(complete, 40)
        let spaces = try await motion.occupancy(in: restored.part, selecting: [slideBody.id, pin.id], using: restored.geometry)
        let stroke = try XCTUnwrap(spaces.first { $0.id == slideBody.id })
        XCTAssertEqual(stroke.start.minimum, stroke.end.minimum)
        XCTAssertEqual(stroke.envelope.minimum.x, stroke.start.minimum.x - 20, accuracy: 1e-8)
        XCTAssertEqual(stroke.envelope.maximum, stroke.start.maximum)
        let swing = try XCTUnwrap(spaces.first { $0.id == pin.id })
        XCTAssertGreaterThan(swing.envelope.size.x, swing.start.size.x); XCTAssertEqual(swing.curvatureAllowance.z, 0)
        XCTAssertLessThan(motion.gapTravelBound(between: arm, and: slideBody, in: 0.25...0.5), complete / 2)
        drive.stages[1].track?.keys[2].value = 45
        XCTAssertThrowsError(try drive.validate())
        drive.stages[1].track = balance
        drive.stages[2].track?.keys[1].fraction = 0.5
        XCTAssertThrowsError(try drive.validate())
        drive.stages[2].track = slide
        drive.stages[2].driver = ids[0]
        XCTAssertThrowsError(try drive.validate())
    }

    @MainActor func testHandCrankUsesShaftPlaneAcrossAngleWrapAndStopsAtStudyLimits() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let body = try XCTUnwrap(doc.part.assembledBodies.first)
        let drive = MotorDrive(rpm: -24, turns: 1.5, stages: [.init(body: body.id, kind: .motor, axis: .z)])
        let motion = try drive.resolve(in: doc.part), crank = HandCrank(step: motion.steps[0], bodies: [body])
        let size = CGSize(width: 960, height: 720)
        let (window, viewport) = try hostViewport(doc, size: size)
        defer { window.close() }
        doc.beginMotor()
        doc.playbackDrive = motion
        doc.handCrank = crank
        for projection in [Camera.Projection.orthographic, .perspective] {
            var camera = doc.camera
            camera.projection = projection
            camera.angles = Camera.Orientation.isometric.angles
            camera = try XCTUnwrap(camera.framedForMotor([body], travel: motion.pose(at: 1), aspect: 4.0 / 3))
            let matrix = camera.matrix(aspect: 4.0 / 3, relativeTo: camera.center)
            doc.camera = camera
            func point(degrees: Double) throws -> CGPoint {
                viewport.localPoint(forScreen: try XCTUnwrap(camera.screenPoint(crank.point(degrees * .pi / 180), matrix: matrix, size: size)))
            }
            doc.positionMotor(motion, at: 0)
            try viewport.sendMouse(.leftMouseDown, at: try point(degrees: -170), in: window)
            try viewport.sendMouse(.leftMouseDragged, at: try point(degrees: 180), in: window)
            try viewport.sendMouse(.leftMouseUp, at: try point(degrees: 170), in: window)
            XCTAssertEqual(doc.camera, camera); XCTAssertEqual(doc.motorFraction, 20.0 / 540, accuracy: 1e-5)
            doc.turnMotor(motion, radians: -4 * .pi)
            XCTAssertEqual(doc.motorFraction, 1)
            doc.turnMotor(motion, radians: 4 * .pi)
            XCTAssertEqual(doc.motorFraction, 0)
        }
        doc.closeMotor()
        XCTAssertNil(doc.handCrank)
    }

    @MainActor func testCompoundShaftAndOrbitKeepCarrierTravelSeparateFromSpin() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.changeGearTrain).value
        let names = Dictionary(uniqueKeysWithValues: doc.part.package.manifest.bodies.map { ($0.name, $0.id) })
        let input = try XCTUnwrap(names["Input gear"]), pinion = try XCTUnwrap(names["Idler gear"])
        let arm = try XCTUnwrap(names["Output gear"]), moon = try XCTUnwrap(names["Output timing mark"])
        var drive = MotorDrive(rpm: 20, turns: 4, stages: [
            .init(body: input, kind: .motor, axis: .z, followers: [pinion]),
            .init(body: arm, kind: .gear, axis: .z, driver: pinion, pivot: .zero),
            .init(body: moon, kind: .orbit, axis: .z, driver: arm, pivot: SIMD3(10, 0, 3), spinTurns: 2)
        ])
        let motion = try drive.resolve(in: doc.part)
        XCTAssertEqual(motion.steps[1].ratio, -0.75, accuracy: 1e-10)
        let position = try XCTUnwrap(motion.pose(at: 1.0 / 12)[moon])
        assertXY(position.pivot + position.translation, 0, -10)
        XCTAssertEqual(position.angle, -.pi, accuracy: 1e-10)
        let path = try await motion.occupancy(in: doc.part, selecting: [moon], intervals: 47, using: doc.geometry)
        let space = try XCTUnwrap(path.first).envelope
        for f in [0.047, 0.165, 0.315, 0.612, 0.816] {
            let pose = try XCTUnwrap(motion.pose(at: f)[moon])
            let body = try XCTUnwrap(doc.part.assembledBodies.first { $0.id == moon })
            let placed = try await doc.geometry.interferencePose(body, motion: pose)
            for axis in 0..<3 {
                XCTAssertLessThanOrEqual(space.minimum[axis], placed.properties.minimum[axis] + 1e-8)
                XCTAssertGreaterThanOrEqual(space.maximum[axis], placed.properties.maximum[axis] - 1e-8)
            }
        }
        let moonBody = try XCTUnwrap(doc.part.assembledBodies.first { $0.id == moon })
        let camera = try XCTUnwrap(doc.camera.framedForMotor([moonBody], travel: motion.pose(at: 1), aspect: 1))
        let matrix = camera.matrix(aspect: 1, relativeTo: camera.center)
        for index in 0...48 {
            let pose = try XCTUnwrap(motion.pose(at: Double(index) / 48)[moon])
            let rotation = simd_quatd(angle: pose.angle, axis: pose.axis)
            let point = pose.pivot + pose.translation + rotation.act(moonBody.scene.properties.maximum - pose.pivot)
            let clip = matrix * SIMD4(SIMD3<Float>(point - camera.center), 1)
            XCTAssertLessThanOrEqual(max(abs(clip.x), abs(clip.y)) / clip.w, 0.901)
        }
        try doc.saveMotor(drive)
        let (reopened, _) = try await saveAndReopenDocument(doc, named: "Orbit.maccad")
        defer { reopened.cancelOperations() }
        let restored = try XCTUnwrap(reopened.part.package.manifest.motorDrive)
        XCTAssertEqual(try restored.resolve(in: reopened.part).pose(at: 1.0 / 12)[moon], position)
        let independent = motion.rigidGroups()
        XCTAssertNotEqual(independent[moon], independent[arm])
        drive.stages[2].spinTurns = 1
        let locked = try drive.resolve(in: doc.part).rigidGroups()
        XCTAssertEqual(try XCTUnwrap(locked[moon]), locked[arm]); XCTAssertNotEqual(locked[input], locked[arm])
        drive.stages[2].spinTurns = 0
        drive.rpm = -20
        let stationary = try XCTUnwrap(drive.resolve(in: doc.part).pose(at: 1.0 / 12)[moon])
        assertXY(stationary.pivot + stationary.translation, 0, 10)
        let still = try drive.resolve(in: doc.part)
        let fixed = try XCTUnwrap(doc.part.assembledBodies.first { still.pose(at: 0)[$0.id] == nil })
        XCTAssertEqual(still.gapTravelBound(between: moonBody, and: fixed, in: 0...1), 60 * .pi, accuracy: 1e-7)
        XCTAssertEqual(stationary.angle, 0)
        drive.stages[2].axis = .x
        XCTAssertThrowsError(try drive.resolve(in: doc.part))
        drive.stages[2].spinTurns = nil
        XCTAssertThrowsError(try drive.validate())
    }

    @MainActor func testMotorMovieFramesOffsetRotationsThroughoutTravel() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.parametricBox).value
        let body = try XCTUnwrap(document.part.assembledBodies.first), bounds = body.scene.properties
        let pivot = bounds.maximum + SIMD3(200, 0, 0)
        for (projection, rpm, turns) in [(Camera.Projection.orthographic, 30.0, 1.0), (.perspective, -30, 0.7)] {
            document.camera.projection = projection
            try document.saveMotor(.init(rpm: rpm, turns: turns, stages: [
                .init(body: body.id, kind: .motor, axis: .z, pivot: pivot)
            ]))
            let movie = try MotionMovie(document: document, mode: .motor, seconds: 1, fps: 12), camera = movie.camera
            let cutaway = try MotionMovie(document: document, mode: .cinematicCutaway, seconds: 1, fps: 12)
            let matrix = camera.matrix(aspect: 16.0 / 9, relativeTo: camera.center)
            var extent: Float = 0
            for index in 0...48 {
                let view = cutaway.cinematicPose(Double(index) / 48).0
                let rotating = view.matrix(aspect: 16.0 / 9, relativeTo: view.center)
                let motion = try XCTUnwrap(movie.drive?.pose(at: Double(index) / 48)[body.id])
                let rotation = simd_quatd(angle: motion.angle, axis: motion.axis)
                for point in [bounds.minimum, bounds.maximum] {
                    let position = pivot + rotation.act(point - pivot)
                    let clip = matrix * SIMD4(SIMD3<Float>(position - camera.center), 1)
                    extent = max(extent, max(abs(clip.x), abs(clip.y)) / clip.w)
                    let moving = rotating * SIMD4(SIMD3<Float>(position - view.center), 1)
                    extent = max(extent, max(abs(moving.x), abs(moving.y)) / moving.w)
                }
            }
            XCTAssertLessThanOrEqual(extent, 0.901, "\(projection)")
        }
    }

    @MainActor func testMotionShortcutsUseSavedStudyAndReturnToStudioWithoutEditing() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.changeGearTrain).value
        XCTAssertNotNil(CommandSearch.Command.playDrive.prerequisite(in: document))
        XCTAssertEqual(CommandSearch.Command.search("animate", in: document).defaultCommand, .motorDrive)
        XCTAssertEqual(CommandSearch.Command.search("video", in: document).defaultCommand, .exportAnimation)
        let body = try XCTUnwrap(document.part.assembledBodies.first?.id)
        try document.saveMotor(.init(rpm: 30, turns: 3, stages: [.init(body: body, kind: .motor, axis: .z)]))
        let before = document.part.package.manifest
        document.showBlueprint(true)
        document.playSavedDrive()
        XCTAssertNil(document.motorEditorID)
        document.showBlueprint(false)
        document.toggleStudio()
        let settings = try XCTUnwrap(document.effectiveStudioSettings)
        document.showCommandSearch()
        let play = try XCTUnwrap(CommandSearch.Command.search("play", in: document).defaultCommand)
        XCTAssertEqual(play, .playDrive)
        play.run(in: document)
        XCTAssertTrue(document.motorPlaying)
        let session = try XCTUnwrap(document.motorEditorID), playing = try XCTUnwrap(document.playbackDrive)
        document.pauseMotor()
        document.positionMotor(playing, at: 0.4)
        document.playbackRate = 0.5
        document.playbackLoops = true
        document.editPlayingDrive()
        XCTAssertNil(document.playbackDrive); XCTAssertEqual(document.motorEditorID, session)
        XCTAssertEqual(document.motorFraction, 0.4); XCTAssertEqual(document.motorPose, playing.pose(at: 0.4))
        XCTAssertEqual(document.playbackRate, 1); XCTAssertFalse(document.playbackLoops)
        XCTAssertNil(document.effectiveStudioSettings)
        document.showSection(true)
        document.showBlueprint(true)
        XCTAssertNil(document.viewportSection); XCTAssertNil(document.blueprintSplit)
        document.closeMotor()
        XCTAssertEqual(document.effectiveStudioSettings, settings)
        XCTAssertEqual(document.part.package.manifest, before); XCTAssertFalse(document.motorPlaying)
        XCTAssertTrue(document.motorPose.isEmpty)
        try await captureMotionIfRequested()
    }

    @MainActor func testTurningLoopOffFinishesTheCurrentCycle() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.changeGearTrain).value
        let body = try XCTUnwrap(document.part.assembledBodies.first?.id)
        try document.saveMotor(.init(rpm: 4, turns: 1, stages: [.init(body: body, kind: .motor, axis: .z)]))
        document.playSavedDrive()
        let drive = try XCTUnwrap(document.playbackDrive)
        document.pauseMotor()
        document.positionMotor(drive, at: 0.98)
        document.playbackLoops = true
        document.playMotor(drive)
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while document.motorFraction > 0.5, ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertLessThan(document.motorFraction, 0.5)
        document.playbackLoops = false
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(document.motorPlaying)
        XCTAssertLessThan(document.motorFraction, 1)
        document.closeMotor()
    }

    @MainActor func testPlayExplodedViewRequiresSavedLayoutAndReturnsToAssembledPose() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.changeGearTrain).value
        document.playSavedExplosion()
        XCTAssertNil(document.explodedEditorID)
        let body = try XCTUnwrap(document.part.assembledBodies.first?.id)
        let group = try ExplodedViewLayout.Group(name: "Wheel", bodyIDs: [body], direction: SIMD3(0, 0, 1), distance: 30)
        let layout = try ExplodedViewLayout(groups: [group])
        document.beginExplodedView()
        XCTAssertTrue(document.saveExplodedView(layout))
        document.closeExplodedEditor()
        let camera = document.camera, revision = document.part.package.manifest.revision
        let command = try XCTUnwrap(CommandSearch.Command.search("play", in: document).defaultCommand)
        XCTAssertEqual(command, .playExplosion)
        command.run(in: document)
        XCTAssertTrue(document.explosionPlaying); XCTAssertTrue(document.isShowingExplodedView)
        document.closeExplodedEditor()
        XCTAssertFalse(document.explosionPlaying); XCTAssertFalse(document.isShowingExplodedView)
        XCTAssertEqual(document.camera, camera); XCTAssertEqual(document.part.package.manifest.revision, revision)
    }

    @MainActor private func captureMotionIfRequested() async throws {
        guard let folder = ProcessInfo.processInfo.environment["MACCAD_MOTION_SCREENSHOT"] else { return }
        let (document, _) = try await openExampleDocument("209 Monarch Open Drive.maccad")
        let controller = makeDocumentWindow(document, attachWorkspace: true)
        let window = try XCTUnwrap(controller.window)
        window.ignoresMouseEvents = true; window.alphaValue = 0; window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1390, height: 740)); window.orderBack(nil)
        defer { window.orderOut(nil); controller.close(); document.cancelOperations() }
        let view = try XCTUnwrap(document.part.package.manifest.savedCameraViews.first { $0.name == "Power feed" })
        document.recallCameraView(view.id)
        if document.showsStudio { document.toggleStudio() }
        document.camera.zoom(-0.23, anchoredAt: .init(x: 500, y: 350), in: .init(width: 1000, height: 700))
        for name in ["workspace", "playback"] {
            if name == "playback" {
                document.playSavedDrive(); XCTAssertTrue(document.motorPlaying)
                try await Task.sleep(for: .milliseconds(900)); document.pauseMotor()
            }
            try await Task.sleep(for: .milliseconds(360))
            let viewport = try XCTUnwrap(document.solidViewport)
            viewport.update(increasedContrast: false, light: false)
            let model = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport)
            let png = try captureWindowWithViewport(window, viewport: viewport, model: model)
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("motion-" + name + ".png"))
        }
        document.closeMotor(); document.playSavedExplosion(); XCTAssertTrue(document.explosionPlaying); document.closeExplodedEditor()
    }

    @MainActor func testNativeGearsResolveAndCarryFollowersThroughSaveAndUndo() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.changeGearTrain).value
        let byName = Dictionary(uniqueKeysWithValues: doc.part.package.manifest.bodies.map { ($0.name, $0.id) })
        let input = try XCTUnwrap(byName["Input gear"]), idler = try XCTUnwrap(byName["Idler gear"])
        let output = try XCTUnwrap(byName["Output gear"]), marker = try XCTUnwrap(byName["Output timing mark"])
        let drive = MotorDrive(rpm: 15, turns: 1, stages: [
            .init(body: input, kind: .motor, axis: .z),
            .init(body: idler, kind: .gear, axis: .z, driver: input),
            .init(body: output, kind: .gear, axis: .z, driver: idler, followers: [marker])
        ])
        let motion = try drive.resolve(in: doc.part)
        XCTAssertEqual(motion.duration, 4)
        let poses = motion.pose(at: 0.25)
        XCTAssertEqual(try XCTUnwrap(poses[idler]).angle, -.pi / 3, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(poses[marker]).angle, .pi / 4, accuracy: 1e-7)
        XCTAssertEqual(poses[output], poses[marker])
        assertXY(try XCTUnwrap(poses[output]).pivot, 60, 0)
        try doc.saveMotor(drive)
        doc.undo()
        XCTAssertNil(doc.part.package.manifest.motorDrive)
        doc.redo()
        let (reopened, _) = try await saveAndReopenDocument(doc, named: "Motor.maccad")
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.package.manifest.motorDrive, drive)
        let rev = reopened.part.package.manifest.revision
        reopened.beginMotor()
        reopened.positionMotor(motion, at: 0.25)
        XCTAssertEqual(reopened.motorPose, poses)
        reopened.playMotor(motion)
        XCTAssertTrue(reopened.motorPlaying)
        reopened.cancelEditing()
        XCTAssertFalse(reopened.motorPlaying); XCTAssertTrue(reopened.motorPose.isEmpty)
        XCTAssertEqual(reopened.part.package.manifest.revision, rev)
    }

    @MainActor func testMotorCheckCannotCertifyStaleOrPartiallyRebuiltSolids() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(12, 8), thickness: 3)
        let drive = MotorDrive(rpm: 30, turns: 1, stages: [.init(body: stock.id, kind: .motor, axis: .z)])
        let original = try drive.resolve(in: history.current)
        var package = history.current.package
        let missingFace = "shape/" + String(repeating: "0", count: 64)
        let hole = try HoleParameters(frame: SketchFrame(.xy), center: Point2(6, 4), diameter: 2, depth: .throughAll)
        let cut = Feature(.hole(hole), inputs: [.target(stock.version), .face(stock.version, missingFace)])
        package.manifest.features.append(cut)
        let partial = try await history.prepareOpen(package)
        XCTAssertNotNil(partial.states[cut.id]?.message)
        let incomplete = try await drive.resolve(in: partial).check(at: 0, in: partial, using: geometry)
        XCTAssertFalse(incomplete.isComplete)

        package.manifest.features[package.manifest.features.count - 1].enabled = false
        let suppressed = try await history.prepareOpen(package)
        let stale = try await original.check(at: 0, in: suppressed, using: geometry)
        XCTAssertFalse(stale.isComplete)
        let invalid = try await original.sweep(in: suppressed, using: geometry)
        XCTAssertEqual(invalid.status, .unresolved); XCTAssertEqual(invalid.probes, 0)
        let fresh = try await drive.resolve(in: suppressed).check(at: 0, in: suppressed, using: geometry)
        XCTAssertTrue(fresh.isComplete)
    }

    @MainActor func testCompoundGearGeneration() async throws {
        var request: MacCadMCP.Object = ["reduction":12.0,"twoStage":true,"boreDiameterMM":20.0,
            "pinDiameterMM":6.0,"moduleMM":1.6,"faceWidthMM":8.0,"pressureAngleDegrees":25.0,
            "helixAngleDegrees":12.0,"motorRPM":90.0,"maxOutsideDiameterMM":120.0]
        for objective in ["compact","workshop","stock","mass"] {
            request["objective"] = objective
            let report = try await MacCadMCP.designPlanetary(.init(values:request))
            XCTAssertEqual(report["status"] as? String,"matched")
            let rows = try XCTUnwrap(report["candidates"] as? [MacCadMCP.Object])
            XCTAssertGreaterThan(rows.count,1)
            for row in rows {
                XCTAssertEqual(try XCTUnwrap(row["reduction"] as? Double),12,accuracy:1e-8)
                XCTAssertLessThanOrEqual(try XCTUnwrap(row["outsideDiameterMM"] as? Double),120)
            }
            for key in ["inputSteps","outputSteps"] {
                let steps = try XCTUnwrap(report[key] as? [MacCadMCP.Object])
                XCTAssertEqual(steps.last?["command"] as? String,"maccad_check_clearances")
                XCTAssertLessThanOrEqual(steps.count-1,MacCadModelingPlan.maximumModeledEdits)
            }
        }
        let ranked = try await MacCadMCP.designPlanetary(.init(values: request))
        let rows = try XCTUnwrap(ranked["candidates"] as? [MacCadMCP.Object])
        let masses = rows.compactMap { $0["blankMassGrams"] as? Double }
        XCTAssertEqual(masses, masses.sorted())
        let minimum = try XCTUnwrap(masses.first)
        XCTAssertGreaterThan(minimum, 0)
        for (key, bound) in [("maxMillTravelMM", 20.0), ("maxBlankMassGrams", minimum - 1)] {
            var bounded = request
            bounded[key] = bound
            let report = try await MacCadMCP.designPlanetary(.init(values: bounded))
            XCTAssertEqual(report["status"] as? String, "noLayout")
        }
        request["maxOutsideDiameterMM"] = 30.0
        let failed = try await MacCadMCP.designPlanetary(.init(values:request))
        XCTAssertEqual(failed["status"] as? String,"noLayout"); XCTAssertNil(failed["inputSteps"])
    }

    @MainActor func testPlanetaryCountsPhaseSpacingAndDriveValidation() throws {
        func search(_ count: Int, diameter: Double = 200) throws -> [PlanetarySearch.Layout] {
            try PlanetarySearch(.init(values: [
                "planetCount": count, "reduction": 4.0, "moduleMM": 2.0,
                "faceWidthMM": 8.0, "rimThicknessMM": 8.0, "maxOutsideDiameterMM": diameter
            ])).solve()
        }
        for n in 2...5 {
            let results = try search(n)
            XCTAssertEqual(results.first?.reduction, 4)
            for candidate in results {
                XCTAssertEqual(candidate.ring, candidate.sun + 2 * candidate.planet)
                XCTAssertEqual((candidate.ring + candidate.sun) % n, 0)
                XCTAssertGreaterThan(2 * candidate.orbit * sin(.pi / Double(n)), Double(candidate.planet + 2) * 2)
                for i in 0..<n {
                    let a = Double(i) * 360 / Double(n), phase = candidate.phase(at: a)
                    let sun = a * Double(candidate.sun), inner = (a + 180 - phase) * Double(candidate.planet)
                    let ring = a * Double(candidate.ring) - (candidate.planet.isMultiple(of: 2) ? 0 : 180)
                    let outer = (a - phase) * Double(candidate.planet)
                    XCTAssertEqual((sun + inner - 180).remainder(dividingBy: 360), 0, accuracy: 1e-8)
                    XCTAssertEqual((ring - outer - 180).remainder(dividingBy: 360), 0, accuracy: 1e-8)
                }
            }
        }
        XCTAssertTrue(try search(5, diameter: 136).isEmpty)
        XCTAssertEqual(try search(5, diameter: 141).first?.spin, -2)
        let sun = CADID(), arm = CADID(), ring = CADID()
        var drive = MotorDrive(rpm: -60, turns: 4, stages: [
            .init(body: sun, kind: .motor, axis: .z),
            .init(body: arm, kind: .carrier, axis: .z, driver: sun, fixedRing: ring),
            .init(body: CADID(), kind: .planet, axis: .z, driver: arm)
        ])
        try drive.validate()
        drive.stages[1].kind = .lockedCarrier
        try drive.validate()
        XCTAssertTrue(drive.stages[1].members.contains(ring))
        drive.stages[1].followers = [ring]
        XCTAssertThrowsError(try drive.validate())
        drive.stages[1].followers = nil
        drive.stages[1].kind = .carrier
        drive.stages[1].fixedRing = nil
        XCTAssertThrowsError(try drive.validate())
        drive.stages[1].fixedRing = sun
        XCTAssertThrowsError(try drive.validate())
        drive.stages[1].fixedRing = ring
        drive.stages[2].reverse = true
        XCTAssertThrowsError(try drive.validate())
    }

    @MainActor func testInterferencePlacementMatchesAFullMoveWithoutChangingTheAuthoredSolid() async throws {
        let (_, plate, _) = try await makeStockHistory(size: Point2(7, 12), origin: Point2(2, 8), thickness: 3)
        let service = geometry, source = plate.scene.properties
        for angle in [0.0, 0.5, -4.7] {
            let motion = MotorDrive.Motion(pivot: SIMD3(3, 4, -8), axis: SIMD3(1, 0, 0), angle: angle,
                                           translation: SIMD3(-7, 8, 1.5), carrierPivot: nil)
            let probe = try await service.interferencePose(plate, motion: motion)
            let moved = try await service.transform(plate.scene.solid, by: motion.transform)
            let reference = try await service.properties(of: moved)
            XCTAssertLessThan(simd_distance(reference.minimum, probe.properties.minimum), 1e-6)
            XCTAssertLessThan(simd_distance(reference.maximum, probe.properties.maximum), 1e-6)
            let volume = try await service.overlapVolume(between: probe.solid, and: moved)
            XCTAssertEqual(volume, source.volume, accuracy: 1e-6)
        }
        let original = try await service.properties(of: plate.scene.solid)
        XCTAssertEqual(original.minimum, source.minimum); XCTAssertEqual(original.maximum, source.maximum)
    }

    @MainActor func testMotionBatchesPreserveOrderAndInvalidateOnlyChangedGeometry() async throws {
        let (_, plate, _) = try await makeStockHistory(size: Point2(7, 12), origin: Point2(2, 8), thickness: 3)
        let service = geometry, source = plate.scene.solid
        func shift(_ x: Double) -> MotorDrive.Motion {
            .init(pivot: .zero, axis: SIMD3(0, 0, 1), angle: 0, translation: SIMD3(x, 0, 0), carrierPivot: nil)
        }
        var pairs = [(Solid, Solid)]()
        for i in 1...18 {
            let probe = try await service.interferencePose(plate, motion: shift(Double(i) / 2))
            pairs.append((source, probe.solid))
        }
        let volumes = try await service.overlapVolumes(pairs)
        for (i, result) in volumes.enumerated() {
            XCTAssertEqual(try result.get(), max(0, 7 - Double(i + 1) / 2) * 36, accuracy: 1e-6)
        }
        let moved = try await service.interferencePose(plate, motion: shift(6.75))
        let mixed = try await service.overlapVolumes([pairs[17], (source, moved.solid), pairs[0]])
        XCTAssertEqual(try mixed[0].get(), 0); XCTAssertEqual(try mixed[1].get(), 9, accuracy: 1e-6)
        XCTAssertEqual(try mixed[2].get(), 234, accuracy: 1e-6)
        do {
            _ = try await service.interferencePose(plate, motion: shift(100_000))
            XCTFail("Even a rigid location must stay inside the modeling envelope.")
        } catch let error as GeometryFailure {
            XCTAssertEqual(error.kind, .invalidShape)
        }

        // Two bodies can travel together, then one can reverse into the other.
        let (_, peer, _) = try await makeStockHistory(size: Point2(7, 12), origin: Point2(10, 8), thickness: 3)
        for (x, y, expected) in [(1.0, 1.0, 0.0), (3.0, 3.0, 0.0), (3.0, 1.0, 36.0)] {
            let a = try await service.interferencePose(plate, motion: shift(x))
            let b = try await service.interferencePose(peer, motion: shift(y))
            let result = try await service.overlapVolumes([(a.solid, b.solid)])
            XCTAssertEqual(try result[0].get(), expected, accuracy: 1e-6)
        }

        let angles = (0...32).map { Double($0) * .pi / 16 }
        for axis in [AssemblyAxis(origin: .zero, direction: SIMD3(0, 0, 1)),
                     AssemblyAxis(origin: SIMD3(2, 4, 3), direction: SIMD3(0, 0, 1)),
                     AssemblyAxis(origin: SIMD3(2, 4, 3), direction: SIMD3(1, 0, 0))] {
            let grid = try await service.rotatedBounds(of: source, around: axis, angles: angles)
            let repeated = try await service.rotatedBounds(of: source, around: axis, angles: angles)
            for index in [1, 6, 11, 16, 32] {
                let scalar = try await service.rotatedBounds(of: source, around: axis, angles: [angles[index]])
                XCTAssertEqual(grid[index].minimum, scalar[0].minimum)
                XCTAssertEqual(repeated[index].maximum, scalar[0].maximum)
            }
        }
    }

}

final class MotorDrivePartBTests: XCTestCase {
    @MainActor func testSamplerStillChecksRigidFollowersAgainstTheFrameAndRetainsFailedPairs() async throws {
        let (history, hub, _) = try await makeStockHistory(size: Point2(4, 4), origin: Point2(-2, -2), thickness: 2)
        let arm = try Feature.rectSketch(Point2(10, -2), Point2(15, 2))
        let stop = try Feature.rectSketch(Point2(-13, -1), Point2(-9, 1))
        let follower = Feature.extrude(arm.id, distance: 2), fixed = Feature.extrude(stop.id, distance: 2)
        try await append([arm, follower, stop, fixed], to: history)
        let id = try bodyFor(follower.id, in: history).id, obstacle = try bodyFor(fixed.id, in: history).id
        let drive = MotorDrive(rpm: 1, turns: 1, stages: [
            .init(body: hub.id, kind: .motor, axis: .z, followers: [id], pivot: .zero)
        ])
        let part = history.current
        var sampler = try drive.resolve(in: part).sampler(in: part)
        for fraction in [0.0, 0.25, 0.5, 1.0] {
            let report = try await sampler.check(at: fraction, using: geometry)
            XCTAssertTrue(report.isComplete)
            XCTAssertEqual(report.collidingBodyIDs, fraction == 0.5 ? [id, obstacle] : [])
            if fraction == 0.5 { XCTAssertEqual(try XCTUnwrap(report.overlaps.first).volume, 12, accuracy: 1e-6) }
        }

        // Sixty complete turns alias to the same clear pose at all 61 samples.
        // A continuous check must still find the very first pass of the arm.
        var fast = drive
        fast.turns = 60
        fast.rpm = 3000
        let motion = try fast.resolve(in: part)
        let limited = try await motion.sweep(in: part, budget: 2, using: geometry)
        XCTAssertEqual(limited.status, .unresolved); XCTAssertNotNil(limited.diagnostic)
        let sweep = try await motion.sweep(in: part, using: geometry)
        XCTAssertEqual(sweep.status, .blocked)
        let witness = try XCTUnwrap(sweep.witness)
        XCTAssertEqual(Set([witness.first, witness.second]), [id, obstacle])
        XCTAssertLessThan(witness.fraction, 0.5 / fast.turns)
        XCTAssertGreaterThan(witness.fraction, 0.25 / fast.turns)
        let bracket = try XCTUnwrap(sweep.interval)
        XCTAssertLessThanOrEqual(bracket.upperBound - bracket.lowerBound, 1e-6)
        fast.turns = 0.25
        let clear = try await fast.resolve(in: part).sweep(in: part, using: geometry)
        XCTAssertEqual(clear.status, .clear); XCTAssertNil(clear.interval)

        // The end poses are both clear. A sampled drive check must identify the
        // follower, the halfway pose and the actual volume inside the fixed stop.
        XCTAssertTrue(try history.saveMotorDrive(drive))
        let source = MacCadMCP.InspectionSource(part: history.current, details: [:], validate: {})
        let scan = try await MacCadMCP.driveReport(.init(values: [
            "bodyIDs": [id.description, obstacle.description], "samples": 5
        ]), source: source, geometry: geometry, includeSamples: false)
        let hit = try XCTUnwrap(scan["tightest"] as? MacCadMCP.Object)
        XCTAssertEqual(scan["failedSamples"] as? Int, 1); XCTAssertNil(scan["samples"])
        XCTAssertEqual(hit["status"] as? String, "overlap"); XCTAssertEqual(hit["inputDegrees"] as? Double, 180)
        XCTAssertEqual(try XCTUnwrap(hit["overlapMM3"] as? Double), 12, accuracy: 1e-6)

        let pair = [id.description, obstacle.description]
        func check(_ n: Int, until end: Double = 1) async throws -> MacCadMCP.Object {
            try await MacCadMCP.driveReport(.init(values: ["bodyIDs": pair, "samples": n,
                "adaptive": true, "endFraction": end]), source: source, geometry: geometry, includeSamples: true)
        }
        let incomplete = try await check(2)
        XCTAssertEqual(incomplete["samplesPassed"] as? Bool, true)
        XCTAssertEqual(incomplete["passed"] as? Bool, false)
        XCTAssertEqual(incomplete["driveStatus"] as? String, "unresolved")
        let verified = try await check(3, until: 0.125)
        XCTAssertEqual(verified["driveStatus"] as? String, "clear")
        XCTAssertEqual(verified["sampleCount"] as? Int, 2)
        let blocked = try await check(3)
        XCTAssertEqual(blocked["driveStatus"] as? String, "violation")
        XCTAssertEqual((blocked["inspection"] as? MacCadMCP.Object)?["motorFraction"] as? Double, 0.5)
        let requirement: MacCadMCP.Object = ["name": "Follower", "drive": [
            "bodyIDs": pair, "samples": 2, "adaptive": true] as MacCadMCP.Object]
        let checks = try DesignRequirements(.init(values: ["requirements": [requirement]]))
        let assessment = try await checks.evaluate(source, geometry: geometry, requirePass: false, detail: .summary)
        XCTAssertEqual(assessment.failed, ["Follower"])
        let inside = try Feature.rectSketch(Point2(-1, -1), Point2(1, 1))
        let boss = Feature.extrude(inside.id, distance: 1)
        try await append([inside, boss], to: history)
        let bossID = try bodyFor(boss.id, in: history).id
        let conflict = MotorDrive(rpm: 1, turns: 1, stages: [
            .init(body: hub.id, kind: .motor, axis: .z, followers: [bossID], pivot: .zero)
        ])
        let internalHit = try await conflict.resolve(in: history.current).sweep(in: history.current, using: geometry)
        XCTAssertEqual(internalHit.status, .blocked); XCTAssertEqual(internalHit.interval, 0...0)
        var repeated = try conflict.resolve(in: history.current).sampler(in: history.current)
        for fraction in [0.0, 0.32] {
            let report = try await repeated.check(at: fraction, using: geometry)
            XCTAssertEqual(report.collidingBodyIDs, [hub.id, bossID])
        }
    }

    @MainActor func testContinuousSweepFindsEarliestStopAcrossReturningTracks() async throws {
        let (history, hub, _) = try await makeStockHistory(size: Point2(2, 2), origin: Point2(-1, -1), thickness: 2)
        let runner = try Feature.rectSketch(Point2(0, 15), Point2(1, 16))
        let near = try Feature.rectSketch(Point2(11, 15), Point2(12, 16))
        let far = try Feature.rectSketch(Point2(25, 15), Point2(26, 16))
        let slider = Feature.extrude(runner.id, distance: 2), stop = Feature.extrude(near.id, distance: 2)
        try await append([runner, slider, far, Feature.extrude(far.id, distance: 2), near, stop], to: history)
        let id = try bodyFor(slider.id, in: history).id, obstacle = try bodyFor(stop.id, in: history).id
        let track = MotorDrive.Track(keys: [.init(fraction: 0, value: 0), .init(fraction: 0.5, value: 32),
                                            .init(fraction: 1, value: 0)], cycles: 8, curve: .linear)
        let drive = MotorDrive(rpm: 60, turns: 1, stages: [
            .init(body: hub.id, kind: .motor, axis: .z),
            .init(body: id, kind: .slideTrack, axis: .x, track: track)
        ])
        let motion = try drive.resolve(in: history.current)
        for gap in [0.0, 0.5] {
            let sweep = try await motion.sweep(in: history.current, minimum: gap, using: geometry)
            let hit = try XCTUnwrap(sweep.witness)
            XCTAssertEqual(Set([hit.first, hit.second]), [id, obstacle])
            let bracket = try XCTUnwrap(sweep.interval)
            XCTAssertTrue(bracket.contains((10 - gap) / 512))
            XCTAssertLessThanOrEqual(bracket.upperBound - bracket.lowerBound, 1e-6); XCTAssertNil(sweep.diagnostic)
        }
    }

    @MainActor func testPulleyDirectionsRackTravelAndIntermediateCollision() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 4)
        let outline = try Feature.rectSketch(Point2(20, 0), Point2(30, 10))
        let extrusion = Feature.extrude(outline.id, distance: 4)
        try await append([outline, extrusion], to: history)
        let slider = try bodyFor(extrusion.id, in: history)
        let input = MotorDrive.Stage(body: stock.id, kind: .motor, axis: .z, diameterMM: 20)
        let pulley = MotorDrive.Stage(body: slider.id, kind: .belt, axis: .z, driver: stock.id, diameterMM: 40)
        var drive = MotorDrive(rpm: 30, turns: 1, stages: [input,pulley])
        let part = history.current
        XCTAssertEqual(try drive.resolve(in: part).steps.last?.ratio, 0.5)
        drive.stages[1].kind = .crossedBelt
        XCTAssertEqual(try drive.resolve(in: part).steps.last?.ratio, -0.5)
        drive.stages[1] = .init(body: slider.id, kind: .rack, axis: .x, driver: stock.id)
        let rack = try drive.resolve(in: part)
        XCTAssertEqual(try XCTUnwrap(rack.pose(at: 0.5)[slider.id]).translation.x, 10 * .pi, accuracy: 1e-7)
        drive.stages[1] = .init(body: slider.id, kind: .feed, axis: .x, driver: stock.id, feedMM: 40, reverse: true)
        let feed = try drive.resolve(in: part)
        for fraction in [0.0, 0.5, 1.0] {
            let result = try await feed.check(at: fraction, in: part, using: geometry)
            XCTAssertTrue(result.isComplete); XCTAssertEqual(result.overlaps.isEmpty, fraction != 0.5)
        }
        drive.stages[0].followers = [slider.id]
        XCTAssertThrowsError(try drive.resolve(in: part))
        drive.stages[0].followers = nil
        drive.stages[1].driver = slider.id
        XCTAssertThrowsError(try drive.validate())
        drive.stages = [input]
        drive.rpm = 0
        XCTAssertThrowsError(try drive.validate())
    }

    @MainActor func testNativeTurntableMovieAndCancellationKeepDestinationSafe() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let originalCamera = doc.camera, sweep = try MotionMovie(document: doc, mode: .cutaway, seconds: 0.5, fps: 12)
        XCTAssertNil(sweep.sweepPlane(0)); XCTAssertNotNil(sweep.sweepPlane(0.5))
        XCTAssertNil(sweep.sweepPlane(1))
        let cut = try await sweep.image(at: 3)
        XCTAssertEqual(cut.width, 1920)
        let originalPresets = doc.viewportAppearancePresets, shell = try XCTUnwrap(doc.visibleGeometry.first?.id)
        let ghost = try MotionMovie(document: doc, mode: .cinematicCutaway, seconds: 0.5, fps: 12, ghostBodyIDs: [shell])
        XCTAssertNotNil(ghost.sweepPlane(0.5))
        _ = try await ghost.image(at: 3)
        XCTAssertEqual(doc.viewportAppearancePresets, originalPresets)
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .turntable, seconds: 1, fps: 24, ghostBodyIDs: [CADID()]))
        let orbit = try MotionMovie(document: doc, mode: .cinematic, seconds: 0.5, fps: 12)
        XCTAssertEqual(orbit.cinematicPose(0).0, orbit.cinematicPose(1).0)
        XCTAssertNotEqual(orbit.cinematicPose(0).0, orbit.cinematicPose(0.5).0)
        XCTAssertNotEqual(orbit.cinematicPose(0).1.focusOffsetMM, orbit.cinematicPose(0.5).1.focusOffsetMM)
        XCTAssertNotEqual(orbit.cinematicPose(0).1.lightRotation, orbit.cinematicPose(0.25).1.lightRotation)
        _ = try await orbit.image(at: 2)
        XCTAssertEqual(originalCamera,doc.camera)
        let movie = try MotionMovie(document: doc, mode: .turntable, seconds: 0.5, fps: 12)
        let url = try temporaryFolder().appendingPathComponent("Orbit.mp4"), original = doc.camera
        try await doc.writeMovie(movie, to: url, overwrite: false, ticket: .init())
        let asset = AVURLAsset(url: url), tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first), size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration)
        XCTAssertEqual(size, CGSize(width: 1920, height: 1080))
        XCTAssertEqual(duration.seconds, 0.5, accuracy: 0.001); XCTAssertEqual(doc.camera, original)
        let previous = try Data(contentsOf: url), ticket = ShopDrawingExportTicket()
        ticket.stop(.canceled)
        do {
            try await doc.writeMovie(movie, to: url, overwrite: true, ticket: ticket)
            XCTFail("Expected cancellation")
        } catch ShopDrawingExportTicket.Interruption.canceled {}
        XCTAssertEqual(try Data(contentsOf: url), previous); XCTAssertFalse(doc.isExporting)
    }
}

extension MotorDrivePartBTests {
    func testSuspensionClosesBothWheelLoopsAndMovesBoundSolids() throws {
        var study = SuspensionStudy()
        let h = study.points, ids = [CADID(),CADID(),CADID()]
        study.bindings = [.init(side:1,member:.tieRod,bodies:[ids[0]]),
                          .init(side:-1,member:.upright,bodies:[ids[1]]),
                          .init(side:-1,member:.rocker,bodies:[ids[2]])]
        let pose = try study.pose(positive:25,negative:-25,rack:20,speed:5)
        for sample in [pose.positive,pose.negative] {
            let side = Double(sample.side)
            XCTAssertEqual(sample.wheelCenter.z,h.wheelCenter.z+side*25,accuracy:1e-6)
            XCTAssertEqual(simd_distance(sample.lowerBall,sample.upperBall),simd_distance(h.lowerBall,h.upperBall),accuracy:1e-7)
            XCTAssertEqual(simd_distance(sample.pushrodFoot,sample.rockerInput),simd_distance(h.pushrodFoot,h.rockerInput),accuracy:1e-7)
            XCTAssertEqual(simd_distance(sample.rack,sample.steeringArm),simd_distance(h.rack,h.steeringArm),accuracy:1e-7)
            XCTAssertEqual(sample.rack.x,h.rack.x*side+20,accuracy:1e-9); XCTAssertGreaterThan(sample.dampingN,0)
        }
        let sign = SIMD3<Double>(-1,1,1)
        for (i,start,end) in [(0,h.steeringArm,pose.positive.steeringArm),
                              (1,h.wheelCenter*sign,pose.negative.wheelCenter),
                              (2,h.rockerInput*sign,pose.negative.rockerInput)] {
            let m = try XCTUnwrap(pose.motion[ids[i]])
            let moved = m.pivot + m.translation + simd_quatd(angle:m.angle,axis:m.axis).act(start-m.pivot)
            XCTAssertEqual(simd_distance(moved,end),0,accuracy:1e-6)
        }
        XCTAssertEqual(try JSONDecoder().decode(SuspensionStudy.self,from:JSONEncoder().encode(study)),study)
        study.bindings[0].bodies.append(ids[1])
        XCTAssertThrowsError(try study.validate())
    }

    func testSuspensionSearchRejectsBlockageAndReportsRankedBumpSteer() throws {
        var study = SuspensionStudy()
        let baseline = try study.pose()
        XCTAssertEqual(baseline.minimumGap,402.5,accuracy:1e-7)
        XCTAssertEqual(baseline.positive.toeDegrees,0,accuracy:1e-7)
        let sweep = try study.sweep()
        XCTAssertEqual(sweep.count,41); XCTAssertEqual(sweep.last?.positive.camberDegrees ?? 0,-0.52586,accuracy:1e-4)
        let candidate = try study.optimize()
        XCTAssertEqual(candidate.evaluated,49); XCTAssertEqual(candidate.best.count,5)
        XCTAssertLessThan(try XCTUnwrap(candidate.best.first).peakToeChangeDegrees,try XCTUnwrap(candidate.baseline).peakToeChangeDegrees)
        study.setup.obstacleCenter = [645,0,360]
        study.setup.obstacleRadius = 4
        XCTAssertEqual(try study.pose().minimumGap,-1.5,accuracy:1e-7)
        XCTAssertEqual(try study.optimize().clearanceRejected,49)
        study.setup.obstacleCenter = [-645,0,360]
        let mirrored = try study.pose()
        XCTAssertEqual(mirrored.positive.tireGapMM, -1.5, accuracy: 1e-7)
        XCTAssertEqual(mirrored.negative.tireGapMM, -1.5, accuracy: 1e-7)
        XCTAssertEqual(try study.optimize().clearanceRejected, 49)
        XCTAssertThrowsError(try study.optimize(divisions:4097)); XCTAssertThrowsError(try study.pose(positive:500))
        study.points.upperRear = study.points.upperFront
        XCTAssertThrowsError(try study.validate())
    }
}

extension MotorDrivePartBTests {
    @MainActor func testSuspensionPreviewPairAndSaveRoundTrip() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.changeGearTrain).value
        let ids = Array(doc.part.assembledBodies.prefix(2).map(\.id))
        XCTAssertEqual(ids.count,2)
        let mcp = MacCadMCP(application: Application())
        func call(_ action:String, _ fields:MacCadMCP.Object = [:]) async throws -> MacCadMCP.Object {
            var args = fields
            args["action"] = action
            args["revision"] = doc.part.package.manifest.revision
            return try await mcp.suspension(.init(values:args),in:doc)
        }
        let saved = SuspensionStudy.Binding(side:1,member:.rack,bodies:[ids[0]]), binding = try mcp.json([saved])
        _ = try await call("save",["bindings":binding,"preview":true])
        XCTAssertNil(doc.part.package.manifest.suspension)
        _ = try await call("save",["bindings":binding])
        XCTAssertEqual(doc.part.package.manifest.suspension?.bindings,[saved])
        let before = doc.part.package.manifest.revision, pair = ids.map(\.description)
        let result = try await call("sweep",["pair":pair,"count":3,"rack":1.5])
        let exact = try XCTUnwrap(result["pairClearance"] as? MacCadMCP.Object)
        let geometry = try XCTUnwrap(result["axleGeometry"] as? [MacCadMCP.Object])
        XCTAssertEqual(geometry.count, 3)
        let rows = try XCTUnwrap(exact["samples"] as? [MacCadMCP.Object])
        XCTAssertEqual(rows.count,3)
        let one = try await call("pose",["pair":pair,"rack":1.5])
        XCTAssertEqual(try XCTUnwrap(exact["minimumGapMM"] as? Double),try XCTUnwrap(one["pairGapMM"] as? Double),accuracy:1e-6)
        XCTAssertEqual(exact["continuous"] as? Bool,false)
        let scan = try await call("continuous",["pair":pair,"count":3,"rack":1.5,"clearanceMM":0])
        let proof = try XCTUnwrap(scan["continuous"] as? MacCadMCP.Object)
        XCTAssertEqual(proof["status"] as? String, (one["pairGapMM"] as? Double) == 0 ? "contact" : "clear")
        XCTAssertEqual(proof["bodyIDs"] as? [String], pair)
        let comparison: MacCadMCP.Object = [
            "candidates": [
                ["name": "Reduced toe", "points": ["rack": [196,117,310]]] as MacCadMCP.Object,
                ["name": "Collapsed arm", "points": ["upperRear": [240,-174,470]]] as MacCadMCP.Object
            ],
            "goals": [["metric": "toeChangeDegrees", "maximum": 0.1, "target": 0, "scale": 0.1] as MacCadMCP.Object]
        ]
        let report = try await call("compare", ["comparison": comparison])
        let ranked = try XCTUnwrap(report["ranked"] as? [MacCadMCP.Object])
        XCTAssertEqual(ranked.compactMap { $0["name"] as? String }, ["Reduced toe", "Baseline", "Collapsed arm"])
        XCTAssertEqual(try XCTUnwrap(ranked.first?["score"] as? Double), 0.68677, accuracy: 0.0001)
        for row in ranked.dropFirst() {
            XCTAssertNil(row["score"]); XCTAssertFalse(try XCTUnwrap(row["violations"] as? [String]).isEmpty)
        }
        _ = try await call("show",["rack":1.5,"trails":false])
        XCTAssertFalse(doc.suspensionShowsTrails); XCTAssertEqual(doc.viewportMotion[ids[0]]?.translation.x,1.5)
        _ = try await call("show",["rack":2.5])
        XCTAssertEqual(doc.viewportMotion[ids[0]]?.translation.x,2.5)
        _ = try await call("close")
        XCTAssertEqual(before,doc.part.package.manifest.revision); XCTAssertTrue(doc.suspensionPose.isEmpty)
        _ = try await call("save",["points":["rack":[196,117,310]]])
        XCTAssertEqual(try doc.part.package.manifest.suspension?.pose().motion[ids[0]]?.translation,[0,-15,-5])
        let (restored,_) = try await saveAndReopenDocument(doc,named:"Suspension.maccad")
        defer { restored.cancelOperations() }
        XCTAssertEqual(restored.part.package.manifest.suspension?.bindings,[saved])
        _ = try await call("save",["rebase":true])
        XCTAssertNil(doc.part.package.manifest.suspension?.authored)
        _ = try await call("clear")
        XCTAssertNil(doc.part.package.manifest.suspension)
    }
}

extension MotorDrivePartBTests {
    @MainActor func testSuspensionKeepsTheDraftAfterAFailedSaveAndRejectsAStaleGap() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.changeGearTrain).value
        let ids = Array(doc.part.assembledBodies.prefix(2).map(\.id))
        var draft = SuspensionStudy()
        draft.setup.springNPerMM += 1
        doc.openSuspension()
        let shown = SuspensionControls(positive:8,negative:-2,staged:true)
        doc.suspensionControls = shown
        do {
            try await doc.commitSuspension(draft,draft:draft,revision:doc.part.package.manifest.revision &+ 1)
            XCTFail("Expected a stale revision error.")
        } catch {}
        XCTAssertTrue(doc.suspensionOpen)
        XCTAssertEqual(doc.suspensionDraft,draft)
        XCTAssertEqual(doc.suspensionControls,shown)
        XCTAssertNil(doc.part.package.manifest.suspension)

        let pose = try shown.solve(draft)
        _ = try await doc.measureSuspension(ids,pose:pose,at:shown)
        doc.suspensionControls.positive = 12
        do {
            _ = try await doc.measureSuspension(ids,pose:pose,at:shown)
            XCTFail("Expected the moved pose to be rejected.")
        } catch {}
        doc.closeSuspension()
        XCTAssertNil(doc.suspensionDraft)
    }

    func testSuspensionCycleFollowsElapsedTimeFromTheCurrentTravel() {
        let phase = SuspensionControls.cyclePhase(from:0,travel:15,extent:25)
        XCTAssertEqual(25*sin(phase),15,accuracy:1e-9)
        XCTAssertEqual(SuspensionControls.cyclePhase(from:2,travel:25*sin(2),extent:25),2)
        XCTAssertEqual(25*sin(SuspensionControls.cyclePhase(from:0,travel:40,extent:25)),25,accuracy:1e-9)
        let half = SuspensionControls.cyclePhase(phase,after:0.033)
        XCTAssertEqual(SuspensionControls.cyclePhase(half,after:0.033),SuspensionControls.cyclePhase(phase,after:0.066),accuracy:1e-12)
    }
}

extension MotorDrivePartBTests {
    func testSuspensionWheelDragFollowsVerticalRailWithoutMovingOppositeCorner() throws {
        let size = CGSize(width:640,height:360)
        var camera = Camera()
        camera.projection = .perspective
        let transform = ViewportClip.preciseTransform(camera.matrix(aspect: Float(size.width / size.height),relativeTo: camera.center))
        func point(_ z:Double) throws -> CGPoint {
            try XCTUnwrap(ViewportClip.screenPoint(transform * SIMD4(0,0,z,1),size:size,clipDepth:true))
        }
        let input = SuspensionControls(positive:8,negative:-2,rack:4,playing:true)
        let drag = try XCTUnwrap(SuspensionWheelDrag(controls:input,side:-1,origin:.zero,cursor:try point(0),camera:camera,size:size))
        let end = drag.update(at:try point(10))
        XCTAssertEqual(end.negative,8,accuracy:1e-6); XCTAssertEqual(end.positive,8)
        XCTAssertEqual(end.rack,4); XCTAssertFalse(end.playing)
    }
}

extension MotorDrivePartBTests {
    func testSuspensionPicksThePosedSolidForTheNextDrag() async throws {
        let shape = try await boxPlate(from:Point2(9,-1),to:Point2(11,1),start:-1,thickness:2)
        let size = CGSize(width:600,height:400), camera = Camera()
        let moved = MotorDrive.Motion(pivot:.zero,axis:[0,0,1],angle:.pi/2,translation:[0,-10,0],carrierPivot:nil)
        guard case .solid(let hit)? = ViewportPick.findSelection(point:[300,200],size:size,camera:camera,
                          bodies:[shape],kind:.face,radius:0,motions:[shape.id:moved]) else {
            return XCTFail("A second drag must pick the moved wheel")
        }
        XCTAssertLessThan(simd_length(try XCTUnwrap(hit.location)),2)
        XCTAssertNil(ViewportPick.findSelection(point:[300,200],size:size,camera:camera,bodies:[shape],kind:.face,radius:0))
    }
}

extension MotorDrivePartBTests {
    func testBatchedSweepMatchesIndependentCornerSolutionsAtSteeringAndCenter() throws {
        var study = SuspensionStudy()
        study.setup.obstacleCenter = [610, 180, 350]
        study.setup.obstacleRadius = 14
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for rack in [-9.0, 0, 12] {
            for sample in try study.sweep(travel: 22, rack: rack, count: 6, speed: 14) {
                let travel = sample.positive.travelMM
                let reference = try study.pose(positive: travel, negative: travel, rack: rack, speed: 14)
                XCTAssertEqual(try encoder.encode(sample.positive), try encoder.encode(reference.positive))
                XCTAssertEqual(try encoder.encode(sample.negative), try encoder.encode(reference.negative))
            }
        }
        let search = try study.optimize(count: 6, divisions: 3), baseline = try XCTUnwrap(search.baseline)
        let samples = try study.sweep(travel: 25, count: 6)
        XCTAssertEqual(baseline.peakToeChangeDegrees, samples.map { abs($0.positive.toeDegrees) }.max() ?? 0, accuracy: 1e-8)
    }
}

extension MotorDrivePartBTests {
    func testSuspensionProjectedGeometryAndWheelRates() throws {
        var study = SuspensionStudy()
        let straight = try study.pose()
        let c = straight.positive
        // Intersect the two front-view arm lines and continue from the contact
        // patch at (800, 0) to determine height on the car's centerline.
        let lower = -10.0 / 465, upper = 35.0 / 410, x = (470 - upper * 240 - 220 + lower * 215) / (lower - upper)
        let z = 220 + lower * (x - 215)
        XCTAssertEqual(try XCTUnwrap(straight.geometry.rollHeightMM), 800*z/(800-x), accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(straight.geometry.rollCenter).x, 0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(straight.geometry.positiveAntiDivePercent), 0, accuracy: 1e-7)
        let a = try study.pose(positive:0.01).positive, b = try study.pose(positive:-0.01).positive
        XCTAssertEqual(c.camberGainDegreesPerMM, (a.camberDegrees-b.camberDegrees)/0.02, accuracy: 1e-6)
        XCTAssertEqual(c.wheelRateNPerMM, c.motionRatio*(a.springN-b.springN)/0.02, accuracy: 0.001)
        study.setup.preloadN = 0
        XCTAssertEqual(try study.pose(positive:-1).positive.wheelRateNPerMM, 0)
        study.points.lowerRear.z += 12
        study.points.upperRear.z += 9.2
        let tilt = try study.pose()
        XCTAssertEqual(try XCTUnwrap(tilt.geometry.negativeAntiDivePercent), 14.5, accuracy: 1e-6)
        study.setup.cgHeightMM = 640
        XCTAssertEqual(try XCTUnwrap(study.pose().geometry.positiveAntiDivePercent), 7.25, accuracy: 1e-6)
        study.setup.cgHeightMM = 0
        XCTAssertThrowsError(try study.pose())
    }
}

extension MotorDrivePartBTests {
    func testContinuousSuspensionFindsOverlapBetweenThreeClearKeys() async throws {
        let service = geometry
        let wheel = try await boxPlate(from:Point2(799,-1),to:Point2(801,1),start:359,thickness:2,geometry:service)
        let stop = try await boxPlate(from:Point2(799,-1),to:Point2(801,1),start:371,thickness:2,geometry:service)
        var study = SuspensionStudy()
        study.bindings = [.init(side:1,member:.upright,bodies:[wheel.id])]
        for z in [-25.0,0,25] {
            let pose = try study.pose(positive:z,negative:z)
            let gap = try await service.clearance(between:wheel,and:stop,in:pose.motion)
            XCTAssertGreaterThan(gap.distance, 9)
        }
        let report = try await study.continuousClearance(between:wheel,and:stop,using:service,count:3)
        XCTAssertEqual(report.status,.contact)
        let hit = try XCTUnwrap(report.hit)
        XCTAssertGreaterThan(hit.overlapMM3,0); XCTAssertEqual(hit.positiveMM,10,accuracy:0.02)
        XCTAssertLessThan(try XCTUnwrap(report.clearThroughMM),hit.travelMM)
        let limited = try await study.continuousClearance(between:wheel,and:stop,using:service,count:3,budget:3)
        XCTAssertEqual(limited.status,.unresolved); XCTAssertEqual(limited.probes,3)
        let far = try await boxPlate(from:Point2(835,-1),to:Point2(837,1),start:371,thickness:2,geometry:service)
        let clear = try await study.continuousClearance(between:wheel,and:far,using:service,count:3,clearanceMM:2)
        XCTAssertEqual(clear.status,.clear); XCTAssertEqual(clear.clearThroughMM,25)
    }
}
