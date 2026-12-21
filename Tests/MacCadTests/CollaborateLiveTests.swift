import AppKit
import MacCadCore
import XCTest
@testable import MacCad

final class CollaborateLiveTests: XCTestCase {
    // SCOPE-03, HIST-03. Local view changes have no model history and no network round trip.
    @MainActor func testLocalControlsAndStudioProposalLeaveRigIntact() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let (window, view) = try hostViewport(doc)
        defer { window.close() }
        doc.toggleStudio()
        let original = try XCTUnwrap(doc.effectiveStudioSettings)
        let session = Collaboration(document: doc)
        doc.collaboration = session
        let draft = CollaborateDraft(document: doc, collaboration: session, useEditorSelection: false)
        let revision = doc.part.package.manifest.revision
        draft.setLight(LiveLight(warmth: -28, exposureEV: 0.4))
        let baseline = doc.liveLight
        XCTAssertEqual(baseline, LiveLight(warmth: -28, exposureEV: 0.4))
        XCTAssertTrue(session.requests.isEmpty)
        let displayed = try XCTUnwrap(doc.viewportLighting(light: false, increasedContrast: false))
        XCTAssertNotEqual(displayed.keyFilter, original.keyFilter)
        XCTAssertEqual(displayed.focalLengthMM, original.focalLengthMM)
        view.update(increasedContrast: false, light: false)
        _ = try draft.freeze()
        try await draft.mark(.init(kind: .tap, points: [CGPoint(x: 0.5, y: 0.5)]))
        XCTAssertTrue(session.requests.isEmpty, "SCOPE-03: pointing supplies context only")
        let request = try session.send(pinID: XCTUnwrap(session.pointerID),
                                       text: "What about a cooler tone on this?", operationID: "client-tone")
        try session.acknowledge(request.id)
        let progress = try session.reportProgress(request.id, text: "Comparing the light")
        XCTAssertEqual(progress.state, .seen)
        XCTAssertEqual(progress.summary, "Comparing the light")
        let server = MacCadMCP(application: Application())
        let proposal = try await session.propose(request.id, revision: revision, steps: [], warmth: -80,
                                                 operationID: "colder", server: server)
        XCTAssertEqual(doc.liveLight.warmth, -80)
        session.showLighting(false)
        XCTAssertEqual(doc.liveLight, baseline)
        session.showLighting(true)
        session.paused = true
        XCTAssertEqual(doc.liveLight, baseline)
        XCTAssertThrowsError(try session.accept(XCTUnwrap(proposal.proposalID)))
        session.paused = false
        let next = try await session.propose(request.id, revision: revision, steps: [], lighting: .midnight,
                                             operationID: "studio", server: server)
        session.showLighting(false)
        try session.accept(XCTUnwrap(next.proposalID))
        XCTAssertLessThan(doc.liveLight.warmth, baseline.warmth)
        draft.setLight(.init())
        XCTAssertEqual(doc.viewportLighting(light: false, increasedContrast: false), original)
        XCTAssertEqual(doc.studioSettings, original)
        XCTAssertEqual(doc.part.package.manifest.revision, revision)
    }

    // UI-25, HIST-06. A swatch only edits a render copy until the designer applies it.
    @MainActor func testFinishPreviewIsLocalCancelableAndUndoable() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        await doc.openTemplate(.parametricBox).value
        let (window, view) = try hostViewport(doc)
        defer { window.close() }
        view.update(increasedContrast: false, light: false)
        let session = Collaboration(document: doc)
        doc.collaboration = session
        let draft = CollaborateDraft(document: doc, collaboration: session, useEditorSelection: false)
        let original = doc.part.package.manifest.bodies
        let frame = try draft.freeze()
        try await draft.mark(.init(kind: .tap, points: [CGPoint(x: 0.5, y: 0.5)]))
        let hit = try XCTUnwrap(draft.confirmed.first)
        XCTAssertNotNil(frame.dimensions(of: hit))
        draft.previewFinish(.brass)
        XCTAssertEqual(draft.finish, .brass)
        draft.previewFinish(.copper)
        draft.previewFinish(nil)
        XCTAssertNil(draft.finish)
        XCTAssertThrowsError(try draft.applyFinish())
        draft.previewFinish(.turnedBrass)
        for _ in 0..<150 where !draft.finishReady { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(doc.part.package.manifest.bodies, original)
        XCTAssertTrue(session.requests.isEmpty)
        try draft.applyFinish()
        XCTAssertEqual(doc.bodyAppearance(for: hit.bodyID), .turnedBrass)
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.bodies, original)
    }
}

