import Foundation

/// One launch definition for file-based clients, installers and pasted commands.
struct AgentSetup {
    enum Profile: String, CaseIterable {
        case preview = "Live Preview"
        case review = "Review"
        case interactive = "Interactive"
        case headless = "Headless"

        var arguments: [String] {
            switch self {
            case .preview: ["--mcp", "--mcp-mode", "preview"]
            case .review: Self.preview.arguments + ["--mcp-review"]
            case .interactive: ["--mcp"]
            case .headless: ["--mcp", "--mcp-mode", "headless"]
            }
        }
    }

    enum Client: String, CaseIterable, Identifiable {
        case antigravity = "Antigravity"
        case claude = "Claude Desktop"
        case codex = "Codex"
        case claudeCode = "Claude Code"
        case cursor = "Cursor"
        case other = "Another agent"

        var id: Self { self }

        func configuration(in home: URL) -> URL? {
            switch self {
            case .antigravity: home.appending(path: ".gemini/config/mcp_config.json")
            case .claude: home.appending(path: "Library/Application Support/Claude/claude_desktop_config.json")
            default: nil
            }
        }
    }

    let executable: String
    let profile: Profile

    private var entry: [String: Any] { ["command": executable, "args": profile.arguments] }

    func command(for client: Client) -> String? {
        let prefix: String
        switch client {
        case .codex: prefix = "codex mcp add maccad --"
        case .claudeCode: prefix = "claude mcp add --scope user maccad --"
        default: return nil
        }
        let quoted = "'" + executable.replacingOccurrences(of: "'", with: "'\\''") + "'"
        return ([prefix, quoted] + profile.arguments).joined(separator: " ")
    }

    func cursorLink() throws -> URL {
        var link = URLComponents()
        link.scheme = "cursor"
        link.host = "anysphere.cursor-deeplink"
        link.path = "/mcp/install"
        let config = try JSONSerialization.data(withJSONObject: entry).base64EncodedString()
        // A form decoder interprets a literal plus sign as a space.
        link.percentEncodedQuery = "name=maccad&config=" + config.replacingOccurrences(of: "+", with: "%2B")
        guard let url = link.url else { throw URLError(.badURL) }
        return url
    }

    func settings() throws -> String {
        String(decoding: try Self.encode(["mcpServers": ["maccad": entry]]), as: UTF8.self)
    }

    private static func encode(_ settings: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: settings, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    enum Status: Equatable {
        case missing, configured(Profile), custom, disabled
    }

    enum Problem: LocalizedError {
        case unreadable, conflict, changed

        var errorDescription: String? {
            switch self {
            case .unreadable: "Check the JSON file and its mcpServers object. MacCad left the file unchanged."
            case .conflict: "An incompatible maccad entry already exists. Review it in the client’s settings."
            case .changed: "The settings changed during setup. Review the current settings and try again."
            }
        }
    }

    /// Read only while the Agents pane is open. Keep the complete settings out of view state.
    private struct Configuration {
        let file: URL
        let original: Data?
        var root: [String: Any] = [:]
        var servers: [String: Any] = [:]
        var existing: [String: Any]?

        init(_ url: URL) throws {
            file = url.resolvingSymlinksInPath()
            do { original = try Data(contentsOf: file) }
            catch CocoaError.fileReadNoSuchFile { original = nil }
            guard let original, !original.allSatisfy({ [9, 10, 13, 32].contains($0) }) else { return }
            guard let json = try? JSONSerialization.jsonObject(with: original) as? [String: Any],
                  json["mcpServers"] == nil || json["mcpServers"] is [String: Any] else { throw Problem.unreadable }
            root = json
            servers = json["mcpServers"] as? [String: Any] ?? [:]
            if let value = servers["maccad"] {
                guard let server = value as? [String: Any], server["command"] is String,
                      server["url"] == nil, server["serverUrl"] == nil, server["httpUrl"] == nil else {
                    throw Problem.conflict
                }
                existing = server
            }
        }

        func status(executable: String) -> Status {
            guard let existing else { return .missing }
            if existing["disabled"] as? Bool == true || existing["enabled"] as? Bool == false { return .disabled }
            guard existing["command"] as? String == executable,
                  let profile = Profile.allCases.first(where: { $0.arguments == existing["args"] as? [String] })
            else { return .custom }
            return .configured(profile)
        }

        func write(_ data: Data) throws -> URL? {
            let files = FileManager.default
            let directory = file.deletingLastPathComponent()
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            // Stage privately on the destination volume. A configuration may contain credentials.
            let staging = directory.appending(path: ".maccad-" + UUID().uuidString)
            try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            defer { try? files.removeItem(at: staging) }
            let replacement = staging.appending(path: file.lastPathComponent)
            guard files.createFile(atPath: replacement.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            guard let original else {
                try files.moveItem(at: replacement, to: file)
                return nil
            }
            var backup = file.appendingPathExtension("before-maccad")
            var index = 2
            while files.fileExists(atPath: backup.path) {
                backup = file.appendingPathExtension("before-maccad-\(index)")
                index += 1
            }
            guard try Data(contentsOf: file) == original else { throw Problem.changed }
            try files.copyItem(at: file, to: backup)
            _ = try files.replaceItemAt(file, withItemAt: replacement)
            return backup
        }
    }

    func status(at file: URL) throws -> Status {
        try Configuration(file).status(executable: executable)
    }

    /// Only called after confirmation. Re-read so additions made by another client survive.
    @discardableResult
    func connect(at file: URL, replacing prior: Status) throws -> URL? {
        var config = try Configuration(file)
        let current = config.status(executable: executable)
        guard current == prior else { throw Problem.changed }
        guard current != .disabled else { throw Problem.conflict }
        guard current != .configured(profile) else { return nil }
        var server = config.existing ?? [:]
        server.merge(entry) { _, new in new }
        config.servers["maccad"] = server
        config.root["mcpServers"] = config.servers
        return try config.write(Self.encode(config.root))
    }
}
