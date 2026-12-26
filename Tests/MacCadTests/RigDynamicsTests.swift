import AppKit
import MacCadSketch
import XCTest
import simd

@testable import MacCad
@testable import MacCadCore

final class RigDynamicsTests: XCTestCase {
    typealias D = RigDynamics
    private let lift = CompoundMotion.Joint(
        name: "Lift", axis: [0, 1, 0], pivot: .zero, ratios: .zero, linear: false, bodies: [CADID()])
    private let slider = CompoundMotion.Joint(
        name: "Rail", parent: 0, axis: [1, 0, 0], pivot: .zero, ratios: .zero, linear: true, bodies: [CADID()])
    func testMOD156GravityAndSectionUnits() throws {
        let rig = CompoundMotion(joints: [lift])
        var p = D(joints: 1)
        p.axes[0].payloadKg = 2
        p.axes[0].payloadAt = [1000, 0, 0]
        p.axes[0].beam = .init(
            lengthMM: 1000, widthMM: 20, heightMM: 10, wallMM: 0, maxDeflectionMM: 10, direction: [1, 0, 0])
        p.footprint = .init(center: .zero, widthMM: 1000, depthMM: 1000, marginMM: 0)
        let m = D.Inertias(fixed: .init(kg: 2, centerMM: .zero, diagonal: .zero), links: [.empty])
        let r = try p.solve(rig, m, samples: 3)
        let f = r.frames[0]
        let b = f.reactions[0]
        XCTAssertEqual(b.effort, -19.62, accuracy: 1e-9)
        XCTAssertEqual(b.radialN, 19.62, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(b.stressMPa), 58.86, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(b.deflectionMM), 19.62e9 / (69000 * 5000), accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(f.pressureMM).x, 500, accuracy: 1e-9)
        XCTAssertEqual(r.firstIssue, 0)
        XCTAssertFalse(f.outside)
        p.axes[0].springRate = 19.62
        p.axes[0].neutral = -180 / Double.pi
        p.axes[0].material = D.Material.library[1]
        let assisted = try p.solve(rig, m, samples: 3).frames[0].reactions[0]
        XCTAssertEqual(assisted.effort, 0, accuracy: 1e-9)
        XCTAssertEqual(assisted.bearingN, b.bearingN)
        XCTAssertLessThan(try XCTUnwrap(assisted.deflectionMM), try XCTUnwrap(b.deflectionMM))
    }
    func testMOD157RotatingSlideCoriolisAndGyroscope() throws {
        var z = lift
        z.axis = [0, 0, 1]
        let rig = CompoundMotion(joints: [z, slider])
        var p = D(joints: 2)
        p.seconds = 1
        p.axes[0].start = -90
        p.axes[0].end = 90
        p.axes[1].end = 1000
        let m = D.Inertias(
            fixed: .empty,
            links: [
                .init(kg: 1, centerMM: .zero, diagonal: [3, 3, 3], offDiagonal: [0, 0.1, 0]),
                .init(kg: 2, centerMM: .zero, diagonal: .zero),
            ])
        let r = try p.solve(rig, m, samples: 5)
        let h = r.frames[2].reactions
        let w = 1.875 * Double.pi
        XCTAssertEqual(h[1].forceN.x, -w * w, accuracy: 1e-8)
        XCTAssertEqual(h[1].forceN.y, 4 * w * 1.875, accuracy: 1e-8)
        XCTAssertEqual(h[0].effort, 2 * w * 1.875, accuracy: 1e-8)
        XCTAssertEqual(h[0].momentNm.y, 0.1 * w * w - 9.81, accuracy: 1e-8)
        XCTAssertEqual(h[0].powerW, h[0].effort * w, accuracy: 1e-8)
        p.axes[1].end = 0
        XCTAssertEqual(try p.solve(rig, m, samples: 5).frames[1].reactions[0].effort, 3 * 5.625 * Double.pi, accuracy: 1e-8)
    }
    func testMOD160BalanceRequiresAllLimitsAndDoesNotAlterModel() throws {
        let rig = CompoundMotion(joints: [lift, slider])
        var p = D(joints: 2)
        p.axes[0].maxEffort = 1
        p.search = .init(slide: 1, drive: 0, lowMM: -1000, highMM: 0, steps: 3)
        p.search?.ballastKg = [1, 0, 2]
        let m = D.Inertias(
            fixed: .empty,
            links: [.init(kg: 2, centerMM: [500, 0, 0], diagonal: .zero), .init(kg: 1, centerMM: .zero, diagonal: .zero)])
        let b = try p.balance(rig, m, samples: 3)
        XCTAssertEqual(b.trials.count, 9)
        XCTAssertEqual(b.best?.axes[1].start, -1000)
        XCTAssertEqual(b.best?.axes[1].payloadKg, 0)
        XCTAssertEqual(p.axes[1].start, 0)
        p.axes[0].maxBearingN = 29
        XCTAssertNil(try p.balance(rig, m, samples: 3).best)
        p.search?.steps = 100
        XCTAssertThrowsError(try p.balance(rig, m))
    }
    func testMOD161SupportUnloadsAndRejectsDegenerateInputs() throws {
        var j = slider
        j.parent = nil
        j.axis = [0, 0, 1]
        var rig = CompoundMotion(joints: [j])
        var p = D(joints: 1)
        p.seconds = 0.5
        p.axes[0].end = 1000
        p.footprint = .init(center: .zero, widthMM: 200, depthMM: 200, marginMM: 10)
        let m = D.Inertias(fixed: .empty, links: [.init(kg: 1, centerMM: .zero, diagonal: .zero)])
        let r = try p.solve(rig, m, samples: 5)
        XCTAssertTrue(r.frames[3].liftOff)
        XCTAssertNil(r.frames[3].pressureMM)
        XCTAssertFalse(r.passed)
        rig.dynamics = p
        XCTAssertEqual(try JSONDecoder().decode(CompoundMotion.self, from: JSONEncoder().encode(rig)).dynamics, p)
        p.axes[0].maxBearingN = -1
        XCTAssertThrowsError(try p.solve(rig, m))
        p.axes.removeAll()
        XCTAssertThrowsError(try p.solve(rig, m))
    }

