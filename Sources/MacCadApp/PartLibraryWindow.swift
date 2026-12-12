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
        let componentID: CADID?

        init(package: PartPackage, thumbnail: Data?, componentID: CADID? = nil) {
            self.package = package
            self.thumbnail = thumbnail
            self.componentID = componentID
        }
    }

    struct ComponentCaptureChoice {
        let id: CADID
        let name: String
        let bodyCount: Int
        let sketchCount: Int
    }

    private let model: PartLibraryModel

    init(store: ComponentLibraryStore,
         capture: @escaping @MainActor (SceneDocument, Set<CADID>) async throws -> Capture,
         captureComponent: @escaping @MainActor (SceneDocument, CADID) async throws -> Capture,
         insert: @escaping @MainActor (SceneDocument, ComponentLibraryStore.Entry) -> Bool) {
        model = PartLibraryModel(store: store, capture: capture, captureComponent: captureComponent, insert: insert)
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

    func show(for document: SceneDocument?, capturing: Bool = false, capturingComponent: Bool = false) {
        setTarget(document)
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        model.reload(captureAfterLoad: capturingComponent ? .component : capturing ? .bodies : nil)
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
        guard let window, window.attachedSheet == nil, model.canManagePack else { return }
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
        guard model.canManagePack else { return }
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
    typealias DamagedRow = ComponentLibraryStore.DamagedRow

    enum Removal {
        case saved(Entry), damaged(DamagedRow)

        var label: String {
            switch self {
            case .saved(let entry): entry.name
            case .damaged(let row): row.label
            }
        }
    }

    struct ResetDraft: Identifiable {
        let id = UUID()
        let token: ComponentLibraryStore.ResetToken
    }

    enum CaptureRequest { case bodies, component }

    struct NameEditor: Identifiable {
        enum Kind {
            case bodies
            case component(PartLibraryWindow.ComponentCaptureChoice)

            var componentChoice: PartLibraryWindow.ComponentCaptureChoice? {
                if case .component(let choice) = self { choice } else { nil }
            }

            var staleMessage: String {
                componentChoice == nil ? "The source document changed. Choose the bodies again."
                    : "The source document or active component changed. Choose the component again."
            }
        }

        enum Purpose {
            case capture(Kind, evaluationID: UUID, revision: UInt64)
            case rename(entryID: UUID)
        }

        let id = UUID()
        let purpose: Purpose
        let initialName: String
        let bodies: [ReusableBodiesPicker.Choice]
        let selectedBodyIDs: Set<CADID>
        var groupName = ""
        var issue: String?

        var selectsBodies: Bool { if case .capture(.bodies, _, _) = purpose { true } else { false } }
        var renaming: Bool { if case .rename = purpose { true } else { false } }
        var component: PartLibraryWindow.ComponentCaptureChoice? {
            if case .capture(let kind, _, _) = purpose { kind.componentChoice } else { nil }
        }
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

    @Published private var catalog: ComponentLibraryStore.Catalog?
    @Published var selection: UUID?
    @Published var query = ""
    @Published var nameEditor: NameEditor?
    @Published var pendingRemoval: Removal?
    @Published var resetDraft: ResetDraft?
    @Published private(set) var packReview: PackReview?
    @Published private(set) var error: String?
    @Published private(set) var notice: String?
    @Published private var work: Work?

    private let store: ComponentLibraryStore
    private let capture: @MainActor (SceneDocument, Set<CADID>) async throws -> PartLibraryWindow.Capture
    private let captureComponent: @MainActor (SceneDocument, CADID) async throws -> PartLibraryWindow.Capture
    private let insert: @MainActor (SceneDocument, Entry) -> Bool
    private weak var target: SceneDocument?
    private var targetChanges: AnyCancellable?
    private var task: Task<Void, Never>?

    init(store: ComponentLibraryStore, capture: @escaping @MainActor (SceneDocument, Set<CADID>) async throws -> PartLibraryWindow.Capture,
         captureComponent: @escaping @MainActor (SceneDocument, CADID) async throws -> PartLibraryWindow.Capture,
         insert: @escaping @MainActor (SceneDocument, Entry) -> Bool) {
        self.store = store; self.capture = capture; self.captureComponent = captureComponent; self.insert = insert
    }

    var targetName: String? {
        guard let target else { return nil }
        return target.url?.deletingPathExtension().lastPathComponent ?? target.recoveryTitle ?? "Untitled"
    }

    var status: String? { work?.title }
    var canCancelWork: Bool { work?.canCancel == true }
    var canClose: Bool { work?.canCancel != false }
    var canManage: Bool { work == nil && nameEditor == nil && pendingRemoval == nil && packReview == nil && resetDraft == nil }
    var canManagePack: Bool { canManage && isHealthy }
    var canRename: Bool { canManage && isHealthy }
    var canCapture: Bool { canManage && isHealthy && canUseTarget && target?.canCaptureLibraryPart == true }
    var canCaptureComponent: Bool { canManage && isHealthy && canUseTarget && target?.libraryComponentCaptureChoice != nil }
    var canInsert: Bool { canManage && canUseTarget && selectedEntry != nil }
    var canReset: Bool { canManage && offersReset }

    var didLoad: Bool { catalog != nil }
    var entries: [Entry] { catalog?.entries ?? [] }
    var damagedRows: [DamagedRow] { catalog?.damagedRows ?? [] }
    var isPartial: Bool { catalog?.isPartial ?? false }
    var recoveryDiagnostic: String? { catalog?.diagnostic }
    var offersReset: Bool { catalog?.resetToken != nil }
    var needsRecovery: Bool { didLoad && !isHealthy }
    private var isHealthy: Bool {
        guard let catalog else { return false }
        return catalog.damagedRows.isEmpty && !catalog.isPartial && catalog.resetToken == nil && catalog.diagnostic == nil
    }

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
        packReview = nil; nameEditor = nil; pendingRemoval = nil; resetDraft = nil; notice = nil; error = nil
        setTarget(nil)
    }

    func reload(captureAfterLoad: CaptureRequest? = nil) {
        guard canManage else { return }
        run("Loading saved parts…", needsTarget: captureAfterLoad != nil, refreshOnError: false, afterSuccess: { model in
            switch captureAfterLoad {
            case .bodies?: model.startCapture()
            case .component?: model.startComponentCapture()
            case nil: break
            }
        }) { model, id in
            let refreshed = try await model.store.catalog()
            try model.requireCurrent(id)
            model.replaceCatalog(refreshed)
        }
    }

    func startCapture() {
        guard canCapture, let target else { return }
        let bodies = target.part.package.manifest.bodies.compactMap { body -> ReusableBodiesPicker.Choice? in
            guard target.part.active[body.id] != nil else { return nil }
            return .init(id: body.id, name: target.bodyDisplayNames.label(for: body.id, includingVisibility: true))
        }
        let selected = Set(target.picks.isEmpty ? target.focusedBodies.map(\.id) : target.picks.map(\.version.bodyId))
        let initial = bodies.count == 1 ? bodies : bodies.filter { selected.contains($0.id) }
        let groupName = target.url?.deletingPathExtension().lastPathComponent ?? target.recoveryTitle ?? ""
        let initialName = initial.count > 1 ? groupName : initial.first?.name ?? ""
        nameEditor = NameEditor(purpose: .capture(.bodies, evaluationID: target.part.evaluationID, revision: target.part.package.manifest.revision),
                                initialName: initialName, bodies: bodies, selectedBodyIDs: Set(initial.map(\.id)), groupName: groupName)
    }

    func startComponentCapture() {
        guard canCaptureComponent, let target, let choice = target.libraryComponentCaptureChoice else { return }
        nameEditor = NameEditor(purpose: .capture(.component(choice), evaluationID: target.part.evaluationID,
                                                  revision: target.part.package.manifest.revision),
                                initialName: choice.name, bodies: [], selectedBodyIDs: [])
    }

    func startRename(_ entry: Entry) {
        guard canRename, entries.contains(where: { $0.id == entry.id }) else { return }
        nameEditor = NameEditor(purpose: .rename(entryID: entry.id), initialName: entry.name, bodies: [], selectedBodyIDs: [])
    }

    func submitName(_ name: String, bodies: Set<CADID>, editor: NameEditor) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, nameEditor?.id == editor.id, work == nil, isHealthy else { return }
        nameEditor = nil
        switch editor.purpose {
        case .capture(let kind, let evaluationID, let revision):
            guard let target, canUseTarget, matchesCapture(kind, bodies: bodies, in: target),
                  target.part.evaluationID == evaluationID, target.part.package.manifest.revision == revision else {
                error = kind.staleMessage
                return
            }
            let title = kind.componentChoice == nil ? "Rebuilding the selected solids…" : "Rebuilding the component…"
            run(title, needsTarget: true) { model, id in
                let result: PartLibraryWindow.Capture
                do {
                    switch kind {
                    case .bodies: result = try await model.capture(target, bodies)
                    case .component(let choice): result = try await model.captureComponent(target, choice.id)
                    }
                    guard (kind.componentChoice != nil) == (result.componentID != nil) else {
                        throw ModelInputError("The library copy did not retain its capture scope.")
                    }
                }
                catch {
                    if !(error is CancellationError), model.target === target, model.work?.id == id,
                       model.matchesCapture(kind, bodies: bodies, in: target),
                       target.part.evaluationID == evaluationID, target.part.package.manifest.revision == revision {
                        model.nameEditor = NameEditor(purpose: editor.purpose, initialName: name, bodies: editor.bodies,
                                                      selectedBodyIDs: bodies, groupName: editor.groupName, issue: error.localizedDescription)
                    }
                    throw error
                }
                try model.requireCurrent(id)
                guard model.target === target, model.canUseTarget, model.matchesCapture(kind, bodies: bodies, in: target),
                      target.part.evaluationID == evaluationID,
                      target.part.package.manifest.revision == revision else {
                    throw ModelInputError(kind.staleMessage)
                }
                model.work?.canCancel = false; model.work?.title = "Saving part…"
                let entry = try await model.store.add(name: name, package: result.package, thumbnail: result.thumbnail,
                                                      componentID: result.componentID)
                try await model.refreshAfterWrite(select: entry.id, notice: "Saved \(entry.name)", workID: id)
            }
        case .rename(let entry):
            run("Renaming part…", canCancel: false) { model, id in
                try await model.store.rename(id: entry, name: name)
                try await model.refreshAfterWrite(select: entry, notice: "Renamed to \(name)", workID: id)
            }
        }
    }

    private func matchesCapture(_ kind: NameEditor.Kind, bodies: Set<CADID>, in source: SceneDocument) -> Bool {
        switch kind {
        case .bodies: !bodies.isEmpty && bodies.allSatisfy { source.part.active[$0] != nil }
        case .component(let choice): source.libraryComponentCaptureChoice?.id == choice.id
        }
    }

    func remove(_ removal: Removal) {
        guard work == nil else { return }
        pendingRemoval = nil
        switch removal {
        case .saved(let entry):
            guard entries.contains(where: { $0.id == entry.id }) else { return }
            run("Removing saved part…", canCancel: false) { model, id in
                try await model.store.remove(id: entry.id)
                try await model.refreshAfterWrite(notice: "Removed \(entry.name)", workID: id)
            }
        case .damaged(let row):
            guard damagedRows.contains(where: { $0.id == row.id }) else { return }
            run("Removing damaged part…", canCancel: false) { model, id in
                try await model.store.removeDamaged(row)
                try await model.refreshAfterWrite(notice: "Removed damaged copy \(row.label)", workID: id)
            }
        }
    }

    func beginReset() {
        guard canReset, let token = catalog?.resetToken else { return }
        resetDraft = ResetDraft(token: token)
    }

    func reset(_ draft: ResetDraft) {
        guard work == nil, resetDraft?.id == draft.id else { return }
        resetDraft = nil
        run("Resetting part library…", canCancel: false) { model, id in
            try await model.store.reset(draft.token)
            try await model.refreshAfterWrite(notice: "Part library reset", workID: id)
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
        guard canManagePack else { return }
        run("Validating library pack…") { model, id in
            let preview = try await model.store.previewImport(from: url)
            try model.requireCurrent(id)
            model.packReview = PackReview(filename: url.lastPathComponent, preview: preview)
        }
    }

    func applyPack() {
        guard work == nil, isHealthy, let packReview else { return }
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
        guard canManagePack else { return }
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

    private func run(_ title: String, canCancel: Bool = true, needsTarget: Bool = false, refreshOnError: Bool = true,
                     afterSuccess: (@MainActor (PartLibraryModel) -> Void)? = nil,
                     _ action: @escaping @MainActor (PartLibraryModel, UUID) async throws -> Void) {
        guard work == nil else { return }
        let request = Work(title: title, canCancel: canCancel, needsTarget: needsTarget)
        error = nil; notice = nil; work = request
        task = Task { [weak self] in
            guard let self else { return }
            defer { if work?.id == request.id { work = nil; task = nil } }
            do {
                try await action(self, request.id)
                try requireCurrent(request.id)
                work = nil; task = nil
                afterSuccess?(self)
            }
            catch is CancellationError {}
            catch {
                guard work?.id == request.id else { return }
                if refreshOnError, let refreshed = try? await store.catalog(), work?.id == request.id {
                    replaceCatalog(refreshed)
                } else if !refreshOnError {
                    catalog = nil
                }
                if work?.id == request.id { self.error = error.localizedDescription }
            }
        }
    }

    private func refreshAfterWrite(select: UUID? = nil, notice: String, workID: UUID) async throws {
        let refreshed = try await store.catalog()
        try requireCurrent(workID)
        if select != nil { query = ""; selection = select }
        replaceCatalog(refreshed)
        self.notice = notice
    }

    private func replaceCatalog(_ refreshed: ComponentLibraryStore.Catalog) {
        catalog = refreshed
        if needsRecovery { packReview = nil }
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
            PartLibraryNameEditor(editor: editor, cancel: { model.nameEditor = nil }) { name, bodies in
                model.submitName(name, bodies: bodies, editor: editor)
            }
        }
        .sheet(item: $model.resetDraft) { draft in
            PartLibraryResetEditor(cancel: { model.resetDraft = nil }, reset: { model.reset(draft) })
        }
        .confirmationDialog("Remove Saved Copy?", isPresented: removalPresented, titleVisibility: .visible,
                            presenting: model.pendingRemoval) { removal in
            Button("Remove", role: .destructive) { model.remove(removal) }
        } message: { removal in
            switch removal {
            case .saved:
                Text("Remove “\(removal.label)” from the library?")
            case .damaged:
                Text("Permanently remove damaged copy “\(removal.label)” from the library?")
            }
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
                Button("Save to Part Library…", systemImage: "plus", action: model.startCapture)
                    .disabled(!model.canCapture).help("Save a copy of a body and its editable features from the current document")
                    .accessibilityIdentifier("library-save-bodies")
                Button("Save Component…", systemImage: "square.stack.3d.up", action: model.startComponentCapture)
                    .disabled(!model.canCaptureComponent).help("Save the active component, including its unused sketches")
                    .accessibilityIdentifier("library-save-component")
            }
            .controlSize(.small).padding(14)
            Divider()
            if model.needsRecovery {
                recoveryNotice
                Divider()
            }
            if model.matchingEntries.isEmpty && model.damagedRows.isEmpty {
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
            if model.needsRecovery, model.entries.isEmpty {
                Label("No Readable Parts", systemImage: "cube.transparent").font(.headline)
            } else if model.didLoad, model.entries.isEmpty {
                Label("No Saved Parts", systemImage: "cube.transparent").font(.headline)
                Text("Save a body or component, or import a library pack.")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            } else if model.didLoad {
                Label("No Matching Parts", systemImage: "magnifyingglass").font(.headline)
                Button("Clear Search") { model.query = "" }.buttonStyle(.borderless)
            } else if model.status == nil, model.error != nil {
                Button("Retry Loading Parts") { model.reload() }.buttonStyle(.borderless)
            }
        }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var recoveryNotice: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label(model.isPartial ? "Partial Library" : "Library Needs Recovery", systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.semibold)).foregroundStyle(style.count)
                Spacer(minLength: 4)
                Button("Refresh") { model.reload() }.disabled(!model.canManage)
                if model.offersReset {
                    Button("Reset Library…", action: model.beginReset).disabled(!model.canReset)
                }
            }.controlSize(.small)
            if let diagnostic = model.recoveryDiagnostic {
                Text(diagnostic).lineLimit(3).help(diagnostic)
            }
            if !model.isPartial && !model.damagedRows.isEmpty {
                Text("Remove damaged copies to restore saving, renaming, and library pack transfer.")
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption).foregroundStyle(.secondary)
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var partList: some View {
        List(selection: $model.selection) {
            ForEach(model.matchingEntries) { entry in
                partRow(entry)
                    .tag(entry.id)
                    .contextMenu { partActions(entry) }
            }
            if !model.damagedRows.isEmpty {
                Section("Damaged Saved Copies") {
                    ForEach(model.damagedRows) { row in damagedRow(row) }
                }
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

    private func damagedRow(_ row: ComponentLibraryStore.DamagedRow) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.circle").foregroundStyle(style.count).padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.label).font(.callout.weight(.semibold)).lineLimit(1)
                Text(row.diagnostic).font(.caption).foregroundStyle(.secondary).lineLimit(3)
            }.help(row.diagnostic)
            Spacer(minLength: 4)
            Button("Remove…", role: .destructive) { model.pendingRemoval = .damaged(row) }
                .controlSize(.small).disabled(!model.canManage).accessibilityLabel("Remove damaged copy \(row.label)")
        }.padding(.vertical, 4)
    }

    private func partRow(_ entry: ComponentLibraryStore.Entry) -> some View {
        let fallbackSymbol = entry.componentID == nil ? "cube"
            : entry.package.manifest.bodies.isEmpty ? "square.and.pencil" : "square.stack.3d.up"
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 6).fill(style.paper)
                if let data = entry.thumbnail, let thumbnail = NSImage(data: data) {
                    Image(nsImage: thumbnail).resizable().scaledToFit()
                } else {
                    Image(systemName: fallbackSymbol).imageScale(.large).foregroundStyle(style.secondary)
                }
            }
            .frame(width: 72, height: 58).clipShape(.rect(cornerRadius: 6))
            .overlay {
                PartLibraryDragSource(id: entry.id, thumbnail: entry.thumbnail, fallbackSymbol: fallbackSymbol) { model.selection = entry.id }
                    .help("Drag this saved copy to the model viewport")
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                Text(entry.name).font(.headline).lineLimit(1).truncationMode(.middle)
                HStack(spacing: 6) {
                    if entry.componentID != nil {
                        Text(entry.package.manifest.bodies.isEmpty ? "Sketch component" : "Component")
                    }
                    Text(entry.capturedAt, format: .dateTime.year().month().day().hour().minute())
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 3).contentShape(.rect)
    }

    @ViewBuilder private func partActions(_ entry: ComponentLibraryStore.Entry) -> some View {
        Button("Rename…") { model.startRename(entry) }.disabled(!model.canRename)
        Button("Export MacCad Part…") { exportPart(entry) }.disabled(!model.canManage)
        Divider()
        Button("Remove…", role: .destructive) { model.pendingRemoval = .saved(entry) }.disabled(!model.canManage)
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
            if let entry = model.selectedEntry {
                Text(entry.componentID == nil ? "Drag the part thumbnail onto the viewport to place it on the XY plane."
                     : "Drag the component into the viewport to place its origin on the XY plane.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Menu("Library Pack") {
                    Button("Import Library Pack…", action: choosePack)
                    Button("Export Library Pack…", action: exportPack)
                }.fixedSize().disabled(!model.canManagePack)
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
    let fallbackSymbol: String
    let select: () -> Void

    func makeNSView(context: Context) -> DragView { DragView() }

    func updateNSView(_ view: DragView, context: Context) {
        view.id = id
        view.thumbnail = thumbnail.flatMap { NSImage(data: $0) }
            ?? NSImage(systemSymbolName: fallbackSymbol, accessibilityDescription: nil)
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
            item.setDraggingFrame(frame, contents: thumbnail)
            beginDraggingSession(with: [item], event: event, source: self).animatesToStartingPositionsOnCancelOrFail = true
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .copy : []
        }
    }
}

