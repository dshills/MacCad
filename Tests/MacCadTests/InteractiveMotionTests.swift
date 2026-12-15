import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class InteractiveMotionTests: XCTestCase {
    func testFollowerProfileAndPreloadedStopEquilibrium() throws {
        let limits = -10.0...20
        let cam = try AssemblyJoint.Cam(riseDegrees: 60, highDwellDegrees: 60, returnDegrees: 180)
        for (angle, position) in [(0.0, -10.0), (30, 5), (60, 20), (100, 20), (210, 5), (310, -10), (-150, 5), (390, 5)] {
            XCTAssertEqual(cam.position(atDegrees: angle, limits: limits), position, accuracy: 1e-10)
        }
        XCTAssertEqual(cam.riseAngle(at: 5, limits: limits), 30, accuracy: 1e-10)
        let spring = try AssemblyJoint.Spring(rateNPerMM: 2, neutralMM: -15)
        for (load, position, reaction) in [(0.0, -10.0, 10.0), (12, -9, 0), (80, 20, -10)] {
            let state = try spring.equilibrium(loadN: load, limits: limits)
            XCTAssertEqual(state.position, position)
            XCTAssertEqual(state.reactionN, reaction)
            XCTAssertEqual(spring.force(at: position) + load + state.reactionN, 0)
        }
        XCTAssertThrowsError(try spring.equilibrium(loadN: .nan, limits: limits))
        XCTAssertThrowsError(try AssemblyJoint.Spring(rateNPerMM: 0, neutralMM: 1))
        XCTAssertThrowsError(try AssemblyJoint.Cam(riseDegrees: 0, highDwellDegrees: 0, returnDegrees: 100))
        XCTAssertThrowsError(try AssemblyJoint.Cam(riseDegrees: 180, highDwellDegrees: 1, returnDegrees: 180))
    }

    @MainActor func testMirzamCamCycleUsesPrimarySlideAndMCPBalancesTheLoadedGrip() async throws {
        let doc = try await example("224 Mirzam Slotted Crank")
        defer { doc.cancelOperations() }
        let baseline = doc.part.package.manifest
        let joint = try XCTUnwrap(baseline.assemblyJoints.first { $0.kind == .cylindrical })
        let steps: [MacCadMCP.Object] = [
            ["command": "maccad_edit_joint", "arguments": [
                "jointID": joint.id.description, "camDegrees": 60,
                "cam": ["riseDegrees": 120, "highDwellDegrees": 60, "returnDegrees": 120],
                "spring": ["rateNPerMM": 5, "neutralMM": 1.2]
            ]],
            ["command": "maccad_edit_joint", "arguments": ["jointID": joint.id.description, "loadN": 30]]
        ]
        let plan = try MacCadModelingPlan(label: "Spring follower", objects: steps)
        try MacCadMCP(application: Application()).beginPlan(plan, in: doc, revision: baseline.revision)
        try await waitUntil(iterations: 1500) { doc.modelingPlan?.phase != .preparing }
        let ready = try XCTUnwrap(doc.modelingPlan)
        guard ready.phase == .ready else { return XCTFail(ready.issue ?? "Follower preview failed") }
        XCTAssertEqual(try XCTUnwrap(ready.results.first?["position"] as? Double), 3.6, accuracy: 1e-8)
        XCTAssertEqual(ready.results.last?["stopReactionN"] as? Double, -6)
        XCTAssertEqual(doc.part.package.manifest, baseline)
        try doc.applyModelingPlan(id: ready.id)
        let saved = try XCTUnwrap(doc.assemblyMotionJoints.first { $0.id == joint.id })
        XCTAssertEqual(saved.axes, joint.axes)
        XCTAssertEqual(saved.position, 6)
        XCTAssertEqual(saved.spring?.force(at: 6), -24)
        XCTAssertEqual(try XCTUnwrap(saved.spring?.energyJ(at: 6)), 0.0576, accuracy: 1e-10)
        XCTAssertEqual(try JSONDecoder().decode(AssemblyJoint.self, from: JSONEncoder().encode(saved)), saved)
        XCTAssertNil(try InteractiveMotion(id: joint.id, in: doc.part, coordinate: .spin).cam)
        let motion = try InteractiveMotion(id: joint.id, in: doc.part)
        var playback = JointPlayback(motion, bodies: doc.part.assembledBodies)
        playback.advance(seconds: 1)
        XCTAssertEqual(playback.position, 6)
        playback.advance(seconds: 3)
        XCTAssertEqual(playback.position, 3.6, accuracy: 1e-8)
        playback.advance(seconds: 2)
        XCTAssertEqual(playback.position, 1.2)
        XCTAssertEqual(try motion.configuration(at: playback.position).joints.first { $0.id == joint.id }?.cam, saved.cam)
        playback.stopAtContact = true
        XCTAssertEqual(playback.nextPosition(seconds: 15), 1.2)
        XCTAssertEqual(playback.nextPosition(seconds: 15), 6)
        doc.undo()
        XCTAssertEqual(doc.assemblyMotionJoints, baseline.assemblyJoints)
        _ = await doc.discardRecovery()
    }

    @MainActor func testSarosEnvelopeContainsIntermediateOrientationsInEitherDirection() async throws {
        let doc = try await example("215 Saros Crank")
        defer { doc.cancelOperations() }
        let part = doc.part
        let joint = try XCTUnwrap(doc.assemblyMotionJoints.first { $0.kind == .hinge })
        let motion = try InteractiveMotion(id: joint.id, in: part)
        let grip = try XCTUnwrap(part.package.manifest.bodies.first { $0.name == "Knurled handle" })
        let positions = [-Double.pi, Double.pi]
        let forward = try await motion.occupancy(in: part, from: positions[0], to: positions[1], selecting: [grip.id],
                                                 intervals: 7, using: doc.geometry)
        let reverse = try await motion.occupancy(in: part, from: positions[1], to: positions[0], selecting: [grip.id],
                                                 intervals: 14, using: doc.geometry)
        let coarse = try XCTUnwrap(forward.first), fine = try XCTUnwrap(reverse.first)
        XCTAssertGreaterThan(coarse.sampled.size.x, coarse.start.including(coarse.end).size.x + 1)
        XCTAssertEqual(coarse.curvatureAllowance.z, 0, accuracy: 1e-8)
        XCTAssertEqual(coarse.curvatureAllowance.x, fine.curvatureAllowance.x * 4, accuracy: 1e-8)
        func fit(_ x: Double) throws -> MotionFit {
            let args = MacCadMCP.Arguments(values: ["inside": ["minimumMM": [-100.0, -100, -100], "maximumMM": [x, 200, 200]]])
            return try MotionFit(inside: XCTUnwrap(MotionSpace(args)), rows: forward, margin: 3)
        }
        let snug = try fit(coarse.envelope.maximum.x + 3)
        XCTAssertEqual(snug.status, "contained")
        XCTAssertEqual(snug.slack, 0)
        let uncertain = try fit(coarse.sampled.maximum.x + 3)
        XCTAssertEqual(uncertain.status, "unresolved")
        XCTAssertEqual(uncertain.slack, -coarse.curvatureAllowance.x, accuracy: 1e-9)
        let miss = try fit(coarse.sampled.maximum.x + 2)
        XCTAssertEqual(miss.status, "outside")
        XCTAssertEqual(miss.face, "+X")
        XCTAssertEqual(miss.sampledSlack, -1, accuracy: 1e-9)
        for value in [0.0, 0.51, -2.12] {
            let solved = try await PartEvaluator(geometry: doc.geometry).positioning(motion.configuration(at: value), in: part)
            let body = try XCTUnwrap(solved.assembledBodies.first { $0.id == grip.id })
            for bound in [coarse.envelope, fine.envelope] {
                for i in 0..<3 {
                    XCTAssertLessThanOrEqual(bound.minimum[i], body.scene.properties.minimum[i] + 1e-7)
                    XCTAssertGreaterThanOrEqual(bound.maximum[i], body.scene.properties.maximum[i] - 1e-7)
                }
            }
        }
        XCTAssertEqual(doc.part.evaluationID, part.evaluationID)
    }

    @MainActor func testSarosContactStopsBeforeThePinAndGuardsCycleAndApply() async throws {
        let doc = try await example("220 Saros Contact Stop")
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest
        doc.beginMovingJoint()
        doc.setJointContact(true)
        doc.scrubJoint(to: .pi, finish: true)
        // A coalesced gesture must never show the pose on the far side of the pin.
        doc.scrubJoint(to: .pi / 2, finish: true)
        XCTAssertEqual(doc.jointPlayback?.position, 0)
        try await waitUntil(iterations: 6000) { !doc.isWorking }
        let state = try XCTUnwrap(doc.jointPlayback)
        let limit = try XCTUnwrap(state.contact, doc.error ?? "Missing stop")
        XCTAssertEqual(limit.status, .observedOverlap)
        let names = before.bodies.filter { limit.pair.contains($0.id) }.map(\.name)
        XCTAssertEqual(Set(names), ["Knurled handle", "Trip pin"])
        XCTAssertEqual(state.position * 180 / .pi, 46.596, accuracy: 0.05)
        XCTAssertLessThan(try XCTUnwrap(limit.gapMM), 0.035)
        doc.toggleJointCycle()
        try await waitUntil(iterations: 2000) { doc.jointPlayback?.playing == false && !doc.isWorking }
        XCTAssertEqual(doc.jointPlayback?.position, state.position)
        XCTAssertTrue(doc.canApplyJointPosition, doc.error ?? "")
        doc.applyAssemblyMotion()
        XCTAssertEqual(doc.assemblyMotionJoints.first?.position, state.position)
        doc.undo()
        XCTAssertEqual(doc.assemblyMotionJoints, before.assemblyJoints)
    }

    @MainActor private func example(_ name: String) async throws -> SceneDocument {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = try temporaryFolder().appendingPathComponent(name + ".maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/" + name + ".maccad"), to: url)
        return try await openDocument(at: url)
    }

    @MainActor func testDriveCavityUsesStationaryCaseAndRejectsAnOccupiedInterior() async throws {
        let doc = try await example("240 Mintaka Travel Case")
        defer { doc.cancelOperations() }
        let part = doc.part
        let id = try XCTUnwrap(part.package.manifest.bodies.first { $0.name == "Motion enclosure" }?.id)
        let body = try XCTUnwrap(part.assembledBodies.first { $0.id == id })
        let space = try await MotionSpace(enclosure: body, geometry: doc.geometry)
        XCTAssertEqual(space.enclosure, id)
        XCTAssertEqual(space.low.y, -45, accuracy: 1e-6)
        XCTAssertEqual(space.low.z, -13, accuracy: 1e-6)
        XCTAssertEqual(space.high.z, 20, accuracy: 1e-6)
        let request = MacCadMCP.Arguments(values: ["inside": ["enclosureBodyID": id.description]])
        do {
            _ = try await MotionSpace.resolve(request, in: part, moving: [id], geometry: doc.geometry)
            XCTFail("A moving case cannot define stationary space.")
        } catch is MCPFailure {}
        let block = try await doc.geometry.box(width: 4, depth: 4, height: 10)
        let rib = try await doc.geometry.transform(block, by: .init(translation: SIMD3(0, 0, -15)))
        let joined = try await doc.geometry.cut(body.scene.solid, with: [rib], joining: true)
        let scene = try await doc.geometry.scene(for: joined)
        let occupied = EvaluatedBody(version: body.version, scene: scene, rgba: body.rgba)
        do {
            _ = try await MotionSpace(enclosure: occupied, geometry: doc.geometry)
            XCTFail("An internal rib must not disappear into the cavity bounds.")
        } catch is MCPFailure {}
    }

    @MainActor func testMirzamShoeSpinClearsTheEntireInterval() async throws {
        let doc = try await example("224 Mirzam Slotted Crank")
        defer { doc.cancelOperations() }
        let joint = try XCTUnwrap(doc.assemblyMotionJoints.first { $0.kind == .pinSlot })
        let spin = try InteractiveMotion(id: joint.id, in: doc.part, coordinate: .spin)
        let proposal = try spin.configuration(at: -.pi / 4)
        let travel = try await doc.assemblyTravelSamples(joint.id, configuration: proposal, adaptive: true, coordinate: .spin)
        XCTAssertEqual(AssemblyInterference.travelCoverage(travel), .clear)
    }

    @MainActor func testMirzamAxisSwitchDiscardsPreviewAndOnlyCommitsSpin() async throws {
        let doc = try await example("224 Mirzam Slotted Crank")
        defer { doc.cancelOperations() }
        let original = doc.assemblyMotionJoints
        let joint = try XCTUnwrap(original.first { $0.kind == .cylindrical })
        doc.beginMovingJoint()
        doc.selectMovingJoint(joint.id)
        doc.scrubJoint(to: 6, finish: true)
        doc.selectMovingJoint(joint.id, coordinate: .spin)
        await doc.waitUntilIdle()
        let grip = try XCTUnwrap(doc.jointPlayback)
        XCTAssertEqual(grip.position, joint.axes?["spin"]?.position)
        XCTAssertNotNil(grip.crank)
        XCTAssertTrue(grip.pose.isEmpty)
        doc.scrubJoint(to: .pi / 2, finish: true)
        await doc.waitUntilIdle()
        XCTAssertTrue(doc.canApplyJointPosition, doc.error ?? "")
        doc.applyAssemblyMotion()
        let updated = try XCTUnwrap(doc.assemblyMotionJoints.first { $0.id == joint.id })
        XCTAssertEqual(updated.position, joint.position)
        XCTAssertEqual(updated.axes?["spin"]?.position, .pi / 2)
        doc.undo()
        XCTAssertEqual(doc.assemblyMotionJoints, original)
    }

    @MainActor func testLinearRailFollowsTheInclinedAxisAndClampsAtTheStops() async throws {
        let doc = try await example("128 Acrux Incline Gauge")
        defer { doc.cancelOperations() }
        doc.beginMovingJoint()
        let state = try XCTUnwrap(doc.jointPlayback, doc.error ?? "")
        var camera = doc.camera
        camera.projection = .perspective
        let size = CGSize(width: 1040, height: 760)
        let guide = try XCTUnwrap(state.rail(camera, size))
        let start = guide.start
        let world = try XCTUnwrap(state.slideOrigin)
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        var drag = try XCTUnwrap(JointPointerDrag(state: state, cursor: start, camera: camera, size: size, picked: { nil }))
        let axis = state.motion.axis.direction
        let target = try XCTUnwrap(camera.screenPoint(world + axis * 15, matrix: matrix, size: size))
        let moved = drag.update(at: target)
        XCTAssertEqual(moved, 39, accuracy: 0.0001)
        doc.scrubJoint(to: moved)
        XCTAssertLessThan(simd_distance(try XCTUnwrap(doc.viewportMotion[state.motion.primary]).translation, axis * 15), 0.0001)
        doc.scrubJoint(to: 500, finish: true)
        await doc.waitUntilIdle()
        XCTAssertEqual(doc.jointPlayback?.position, 74)
        XCTAssertTrue(doc.canApplyJointPosition, doc.error ?? "")
        doc.cancelEditing()
        XCTAssertEqual(doc.assemblyMotionJoints.first?.position, 24)
    }

    @MainActor private func captureIfRequested() async throws {
        guard let folder = ProcessInfo.processInfo.environment["MACCAD_JOINT_SHOT"] else { return }
        let follower = ProcessInfo.processInfo.environment["MACCAD_MIRZAM_SHOT"] == "cam"
        let mirzam = follower || ProcessInfo.processInfo.environment["MACCAD_MIRZAM_SHOT"] == "1"
        let document = try await example(mirzam ? "224 Mirzam Slotted Crank" : "215 Saros Crank")
        if follower {
            let joint = try XCTUnwrap(document.assemblyMotionJoints.first { $0.kind == .cylindrical })
            let steps: [MacCadMCP.Object] = [
                ["command": "maccad_edit_joint", "arguments": [
                    "jointID": joint.id.description,
                    "cam": ["riseDegrees": 120, "highDwellDegrees": 60, "returnDegrees": 120],
                    "spring": ["rateNPerMM": 5, "neutralMM": 1.2]
                ]]
            ]
            let plan = try MacCadModelingPlan(label: "Grip lift", objects: steps)
            try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: document.part.package.manifest.revision)
            try await waitUntil(iterations: 1500) { document.modelingPlan?.phase != .preparing }
            try document.applyModelingPlan(id: XCTUnwrap(document.modelingPlan?.id))
            await document.waitUntilIdle()
        }
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in }, save: { nil }, attachWorkspace: true)
        let window = try XCTUnwrap(controller.window)
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1440, height: 865))
        window.orderBack(nil)
        defer { window.orderOut(nil); controller.close(); document.cancelOperations() }
        let host = try XCTUnwrap(window.contentView)
        let view = try XCTUnwrap(document.part.package.manifest.savedCameraViews.first { $0.name == (mirzam ? "Mirzam • Crank throw" : "Swing plane") })
        document.recallCameraView(view.id)
        if document.showsStudio { document.toggleStudio() }
        document.beginMovingJoint()
        XCTAssertNotNil(document.jointPlayback)
        if mirzam {
            let joint = try XCTUnwrap(document.assemblyMotionJoints.first { $0.kind == .cylindrical })
            document.selectMovingJoint(joint.id, coordinate: follower ? nil : .spin)
        }
        func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(80))
            host.layoutSubtreeIfNeeded()
            let viewport = try XCTUnwrap(document.solidViewport)
            viewport.update(increasedContrast: false, light: false)
            let model = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport)
            let slot = try XCTUnwrap(viewport.superview)
            let frame = NSImageView(frame: viewport.frame)
            frame.imageScaling = .scaleAxesIndependently
            frame.image = NSImage(cgImage: model, size: viewport.bounds.size)
            slot.addSubview(frame, positioned: .above, relativeTo: viewport)
            defer { frame.removeFromSuperview() }
            host.displayIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("motion-" + name + ".png"))
        }
        await document.waitUntilIdle()
        try await Task.sleep(for: .milliseconds(280))
        let record = ProcessInfo.processInfo.environment["MACCAD_JOINT_SEQUENCE"] == "1"
        if record {
            try await capture("start")
            for step in 0...30 {
                document.scrubJoint(to: Double(step) * .pi / 60)
                try await capture(String(format: "%02d", step))
            }
        }
        document.scrubJoint(to: follower ? 6 : .pi / 2, finish: true)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyJointPosition, document.error ?? "")
        try await capture(follower ? "follower" : mirzam ? "mirzam" : "quarter")
        document.cancelAssemblyMotion()
    }

    @MainActor func testCrankDragRotatesFollowersAndCommitsOnlyOnApply() async throws {
        try await captureIfRequested()
        let doc = try await example("215 Saros Crank")
        defer { doc.cancelOperations() }
        let original = doc.part.package.manifest
        let size = CGSize(width: 960, height: 720)
        let viewport = try DrawableViewport(document: doc)
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        defer { window.close() }
        doc.beginMovingJoint()
        let state = try XCTUnwrap(doc.jointPlayback, doc.error ?? "")
        XCTAssertEqual(state.motion.members.count, 5)
        let crank = try XCTUnwrap(state.ring())
        var camera = doc.camera
        camera.angles = Camera.Orientation.top.angles
        camera.projection = .perspective
        doc.camera = camera
        let matrix = camera.matrix(aspect: 4.0 / 3, relativeTo: camera.center)
        func mouse(_ type: NSEvent.EventType, degrees: Double) throws -> NSEvent {
            var point = try XCTUnwrap(camera.screenPoint(crank.point(degrees * .pi / 180), matrix: matrix, size: size))
            if !viewport.isFlipped { point.y = size.height - point.y }
            return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        viewport.mouseDown(with: try mouse(.leftMouseDown, degrees: 135))
        viewport.mouseDragged(with: try mouse(.leftMouseDragged, degrees: 180))
        XCTAssertEqual(doc.viewportMotion.count, 5)
        for pose in doc.viewportMotion.values { XCTAssertEqual(pose.angle, .pi / 4, accuracy: 0.00001) }
        viewport.mouseUp(with: try mouse(.leftMouseUp, degrees: -135))
        await doc.waitUntilIdle()
        XCTAssertEqual(doc.part.package.manifest, original)
        XCTAssertTrue(doc.canApplyJointPosition, doc.error ?? "")
        XCTAssertEqual(doc.camera, camera)
        XCTAssertTrue(doc.viewportMotion.isEmpty)
        XCTAssertNotNil(doc.assemblyMotionInterference)
        doc.applyAssemblyMotion()
        XCTAssertNil(doc.jointPlayback)
        XCTAssertEqual(try XCTUnwrap(doc.assemblyMotionJoints.first).position, .pi / 2, accuracy: 0.00001)
        doc.undo()
        XCTAssertEqual(doc.assemblyMotionJoints, original.assemblyJoints)
    }

    @MainActor func testScrewDriveMovesBothBranchesAndReversesAtStops() async throws {
        let doc = try await example("18 Meridian Screw Lift")
        defer { doc.cancelOperations() }
        let original = doc.part.package.manifest
        doc.beginMovingJoint()
        let state = try XCTUnwrap(doc.jointPlayback, doc.error ?? "")
        let motion = state.motion
        let drive = try XCTUnwrap(original.screwDrives.first)
        let sample = motion.cycle(from: motion.limits.upperBound, forward: true, distance: 2.25 * motion.span)
        XCTAssertEqual(sample.value, motion.limits.upperBound - 0.25 * motion.span, accuracy: 1e-8)
        XCTAssertFalse(sample.forward)
        doc.scrubJoint(to: 0)
        XCTAssertEqual(doc.viewportMotion.count, 5)
        let guardBody = try XCTUnwrap(original.bodies.first { $0.name == "Adaptive polymer nut guard" })
        XCTAssertTrue(motion.translating.contains(guardBody.id))
        let path = try await motion.occupancy(in: doc.part, from: motion.limits.lowerBound, to: motion.limits.upperBound,
                                              selecting: [guardBody.id], intervals: 12, using: doc.geometry)
        let guardBox = try XCTUnwrap(path.first)
        XCTAssertEqual(guardBox.curvatureAllowance, .zero)
        XCTAssertEqual(guardBox.intervals, 1)
        if motion.span > 4 * .pi {
            let range = motion.limits
            let sweep = try await motion.occupancy(in: doc.part, from: range.upperBound, to: range.lowerBound,
                                                    selecting: [drive.shaft.bodyID], intervals: 8, using: doc.geometry)
            let turn = try await motion.occupancy(in: doc.part, from: range.upperBound, to: range.upperBound - 2 * .pi,
                                                   selecting: [drive.shaft.bodyID], intervals: 8, using: doc.geometry)
            let shaft = try XCTUnwrap(sweep.first)
            XCTAssertEqual(shaft.intervals, 16)
            XCTAssertEqual(shaft.curvatureAllowance, try XCTUnwrap(turn.first).curvatureAllowance)
        }
        XCTAssertEqual(simd_length(guardBox.end.center - guardBox.start.center),
                       abs(motion.axialPosition(motion.limits.upperBound) - motion.axialPosition(motion.limits.lowerBound)), accuracy: 1e-7)
        for (id, pose) in doc.viewportMotion {
            if motion.translating.contains(id) {
                XCTAssertEqual(pose.angle, 0)
                XCTAssertEqual(simd_dot(pose.translation, motion.axis.direction), -10, accuracy: 1e-8)
            } else {
                XCTAssertEqual(pose.angle, 2 * .pi, accuracy: 1e-8)
                XCTAssertEqual(pose.translation, .zero)
            }
        }
        XCTAssertTrue(motion.translating.contains(drive.nut.bodyID))
        XCTAssertFalse(motion.translating.contains(drive.shaft.bodyID))
        doc.scrubJoint(to: motion.limits.upperBound + 10)
        XCTAssertTrue(doc.jointPlayback?.atStop == true)
        doc.toggleJointCycle()
        try await waitUntil { doc.jointPlayback?.atStop == false }
        doc.cancelAssemblyMotion()
        XCTAssertNil(doc.jointPlayback)
        XCTAssertTrue(doc.viewportMotion.isEmpty)
        XCTAssertEqual(doc.part.package.manifest, original)
    }

    @MainActor func testCarinaHelicalMotionPreviewsTheSameRiseAsTheSavedJoint() async throws {
        let doc = try await example("132 Carina Helical Dial")
        defer { doc.cancelOperations() }
        doc.beginMovingJoint()
        let state = try XCTUnwrap(doc.jointPlayback)
        doc.scrubJoint(to: .pi)
        XCTAssertEqual(doc.viewportMotion.count, 3)
        for pose in doc.viewportMotion.values {
            XCTAssertEqual(pose.angle, .pi / 2, accuracy: 1e-9)
            XCTAssertEqual(simd_dot(pose.translation, state.motion.axis.direction), 3, accuracy: 1e-8)
        }
        doc.settleJoint()
        await doc.waitUntilIdle()
        XCTAssertTrue(doc.canApplyJointPosition, doc.error ?? "")
        XCTAssertEqual(try XCTUnwrap(doc.displayPart.package.manifest.assemblyJoints.first).position, .pi)
        doc.scrubJoint(to: state.motion.saved, finish: true)
        await doc.waitUntilIdle()
        XCTAssertFalse(doc.canApplyJointPosition)
        XCTAssertTrue(doc.viewportMotion.isEmpty)
        doc.cancelAssemblyMotion()
    }
}