extension CollaborateLiveTests {
    // SCOPE-03, HIST-04. No Send is needed. A cleared pointer cannot be
    // rediscovered from either the editor selection or the pin history.
    @MainActor func testPointerHandoffAndViewScope() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let window = try app.mcpNewWindow()
        let doc = window.sceneDocument, client = MacCadMCP(application: app)
        defer { window.window?.close() }
        await doc.openTemplate(.parametricBox).value
        let (host, view) = try hostViewport(doc)
        defer { host.close() }
        view.update(increasedContrast: false, light: false)
        let session = Collaboration(document: doc, following: true)
        doc.collaboration = session
        let draft = CollaborateDraft(document: doc, collaboration: session, useEditorSelection: false)
        draft.writeInProgress = { true }
        XCTAssertThrowsError(try draft.startPointing())
        XCTAssertTrue(session.following)
        draft.writeInProgress = { false }
        try draft.startPointing()
        XCTAssertFalse(session.following)
        let frame = try draft.freeze()
        let tap = CollaborationFrame.Mark(kind: .tap, points: [.init(x: 0.5, y: 0.5)])
        try await draft.mark(tap)
        let first = try XCTUnwrap(session.pointer)
        let reading = try await client.call("maccad_get_pointer", ["document": window.automationID, "includeImage": true])
        XCTAssertEqual(reading.value["pinID"] as? String, first.id)
        XCTAssertEqual(reading.pngs.count, 1)
        XCTAssertEqual(session.readMarkID, first.id)
        XCTAssertTrue(session.requests.isEmpty)
        try await draft.mark(tap)
        XCTAssertEqual(session.pointer?.marks.count, 1)
        XCTAssertNotEqual(first.id, session.pointer?.id)
        try await draft.mark(tap, adding: true)
        XCTAssertEqual(session.pointer?.marks.count, 2)
        // A broad circle replaces even additive selection. It has an image but no edit token.
        draft.addToSelection = true
        try await draft.mark(.init(kind: .circle, points: [
            .zero, .init(x: 1, y: 0), .init(x: 1, y: 1), .init(x: 0, y: 1)
        ]), adding: true)
        let region = try await client.call("maccad_get_pointer", ["document": window.automationID, "includeImage": true])
        XCTAssertEqual(region.value["state"] as? String, "area")
        XCTAssertNil(region.value["pinID"])
        XCTAssertEqual((region.value["targets"] as? [MCPServer.Object])?.count, 0)
        XCTAssertEqual(region.pngs.count, 1)
        XCTAssertNil(draft.pin)
        XCTAssertTrue(draft.confirmed.isEmpty)
        XCTAssertThrowsError(try session.send(pinID: first.id, text: "Edit this", operationID: "old-pin"))
        let areaID = try XCTUnwrap(region.value["areaID"] as? String)
        XCTAssertThrowsError(try session.send(pinID: areaID, text: "Edit this", operationID: "area"))
        XCTAssertEqual(session.readMarkID, areaID)
        XCTAssertTrue(session.requests.isEmpty)
        draft.toggle(0)
        XCTAssertEqual(session.pointer?.targets.count, 1)
        XCTAssertNil(session.area)
        draft.toggle(0)
        XCTAssertNotNil(session.area)
        XCTAssertNil(session.pointer)
        draft.reset()
        XCTAssertNil(session.area)
        XCTAssertNil(session.pointer)
        let empty = try await client.call("maccad_get_pointer", ["document": window.automationID])
        XCTAssertEqual(empty.value["state"] as? String, "empty")
        XCTAssertNil(empty.value["pinID"])
        let request = try session.viewRequest(text: "Cooler", operationID: "no-pin")
        try session.acknowledge(request.id)
        let body = try XCTUnwrap(first.targets.first?.bodyID)
        do {
            _ = try await session.propose(request.id, revision: frame.revision,
                steps: [["command": "set_body", "arguments": ["body": body.description, "appearance": "brass"]]],
                operationID: "bypass", server: client)
            XCTFail("View scope granted a body edit")
        } catch { XCTAssertTrue(error.localizedDescription.contains("only preview lighting")) }
        let preview = try await session.propose(request.id, revision: frame.revision, steps: [], warmth: -40,
                                                operationID: "cooler", server: client)
        XCTAssertEqual(doc.liveLight.warmth, -40)
        try session.dismiss(request.id)
        XCTAssertEqual(doc.liveLight, LiveLight())
        XCTAssertThrowsError(try session.accept(XCTUnwrap(preview.proposalID)))
        XCTAssertEqual(frame.revision, doc.part.package.manifest.revision)
        try session.resumeFollowing()
        XCTAssertTrue(session.following)
    }
}
