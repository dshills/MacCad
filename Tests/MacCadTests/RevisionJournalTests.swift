import SwiftUI
import MacCadPersistence
import MacCadSketch
import XCTest
@testable import MacCadCore
@testable import MacCad

final class RevisionJournalTests: XCTestCase {
    /// HIST-27 / HIST-28. Exercise dispatch and attribution across real asynchronous edits.
    @MainActor func testIncrementalChangeAwarenessAndUndoBranch() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let window = try await app.mcpOpen(copyExample("01 First Plate"))
        defer { window.window?.close() }
        let client = MacCadMCP(application: app), doc = window.sceneDocument
        let handle = window.automationID, original = doc.part.package.manifest
        let body = try XCTUnwrap(original.bodies.first).id
        XCTAssertTrue(doc.revisionJournal.entries.isEmpty)
        let note = try doc.preserveIntent("Keep this seat", target: .init(body: body))
        XCTAssertEqual(doc.part.package.manifest, original)
        doc.setBodyAppearance(.brass, for: body)
        let brass = doc.part.package.manifest.revision
        _ = try await client.call("maccad_set_body", ["document": handle, "revision": brass,
                                                     "body": body.description, "appearance": "copper"])
        let copper = doc.part.package.manifest.revision
        doc.selectBody(body)
        let response = try await client.call("maccad_changes", ["document": handle, "sinceRevision": brass])
        _ = try response.serialized()
        XCTAssertEqual(response.value["gap"] as? Bool, false)
        XCTAssertEqual((response.value["selection"] as? [String: Any])?["body"] as? String, body.description)
        let delta = try XCTUnwrap(response.value["changes"] as? [[String: Any]])
        XCTAssertEqual(delta.count, 1)
        XCTAssertEqual(delta.first?["tool"] as? String, "maccad_set_body")
        XCTAssertEqual(doc.revisionJournal.entries.map(\.origin), ["human", "mcp"])
        XCTAssertEqual(doc.revisionJournal.entries.last?.details.first?.id, body)
        do {
            _ = try await client.call("maccad_preserve_intent", ["document": handle, "revision": copper,
                                                                 "action": "remove", "noteID": note.description])
            XCTFail("MCP removed a human instruction")
        } catch { XCTAssertEqual(doc.revisionJournal.notes.map(\.id), [note]) }

