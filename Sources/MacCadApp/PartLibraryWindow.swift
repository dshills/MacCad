import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class PartLibraryWindow: NSWindowController, NSWindowDelegate {
    static let entryDragType = NSPasteboard.PasteboardType("org.maccad.part-library-entry")
    private static let partType = UTType(exportedAs: "org.maccad.part", conformingTo: .package)
    private static let packType = UTType(exportedAs: "org.maccad.part-library-pack", conformingTo: .json)

    struct Capture {
        let package: PartPackage
        let thumbnail: Data?
    }

    private let model: PartLibraryModel

    init(store: ComponentLibraryStore,
         capture: @escaping @MainActor (SceneDocument, CADID) async throws -> Capture,
         insert: @escaping @MainActor (SceneDocument, ComponentLibraryStore.Entry) -> Bool) {
        model = PartLibraryModel(store: store, capture: capture, insert: insert)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 610, height: 556),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.title = "Part Library"
        window.minSize = NSSize(width: 465, height: 390)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: PartLibraryEditor(
            model: model, choosePack: { [weak self] in self?.choosePack() },
            exportPack: { [weak self] in self?.exportPack() }, exportPart: { [weak self] in self?.exportPart($0) }))
        window.setContentSize(NSSize(width: 610, height: 556))
        window.center()
    }

    required init?(coder: NSCoder) { nil }

    var canClose: Bool { window?.attachedSheet == nil && model.canClose }

    func show(for document: SceneDocument?, capturing: Bool = false) {
        setTarget(document)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        if capturing { model.startCapture() }
        else { model.reload() }
    }

    func setTarget(_ document: SceneDocument?) { model.setTarget(document) }

    func clearTarget(_ document: SceneDocument) { model.clearTarget(document) }

    func windowShouldClose(_ sender: NSWindow) -> Bool { canClose }

    func windowWillClose(_ notification: Notification) { model.close() }

    static func dragItem(for id: UUID) -> NSPasteboardItem {
        let item = NSPasteboardItem()
        item.setData(Data(id.uuidString.lowercased().utf8), forType: entryDragType)
        return item
    }

    static func draggedEntryID(_ payload: Data?) -> UUID? {
        guard let payload, payload.count == 36, let value = String(data: payload, encoding: .utf8) else { return nil }
        return UUID(uuidString: value)
    }

    private func choosePack() {
        guard let window, window.attachedSheet == nil, model.canManage else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Library Pack"
        panel.prompt = "Review Pack"
        panel.allowedContentTypes = [Self.packType]
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.model.reviewPack(url) }
        }
    }

    private func exportPack() {
        chooseExport(title: "Export Library Pack", filename: "MacCad Part Library.maccadlib", type: Self.packType) { [weak self] url in
            self?.model.exportPack(url)
        }
    }

    private func exportPart(_ entry: ComponentLibraryStore.Entry) {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let clean = entry.name.components(separatedBy: forbidden).joined(separator: "-")
        let stem = String(clean.prefix(80)).trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        chooseExport(title: "Export MacCad Part", filename: (stem.isEmpty ? "Part" : stem) + ".maccad", type: Self.partType) { [weak self] url in
            self?.model.exportPart(entry.id, to: url)
        }
    }

    private func chooseExport(title: String, filename: String, type: UTType, write: @escaping (URL) -> Void) {
        guard let window, window.attachedSheet == nil, model.canManage else { return }
        let panel = NSSavePanel()
        panel.title = title
        panel.nameFieldStringValue = filename
        panel.allowedContentTypes = [type]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for: window) { response in
            if response == .OK, let url = panel.url { write(url) }
        }
    }
}

@MainActor
private final class PartLibraryModel: ObservableObject {
    typealias Entry = ComponentLibraryStore.Entry

    struct BodyChoice: Identifiable, Equatable {
        let id: CADID
        let name: String
    }

    struct NameEditor: Identifiable {
        enum Purpose { case capture(evaluationID: UUID), rename(entryID: UUID) }
        let id = UUID()
        let purpose: Purpose
        let initialName: String
        let bodies: [BodyChoice]
        let selectedBodyID: CADID?
    }

    struct PackReview {
        let filename: String
        let preview: ComponentLibraryStore.ImportPreview
    }

    private struct Work {
        let id = UUID()
        var title: String
        var canCancel: Bool
        let needsTarget: Bool
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var didLoad = false
    @Published var selection: UUID?
    @Published var query = ""
    @Published var nameEditor: NameEditor?
    @Published var pendingRemoval: Entry?
    @Published private(set) var packReview: PackReview?
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published private var work: Work?

