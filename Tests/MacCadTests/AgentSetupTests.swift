import AppKit
import XCTest
@testable import MacCad

// UI-37, SCOPE-03. Always use a disposable client home, including for the native pane.
final class AgentSetupTests: XCTestCase {
    private let preview = AgentSetup(executable: "/Applications/MacCad.app/Contents/MacOS/MacCad", profile: .preview)

    @MainActor func testAgentsPane() async throws {
        let home = try temporaryFolder()
        let file = try XCTUnwrap(AgentSetup.Client.antigravity.configuration(in: home))
        let setup = AgentSetup(executable: try XCTUnwrap(Bundle.main.executableURL).path, profile: .preview)
        let defaults = try XCTUnwrap(UserDefaults(suiteName: UUID().uuidString))
        let controller = WorkspaceSettingsController(agentHome: home, defaults: defaults) { nil }
        let window = try XCTUnwrap(controller.window)
        let host = try XCTUnwrap(window.contentView)
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        defer { window.orderOut(nil); controller.close() }
        let output = ProcessInfo.processInfo.environment["MACCAD_AGENT_SHOT"]
        if let output {
            try await Task.sleep(for: .milliseconds(300))
            try host.writePNG(toPath: output + "-workspace.png")
        }
        controller.options.showsAgents = true
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertGreaterThanOrEqual(host.bounds.height + 1, host.fittingSize.height)
        if let output { try host.writePNG(toPath: output + ".png") }
        try setup.connect(at: file, replacing: .missing)
        let original = try Data(contentsOf: file)
        window.appearance = NSAppearance(named: .aqua)
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(try Data(contentsOf: file), original)
        if let output { try host.writePNG(toPath: output + "-light.png") }
    }
}

extension AgentSetupTests {
    func testModesMatchTheServerAndAllInstallers() throws {
        let executable = "/Users/Davin's Mac/$(date)/MacCad+App"
        for profile in AgentSetup.Profile.allCases {
            let setup = AgentSetup(executable: executable, profile: profile)
            let args = profile.arguments
            XCTAssertEqual(args.first, "--mcp")
            let expected: MCPMode = profile == .headless ? .headless : profile == .interactive ? .interactive : .preview
            XCTAssertEqual(try MCPMode.parse(args), expected)
            XCTAssertEqual(args.contains("--mcp-review"), profile == .review)
            let suffix = #"'/Users/Davin'\''s Mac/$(date)/MacCad+App' "# + args.joined(separator: " ")
            XCTAssertEqual(setup.command(for: .codex), "codex mcp add maccad -- " + suffix)
            XCTAssertEqual(setup.command(for: .claudeCode), "claude mcp add --scope user maccad -- " + suffix)
            let url = try setup.cursorLink()
            XCTAssertEqual(url.scheme, "cursor")
            XCTAssertEqual(url.host, "anysphere.cursor-deeplink")
            XCTAssertEqual(url.path, "/mcp/install")
            XCTAssertFalse(url.absoluteString.contains("+"))
            let query = try XCTUnwrap(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
            XCTAssertEqual(query.first?.value, "maccad")
            let encoded = try XCTUnwrap(query.first { $0.name == "config" }?.value)
            let data = try XCTUnwrap(Data(base64Encoded: encoded))
            let entry = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? NSDictionary)
            XCTAssertEqual(entry["command"] as? String, executable)
            XCTAssertEqual(entry["args"] as? [String], args)
            let json = try JSONSerialization.jsonObject(with: Data(setup.settings().utf8)) as? NSDictionary
            XCTAssertEqual(json, ["mcpServers": ["maccad": entry]] as NSDictionary)
        }
    }

