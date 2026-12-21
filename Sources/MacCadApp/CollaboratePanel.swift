import SwiftUI
import MacCadCore
import MacCadSketch

/// Point and review here. The connected MCP client owns conversation and voice input.
@MainActor final class MCPPreviewPanel: NSPanel {
    let draft: CollaborateDraft
    var saveAs: (() -> Void)? {
        get { draft.saveAs }
        set { draft.saveAs = newValue }
    }
    override func close() {
        // Closing the review surface must never leave an invisible autonomous editor.
        if draft.session.connected && !draft.session.following { draft.session.paused = true }
        draft.reset()
        draft.document.showPreviewBodies([])
        super.close()
    }

    override var canBecomeMain: Bool { false }
    override var canBecomeKey: Bool { false }

    private final class Host: NSHostingView<LivePreviewWorkspace> {
        // Keep the model itself click-through until the designer chooses Point.
        override func hitTest(_ point: NSPoint) -> NSView? {
            let local = convert(point, from: superview)
            if rootView.session.following && local.y > 46 && local.y < bounds.height - 50 { return nil }
            return super.hitTest(point)
        }
    }

    convenience init(document: SceneDocument) {
        self.init(document: document, collaboration: Collaboration(document: document, following: true), useEditorSelection: false)
    }

    init(document: SceneDocument, collaboration: Collaboration,
         useEditorSelection: Bool = Application.mcpMode == .interactive) {
        draft = CollaborateDraft(document: document, collaboration: collaboration, useEditorSelection: useEditorSelection)
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1350, height: 900)
        let size = NSSize(width: min(720, max(500, screen.width * 0.46)), height: min(680, screen.height * 0.76))
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.titled, .closable, .resizable, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "MacCad  ·  Live Preview"
        appearance = NSAppearance(named: .darkAqua)
        tabbingMode = .disallowed
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        contentMinSize = NSSize(width: 480, height: 440)
        let host = Host(rootView: LivePreviewWorkspace(document: document, session: collaboration, draft: draft))
        // The viewport takes the available space. Changing a hint must never resize the window.
        host.sizingOptions = []
        contentView = host
        setContentSize(size)
        setFrameTopLeftPoint(NSPoint(x: screen.maxX - frame.width - 18, y: screen.maxY - 18))
    }
}

/// This is a local working copy only. Once shared, each pin token continues to
/// identify the exact same set of targets, even when the draft changes again.
@MainActor final class CollaborateDraft: ObservableObject {
    typealias Frame = CollaborationFrame
    let document: SceneDocument
    let session: Collaboration
    let useEditorSelection: Bool
    @Published var saveAs: (() -> Void)?
    var writeInProgress: () -> Bool = { false }
    var canFollow = false
    @Published var pointing = false
    @Published var operation = "Following agent"
    @Published var issue: String?

    func startPointing() throws {
        guard !writeInProgress(), !document.isWorking, document.modelingPlan?.isActive != true,
              session.activeRequestID == nil else { throw MCPFailure("Wait for this step to finish before pointing.") }
        session.beginReview()
        document.showPreviewBodies([])
        reset()
        pointing = true
    }

    @Published var drawing = false
    @Published var addToSelection = false
    @Published var tool = MarkTool.pin
    @Published var showFinishes = false
    @Published var selectedID: String?
    @Published private(set) var frame: Frame?
    @Published var still: CGImage?
    @Published private(set) var hits: [Frame.Hit] = []
    @Published private(set) var marks: [Frame.Mark] = []
    @Published private(set) var pin: Collaboration.Pin?
    @Published private(set) var resolving = false
    @Published private(set) var fitSummary: String?
    @Published private(set) var finish: BodyAppearancePreset?
    @Published private(set) var finishReady = false
    private var imageTask: Task<Void, Never>?

    init(document: SceneDocument, collaboration: Collaboration, useEditorSelection: Bool) {
        self.document = document
        session = collaboration
        self.useEditorSelection = useEditorSelection
    }

    var confirmed: [Frame.Hit] { hits.filter(\.confirmed) }
    var current: Collaboration.Request? {
        let id = session.activeRequestID ?? selectedID
        return session.requests.first { $0.id == id } ?? session.requests.last { $0.state.isOpen }
    }

    func perform(_ operation: () throws -> Void) {
        issue = nil
        do { try operation() } catch { issue = error.localizedDescription }
    }

    private func show(_ source: Frame) {
        frame = source
        still = nil
        imageTask?.cancel()
        imageTask = Task { [weak self] in
            do {
                let image = try await source.image()
                guard !Task.isCancelled, self?.frame === source else { return }
                self?.still = image
            } catch {
                guard !Task.isCancelled, self?.frame === source else { return }
                self?.clearMarks()
                self?.issue = error.localizedDescription
            }
        }
    }

    @discardableResult func freeze() throws -> Frame {
        if let frame { return frame }
        let captured = try Frame(document: document)
        show(captured)
        return captured
    }

    func pinSelection() throws {
        let captured = try Frame(document: document)
        let selection = try captured.selection(in: document)
        guard !selection.isEmpty else { throw MCPFailure("Select a visible part in the editor first.") }
        try startPointing()
        show(captured)
        hits = selection
        try publishPin()
    }