    private let store: ComponentLibraryStore
    private let capture: @MainActor (SceneDocument, CADID) async throws -> PartLibraryWindow.Capture
    private let insert: @MainActor (SceneDocument, Entry) -> Bool
    private weak var target: SceneDocument?
    private var targetChanges: AnyCancellable?
    private var task: Task<Void, Never>?

    init(store: ComponentLibraryStore, capture: @escaping @MainActor (SceneDocument, CADID) async throws -> PartLibraryWindow.Capture,
         insert: @escaping @MainActor (SceneDocument, Entry) -> Bool) {
        self.store = store; self.capture = capture; self.insert = insert
    }

    var targetName: String? {
        guard let target else { return nil }
        return target.url?.deletingPathExtension().lastPathComponent ?? target.recoveryTitle ?? "Untitled"
    }

    var status: String? { work?.title }
    var canCancelWork: Bool { work?.canCancel == true }
    var canClose: Bool { work?.canCancel != false }
    var canManage: Bool { work == nil && nameEditor == nil && pendingRemoval == nil && packReview == nil }
    var canCapture: Bool { canManage && canUseTarget && !(target?.part.active.isEmpty ?? true) }
    var canInsert: Bool { canManage && canUseTarget && selectedEntry != nil }

    private var canUseTarget: Bool {
        guard let target else { return false }
        return target.canInsertReusablePart && !target.commandSearch
    }

    var matchingEntries: [Entry] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.isEmpty ? entries : entries.filter { $0.name.localizedStandardContains(term) }
    }

    var selectedEntry: Entry? { matchingEntries.first { $0.id == selection } }

    func setTarget(_ document: SceneDocument?) {
        guard target !== document else { return }
        if let editor = nameEditor, case .capture = editor.purpose { nameEditor = nil }
        if work?.needsTarget == true { cancelWork() }
        objectWillChange.send()
        target = document
        targetChanges = document?.objectWillChange.sink { [weak self] in self?.objectWillChange.send() }
    }

    func clearTarget(_ document: SceneDocument) {
        if target === document { setTarget(nil) }
    }

    func close() {
        cancelWork()
        packReview = nil; nameEditor = nil; pendingRemoval = nil; notice = nil; error = nil
        setTarget(nil)
    }

    func reload() {
        guard canManage else { return }
        run("Loading saved parts…") { model, id in
            let refreshed = try await model.store.list()
            try model.requireCurrent(id)
            model.replaceEntries(refreshed)
        }
    }

    func startCapture() {
        guard canCapture, let target else { return }
        let bodies = target.part.package.manifest.bodies.compactMap { body -> BodyChoice? in
            guard target.part.active[body.id] != nil else { return nil }
            return BodyChoice(id: body.id, name: target.bodyDisplayNames.label(for: body.id))
        }
        let selected = target.selectedBody ?? target.focusedBody?.id
        let initial = bodies.first(where: { $0.id == selected }) ?? (bodies.count == 1 ? bodies.first : nil)
        nameEditor = NameEditor(purpose: .capture(evaluationID: target.part.evaluationID), initialName: initial?.name ?? "",
                                bodies: bodies, selectedBodyID: initial?.id)
    }

    func startRename(_ entry: Entry) {
        guard canManage, entries.contains(where: { $0.id == entry.id }) else { return }
        nameEditor = NameEditor(purpose: .rename(entryID: entry.id), initialName: entry.name, bodies: [], selectedBodyID: nil)
    }

