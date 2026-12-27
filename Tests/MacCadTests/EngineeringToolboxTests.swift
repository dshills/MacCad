import MacCadCore
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad

final class EngineeringToolboxTests: XCTestCase {
    /// UI-38. Every native destination resolves to an installed menu command.
    @MainActor func testNativeDestinationsAndConstrainedCatalog() throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let entries = EngineeringToolbox.entries(in: doc)
        let tools = Set(MacCadMCP.tools.map(\.name))
        XCTAssertEqual(Set(entries.map(\.group)), Set(EngineeringToolbox.Group.allCases))
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        XCTAssertEqual(entries.first?.id, "sketch")
        for row in entries {
            XCTAssertNotNil(EngineeringToolbox.item(row, in: NSApp.mainMenu)?.action, row.title)
            XCTAssertTrue(Set(row.tools).isSubset(of: tools), row.title)
            XCTAssertEqual(row.ready, row.reason == nil, row.title)
        }
        let conflict = try XCTUnwrap(entries.first { $0.id == "interference" })
        XCTAssertFalse(conflict.ready)
        XCTAssertTrue(conflict.matches("COLLISION clearance"))
        let inspect = Set(MacCadMCP.catalog([.inspect]).map(\.name))
        let restricted = EngineeringToolbox.entries(in: doc, allowed: inspect)
        XCTAssertFalse(restricted.isEmpty)
        XCTAssertFalse(restricted.contains { $0.id == "sketch" })
        XCTAssertTrue(Set(restricted.flatMap(\.tools)).isSubset(of: inspect))
    }

    /// UI-38. Selection changes the suggested workflow, never the model.
    @MainActor func testMCPDiscoveryWithSelectedBody() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let window = try await app.mcpOpen(copyExample("01 First Plate"))
        defer { window.window?.close() }
        let client = MacCadMCP(application: app), doc = window.sceneDocument
        let original = doc.part.package.manifest
        doc.selectBody(try XCTUnwrap(original.bodies.first).id)
        let result = try await client.call("maccad_engineering_toolbox",
            ["document": window.automationID, "group": "check", "readyOnly": true, "search": "tolerance"])
        _ = try result.serialized()
        XCTAssertEqual(result.value["recommended"] as? String, "precision")
        let rows = try XCTUnwrap(result.value["entries"] as? [[String: Any]])
        XCTAssertTrue(rows.allSatisfy { $0["ready"] as? Bool == true && $0["group"] as? String == "check" })
        XCTAssertTrue((rows.first?["tools"] as? [String])?.contains("maccad_precision") == true)
        XCTAssertEqual(doc.part.package.manifest, original)
        if ProcessInfo.processInfo.environment["MACCAD_GALILEO_CAPTURE"] == "1" { try await captureGalileo() }
    }

    @MainActor private func captureGalileo() async throws {
        let (document, _) = try await openExampleDocument("383 Galileo Observatory Mount")
        defer { document.cancelOperations() }
        let barrel = try XCTUnwrap(document.part.package.manifest.bodies.first { $0.name.contains("Pier barrel") })
        document.selectBody(barrel.id)
        let body = try XCTUnwrap(document.part.assembledBodies.first { $0.id == barrel.id })
        let inspection = PrecisionInspection.Catalog(body.scene.mesh)
        XCTAssertTrue(inspection.rims.contains { abs(($0.diameterMM ?? 0) - 148) < 0.001 })
        let size = CGSize(width: 920, height: 615)
        let sheet = EngineeringToolboxSheet(document: document, close: { nil })
        let host = NSHostingView(rootView: sheet.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setFrameOrigin(NSPoint(x: -23000, y: -23000))
        panel.orderBack(nil)
        defer { panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let output = repoRoot.appendingPathComponent("docs/screenshots/galileo-toolbox.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: output, options: .atomic)
    }
}
