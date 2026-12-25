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
    @MainActor private final class Log { var events = [String]() }

    @MainActor func testPingAndCancellationReachARunningCallWhileLaterCallsWait() async throws {
        let (lines, input) = AsyncStream.makeStream(of: Data?.self)
        let calls = Log(), replies = Log()
        let server = MCPServer(tools: [.init("slow", "Wait"), .init("quick", "Return")]) { name, _ in
            calls.events.append(name)
            if name == "slow" {
                input.yield(Data(#"{"jsonrpc":"2.0","id":"ping","method":"ping"}"#.utf8))
                do { try await Task.sleep(for: .seconds(10)) }
                catch { calls.events.append("cancelled"); throw error }
            }
            calls.events.append(name + " finished")
            return MCPServer.ToolResult(value: [:], pngs: [])
        }
        for line in [#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-11-25"}}"#,
                     #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#,
                     #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"slow"}}"#,
                     #"{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"quick"}}"#] {
            input.yield(Data(line.utf8))
        }
        await server.serve(lines) { message in
            let object = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any]
            let id = object?["id"].map { "\($0)" } ?? "none"
            replies.events.append(id)
            if id == "ping" {
                input.yield(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}"#.utf8))
                input.finish()
            }
            return true
        }
        XCTAssertEqual(calls.events, ["slow", "cancelled", "quick", "quick finished"])
        XCTAssertEqual(replies.events, ["0", "ping", "2"])
    }

    @MainActor func testBatchCancellationSkipsQueuedEditAndPreservesSiblingReplies() async throws {
        let (lines, input) = AsyncStream.makeStream(of: Data?.self)
        let calls = Log(), replies = Log()
        let server = MCPServer(tools: [.init("wait", "Wait"), .init("edit", "Mutate"), .init("read", "Read")]) { name, _ in
            calls.events.append(name)
            if name == "wait" {
                input.yield(Data(#"{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":"queued"}}"#.utf8))
                input.yield(Data(#"[{"jsonrpc":"2.0","method":"notifications/cancelled","params":{"requestId":1}}]"#.utf8))
                input.finish()
                do { try await Task.sleep(for: .seconds(3)) }
                catch { calls.events.append("cancelled"); throw error }
            }
            return MCPServer.ToolResult(value: [:], pngs: [])
        }
        _ = await server.respond(to: Data(#"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":"2025-03-26"}}"#.utf8))
        _ = await server.respond(to: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
        input.yield(Data(#"""
        [{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"wait"}},
         {"jsonrpc":"2.0","id":"queued","method":"tools/call","params":{"name":"edit"}},
         {"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"read"}}]
        """#.utf8))
        await server.serve(lines) { message in
            guard let items = try? JSONSerialization.jsonObject(with: message) as? [MCPServer.Object] else {
                XCTFail("Expected a batch response"); return false
            }
            for item in items { replies.events.append(String(describing: item["id"] ?? "missing")) }
            return true
        }
        XCTAssertEqual(calls.events, ["wait", "cancelled", "read"])
        XCTAssertEqual(replies.events, ["3"])
    }

    @MainActor func testBatchesAreAnsweredOnlyForTheVersionThatDefinesThem() async throws {
        for version in ["2025-03-26", "2025-11-25"] {
            let server = MCPServer(tools: []) { _, _ in throw MCPFailure("Unexpected tool call") }
            let hello = #"{"jsonrpc":"2.0","id":0,"method":"initialize","params":{"protocolVersion":""# + version + #""}}"#
            _ = await server.respond(to: Data(hello.utf8))
            _ = await server.respond(to: Data(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#.utf8))
            let batch = #"[{"jsonrpc":"2.0","id":1,"method":"ping"},{"jsonrpc":"2.0","method":"notifications/progress"},{"jsonrpc":"2.0","id":2,"method":"tools/list"}]"#
            let reply = await server.respond(to: Data(batch.utf8))
            let json = try JSONSerialization.jsonObject(with: XCTUnwrap(reply))
            if version == "2025-03-26" {
                let rows = try XCTUnwrap(json as? [[String: Any]])
                XCTAssertEqual(rows.map { $0["id"] as? Int }, [1, 2])
                XCTAssertTrue(rows.allSatisfy { $0["result"] != nil })
            } else {
                XCTAssertNotNil((json as? [String: Any])?["error"])
            }
        }
    }

    @MainActor func testUndrilledPlatesAndStaleDrawingRevisionsReturnErrors() async throws {
        let folder = try temporaryFolder()
        let app = Application(documentRecoveryRoot: folder)
        let server = MacCadMCP(application: app)
        let windows = try [app.mcpNewWindow(), app.mcpNewWindow()]
        defer { for window in windows { window.window?.close() } }
        var plates = [MCPServer.Object]()
        for window in windows {
            await window.sceneDocument.openTemplate(.parametricBox).value
            let part = window.sceneDocument.part
            let body = try XCTUnwrap(part.visibleAssembledBodies.first)
            plates.append(["document": window.automationID, "revision": Int(part.package.manifest.revision), "body": body.id.description])
        }
        func issue(_ name: String, _ arguments: MCPServer.Object) async -> String {
            do { _ = try await server.call("maccad_" + name, arguments); return "" }
            catch { return error.localizedDescription }
        }
        let pin: MCPServer.Object = ["group": 1, "pinDiameterMM": 5, "landInsideDiameterMM": 6, "landWidthMM": 1.5]
        let capture = await issue("capture_fixture", plates[0].merging(pin) { _, new in new })
        XCTAssertTrue(capture.contains("Choose a hole group"), capture)
        var other = plates[1]
        other["circle"] = 1
        let size: MCPServer.Object = ["circle": 1, "other": other, "clocking": "fixed", "outsideDiameterMM": 100,
                                      "boreDiameterMM": 52, "thicknessMM": 12, "minimumWebMM": 2]
        let adapter = await issue("design_adapter", plates[0].merging(size) { _, new in new })
        XCTAssertTrue(adapter.contains("Select one centered circle"), adapter)

        let output = folder.appendingPathComponent("Stale.pdf")
        let export: MCPServer.Object = ["action": "export", "path": output.path, "revision": Int(windows[0].sceneDocument.part.package.manifest.revision) + 1]
        let drawing = await issue("shop_drawing", plates[0].merging(export) { _, new in new })
        XCTAssertTrue(drawing.contains("Read the current revision"), drawing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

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