    func testCreateUpdateAndRepeatPreserveMacPolyAndBackups() throws {
        let home = try temporaryFolder()
        let file = try XCTUnwrap(AgentSetup.Client.antigravity.configuration(in: home))
        XCTAssertEqual(file.path, home.path + "/.gemini/config/mcp_config.json")
        XCTAssertEqual(try preview.status(at: file), .missing)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.deletingLastPathComponent().path))
        XCTAssertNil(try preview.connect(at: file, replacing: .missing))
        func permissions(_ url: URL) throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
        }
        XCTAssertEqual(try permissions(file), 0o600)
        let source = Data(#"{"mcpServers":{"macpoly":{"command":"macpoly","args":["mcp","--live"]},"maccad":{"command":"old","timeoutSeconds":300}},"preferences":{"x":true}}"#.utf8)
        try source.write(to: file)
        let backup = try XCTUnwrap(preview.connect(at: file, replacing: .custom))
        XCTAssertEqual(try Data(contentsOf: backup), source)
        XCTAssertEqual(try permissions(backup), 0o600)
        XCTAssertEqual(try permissions(file), 0o600)
        let result = try Data(contentsOf: file)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: result) as? [String: Any])
        let servers = try XCTUnwrap(json["mcpServers"] as? [String: NSDictionary])
        XCTAssertEqual(servers["macpoly"], ["command": "macpoly", "args": ["mcp", "--live"]] as NSDictionary)
        XCTAssertEqual(servers["maccad"]?["timeoutSeconds"] as? Int, 300)
        XCTAssertEqual(json["preferences"] as? [String: Bool], ["x": true])
        XCTAssertEqual(try preview.status(at: file), .configured(.preview))
        XCTAssertNil(try preview.connect(at: file, replacing: .configured(.preview)))
        let review = AgentSetup(executable: preview.executable, profile: .review)
        let second = try XCTUnwrap(review.connect(at: file, replacing: .configured(.preview)))
        XCTAssertEqual(second.lastPathComponent, "mcp_config.json.before-maccad-2")
        XCTAssertEqual(try Data(contentsOf: second), result)
        XCTAssertEqual(try Data(contentsOf: backup), source)
        XCTAssertEqual(try review.status(at: file), .configured(.review))
    }

    func testBlankLinkedClaudeSettingsStayLinked() throws {
        let home = try temporaryFolder()
        let file = try XCTUnwrap(AgentSetup.Client.claude.configuration(in: home))
        XCTAssertEqual(file.path, home.path + "/Library/Application Support/Claude/claude_desktop_config.json")
        let target = home.appending(path: "shared.json")
        try Data(" \n\t".utf8).write(to: target)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        let backup = try XCTUnwrap(preview.connect(at: file, replacing: .missing))
        XCTAssertEqual(try Data(contentsOf: backup), Data(" \n\t".utf8))
        XCTAssertEqual(try preview.status(at: target), .configured(.preview))
        XCTAssertTrue(try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    }

    func testInvalidDisabledOrChangedSettingsRemainUntouched() throws {
        let home = try temporaryFolder(), file = home.appending(path: "test.json")
        for source in ["{", "[]", #"{"mcpServers":[]}"#, #"{"mcpServers":{"maccad":{"serverUrl":"https://example.com"}}}"#,
                       #"{"mcpServers":{"maccad":{"command":"old","disabled":true}}}"#,
                       #"{"mcpServers":{"maccad":{"command":"another"}}}"#] {
            let bytes = Data(source.utf8)
            try bytes.write(to: file)
            XCTAssertThrowsError(try preview.connect(at: file, replacing: .missing))
            XCTAssertEqual(try Data(contentsOf: file), bytes)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: home.path), ["test.json"])
    }
}