    @MainActor func testMOD159And161RecomputePreviewAndClose() async throws {
        let shots = ProcessInfo.processInfo.environment["MACCAD_BRACCIO_SHOTS"]
        let name = shots == nil ? "378 Corto Desktop Jib.maccad" : "382 Braccio.maccad"
        let copy = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: repoRoot.appendingPathComponent("Examples/" + name), to: copy)
        let doc = try await openDocument(at: copy)
        defer { doc.cancelOperations() }
        let first = try XCTUnwrap(doc.part.package.manifest.savedCameraViews.first)
        doc.recallCameraView(first.id)
        let saved = try XCTUnwrap(doc.part.package.manifest.compoundMotion?.dynamics)
        let revision = doc.part.package.manifest.revision
        let (start, _) = try await doc.analyzeLoads(saved)
        let moving = try XCTUnwrap(saved.search?.slide)
        XCTAssertGreaterThan(start.report.inertias.links[moving].kg, 0)
        let controller = shots.map { _ in makeDocumentWindow(doc, attachWorkspace: true) }
        defer {
            controller?.window?.orderOut(nil)
            controller?.close()
        }
        if let window = controller?.window {
            window.ignoresMouseEvents = true
            window.alphaValue = 0
            window.appearance = NSAppearance(named: .darkAqua)
            window.setContentSize(.init(width: 1660, height: 1090))
            window.orderBack(nil)
        }
        @MainActor func capture(_ file: String) async throws {
            guard let shots else { return }
            let folder = URL(fileURLWithPath: shots, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let host = try XCTUnwrap(controller?.window?.contentView)
            try await Task.sleep(for: .milliseconds(670))
            let data = try await captureLiveViewportHost(host, document: doc)
            try data.write(to: folder.appendingPathComponent(file + ".png"))
        }
        try doc.presentLoads(start, fraction: 0.5)
        XCTAssertEqual(doc.dynamicsSession?.index, 60)
        try await capture("Braccio")
        var draft = saved
        if shots != nil {
            draft.axes[6].payloadKg = 6
            let (loaded, _) = try await doc.analyzeLoads(draft)
            XCTAssertFalse(loaded.report.passed)
            try doc.presentLoads(loaded, fraction: 1)
            try await capture("Loaded")
            let (result, search) = try await doc.analyzeLoads(draft, balance: true)
            XCTAssertNotNil(search?.best)
            XCTAssertTrue(result.report.passed)
            try doc.presentLoads(result, fraction: 0.92)
            try await capture("Balanced")
        } else {
            draft.axes[moving].material = D.Material.library[3]
            let (result, _) = try await doc.analyzeLoads(draft)
            XCTAssertLessThan(result.report.inertias.links[moving].kg, start.report.inertias.links[moving].kg)
            try doc.presentLoads(result, fraction: 0.5)
        }
        doc.playLoads(true)
        doc.playLoads(false)
        doc.closeCompound()
        XCTAssertNil(doc.dynamicsSession)
        XCTAssertNil(doc.compoundState)
        XCTAssertEqual(doc.part.package.manifest.compoundMotion?.dynamics, saved)
        XCTAssertEqual(doc.part.package.manifest.revision, revision)
    }
}
