import XCTest
@testable import MacCad

final class CollaborationTransportTests: XCTestCase {
    @MainActor func testQueueRequiresInitializationOptInAndExactResource() async throws {
        typealias Object = MCPServer.Object
        let uri = "maccad://collaborate/requests"
        for enabled in [false, true] {
            let server = MCPServer(tools: []) { _, _ in throw MCPFailure("Unexpected tool call") }
            var cursor = 4
            if enabled { server.requestSnapshot = { [["document": "d1", "cursor": cursor]] } }
            func rpc(_ name: String, _ parameters: Object = [:]) async throws -> Object {
                let request: Object = ["jsonrpc": "2.0", "method": name, "id": 1, "params": parameters]
                let reply = await server.respond(to: try JSONSerialization.data(withJSONObject: request))
                return try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(reply)) as? Object)
            }
            let early = try await rpc("resources/subscribe", ["uri": uri])
            XCTAssertNotNil(early["error"])
            let hello = try await rpc("initialize", ["protocolVersion": "2025-11-25"])
            let caps = (hello["result"] as? Object)?["capabilities"] as? Object
            XCTAssertEqual(caps?["resources"] != nil, enabled)
            _ = await server.respond(to: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
            let listing = try await rpc("resources/list")
            XCTAssertEqual(listing["result"] != nil, enabled)
            let unknown = try await rpc("resources/read", ["uri": uri + "/other"])
            XCTAssertNotNil(unknown["error"])
            for method in ["resources/subscribe", "resources/subscribe", "resources/unsubscribe"] {
                let reply = try await rpc(method, ["uri": uri])
                XCTAssertEqual(reply["result"] != nil, enabled)
            }
            cursor += 1
            let read = try await rpc("resources/read", ["uri": uri])
            guard enabled else { XCTAssertNotNil(read["error"]); continue }
            let rows = (read["result"] as? Object)?["contents"] as? [Object]
            let json = try XCTUnwrap(rows?.first?["text"] as? String)
            let queue = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [Object]]
            XCTAssertEqual(queue?["documents"]?.first?["cursor"] as? Int, 5)
        }
    }
}

extension CollaborationTransportTests {
    @MainActor func testInteractiveSelectionRemainsPinnedAndDispatchRejectsBypasses() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let server = MacCadMCP(application: app)
        let window = try app.mcpNewWindow()
        let document = window.sceneDocument
        defer { window.window?.close() }
        await document.openTemplate(.parametricBox).value
        let plain = try await server.call("maccad_list_documents", [:])
        XCTAssertNil(plain.value["pendingRequests"])

        let hosted = try hostViewport(document)
        defer { hosted.window.close() }
        hosted.viewport.update(increasedContrast: false, light: false)
        let session = Collaboration(document: document, following: true)
        document.collaboration = session
        let panel = MCPPreviewPanel(document: document, collaboration: session, useEditorSelection: true)
        defer { panel.close() }
        let body = try XCTUnwrap(document.part.visibleAssembledBodies.first)
        document.picks = [.init(kind: .body, version: body.version, key: "")]
        XCTAssertTrue(session.following)
        try panel.draft.pinSelection()
        XCTAssertFalse(session.following)
        XCTAssertThrowsError(try session.resumeFollowing())
        let pin = try XCTUnwrap(panel.draft.pin)
        document.picks = []
        document.camera.angles.x += 0.5
        let handle = window.automationID
        let queued = try await server.call("maccad_request_from_selection",
            ["document": handle, "pinID": pin.id, "text": "Will it fit?", "operationID": "chat"])
        XCTAssertEqual(queued.value["document"] as? String, handle)
        XCTAssertEqual(session.requests.first?.targetIDs, [body.id])
        let all = try await server.call("maccad_list_documents", [:])
        XCTAssertEqual(all.value["pendingRequests"] as? Int, 1)
        for tool in ["set_body", "preview_workflow", "apply_plan", "history", "close_document"] {
            do {
                _ = try await server.call("maccad_" + tool, ["document": handle])
                XCTFail("Unbound write passed through: \(tool)")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("designer") || error.localizedDescription.contains("Direct changes"),
                              error.localizedDescription)
            }
        }
        panel.close()
        XCTAssertTrue(session.paused)
        let queue = try await server.call("maccad_list_requests", ["document": handle])
        XCTAssertEqual(queue.value["paused"] as? Bool, true)
    }
}