// UI-37. A label identifies the connected client, never a document author or a permission.
extension AgentSetupTests {
    @MainActor func testControllerComesFromTheAcceptedHandshakeOnly() async throws {
        let server = MCPServer(tools: []) { _, _ in throw MCPFailure("Unexpected tool call") }
        var labels: [String] = []
        server.onInitialize = { labels.append($0.name) }
        func initialize(_ params: [String: Any]) async throws {
            let hello: [String: Any] = ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": params]
            _ = await server.respond(to: try JSONSerialization.data(withJSONObject: hello))
        }
        try await initialize(["clientInfo": ["name": "Ignored"]])
        XCTAssertTrue(labels.isEmpty)
        try await initialize(["protocolVersion": "2025-11-25", "clientInfo": ["title": "  Claude\n\u{202e}  Code ", "name": "cli"]])
        try await initialize(["protocolVersion": "2025-11-25", "clientInfo": ["name": "Replacement"]])
        XCTAssertEqual(labels, ["Claude Code"])
        XCTAssertEqual(MCPClientIdentity(clientInfo: ["title": "  ", "name": "Codex"]).name, "Codex")
        XCTAssertEqual(MCPClientIdentity(clientInfo: nil).name, "Unknown client")
        XCTAssertEqual(MCPClientIdentity(clientInfo: ["name": String(repeating: "a", count: 500)]).name.count, 96)
    }

    @MainActor func testClientBadgeFollowsWindowsAndClearsOnDisconnect() async throws {
        let output = ProcessInfo.processInfo.environment["MACCAD_AGENT_SHOT"]
        let doc = try makeDocument()
        if output != nil {
            await doc.openPart(try copyExample("213 Denebola Spoked Drive")).value
            XCTAssertNil(doc.error)
        }
        let controller = DocumentWindow(document: doc, openSTEP: {}, exportToFile: { _ in }, save: { nil }, attachWorkspace: true)
        let window = try XCTUnwrap(controller.window)
        defer { controller.agentPreview?.close(); window.orderOut(nil); doc.cancelOperations() }
        let original = window.title
        XCTAssertTrue(window.titlebarAccessoryViewControllers.isEmpty)
        controller.mcpClient = MCPClientIdentity(clientInfo: ["name": "Codex"])
        func captureFrame(_ surface: NSWindow) async throws -> NSView {
            surface.ignoresMouseEvents = true
            surface.alphaValue = 0
            surface.orderBack(nil)
            try await Task.sleep(for: .milliseconds(350))
            return try XCTUnwrap(surface.contentView?.superview)
        }
        if let output {
            // Capture the editor before Live Preview takes over the document's Metal viewport.
            let frame = try await captureFrame(window)
            try await captureLiveViewportHost(frame, document: doc)
                .write(to: URL(fileURLWithPath: output + "-editor.png"))
        }
        let panel = MCPPreviewPanel(document: doc)
        controller.agentPreview = panel
        panel.setContentSize(NSSize(width: 480, height: 460))
        for surface in [window, panel] {
            let badge = try XCTUnwrap(surface.titlebarAccessoryViewControllers.first?.view)
            XCTAssertEqual(surface.titlebarAccessoryViewControllers.count, 1)
            XCTAssertTrue(badge.toolTip?.contains("Codex") == true)
            XCTAssertLessThan(badge.frame.width, 230)
        }
        if let output {
            let frame = try await captureFrame(panel)
            let viewport = try XCTUnwrap(doc.solidViewport)
            panel.draft.still = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport)
            try await Task.sleep(for: .milliseconds(150))
            try frame.writePNG(toPath: output + "-preview.png")
        }
        controller.mcpClient = MCPClientIdentity(clientInfo: ["name": String(repeating: "X", count: 200)])
        XCTAssertEqual(panel.titlebarAccessoryViewControllers.count, 1)
        XCTAssertLessThan(try XCTUnwrap(panel.titlebarAccessoryViewControllers.first?.view.frame.width), 230)
        controller.mcpClient = nil
        XCTAssertTrue(window.titlebarAccessoryViewControllers.isEmpty)
        XCTAssertTrue(panel.titlebarAccessoryViewControllers.isEmpty)
        XCTAssertEqual(window.title, original)
    }
}