private struct PartLibraryResetEditor: View {
    let cancel: () -> Void
    let reset: () -> Void
    @State private var confirmsDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text("Reset Part Library").font(.headline)
            Text("This permanently deletes all saved parts and damaged copies in the library.")
                .font(.callout).fixedSize(horizontal: false, vertical: true)
            Toggle("Permanently delete all saved library copies", isOn: $confirmsDeletion)
                .toggleStyle(.checkbox)
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Reset Library", role: .destructive, action: reset)
                    .disabled(!confirmsDeletion)
            }
        }.padding(18).frame(width: 355)
    }
}

private struct PartLibraryNameEditor: View {
    let editor: PartLibraryModel.NameEditor
    let cancel: () -> Void
    let submit: (String, Set<CADID>) -> Void
    @State private var name: String
    @State private var selectedBodies: Set<CADID>
    @State private var defaultName: String
    @State private var issue: String?
    @FocusState private var nameFocused: Bool

    init(editor: PartLibraryModel.NameEditor, cancel: @escaping () -> Void, submit: @escaping (String, Set<CADID>) -> Void) {
        self.editor = editor; self.cancel = cancel; self.submit = submit
        _name = State(initialValue: editor.initialName)
        _defaultName = State(initialValue: Self.suggestedName(for: editor.selectedBodyIDs, editor: editor))
        _selectedBodies = State(initialValue: editor.selectedBodyIDs)
        _issue = State(initialValue: editor.issue)
    }