    func mark(_ mark: Frame.Mark, adding: Bool = false) async throws {
        guard let source = frame, !resolving else { return }
        session.clearPointer()
        if mark.kind == .circle { addToSelection = false }
        if mark.kind == .circle || (!adding && !addToSelection) {
            pin = nil
            hits = []
            marks = []
            if finish != nil {
                finish = nil
                finishReady = false
                show(source)
            }
        }
        resolving = true
        defer { if frame === source { resolving = false } }
        let targets = try await source.resolve(mark)
        guard frame === source else { return }
        guard !targets.isEmpty || (mark.kind == .circle && mark.points.count >= 3) else {
            if hits.isEmpty { clearMarks() }
            throw MCPFailure("No visible part under that mark. Try a point closer to the center of the part.")
        }
        issue = nil
        if finish != nil, let frame { finish = nil; finishReady = false; show(frame) }
        marks.append(mark)
        for hit in targets {
            if let i = hits.firstIndex(where: { $0.pick == hit.pick }) {
                if hit.confirmed { hits[i] = hit }
            } else {
                hits.append(hit)
            }
        }
        try publishPin()
    }

    func toggle(_ index: Int) {
        guard hits.indices.contains(index), !resolving else { return }
        if finish != nil, let frame { finish = nil; finishReady = false; show(frame) }
        hits[index].confirmed.toggle()
        perform { try publishPin() }
    }

    private func publishPin() throws {
        pin = nil
        session.clearPointer()
        guard let frame else { return }
        if confirmed.isEmpty {
            if let circle = marks.first(where: { $0.kind == .circle }) {
                try session.indicateArea(frame: frame, mark: circle, candidates: hits)
            }
            return
        }
        pin = try session.pin(frame: frame, targets: confirmed, marks: marks)
    }

    func previewFinish(_ preset: BodyAppearancePreset?) {
        guard let pin, let source = frame, session.activeRequestID == nil else { return }
        imageTask?.cancel()
        finish = preset
        finishReady = false
        let ids = Set(pin.targets.map(\.bodyID))
        imageTask = Task { [weak self] in
            do {
                let image: CGImage
                if let preset { image = try await source.preview(preset, on: ids) }
                else { image = try await source.image() }
                try Task.checkCancellation()
                guard self?.pin?.id == pin.id, self?.frame === source else { return }
                self?.still = image
                self?.finishReady = preset != nil
            } catch {
                guard !Task.isCancelled, self?.frame === source else { return }
                self?.clearMarks()
                self?.issue = error.localizedDescription
            }
        }
    }

    func applyFinish() throws {
        guard let pin, let finish, finishReady, session.connected, session.activeRequestID == nil,
              document.part.evaluationID == pin.frame.evaluation, document.part.package.manifest.revision == pin.frame.revision,
              document.canStartFeature else { throw MCPFailure("Pin the current geometry and preview the finish again.") }
        let ids = Set(pin.targets.map(\.bodyID))
        guard ids.contains(where: { document.bodyAppearance(for: $0) != finish }) else {
            throw MCPFailure("These parts already have that finish.")
        }
        document.setBodyAppearance(finish, for: ids)
        guard ids.allSatisfy({ document.bodyAppearance(for: $0) == finish }) else {
            throw MCPFailure(document.error ?? "Could not apply the finish.")
        }
        reset()
    }

    func setLight(_ light: LiveLight) {
        guard document.canAdjustLiveLight, session.activeRequestID == nil else {
            issue = "Finish the current review and use Studio or a shaded model to adjust lighting."
            return
        }
        if frame != nil { clearMarks() }
        document.liveLight = light
        issue = nil
    }

    func clearMarks() {
        if pin?.id == session.pointerID { session.clearPointer() }
        tool = .pin
        addToSelection = false
        showFinishes = false
        finish = nil
        finishReady = false
        drawing = false
        frame = nil
        still = nil
        imageTask?.cancel()
        hits = []
        marks = []
        pin = nil
        resolving = false
    }

    func reset() {
        clearMarks()
        issue = nil
        selectedID = nil
    }

    func choose(requestID: String) {
        selectedID = requestID
        fitSummary = nil
        issue = nil
    }

    static func describeFit(_ reading: MCPServer.Object, label: String) -> String {
        let status = (reading["status"] as? String ?? "unavailable").capitalized
        let gap = (reading["distanceMM"] as? Double).map { String(format: "Gap %.5g mm", $0) }
        let overlap = (reading["overlapMM3"] as? Double).map { String(format: "Overlap %.5g mm³", $0) }
        return [label + " · " + status, gap, overlap, reading["note"] as? String]
            .compactMap { $0 }.joined(separator: "  ·  ")
    }

    func checkFit(_ id: String) {
        fitSummary = "Checking clearance…"
        Task {
            do {
                let reading = try await session.fit(id)
                guard current?.id == id else { return }
                fitSummary = Self.describeFit(reading, label: "Pinned fit")
            } catch {
                guard current?.id == id else { return }
                fitSummary = nil
                issue = error.localizedDescription
            }
        }
    }
}

