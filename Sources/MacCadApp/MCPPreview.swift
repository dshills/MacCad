import SwiftUI
import MacCadCore
import MacCadSketch

/// The viewing mode is selected by the person starting the host. A tool call
/// cannot make a quiet session visible or turn a monitor into an editor.
enum MCPMode: String, CaseIterable {
    case headless, preview, interactive

    static func parse(_ arguments: [String]) throws -> Self {
        let flags = arguments.indices.filter { arguments[$0] == "--mcp-mode" || arguments[$0].hasPrefix("--mcp-mode=") }
        let review = arguments.contains("--mcp-review")
        guard let i = flags.first else {
            if review { throw MCPFailure("--mcp-review requires --mcp-mode preview.") }
            return .interactive
        }
        let value = arguments[i] == "--mcp-mode" ? arguments.dropFirst(i + 1).first : String(arguments[i].dropFirst("--mcp-mode=".count))
        guard flags.count == 1, let value, let mode = Self(rawValue: value) else {
            throw MCPFailure("Pass --mcp-mode once with headless, preview or interactive. For protected Live Preview use --mcp-mode preview --mcp-review.")
        }
        if review && mode != .preview { throw MCPFailure("--mcp-review requires --mcp-mode preview.") }
        return mode
    }

    var guidance: String {
        switch self {
        case .headless: "Headless. Work offscreen. Export images or use review_changes to share results. Window commands are unavailable."
        case .preview: "Live Preview. Use live_preview to highlight or focus a named body, restore the view or compare before/after. Keep conversation in the AI app. Follow allows ordinary tools. In protected review read get_pointer for this or here. An area is context only. Use live_preview suggest to ask which part the designer means. Use request_from_selection with the current exact pin, or request_for_view for light, then acknowledge and propose_for_request. Only the designer can approve."
        case .interactive: "Interactive. The person and agent share the MacCad workspace. Recheck the revision before editing."
        }
    }
}

/// A separate accessory keeps the document's real title, tab and represented URL intact.
private final class MCPClientAccessory: NSTitlebarAccessoryViewController {}

extension NSWindow {
    func showMCPClient(_ client: MCPClientIdentity?) {
        if let index = titlebarAccessoryViewControllers.firstIndex(where: { $0 is MCPClientAccessory }) {
            removeTitlebarAccessoryViewController(at: index)
        }
        guard let client else { return }
        let badge = NSHostingView(rootView: MCPClientBadge(name: client.name))
        badge.setFrameSize(badge.fittingSize)
        badge.toolTip = "MCP connection to \(client.name) · Name supplied by the client"
        let accessory = MCPClientAccessory()
        accessory.layoutAttribute = .right
        accessory.view = badge
        addTitlebarAccessoryViewController(accessory)
    }
}

private struct MCPClientBadge: View {
    let name: String
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = scheme == .dark ? Color.mint : Color(red: 0.02, green: 0.39, blue: 0.36)
        HStack(spacing: 5) {
            Image(systemName: "link").foregroundStyle(accent)
            Text("MCP").foregroundStyle(accent).fontWeight(.bold)
            Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: 136, alignment: .leading)
        }
        .font(.system(size: 11, weight: .semibold))
        .fixedSize()
        .padding(.horizontal, 8).frame(height: 20)
        .background(accent.opacity(0.12), in: Capsule())
        .padding(.trailing, 9).frame(height: 26)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("MCP client, \(name)")
    }
}

extension SceneDocument {
    // Cues belong to the window. Never change body materials, picks, exports or undo.
    func showPreviewBodies(_ ids: Set<CADID>, briefly: Bool = false) {
        previewFlash?.cancel()
        previewFlash = nil
        previewHighlights = ids
        if briefly, !ids.isEmpty {
            previewFlash = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(1500)) } catch { return }
                self?.previewHighlights = []
            }
        }
    }

    func showBuiltChanges(since previous: PartEvaluation) {
        guard previous.evaluationID != part.evaluationID || previous.package.manifest.revision != part.package.manifest.revision else { return }
        let old = Dictionary(uniqueKeysWithValues: previous.package.manifest.bodies.map { ($0.id, $0) })
        let changed = part.package.manifest.bodies.compactMap { body -> CADID? in
            guard let version = part.active[body.id] else { return nil }
            if old[body.id] != body || previous.active[body.id] != version ||
                previous.versions[version]?.scene.solid !== part.versions[version]?.scene.solid { return body.id }
            return nil
        }
        // Never flash an entire large assembly on import or regeneration.
        showPreviewBodies(changed.count <= 16 ? Set(changed) : [], briefly: true)
        previewReturnCamera = nil
    }

    func movePreviewCamera(to target: Camera, animated: Bool) async throws {
        preparePreviewCamera()
        let start = camera
        guard animated, start != target, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            camera = target
            return
        }
        let evaluation = part.evaluationID
        let clock = ContinuousClock(), began = clock.now
        var last = start
        while true {
            try Task.checkCancellation()
            guard part.evaluationID == evaluation, camera == last, collaboration?.paused != true else {
                throw MCPFailure("The view changed during framing. Read the current view again.")
            }
            let progress = Float(began.duration(to: clock.now) / Duration.milliseconds(460))
            last = .move(from: start, to: target, progress: progress)
            camera = last
            if progress >= 1 { return }
            try await clock.sleep(for: .milliseconds(16))
        }
    }
}

