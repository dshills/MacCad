import AppKit
import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

/// MOD-144. Include the physics, the viewport gesture and the MCP contracts.
final class PhysicsPlaygroundTests: XCTestCase {
    private typealias P = PhysicsPlayground

    func testLinearUnitsSpringEnergyAndStaticFriction() throws {
        var conditions = P.Setup()
        conditions.damping = 0
        conditions.friction = 4
        conditions.load = 3
        let mass = P.Inertia(mass: 2, effective: 2)
        var held = try P(setup: conditions, inertia: mass, angular: false, saved: 0, limits: -100...100)
        try held.advance(0.5)
        XCTAssertEqual(held.travel, 0)
        conditions.load = 0
        conditions.friction = 0
        var oscillator = try P(setup: conditions, inertia: mass, angular: false, saved: 20,
                               limits: -100...100, stiffness: 200)
        let initial = oscillator.sample.springJ
        XCTAssertEqual(initial, 0.04, accuracy: 1e-12)
        try oscillator.advance(.pi / 20)
        XCTAssertEqual(oscillator.speed, -200, accuracy: 0.01)
        try oscillator.advance(8)
        XCTAssertEqual(oscillator.sample.kineticJ + oscillator.sample.springJ, initial, accuracy: 1e-10)
        conditions.restitution = 1.01
        XCTAssertThrowsError(try conditions.validate())
    }

    func testImpactWithGravityRestsAtStopAndContinuousSpinCoasts() throws {
        var conditions = P.Setup()
        conditions.damping = 0
        conditions.restitution = 0
        var drop = try P(setup: conditions, inertia: .init(mass: 1, effective: 1, axialGravity: -10),
                         angular: false, saved: 100, limits: 0...100)
        try drop.advance(0.1)
        XCTAssertEqual(drop.position, 50, accuracy: 1e-7)
        XCTAssertEqual(drop.speed, -1000, accuracy: 1e-7)
        try drop.advance(1)
        XCTAssertEqual(drop.speed, 0); XCTAssertEqual(drop.impacts, 1)
        XCTAssertEqual(drop.travel, 100, accuracy: 1e-7)
        conditions.continuous = true; conditions.damping = 0.2
        var flywheel = try P(setup: conditions, inertia: .init(mass: 2, effective: 0.2),
                             angular: true, saved: 0, limits: -Double.pi...Double.pi)
        try flywheel.release(at: 0, velocity: 20)
        try flywheel.advance(1)
        XCTAssertEqual(flywheel.speed, 20 * exp(-1.0), accuracy: 0.0001)
        XCTAssertEqual(flywheel.position, 20 * (1 - exp(-1.0)), accuracy: 0.0001)
        XCTAssertEqual(flywheel.wrapped(flywheel.position), flywheel.position - 4 * .pi, accuracy: 1e-7)
        XCTAssertEqual(flywheel.impacts, 0)
        XCTAssertThrowsError(try flywheel.release(at: 0, velocity: .infinity))
    }

    func testReboundAndTraceAreIndependentOfReportResolution() throws {
        let setup = P.Setup(damping: 0, restitution: 0.5)
        var a = try P(setup: setup, inertia: .init(mass: 1, effective: 1), angular: false,
                      saved: 10, limits: 0...100)
        try a.release(at: 10, velocity: 100)
        var b = a
        let coarse = try a.test(seconds: 1, samples: 3)
        let dense = try b.test(seconds: 1, samples: 711)
        XCTAssertEqual(coarse.count, 3); XCTAssertEqual(dense.count, 711)
        XCTAssertEqual(a.impacts, 1)
        XCTAssertEqual(a.speed, -50, accuracy: 1e-10)
        XCTAssertEqual(a.position, 95, accuracy: 0.001)
        XCTAssertEqual(a.position, b.position)
        XCTAssertEqual(a.travel, b.travel)
        XCTAssertEqual(a.peakEnergyJ, b.peakEnergyJ)
    }