    func submitName(_ name: String, body: CADID?, editor: NameEditor) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, nameEditor?.id == editor.id, work == nil else { return }
        nameEditor = nil
        switch editor.purpose {
        case .capture(let evaluationID):
            guard let body, let target, canUseTarget, target.part.active[body] != nil, target.part.evaluationID == evaluationID else {
                error = "The source document changed. Choose the body again."
                return
            }
            run("Rebuilding the saved body…", needsTarget: true) { model, id in
                let result = try await model.capture(target, body)
                try model.requireCurrent(id)
                guard model.target === target, model.canUseTarget, target.part.evaluationID == evaluationID else {
                    throw ModelInputError("The source document changed. Choose the body again.")
                }
                model.work?.canCancel = false; model.work?.title = "Saving part…"
                let entry = try await model.store.add(name: name, package: result.package, thumbnail: result.thumbnail)
                try await model.refreshAfterWrite(select: entry.id, notice: "Saved \(entry.name)", workID: id)
            }
        case .rename(let entry):
            run("Renaming part…", canCancel: false) { model, id in
                try await model.store.rename(id: entry, name: name)
                try await model.refreshAfterWrite(select: entry, notice: "Renamed to \(name)", workID: id)
            }
        }
    }

    func remove(_ entry: Entry) {
        guard work == nil, entries.contains(where: { $0.id == entry.id }) else { return }
        pendingRemoval = nil
        run("Removing saved part…", canCancel: false) { model, id in
            try await model.store.remove(id: entry.id)
            try await model.refreshAfterWrite(notice: "Removed \(entry.name)", workID: id)
        }
    }

    @discardableResult
    func insertSelected() -> Bool {
        guard canInsert, let target, let entry = selectedEntry else { return false }
        if insert(target, entry) { error = nil; return true }
        error = "The destination is busy. Finish its current command, then try again."
        return false
    }

    func reviewPack(_ url: URL) {
        guard canManage else { return }
        run("Validating library pack…") { model, id in
            let preview = try await model.store.previewImport(from: url)
            try model.requireCurrent(id)
            model.packReview = PackReview(filename: url.lastPathComponent, preview: preview)
        }
    }

    func applyPack() {
        guard work == nil, let packReview else { return }
        run("Importing saved parts…", canCancel: false) { model, id in
            let added = try await model.store.applyImport(packReview.preview)
            model.packReview = nil
            try await model.refreshAfterWrite(select: added.first?.id, notice: "Imported \(added.count) saved parts", workID: id)
        }
    }

    func cancelPack() {
        guard work == nil else { return }
        packReview = nil; error = nil
    }

    func exportPack(_ url: URL) {
        guard canManage else { return }
        run("Writing library pack…", canCancel: false) { model, id in
            try await model.store.exportPack(to: url)
            try model.requireCurrent(id)
            model.notice = "Exported \(url.lastPathComponent)"
        }
    }

    func exportPart(_ entry: UUID, to url: URL) {
        guard canManage else { return }
        run("Writing MacCad part…", canCancel: false) { model, id in
            try await model.store.exportPart(id: entry, to: url)
            try model.requireCurrent(id)
            model.notice = "Exported \(url.lastPathComponent)"
        }
    }

    func cancelWork() {
        guard canCancelWork else { return }
        task?.cancel(); task = nil; work = nil
    }

    private func requireCurrent(_ id: UUID) throws {
        try Task.checkCancellation()
        guard work?.id == id else { throw CancellationError() }
    }

    private func run(_ title: String, canCancel: Bool = true, needsTarget: Bool = false,
                     _ action: @escaping @MainActor (PartLibraryModel, UUID) async throws -> Void) {
        guard work == nil else { return }
        let request = Work(title: title, canCancel: canCancel, needsTarget: needsTarget)
        error = nil; notice = nil; work = request
        task = Task { [weak self] in
            guard let self else { return }
            defer { if work?.id == request.id { work = nil; task = nil } }
            do { try await action(self, request.id) }
            catch is CancellationError {}
            catch { if work?.id == request.id { self.error = error.localizedDescription } }
        }
    }

    private func refreshAfterWrite(select: UUID? = nil, notice: String, workID: UUID) async throws {
        let refreshed = try await store.list()
        try requireCurrent(workID)
        if select != nil { query = ""; selection = select }
        replaceEntries(refreshed)
        self.notice = notice
    }

    private func replaceEntries(_ refreshed: [Entry]) {
        entries = refreshed; didLoad = true
        if selectedEntry == nil { selection = nil }
    }
}

