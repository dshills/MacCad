import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

private extension NSAlert {
    struct Button {
        let title: String
        let key: String?
        let destructive: Bool
        init(_ title: String, key: String? = nil, destructive: Bool = false) {
            self.title = title; self.key = key; self.destructive = destructive
        }
    }

    @MainActor static func configured(_ message: String, info: String? = nil, accessory: NSView? = nil,
                                      buttons: [Button]) -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        if let info { alert.informativeText = info }
        alert.accessoryView = accessory
        for spec in buttons {
            let button = alert.addButton(withTitle: spec.title)
            if let key = spec.key { button.keyEquivalent = key }
            if spec.destructive { button.hasDestructiveAction = true }
        }
        return alert
    }

    @MainActor func runSheet(for window: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { reply in beginSheetModal(for: window) { reply.resume(returning: $0) } }
    }
}

@MainActor
final class MacCadWindow: NSWindow, NSDraggingDestination {
    weak var sceneDocument: SceneDocument?
    private struct ProjectDrop: Equatable {
        let sequence: Int
        let url: URL
    }
    private var pendingProjectDrop: ProjectDrop?
    private var openDroppedProject: ((URL) -> Bool)?
    fileprivate let projectDropFeedback = ProjectDropFeedback()

    fileprivate func acceptProjectDrops(open: @escaping (URL) -> Bool) {
        openDroppedProject = open
        registerForDraggedTypes([.fileURL])
    }

    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { draggingUpdated(sender) }
    func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        pendingProjectDrop = projectDrop(from: sender)
        let title = pendingProjectDrop?.url.deletingPathExtension().lastPathComponent
        if projectDropFeedback.title != title { projectDropFeedback.title = title }
        return pendingProjectDrop == nil ? [] : .copy
    }
    func draggingExited(_ sender: NSDraggingInfo?) { clearProjectDrop() }
    func draggingEnded(_ sender: NSDraggingInfo) { clearProjectDrop() }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        defer { clearProjectDrop() }
        guard let drop = projectDrop(from: sender), drop == pendingProjectDrop else { return false }
        return openDroppedProject?(drop.url) == true
    }

    private func projectDrop(from sender: NSDraggingInfo) -> ProjectDrop? {
        let pasteboard = sender.draggingPasteboard
        guard openDroppedProject != nil, attachedSheet == nil, sender.draggingSourceOperationMask.contains(.copy),
              pasteboard.pasteboardItems?.count == 1,
              let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
              urls.count == 1, let url = urls.first, url.isFileURL,
              url.host.map({ $0.isEmpty || $0.lowercased() == "localhost" }) ?? true,
              url.pathExtension.lowercased() == "maccad" else { return nil }
        return ProjectDrop(sequence: sender.draggingSequenceNumber, url: url)
    }

    private func clearProjectDrop() {
        pendingProjectDrop = nil
        if projectDropFeedback.title != nil { projectDropFeedback.title = nil }
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}",
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           attachedSheet == nil, let document = sceneDocument {
            if LearningTours.shared.dismiss(in: document) { return }
            if document.canInspectTimelineChange, document.timelineBuildStory.dismiss() { return }
            if document.faceStart != nil || document.sketch != nil || document.command != nil || document.modelingPlan?.isActive == true
                || document.isPreparingBodyGroupMove || (document.confirmation?.bodyGroupMoveCount ?? 0) > 0
                || document.componentPlacementDraft != nil {
                if !event.isARepeat, document.isRebuildingSketch || !ModelDimensionField.cancelFocusedValue(in: self) {
                    document.cancelCommand()
                }
                return
            }
        }
        super.sendEvent(event)
    }
}

@MainActor
fileprivate final class ProjectDropFeedback: ObservableObject {
    @Published var title: String?
}

private struct ProjectDropBadge: View {
    @ObservedObject var feedback: ProjectDropFeedback
    var body: some View {
        if let title = feedback.title {
            Label("Open \(title)", systemImage: "doc").font(.callout.weight(.semibold)).lineLimit(1)
                .padding(.horizontal, 13).padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1) }
                .padding(.top, 104).allowsHitTesting(false)
        }
    }
}

@MainActor
final class DocumentWindow: NSWindowController, NSWindowDelegate {
    let automationID = UUID().uuidString.lowercased()
    let sceneDocument: SceneDocument
    var agentPreview: MCPPreviewPanel? {
        didSet { agentPreview?.showMCPClient(mcpClient) }
    }
    var mcpClient: MCPClientIdentity? {
        didSet {
            guard oldValue != mcpClient else { return }
            window?.showMCPClient(mcpClient)
            agentPreview?.showMCPClient(mcpClient)
            for panel in panels.values { panel.showMCPClient(mcpClient) }
        }
    }
    let templateName: String?
    var didClose: (() -> Void)?
    var placement: DocumentWindowPlacement?
    private let save: () -> Task<Bool, Never>?
    private let saveCopy: () -> Void
    private let openPartLibrary: (SceneDocument.PartLibraryRequest) -> Void
    private var observations: Set<AnyCancellable> = []
    private var closeApproved = false
    private var checkingClose = false
    private let drawingBodyRequests = PassthroughSubject<ShopDrawingPanel.BodyRequest, Never>()
    private enum PanelKey: Hashable {
        case shopDrawing, assemblyDrawing, explodedDrawing, partsList, buildBook, modelingWorkflows, dependencyInspector

        var helpArticleID: String? {
            switch self {
            case .shopDrawing: "drawing"
            case .assemblyDrawing: "assembly-drawing"
            case .explodedDrawing: "exploded"
            default: nil
            }
        }
    }

    private var panels: [PanelKey: NSPanel] = [:]
    var drawingPanel: NSPanel? { panels[.shopDrawing] }
    var dependencyInspectorPanel: NSPanel? { panels[.dependencyInspector] }
    private(set) var dependencyBrowser: DependencyInspectorBrowser?
    var currentHelpArticle: LearningHelpArticle {
        for (key, panel) in panels where panel.isKeyWindow {
            if let id = key.helpArticleID, let topic = LearningHelp.article(id) { return topic }
        }
        return LearningHelp.context(sceneDocument)
    }

    var activeDocumentPanel: NSPanel? {
        panels.values.first { $0 === NSApp.keyWindow }
    }

    init(document: SceneDocument, openSTEP: @escaping () -> Void,
         exportToFile: @escaping (SceneDocument.ExchangeSaveJob) -> Void,
         openPartLibrary: @escaping (SceneDocument.PartLibraryRequest) -> Void = { _ in },
         openModelingWorkflows: @escaping () -> Void = {},
         dropLibraryPart: @escaping (UUID, SIMD3<Double>) -> Bool = { _, _ in false },
         openDroppedProject: ((URL) -> Bool)? = nil,
         openDesign: @escaping () -> Void = {}, showGallery: @escaping () -> Void = {},
         save: @escaping () -> Task<Bool, Never>?, saveCopy: @escaping () -> Void = {},
         startsTutorial: Bool = false, templateName: String? = nil, untitledName: String = "Untitled",
         attachWorkspace: Bool = !Application.workspaceHidden) {
        self.sceneDocument = document
        self.templateName = templateName
        self.save = save
        self.saveCopy = saveCopy
        self.openPartLibrary = openPartLibrary
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1090, height: 750)
        let startingSize = NSSize(width: min(1050, visible.width - 40), height: min(690, visible.height - 60))
        let window = MacCadWindow(contentRect: NSRect(origin: .zero, size: startingSize),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
        super.init(window: window)
        Application.prepareBackgroundWindow(window)
        window.sceneDocument = document
        if let openDroppedProject { window.acceptProjectDrops(open: openDroppedProject) }
        window.delegate = self
        let initialName = templateName.map { "Untitled \($0)" } ?? untitledName
        let initialTitle = initialName + (startsTutorial ? " — MacCad Tutorial" : " — MacCad")
        window.title = initialTitle
        window.minSize = NSSize(width: 790, height: 460)
        // A background MCP document keeps its normal window lifetime, but
        // renders on demand without attaching the interactive workspace.
        if !attachWorkspace { return }
        window.contentViewController = NSHostingController(rootView:
            WorkspaceView(document: document, openSTEP: openSTEP, exportToFile: exportToFile,
                          openShopDrawing: { [weak self] in self?.showShopDrawing() },
                          openAssemblyDrawing: { [weak self] in self?.showAssemblyDrawing() },
                          openExplodedDrawing: { [weak self] in self?.showExplodedDrawing() },
                          openPartsList: { [weak self] in self?.showPartsList() }, openModelingWorkflows: openModelingWorkflows,
                          chooseImageExport: { [weak self] in self?.chooseImageExport($0) },
                          completeSaveOrExport: { [weak self] in self?.completeSaveOrExport($0, request: $1) },
                          openReusablePart: { [weak self] in self?.chooseReusablePart() },
                          openPartLibrary: openPartLibrary, dropLibraryPart: dropLibraryPart,
                          chooseConfigurationSTLArchive: { [weak self] in self?.chooseConfigurationSTLArchive($0) },
                          chooseConfigurationFabricationPackage: { [weak self] in self?.chooseConfigurationFabricationPackage($0) },
                          openDesign: openDesign, showGallery: showGallery, startsTutorial: startsTutorial)
                .overlay(alignment: .top) { ProjectDropBadge(feedback: window.projectDropFeedback) })
        window.setContentSize(startingSize)
        window.center()
        document.$url.sink { [weak window] url in
            let stem = url?.deletingPathExtension().lastPathComponent
            window?.representedURL = url
            window?.title = stem ?? initialTitle
            window?.tab.title = stem ?? (startsTutorial ? "MacCad Tutorial" : initialName)
            window?.tab.toolTip = url?.path ?? initialTitle
        }.store(in: &observations)
        document.$part.combineLatest(document.$savedRevision).sink { [weak window, weak document] part, saved in
            if document?.url == nil, let title = document?.recoveryTitle {
                window?.title = title + " — MacCad"; window?.tab.title = title; window?.tab.toolTip = title
            }
            window?.isDocumentEdited = part.package.manifest.revision != saved
        }.store(in: &observations)
        document.$dependencyInspectorRequest.compactMap { $0 }.sink { [weak self] in self?.showDependencyInspector($0) }.store(in: &observations)
        document.$part.sink { [weak self] in self?.dependencyBrowser?.update(from: $0) }.store(in: &observations)
    }

    required init?(coder: NSCoder) { nil }

    var canShowSaveOrExport: Bool {
        window?.attachedSheet == nil && activeDocumentPanel?.attachedSheet == nil && sceneDocument.canShowSaveOrExport
    }

    func showSaveOrExport() {
        guard window != nil, canShowSaveOrExport else { return }
        focusDocument()
        sceneDocument.showSaveOrExport()
    }

    func completeSaveOrExport(_ choice: SceneDocument.FileOutput, request: SceneDocument.SaveOrExportRequest) {
        guard let window, window.isVisible, window.attachedSheet == nil else { return }
        guard sceneDocument.canContinueSaveOrExport(choice, from: request) else {
            sceneDocument.report(SketchError.invalid("The document or selection changed. Open Save or Export again."))
            return
        }
        switch choice {
        case .save: _ = save()
        case .saveCopy: saveCopy()
        case .step: sceneDocument.chooseExport(.step)
        case .iges: sceneDocument.chooseExport(.step, iges: true)
        case .stl: sceneDocument.chooseExport(.stl)
        case .printStudio: sceneDocument.printStudioOpen = true
        case .image(let subject): chooseImageExport(subject)
        case .drawing(.shop): showShopDrawing()
        case .drawing(.assembly): showAssemblyDrawing()
        case .drawing(.exploded): showExplodedDrawing()
        case .library: openPartLibrary(.browse)
        }
    }

