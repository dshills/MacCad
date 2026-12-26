import AppKit
import SwiftUI

struct AgentSettingsView: View {
    private typealias Client = AgentSetup.Client
    private typealias Profile = AgentSetup.Profile
    private struct Confirmation {
        let client: Client
        let file: URL
        let status: AgentSetup.Status
        let setup: AgentSetup
        var action: String { status == .missing ? "Connect" : "Update" }
    }

    let home: URL
    let style: WorkspaceStyle
    @State private var profile = Profile.preview
    @State private var statuses = [Client: Result<AgentSetup.Status, Error>]()
    @State private var pending: Confirmation?
    @State private var note: String?
    @State private var problem: String?

    private static let testPrompt = """
        Call maccad_list_documents with {"compact":true,"includePresentation":true}.
        Report the MacCad session mode and the number of open documents. Leave all files unchanged.
        """

    private var setup: AgentSetup {
        AgentSetup(executable: Bundle.main.executableURL!.path, profile: profile)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Connect an agent").font(.title3.bold())
                Spacer()
                Text("Local MCP").foregroundStyle(style.secondary).font(.callout)
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Session mode").fontWeight(.medium)
                    Spacer()
                    Picker("Session mode", selection: $profile) {
                        ForEach(Profile.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.labelsHidden().pickerStyle(.segmented)
                }
                Text(profile.detail).foregroundStyle(style.secondary).font(.callout)
            }
            VStack(spacing: 0) {
                ForEach(Client.allCases) { client in
                    if client != Client.allCases.first { Divider().padding(.leading, 52) }
                    HStack(spacing: 12) {
                        Image(systemName: client.symbol).foregroundStyle(style.linear)
                            .font(.system(size: 16)).frame(width: 24)
                        Text(client.rawValue).fontWeight(.medium)
                        Spacer()
                        action(for: client)
                    }
                    .padding(.horizontal, 16).frame(height: 48)
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("maccad.settings.agent.\(client.id)")
                }
            }
            .cardBox(fill: style.ledger, stroke: style.secondary.opacity(0.24))
            Label(note ?? "Each agent starts its own copy of MacCad. Only connect agents you trust to edit and save designs.",
                  systemImage: note == nil ? "info.circle" : "checkmark.circle")
                .foregroundStyle(note == nil ? style.secondary : style.valid)
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text("Executable").fontWeight(.medium)
                Text(setup.executable).fontDesign(.monospaced).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled).help(setup.executable)
            }.font(.caption).foregroundStyle(style.secondary)
            HStack {
                Text("Check the connection in a new agent chat.").foregroundStyle(style.secondary)
                Spacer()
                Button("Copy Test Prompt") {
                    copy(Self.testPrompt, then: "Paste the test prompt in your agent chat. An empty document list is normal.")
                }.help(Self.testPrompt)
            }
        }
        .accessibilityIdentifier("maccad.settings.agents")
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in refresh() }
        .onChange(of: profile) { note = nil }
        .confirmationDialog("\(pending?.action ?? "Connect") \(pending?.client.rawValue ?? "")?",
                            isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
                            titleVisibility: .visible, presenting: pending) { request in
            Button(request.action) { connect(request) }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            let path = (request.file.path as NSString).abbreviatingWithTildeInPath
            let change = request.status == .missing ? "Add MacCad" : "Replace the existing maccad command and arguments"
            Text("\(change) for \(request.setup.profile.rawValue) in \(path)? MacCad keeps other settings and backs up any existing file beside it. The agent can read designs and request edits and exports.")
        }
        .alert("Couldn’t set up the agent", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
            Button("OK") { problem = nil }
        } message: { Text(problem ?? "") }
    }

    @ViewBuilder private func action(for client: Client) -> some View {
        if let file = client.configuration(in: home) {
            switch statuses[client] {
            case .success(.configured(profile)):
                Label("Configured", systemImage: "checkmark.circle.fill").foregroundStyle(style.valid)
            case .success(.disabled):
                Text("Disabled in \(client.rawValue)").foregroundStyle(style.secondary)
            case .success(let status):
                if case .configured(let current) = status {
                    Text(current.rawValue).foregroundStyle(style.secondary)
                } else if status == .custom {
                    Text("Custom settings").foregroundStyle(style.secondary)
                }
                Button(status == .missing ? "Connect…" : "Update…") {
                    pending = Confirmation(client: client, file: file, status: status, setup: setup)
                }.accessibilityLabel("\(status == .missing ? "Connect" : "Update") \(client.rawValue)")
            case .failure(let error):
                Button("Check Settings…") { problem = "\(file.path)\n\n\(error.localizedDescription)" }
            case nil: ProgressView().controlSize(.small)
            }
        } else if let command = setup.command(for: client) {
            Button("Copy Command") {
                copy(command, then: "Run the copied command in Terminal, then restart \(client.rawValue).")
            }.help(command).accessibilityLabel("Copy \(client.rawValue) command")
        } else if client == .cursor {
            Button("Add in Cursor…") {
                do {
                    guard NSWorkspace.shared.open(try setup.cursorLink()) else {
                        problem = "Install Cursor first or copy the JSON settings for another agent."
                        return
                    }
                    note = "Confirm the installation in Cursor."
                } catch { problem = error.localizedDescription }
            }
        } else {
            Button("Copy Settings") {
                do { copy(try setup.settings(), then: "Merge the copied maccad entry into your client’s mcpServers settings.") }
                catch { problem = error.localizedDescription }
            }
        }
    }

    private func refresh() {
        for client in Client.allCases {
            if let file = client.configuration(in: home) {
                statuses[client] = Result { try setup.status(at: file) }
            }
        }
    }

    private func connect(_ request: Confirmation) {
        defer { refresh() }
        do {
            let backup = try request.setup.connect(at: request.file, replacing: request.status)
            note = "Restart \(request.client.rawValue) and start a new chat." + (backup.map { " Backup saved as \($0.lastPathComponent)." } ?? "")
        } catch { problem = error.localizedDescription }
    }

    private func copy(_ text: String, then message: String) {
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.setString(text, forType: .string) { note = message }
        else { problem = "Couldn’t copy to the clipboard. Try again." }
    }
}

private extension AgentSetup.Profile {
    var detail: String {
        switch self {
        case .preview: "Watch the agent build without losing keyboard focus. Use Point to guide a change."
        case .review: "Watch in Live Preview and approve proposed edits before they take effect."
        case .interactive: "Work alongside the agent in a full MacCad editor window."
        case .headless: "Keep the desktop clear. Ask the agent for a PNG or PDF to check progress."
        }
    }
}

private extension AgentSetup.Client {
    var symbol: String {
        switch self {
        case .antigravity: "triangle"
        case .claude: "sun.max"
        case .codex: "chevron.left.forwardslash.chevron.right"
        case .claudeCode: "terminal"
        case .cursor: "cursorarrow"
        case .other: "curlybraces"
        }
    }
}
