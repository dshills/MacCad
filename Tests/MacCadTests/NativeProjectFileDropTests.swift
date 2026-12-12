import AppKit
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore
import MacCadPersistence

final class NativeProjectFileDropTests: XCTestCase {
    @MainActor func testFinderPackageDropOpensEditableSiblingAndReusesAnOpenLocation() async throws {
        let folder = try temporaryFolder()
        let app = Application(documentRecoveryRoot: folder.appendingPathComponent("Recovery"))
        defer { for controller in app.mcpWindows { controller.window?.close() } }
        let working = try app.mcpNewWindow()
        let window = try XCTUnwrap(working.window as? MacCadWindow)
        window.appearance = NSAppearance(named: .darkAqua)
        let current = working.sceneDocument
        let source = try await makeStockHistory(size: Point2(32, 24), thickness: 5)
        await current.openCopy(source.history.current.package).value
        current.setUnits(.cm)
        await current.waitUntilIdle()
        XCTAssertTrue(current.dirty)
        XCTAssertTrue(current.canUndo)
        current.selectBody(source.stock.id)
        current.beginCommand(.transform)
        await current.previewCommand { $0.translation = ["5 mm", "0 mm", "0 mm"] }
        XCTAssertTrue(current.canApplyPreview, current.error ?? "")
        let draft = current.command
        let original = current.part.package.manifest
        let preview = try current.firstPreviewBody().scene.solid

        let incoming = try await makeStockHistory(size: Point2(20, 10), thickness: 4)
        let url = folder.appendingPathComponent("Bearing Plate.maccad")
        try await NativePackage.save(incoming.history.current.package, to: url)
        let drag = Drag(window: window)
        defer { drag.draggingPasteboard.releaseGlobally() }
        drag.write([url as NSURL])
        XCTAssertEqual(window.draggingEntered(drag), .copy)
        XCTAssertEqual(app.mcpWindows.count, 1)
        try await captureIfRequested(window, document: current)
        XCTAssertTrue(window.performDragOperation(drag))
        XCTAssertFalse(window.performDragOperation(drag), "A consumed drag must not open again.")
        drag.draggingSequenceNumber += 1
        XCTAssertEqual(window.draggingEntered(drag), .copy)
        XCTAssertTrue(window.performDragOperation(drag))
        XCTAssertEqual(app.mcpWindows.count, 2, "A second drop during opening must reuse the pending window.")
        let opened = try XCTUnwrap(app.mcpWindows.first { $0 !== working })
        let document = opened.sceneDocument
        await document.waitUntilIdle()
        XCTAssertEqual(document.url, NativeDocumentLocation(url).url)
        XCTAssertEqual(document.part.package.manifest.documentId, incoming.history.current.package.manifest.documentId)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 800, accuracy: 1e-6)
        XCTAssertEqual(current.part.package.manifest, original)
        XCTAssertTrue(current.dirty)
        XCTAssertEqual(current.command, draft)
        XCTAssertTrue(try current.firstPreviewBody().scene.solid === preview)

        drag.draggingSequenceNumber += 1
        XCTAssertEqual(window.draggingEntered(drag), .copy)
        XCTAssertTrue(window.performDragOperation(drag))
        XCTAssertEqual(app.mcpWindows.count, 2)
        XCTAssertTrue(app.mcpWindows.contains { $0 === opened })
        XCTAssertEqual(current.command, draft)
        current.cancelCommand()
        XCTAssertTrue(current.canUndo)
        current.undo()
        XCTAssertEqual(current.unit, .mm)