    @MainActor private func example(_ name: String) async throws -> SceneDocument {
        let url = try temporaryFolder().appendingPathComponent(name + ".maccad")
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("Examples/" + name + ".maccad"), to: url)
        return try await openDocument(at: url)
    }

    @MainActor private func captureIfRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_PLAYGROUND_SHOT"] else { return }
        let doc = try await example("367 Officina Flywheel")
        let controller = makeDocumentWindow(doc, attachWorkspace: true)
        let window = try XCTUnwrap(controller.window)
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(NSSize(width: 1440, height: 920))
        window.orderBack(nil)
        defer { window.orderOut(nil); controller.close(); doc.cancelOperations() }
        let host = try XCTUnwrap(window.contentView)
        if let view = doc.part.package.manifest.savedCameraViews.first(where: { $0.name == "Officina" }) {
            doc.recallCameraView(view.id)
        }
        if doc.showsStudio { doc.toggleStudio() }
        doc.beginMovingJoint()
        doc.preparePhysics(.init(gravity: 0, continuous: true))
        await doc.waitUntilIdle()
        var run = try XCTUnwrap(doc.jointPlayback?.physics, doc.error ?? "")
        try run.release(at: run.saved, velocity: 4 * .pi)
        for _ in 0..<160 { try run.advance(0.015) }
        doc.showPhysics(run)
        try await Task.sleep(for: .milliseconds(440))
        try await captureLiveViewportHost(host, document: doc).write(to: URL(fileURLWithPath: path))
        doc.cancelAssemblyMotion()
    }

    @MainActor func testFlickOnInclinedSlideReleasesAndPreservesSavedPose() async throws {
        try await captureIfRequested()
        let doc = try await example("128 Acrux Incline Gauge")
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest
        doc.beginPhysicsPlayground()
        await doc.waitUntilIdle()
        let state = try XCTUnwrap(doc.jointPlayback)
        let run = try XCTUnwrap(state.physics, doc.error ?? "")
        XCTAssertGreaterThan(run.inertia.mass, 0)
        let axis = state.motion.axis.direction
        XCTAssertEqual(run.sample.gravityLoad, -9.80665 * axis.z * run.inertia.mass, accuracy: 1e-7)
        let size = CGSize(width: 1040, height: 760)
        let start = try XCTUnwrap(state.rail(doc.camera, size)).start
        let matrix = doc.camera.matrix(aspect: Float(size.width / size.height), relativeTo: doc.camera.center)
        let point = try XCTUnwrap(state.slideOrigin) + axis * 10
        let end = try XCTUnwrap(doc.camera.screenPoint(point, matrix: matrix, size: size))
        var drag = try XCTUnwrap(JointPointerDrag(state: state, cursor: start, camera: doc.camera, size: size, picked: { nil }))
        _ = drag.releaseSpeed(at: 1)
        doc.scrubJoint(to: drag.update(at: end), finish: true)
        let velocity = drag.releaseSpeed(at: 1.05)
        XCTAssertEqual(velocity, 200, accuracy: 0.1)
        doc.playPhysics(velocity: velocity)
        try await waitUntil { (doc.jointPlayback?.physics?.seconds ?? 0) > 0 }
        XCTAssertGreaterThan(doc.jointPlayback?.physics?.seconds ?? 0, 0)
        doc.settleJoint()
        XCTAssertFalse(doc.canApplyJointPosition)
        doc.cancelAssemblyMotion()
        XCTAssertNil(doc.jointPlayback)
        XCTAssertEqual(doc.part.package.manifest, before)
    }

    @MainActor func testMCPStopsAtPinAndReturnsLimitsWithoutChangingAssembly() async throws {
        let doc = try await example("220 Saros Contact Stop")
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest
        let mcp = MacCadMCP(application: Application())
        let id = try XCTUnwrap(before.assemblyJoints.first { $0.kind == .hinge }).id.description
        let revision = Int(before.revision)
        var args: MacCadMCP.Object = ["motionID": id, "revision": revision, "velocity": 4,
                                     "gravity": 0, "damping": 0, "restitution": 0]
        var test = args
        test["stopAtContact"] = true; test["minimumTravel"] = 2; test["samples"] = 12
        let report = try await mcp.testDesign(.init(values: test), in: doc)
        XCTAssertEqual(report["status"] as? String, "failed")
        XCTAssertEqual(try XCTUnwrap(report["upper"] as? Double) * 180 / .pi, 46.596, accuracy: 0.05)
        XCTAssertEqual((report["trace"] as? [Any])?.count, 12)
        XCTAssertNil(doc.jointPlayback)
        args["action"] = "open"
        let live = try await mcp.physicsPlayground(.init(values: args), in: doc)
        let session = try XCTUnwrap(live["sessionID"] as? String)
        for action in ["play", "pause", "close"] {
            let result = try await mcp.physicsPlayground(.init(values: [
                "revision": revision, "sessionID": session, "action": action
            ]), in: doc)
            XCTAssertEqual(result["active"] as? Bool, action != "close")
        }
        XCTAssertNil(doc.jointPlayback)
        XCTAssertEqual(doc.part.package.manifest, before)
    }
}