private let mint = Color(red: 0.39, green: 0.91, blue: 0.82)
private let amber = Color(red: 1, green: 0.76, blue: 0.42)

enum MarkTool: String, CaseIterable {
    case pin = "Pin", circle = "Circle", arrow = "Arrow"
    var icon: String {
        switch self {
        case .pin: "mappin"
        case .circle: "lasso"
        case .arrow: "arrow.up.right"
        }
    }
}

private struct LivePreviewWorkspace: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var session: Collaboration
    @ObservedObject var draft: CollaborateDraft
    private var tool: MarkTool { draft.tool }
    @State private var tapTarget = SceneDocument.Pick.Kind.face
    @State private var permissionOpen = false
    @State private var showLights = false
    @State private var chooseParts = false
    @State private var confirmFollow = false

    private var status: String {
        if !session.connected { return "Disconnected" }
        if session.paused { return "Agent edits paused" }
        if document.saving { return "Saving…" }
        if document.isWorking { return "Building geometry…" }
        if document.compoundState?.playing == true { return "Playing motion" }
        if let plan = document.modelingPlan {
            switch plan.phase {
            case .preparing: return "Preparing · " + plan.label
            case .ready: return document.reviewView.rawValue + " · " + plan.label
            case .failed: return "Check failed · " + plan.label
            default: break
            }
        }
        if !document.previewHighlights.isEmpty {
            let ids = document.previewHighlights
            if ids.count == 1, let body = document.part.package.manifest.bodies.first(where: { ids.contains($0.id) }) {
                return "Highlight · " + body.name
            }
            return "Highlight · \(ids.count) parts"
        }
        return session.following ? draft.operation : session.permission.rawValue.capitalized + " · Ask in your AI app"
    }

    var body: some View {
        VStack(spacing: 9) {
            header
            MarkupStage(document: document, session: session, draft: draft, tool: tool, tapTarget: tapTarget)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder((draft.pointing ? mint : amber).opacity(0.32)))
                .frame(minHeight: 120)
            if let issue = draft.issue {
                HStack {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(issue).lineLimit(2).help(issue)
                    Spacer()
                    Button("Dismiss message", systemImage: "xmark") { draft.issue = nil }.labelStyle(.iconOnly)
                }.font(.callout).foregroundStyle(amber)
            }
            if draft.pointing {
                toolShelf
                if !draft.hits.isEmpty && (session.area == nil || chooseParts) { targets }
                if let area = session.area, let index = area.suggestedIndex, let hit = area.suggestion {
                    HStack {
                        Image(systemName: "questionmark.circle.fill").foregroundStyle(amber)
                        Text("Did you mean \(hit.name)?").fontWeight(.medium).lineLimit(2)
                        Spacer()
                        Button("No") { session.dismissSuggestion() }
                        Button {
                            guard session.area?.id == area.id, draft.hits.indices.contains(index),
                                  draft.hits[index].pick == hit.pick else { return }
                            draft.toggle(index)
                        } label: {
                            Text("Pin this part").fontWeight(.semibold).foregroundStyle(.black)
                                .padding(.horizontal, 13).frame(height: 26).background(mint, in: Capsule())
                        }.buttonStyle(.plain)
                    }.padding(10).background(amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                } else if draft.pin != nil && draft.showFinishes { LiveFinishStrip(draft: draft) }
                else { guidance }
            } else if let request = draft.current {
                RequestCard(document: document, session: session, draft: draft, request: request)
            } else {
                if showLights && !session.following && document.canAdjustLiveLight {
                    LiveLightStrip(document: document, draft: draft, session: session)
                }
                footer
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LinearGradient(colors: [Color(red: 0.085, green: 0.13, blue: 0.19),
                                             Color(red: 0.035, green: 0.054, blue: 0.08)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        .tint(mint)
        .environment(\.colorScheme, .dark)
        .onChange(of: session.following) {
            if session.following { showLights = false; permissionOpen = false }
        }
        .onChange(of: session.activeRequestID) { _, active in
            if let active {
                draft.reset()
                draft.pointing = false
                document.showPreviewBodies([])
                draft.choose(requestID: active)
            }
        }
        .onChange(of: session.requests.count) {
            guard let latest = session.requests.last else { return }
            if draft.pin?.id == latest.pinID { draft.clearMarks() }
            if draft.frame == nil {
                draft.pointing = false
                draft.choose(requestID: latest.id)
            }
        }
        .onChange(of: document.part.package.manifest.revision) {
            if let item = draft.current, item.state == .accepted, !session.canUndoAccepted(item.id) {
                draft.reset()
            }
        }
        .onChange(of: session.area?.id) { chooseParts = false }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Image(systemName: "cube.transparent").foregroundStyle(amber).font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text("LIVE PREVIEW").font(.system(size: 10, weight: .bold)).tracking(1.4).foregroundStyle(amber)
                Text(document.url?.deletingPathExtension().lastPathComponent ?? "Untitled")
                    .font(.system(size: 14, weight: .semibold, design: .rounded)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 2)
            if session.following {
                Label("Read only", systemImage: "lock.fill").foregroundStyle(amber)
                    .help("You are watching. The agent can edit this document.")
            } else {
                Button { permissionOpen.toggle() } label: {
                    Label(session.permission.rawValue.capitalized, systemImage: "checkmark.shield")
                }.popover(isPresented: $permissionOpen) { AccessControls(session: session, draft: draft) }
                Button(session.paused ? "Resume" : "Pause", systemImage: session.paused ? "play.fill" : "pause.fill") {
                    session.paused.toggle()
                }.foregroundStyle(amber).help("Pause agent edits and cancel pending proposals")
            }
            if draft.pointing {
                Button("Done") { draft.reset(); draft.pointing = false }
            } else {
                Button {
                    draft.perform { try draft.startPointing() }
                } label: {
                    Label("Point", systemImage: "hand.point.up.left.fill")
                        .padding(.horizontal, 11).frame(height: 27).background(mint.opacity(0.12), in: Capsule())
                }.help("Pin a part or circle an area. Switch to protected review until you allow direct edits again.")
                 .disabled(!session.connected || session.activeRequestID != nil || document.modelingPlan?.isActive == true)
            }
        }.fixedSize(horizontal: false, vertical: true).frame(height: 34)
            .font(.system(size: 12, weight: .semibold)).buttonStyle(.plain).foregroundStyle(mint)
            .confirmationDialog("Allow direct agent edits again?", isPresented: $confirmFollow) {
                Button("Allow direct edits") { draft.perform { try session.resumeFollowing() } }
                Button("Cancel", role: .cancel) {}
            }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Image(systemName: document.previewHighlights.isEmpty ? "waveform" : "scope").foregroundStyle(mint)
            Text(status).lineLimit(1).help(status)
            Spacer(minLength: 0)
            if session.following && document.modelingPlan?.phase == .ready {
                Picker("Comparison", selection: Binding(get: { document.reviewView }, set: { document.setReviewView($0) })) {
                    Text("Before").tag(SceneDocument.ReviewView.current)
                    Text("After").tag(SceneDocument.ReviewView.proposed)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            } else {
                let count = document.displayPart.active.count
                Text("Rev \(document.part.package.manifest.revision)  ·  \(count) \(count == 1 ? "body" : "bodies")")
                    .monospacedDigit().foregroundStyle(.secondary).fixedSize()
            }
            if !session.following {
                if draft.canFollow {
                    Button("Follow") { confirmFollow = true }.buttonStyle(.borderless)
                        .help("Return to watching and allow direct agent edits").disabled(session.paused)
                }
                Menu {
                    if document.canAdjustLiveLight {
                        Button(showLights ? "Hide lighting" : "Adjust lighting…") { showLights.toggle() }
                    }
                    if let save = draft.saveAs {
                        Button("Save a Copy…") { save() }.disabled(!document.canSave || document.editing)
                    }
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Review options")
            }
        }.font(.system(size: 12, weight: .medium)).frame(height: 26).padding(.horizontal, 4)
    }

    private var hint: (symbol: String, title: String, detail: String) {
        if !session.connected { return ("link", "Disconnected", "Reconnect from your AI app to share a selection.") }
        if draft.resolving { return ("scope", "Finding visible parts…", "Check the highlighted names before asking.") }
        if let pin = draft.pin {
            guard session.pointerID == pin.id else { return ("scope", "Point again", "Clear these marks and select the part again.") }
            let bodies = Set(pin.targets.map(\.bodyID)).count
            let example = switch bodies {
            case 1: session.paused || session.permission == .observe ? "What is this part?" : "Make this brass."
            case 2: "Will these two parts fit?"
            default: "What are these parts?"
            }
            return ("arrow.up.forward.app", session.readMarkID == pin.id ? "Read by AI client" : "Marked here · Ask in your AI app", "Say or type “\(example)”")
        }
        if draft.marks.first?.kind == .circle {
            guard session.area != nil else { return ("scope", "Circle the area again", "The model has changed.") }
            return ("lasso", session.readMarkID == session.area?.id ? "Area read by client · No parts selected" : "Area only · No parts selected", "Ask in your AI app, “What could we improve here?”")
        }
        if !draft.hits.isEmpty { return ("checkmark.circle", "Confirm the parts above", "Click each name you want to share. Look for a number.") }
        if draft.useEditorSelection {
            return ("pin", "Select a part in the editor, then click Pin selection.", "Speak or type your request in your AI app.")
        }
        let title = switch tool {
        case .pin: "Click a \(tapTarget.rawValue.lowercased()) to pin it. Shift-click to add more."
        case .circle: "Circle an area to discuss it. This selects no parts."
        case .arrow: "Drag from one part to another, then confirm both names."
        }
        return (tool.icon, title, "Speak or type your request in your AI app.")
    }

    private var guidance: some View {
        let tip = hint
        return HStack(spacing: 11) {
            Image(systemName: tip.symbol).font(.system(size: 17)).foregroundStyle(mint).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(tip.title).fontWeight(.semibold).foregroundStyle(mint)
                Text(tip.detail).foregroundStyle(.white.opacity(0.82))
            }.lineLimit(2).accessibilityElement(children: .combine)
            Spacer(minLength: 2)
            if draft.pin != nil && tool != .circle {
                Button("Add", systemImage: draft.addToSelection ? "checkmark.circle.fill" : "plus.circle") {
                    draft.addToSelection.toggle()
                }.help("Keep existing targets when marking again")
            }
            if draft.frame != nil { Button("Clear") { draft.reset() } }
        }.font(.callout).padding(11).background(mint.opacity(0.07), in: RoundedRectangle(cornerRadius: 11))
    }

    private var toolShelf: some View {
        HStack(spacing: 12) {
            if draft.useEditorSelection && draft.frame == nil {
                Button("Pin selection", systemImage: "pin") { draft.perform { try draft.pinSelection() } }
                    .disabled(session.activeRequestID != nil || !session.connected)
            } else {
                HStack(spacing: 2) {
                    ForEach(MarkTool.allCases, id: \.self) { item in
                        Button {
                            draft.tool = item
                            if draft.current?.state.isOpen == false { draft.selectedID = nil }
                        } label: {
                            Label(item.rawValue, systemImage: item.icon)
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 9).frame(height: 27)
                                .foregroundStyle(tool == item ? .black : .white)
                                .background(tool == item ? mint : Color.clear, in: Capsule())
                        }.buttonStyle(.plain).accessibilityAddTraits(tool == item ? .isSelected : [])
                    }
                }.fixedSize()
                .padding(3).background(.white.opacity(0.08), in: Capsule())
                .disabled(draft.resolving || session.activeRequestID != nil || !session.connected)
                if tool == .pin {
                    Picker("Pin target", selection: $tapTarget) {
                        Text("Face").tag(SceneDocument.Pick.Kind.face)
                        Text("Body").tag(SceneDocument.Pick.Kind.body)
                        Text("Edge").tag(SceneDocument.Pick.Kind.edge)
                    }.labelsHidden().controlSize(.small).fixedSize()
                        .help("Choose the geometry under a pin")
                        .disabled(draft.resolving || session.activeRequestID != nil || !session.connected)
                }
            }
            if draft.frame != nil && draft.showFinishes && draft.pin != nil {
                Button("Clear marks", systemImage: "arrow.counterclockwise") { draft.reset() }
                    .labelStyle(.iconOnly).help("Clear the marks and return to the live view")
            }
            Spacer(minLength: 0)
            if session.area != nil && !draft.hits.isEmpty {
                Button(chooseParts ? "Hide parts" : "Choose parts") { chooseParts.toggle() }
            } else if draft.pin != nil {
                Button("Finishes", systemImage: "paintpalette") {
                    if draft.showFinishes { draft.previewFinish(nil) }
                    draft.showFinishes.toggle()
                }.labelStyle(.iconOnly).help("Compare finishes")
            }
        }.buttonStyle(.borderless)
    }

    private var targets: some View {
        HStack(spacing: 9) {
            if draft.marks.first?.kind == .circle {
                Text("Pin parts").font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    .help("Optional. Click a name to confirm that specific part.")
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(draft.hits.indices, id: \.self) { index in
                        let hit = draft.hits[index]
                        let color = hit.confirmed ? mint : amber
                        Button {
                            draft.toggle(index)
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: hit.confirmed ? "checkmark.circle.fill" : "plus.circle")
                                if hit.confirmed { Text(String(draft.hits[...index].filter(\.confirmed).count)) }
                                Text(hit.name)
                            }
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(color)
                            .padding(.horizontal, 9).frame(height: 26)
                            .background(color.opacity(0.11), in: Capsule())
                        }.buttonStyle(.plain).help(hit.confirmed ? "Remove this target" : "Confirm this candidate")
                    }
                }
            }
            if let pin = draft.pin, let first = pin.targets.first,
               pin.targets.allSatisfy({ $0.bodyID == first.bodyID }), let d = pin.frame.dimensions(of: first) {
                Text(String(format: "%.2f × %.2f × %.2f mm", d.x, d.y, d.z))
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    .lineLimit(1).minimumScaleFactor(0.75).help("Body bounds along X, Y and Z")
            }
        }.frame(height: 28)
    }

}