        document.editFeature(incoming.extrusion.id)
        await document.previewCommand { $0.amount = "6 mm" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.applyPreview()
        let edited = try document.firstBody()
        XCTAssertEqual(edited.id, incoming.stock.id)
        XCTAssertEqual(edited.scene.properties.volume, 1_200, accuracy: 1e-6)
        let saved = await document.savePart(to: url).value
        XCTAssertTrue(saved, document.error ?? "")
        let reopened = try await openDocument(at: url)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().version, edited.version)
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, 1_200, accuracy: 1e-6)
    }

    @MainActor func testFinderPackageDropRejectsMixedMultipleCancelledAndMalformedItemsWithoutReplacingWork() async throws {
        let folder = try temporaryFolder()
        let app = Application(documentRecoveryRoot: folder.appendingPathComponent("Recovery"))
        defer { for controller in app.mcpWindows { controller.window?.close() } }
        let working = try app.mcpNewWindow()
        let window = try XCTUnwrap(working.window as? MacCadWindow)
        let document = working.sceneDocument
        let source = try await makeStockHistory(thickness: 5)
        await document.openCopy(source.history.current.package).value
        let original = document.part.package.manifest
        let package = folder.appendingPathComponent("Plate.maccad")
        let malformed = folder.appendingPathComponent("Malformed.maccad", isDirectory: true)
        let wrongForm = folder.appendingPathComponent("Not a Package.maccad")
        try FileManager.default.createDirectory(at: malformed, withIntermediateDirectories: false)
        try Data("{".utf8).write(to: malformed.appendingPathComponent("manifest.json"))
        try Data("This is a regular file.".utf8).write(to: wrongForm)
        try await NativePackage.save(source.history.current.package, to: package)
        let drag = Drag(window: window)
        defer { drag.draggingPasteboard.releaseGlobally() }

        func libraryItem() -> NSPasteboardItem {
            let item = NSPasteboardItem()
            item.setString("Reusable Part", forType: PartLibraryWindow.entryDragType)
            return item
        }
        let step = folder.appendingPathComponent("External.step")
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/Remote.maccad"))
        let remoteFile = try XCTUnwrap(URL(string: "file://example.invalid/Remote.maccad"))
        let unsupported: [[NSPasteboardWriting]] = [
            [package as NSURL, malformed as NSURL], [package as NSURL, libraryItem()], [libraryItem()],
            [step as NSURL], [remote as NSURL], [remoteFile as NSURL],
        ]
        for items in unsupported {
            drag.write(items)
            XCTAssertTrue(window.draggingEntered(drag).isEmpty)
            XCTAssertFalse(window.performDragOperation(drag))
            XCTAssertEqual(app.mcpWindows.count, 1)
        }

        drag.write([package as NSURL])
        XCTAssertEqual(window.draggingEntered(drag), .copy)
        window.draggingExited(drag)
        XCTAssertFalse(window.performDragOperation(drag))
        XCTAssertEqual(window.draggingEntered(drag), .copy)
        drag.write([malformed as NSURL])
        XCTAssertFalse(window.performDragOperation(drag), "The dropped URL must match the current hover.")
        drag.write([package as NSURL])
        XCTAssertEqual(window.draggingEntered(drag), .copy)
        drag.draggingSequenceNumber += 1
        XCTAssertFalse(window.performDragOperation(drag), "An earlier drag session must not authorize a later one.")
        XCTAssertEqual(app.mcpWindows.count, 1)

        for invalidPackage in [malformed, wrongForm] {
            drag.write([invalidPackage as NSURL])
            XCTAssertEqual(window.draggingEntered(drag), .copy)
            XCTAssertTrue(window.performDragOperation(drag))
            let rejected = try XCTUnwrap(app.mcpWindows.first { $0 !== working })
            await rejected.sceneDocument.waitUntilIdle()
            XCTAssertNil(rejected.sceneDocument.url)
            XCTAssertNotNil(rejected.sceneDocument.error)
            XCTAssertTrue(rejected.sceneDocument.part.bodies.isEmpty)
            XCTAssertEqual(document.part.package.manifest, original)
            XCTAssertTrue(document.dirty)
            rejected.window?.close()
        }
        XCTAssertEqual(app.mcpWindows.count, 1)
    }

    @MainActor private func captureIfRequested(_ window: MacCadWindow, document: SceneDocument) async throws {
        guard ProcessInfo.processInfo.environment["MACCAD_PROJECT_DROP_SCREENSHOT"] == "1" else { return }
        try await Task.sleep(for: .milliseconds(150))
        let viewport = try XCTUnwrap(document.solidViewport)
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        viewport.update(increasedContrast: false, light: false)
        let bodies = document.visibleGeometry
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(bodies.map(\.scene.mesh))
        renderer.bodyAppearance.changedBodies = document.changedBodyIndices(in: bodies)
        let size = viewport.bounds.size
        let frame = try await renderer.captureViewport(width: Int(size.width.rounded()), height: Int(size.height.rounded()),
                                                       camera: document.camera, framing: nil, blueprintSplit: nil,
                                                       section: nil, clearColor: ViewportRenderer.background, contourWidth: 1)
        let slot = try XCTUnwrap(viewport.superview)
        let replacement = NSImageView(frame: viewport.frame)
        replacement.imageScaling = .scaleAxesIndependently
        replacement.image = NSImage(cgImage: frame, size: size)
        slot.addSubview(replacement, positioned: .above, relativeTo: viewport)
        viewport.isHidden = true
        defer { replacement.removeFromSuperview(); viewport.isHidden = false }
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let attachment = XCTAttachment(data: data, uniformTypeIdentifier: "public.png")
        attachment.name = "Finder package drop over an unsaved draft"
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private final class Drag: NSObject, NSDraggingInfo {
        let draggingPasteboard = NSPasteboard(name: .init("MacCadProjectDropTests-\(UUID().uuidString)"))
        weak var draggingDestinationWindow: NSWindow?
        let draggingSourceOperationMask: NSDragOperation = .copy
        let draggingLocation: NSPoint = .zero
        let draggedImageLocation: NSPoint = .zero
        let draggedImage: NSImage? = nil
        let draggingSource: Any? = nil
        var draggingSequenceNumber = 1
        var draggingFormation: NSDraggingFormation = .default
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 0
        let springLoadingHighlight: NSSpringLoadingHighlight = .none

        init(window: NSWindow) { draggingDestinationWindow = window }

        func write(_ objects: [NSPasteboardWriting]) {
            draggingPasteboard.clearContents()
            XCTAssertTrue(draggingPasteboard.writeObjects(objects))
        }

        func slideDraggedImage(to screenPoint: NSPoint) {}
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?, classes: [AnyClass],
                                    searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {}
    }
}