    func chooseReusablePart() {
        guard let window, window.attachedSheet == nil, sceneDocument.canInsertReusablePart else { return }
        let panel = NSOpenPanel()
        panel.title = "Insert Reusable Part"; panel.prompt = "Choose Part"
        panel.allowedContentTypes = [.macCadPart]; panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            if response == .OK, let url = panel.url { self?.sceneDocument.beginNativeInsertion(from: url) }
        }
    }

    func chooseImageExport(_ subject: SceneDocument.ImageExportSubject) {
        guard let window, window.attachedSheet == nil, sceneDocument.canExportImage(subject) else { return }
        let request: SceneDocument.ImageExportRequest
        do { request = try sceneDocument.imageExportRequest(for: subject) }
        catch { sceneDocument.report(error); return }
        let choices = ViewportPNG.Resolution.allCases, resolution = NSPopUpButton()
        var accessory: NSView?
        if case .solid = request.content {
            resolution.addItems(withTitles: choices.map(\.title))
            if subject == .studio, sceneDocument.studioSettings.framesForHD {
                resolution.selectItem(withTitle: ViewportPNG.Resolution.hd.title)
            }
            resolution.setAccessibilityLabel("Image Resolution")
            let options = NSStackView(views: [NSTextField(labelWithString: "Resolution"), resolution])
            options.orientation = .horizontal; options.spacing = 8; options.frame.size = options.fittingSize
            accessory = options
        }
        MacCadSavePanel.beginSheet(for: window, name: request.filename, types: [.png], title: request.title,
                                   prompt: "Export", allowsOther: false, accessory: accessory) { [weak document = sceneDocument] output in
            let selected = choices.indices.contains(resolution.indexOfSelectedItem) ? choices[resolution.indexOfSelectedItem] : .viewport
            document?.exportImage(request, resolution: selected, to: output,
                                  replacingExisting: FileManager.default.fileExists(atPath: output.path))
        }
    }

    private func chooseConfigurationSTLArchive(_ comparisonID: UUID) {
        let document = sceneDocument
        guard document.canExportConfigurationSTLArchive, document.productConfigurationComparison?.id == comparisonID else { return }
        let name = document.url?.deletingPathExtension().lastPathComponent ?? document.entry?.name ?? "Model"
        chooseConfigurationZIP(title: "Export Configuration STL Archive", name: name + " Configurations.zip") { [weak document] url, replace in
            document?.exportConfigurationSTLArchive(to: url, comparisonID: comparisonID, replacingExisting: replace)
        }
    }

    private func chooseConfigurationFabricationPackage(_ selection: SceneDocument.ConfigurationFabricationSelection) {
        let document = sceneDocument
        guard document.canExportConfigurationFabricationPackage, document.configurationFabricationSelection == selection,
              let row = document.productConfigurationComparison?.rows.first(where: { $0.id == selection.configurationID }) else { return }
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:"))
        let stem = String(row.name.components(separatedBy: forbidden).joined(separator: "-").unicodeScalars.prefix(52))
        chooseConfigurationZIP(title: "Export Fabrication Package", name: stem + " Fabrication.zip") { [weak document] url, replace in
            document?.exportConfigurationFabricationPackage(to: url, selection: selection, replacingExisting: replace)
        }
    }

    private func chooseConfigurationZIP(title: String, name: String, write: @escaping (URL, Bool) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        MacCadSavePanel.beginSheet(for: window, name: name, types: [.zip], title: title, prompt: "Export", allowsOther: false) { url in
            // AppKit confirms replacement of an existing file. The staging writer checks for changes before installing the archive.
            write(url, FileManager.default.fileExists(atPath: url.path))
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow,
           let key = panels.first(where: { $0.value === closing })?.key {
            panels.removeValue(forKey: key)
            if key == .dependencyInspector { dependencyBrowser = nil }
            return
        }
        sceneDocument.macPoly.stop()
        sceneDocument.collaboration?.disconnect()
        agentPreview?.close(); agentPreview = nil
        for panel in panels.values { panel.close() }
        panels.removeAll()
        dependencyBrowser = nil
        LearningTours.shared.remove(in: sceneDocument)
        sceneDocument.cancelOperations()
        didClose?()
    }

    func windowDidResignKey(_ notification: Notification) {
        if let macWindow = notification.object as? NSWindow, macWindow === window {
            sceneDocument.cancelDirectBodyPlacement()
            sceneDocument.cancelComponentPlacementHandle()
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) {
        if let window, notification.object as? NSWindow === window {
            placement?.save(window)
        }
    }

    private func openPanel<Content: View>(_ key: PanelKey, title: String,
                                          preferredSize: NSSize = NSSize(width: 1050, height: 740),
                                          minimumSize: NSSize = NSSize(width: 700, height: 510),
                                          content: () -> Content) {
        if let existing = panels[key] { existing.makeKeyAndOrderFront(nil); return }
        let visible = window?.screen?.visibleFrame.size ?? NSSize(width: 1090, height: 780)
        let size = NSSize(width: min(preferredSize.width, visible.width - 40), height: min(preferredSize.height, visible.height - 60))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.tabbingMode = .disallowed
        Application.prepareBackgroundWindow(panel)
        panel.title = title + " — " + (window?.title ?? "MacCad")
        panel.showMCPClient(mcpClient)
        panel.minSize = minimumSize; panel.isReleasedWhenClosed = false; panel.hidesOnDeactivate = false; panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: content())
        panel.setContentSize(size); panel.center(); panels[key] = panel; panel.makeKeyAndOrderFront(nil)
    }

    func showShopDrawing(body requestedBody: CADID? = nil, section: ShopDrawingLayoutDraft.Section? = nil) {
        guard sceneDocument.canShowShopDrawing else { return }
        let request = (requestedBody ?? sceneDocument.selectedBody).flatMap { bodyID in
            sceneDocument.part.active[bodyID].map { _ in ShopDrawingPanel.BodyRequest(bodyID: bodyID, section: section) }
        }
        if let existing = panels[.shopDrawing] {
            if let request { drawingBodyRequests.send(request) }
            existing.makeKeyAndOrderFront(nil); return
        }
        openPanel(.shopDrawing, title: "Shop Drawing") {
            ShopDrawingPanel(document: sceneDocument, bodyRequests: drawingBodyRequests.eraseToAnyPublisher(),
                             initialRequest: request, openPartsList: { [weak self] in self?.showPartsList() })
        }
    }

    func showAssemblyDrawing() {
        guard sceneDocument.canShowAssemblyDrawing else { return }
        openPanel(.assemblyDrawing, title: "Assembly Drawing", preferredSize: NSSize(width: 1380, height: 880),
                  minimumSize: NSSize(width: 900, height: 600)) { AssemblyDrawingPanel(document: sceneDocument) }
    }

    func showExplodedDrawing() {
        guard sceneDocument.canShowExplodedDrawing else { return }
        openPanel(.explodedDrawing, title: "Exploded Assembly Drawing") { ExplodedAssemblyDrawingPanel(document: sceneDocument) }
    }

    func showBuildBook() {
        guard sceneDocument.canShowPartsList else { return }
        openPanel(.buildBook, title: "Build Book", preferredSize: NSSize(width: 1000, height: 720),
                  minimumSize: NSSize(width: 700, height: 510)) {
            BuildBookPanel(document: sceneDocument)
        }
    }

    func showPartsList() {
        guard sceneDocument.canShowPartsList else { return }
        let hasDensities = sceneDocument.part.package.manifest.bodies.contains { $0.densityKgM3 != nil }
        openPanel(.partsList, title: "Parts List", preferredSize: NSSize(width: hasDensities ? 930 : 746, height: 480),
                  minimumSize: NSSize(width: 530, height: 340)) {
            PartsListPanel(document: sceneDocument, focusDocument: { [weak self] in self?.focusDocument() })
        }
    }

    func showModelingWorkflows(library: ModelingWorkflowLibrary, preview: @escaping (MacCadModelingPlan) throws -> Void) {
        openPanel(.modelingWorkflows, title: "Modeling Workflows", preferredSize: NSSize(width: 700, height: 510),
                  minimumSize: NSSize(width: 550, height: 365)) {
            ModelingWorkflowsPanel(document: sceneDocument, library: library, focusModel: { [weak self] in self?.focusDocument() }, preview: preview)
        }
    }

    private func showDependencyInspector(_ request: SceneDocument.DependencyInspectorRequest) {
        guard window?.attachedSheet == nil else { return }
        if let panel = panels[.dependencyInspector], let dependencyBrowser {
            dependencyBrowser.select(request.root, allowingMissing: true); dependencyBrowser.setDirection(request.direction)
            panel.makeKeyAndOrderFront(nil); return
        }
        let browser = DependencyInspectorBrowser(root: request.root, part: sceneDocument.part)
        browser.setDirection(request.direction); dependencyBrowser = browser
        openPanel(.dependencyInspector, title: "Dependency Inspector", preferredSize: NSSize(width: 700, height: 510),
                  minimumSize: NSSize(width: 530, height: 340)) {
            DependencyInspector(browser: browser, document: sceneDocument) { [weak self] id in
                self?.sceneDocument.revealDependency(id); self?.focusDocument()
            }
        }
    }

    var suggestedFileStem: String {
        sceneDocument.url?.deletingPathExtension().lastPathComponent ?? sceneDocument.recoveryTitle ?? templateName ?? "Untitled"
    }

    var needsCloseCheck: Bool { sceneDocument.dirty || sceneDocument.hasCloseableDraft || sceneDocument.saving }

    static func canRequestClose(_ document: SceneDocument, hasAttachedSheet: Bool) -> Bool {
        !hasAttachedSheet && !document.saving && !document.fileFinalizing
    }

    var canRequestClose: Bool {
        guard let window, !checkingClose else { return false }
        return Self.canRequestClose(sceneDocument, hasAttachedSheet: window.attachedSheet != nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if panels.values.contains(where: { $0 === sender }) { return sender.attachedSheet == nil }
        if closeApproved { return true }
        guard canRequestClose else { return false }
        if !needsCloseCheck && !sceneDocument.hasPendingSaveRecovery { return true }
        Task { [weak self] in
            guard let self, await confirmClose(), sceneDocument.beginCloseFinalization() else { return }
            if sceneDocument.dirty {
                guard await sceneDocument.discardRecovery() else { sceneDocument.abortCloseFinalization(); return }
            } else {
                await sceneDocument.finishPendingSaveRecovery()
            }
            closeApproved = true
            sender.close()
        }
        return false
    }

    func confirmClose() async -> Bool {
        guard let window, canRequestClose else { return false }
        checkingClose = true
        defer { checkingClose = false }
        // Quit and the tab bar can both request a sheet for a background document.
        if sceneDocument.hasCloseableDraft || sceneDocument.dirty { focusDocument() }
        if sceneDocument.hasCloseableDraft {
            let alert = NSAlert.configured("A command is in progress.", info: "Continuing keeps your draft and preview in this window.",
                                           buttons: [.init("Continue Editing", key: "\u{1b}"), .init("Cancel Command and Close")])
            guard await alert.runSheet(for: window) == .alertSecondButtonReturn else { return false }
            sceneDocument.cancelEditing()
        }
        guard sceneDocument.dirty else { return true }
        let alert = NSAlert.configured("Save changes to this document?", info: "Discard removes the unsaved changes in this window.",
                                       buttons: [.init("Save"), .init("Discard", destructive: true), .init("Cancel", key: "\u{1b}")])
        switch await alert.runSheet(for: window) {
        case .alertFirstButtonReturn:
            guard await save()?.value == true else { return false }
            return !sceneDocument.dirty
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }
}

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    // Native tab groups and inspectors need ordered windows and a real responder chain.
    // Keep those windows invisible and let pointer events pass through during hosted tests.
    static func prepareBackgroundWindow(_ window: NSWindow?) {
        guard workspaceHidden else { return }
        window?.alphaValue = 0
        window?.ignoresMouseEvents = true
    }

    fileprivate(set) static var mcpMode: MCPMode = .interactive

    static var reviewOnly: Bool { CommandLine.arguments.contains("--mcp-review") }
    static var workspaceHidden: Bool { mcpMode != .interactive || backgroundTests }

    static var backgroundTests: Bool {
        // Signed MCP verification uses the same offscreen rendering path.
        // A normal release launch must always retain its interactive workspace.
        #if !DEBUG
        guard CommandLine.arguments.contains("--mcp") else { return false }
        #endif
        return ProcessInfo.processInfo.environment["MACCAD_BACKGROUND_TESTS"] == "1"
    }

    private static let stepExtensions = ["step", "stp", "igs", "iges"]
    private static let sketchPasteboardType = NSPasteboard.PasteboardType("org.maccad.sketch-curves")
    private static let sketchClipboardLimit = 32 * 1024 * 1024

    private struct MenuCommand {
        let validate: @MainActor (NSMenuItem) -> Bool
        let run: @MainActor (NSMenuItem) -> Void
    }
    private var menuCommands: [Int: MenuCommand] = [:]
    private var windows: [DocumentWindow] = []
    private let documentTabIdentifier = "org.maccad.part." + UUID().uuidString
    private(set) lazy var learning = LearningCenter(application: self)
    private var workspaceSettings: WorkspaceSettingsController?
    private var launchingEditor = false
    private var quitting = false
    private var opening: [URL: (location: NativeDocumentLocation, window: DocumentWindow)] = [:]
    private let documentRecoveryRoot: URL
    private static func testScratchURL(_ child: String, isDirectory: Bool = false) -> URL? {
        #if DEBUG
        if let scratch = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"], !scratch.isEmpty {
            return URL(fileURLWithPath: scratch, isDirectory: true).appendingPathComponent(child, isDirectory: isDirectory)
        }
        #endif
        return nil
    }
    let engineeringProject = EngineeringProject()
    let designHistory = Application.testScratchURL("DesignHistory-v1").map { DesignHistoryStore(root: $0) } ?? DesignHistoryStore()
    private(set) lazy var modelingWorkflows: ModelingWorkflowLibrary = {
        let file = Self.testScratchURL("Workflows-v1.json")
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("MacCad/Workflows-v1.json")
        return ModelingWorkflowLibrary(file: file)
    }()
    static let temporaryLibraryRoot: URL? = testScratchURL("Part Library", isDirectory: true)
    let componentLibrary = ComponentLibraryStore(root: Application.temporaryLibraryRoot)
    var mcpLibraryImport: (id: UUID, preview: ComponentLibraryStore.ImportPreview)?
    var mcpLibraryRecovery: (id: UUID, reset: ComponentLibraryStore.ResetToken, rows: [ComponentLibraryStore.DamagedRow])?
    private var libraryController: PartLibraryWindow?
    private var partLibraryWindow: PartLibraryWindow {
        if let libraryController { return libraryController }
        let controller = PartLibraryWindow(store: componentLibrary, client: MacCadMCP(application: self), capture: { document, bodies in
            try await document.captureLibraryPart(bodyIDs: bodies)
        }, captureComponent: { document, component in
            try await document.captureLibraryComponent(component)
        }, insert: { [weak self] document, entry in
            self?.insertLibraryPart(entry, into: document, at: .zero) == true
        })
        libraryController = controller
        return controller
    }
    private var libraryHasFocus: Bool {
        guard let window = libraryController?.window else { return false }
        return NSApp.keyWindow === window
    }
    private var disconnectedWithRecovery = false
    fileprivate var mcpOutput: FileHandle?
    fileprivate(set) var mcpToolsets: Set<MacCadMCP.Toolset> = []
    private weak var collaborationServer: MCPServer?
    private var mcpClient: MCPClientIdentity? {
        didSet { for window in windows { window.mcpClient = mcpClient } }
    }
    var legacyEditInProgress = false
    private lazy var geometry = GeometryService(
        resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT", isDirectory: true)
    )

    init(documentRecoveryRoot: URL = RecoveryStore.defaultRoot) {
        self.documentRecoveryRoot = documentRecoveryRoot
        super.init()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        WorkspaceTheme.current.applyAppearance()
        buildMenus()
        NotificationCenter.default.addObserver(self, selector: #selector(requestHelp(_:)),
                                               name: .learningHelpRequested, object: nil)
        if let output = mcpOutput {
            let tools = MacCadMCP(application: self)
            let server = MCPServer(tools: MacCadMCP.sessionTools(mcpToolsets), invoke: tools.call)
            if Self.mcpMode != .headless {
                collaborationServer = server
                server.onInitialize = { [weak self] in self?.mcpClient = $0 }
                server.requestSnapshot = { [weak self] in self?.requestSnapshot ?? [] }
            }
            server.start(output: output) { [weak self] in
                guard let self else { return }
                self.collaborationServer = nil
                self.mcpClient = nil
                for window in self.windows {
                    window.sceneDocument.collaboration?.disconnect()
                    window.agentPreview?.close()
                    window.agentPreview = nil
                    window.sceneDocument.collaboration = nil
                }
                if Self.mcpMode != .interactive {
                    Task { await self.endMonitoredSession() }
                    return
                }
                for window in self.windows where window.sceneDocument.automatedMotor {
                    window.sceneDocument.closeMotor()
                }
                guard self.windows.allSatisfy({ !$0.needsCloseCheck && !$0.sceneDocument.hasPendingSaveRecovery }) else { return }
                NSApp.terminate(nil)
            }
            return
        }
        // Focused hosted tests need neither an untitled document nor recovery UI.
        if Self.workspaceHidden { return }
        if let options = QualificationOptions.from(CommandLine.arguments) {
            let tracker = ViewportPresentations()
            let document = createWindow(presentations: tracker).sceneDocument
            if !QualificationOptions.background { NSApp.activate(ignoringOtherApps: true) }
            Task {
                do {
                    let result = try await ReleaseQualification.run(options, document: document, presentations: tracker) {
                        self.createWindow(presentations: tracker).sceneDocument
                    }
                    try JSONEncoder().encode(result).write(to: options.report, options: .withoutOverwriting)
                    exit(EXIT_SUCCESS)
                } catch {
                    let code = (error as? QualificationFailure)?.rawValue ?? "qualificationIO"
                    FileHandle.standardError.write(Data(("Release qualification failed: " + code + "\n").utf8))
                    exit(EXIT_FAILURE)
                }
            }
            return
        }
        let firstLaunch = windows.isEmpty && NSClassFromString("XCTestCase") == nil && LearningCenter.shouldWelcome()
        if windows.isEmpty { _ = createWindow() }
        NSApp.activate(ignoringOtherApps: true)
        Task { await self.presentRecovery(automatically: true, welcome: firstLaunch) }
    }

    private func endMonitoredSession() async {
        var pending = windows
        for window in pending { window.agentPreview?.close() }
        while !pending.isEmpty {
            var retry: [DocumentWindow] = []
            for window in pending {
                do { try await window.sceneDocument.preserveMCPWork() }
                catch { retry.append(window) }
            }
            guard !retry.isEmpty else { break }
            pending = retry
            FileHandle.standardError.write(Data("MacCad will retry recovery after disconnection.\n".utf8))
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
        }
        disconnectedWithRecovery = true
        NSApp.terminate(nil)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard Self.mcpMode == .headless else { return true }
        openInEditor([])
        return false
    }

    // Launch Services can promote the headless server to a regular app on a
    // Dock click. Keep its documents and stdio private, even for Finder opens.
    private func openInEditor(_ urls: [URL]) {
        NSApp.setActivationPolicy(.accessory)
        let bundle = Bundle.main.bundleURL
        if urls.isEmpty {
            guard !launchingEditor else { return }
            if let editor = NSWorkspace.shared.runningApplications.first(where: {
                $0 != .current && $0.bundleURL == bundle && $0.activationPolicy == .regular && !$0.isTerminated
            }), editor.activate(options: []) { return }
            launchingEditor = true
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        Task {
            defer { if urls.isEmpty { launchingEditor = false } }
            do {
                if urls.isEmpty {
                    _ = try await NSWorkspace.shared.openApplication(at: bundle, configuration: configuration)
                } else {
                    _ = try await NSWorkspace.shared.open(urls, withApplicationAt: bundle, configuration: configuration)
                }
            } catch {
                FileHandle.standardError.write(Data("MacCad could not open the editor: \(error.localizedDescription)\n".utf8))
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if DEBUG
        // Closing a fixture window must not end the hosted XCTest process.
        if NSClassFromString("XCTestCase") != nil { return false }
        #endif
        return mcpOutput == nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if disconnectedWithRecovery { return .terminateNow }
        guard !quitting else { return .terminateLater }
        // Save before a sequence of confirmation sheets changes the frontmost model.
        let front = current ?? windows.first { $0.window?.isMainWindow == true }
            ?? windows.first { $0.window?.isVisible == true } ?? windows.last
        if let front, let window = front.window { front.placement?.save(window) }
        guard windows.contains(where: { $0.needsCloseCheck || $0.sceneDocument.hasPendingSaveRecovery }) else {
            return .terminateNow
        }
        quitting = true
        Task {
            defer { quitting = false }
            let pending = windows
            var accepted: [ObjectIdentifier: (CADID, UInt64)] = [:]
            var locked: [SceneDocument] = []
            @MainActor func deny() {
                for document in locked { document.abortCloseFinalization() }
                sender.reply(toApplicationShouldTerminate: false)
            }
            for window in pending {
                guard await window.confirmClose() else { deny(); return }
                let manifest = window.sceneDocument.part.package.manifest
                accepted[ObjectIdentifier(window)] = (manifest.documentId, manifest.revision)
            }
            guard pending == windows, windows.allSatisfy({ window in
                let doc = window.sceneDocument, manifest = doc.part.package.manifest
                guard let (id, revision) = accepted[ObjectIdentifier(window)] else { return false }
                return doc.canFinalizeClose && manifest.documentId == id && manifest.revision == revision
            }) else { deny(); return }
            for window in pending {
                guard window.sceneDocument.beginCloseFinalization() else { deny(); return }
                locked.append(window.sceneDocument)
            }
            if locked.allSatisfy({ !$0.dirty }) {
                for doc in locked { await doc.finishPendingSaveRecovery() }
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            do {
                var discards: [RecoveryStore.QuitDiscard] = []
                for doc in locked { discards.append(contentsOf: try await doc.prepareRecoveryForQuit()) }
                try await RecoveryStore.commitQuitDiscards(discards, in: documentRecoveryRoot)
            } catch {
                deny()
                (current?.sceneDocument ?? locked.last)?.report(error)
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var current: DocumentWindow? {
        if libraryHasFocus || workspaceSettings?.window?.isKeyWindow == true || learning.window?.isKeyWindow == true { return nil }
        return windows.first { $0.window === NSApp.keyWindow || $0.activeDocumentPanel != nil }
            ?? windows.first { $0.window === NSApp.mainWindow }
    }

    private var closeTarget: DocumentWindow? {
        guard let active = NSApp?.keyWindow ?? NSApp?.mainWindow else { return nil }
        return windows.first { $0.window === active }
    }

    private var activeSketchDocument: SceneDocument? {
        guard let current, current.window?.attachedSheet == nil, current.sceneDocument.showsSketchCanvas else { return nil }
        return current.sceneDocument
    }

    private var tabAnchor: NSWindow? {
        if let window = current?.window { return window }
        // Finder and Open can deliver multiple documents before a key window exists.
        return NSApp.orderedWindows.first { $0 is MacCadWindow && $0.tabbingIdentifier == documentTabIdentifier && $0.isVisible }
    }

    private var unusedDocumentName: String {
        let names = Set(windows.compactMap { $0.window?.tab.title })
        var name = "Untitled", number = 1
        while names.contains(name) {
            number += 1
            name = "Untitled \(number)"
        }
        return name
    }

    private func createWindow(presentations: ViewportPresentations? = nil, startsTutorial: Bool = false,
                              templateName: String? = nil, mode: DocumentOpeningMode = .preferred,
                              beside anchor: NSWindow? = nil) -> DocumentWindow {
        let target = mode == .tabs ? (anchor ?? tabAnchor) : nil
        let attachWorkspace = !Self.workspaceHidden || mcpOutput == nil
        let document = SceneDocument(geometry: geometry, recoveryRoot: documentRecoveryRoot)
        document.qualificationPresentations = presentations
        let controller = DocumentWindow(document: document, openSTEP: { [weak self] in self?.openSTEP() },
                                        exportToFile: { [weak self, weak document] job in
            if let document { self?.chooseExportDestination(document, job: job) }
        }, openPartLibrary: { [weak self, weak document] request in
            self?.partLibraryWindow.show(for: document, capturing: request == .captureBodies,
                                         capturingComponent: request == .captureComponent)
        }, openModelingWorkflows: { [weak self, weak document] in
            if let self, let document, let target = self.windows.first(where: { $0.sceneDocument === document }) {
                self.presentModelingWorkflows(for: target)
            }
        }, dropLibraryPart: { [weak self, weak document] id, origin in
            guard let self, let document else { return false }
            return self.dropLibraryPart(id, into: document, at: origin)
        }, openDroppedProject: { [weak self, weak document] url in
            guard let self, !self.quitting,
                  let target = self.windows.first(where: { $0.sceneDocument === document }) else { return false }
            self.openPart(at: url, beside: target.window)
            return true
        }, openDesign: { [weak self] in self?.chooseDesign() },
           showGallery: { [weak self] in self?.learning.show(.gallery) },
           save: { [weak self, weak document] in
            document.flatMap { self?.save($0) }
        }, saveCopy: { [weak self, weak document] in
            if let document { _ = self?.save(document, asCopy: true) }
        }, startsTutorial: startsTutorial, templateName: templateName, untitledName: unusedDocumentName,
           attachWorkspace: attachWorkspace)
        if presentations == nil, mcpOutput == nil, !Self.workspaceHidden, NSClassFromString("XCTestCase") == nil {
            let placement = DocumentWindowPlacement()
            controller.placement = placement
            if windows.isEmpty { placement.restore(controller) }
        }
        controller.didClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            if self.windows.count == 1, let window = controller.window {
                controller.placement?.save(window)
            }
            self.libraryController?.clearTarget(controller.sceneDocument)
            self.engineeringProject.archives[controller.sceneDocument.projectHistory.sessionId] = nil
            self.windows.removeAll { $0 === controller }
            if controller.sceneDocument.collaboration != nil { self.collaborationServer?.requestsChanged() }
            self.opening = self.opening.filter { $0.value.window !== controller }
        }
        controller.mcpClient = mcpClient
        windows.append(controller)
        if presentations != nil, QualificationOptions.background, let window = controller.window {
            QualificationOptions.showInCorner(window)
        } else if Self.mcpMode == .preview {
            presentLivePreview(controller)
        } else if attachWorkspace {
            controller.present(in: mode, beside: target, identifier: documentTabIdentifier)
        }
        return controller
    }

    @objc private func dispatchMenuCommand(_ sender: NSMenuItem) {
        menuCommands[sender.tag]?.run(sender)
    }

    // AppKit also calls this action from the native tab bar's + button.
    @objc private func newDocument() { if !quitting { _ = createWindow() } }
    @objc private func newWindow() { if !quitting { _ = createWindow(mode: .windows) } }
    @objc func newWindowForTab(_ sender: Any?) { if !quitting { _ = createWindow(mode: .tabs) } }
    @objc private func newFromTemplate(_ sender: NSMenuItem) {
        guard !quitting, let title = sender.representedObject as? String, let template = PartTemplate(rawValue: title) else { return }
        createWindow(templateName: title).sceneDocument.openTemplate(template)
    }
    @objc private func requestHelp(_ note: Notification) {
        guard !quitting, let id = note.object as? String else { return }
        learning.show(.help, article: id)
    }

    func startDesigning() {
        learning.close()
        if windows.isEmpty && !quitting { _ = createWindow() }
    }

    /// Start in a fresh, independent document. Resume prefers the live practice
    /// copy so any edits made while the guide was hidden remain in place.
    func openLearning(tour requested: LearningTour? = nil, example: LearningExample? = nil,
                      teach: Bool = false, resume: Bool = false) async throws -> DocumentWindow {
        guard !quitting else { throw MCPFailure("MacCad is closing.") }
        let tours = LearningTours.shared
        let tour = requested ?? (teach ? LearningTour.allCases.first { $0.exampleNumber == example?.id } : nil)
        if resume, let tour, let existing = windows.last(where: { tours.canResume(tour, in: $0.sceneDocument) }) {
            try tours.control("resume", in: existing.sceneDocument)
            if !Self.workspaceHidden { existing.focusDocument() }
            if Self.mcpMode == .preview, existing.agentPreview?.isVisible == false {
                presentLivePreview(existing)
            }
            return existing
        }
        let model = example ?? tour?.exampleNumber.flatMap { LearningGallery.shared.example($0) }
        guard model != nil || tour == .firstPart else { throw MCPFailure("This example is unavailable.") }
        let controller = createWindow(templateName: model?.title ?? "Tutorial Plate")
        let document = controller.sceneDocument
        if let model {
            await document.openLearningExample(model).value
            guard windows.contains(where: { $0 === controller }) else { throw MCPFailure("Practice window closed.") }
            if let error = document.error {
                controller.window?.close()
                throw MCPFailure(error)
            }
        }
        if let tour { tours.start(tour, in: document, resume: resume) }
        else if teach, let model { tours.exercise(model, in: document) }
        return controller
    }

    private func showSheet<Content: View>(_ title: String, for source: DocumentWindow? = nil, when allowed: KeyPath<SceneDocument, Bool>,
                                          minimum: NSSize, preferred: NSSize,
                                          content: (SceneDocument, @escaping () -> NSWindow?) -> Content) {
        guard !quitting, let owner = source ?? current, let parent = owner.window, parent.attachedSheet == nil,
              owner.sceneDocument[keyPath: allowed] else { return }
        let sheet = NSPanel(contentRect: .zero, styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        sheet.title = title
        sheet.contentView = NSHostingView(rootView: content(owner.sceneDocument) { [weak parent, weak sheet] in
            guard let parent, let sheet, parent.attachedSheet === sheet else { return nil }
            parent.endSheet(sheet)
            return parent
        })
        sheet.contentMinSize = minimum
        sheet.setContentSize(NSSize(width: min(preferred.width, max(minimum.width, parent.frame.width - 40)),
                                    height: min(preferred.height, max(minimum.height, parent.frame.height - 90))))
        parent.beginSheet(sheet)
    }

    private func presentRecovery(_ kind: SolidRecoverySheet.Kind) {
        showSheet(kind == .turning ? "Recover Turning" : "Recover Plate", when: \.canRecoverSolid,
                  minimum: NSSize(width: 760, height: 510), preferred: NSSize(width: 1030, height: 660)) { doc, close in
            let client = MacCadMCP(application: self)
            return SolidRecoverySheet(kind: kind, document: doc, client: client) { inspected, linked in
                guard close() != nil, let inspected else { return }
                do {
                    switch inspected {
                    case .turning(let turned): _ = try client.openTurningPreview(turned, linked: linked, in: doc)
                    case .plate(let recovered): try recovered.source.validate(); _ = try client.openRecipePreview(recovered.plan, from: doc)
                    }
                } catch { doc.report(error) }
            }
        }
    }

    private var requestSnapshot: [MCPServer.Object] {
        windows.compactMap { window in
            guard let collaboration = window.sceneDocument.collaboration else { return nil }
            return MacCadMCP.queueInfo(collaboration, document: window.automationID)
        }
    }

    private func presentLivePreview(_ window: DocumentWindow) {
        let document = window.sceneDocument
        if let panel = window.agentPreview {
            panel.orderFrontRegardless()
            return
        }
        let collaboration = Collaboration(document: document, following: Self.mcpMode == .preview && !Self.reviewOnly)
        document.collaboration = collaboration
        collaboration.onChange = { [weak self] in self?.collaborationServer?.requestsChanged() }
        let panel = MCPPreviewPanel(document: document, collaboration: collaboration, useEditorSelection: Self.mcpMode == .interactive)
        panel.draft.canFollow = !Self.reviewOnly
        panel.draft.writeInProgress = { [weak self] in self?.legacyEditInProgress == true }
        panel.saveAs = { [weak self, weak document] in
            if let document { _ = self?.save(document, asCopy: true) }
        }
        window.agentPreview = panel
        if Self.backgroundTests {
            panel.setFrameOrigin(NSPoint(x: -25000, y: -25000))
            panel.alphaValue = 0
        }
        panel.orderFrontRegardless()
        collaborationServer?.requestsChanged()
    }

    @objc private func showLivePreview(_ sender: NSMenuItem) {
        guard let window = current, collaborationServer != nil,
              !legacyEditInProgress, Self.mcpMode == .interactive else { return }
        presentLivePreview(window)
        if sender.tag == 1 {
            do { try window.agentPreview?.draft.pinSelection() }
            catch { window.sceneDocument.report(error) }
        }
    }

    @objc func showDesignChecks() {
        showSheet("Design Checks", when: \.canReviewChecks, minimum: NSSize(width: 760, height: 520),
                  preferred: NSSize(width: 1050, height: 750)) { doc, close in
            DesignChecksSheet(document: doc, client: MacCadMCP(application: self)) { _ = close() }
        }
    }

    @objc func rightAngleDrive() {
        showSheet("Right-Angle Drive", when: \.canStartFeature, minimum: NSSize(width: 580, height: 450),
                  preferred: NSSize(width: 620, height: 462)) { doc, close in
            RightAngleDriveView(document: doc, client: MacCadMCP(application: self)) { _ = close() }
        }
    }

    @objc func driveEngineering() {
        showSheet("Drive Engineering", when: \.canStartFeature, minimum: NSSize(width: 780, height: 540),
                  preferred: NSSize(width: 1030, height: 710)) { doc, close in
            DriveEngineeringView(document: doc) { _ = close() }
        }
    }

    @objc func virtualProduction() { current?.sceneDocument.openPrecisionInspection(production: true) }
    @objc func precisionInspection() { current?.sceneDocument.openPrecisionInspection() }

    @objc private func showWorkspaceSettings() {
        if workspaceSettings == nil {
            workspaceSettings = WorkspaceSettingsController { [weak self] in self?.tabAnchor }
            Self.prepareBackgroundWindow(workspaceSettings?.window)
        }
        workspaceSettings?.showWindow(nil)
        workspaceSettings?.window?.makeKeyAndOrderFront(nil)
    }

    @objc func closeDocument() {
        if learning.window?.isKeyWindow == true { learning.close(); return }
        if let window = workspaceSettings?.window, window.isKeyWindow {
            window.performClose(nil)
            return
        }
        if libraryHasFocus {
            if partLibraryWindow.canClose { partLibraryWindow.window?.performClose(nil) }
            return
        }
        if let panel = current?.activeDocumentPanel { panel.performClose(nil); return }
        if !quitting, let closeTarget, closeTarget.canRequestClose { closeTarget.window?.performClose(nil) }
    }

    private func chooseOpenURL(types: [UTType], treatsPackagesAsDirectories: Bool? = nil) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = types; panel.allowsMultipleSelection = false
        if let treatsPackagesAsDirectories { panel.treatsFilePackagesAsDirectories = treatsPackagesAsDirectories }
        return panel.runModal() == .OK ? panel.url : nil
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !quitting else { return }
        if Self.mcpMode == .headless { openInEditor(urls) }
        else { urls.forEach(openFile) }
    }

    private var stepFileTypes: [UTType] { Self.stepExtensions.compactMap { UTType(filenameExtension: $0) } }

    private func chooseDesign() {
        guard !quitting, let url = chooseOpenURL(types: [.macCadPart] + stepFileTypes, treatsPackagesAsDirectories: false) else { return }
        openFile(at: url)
    }

    private func openFile(at url: URL) {
        guard !quitting else { return }
        let suffix = url.pathExtension.lowercased()
        if suffix == "maccad" { openPart(at: url) }
        else if Self.stepExtensions.contains(suffix) { createWindow().sceneDocument.openSTEP(url, asNewDocument: true) }
    }

    private func openPart(at url: URL, beside anchor: NSWindow? = nil) {
        let location = NativeDocumentLocation(url)
        if let existing = windowClaiming(location) { existing.focusDocument(); return }
        let window = createWindow(beside: anchor)
        opening[location.url] = (location, window)
        let operation = window.sceneDocument.openPart(location.url)
        Task { [weak self, weak window] in
            await operation.value
            if self?.opening[location.url]?.window === window { self?.opening[location.url] = nil }
        }
    }

    private func windowClaiming(_ location: NativeDocumentLocation, ignoring document: SceneDocument? = nil) -> DocumentWindow? {
        windows.first { $0.sceneDocument !== document && $0.sceneDocument.ownsNativeLocation(location) }
            ?? opening.values.first { $0.window.sceneDocument !== document && $0.location.matches(location) }?.window
    }

    var mcpWindows: [DocumentWindow] { windows }

    func mcpNewWindow(template: PartTemplate? = nil) throws -> DocumentWindow {
        guard !quitting else { throw MCPFailure("MacCad is closing.") }
        let window = createWindow(templateName: template?.rawValue)
        if !Self.workspaceHidden { NSApp.activate(ignoringOtherApps: true) }
        return window
    }

    func mcpOpen(_ url: URL) async throws -> DocumentWindow {
        let location = NativeDocumentLocation(url)
        if let existing = windowClaiming(location) {
            guard opening.values.allSatisfy({ $0.window !== existing }) else { throw MCPFailure("The document is already opening.") }
            if !Self.workspaceHidden { existing.focusDocument() }
            if Self.mcpMode == .preview, existing.agentPreview?.isVisible == false {
                presentLivePreview(existing)
            }
            return existing
        }
        let controller = try mcpNewWindow()
        opening[location.url] = (location, controller)
        defer { opening[location.url] = nil }
        await controller.sceneDocument.openPart(location.url).value
        guard controller.sceneDocument.url != nil else {
            let message = controller.sceneDocument.error ?? "MacCad did not open the document."
            controller.window?.close()
            throw MCPFailure(message)
        }
        return controller
    }

    func mcpSave(_ document: SceneDocument, to url: URL, overwrite: Bool) async throws {
        let location = NativeDocumentLocation(url)
        guard windowClaiming(location, ignoring: document) == nil else {
            throw MCPFailure("The destination is already open in another MacCad window.")
        }
        guard !document.editing, document.canSave,
              await document.savePart(to: location.url, replacingExisting: overwrite).value else {
            throw MCPFailure(document.error ?? "The document could not be saved.")
        }
    }

    private func reload(_ document: SceneDocument, from url: URL, label: String) -> Task<Void, Never>? {
        if document.dirty {
            let alert = NSAlert.configured("Discard unsaved changes?",
                                           info: "MacCad will validate the saved document before replacing this window’s contents.",
                                           buttons: [.init("Cancel"), .init(label)])
            guard alert.runModal() == .alertSecondButtonReturn else { return nil }
        }
        return document.openPart(url, replacing: true)
    }

    private func presentRecovery(automatically: Bool, welcome: Bool = false) async {
        guard !quitting else { return }
        let offers = await RecoveryStore.offers(in: documentRecoveryRoot)
        if welcome, !quitting, offers.isEmpty, windows.count == 1, let document = windows.first?.sceneDocument,
           document.url == nil, !document.dirty, document.canStartFeature, learning.window == nil {
            // First launch is a one-time invitation. The user can explicitly opt back in.
            if LearningCenter.preferences.object(forKey: LearningCenter.launchKey) == nil {
                LearningCenter.preferences.set(false, forKey: LearningCenter.launchKey)
            }
            learning.show(.welcome)
        }
        guard !quitting, !automatically || !offers.isEmpty else { return }
        guard !offers.isEmpty else {
            NSAlert.configured("No documents to recover.", buttons: [.init("OK")]).runModal()
            return
        }
        let options = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 365, height: 29))
        options.setAccessibilityLabel("Recovery snapshot")
        for offer in offers {
            let stamp = offer.entry.date.formatted(date: .abbreviated, time: .shortened)
            options.addItem(withTitle: "\(offer.entry.title) · \(stamp)" + (offer.divergent ? " · Potentially divergent" : ""))
        }
        let action = NSAlert.configured("Recover Unsaved Documents", info: "Choose a snapshot from an interrupted editing session.",
                                        accessory: options, buttons: [.init("Recover"), .init("Discard Snapshot"), .init("Later")]).runModal()
        guard !quitting, action != .alertThirdButtonReturn, offers.indices.contains(options.indexOfSelectedItem) else { return }
        do {
            let claim = try RecoveryStore.claim(offers[options.indexOfSelectedItem], in: documentRecoveryRoot)
            if action == .alertFirstButtonReturn {
                let package = try await claim.load()
                if !quitting { createWindow().sceneDocument.openCopy(package, claim: claim) }
            } else if action == .alertSecondButtonReturn {
                try claim.discard()
            }
        } catch {
            current?.sceneDocument.report(error)
        }
    }

    private var textUndoEditor: NSTextView? {
        guard let window = NSApp.keyWindow, let editor = window.firstResponder as? NSTextView else { return nil }
        if current?.sceneDocument.showsSketchCanvas == true, ModelDimensionField.hasFocusedCommittedValue(in: window) { return nil }
        return editor
    }

    @objc private func undo() { if let editor = textUndoEditor { editor.undoManager?.undo() } else { current?.sceneDocument.undo() } }
    @objc private func redo() { if let editor = textUndoEditor { editor.undoManager?.redo() } else { current?.sceneDocument.redo() } }

    @objc private func selectAllInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText { editor.selectAll(sender) }
        else if let document = activeSketchDocument { document.selectAllSketchCurves() }
        else { NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: sender) }
    }

    @objc private func copyInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText { editor.copy(sender); return }
        guard let document = activeSketchDocument else {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: sender); return
        }
        guard document.canCopySketchCurves else { return }
        do {
            let data = try JSONEncoder().encode(document.copySketchCurves())
            guard data.count <= Self.sketchClipboardLimit else {
                throw SketchError.invalid("Select fewer curves to copy to the clipboard.")
            }
            let item = NSPasteboardItem()
            guard item.setData(data, forType: Self.sketchPasteboardType) else {
                throw SketchError.invalid("The selected curves could not be copied.")
            }
            NSPasteboard.general.clearContents()
            guard NSPasteboard.general.writeObjects([item]) else {
                throw SketchError.invalid("The selected curves could not be written to the clipboard.")
            }
        } catch { document.report(error) }
    }

    @objc private func pasteInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText { editor.paste(sender); return }
        guard let document = activeSketchDocument else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender); return
        }
        guard document.canPasteSketchCurves else { return }
        let unsupported = SketchError.invalid("The clipboard does not contain a supported MacCad sketch.")
        guard let data = NSPasteboard.general.data(forType: Self.sketchPasteboardType), data.count <= Self.sketchClipboardLimit else {
            document.report(unsupported); return
        }
        do { document.beginSketchPaste(try JSONDecoder().decode(SketchClipboardPayload.self, from: data)) }
        catch { document.report(unsupported) }
    }

    @objc private func deleteInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText { editor.deleteBackward(sender) }
        else if current?.window?.attachedSheet == nil { current?.sceneDocument.deleteSelectedSketchCurves() }
    }

    @objc private func cancelCommand() {
        if learning.window?.isKeyWindow == true { learning.close(); return }
        guard let current else { return }
        if current.window?.isKeyWindow == true, current.window?.attachedSheet == nil,
           LearningTours.shared.dismiss(in: current.sceneDocument) { return }
        if let dependencyPanel = current.dependencyInspectorPanel, dependencyPanel === NSApp.keyWindow {
            dependencyPanel.performClose(nil); return
        }
        if !current.sceneDocument.isRebuildingSketch, current.sceneDocument.sketchTools.marquee == nil,
           let window = current.window, ModelDimensionField.cancelFocusedValue(in: window) { return }
        current.sceneDocument.cancelCommand()
    }

    private func save(_ document: SceneDocument, asCopy: Bool = false) -> Task<Bool, Never>? {
        guard document.canSave, let destination = saveDestination(for: document, asCopy: asCopy) else { return nil }
        let initial = document.savePart(to: destination, asCopy: asCopy)
        return Task { [weak self, weak document] in
            var attempt = initial
            while !(await attempt.value) {
                guard let self, let document, document.canSave else { return false }
                if let message = document.saveLocationFailure {
                    let alert = NSAlert.configured("The document couldn’t be saved.", info: message + " Your changes are still open.",
                                                   buttons: [.init("Cancel", key: "\u{1b}"), .init("Save a Copy…")])
                    guard alert.runModal() == .alertSecondButtonReturn else { return false }
                } else if document.saveConflict, let source = document.url {
                    let alert = NSAlert.configured("The saved document changed.", info: "Save your changes to a copy, or reload the current file.",
                                                   buttons: [.init("Cancel"), .init("Save a Copy…"), .init("Reload…")])
                    switch alert.runModal() {
                    case .alertSecondButtonReturn: break
                    case .alertThirdButtonReturn:
                        return await self.reload(document, from: source, label: "Reload")?.value != nil && !document.dirty
                    default: return false
                    }
                } else {
                    return false
                }
                guard let copy = self.saveDestination(for: document, asCopy: true) else { return false }
                attempt = document.savePart(to: copy, asCopy: true)
            }
            return true
        }
    }

    private func saveDestination(for document: SceneDocument, asCopy: Bool) -> URL? {
        if let url = document.url, !asCopy { return url }
        let name = windows.first { $0.sceneDocument === document }?.templateName
        let base = document.url?.deletingPathExtension().lastPathComponent ?? document.recoveryTitle ?? name ?? "Untitled"
        guard let chosen = MacCadSavePanel.choose(name: base + (asCopy ? " Copy" : "") + ".maccad", types: [.macCadPart]) else { return nil }
        let canonical = chosen.standardizedFileURL
        guard windowClaiming(NativeDocumentLocation(canonical), ignoring: document) == nil else {
            document.report(SketchError.invalid("That document is already open. Choose another destination."))
            return nil
        }
        return canonical
    }

    private func inspectSTL() {
        guard let window = current?.window, let document = current?.sceneDocument else { return }
        MacCadOpenPanel.beginSheet(for: window, types: [UTType(filenameExtension: "stl") ?? .data],
                                   prompt: "Inspect Reference") { [weak document] url in
            document?.meshInspection = MeshInspection(url: url)
        }
    }

    private func openSTEP() { chooseSTEP(addingTo: nil) }

    private func insertLibraryPart(_ entry: ComponentLibraryStore.Entry, into document: SceneDocument,
                                   at origin: SIMD3<Double>) -> Bool {
        guard !quitting, let target = windows.first(where: { $0.sceneDocument === document }),
              let window = target.window, window.attachedSheet == nil,
              document.beginLibraryInsertion(entry, at: origin) != nil else { return false }
        target.focusDocument()
        return true
    }

    private func dropLibraryPart(_ id: UUID, into document: SceneDocument,
                                 at origin: SIMD3<Double>) -> Bool {
        guard !quitting, document.canInsertReusablePart else { return false }
        let source = document.part.evaluationID, component = document.activeComponentID
        Task { @MainActor [weak self, weak document] in
            guard let self else { return }
            do {
                let entries = try await self.componentLibrary.catalog().entries
                guard let document, document.part.evaluationID == source, document.activeComponentID == component,
                      document.canInsertReusablePart else { return }
                guard let entry = entries.first(where: { $0.id == id }) else {
                    document.report(SketchError.invalid("That part is no longer in the library."))
                    return
                }
                _ = self.insertLibraryPart(entry, into: document, at: origin)
            } catch {
                if let document, document.part.evaluationID == source, document.canInsertReusablePart { document.report(error) }
            }
        }
        return true
    }

    private func chooseSTEP(addingTo document: SceneDocument?) {
        guard !quitting, let url = chooseOpenURL(types: stepFileTypes) else { return }
        if let document { document.openSTEP(url) } else { openFile(at: url) }
    }

    private var sketchDXFType: UTType { UTType(filenameExtension: "dxf") ?? .data }

    @objc private func importSketchDXF() {
        guard let current, let window = current.window, window.attachedSheet == nil,
              current.sceneDocument.canImportSketchDXF else { return }
        let document = current.sceneDocument
        let planes = DatumPlane.allCases
        let plane = NSPopUpButton()
        plane.addItems(withTitles: planes.map(\.rawValue))
        plane.selectItem(withTitle: document.sketchDatum.rawValue)
        let units = SketchDXF.Unit.allCases
        let unit = NSPopUpButton()
        unit.addItems(withTitles: ["Use File Units"] + units.map(\.rawValue))
        let panel = NSOpenPanel()
        panel.title = "Import Sketch DXF"
        panel.prompt = "Open Sketch"
        panel.allowedContentTypes = [sketchDXFType]
        panel.allowsMultipleSelection = false
        panel.accessoryView = sketchDXFOptions([("Sketch plane", plane), ("Source units", unit)])
        panel.isAccessoryViewDisclosed = true
        panel.beginSheetModal(for: window) { [weak document] response in
            guard response == .OK, let url = panel.url, planes.indices.contains(plane.indexOfSelectedItem) else { return }
            let index = unit.indexOfSelectedItem - 1
            document?.importSketchDXF(url, plane: planes[plane.indexOfSelectedItem],
                                      unit: units.indices.contains(index) ? units[index] : nil)
        }
    }

    @objc private func exportSketchDXF() {
        guard !quitting, let target = current, let window = target.window, window.attachedSheet == nil else { return }
        Task { [weak self, weak target, weak window] in
            guard let target, let window else { return }
            let document = target.sceneDocument
            guard let options = await document.sketchDXFExportOptions(), let self, !quitting,
                  current === target, window.attachedSheet == nil else { return }
            showSketchDXFSavePanel(for: document, in: window, options: options)
        }
    }

    private func showSketchDXFSavePanel(for document: SceneDocument, in window: NSWindow,
                                       options: SceneDocument.SketchDXFExportOptions) {
        let units = SketchDXF.Unit.allCases, unit = NSPopUpButton(), profile = NSPopUpButton()
        unit.addItems(withTitles: units.map(\.rawValue)); unit.selectItem(withTitle: document.unit.rawValue)
        var rows = [("Output units", unit)]
        if !options.regions.isEmpty {
            profile.addItems(withTitles: [options.contourScopeTitle] + options.regions.map(\.title))
            profile.selectItem(at: 0)
            rows.insert(("Profile", profile), at: 0)
        }
        MacCadSavePanel.beginSheet(for: window, name: options.name + ".dxf", types: [sketchDXFType],
                                   title: "Export Sketch DXF", prompt: "Export", accessory: sketchDXFOptions(rows)) { [weak document] url in
            guard let document, units.indices.contains(unit.indexOfSelectedItem) else { return }
            let outputUnit = units[unit.indexOfSelectedItem]
            let index = options.regions.isEmpty ? 0 : profile.indexOfSelectedItem
            guard (0...options.regions.count).contains(index) else { return }
            let region = index == 0 ? nil : options.regions[index - 1].reference
            Task {
                do { try await document.exportSketchDXF(to: url, unit: outputUnit, options: options, region: region) }
                catch is CancellationError { return }
                catch { document.report(error) }
            }
        }
    }

    private func sketchDXFOptions(_ rows: [(String, NSPopUpButton)]) -> NSView {
        let grid = NSGridView(views: rows.map { title, control in
            control.setAccessibilityLabel(title)
            return [NSTextField(labelWithString: title), control]
        })
        grid.column(at: 0).xPlacement = .trailing; grid.columnSpacing = 12; grid.rowSpacing = 7
        grid.frame.size = grid.fittingSize
        return grid
    }

    private func exportReview(_ format: String, tabletop: Bool = false) {
        guard let target = current, let window = target.window, window.attachedSheet == nil else { return }
        let revision = target.sceneDocument.part.package.manifest.revision
        MacCadSavePanel.beginSheet(for: window, name: "\(target.suggestedFileStem).\(format)",
                                   types: [UTType(filenameExtension: format) ?? .data],
                                   message: tabletop ? "Place the assembly on a level surface at model scale. Send the USDZ to iPhone or iPad and open it in AR Quick Look." : format == "html"
                                       ? "Share a standalone 3D view of the visible solids and saved exploded layout. Opens offline in a WebGL 2 browser."
                                       : "Export visible assembled solids with body finishes and the active Studio decal.") { url in
            Task { @MainActor in
                do {
                    _ = try await MacCadMCP(application: self).export(.init(values: [
                        "format": format, "path": url.path, "revision": revision, "overwrite": true, "tabletop": tabletop
                    ]), from: target)
                } catch { _ = await NSAlert(error: error).beginSheetModal(for: window) }
            }
        }
    }

    private func chooseExport(_ format: SceneDocument.ExchangeFormat) {
        if let current, current.window?.attachedSheet == nil { current.sceneDocument.chooseExport(format) }
    }

    private func chooseExportDestination(_ document: SceneDocument, job: SceneDocument.ExchangeSaveJob) {
        guard !job.bodyIDs.isEmpty, let target = windows.first(where: { $0.sceneDocument === document }),
              let window = target.window, window.attachedSheet == nil else { return }
        target.focusDocument()
        MacCadSavePanel.beginSheet(for: window, name: job.fileName,
                                   types: [UTType(filenameExtension: job.fileExtension) ?? .data]) { [weak document] url in
            document?.exportSelection(job, to: url)
        }
    }

    private func selectBodyFromNavigator() {
        guard let controller = current, let window = controller.window else { return }
        let document = controller.sceneDocument
        let records = document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }
        if records.count == 1, let record = records.first { document.selectBody(record.id); return }
        guard !records.isEmpty else { return }
        let choice = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 270, height: 26))
        choice.setAccessibilityLabel("Body")
        let names = document.bodyDisplayNames
        for record in records {
            choice.menu?.addItem(NSMenuItem(title: names.label(for: record.id, includingVisibility: true), action: nil, keyEquivalent: ""))
        }
        if let selected = records.firstIndex(where: { $0.id == document.selectedBody }) { choice.selectItem(at: selected) }
        let alert = NSAlert.configured("Select a Body", accessory: choice, buttons: [.init("Select"), .init("Cancel")])
        alert.window.initialFirstResponder = choice
        alert.beginSheetModal(for: window) { result in
            if result == .alertFirstButtonReturn, records.indices.contains(choice.indexOfSelectedItem) {
                document.selectBody(records[choice.indexOfSelectedItem].id)
            }
        }
    }

    private func presentModelingWorkflows(for target: DocumentWindow) {
        let document = target.sceneDocument
        target.showModelingWorkflows(library: modelingWorkflows) { [weak self, weak document] plan in
            guard let self, let document else { return }
            try MacCadMCP(application: self).beginPlan(plan, in: document, revision: document.part.package.manifest.revision)
        }
    }

    private var hasNoSheet: Bool { current?.window?.attachedSheet == nil }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard !quitting else { return false }
        let doc = current?.sceneDocument
        switch menuItem.action {
        case #selector(dispatchMenuCommand(_:)):
            return menuCommands[menuItem.tag]?.validate(menuItem) ?? true
        case #selector(closeDocument):
            if learning.window?.isKeyWindow == true || workspaceSettings?.window?.isKeyWindow == true { return true }
            if libraryHasFocus { return partLibraryWindow.canClose }
            if let panel = current?.activeDocumentPanel { return panel.attachedSheet == nil }
            return closeTarget?.canRequestClose == true
        case #selector(showLivePreview(_:)):
            guard collaborationServer != nil, !legacyEditInProgress, let doc, hasNoSheet else { return false }
            return doc.collaboration != nil || (doc.canStartFeature && !doc.saving)
        case #selector(showDesignChecks): return doc?.canReviewChecks == true && hasNoSheet
        case #selector(rightAngleDrive), #selector(driveEngineering): return doc?.canStartFeature == true
        case #selector(precisionInspection), #selector(virtualProduction): return doc?.canStartFeature == true && doc?.part.active.isEmpty == false
        case #selector(importSketchDXF): return hasNoSheet && doc?.canImportSketchDXF == true
        case #selector(exportSketchDXF): return hasNoSheet && doc?.sketchDXFExportName != nil
        case #selector(undo), #selector(redo):
            let isUndo = menuItem.action == #selector(undo), editor = textUndoEditor
            menuItem.title = (isUndo ? "Undo" : "Redo") + (editor == nil && doc?.showsSketchCanvas == true ? " Sketch Edit" : "")
            if let editor { return isUndo ? editor.undoManager?.canUndo == true : editor.undoManager?.canRedo == true }
            return isUndo ? doc?.canUndo == true : doc?.canRedo == true
        case #selector(selectAllInWorkspace):
            if NSApp.keyWindow?.firstResponder is NSText { menuItem.title = "Select All"; return true }
            if let doc = activeSketchDocument { menuItem.title = "Select All Sketch Curves"; return doc.canSelectAllSketchCurves }
            menuItem.title = "Select All"
            return NSApp.target(forAction: #selector(NSText.selectAll(_:)), to: nil, from: menuItem) != nil
        case #selector(deleteInWorkspace):
            if let editor = NSApp.keyWindow?.firstResponder as? NSText { menuItem.title = "Delete"; return editor.isEditable }
            menuItem.title = "Delete Selected Curves"
            return hasNoSheet && doc?.canDeleteSketchSelection == true
        case #selector(copyInWorkspace), #selector(pasteInWorkspace):
            let copying = menuItem.action == #selector(copyInWorkspace), label = copying ? "Copy" : "Paste"
            let textAction = copying ? #selector(NSText.copy(_:)) : #selector(NSText.paste(_:))
            if let editor = NSApp.keyWindow?.firstResponder as? NSText {
                menuItem.title = label; return copying ? editor.selectedRange.length > 0 : editor.isEditable
            }
            if let doc = activeSketchDocument {
                menuItem.title = "\(label) Sketch Curves"
                return copying ? doc.canCopySketchCurves
                    : doc.canPasteSketchCurves && NSPasteboard.general.availableType(from: [Self.sketchPasteboardType]) != nil
            }
            menuItem.title = label
            return NSApp.target(forAction: textAction, to: nil, from: menuItem) != nil
        case #selector(cancelCommand): return learning.window?.isKeyWindow == true || current != nil
        default: return true
        }
    }

    // Index the actual items once, before AppKit adds window and system commands.
    // Keep stable titles even when a toggle updates its menu label.
    private(set) var centerTitles: [String] = []
    private var centerItems: [String: NSMenuItem] = [:]
    private var centerPredicates: [String: @MainActor (SceneDocument) -> Bool] = [:]
    private var centerSheets: [String: @MainActor (DocumentWindow) -> Void] = [:]

    func centerPath(_ title: String) -> String? {
        if title == "Field Fit" { return "File → Scan Studio" }
        return centerItems[title]?.menu?.title
    }

    func centerAllows(_ title: String, in doc: SceneDocument) -> Bool {
        // Evaluate the document condition without the palette's own sheet.
        switch title {
        case "Field Fit", "Import Sketch DXF": return doc.canStartFeature && !doc.editing
        case "Export Sketch DXF": return doc.sketchDXFExportName != nil
        case "Parameters": return !doc.editing
        case "Design Checks": return doc.canReviewChecks
        case "Show Model Edges": return doc.canLightModel && doc.modelLighting != .classic && !doc.viewportShowsTangentEdges
        case "Show Exploded View": return doc.canToggleExplodedView
        case "Export GLB", "Export STEP", "Export IGES", "Export STL or 3MF", "Export Interactive 3D",
             "Export USDZ", "Export for iPhone AR", "MacPoly Live Link": return doc.exportReady
        case "Sketch Workspace": return doc.workspace != .sketch && doc.workspaceSwitchReady
        case "Solid Workspace": return doc.workspace != .solid && doc.workspaceSwitchReady
        default:
            if centerPath(title) == "Model Lighting" { return doc.canLightModel }
            return centerPredicates[title]?(doc) ?? true
        }
    }

    func performCenterRoute(_ title: String, for doc: SceneDocument, help: String? = nil) {
        // A tab can change, a document can close or a new sheet can open while dismissing.
        guard !quitting, let owner = windows.first(where: { $0.sceneDocument === doc }),
              let window = owner.window, window.attachedSheet == nil,
              current === owner || (NSApp.mainWindow == nil && NSApp.keyWindow == nil),
              !doc.commandSearch, !doc.editing, centerAllows(title, in: doc) else { return }
        // AppKit can briefly have no key or main window when the palette goes away.
        // Present directly on the originating document, never an unrelated active tab.
        if let present = centerSheets[title] {
            present(owner)
            return
        }
        if title == "MacCad Help Center", let help {
            learning.show(.help, query: help)
            return
        }
        if title == "Field Fit" {
            showSheet("Scan Studio", for: owner, when: \.canStartFeature, minimum: .init(width: 860, height: 540),
                      preferred: .init(width: 1100, height: 730)) { document, close in
                ScanStudioPanel(document: document, close: close, stage: .rim)
            }
            return
        }
        guard current === owner, let item = centerItems[title], let action = item.action, validateMenuItem(item) else { return }
        NSApp.sendAction(action, to: self, from: item)
    }

    private func buildMenus() {
        menuCommands.removeAll()
        centerSheets.removeAll()
        var nextTag = 1
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let m = NSMenu(title: title), item = NSMenuItem()
            item.submenu = m; main.addItem(item); return m
        }
        func add(_ title: String, _ selector: Selector, key: String = "", modifiers: NSEvent.ModifierFlags? = nil,
                 tag: Int = 0, target: AnyObject? = self, to menu: NSMenu) {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.target = target; item.tag = tag
            if let modifiers { item.keyEquivalentModifierMask = modifiers }
            menu.addItem(item)
        }
        func cmd(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags? = nil, to menu: NSMenu,
                 when validate: @escaping @MainActor (NSMenuItem) -> Bool = { _ in true },
                 run: @escaping @MainActor () -> Void) {
            let tag = nextTag; nextTag += 1
            menuCommands[tag] = MenuCommand(validate: validate, run: { _ in run() })
            add(title, #selector(dispatchMenuCommand(_:)), key: key, modifiers: modifiers, tag: tag, to: menu)
        }
        func docCmd(_ title: String, key: String = "", modifiers: NSEvent.ModifierFlags? = nil, to menu: NSMenu,
                    noSheet: Bool = false, when pred: @escaping @MainActor (SceneDocument) -> Bool = { _ in true },
                    run: @escaping @MainActor (SceneDocument) -> Void) {
            centerPredicates[title.replacingOccurrences(of: "…", with: "")] = pred
            cmd(title, key: key, modifiers: modifiers, to: menu, when: { [weak self] _ in
                guard let self, let doc = self.current?.sceneDocument else { return false }
                return (!noSheet || self.hasNoSheet) && pred(doc)
            }, run: { [weak self] in
                guard let self, !noSheet || self.hasNoSheet, let doc = self.current?.sceneDocument else { return }
                run(doc)
            })
        }
        func toggleCmd(_ offTitle: String, on onTitle: String, key: String = "", modifiers: NSEvent.ModifierFlags? = nil,
                       to menu: NSMenu, isOn: @escaping @MainActor (SceneDocument) -> Bool,
                       when pred: @escaping @MainActor (SceneDocument) -> Bool,
                       run: @escaping @MainActor (SceneDocument) -> Void) {
            cmd(offTitle, key: key, modifiers: modifiers, to: menu, when: { [weak self] item in
                let doc = self?.current?.sceneDocument
                item.title = doc.map(isOn) == true ? onTitle : offTitle
                return doc.map(pred) == true
            }) { [weak self] in if let doc = self?.current?.sceneDocument { run(doc) } }
        }
        func sheetCmd<V: View>(_ title: String, to menu: NSMenu, when allowed: KeyPath<SceneDocument, Bool>,
                               extra: @escaping @MainActor (SceneDocument) -> Bool = { _ in true },
                               min: NSSize, pref: NSSize,
                               content: @escaping @MainActor (SceneDocument, @escaping () -> NSWindow?) -> V) {
            let sheetTitle = title.replacingOccurrences(of: "…", with: "")
            centerSheets[sheetTitle] = { [weak self] owner in
                guard extra(owner.sceneDocument) else { return }
                self?.showSheet(sheetTitle, for: owner, when: allowed, minimum: min, preferred: pref, content: content)
            }
            docCmd(title, to: menu, noSheet: true, when: { $0[keyPath: allowed] && extra($0) }) { [weak self] _ in
                guard let self, let owner = self.current else { return }
                self.centerSheets[sheetTitle]?(owner)
            }
        }

        let appMenu = menu("MacCad")
        add("About MacCad", #selector(NSApplication.orderFrontStandardAboutPanel(_:)), target: nil, to: appMenu)
        appMenu.addItem(.separator())
        add("Settings…", #selector(showWorkspaceSettings), key: ",", to: appMenu)
        appMenu.addItem(.separator())
        add("Quit MacCad", #selector(NSApplication.terminate(_:)), key: "q", target: nil, to: appMenu)

        let file = menu("File")
        add("New", #selector(newDocument), key: "n", to: file)
        add("New Tab", #selector(newWindowForTab(_:)), key: "t", to: file)
        add("New Window", #selector(newWindow), key: "n", modifiers: [.command, .shift], to: file)
        let templates = NSMenu(title: "New from Template")
        for template in PartTemplate.allCases {
            let item = NSMenuItem(title: template.rawValue, action: #selector(newFromTemplate(_:)), keyEquivalent: "")
            item.target = self; item.representedObject = template.rawValue; templates.addItem(item)
        }
        let templateMenuItem = NSMenuItem(title: templates.title, action: nil, keyEquivalent: "")
        templateMenuItem.submenu = templates; file.addItem(templateMenuItem)
        cmd("Open Lightweight Project…", to: file) { [weak self] in
            guard let self, !self.quitting, let url = ProjectWorkbench.choose() else { return }
            Task {
                do { _ = try await ProjectArchive.open(url, in: self, lightweight: true) }
                catch { NSAlert(error: error).runModal() }
            }
        }
        cmd("Open Project…", to: file) { [weak self] in
            guard let self, !self.quitting, let url = ProjectWorkbench.choose() else { return }
            Task {
                do { _ = try await ProjectArchive.open(url, in: self) }
                catch { NSAlert(error: error).runModal() }
            }
        }
        cmd("Open…", key: "o", to: file) { [weak self] in self?.chooseDesign() }
        docCmd("Save", key: "s", to: file, noSheet: true, when: \.canSave) { [weak self] doc in _ = self?.save(doc) }
        docCmd("Save a Copy…", to: file, noSheet: true, when: \.canSave) { [weak self] doc in _ = self?.save(doc, asCopy: true) }
        cmd("Save or Export…", to: file, when: { [weak self] _ in self?.current?.canShowSaveOrExport == true }) { [weak self] in
            self?.current?.showSaveOrExport()
        }
        sheetCmd("Design History…", to: file, when: \.canReviewDesign, min: NSSize(width: 680, height: 480), pref: NSSize(width: 920, height: 640)) { [weak self] doc, close in
            DesignHistorySheet(document: doc, store: self?.designHistory ?? DesignHistoryStore()) { [weak self] package in
                guard let self, let parent = close() else { return }
                if let package, !self.quitting { self.createWindow(beside: parent).sceneDocument.openCopy(package) }
            }
        }
        docCmd("Duplicate", to: file, when: \.canDuplicate) { [weak self] doc in
            if self?.quitting == false { self?.createWindow().sceneDocument.openCopy(doc.part.package) }
        }
        docCmd("Revert to Saved…", to: file, when: { $0.url != nil && !$0.editing && !$0.saving }) { [weak self] doc in
            if let url = doc.url { _ = self?.reload(doc, from: url, label: "Revert") }
        }
        cmd("Recover Unsaved Documents…", to: file) { [weak self] in Task { await self?.presentRecovery(automatically: false) } }
        file.addItem(.separator())
        docCmd("Insert Reusable Part…", to: file, noSheet: true, when: \.canInsertReusablePart) { [weak self] _ in self?.current?.chooseReusablePart() }
        cmd("Part Library…", to: file) { [weak self] in
            guard let self, !self.libraryHasFocus else { return }
            self.partLibraryWindow.show(for: self.current?.sceneDocument)
        }
        docCmd("Save to Part Library…", to: file, noSheet: true, when: \.canCaptureLibraryPart) { [weak self] doc in
            self?.partLibraryWindow.show(for: doc, capturing: true)
        }
        docCmd("Save Component to Part Library…", to: file, noSheet: true, when: { $0.libraryComponentCaptureChoice != nil }) { [weak self] doc in
            self?.partLibraryWindow.show(for: doc, capturingComponent: true)
        }
        cmd("Open STEP or IGES…", to: file) { [weak self] in self?.openSTEP() }
        docCmd("Import STEP or IGES…", to: file, when: { !$0.editing }) { [weak self] doc in self?.chooseSTEP(addingTo: doc) }
        sheetCmd("Scan Studio…", to: file, when: \.canStartFeature,
                 min: NSSize(width: 860, height: 540), pref: NSSize(width: 1100, height: 730)) { doc, close in
            ScanStudioPanel(document: doc, close: close)
        }
        sheetCmd("Photo References…", to: file, when: \.canStartFeature,
                 min: NSSize(width: 860, height: 540), pref: NSSize(width: 1100, height: 730)) { doc, close in
            PhotoReferencePanel(document: doc, close: close)
        }
        docCmd("Inspect STL Reference…", to: file, noSheet: true, when: { !$0.editing }) { [weak self] _ in self?.inspectSTL() }
        docCmd("Export STEP…", key: "e", to: file, noSheet: true, when: \.canChooseExport) { [weak self] _ in self?.chooseExport(.step) }
        docCmd("Export IGES…", to: file, noSheet: true, when: \.canChooseExport) { doc in doc.chooseExport(.step, iges: true) }
        docCmd("Print Studio…", to: file, noSheet: true, when: \.canChooseExport) { $0.printStudioOpen = true }
        docCmd("Export STL or 3MF…", to: file, noSheet: true, when: \.canChooseExport) { [weak self] _ in self?.chooseExport(.stl) }
        sheetCmd("Verify Drawing…", to: file, when: \.canReviewDesign,
                 min: NSSize(width: 880, height: 575), pref: NSSize(width: 1120, height: 710)) { doc, close in
            DrawingVerificationSheet(document: doc, close: { _ = close() })
        }
        sheetCmd("MacPoly Live Link…", to: file, when: \.canChooseExport,
                 min: NSSize(width: 760, height: 478), pref: NSSize(width: 910, height: 565)) { doc, close in
            MacPolySheet(document: doc, link: doc.macPoly) { _ = close() }
        }
        docCmd("Export GLB…", to: file, noSheet: true, when: \.canChooseExport) { [weak self] _ in self?.exportReview("glb") }
        docCmd("Export Interactive 3D…", to: file, noSheet: true, when: \.canChooseExport) { [weak self] _ in self?.exportReview("html") }
        docCmd("Export for iPhone AR…", to: file, noSheet: true, when: \.canChooseExport) { [weak self] _ in self?.exportReview("usdz",tabletop:true) }
        docCmd("Export USDZ…", to: file, noSheet: true, when: \.canChooseExport) { [weak self] _ in self?.exportReview("usdz") }
        add("Import Sketch DXF…", #selector(importSketchDXF), to: file)
        add("Export Sketch DXF…", #selector(exportSketchDXF), to: file)
        for (label, subject) in [("Export Viewport PNG…", SceneDocument.ImageExportSubject.viewport),
                                 ("Export Selected Part PNG…", .selectedPart),
                                 ("Export Sketch PNG…", .sketch),
                                 ("Export Studio PNG…", .studio)] {
            docCmd(label, to: file, noSheet: true, when: { $0.canExportImage(subject) }) { [weak self] _ in self?.current?.chooseImageExport(subject) }
        }
        sheetCmd("Cinema Timeline…", to: file, when: \.canExportMovie,
                 min: NSSize(width: 795, height: 530), pref: NSSize(width: 1000, height: 675)) { doc, close in
            CinemaEditor(document: doc, close: close)
        }
        docCmd("Export Animation…", to: file, when: \.canExportMovie) { $0.chooseMovie() }
        docCmd("Shop Drawing…", to: file, when: \.canShowShopDrawing) { [weak self] _ in self?.current?.showShopDrawing() }
        docCmd("Assembly Drawing…", to: file, when: \.canShowAssemblyDrawing) { [weak self] _ in self?.current?.showAssemblyDrawing() }
        docCmd("Exploded Assembly Drawing…", to: file, when: \.canShowExplodedDrawing) { [weak self] _ in self?.current?.showExplodedDrawing() }
        docCmd("Build Book…", to: file, when: \.canShowPartsList) { [weak self] _ in self?.current?.showBuildBook() }
        docCmd("Parts List…", to: file, when: \.canShowPartsList) { [weak self] _ in self?.current?.showPartsList() }
        file.addItem(.separator())
        add("Close", #selector(closeDocument), key: "w", to: file)

        let edit = menu("Edit")
        add("Undo", #selector(undo), key: "z", to: edit)
        add("Redo", #selector(redo), key: "Z", modifiers: [.command, .shift], to: edit)
        edit.addItem(.separator())
        add("Cut", #selector(NSText.cut(_:)), key: "x", target: nil, to: edit)
        add("Copy", #selector(copyInWorkspace(_:)), key: "c", to: edit)
        add("Paste", #selector(pasteInWorkspace(_:)), key: "v", to: edit)
        add("Select All", #selector(selectAllInWorkspace(_:)), key: "a", to: edit)
        add("Delete Selected Curves", #selector(deleteInWorkspace(_:)), key: "\u{8}", modifiers: [], to: edit)
        docCmd("Find in Navigator", key: "f", to: edit, when: \.canFindInNavigator) { $0.findInNavigator() }
        add("Cancel Command", #selector(cancelCommand), key: "\u{1b}", modifiers: [], to: edit)

        let modeling = menu("Model")
        docCmd("Find Command…", key: "k", to: modeling, when: \.canFindCommand) { $0.showCommandSearch() }
        sheetCmd("Script Studio…", to: modeling, when: \.canReviewDesign,
                 min: NSSize(width: 880, height: 560), pref: NSSize(width: 1180, height: 765)) { doc, close in
            ScriptStudioSheet(document: doc, close: { _ = close() })
        }
        docCmd("Parameters…", to: modeling, when: \.canEditParameters) { $0.beginParameterEditing() }
        docCmd("Add Component…", to: modeling, noSheet: true, when: \.canManageComponents) { $0.requestComponentCreation() }
        docCmd("Move Component…", to: modeling, noSheet: true, when: { $0.canBeginComponentPlacement($0.activeComponentID) }) { $0.requestComponentPlacement() }
        docCmd("Dependency Inspector…", to: modeling, noSheet: true, when: { $0.dependencySelection != nil }) { $0.requestDependencyInspector() }
        cmd("Modeling Workflows…", to: modeling, when: { [weak self] _ in self?.current != nil }) { [weak self] in
            if let current = self?.current { self?.presentModelingWorkflows(for: current) }
        }
        docCmd("Product Configurations…", to: modeling, when: \.canEditProductConfigurations) { $0.beginProductConfigurations() }
        docCmd("New Sketch", to: modeling, when: { $0.canStartFeature && !$0.commandSearch }) { $0.beginSketch(plane: $0.sketchDatum) }
        docCmd("3D Sketch…", to: modeling, when: \.canStartFeature) { $0.startSpatialSketch() }
        docCmd("Spatial Sweep & Loft…", to: modeling, when: \.canStartFeature) { $0.beginSpatialLoft() }
        docCmd("Surface…", to: modeling, noSheet: true, when: \.canStartFeature) { $0.surfaceEditor = .starter }
        docCmd("Sculpt…", to: modeling, noSheet: true, when: \.canStartFeature) { $0.sculptEditor = SculptEditorItem() }
        docCmd("Shape Study…", to: modeling, noSheet: true, when: \.canStartFeature) { $0.shapeStudyOpen = true }
        docCmd("Sketch on Face", to: modeling, when: { $0.canRequestFaceTool(.sketch) }) { $0.requestFaceTool(.sketch) }
        docCmd("Engrave Text…", to: modeling, when: { $0.canRequestFaceTool(.engrave) }) { $0.requestFaceTool(.engrave) }
        docCmd("Wrap on Cylinder or Cone…", to: modeling, when: { $0.wrapSelection != nil }) { $0.wrapEditor = $0.wrapSelection }
        cmd("Edit Faces…", to: modeling, when: { [weak self] item in
            let doc = self?.current?.sceneDocument, edit = doc?.localFaceSelection
            item.title = edit?.menuTitle ?? "Edit Faces…"
            return doc?.canStartFeature == true && edit != nil
        }) { [weak self] in if let doc = self?.current?.sceneDocument { doc.localFaceEditor = doc.localFaceSelection } }
        modeling.addItem(.separator())
        for kind in ModelCommand.Kind.allCases {
            docCmd(kind.rawValue + "…", to: modeling, when: { $0.canRequestModelTool(kind) }) { $0.requestModelTool(kind) }
            if kind == .hole {
                docCmd("Hole from Sketch Plane…", to: modeling, noSheet: true, when: { $0.canBeginSketchPlaneHole && !$0.commandSearch }) { $0.beginSketchPlaneHole() }
            }
        }
        modeling.addItem(.separator())
        docCmd("Capture Intersecting Targets", to: modeling, noSheet: true, when: \.canCaptureIntersectingProfileTargets) { $0.captureIntersectingProfileTargets() }
        docCmd("Make Independent…", to: modeling, noSheet: true, when: \.canMakeInstanceIndependent) { $0.beginMakeInstanceIndependent() }
        docCmd("Motor Drive…", to: modeling, when: \.canBeginMotor) { $0.beginMotor() }
        docCmd("Assembly Constraints…", to: modeling, when: { $0.canStartFeature && !$0.part.active.isEmpty }) { $0.mechanismOpen = true }
        docCmd("Rolled Sheet…", to: modeling, when: \.canStartFeature) { $0.startRolledSheet() }
        docCmd("Gusset Plate…", to: modeling, when: \.canStartFeature) { $0.startGussetPlate() }
        docCmd("Frame Designer…", to: modeling, when: \.canStartFeature) { $0.startFrameDesigner() }
        docCmd("Flexible Components…", to: modeling, when: \.canStartFeature) { $0.flexibleOpen = true }
        docCmd("Linkage Study…", to: modeling, when: \.canRunLinkage) { $0.linkageOpen = true }
        docCmd("Motion Designer…", to: modeling, when: \.canStartFeature) { $0.motionDesignerOpen = true }
        docCmd("Cam Designer…", to: modeling, when: \.canStartFeature) { $0.camDesignerOpen = true }
        docCmd("Motion Sequence…", to: modeling, when: \.canOpenCompound) { $0.openMotionSequence() }
        docCmd("Drive Playground…", to: modeling, when: \.canOpenCompound) { $0.openDrivePlayground() }
        docCmd("Construction Planner…", to: modeling, when: \.canStartFeature) { $0.constructionPlannerOpen = true }
        docCmd("Writing Machine…", to: modeling, when: \.canStartFeature) { $0.writingMachineOpen = true }
        docCmd("Mechanical Acoustics…", to: modeling, when: \.canStartFeature) { $0.acousticEditorOpen = true }
        docCmd("Flexible Motion…", to: modeling, when: \.canStartFeature) { $0.flexibleMotionOpen = true }
        docCmd("Mechanical Score…", to: modeling, when: \.canStartFeature) { $0.mechanicalScoreOpen = true }
        docCmd("Rose Engine…", to: modeling, when: \.canStartFeature) { $0.roseEngineOpen = true }
        docCmd("Ornamental Geometry…", to: modeling, when: \.canStartFeature) { $0.ornamentalGeometryOpen = true }
        docCmd("Connected Drive…", to: modeling, when: \.canOpenCompound) { $0.openConnectedDrive() }
        docCmd("Synthesize Linkage…", to: modeling, when: \.canStartFeature) { $0.synthesisOpen = true }
        add("Right-Angle Drive…", #selector(rightAngleDrive), to: modeling)
        add("Drive Engineering…", #selector(driveEngineering), to: modeling)
        add("Precision Inspection…", #selector(precisionInspection), to: modeling)
        add("Virtual Production…", #selector(virtualProduction), to: modeling)
        docCmd("Digital Factory…", to: modeling, when: \.canOpenFactory) { $0.openFactory() }
        docCmd("Robot Cell…", to: modeling, when: \.canOpenRobot) { $0.openRobot() }
        docCmd("Machine Loads…", to: modeling, when: \.canOpenCompound) { $0.openDynamics() }
        docCmd("Experience…", to: modeling, when: \.canOpenCompound) { $0.openExperience() }
        docCmd("Compound Motion…", to: modeling, when: \.canOpenCompound) { $0.showMachineControls() }
        docCmd("Structural Study…", to: modeling, when: { $0.canStartFeature && !$0.part.active.isEmpty }) { $0.openStructuralStudy() }
        docCmd("Optimize Under Load…", to: modeling, when: \.canOptimizeLoads) { $0.openLoadOptimization() }
        docCmd("Suspension Study…", to: modeling, when: \.canStartFeature) { $0.openSuspension() }
        docCmd("Assembly Motion…", to: modeling, when: \.canEditAssemblyMotion) { $0.beginAssemblyMotion() }
        docCmd("Move Joint", to: modeling, when: \.canMoveJoint) { $0.beginMovingJoint() }
        docCmd("Recover Turning…", to: modeling, noSheet: true, when: \.canRecoverSolid) { [weak self] _ in self?.presentRecovery(.turning) }
        docCmd("Recover Plate…", to: modeling, noSheet: true, when: \.canRecoverSolid) { [weak self] _ in self?.presentRecovery(.plate) }
        sheetCmd("Place Fasteners…", to: modeling, when: \.canStartFeature, extra: { !$0.part.active.isEmpty },
                 min: NSSize(width: 680, height: 530), pref: NSSize(width: 780, height: 630)) { [weak self] doc, close in
            FastenerPlacementSheet(document: doc, client: MacCadMCP(application: self ?? Application())) { _ = close() }
        }
        sheetCmd("Mechanical Design…", to: modeling, when: \.canStartFeature, min: NSSize(width: 780, height: 530), pref: NSSize(width: 900, height: 620)) { [weak self] doc, close in
            MechanicalDesignSheet(document: doc, client: MacCadMCP(application: self ?? Application())) { _ = close() }
        }
        sheetCmd("Engineering Review…", to: modeling, when: \.canStartFeature, extra: { $0.part.active.count > 1 || $0.part.package.manifest.interferenceDecisions != nil },
                 min: NSSize(width: 800, height: 560), pref: NSSize(width: 1000, height: 720)) { [weak self] doc, close in
            EngineeringReviewSheet(document: doc, client: MacCadMCP(application: self ?? Application())) { _ = close() }
        }
        sheetCmd("Assembly Lens…", to: modeling, when: \.canStartFeature, extra: { !$0.part.active.isEmpty },
                 min: NSSize(width: 810, height: 530), pref: NSSize(width: 990, height: 735)) { doc, close in
            AssemblyLensSheet(document: doc) { _ = close() }
        }
        sheetCmd("Engineering Project…", to: modeling, when: \.canReviewDesign, min: NSSize(width: 790, height: 540), pref: NSSize(width: 998, height: 710)) { [weak self] doc, close in
            ProjectWorkbench(document: doc, client: MacCadMCP(application: self ?? Application())) { _ = close() }
        }
        sheetCmd("Linked Assemblies…", to: modeling, when: \.canReviewDesign, min: NSSize(width: 710, height: 500), pref: NSSize(width: 900, height: 590)) { [weak self] doc, close in
            LinkedAssemblySheet(document: doc, client: MacCadMCP(application: self ?? Application())) { _ = close() }
        }
        sheetCmd("Linked Dimensions…", to: modeling, when: \.canLinkDimensions, min: NSSize(width: 710, height: 500), pref: NSSize(width: 900, height: 590)) { [weak self] doc, close in
            LinkedDimensionsSheet(document: doc, client: MacCadMCP(application: self ?? Application())) { _ = close() }
        }
        docCmd("Physics Playground…", to: modeling, when: \.canMoveJoint) { $0.beginPhysicsPlayground() }
        sheetCmd("My Workshop…", to: modeling, when: \.canStartFeature,
                 min: NSSize(width: 760, height: 530), pref: NSSize(width: 1000, height: 720)) { doc, close in
            WorkshopSheet(document: doc) { _ = close() }
        }
        sheetCmd("Engineering Toolbox…", to: modeling, when: \.canReviewDesign,
                 min: NSSize(width: 720, height: 515), pref: NSSize(width: 930, height: 635)) { doc, close in
            EngineeringToolboxSheet(document: doc, close: close)
        }
        sheetCmd("Engineering Dashboard…", to: modeling, when: \.canReviewDesign,
                 min: NSSize(width: 675, height: 470), pref: NSSize(width: 880, height: 650)) { doc, close in
            EngineeringDashboardSheet(document: doc, close: { _ = close() })
        }
        sheetCmd("Concept Studio…", to: modeling, when: \.canReviewDesign, extra: { !$0.part.active.isEmpty },
                 min: NSSize(width: 810, height: 570), pref: NSSize(width: 1080, height: 760)) { doc, close in
            ConceptStudioSheet(document: doc, close: { _ = close() })
        }
        sheetCmd("Compare Finishes…", to: modeling, when: \.canReviewDesign, extra: { !$0.part.active.isEmpty },
                 min: NSSize(width: 740, height: 540), pref: NSSize(width: 1080, height: 860)) { doc, close in
            CompareFinishesSheet(document: doc) { _ = close() }
        }
        if mcpOutput != nil, Self.mcpMode == .interactive {
            add("Live Preview…", #selector(showLivePreview(_:)), to: modeling)
            add("Pin Selection for Agent", #selector(showLivePreview(_:)), tag: 1, to: modeling)
        }
        add("Design Checks…", #selector(showDesignChecks), to: modeling)
        docCmd("Manufacturing Checks…", to: modeling, when: \.canBeginManufacturingChecks) { $0.beginManufacturingChecks() }
        docCmd("Measure", to: modeling, when: { !$0.editing }) { $0.measure() }

        let view = menu("View")
        for (index, workspace) in SceneDocument.Workspace.allCases.enumerated() {
            cmd(workspace.rawValue + " Workspace", key: String(index + 1), to: view, when: { [weak self] item in
                guard let doc = self?.current?.sceneDocument else { return false }
                let active = doc.workspace == workspace
                item.state = active ? .on : .off
                return !active && doc.canSwitchWorkspace
            }) { [weak self] in self?.current?.sceneDocument.switchWorkspace(to: workspace) }
        }
        view.addItem(.separator())
        docCmd("Exploded View…", to: view, when: \.canEditExplodedView) { $0.beginExplodedView() }
        toggleCmd("Show Exploded View", on: "Show Assembled View", to: view, isOn: \.isShowingExplodedView, when: \.canToggleExplodedView) { $0.toggleSavedExplodedView() }
        view.addItem(.separator())
        toggleCmd("Focus Mode", on: "Exit Focus Mode", key: "f", modifiers: [.command, .shift], to: view, isOn: \.focusMode, when: \.canFocusViewport) { $0.focusMode.toggle() }
        cmd("Fit All", key: "0", to: view, when: { [weak self] _ in self?.current != nil }) { [weak self] in self?.current?.sceneDocument.fit() }
        docCmd("Fit Selection", key: "0", modifiers: [.command, .shift], to: view, when: \.canFitSelection) { $0.fitSelection() }
        docCmd("Saved Views…", to: view, when: \.canManageSavedCameraViews) { [weak self] doc in
            guard let current = self?.current, current.window?.attachedSheet == nil else { return }
            current.focusDocument(); doc.showSavedCameraViews()
        }
        toggleCmd("Photo Studio", on: "Switch to Model", to: view, isOn: \.showsStudio, when: { $0.showsStudio || $0.canSwitchStudio }) { $0.toggleStudio() }
        docCmd("Isolate Selection", to: view, when: \.canIsolateSelection) { $0.isolateSelection() }
        docCmd("Exit Isolation", to: view, when: \.showsBodyIsolation) { $0.exitBodyIsolation() }
        docCmd("Show All Bodies", to: view, when: { $0.canSetAllBodiesVisible(true) }) { $0.setAllBodiesVisible(true) }
        docCmd("Hide All Bodies", to: view, when: { $0.canSetAllBodiesVisible(false) }) { $0.setAllBodiesVisible(false) }
        let lighting = NSMenu(title: "Model Lighting")
        for look in ModelLighting.allCases {
            cmd(look.title, to: lighting, when: { [weak self] item in
                guard let doc = self?.current?.sceneDocument else { return false }
                item.state = doc.modelLighting == look ? .on : .off
                return doc.canLightModel
            }) { [weak self] in self?.current?.sceneDocument.modelLighting = look }
        }
        lighting.addItem(.separator())
        cmd("Show Model Edges", to: lighting, when: { [weak self] item in
            guard let doc = self?.current?.sceneDocument else { return false }
            let forced = doc.modelLighting == .classic || doc.viewportShowsTangentEdges
            item.state = forced || doc.modelEdges ? .on : .off
            return doc.canLightModel && !forced
        }) { [weak self] in self?.current?.sceneDocument.modelEdges.toggle() }
        let lightItem = NSMenuItem(title: lighting.title, action: nil, keyEquivalent: "")
        lightItem.submenu = lighting; view.addItem(lightItem)
        cmd("Show Tangent Edges", to: view, when: { [weak self] item in
            guard let doc = self?.current?.sceneDocument else { return false }
            item.state = doc.showsTangentEdges ? .on : .off
            return !doc.showsSketchCanvas
        }) { [weak self] in self?.current?.sceneDocument.toggleTangentEdges() }
        docCmd("Select Body…", key: "b", modifiers: [.command, .option], to: view, when: { !$0.editing && !$0.part.bodies.isEmpty }) { [weak self] _ in
            self?.selectBodyFromNavigator()
        }
        view.addItem(.separator())
        for orientation in Camera.Orientation.allCases {
            docCmd(orientation.rawValue, to: view, when: { !$0.showsSketchCanvas }) {
                $0.orient(orientation, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            }
        }
        view.addItem(.separator())
        add("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:)), key: "t", modifiers: [.command, .shift], target: nil, to: view)
        add("Show All Tabs", #selector(NSWindow.toggleTabOverview(_:)), target: nil, to: view)

        let windowMenu = menu("Window")
        add("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), key: "\t", modifiers: [.control, .shift], target: nil, to: windowMenu)
        add("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), key: "\t", modifiers: [.control], target: nil, to: windowMenu)
        add("Move Tab to New Window", #selector(NSWindow.moveTabToNewWindow(_:)), target: nil, to: windowMenu)
        add("Merge All Windows", #selector(NSWindow.mergeAllWindows(_:)), target: nil, to: windowMenu)
        NSApp.windowsMenu = windowMenu

        let help = menu("Help")
        cmd("MacCad Help Center", key: "?", to: help) { [weak self] in self?.learning.show(.help) }
        cmd("Help for Current Tool", key: "\u{F704}", modifiers: [], to: help) { [weak self] in
            self?.learning.show(.help, article: self?.current?.currentHelpArticle.id ?? LearningHelp.context(nil).id)
        }
        help.addItem(.separator())
        cmd("Welcome to MacCad", to: help) { [weak self] in self?.learning.show(.welcome) }
        cmd("Guided Tours", to: help) { [weak self] in self?.learning.show(.tours) }
        cmd("Example Gallery", to: help) { [weak self] in self?.learning.show(.gallery) }
        cmd("Start MacCad Tutorial", to: help) { [weak self] in if self?.quitting == false { self?.learning.begin(tour: .firstPart) } }
        for source in [file, modeling, view, lighting, help, appMenu, edit] {
            for item in source.items where item.action != nil && item.target === self {
                let name = item.title.replacingOccurrences(of: "…", with: "")
                if source === edit && name != "Find in Navigator" { continue }
                if ["Close", "Find Command", "Revert to Saved", "Show Tangent Edges"].contains(name) { continue }
                centerItems[name] = item
                centerTitles.append(name)
            }
        }
        centerTitles.append("Field Fit")
        NSApp.helpMenu = help
        NSApp.mainMenu = main
    }
}

private extension UTType {
    static let macCadPart = UTType(exportedAs: "org.maccad.part", conformingTo: .package)
}

let application = Application()
if CommandLine.arguments.contains("--mcp") {
    do {
        Application.mcpMode = try MCPMode.parse(CommandLine.arguments)
        application.mcpToolsets = try MacCadMCP.Toolset.parse(CommandLine.arguments)
        application.mcpOutput = try MCPServer.isolateOutput()
    }
    catch {
        FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
        exit(EXIT_FAILURE)
    }
}
let app = NSApplication.shared
app.delegate = application
app.setActivationPolicy(Application.workspaceHidden || QualificationOptions.background ? .accessory : .regular)
app.run()
