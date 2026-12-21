import SwiftUI
import MacCadCore

/// The viewing mode is selected by the person starting the host. A tool call
/// cannot make a quiet session visible or turn a monitor into an editor.
enum MCPMode: String, CaseIterable {
    case headless, preview, interactive, collaborate

    static func parse(_ arguments: [String]) throws -> Self {
        let flags = arguments.indices.filter { arguments[$0] == "--mcp-mode" || arguments[$0].hasPrefix("--mcp-mode=") }
        guard let i = flags.first else { return .interactive }
        let value = arguments[i] == "--mcp-mode" ? arguments.dropFirst(i + 1).first : String(arguments[i].dropFirst("--mcp-mode=".count))
        guard flags.count == 1, let value, let mode = Self(rawValue: value) else {
            throw MCPFailure("Pass --mcp-mode once with headless, preview, interactive or collaborate.")
        }
        return mode
    }

    var guidance: String {
        switch self {
        case .headless: "Headless. Work offscreen. Export images or use review_changes to share results. Window commands are unavailable."
        case .preview: "Preview. The person can watch the model in a read-only panel. The agent can edit it. Preview plans before applying and describe the proposed changes."
        case .collaborate: "Collaborate. Conversation belongs in your AI client. Read get_pointer for this, these or here. An area is approximate context only. Inspect its image and ask for exact pins before editing. Use only confirmed targets with request_from_selection. For lighting use request_for_view without a pin. Acknowledge then reply or propose_for_request. Only the designer can accept proposals."
        case .interactive: "Interactive. The person and agent share the MacCad workspace. Recheck the revision before editing."
        }
    }
}

@MainActor final class MCPPreviewPanel: NSPanel {
    final class Activity: ObservableObject {
        @Published var operation = "Following agent"
    }
    let activity = Activity()
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    override func close() {
        contentView = nil
        super.close()
    }

    // Leave the native window controls available. No click, gesture, shortcut
    // or drop in the hosted view can turn into a CAD command.
    private final class Monitor: NSHostingView<MCPPreviewView> {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    init(document: SceneDocument) {
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1050, height: 760)
        let size = NSSize(width: min(680, screen.width * 0.48), height: min(530, screen.height * 0.72))
        super.init(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        title = "MacCad  ·  Agent Preview"
        tabbingMode = .disallowed
        appearance = NSAppearance(named: .darkAqua)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        contentMinSize = NSSize(width: 360, height: 260)
        contentView = Monitor(rootView: MCPPreviewView(document: document, activity: activity))
        setContentSize(size)
        setFrameTopLeftPoint(NSPoint(x: screen.maxX - frame.width - 18, y: screen.maxY - 18))
    }
}

struct MCPPreviewView: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var activity: MCPPreviewPanel.Activity
    private let gold = Color(red: 0.96, green: 0.76, blue: 0.46)
    @State private var cut: ViewportSectionGeometry?
    private struct Cut: Equatable { let section: ViewportSection?; let generation: UUID }
    @State private var finished: Cut?

    private var status: String {
        if let plan = document.modelingPlan {
            switch plan.phase {
            case .preparing: return "Preparing · " + plan.label
            case .ready: return document.reviewView.rawValue + " · " + plan.label
            case .failed: return "Check failed · " + plan.label
            default: break
            }
        }
        if document.saving { return "Saving" }
        if document.isWorking { return "Building geometry" }
        if document.compoundState?.playing == true { return "Playing motion" }
        if document.showsUncommittedGeometry { return "Previewing changes" }
        return activity.operation
    }

    var body: some View {
        let count = document.displayPart.active.count
        let exploded = document.isShowingExplodedView || document.showsStudioExplosion
        let section = exploded ? nil : document.viewportSection
        let request = Cut(section: section, generation: document.viewportGeneration)
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "cube.transparent").foregroundStyle(gold).font(.title3)
                Text(document.url?.deletingPathExtension().lastPathComponent ?? "Untitled")
                    .font(.system(.headline, design: .rounded)).lineLimit(1).truncationMode(.middle)
                Spacer()
                Label("READ ONLY", systemImage: "lock.fill").font(.system(size: 10, weight: .bold))
                    .tracking(0.9).foregroundStyle(gold).padding(.horizontal, 10).padding(.vertical, 5)
                    .background(gold.opacity(0.12), in: Capsule()).fixedSize()
            }.padding(.horizontal, 16).frame(height: 48)
            MetalViewport(document: document, viewportCamera: document.viewportCamera,
                          blueprintSplit: document.effectiveStudioSettings == nil ? document.blueprintSplit : nil,
                          section: section, sectionGeometry: finished == request ? cut : nil)
                .allowsHitTesting(false).accessibilityHidden(true)
                .frame(minWidth: 1, maxWidth: .infinity, minHeight: 1, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(gold.opacity(0.28)))
                .padding(.horizontal, 10)
            HStack(spacing: 8) {
                Image(systemName: "waveform").foregroundStyle(gold)
                Text(status).lineLimit(1)
                Spacer()
                Text("Rev \(document.part.package.manifest.revision)  ·  \(count) \(count == 1 ? "body" : "bodies")")
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }.font(.system(size: 12, weight: .medium)).padding(.horizontal, 16).frame(height: 40)
        }
        .foregroundStyle(.white)
        .background(LinearGradient(colors: [Color(red: 0.085, green: 0.13, blue: 0.19), Color(red: 0.035, green: 0.054, blue: 0.08)], startPoint: .topLeading, endPoint: .bottomTrailing))
        .environment(\.colorScheme, .dark)
        .task(id: request) {
            guard let section else { finished = nil; cut = nil; return }
            do {
                let result = try await MacCadMCP.sectionPreview(section, in: document)
                try Task.checkCancellation()
                cut = result
                finished = request
            } catch { if !Task.isCancelled { finished = nil; cut = nil } }
        }
    }
}
