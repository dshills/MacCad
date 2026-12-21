import SwiftUI
@testable import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

// XCHG-10, UI-03, UI-06 · animation authoring only changes temporary camera and render state.
final class CinemaTimelineTests: XCTestCase {
    func testOutwardTimingIndependentDriveAndOddLengthReturn() throws {
        let keys: [CinemaTimeline.Key] = [
            .init(fraction: 0, driveFraction: 0, buildPercent: 0, curve: .linear),
            .init(fraction: 0.5, driveFraction: 0.1, sectionPercent: 50, curve: .cut),
            .init(fraction: 1, driveFraction: 1)
        ]
        let track = CinemaTimeline(keys: keys, returnLoop: true)
        try track.validate(frames: 9, visible: [], drive: true, explosion: false)
        let positions = (0..<9).map { track.position(frame: $0, count: 9) }
        XCTAssertEqual(positions, [0, 0.25, 0.5, 0.75, 1, 0.8, 0.6, 0.4, 0.2])
        let sample = track.sample(at: 0.25)
        XCTAssertEqual(sample.build, 50)
        XCTAssertEqual(sample.section, 25)
        XCTAssertEqual(sample.drive, 0.05)
        XCTAssertEqual(track.sample(at: 0.99).drive, 0.1)
        XCTAssertEqual(track.sample(at: 1).drive, 1)
        XCTAssertThrowsError(try track.validate(frames: 3, visible: [], drive: true, explosion: false))
        XCTAssertThrowsError(try track.validate(frames: 9, visible: [], drive: false, explosion: false))
        for bad in [CinemaTimeline(keys: keys, buildOrder: [CADID()]), .init(keys: keys.reversed()),
                    .init(keys: [.init(fraction: 0), .init(fraction: 1, explodedPercent: 10)]),
                    .init(keys: [.init(fraction: 0), .init(fraction: 1, exposure: 3)])] {
            XCTAssertThrowsError(try bad.validate(frames: 9, visible: [], drive: true, explosion: false))
        }
        XCTAssertEqual(try JSONDecoder().decode(CinemaTimeline.self, from: JSONEncoder().encode(track)), track)
    }

    @MainActor func testCutawayFocusLightingAndTimedDriveRenderWithoutSceneEdits() async throws {
        if let name = ProcessInfo.processInfo.environment["MACCAD_CINEMA_CAPTURE"] {
            try await capture(name)
        }
        let (history, _, _) = try await makeStockHistory(thickness: 7)
        var package = history.current.package
        let id = try XCTUnwrap(history.current.assembledBodies.first?.id)
        package.manifest.compoundMotion = CompoundMotion(joints: [
            .init(name: "Wheel", axis: [0,0,1], pivot: .zero, ratios: [1,0,0], linear: false, bodies: [id])
        ])
        let doc = try await openDocument(copyOf: package)
        defer { doc.cancelOperations() }
        doc.toggleStudio()
        try doc.saveCameraView(named: "Wheel")
        let saved = doc.part.package.manifest, camera = doc.camera
        let first = try XCTUnwrap(saved.savedCameraViews.first?.id)
        let timeline = CinemaTimeline(keys: [
            .init(fraction: 0, viewID: first, driveFraction: 0, focusOffsetMM: -2, lightRotation: 170),
            .init(fraction: 1, driveFraction: 0.25, sectionPercent: 40, focusOffsetMM: 8, lightRotation: -170)
        ], sectionAxis: .z, buildOrder: [id])
        let movie = try MotionMovie(document: doc, mode: .timeline, seconds: 1, fps: 12, timeline: timeline)
        let rig = try XCTUnwrap(movie.pathPose(0.5)?.1)
        XCTAssertEqual(rig.focusOffsetMM, 3)
        XCTAssertTrue(rig.depthOfField)
        XCTAssertEqual(abs(rig.lightRotation), 180)
        XCTAssertEqual(try XCTUnwrap(movie.motions(at: 0.5)[id]).angle, .pi / 4, accuracy: 1e-8)
        let original = try await movie.png(at: 0)
        let cut = try await movie.png(at: 11)
        let restored = try await movie.png(at: 0)
        XCTAssertNotEqual(original, cut)
        XCTAssertEqual(original, restored)
        XCTAssertEqual(doc.camera, camera)
        XCTAssertEqual(saved.revision, doc.part.package.manifest.revision)
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .timeline, seconds: 1, fps: 12))
        XCTAssertThrowsError(try MotionMovie(document: doc, mode: .showreel, seconds: 1, fps: 12, timeline: timeline))
    }

    @MainActor private func capture(_ name: String) async throws {
        let (doc, _) = try await openExampleDocument(name)
        defer { doc.cancelOperations() }
        let host = NSHostingView(rootView: CinemaEditor(document: doc, close: { nil }).environment(\.colorScheme, .dark))
        let panel = NSPanel(contentRect: CGRect(x: -23000, y: -23000, width: 1000, height: 675),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setFrameOrigin(NSPoint(x: -23000, y: -23000))
        panel.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        defer { panel.close() }
        try await Task.sleep(for: .seconds(5))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        XCTAssertGreaterThan(png.count, 120_000, "The native frame did not render.")
        try png.write(to: repoRoot.appendingPathComponent(".build/CinemaData/editor.png"))
    }
}