extension MacCadMCP {
    static let livePreviewTool = tool("live_preview",
        "Direct the visible view without editing or selecting geometry. Use status, highlight or focus (1–16 visible body IDs), fit, restore, clear, before or after. Supply revision for highlight/focus. For an area from get_pointer, suggest one candidate using areaID and its 1-based position in candidateNames. Only a human can turn it into a pin. Optional orientation and animated for camera moves. Use includeImage for a PNG of the live model with highlights. Only the designer can point, change permissions or accept protected proposals.",
        ["action": choice(["status","suggest","highlight","focus","fit","restore","clear","before","after"]),
         "areaID": string, "candidate": intMin(1), "bodies": array(string, min: 1, max: 16, unique: true), "revision": integer,
         "orientation": choice(Camera.Orientation.self), "animated": boolean, "includeImage": boolean], requiring: ["action"])

    func livePreview(_ args: Arguments, window: DocumentWindow) async throws -> MCPServer.ToolResult {
        guard Application.mcpMode != .headless else { throw MCPFailure("Live Preview needs a visible session.") }
        let doc = window.sceneDocument, session = doc.collaboration
        let action: String = try args.required("action")
        let animated: Bool = try args.optional("animated") ?? true
        let orientation = try args.choice("orientation", as: Camera.Orientation.self)
        let comparison = doc.modelingPlan?.phase == .ready || session?.comparingLight == true
        let revision = doc.part.package.manifest.revision
        if let supplied: UInt64 = try args.optional("revision"), supplied != revision {
            throw MCPFailure("Refresh the revision before pointing at this model.")
        }
        if action == "suggest" {
            guard let session else { throw MCPFailure("Ask the designer to circle a region first.") }
            try session.suggest(in: args.required("areaID"), candidate: args.required("candidate"))
            let result = try await collaborationCall("maccad_get_pointer", args.values, window: window, session: session)
            guard let result else { throw MCPFailure("Read the current mark again.") }
            return withQueue(result, in: session)
        }
        if action != "status" {
            guard session?.paused != true, session?.connected != false,
                  window.agentPreview?.draft.frame == nil else {
                throw MCPFailure("Wait for the designer to resume the live view or finish pointing.")
            }
        }
        switch action {
        case "status": break
        case "clear": doc.showPreviewBodies([])
        case "before", "after":
            guard comparison else { throw MCPFailure("Prepare a comparison first.") }
            doc.showPreviewBodies([])
            if session?.comparingLight == true { session?.showLighting(action == "after") }
            else { doc.setReviewView(action == "after" ? .proposed : .current) }
        case "restore":
            guard let pose = doc.previewReturnCamera else { throw MCPFailure("No earlier framing to restore.") }
            try await doc.movePreviewCamera(to: pose, animated: animated)
            doc.previewReturnCamera = nil
            doc.showPreviewBodies([])
        case "focus", "highlight", "fit":
            guard action == "fit" || !comparison else {
                throw MCPFailure("Finish comparing the proposal before highlighting a part.")
            }
            guard !doc.isWorking, !doc.showsSketchCanvas, doc.viewportFrame.isEmpty,
                  let view = doc.solidViewport, view.bounds.height > 0, view.bounds.width > 0 else {
                throw MCPFailure("Wait for a stationary model and a ready viewport.")
            }
            let fitting = action == "fit"
            let ids: [CADID] = fitting ? [] : try args.required("bodies")
            let wanted = Set(ids)
            let visible = doc.visibleGeometry
            let parts = fitting ? visible : visible.filter { wanted.contains($0.id) }
            guard fitting || (args.values["revision"] != nil && (1...16).contains(ids.count) &&
                              ids.count == wanted.count && parts.count == wanted.count) else {
                throw MCPFailure("Supply the current revision and 1–16 distinct visible body IDs.")
            }
            if action != "highlight" {
                var pose = doc.camera.studioLens(doc.effectiveStudioSettings)
                if let orientation { pose.angles = orientation.angles }
                let offsets = doc.studioOffsets(doc.effectiveStudioSettings)
                guard let target = pose.framedForPreview(parts, offsets: offsets,
                    section: offsets.isEmpty ? doc.viewportSection : nil,
                    aspect: view.bounds.width / view.bounds.height, fill: fitting ? 0.89 : 0.73) else {
                    throw MCPFailure("No visible geometry to frame.")
                }
                if doc.previewReturnCamera == nil { doc.previewReturnCamera = doc.camera }
                try await doc.movePreviewCamera(to: target.studioLens(nil), animated: animated)
            }
            doc.showPreviewBodies(wanted)
        default: throw MCPFailure("Unknown Live Preview action.")
        }
        let read = session?.readMarkID
        let highlights = doc.previewHighlights
        let data: Object = [
            "document": window.automationID, "revision": revision, "mode": Application.mcpMode.rawValue,
            "bodies": highlights.map(\.description).sorted(),
            "names": doc.part.package.manifest.bodies.filter { highlights.contains($0.id) }.map(\.name),
            "canRestore": doc.previewReturnCamera != nil, "canCompare": comparison,
            "view": comparison ? ((session?.comparingLight == true ? session?.showingLight == true : doc.reviewView == .proposed) ? "after" : "before") : "live",
            "pointer": session?.pointer != nil ? "pointing" : session?.area != nil ? "area" : "empty",
            "markRead": read != nil && session?.markID == read
        ]
        var images = [Data]()
        if try args.optional("includeImage") == true {
            guard window.agentPreview?.draft.frame == nil else {
                throw MCPFailure("Use get_pointer with includeImage for a frozen mark.")
            }
            let generation = doc.viewportGeneration, camera = doc.camera
            try await prepareBackgroundViewport(in: window)
            guard let viewport = doc.solidViewport else { throw MCPFailure("Wait for the live viewport.") }
            let image = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport, highlighting: highlights)
            guard generation == doc.viewportGeneration, camera == doc.camera,
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                throw MCPFailure("The preview changed. Read status again.")
            }
            images.append(png)
        }
        return withQueue(.init(value: data, pngs: images), in: session)
    }
}
