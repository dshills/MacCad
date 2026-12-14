import AppKit
import MacCadCore
import PDFKit
import SwiftUI
import XCTest
@testable import MacCad

final class AssemblyDrawingTests: XCTestCase {
    @MainActor
    func testCapellaSectionTracksJointAndPersistsDetail() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let url = try temporaryFolder().appendingPathComponent("Capella.maccad")
        try FileManager.default.copyItem(at: root.appendingPathComponent("Examples/217 Capella Bearing Carrier.maccad"), to: url)
        let document = try await openDocument(at: url)
        defer { document.cancelOperations() }
        let previous = try XCTUnwrap(document.part.package.manifest.assemblyDrawing)
        XCTAssertEqual(previous.detailBodyID, document.part.package.manifest.bodies.first { $0.name == "East screw" }?.id)
        if let folder = ProcessInfo.processInfo.environment["MACCAD_ASSEMBLY_SHOT"] {
            try await capture(document, to: URL(fileURLWithPath: folder))
        }
        var layout = previous
        layout.offsets["height"] = 3
        XCTAssertTrue(document.saveAssemblyDrawing(layout), document.error ?? "")
        document.undo()
        XCTAssertEqual(document.part.package.manifest.assemblyDrawing, previous)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.assemblyDrawing, layout)
        let saved = await document.savePart(to: url).value
        XCTAssertTrue(saved, document.error ?? "")
        let reopened = try await openDocument(at: url)
        defer { reopened.cancelOperations() }
        let restored = try XCTUnwrap(reopened.part.package.manifest.assemblyDrawing)
        XCTAssertEqual(restored, layout)
        let drawing = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: restored)
        XCTAssertEqual(drawing.items.count, 9)
        XCTAssertEqual(drawing.items.filter { $0.cut != nil }.count, 9)
        XCTAssertEqual(drawing.size.x, 84, accuracy: 0.001)
        let pdf = try drawing.render(restored, title: "Test")
        let sheets = try XCTUnwrap(PDFDocument(data: pdf.data))
        XCTAssertEqual(sheets.pageCount, 5)
        for (index, label) in ["General arrangement", "Section", "East screw", "Component register", try XCTUnwrap(layout.revisions.last).change].enumerated() {
            let text = try XCTUnwrap(sheets.page(at: index)?.string)
            XCTAssertTrue(text.contains(label), text)
            XCTAssertTrue(text.contains(restored.number))
        }
        var joints = reopened.part.package.manifest.assemblyJoints
        let lift = try XCTUnwrap(joints.firstIndex { $0.name == "Index lift" })
        joints[lift] = try joints[lift].withPosition(2)
        reopened.beginAssemblyMotion()
        reopened.previewAssemblyMotion(joints)
        await reopened.waitUntilIdle()
        XCTAssertTrue(reopened.canApplyAssemblyMotion(joints), reopened.error ?? "")
        reopened.applyAssemblyMotion()
        await reopened.waitUntilIdle()
        XCTAssertEqual(reopened.part.package.manifest.assemblyDrawing, restored)
        let moved = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: restored, reusing: drawing)
        let before = try XCTUnwrap(drawing.items.first { $0.name == "Index ring" })
        let after = try XCTUnwrap(moved.items.first { $0.id == before.id })
        XCTAssertEqual(after.center.z + moved.origin.z - before.center.z - drawing.origin.z, 2, accuracy: 0.0001)
        XCTAssertNotEqual(moved.views[.front], drawing.views[.front])
        XCTAssertNotEqual(moved.revision, drawing.revision)
        let updated = try XCTUnwrap(PDFDocument(data: moved.render(restored, title: "Updated").data))
        let register = try XCTUnwrap(updated.page(at: 3)?.string)
        XCTAssertTrue(register.contains("12.3"), register)
        XCTAssertFalse(try XCTUnwrap(sheets.page(at: 3)?.string).contains("12.3"))
        var log = restored
        log.revisions = (1...21).map { index in
            var entry = layout.revisions[0]
            entry.code = "R\(index)"
            return entry
        }
        let paged = try XCTUnwrap(PDFDocument(data: moved.render(log, title: "Continued").data))
        XCTAssertEqual(paged.pageCount, 6)
        XCTAssertTrue(try XCTUnwrap(paged.page(at: 5)?.string).contains("R21"))
        var miss = restored
        miss.axis = .x
        let transverse = try await AssemblyDrawing.prepare(for: reopened.part, geometry: reopened.geometry, settings: miss, reusing: moved)
        XCTAssertThrowsError(try transverse.render(miss, title: "Missing screw"))
        miss.detailBodyID = nil
        miss.revisions = []
        XCTAssertEqual(PDFDocument(data: try transverse.render(miss, title: "Cross section").data)?.pageCount, 3)
    }

    func testRejectsUnsafeOffsetsAndDuplicateRevisions() throws {
        var layout = AssemblyDrawingSettings()
        layout.offsets["width"] = 7
        XCTAssertThrowsError(try layout.validate())
        layout.offsets = [:]
        var row = AssemblyDrawingSettings.Revision()
        row.code = "A"
        row.date = "2026-12-14"
        row.author = "QA"
        row.change = "First issue"
        layout.revisions = [row]
        row.code = " a "
        layout.revisions.append(row)
        XCTAssertThrowsError(try layout.validate())
    }

    @MainActor
    private func capture(_ document: SceneDocument, to folder: URL) async throws {
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1460, height: 900),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let host = NSHostingView(rootView: AssemblyDrawingPanel(document: document).background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        defer { window.orderOut(nil); window.contentView = nil }
        try await Task.sleep(for: .seconds(2))
        host.layoutSubtreeIfNeeded()
        // PDFKit draws tiles outside cacheDisplay. Use the current native page for that layer.
        func findPDF(_ view: NSView) -> PDFView? {
            if let pdf = view as? PDFView { return pdf }
            for child in view.subviews {
                if let pdf = findPDF(child) { return pdf }
            }
            return nil
        }
        let viewer = try XCTUnwrap(findPDF(host))
        let page = try XCTUnwrap(viewer.document?.page(at: 1))
        viewer.go(to: page)
        try await Task.sleep(for: .milliseconds(250))
        let slot = try XCTUnwrap(viewer.superview)
        let frame = NSImageView(frame: viewer.convert(viewer.convert(page.bounds(for: .mediaBox), from: page), to: slot))
        frame.imageScaling = .scaleAxesIndependently
        frame.image = page.thumbnail(of: CGSize(width: 3000, height: 2100), for: .mediaBox)
        slot.addSubview(frame, positioned: .above, relativeTo: viewer)
        defer { frame.removeFromSuperview() }
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("panel.png"))
    }
}