    private var title: String {
        if editor.renaming { return "Rename Saved Part" }
        return editor.component == nil ? "Save to Part Library" : "Save Component to Part Library"
    }

    private var canSubmit: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!editor.selectsBodies || !selectedBodies.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            Text(title).font(.headline)
            if editor.selectsBodies {
                ReusableBodiesPicker(choices: editor.bodies, selected: $selectedBodies)
            } else if let component = editor.component {
                LabeledContent("Component", value: component.name).lineLimit(1).help(component.name)
                HStack(spacing: 10) {
                    Text("\(component.bodyCount.formatted()) \(component.bodyCount == 1 ? "body" : "bodies")")
                    Text("\(component.sketchCount.formatted()) \(component.sketchCount == 1 ? "sketch" : "sketches")")
                }
                .font(.caption).foregroundStyle(.secondary)
                .accessibilityIdentifier("library-component-capture-counts")
            }
            if let issue { ErrorBanner(message: issue) }
            TextField("Name", text: $name).focused($nameFocused).onSubmit(save)
            InspectorFooter(cancel: cancel, primaryTitle: editor.renaming ? "Rename" : "Save",
                            primaryDisabled: !canSubmit, primary: save)
        }
        .padding(18).frame(width: 355)
        .onAppear { nameFocused = !editor.selectsBodies || !selectedBodies.isEmpty }
        .onChange(of: selectedBodies) { _, selection in
            let updated = Self.suggestedName(for: selection, editor: editor)
            if name == defaultName { name = updated }
            defaultName = updated
            issue = nil
        }
    }

    private static func suggestedName(for selection: Set<CADID>, editor: PartLibraryModel.NameEditor) -> String {
        if selection.count > 1 { return editor.groupName }
        return editor.bodies.first { selection.contains($0.id) }?.name ?? ""
    }

    private func save() {
        if canSubmit { submit(name, selectedBodies) }
    }
}
