import AppKit
import Carbon.HIToolbox
import SwiftUI
import XCTest
@testable import MacCad
@testable import MacCadCore

final class TimelineBuildStoryWorkspaceTests: XCTestCase {
    @MainActor func testNativeComparisonUsesCounterboreHistoryAndDismissesWithoutEditing() async throws {
        let document = try await counterboreExample()
        defer { document.cancelOperations() }
        let (window, host) = makeWindow(document)
        defer { window.close() }
        let feature = try XCTUnwrap(document.part.package.manifest.features.first { $0.name == "Four Counterbored Holes" })
        let previous = try XCTUnwrap(document.part.package.manifest.features.first { $0.name == "10 mm Plate Blank" })
        document.selectFeature(previous.id)
        document.fit()
        let camera = document.camera, manifest = document.part.package.manifest
        let undo = document.canUndo

        document.timelineBuildStory.pin(feature, in: document)
        let result = try await readyStory(document.timelineBuildStory)
        XCTAssertEqual(result.request.key.featureID, feature.id); XCTAssertTrue(result.request.pinned)
        if case .ready(let story) = result.content {
            XCTAssertEqual(story.before.volume, 44_000, accuracy: 1e-6)
            XCTAssertEqual(story.volumeChange, -489.28 * .pi, accuracy: 1e-6); XCTAssertNotNil(story.beforeImage)
            XCTAssertNotNil(story.afterImage)
        }
        XCTAssertEqual(document.camera, camera); XCTAssertEqual(document.part.package.manifest, manifest)
        XCTAssertEqual(document.selectedFeature, previous.id); XCTAssertEqual(document.canUndo, undo)
        try await captureIfRequested(host, document: document)

        XCTAssertNotNil(document.solidViewport)
        let escape = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
            characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: UInt16(kVK_Escape)))
        window.sendEvent(escape)
        XCTAssertNil(document.timelineBuildStory.presentation)
        XCTAssertEqual(document.part.package.manifest, manifest)
    }

    @MainActor func testHoverSupersedesPendingFeatureAndRejectsLaterResultsAfterExit() async throws {
        let document = try await counterboreExample()
        defer { document.cancelOperations() }
        let controller = document.timelineBuildStory
        let operations = document.part.package.manifest.features.filter { !$0.outputs.isEmpty }
        let first = try XCTUnwrap(operations.first), last = try XCTUnwrap(operations.last)
        XCTAssertNotEqual(first.id, last.id)

        controller.hover(first, in: document, entered: true)
        controller.hover(last, in: document, entered: true)
        controller.hover(first, in: document, entered: false)
        let result = try await readyStory(controller)
        XCTAssertEqual(result.request.key.featureID, last.id); XCTAssertFalse(result.request.pinned)

        controller.hover(last, in: document, entered: false)
        XCTAssertNil(controller.presentation)
        controller.hover(first, in: document, entered: true)
        controller.hover(first, in: document, entered: false)
        try await Task.sleep(for: .milliseconds(420))
        XCTAssertNil(controller.presentation)

        controller.pin(last, in: document)
        _ = try await readyStory(controller)
        controller.hover(first, in: document, entered: true)
        XCTAssertEqual(controller.presentation?.request.key.featureID, last.id)
    }

    @MainActor func testPinnedComparisonFinishesAfterABodyIsHidden() async throws {
        let document = try await counterboreExample()
        defer { document.cancelOperations() }
        let feature = try XCTUnwrap(document.part.package.manifest.features.last { !$0.outputs.isEmpty })
        let body = try XCTUnwrap(document.part.bodies.first), before = document.part

        document.timelineBuildStory.pin(feature, in: document)
        document.setBodyVisibility(false, for: [body.id])
        XCTAssertNotEqual(document.part.package.manifest.revision, before.package.manifest.revision)
        XCTAssertEqual(document.part.evaluationID, before.evaluationID)
        let result = try await readyStory(document.timelineBuildStory)
        XCTAssertEqual(result.request.key.featureID, feature.id)
    }

    @MainActor private func counterboreExample() async throws -> SceneDocument {
        let examples = examplesDirectory
        let source = examples.appendingPathComponent("02 Counterbored Mounting Plate.maccad")
        let copy = try temporaryFolder().appendingPathComponent(source.lastPathComponent)
        try FileManager.default.copyItem(at: source, to: copy)
        return try await openDocument(at: copy)
    }

    @MainActor private func makeWindow(_ document: SceneDocument) -> (NSWindow, NSHostingView<WorkspaceView>) {
        let window = MacCadWindow(contentRect: NSRect(x: 80, y: 100, width: 1_140, height: 690),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.sceneDocument = document
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in }, openShopDrawing: {},
            openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {}, chooseImageExport: { _ in },
            completeSaveOrExport: { _, _ in }, openReusablePart: {}, openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false },
            chooseConfigurationSTLArchive: { _ in }, chooseConfigurationFabricationPackage: { _ in }))
        window.contentView = host
        window.orderFrontRegardless()
        return (window, host)
    }

    @MainActor private func readyStory(_ controller: TimelineBuildStoryController) async throws -> TimelineBuildStoryController.Presentation {
        for _ in 0..<120 {
            if let shown = controller.presentation {
                switch shown.content {
                case .loading: break
                case .ready: return shown
                case .issue(let reason): throw ReadinessFailure(reason)
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw ReadinessFailure("Feature comparison did not finish.")
    }

    @MainActor private func captureIfRequested(_ host: NSHostingView<WorkspaceView>, document: SceneDocument) async throws {
        guard let output = ProcessInfo.processInfo.environment["MACCAD_TIMELINE_SCREENSHOT"] else { return }
        try await Task.sleep(for: .milliseconds(120))
        try await captureLiveViewportHost(host, document: document).write(to: URL(fileURLWithPath: output))
    }

    private struct ReadinessFailure: LocalizedError {
        let errorDescription: String?
        init(_ reason: String) { errorDescription = reason }
    }
}
