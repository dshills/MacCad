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
