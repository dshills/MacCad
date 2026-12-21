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