        _ = try await client.call("maccad_history", ["document": handle, "revision": copper, "action": "undo"])
        XCTAssertEqual(doc.revisionJournal.entries.last?.action, "undo")
        XCTAssertEqual(doc.revisionJournal.entries.last?.origin, "mcp")
        XCTAssertEqual(doc.bodyAppearance(for: body), .brass)
        XCTAssertTrue(doc.availableRevisions.contains(copper))
        let live = doc.part.package.manifest
        let pair = try await client.call("maccad_compare_revisions", ["document": handle, "revision": live.revision,
                                                                     "fromRevision": copper, "includeImages": true])
        XCTAssertEqual(pair.pngs.count, 2)
        let comparison = try XCTUnwrap(pair.value["comparison"] as? [String: Any])
        let changed = try XCTUnwrap(comparison["changes"] as? [[String: Any]])
        XCTAssertEqual(changed.first?["reasons"] as? [String], ["Finish"])
        XCTAssertEqual(doc.part.package.manifest, live)
        let store = DesignHistoryStore(root: try temporaryFolder())
        let parent = try await store.capture(doc.part.package, name: "Brass")
        let branch = try await store.capture(doc.retainedRevision(copper).package, name: "Copper", parent: parent.id)
        doc.setBodyAppearance(.steel, for: body)
        XCTAssertFalse(doc.canRedo)
        XCTAssertThrowsError(try doc.retainedRevision(copper))
        let saved = try await store.load(branch.id, in: original.documentId)
        XCTAssertEqual(saved.manifest.bodies.first?.appearance, .copper)
        XCTAssertEqual(doc.bodyAppearance(for: body), .steel)
        doc.undo(); doc.redo()
        XCTAssertEqual(doc.revisionJournal.entries.last?.action, "redo")
        XCTAssertEqual(doc.revisionJournal.entries.last?.origin, "human")
        try doc.forgetIntent(note)
        if ProcessInfo.processInfo.environment["MACCAD_GALILEO_CAPTURE"] == "1" { try await captureGalileo() }
    }

    @MainActor private func captureGalileo() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let window = try await app.mcpOpen(copyExample("383 Galileo Observatory Mount"))
        defer { window.window?.close() }
        let doc = window.sceneDocument, m = doc.part.package.manifest
        let barrel = try XCTUnwrap(m.bodies.first { $0.name.contains("Pier barrel") })
        let shells = m.bodies.filter { $0.appearance == barrel.appearance }.map(\.id)
        try doc.preserveIntent("Keep the pier diameter and the bolt pattern.", target: .init(body: barrel.id))
        doc.setBodyAppearance(.brass, for: try XCTUnwrap(m.bodies.first { $0.name.contains("Index band") }).id)
        let client = MacCadMCP(application: app)
        _ = try await client.call("maccad_set_body", ["document": window.automationID,
            "revision": doc.part.package.manifest.revision, "body": barrel.id.description,
            "additionalBodies": shells.filter { $0 != barrel.id }.map(\.description), "appearance": "cobaltMetallic"])
        XCTAssertEqual(doc.bodyAppearance(for: barrel.id), .cobaltMetallic)
        let size = CGSize(width: 1020, height: 710)
        let view = DesignHistorySheet(document: doc, store: DesignHistoryStore(root: try temporaryFolder()),
                                      changes: true, close: { _ in })
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: size), styleMask: .titled, backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setFrameOrigin(NSPoint(x: -23000, y: -23000))
        panel.orderBack(nil)
        defer { panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(3))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let output = repoRoot.appendingPathComponent("docs/screenshots/galileo-history.png")
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: output, options: .atomic)
    }

    /// HIST-27. A replacement parameter with a familiar name must never inherit a note.
    func testStableIntentAndExpiredCursor() throws {
        var original = PartManifest(occt: geometry.version)
        original.setParameters([try docParam("span", .length, "35 mm")])
        let id = try XCTUnwrap(original.parameterIdentity(named: "span"))
        var journal = RevisionJournal()
        let target = RevisionJournal.Target(parameterID: id)
        _ = try journal.add("Keep the bracket clear", target: target, in: original)
        XCTAssertThrowsError(try journal.add("  ", target: target, in: original))
        var changed = original
        try changed.renameParameter("span", to: "clearance")
        try changed.setParameterLocked("clearance", locked: true)
        changed.revision += 1
        journal.record(original, changed, action: "edit")
        XCTAssertEqual(target.title(in: changed), "clearance")
        let detail = try XCTUnwrap(journal.entries.last?.details.first)
        XCTAssertEqual(detail.id, id)
        XCTAssertTrue(detail.after?.contains("locked") == true)
        changed.setParameters([])
        changed.setParameters([try docParam("clearance", .length, "30 mm")])
        XCTAssertNil(target.title(in: changed))
        XCTAssertThrowsError(try journal.add("New", target: target, in: changed))
        for _ in 0..<129 {
            let before = changed
            changed.revision += 1
            journal.record(before, changed, action: "edit")
        }
        XCTAssertEqual(journal.entries.count, 128)
        XCTAssertTrue(try journal.changes(since: original.revision, current: changed.revision).gap)
        XCTAssertFalse(try journal.changes(since: changed.revision - 128, current: changed.revision).gap)
        XCTAssertTrue(try journal.changes(since: changed.revision, current: changed.revision).rows.isEmpty)
        XCTAssertThrowsError(try journal.changes(since: changed.revision + 1, current: changed.revision))
    }
}