private struct PartLibraryEditor: View {
    @ObservedObject var model: PartLibraryModel
    let choosePack: () -> Void
    let exportPack: () -> Void
    let exportPart: (ComponentLibraryStore.Entry) -> Void
    @Environment(\.colorScheme) private var colorScheme
    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let review = model.packReview {
                packPreview(review)
            } else {
                browser
            }
        }
        .background(style.window)
        .sheet(item: $model.nameEditor, onDismiss: loadAfterNameEditor) { editor in
            PartLibraryNameEditor(editor: editor, cancel: { model.nameEditor = nil }) { name, body in
                model.submitName(name, body: body, editor: editor)
            }
        }
        .confirmationDialog("Remove Saved Part?", isPresented: removalPresented, titleVisibility: .visible,
                            presenting: model.pendingRemoval) { entry in
            Button("Remove", role: .destructive) { model.remove(entry) }
        } message: { entry in
            Text("Remove “\(entry.name)” from the library?")
        }
        .onExitCommand {
            if model.canCancelWork { model.cancelWork() }
            else if model.packReview != nil { model.cancelPack() }
        }
    }

    private var removalPresented: Binding<Bool> {
        Binding(get: { model.pendingRemoval != nil }, set: { if !$0 { model.pendingRemoval = nil } })
    }

    private func loadAfterNameEditor() {
        if !model.didLoad && model.error == nil { model.reload() }
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                TextField("Search Saved Parts", text: $model.query)
                    .textFieldStyle(.roundedBorder)
                Button("Save Body to Library…", systemImage: "plus", action: model.startCapture)
                    .disabled(!model.canCapture).help("Save a copy of a body and its editable features from the current document")
            }.padding(14)
            Divider()
            if model.matchingEntries.isEmpty {
                emptyState
            } else {
                partList
            }
            Divider()
            feedback
            footer
        }
    }

    private var emptyState: some View {
        VStack(alignment: .center, spacing: 7) {
            if model.didLoad, model.entries.isEmpty {
                Label("No Saved Parts", systemImage: "cube.transparent").font(.headline)
                Text("Save a body or import a library pack to get started.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if model.didLoad {
                Label("No Matching Parts", systemImage: "magnifyingglass").font(.headline)
                Button("Clear Search") { model.query = "" }.buttonStyle(.borderless)
            } else if model.status == nil, model.error != nil {
                Button("Retry Loading Parts", action: model.reload).buttonStyle(.borderless)
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var partList: some View {
        List(selection: $model.selection) {
            ForEach(model.matchingEntries) { entry in
                partRow(entry)
                    .tag(entry.id)
                    .contextMenu { partActions(entry) }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(style.ledger)
        .onKeyPress(.return) {
            guard model.canInsert else { return .ignored }
            model.insertSelected()
            return .handled
        }
    }

    private func partRow(_ entry: ComponentLibraryStore.Entry) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(style.paper)
                if let data = entry.thumbnail, let thumbnail = NSImage(data: data) {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: "cube").imageScale(.large).foregroundStyle(style.secondary)
                }
            }
            .frame(width: 72, height: 58).clipShape(.rect(cornerRadius: 6))
            .overlay {
                PartLibraryDragSource(id: entry.id, thumbnail: entry.thumbnail) { model.selection = entry.id }
                    .help("Drag this thumbnail to the model viewport")
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.headline).lineLimit(1).truncationMode(.middle)
                Text(entry.capturedAt, format: .dateTime.year().month().day().hour().minute())
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 3).contentShape(.rect)
    }

    @ViewBuilder private func partActions(_ entry: ComponentLibraryStore.Entry) -> some View {
        Button("Rename…") { model.startRename(entry) }.disabled(!model.canManage)
        Button("Export MacCad Part…") { exportPart(entry) }.disabled(!model.canManage)
        Divider()
        Button("Remove…", role: .destructive) { model.pendingRemoval = entry }.disabled(!model.canManage)
    }

    @ViewBuilder private var feedback: some View {
        if let status = model.status {
            HStack {
                ProgressView(status).controlSize(.small)
                Spacer()
                if model.canCancelWork { Button("Cancel", action: model.cancelWork).controlSize(.small) }
            }.font(.caption).padding(.horizontal, 14).padding(.top, 10)
        } else if let error = model.error {
            ErrorBanner(message: error).font(.callout).padding(.horizontal, 14).padding(.top, 10)
        } else if let notice = model.notice {
            Label(notice, systemImage: "checkmark.circle").font(.caption).foregroundStyle(style.valid)
                .padding(.horizontal, 14).padding(.top, 10)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let target = model.targetName {
                LabeledContent("Destination", value: target).font(.callout).lineLimit(1)
            } else {
                Text("Open Part Library from a model to choose an insertion destination.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.selectedEntry != nil {
                Text("Drag the part thumbnail onto the viewport to place it on the XY plane.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Menu("Library Pack") {
                    Button("Import Library Pack…", action: choosePack)
                    Button("Export Library Pack…", action: exportPack)
                }.fixedSize().disabled(!model.canManage)
                Spacer(minLength: 4)
                if let entry = model.selectedEntry {
                    Menu("Part Actions", systemImage: "ellipsis.circle") { partActions(entry) }
                        .labelStyle(.iconOnly).fixedSize().disabled(!model.canManage)
                }
                Button("Insert at Origin") { model.insertSelected() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!model.canInsert)
                    .help("Open a preview of an independent copy in the destination document")
            }.controlSize(.small)
        }.padding(14)
    }

    private func packPreview(_ review: PartLibraryModel.PackReview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Review Library Pack").font(.headline)
                Text(review.filename).font(.callout).lineLimit(1).truncationMode(.middle)
                Text("\(review.preview.names.count) saved parts will be added as independent copies.")
                    .font(.callout).foregroundStyle(.secondary)
                if review.preview.duplicateNames > 0 {
                    Label("Duplicate names · \(review.preview.duplicateNames)", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            }.padding(14)
            Divider()
            List(Array(review.preview.names.enumerated()), id: \.offset) { _, name in
                Label(name, systemImage: "cube").lineLimit(1)
            }.listStyle(.plain).scrollContentBackground(.hidden).background(style.ledger)
            Divider()
            feedback
            HStack {
                Button("Cancel", action: model.cancelPack).keyboardShortcut(.cancelAction).disabled(model.status != nil)
                Spacer()
                Button("Apply Import", action: model.applyPack).buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction).disabled(model.status != nil)
            }.padding(14)
        }
    }
}

private struct PartLibraryDragSource: NSViewRepresentable {
    let id: UUID
    let thumbnail: Data?
    let select: () -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.id = id
        view.thumbnail = thumbnail.flatMap { NSImage(data: $0) }
        view.select = select
    }

    final class DragView: NSView, NSDraggingSource {
        var id: UUID?
        var thumbnail: NSImage?
        var select: (() -> Void)?
        private var press: NSPoint?

        override func mouseDown(with event: NSEvent) {
            select?()
            press = event.locationInWindow
        }

        override func mouseUp(with event: NSEvent) { press = nil }

        override func mouseDragged(with event: NSEvent) {
            guard let id, let press, hypot(event.locationInWindow.x - press.x, event.locationInWindow.y - press.y) >= 4 else { return }
            self.press = nil
            let item = NSDraggingItem(pasteboardWriter: PartLibraryWindow.dragItem(for: id))
            let point = convert(event.locationInWindow, from: nil)
            let frame = NSRect(x: point.x - 30, y: point.y - 30, width: 60, height: 60)
            item.setDraggingFrame(frame, contents: thumbnail ?? NSImage(systemSymbolName: "cube", accessibilityDescription: nil))
            beginDraggingSession(with: [item], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .copy : []
        }
    }
}

private struct PartLibraryNameEditor: View {
    let editor: PartLibraryModel.NameEditor
    let cancel: () -> Void
    let submit: (String, CADID?) -> Void
    @State private var name: String
    @State private var bodyID: CADID?
    @State private var defaultName: String
    @FocusState private var nameFocused: Bool

    init(editor: PartLibraryModel.NameEditor, cancel: @escaping () -> Void, submit: @escaping (String, CADID?) -> Void) {
        self.editor = editor; self.cancel = cancel; self.submit = submit
        _name = State(initialValue: editor.initialName)
        _defaultName = State(initialValue: editor.initialName)
        _bodyID = State(initialValue: editor.selectedBodyID)
    }

    private var title: String { editor.bodies.isEmpty ? "Rename Saved Part" : "Save Body to Library" }
    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (editor.bodies.isEmpty || bodyID != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.headline)
            if !editor.bodies.isEmpty {
                Picker("Body", selection: $bodyID) {
                    Text("Choose a body").tag(nil as CADID?)
                    ForEach(editor.bodies) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            TextField("Name", text: $name).focused($nameFocused).onSubmit(save)
            InspectorFooter(cancel: cancel, primaryTitle: editor.bodies.isEmpty ? "Rename" : "Save",
                            primaryDisabled: !canSubmit, primary: save)
        }
        .padding(18).frame(width: 355)
        .onAppear { nameFocused = editor.bodies.isEmpty || bodyID != nil }
        .onChange(of: bodyID) { _, id in
            let updated = editor.bodies.first { $0.id == id }?.name ?? ""
            if name == defaultName { name = updated }
            defaultName = updated
            if id != nil { nameFocused = true }
        }
    }

    private func save() {
        if canSubmit { submit(name, bodyID) }
    }
}
