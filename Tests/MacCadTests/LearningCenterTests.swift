import AppKit
import XCTest
import MacCadSketch
@testable import MacCad

final class LearningCenterTests: XCTestCase {
    @MainActor func testAnnouncementAndHelpWindowCanAlwaysBeDismissed() async throws {
        let name = "LearningCenter.\(UUID())"
        let preferences = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { preferences.removePersistentDomain(forName: name) }
        XCTAssertTrue(LearningCenter.shouldWelcome(preferences))
        preferences.set(false, forKey: LearningCenter.launchKey)
        XCTAssertFalse(LearningCenter.shouldWelcome(preferences))
        preferences.set(true, forKey: LearningCenter.launchKey)
        XCTAssertTrue(LearningCenter.shouldWelcome(preferences))

        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let center = app.learning
        defer { center.close() }
        for page in LearningCenter.Page.allCases {
            center.show(page, query: page == .help ? "hollow out a solid" : "")
            let window = try XCTUnwrap(center.window)
            XCTAssertEqual(center.page, page)
            XCTAssertNil(window.sheetParent)
            XCTAssertTrue(app.mcpWindows.isEmpty)
            try await capture(window, name: page.rawValue)
            try escape(window)
            XCTAssertNil(center.window)
        }
    }

    @MainActor func testEscAndResumePreserveTheSketchAndAnUnrelatedWindow() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let user = try app.mcpNewWindow()
        let original = user.sceneDocument.part.package.manifest
        let tours = LearningTours.shared
        let lesson = try await app.openLearning(tour: .firstPart)
        defer { lesson.window?.close(); user.window?.close() }
        let d = lesson.sceneDocument
        try tours.control("perform", in: d)
        try tours.control("next", in: d)
        let id = try XCTUnwrap(d.sketch?.id)
        try escape(XCTUnwrap(lesson.window))
        XCTAssertFalse(tours.isActive(in: d))
        let resumed = try await app.openLearning(tour: .firstPart, resume: true)
        XCTAssertTrue(resumed === lesson)
        XCTAssertEqual(d.sketch?.id, id)
        XCTAssertEqual(user.sceneDocument.part.package.manifest, original)
        XCTAssertEqual(app.mcpWindows.count, 2)
        XCTAssertTrue(tours.isActive(in: d))
        try tours.control("restart", in: d)
        for _ in LearningTour.firstPart.steps { try tours.control("skip", in: d) }
    }

    @MainActor func testAlternateProfileAndFollowingASectionDoNotReplayEdits() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        doc.beginSketch(plane: .xz)
        doc.editSketch { draft in _ = try draft.positionedCircle(center: .zero, radius: 17) }
        try await waitUntil { !doc.isSolvingSketchDraft }
        let outline = LearningGuidance.evaluate(.firstPart, step: 1, in: doc)
        XCTAssertTrue(outline.complete)
        XCTAssertTrue(outline.exploring)
        XCTAssertEqual(outline.suggestedStep, 3)
        XCTAssertFalse(LearningGuidance.evaluate(.firstPart, step: 2, in: doc).complete)
        doc.editSketch { draft in _ = try draft.positionedCircle(center: .zero, radius: 6) }
        try await waitUntil { !doc.isSolvingSketchDraft }
        XCTAssertTrue(LearningGuidance.evaluate(.firstPart, step: 2, in: doc).complete)

        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let copy = try await app.openLearning(tour: .spindle)
        defer { copy.window?.close() }
        let d = copy.sceneDocument
        XCTAssertNil(d.url)
        XCTAssertFalse(d.dirty)
        let manifest = d.part.package.manifest
        d.showSection(true)
        let tours = LearningTours.shared
        let window = try XCTUnwrap(copy.window)
        window.setContentSize(NSSize(width: 790, height: 510))
        await Task.yield()
        window.contentView?.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(try XCTUnwrap(window.contentView).bounds.height, 540)
        XCTAssertLessThanOrEqual(try XCTUnwrap(window.contentView).bounds.width, 810)
        try await capture(window, name: "Exploration", document: d)
        try tours.control("follow", in: d)
        try tours.control("back", in: d)
        XCTAssertEqual(tours.status(in: d)["step"] as? Int, 1)
        XCTAssertThrowsError(try tours.control("jump", in: d, step: 0))
        try tours.control("jump", in: d, step: 4)
        XCTAssertEqual(tours.status(in: d)["returnStep"] as? Int, 1)
        try tours.control("back", in: d)
        try tours.control("follow", in: d)
        XCTAssertEqual(tours.status(in: d)["step"] as? Int, 2)
        XCTAssertTrue(try XCTUnwrap(tours.status(in: d)["complete"] as? Bool))
        XCTAssertEqual(d.part.package.manifest, manifest)
        XCTAssertNotNil(d.viewportSection)
        for _ in 1..<LearningTour.spindle.steps.count { try tours.control("skip", in: d) }
    }

    @MainActor func testToolCatalogAndGuidanceAreConsistent() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let api = MacCadMCP(application: app)
        let names = Set(MacCadMCP.tools.map(\.name))
        for group in MacCadMCP.Toolset.allCases {
            XCTAssertTrue(Set(["maccad_help", "maccad_examples", "maccad_tour"]).isSubset(of: MacCadMCP.catalog([group]).map(\.name)))
        }
        for tour in LearningTour.allCases {
            let result = try await api.call("maccad_tour", ["action": "read", "tour": tour.rawValue])
            let steps = try XCTUnwrap(result.value["steps"] as? [MacCadMCP.Object])
            XCTAssertEqual(steps.count, tour.steps.count)
            for step in steps {
                let tools = try XCTUnwrap(step["tools"] as? [String])
                XCTAssertTrue(Set(tools).isSubset(of: names), "\(tools)")
            }
        }
        XCTAssertTrue(app.mcpWindows.isEmpty)
    }

    @MainActor private func escape(_ window: NSWindow) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                   windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
                                                   charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53))
        window.sendEvent(event)
    }

    @MainActor private func capture(_ window: NSWindow, name: String, document: SceneDocument? = nil) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_LEARNING_CAPTURE"] else { return }
        window.appearance = NSAppearance(named: .darkAqua)
        window.setContentSize(document == nil ? NSSize(width: 980, height: 664) : NSSize(width: 1250, height: 780))
        try await Task.sleep(for: .milliseconds(350))
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        var frame: NSImageView?
        defer { frame?.removeFromSuperview() }
        if let document {
            // AppKit does not include the Metal layer in cacheDisplay.
            let viewport = try XCTUnwrap(document.solidViewport)
            // Keep the live section geometry supplied by the workspace.
            try await waitUntil(iterations: 600) { (try? viewport.pngSnapshot()) != nil }
            let snapshot = try viewport.pngSnapshot()
            let native = try await ViewportPNG.image(snapshot, resolution: .viewport)
            let image = NSImageView(frame: viewport.frame)
            image.imageScaling = .scaleAxesIndependently
            image.image = NSImage(cgImage: native, size: viewport.bounds.size)
            viewport.superview?.addSubview(image, positioned: .above, relativeTo: viewport)
            frame = image
        }
        let bitmap = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
}
