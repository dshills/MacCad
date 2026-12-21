import AppKit
import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

/// A reproducible, offscreen walkthrough of the public example. Never edits the original.
final class CollaborateDemoTests: XCTestCase {
    @MainActor func testBreguetLivePreview() async throws {
        guard ProcessInfo.processInfo.environment["MACCAD_COLLABORATE_CAPTURE"] != nil else {
            throw XCTSkip("Set TEST_RUNNER_MACCAD_COLLABORATE_CAPTURE=1 for native Live Preview captures.")
        }
        let output = repoRoot.appendingPathComponent(".build/live32/film", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let (doc, _) = try await openExampleDocument("295 Breguet Astronomical Clock")
        let server = MacCadMCP(application: Application())
        let session = Collaboration(document: doc, following: true)
        doc.collaboration = session
        let panel = MCPPreviewPanel(document: doc, collaboration: session, useEditorSelection: false)
        defer {
            session.disconnect()
            panel.close()
            doc.cancelOperations()
        }
        panel.setContentSize(NSSize(width: 760, height: 820))
        panel.setFrameOrigin(NSPoint(x: -26000, y: -26000))
        panel.alphaValue = 0
        panel.orderBack(nil)
        let host = try XCTUnwrap(panel.contentView)
        let draft = panel.draft
        let manifest = doc.part.package.manifest
        let ring = try XCTUnwrap(manifest.bodies.first { $0.name == "Chapter ring 5" })

        @MainActor func capture(_ name: String) async throws {
            try await Task.sleep(for: .milliseconds(620))
            host.layoutSubtreeIfNeeded()
            // cacheDisplay omits CAMetalLayer. Place the native raster at its exact
            // position inside the stage, underneath all SwiftUI overlays and marks.
            let live = draft.frame == nil
            defer { if live { draft.still = nil } }
            if live {
                let view = try XCTUnwrap(doc.solidViewport)
                let snapshot = try view.pngSnapshot()
                XCTAssertNotNil(snapshot.studio, "Lost the light rig during " + name)
                draft.still = try await ViewportPNG.image(snapshot, resolution: .viewport, highlighting: doc.previewHighlights)
            } else {
                _ = try XCTUnwrap(draft.still)
            }
            try await Task.sleep(for: .milliseconds(160))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: output.appendingPathComponent(name + ".png"), options: .atomic)
        }

        @MainActor func pinRing() async throws {
            let frame = try draft.freeze()
            // Locate a visible surface of the named body in this particular camera.
            // Resolve a fresh tap through the same picker as an actual designer.
            let saved = doc.picks
            defer { doc.picks = saved }
            doc.picks = [.init(kind: .body, version: try XCTUnwrap(frame.part.active[ring.id]), key: "")]
            let point = try XCTUnwrap(frame.selection(in: doc).first).point
            try await draft.mark(.init(kind: .tap, points: [point]))
            XCTAssertEqual(draft.pin?.targets.first?.bodyID, ring.id)
            for _ in 0..<80 where draft.still == nil && draft.issue == nil {
                try await Task.sleep(for: .milliseconds(50))
            }
            _ = try XCTUnwrap(draft.still, draft.issue ?? "Missing frozen frame")
        }

        doc.recallCameraView(try XCTUnwrap(manifest.savedCameraViews.first { $0.name == "Breguet" }).id)
        panel.setContentSize(NSSize(width: 500, height: 520))
        try await capture("compact")
        XCTAssertEqual(host.bounds.size, NSSize(width: 500, height: 520))
        panel.setContentSize(NSSize(width: 760, height: 820))
        try await capture("00-live")
        doc.recallCameraView(try XCTUnwrap(manifest.savedCameraViews.first { $0.name == "Chapter" }).id)
        try await capture("01-chapter")
        // SCOPE-03, UI-25. Reproduce the first live trial without leaving Studio.
        doc.showPreviewBodies([ring.id])
        try await capture("live-highlight")
        try draft.startPointing()
        XCTAssertFalse(session.following)
        let studio = doc.studioSettings
        draft.setLight(LiveLight(warmth: -40))
        try await capture("live-cool")
        draft.setLight(LiveLight(warmth: -28))
        XCTAssertEqual(doc.liveLight.warmth, -28)
        XCTAssertEqual(doc.studioSettings, studio)
        draft.setLight(.init())
        try await Task.sleep(for: .milliseconds(200))
        // SCOPE-03. A circle shares visual context without naming any edit targets.
        draft.tool = .circle
        try await Task.sleep(for: .milliseconds(120))
        _ = try draft.freeze()
        let loop = (0..<64).map { i in
            let angle = Double(i) * .pi / 32
            return CGPoint(x: 0.50 + 0.19 * cos(angle), y: 0.30 + 0.16 * sin(angle))
        }
        try await draft.mark(.init(kind: .circle, points: loop))
        XCTAssertNotNil(session.area)
        XCTAssertNil(session.pointer)
        XCTAssertTrue(draft.hits.count > 1)
        for _ in 0..<80 where draft.still == nil && draft.issue == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        try await capture("live-area")
        XCTAssertEqual(host.bounds.size, NSSize(width: 760, height: 820))
        let area = try XCTUnwrap(session.area)
        let candidate = area.candidates.firstIndex { $0.name.localizedCaseInsensitiveContains("Lunar") } ?? 0
        XCTAssertThrowsError(try session.suggest(in: area.id, candidate: candidate + 1))
        session.markRead(area.id)
        try session.suggest(in: area.id, candidate: candidate + 1)
        XCTAssertNil(session.pointer)
        XCTAssertTrue(draft.confirmed.isEmpty)
        try await capture("live-suggestion")
        draft.toggle(candidate)
        XCTAssertThrowsError(try session.suggest(in: area.id, candidate: candidate + 1))
        XCTAssertEqual(session.pointer?.targets.count, 1)
        XCTAssertNil(session.area)
        draft.reset()
        try await pinRing()
        try await capture("live-pointer")
        session.markRead(draft.pin?.id)
        try await capture("live-read")
        draft.showFinishes = true
        draft.previewFinish(.turnedBrass)
        for _ in 0..<100 where !draft.finishReady { try await Task.sleep(for: .milliseconds(40)) }
        XCTAssertTrue(draft.finishReady)
        try await capture("live-brass")
        XCTAssertTrue(session.requests.isEmpty)
        XCTAssertEqual(doc.part.package.manifest.bodies, manifest.bodies)
        draft.reset()
        try await Task.sleep(for: .milliseconds(250))
        try await pinRing()
        try await capture("02-pin")
        XCTAssertTrue(session.requests.isEmpty)
        let request = try session.send(pinID: XCTUnwrap(session.pointerID),
                                       text: "Make this chapter ring turned brass. Keep the rest in ivory.",
                                       operationID: "client-ring")
        try await capture("03-sent")
        try session.acknowledge(request.id)
        let proposal = try await session.propose(request.id, revision: request.revision, steps: [
            ["command": "set_body", "arguments": ["body": ring.id.description, "appearance": "turnedBrass"]]
        ], operationID: "chapter", server: server)
        doc.setReviewView(.current)
        try await capture("04-before")
        doc.setReviewView(.proposed)
        try await capture("05-after")
        XCTAssertEqual(doc.part.package.manifest.bodies, manifest.bodies)
        try session.accept(XCTUnwrap(proposal.proposalID))
        XCTAssertEqual(doc.part.package.manifest.bodies.first { $0.id == ring.id }?.appearance, .turnedBrass)
        XCTAssertEqual(doc.part.package.manifest.bodies.filter { $0.id != ring.id },
                       manifest.bodies.filter { $0.id != ring.id })
        try await capture("06-accepted")
        try session.undoAccepted(request.id)
        draft.reset()
        XCTAssertEqual(doc.part.package.manifest.bodies, manifest.bodies)
        try await capture("07-undo")
        // A saved Photo Studio rig and editable model lighting are distinct modes.
        if doc.showsStudio { doc.toggleStudio() }
        XCTAssertTrue(doc.canLightModel)
        try await capture("07-model")
        let second = try session.viewRequest(text: "Try warm amber lighting across the dial.",
                                             operationID: "client-light")
        try session.acknowledge(second.id)
        let lighting = try await session.propose(second.id, revision: second.revision, steps: [],
                                                  lighting: .amber, operationID: "amber", server: server)
        try await capture("08-amber")
        try session.accept(XCTUnwrap(lighting.proposalID))
        XCTAssertEqual(doc.modelLighting, .amber)
        XCTAssertEqual(doc.part.package.manifest.bodies, manifest.bodies)
        try await capture("09-lighting")
        try session.undoAccepted(second.id)
        XCTAssertEqual(doc.part.package.manifest.bodies, manifest.bodies)
        XCTAssertNotEqual(doc.modelLighting, .amber)
    }
}