private struct MarkupStage: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var session: Collaboration
    @ObservedObject var draft: CollaborateDraft
    let tool: MarkTool
    let tapTarget: SceneDocument.Pick.Kind
    @State private var points: [CGPoint] = []
    @State private var cut: ViewportSectionGeometry?
    @State private var finished: Cut?
    private struct Cut: Equatable { let section: ViewportSection?; let generation: UUID }

    var body: some View {
        let exploded = document.isShowingExplodedView || document.showsStudioExplosion
        let section = exploded ? nil : document.viewportSection
        let request = Cut(section: section, generation: document.viewportGeneration)
        GeometryReader { proxy in
            let rect = fitted(to: proxy.size)
            ZStack {
                if !draft.useEditorSelection {
                    MetalViewport(document: document, viewportCamera: document.viewportCamera,
                                  blueprintSplit: document.effectiveStudioSettings == nil ? document.blueprintSplit : nil,
                                  section: section, sectionGeometry: request == finished ? cut : nil)
                        .allowsHitTesting(false).accessibilityHidden(true)
                } else {
                    editorMessage
                }
                if let still = draft.still {
                    Color.black
                    Image(decorative: still, scale: 1)
                        .resizable().frame(width: rect.width, height: rect.height)
                }
                if draft.frame != nil {
                    Canvas { context, size in draw(in: &context, size: size) }
                        .frame(width: rect.width, height: rect.height)
                        .allowsHitTesting(false)
                }
                if draft.pointing && (!draft.useEditorSelection || draft.frame != nil) && session.connected {
                    Color.clear.contentShape(Rectangle()).gesture(stroke(in: rect))
                        .accessibilityLabel("Mark the model")
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .background(.black.opacity(0.36))
            .overlay(alignment: .topLeading) { if draft.frame != nil { indicator.allowsHitTesting(false) } }
            .overlay(alignment: .topTrailing) {
                if !session.following, !draft.useEditorSelection, draft.frame == nil, session.activeRequestID == nil {
                    viewMenu
                }
            }
        }
        .task(id: request) {
            guard !draft.useEditorSelection, let section else { cut = nil; finished = nil; return }
            do {
                let result = try await MacCadMCP.sectionPreview(section, in: document)
                try Task.checkCancellation()
                cut = result
                finished = request
            } catch { if !Task.isCancelled { finished = nil; cut = nil } }
        }
    }

    private var viewMenu: some View {
        Menu {
            Button("Fit model", systemImage: "arrow.up.left.and.arrow.down.right") {
                if draft.frame == nil { document.fit() }
            }
            Button(document.showsStudio ? "Return to model lighting" : "Show Photo Studio", systemImage: "light.max") {
                if draft.frame == nil { document.toggleStudio() }
            }.disabled(!document.showsStudio && !document.canSwitchStudio)
            let views = document.part.package.manifest.savedCameraViews
            if !views.isEmpty {
                Divider()
                Section("Saved views") {
                    ForEach(views, id: \.id) { view in
                        Button(view.name) {
                            guard draft.frame == nil, session.activeRequestID == nil else { return }
                            document.recallCameraView(view.id)
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "camera")
                Text("View")
                Image(systemName: "chevron.down").font(.caption2)
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .font(.system(size: 11, weight: .semibold))
        .padding(.horizontal, 11).frame(height: 26)
        .background(.black.opacity(0.65), in: Capsule())
        .disabled(!document.canManageSavedCameraViews || !session.connected)
        .help("Fit the model, change lighting or recall a saved view")
        .padding(11)
    }

    private var editorMessage: some View {
        VStack(spacing: 10) {
            Image(systemName: "macwindow.on.rectangle").font(.system(size: 34)).foregroundStyle(mint)
            if session.activeRequestID != nil {
                Text("Compare the change in the editor").font(.headline)
            } else {
                Text(document.selectedBodyName ?? "Select a visible part in MacCad")
                    .font(.headline).lineLimit(1).truncationMode(.middle)
                Button("Pin selection", systemImage: "pin.fill") { draft.perform { try draft.pinSelection() } }
                    .disabled(!session.connected)
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var indicator: some View {
        let captured = draft.frame != nil
        let color = captured ? amber : mint
        let rev = draft.frame?.revision ?? document.part.package.manifest.revision
        return HStack(spacing: 7) {
            if draft.resolving || (captured && draft.still == nil) || document.isWorking {
                ProgressView().controlSize(.small)
            } else {
                Image(systemName: captured ? "viewfinder" : "eye").foregroundStyle(color)
            }
            Text(captured ? "Pinned view" : draft.useEditorSelection ? "Editor" : "Live").foregroundStyle(color)
            Text("·   Rev \(rev)").monospacedDigit().foregroundStyle(.white.opacity(0.84))
        }.font(.system(size: 11, weight: .semibold)).padding(.horizontal, 11)
            .frame(height: 26).background(.black.opacity(0.65), in: Capsule()).padding(11)
    }

    private func fitted(to size: CGSize) -> CGRect {
        guard let original = draft.frame?.size, original.width > 0, original.height > 0 else {
            return CGRect(origin: .zero, size: size)
        }
        let scale = min(size.width / original.width, size.height / original.height)
        let w = original.width * scale, h = original.height * scale
        return CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
    }

    private func stroke(in rect: CGRect) -> some Gesture {
        func normalized(_ p: CGPoint) -> CGPoint {
            CGPoint(x: min(1, max(0, (p.x - rect.minX) / rect.width)), y: min(1, max(0, (p.y - rect.minY) / rect.height)))
        }
        return DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { event in
                guard !draft.resolving, session.activeRequestID == nil,
                      rect.contains(event.startLocation) else { return }
                if points.isEmpty {
                    draft.perform {
                        try draft.freeze()
                        draft.drawing = true
                        points = [normalized(event.startLocation)]
                    }
                } else if tool == .circle, points.count < 2047 {
                    points.append(normalized(event.location))
                } else if tool == .arrow {
                    points = [normalized(event.startLocation), normalized(event.location)]
                }
            }
            .onEnded { event in
                draft.drawing = false
                guard let frame = draft.frame, let start = points.first else { return }
                let path = points
                points = []
                let end = normalized(event.location)
                let mark: CollaborationFrame.Mark
                switch tool {
                case .pin: mark = .init(kind: .tap, points: [start], targetKind: tapTarget)
                case .circle: mark = .init(kind: .circle, points: path + [end])
                case .arrow: mark = .init(kind: .arrow, points: [start, end])
                }
                let adding = NSEvent.modifierFlags.contains(.shift)
                Task {
                    guard draft.frame === frame else { return }
                    do { try await draft.mark(mark, adding: adding) }
                    catch {
                        guard draft.frame === frame || draft.frame == nil else { return }
                        if draft.hits.isEmpty { draft.clearMarks() }
                        draft.issue = error.localizedDescription
                    }
                }
            }
    }

    private func draw(in context: inout GraphicsContext, size: CGSize) {
        func location(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * size.width, y: p.y * size.height) }
        func line(_ pts: [CGPoint], arrow: Bool, closed: Bool) -> Path {
            Path { path in
                guard let p = pts.first else { return }
                let a = location(p)
                path.move(to: a)
                if pts.count == 1 {
                    path.addEllipse(in: CGRect(x: a.x - 7, y: a.y - 7, width: 14, height: 14))
                } else {
                    for point in pts.dropFirst() { path.addLine(to: location(point)) }
                    if closed { path.closeSubpath() }
                }
                if arrow, let q = pts.last {
                    let b = location(q)
                    let angle = atan2(b.y - a.y, b.x - a.x)
                    for delta in [-0.48, 0.48] {
                        path.move(to: b)
                        path.addLine(to: CGPoint(x: b.x - 14 * cos(angle + delta), y: b.y - 14 * sin(angle + delta)))
                    }
                }
            }
        }
        func trace(_ path: Path, _ color: Color) {
            context.stroke(path, with: .color(.black.opacity(0.7)), lineWidth: 4)
            context.stroke(path, with: .color(color), lineWidth: 2)
        }
        for mark in draft.marks where mark.kind != .tap {
            trace(line(mark.points, arrow: mark.kind == .arrow, closed: mark.kind == .circle), amber)
        }
        if !points.isEmpty { trace(line(points, arrow: tool == .arrow, closed: false), mint) }
        var number = 0
        var badges: [CGRect] = []
        let suggested = session.area?.suggestion?.pick
        for hit in draft.hits where hit.confirmed || draft.marks.first?.kind != .circle || hit.pick == suggested {
            if hit.confirmed { number += 1 }
            let color = hit.confirmed ? mint : amber
            let path = Path(hit.outline).applying(CGAffineTransform(scaleX: size.width, y: size.height))
            context.fill(path, with: .color(color.opacity(0.13)))
            trace(path, color)
            let p = location(hit.point)
            let badge = hit.badge(in: size, avoiding: &badges)
            let center = CGPoint(x: badge.midX, y: badge.midY)
            trace(Path { $0.move(to: p); $0.addLine(to: center) }, color)
            let circle = Path(ellipseIn: badge)
            context.fill(circle, with: .color(color))
            context.stroke(circle, with: .color(.black.opacity(0.8)), lineWidth: 1.5)
            let text = Text(hit.confirmed ? String(number) : "?").font(.system(size: 13, weight: .bold)).foregroundColor(.black)
            context.draw(text, at: center)
        }
    }
}

private struct AccessControls: View {
    @ObservedObject var session: Collaboration
    @ObservedObject var draft: CollaborateDraft

    private let operations = [
        ("set_body", "Finish and body properties"), ("move_body", "Move or rotate"),
        ("scale_body", "Scale"), ("set_extrusion_depth", "Extrusion depth"),
        ("edit_feature", "Replace feature"), ("edit_parameter", "Set parameter")
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Text("Agent permission").font(.headline)
            Picker("Agent permission", selection: $session.permission) {
                ForEach(Collaboration.Permission.allCases, id: \.self) { item in
                    Text(item.rawValue.capitalized).tag(item)
                }
            }.pickerStyle(.segmented).labelsHidden()
            switch session.permission {
            case .observe: Text("Inspect, measure and reply. All edits are blocked.")
            case .review: Text("Inspect the preview and accept each change yourself.")
            case .autonomous:
                Text("Allow independent edits only on the parts and operations below. Your requests still need approval.")
                Divider()
                Text("Permitted parts in this model").fontWeight(.semibold)
                let bodies = draft.document.part.package.manifest.bodies.filter { session.allowedBodies.contains($0.id) }
                if !bodies.isEmpty {
                    ScrollView {
                        ForEach(bodies, id: \.id) { body in
                            HStack {
                                Text(body.name).lineLimit(1)
                                Spacer()
                                Button("Remove", systemImage: "xmark.circle") { session.allowedBodies.remove(body.id) }
                                    .labelStyle(.iconOnly).buttonStyle(.plain)
                            }
                        }
                    }.frame(height: min(CGFloat(bodies.count) * 24, 84))
                }
                Button("Allow confirmed pinned parts", systemImage: "plus") {
                    session.allowedBodies.formUnion(draft.confirmed.map(\.bodyID))
                }.disabled(draft.pin == nil)
                ForEach(operations, id: \.0) { key, title in
                    Toggle(title, isOn: Binding(get: { session.allowedOperations.contains(key) }, set: { enabled in
                        if enabled { session.allowedOperations.insert(key) } else { session.allowedOperations.remove(key) }
                    }))
                }
                if session.allowedOperations.isEmpty || session.allowedBodies.isEmpty {
                    Text("Pin parts and allow at least one operation to enable independent edits.").foregroundStyle(amber)
                }
            }
            Text("Changing permission clears a pending proposal.").font(.caption).foregroundStyle(.secondary)
        }.font(.callout).frame(width: 318, alignment: .leading).padding(16)
    }
}

private extension Collaboration.Request {
    var reviewTarget: String {
        guard !targetIDs.isEmpty else { return "View lighting" }
        let targets = evidence["targets"] as? [MCPServer.Object] ?? []
        let names = targets.enumerated().map { index, target in
            let name = target["name"] as? String ?? "Part"
            return "\(index + 1)  \(name)"
        }.joined(separator: "    ·    ")
        return targets.count == 1 ? (targets.first?["name"] as? String ?? names) : names
    }
}

private struct RequestCard: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var session: Collaboration
    @ObservedObject var draft: CollaborateDraft
    let request: Collaboration.Request

    private var comparison: Binding<Bool> {
        Binding(get: {
            if session.comparingLight { return session.showingLight }
            return document.reviewView == .proposed
        }, set: { preview in
            if session.comparingLight { session.showLighting(preview) }
            else { document.setReviewView(preview ? .proposed : .current) }
        })
    }
    private var checks: String {
        request.checks.compactMap {
            guard let name = $0["name"] as? String, name != "Proposed fit" else { return nil }
            let status = $0["status"] as? String ?? "unavailable"
            return name + " · " + status.capitalized
        }.joined(separator: "     ")
    }
    private var proposedFit: MCPServer.Object? {
        request.checks.first { $0["name"] as? String == "Proposed fit" }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(request.reviewTarget).font(.headline).lineLimit(1).foregroundStyle(mint)
                Spacer()
                if request.state == .proposed {
                    Text("Compare before accepting").font(.caption).foregroundStyle(.secondary)
                } else if !request.state.isOpen {
                    Button("Done") { draft.reset() }.buttonStyle(.borderless)
                }
            }
            if proposedFit != nil || draft.fitSummary != nil {
                ScrollView { detail }.frame(maxHeight: 120)
            } else {
                detail.lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            if request.state.isOpen {
                HStack(spacing: 10) {
                    if request.state == .proposed {
                        Picker("Comparison", selection: comparison) {
                            Text("Before").tag(false)
                            Text("After").tag(true)
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    } else if request.targetIDs.count == 2 {
                        Button("Check fit") { draft.checkFit(request.id) }
                    }
                    Spacer()
                    Button("Dismiss") { draft.perform { try session.dismiss(request.id) } }
                    if let id = request.proposalID, request.state == .proposed {
                        Button {
                            draft.perform { try session.accept(id) }
                        } label: {
                            Text("Accept").fontWeight(.semibold).foregroundStyle(.black)
                                .padding(.horizontal, 13).frame(height: 26).background(mint, in: Capsule())
                        }
                            .buttonStyle(.plain)
                            .disabled(session.paused || !session.connected || session.permission == .observe)
                    }
                }
            } else if request.state == .accepted, session.canUndoAccepted(request.id) {
                Button("Undo last change", systemImage: "arrow.uturn.backward") {
                    draft.perform { try session.undoAccepted(request.id); draft.reset() }
                }
            }
        }
        .padding(12).background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 12))
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 4) {
            if request.state == .dismissed { Text("Dismissed") }
            if request.state == .queued {
                Text("Waiting for your AI app").font(.caption).foregroundStyle(amber)
            } else if request.state == .seen && request.summary == nil {
                Text("Received by your AI app").font(.caption).foregroundStyle(mint)
            }
            if let value = request.dimension {
                let source = value.current.map { "\($0) \(value.unit) → " } ?? ""
                Text(source + "\(value.value) \(value.unit)")
            }
            if request.state == .replied { Text("Read the answer in your AI app.").foregroundStyle(mint) }
            if request.state == .accepted { Text("Applied").foregroundStyle(mint) }
            if let summary = request.summary { Text(summary).foregroundStyle(.secondary) }
            if !checks.isEmpty { Text(checks).font(.caption.bold()) }
            if let fit = proposedFit {
                Text(CollaborateDraft.describeFit(fit, label: "Proposed fit"))
                    .font(.callout).foregroundStyle(amber)
            }
            if let report = draft.fitSummary { Text(report).font(.callout) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
