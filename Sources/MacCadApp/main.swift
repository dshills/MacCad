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
            if document.sketch != nil || document.command != nil || document.modelingPlan?.isActive == true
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
            Label("Open \(title)", systemImage: "doc")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .background(.regularMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1) }
                .padding(.top, 104)
                .allowsHitTesting(false)
        }
    }
}

@MainActor
final class DocumentWindow: NSWindowController, NSWindowDelegate {
    let automationID = UUID().uuidString.lowercased()
    let sceneDocument: SceneDocument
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
    private(set) var drawingPanel: NSPanel?
    private var assemblyDrawingPanel: NSPanel?
    private var explodedDrawingPanel: NSPanel?
    private var partsListPanel: NSPanel?
    private var modelingWorkflowsPanel: NSPanel?
    private(set) var dependencyInspectorPanel: NSPanel?
    private(set) var dependencyBrowser: DependencyInspectorBrowser?
    var currentHelpArticle: LearningHelpArticle {
        if drawingPanel?.isKeyWindow == true, let topic = LearningHelp.article("drawing") { return topic }
        if assemblyDrawingPanel?.isKeyWindow == true, let topic = LearningHelp.article("assembly-drawing") { return topic }
        if explodedDrawingPanel?.isKeyWindow == true, let topic = LearningHelp.article("exploded") { return topic }
        return LearningHelp.context(sceneDocument)
    }

    var activeDocumentPanel: NSPanel? {
        [drawingPanel, assemblyDrawingPanel, explodedDrawingPanel, partsListPanel, modelingWorkflowsPanel, dependencyInspectorPanel]
            .compactMap { $0 }.first { $0 === NSApp.keyWindow }
    }

    init(document: SceneDocument, openSTEP: @escaping () -> Void,
         exportToFile: @escaping (SceneDocument.ExchangeSaveJob) -> Void,
         openPartLibrary: @escaping (SceneDocument.PartLibraryRequest) -> Void = { _ in },
         openModelingWorkflows: @escaping () -> Void = {},
         dropLibraryPart: @escaping (UUID, SIMD3<Double>) -> Bool = { _, _ in false },
         openDroppedProject: ((URL) -> Bool)? = nil,
         save: @escaping () -> Task<Bool, Never>?, saveCopy: @escaping () -> Void = {},
         startsTutorial: Bool = false, templateName: String? = nil, untitledName: String = "Untitled",
         attachWorkspace: Bool = !Application.backgroundTests) {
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
                          startsTutorial: startsTutorial)
                .overlay(alignment: .top) { ProjectDropBadge(feedback: window.projectDropFeedback) })
        window.setContentSize(startingSize)
        window.center()
        document.$url.sink { [weak window] url in
            window?.representedURL = url
            window?.title = url?.deletingPathExtension().lastPathComponent
                ?? initialTitle
            window?.tab.title = url?.deletingPathExtension().lastPathComponent
                ?? (startsTutorial ? "MacCad Tutorial" : initialName)
            window?.tab.toolTip = url?.path ?? initialTitle
        }.store(in: &observations)
        document.$part.combineLatest(document.$savedRevision).sink { [weak window, weak document] part, saved in
            if document?.url == nil, let title = document?.recoveryTitle {
                window?.title = title + " — MacCad"
                window?.tab.title = title
                window?.tab.toolTip = title
            }
            window?.isDocumentEdited = part.package.manifest.revision != saved
        }.store(in: &observations)
        document.$dependencyInspectorRequest.compactMap { $0 }.sink { [weak self] request in
            self?.showDependencyInspector(request)
        }.store(in: &observations)
        document.$part.sink { [weak self] part in
            self?.dependencyBrowser?.update(from: part)
        }.store(in: &observations)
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
        case .stl: sceneDocument.chooseExport(.stl)
        case .image(let subject): chooseImageExport(subject)
        case .library: openPartLibrary(.browse)
        }
    }

    func chooseReusablePart() {
        guard let window, window.attachedSheet == nil, sceneDocument.canInsertReusablePart else { return }
        let panel = NSOpenPanel()
        panel.title = "Insert Reusable Part"
        panel.prompt = "Choose Part"
        panel.allowedContentTypes = [.macCadPart]
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = false
        panel.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.sceneDocument.beginNativeInsertion(from: url)
        }
    }

    func chooseImageExport(_ subject: SceneDocument.ImageExportSubject) {
        guard let window, window.attachedSheet == nil, sceneDocument.canExportImage(subject) else { return }
        let request: SceneDocument.ImageExportRequest
        do { request = try sceneDocument.imageExportRequest(for: subject) }
        catch { sceneDocument.report(error); return }
        let panel = NSSavePanel()
        panel.title = request.title
        panel.prompt = "Export"
        panel.allowedContentTypes = [.png]
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = request.filename
        let choices = ViewportPNG.Resolution.allCases
        let resolution = NSPopUpButton()
        if case .solid = request.content {
            resolution.addItems(withTitles: choices.map(\.title))
            if subject == .studio, sceneDocument.studioSettings.framesForHD {
                resolution.selectItem(withTitle: ViewportPNG.Resolution.hd.title)
            }
            resolution.setAccessibilityLabel("Image Resolution")
            let options = NSStackView(views: [NSTextField(labelWithString: "Resolution"), resolution])
            options.orientation = .horizontal
            options.spacing = 8
            options.frame.size = options.fittingSize
            panel.accessoryView = options
        }
        panel.beginSheetModal(for: window) { [weak document = sceneDocument] response in
            guard response == .OK, let output = panel.url else { return }
            let selected = choices.indices.contains(resolution.indexOfSelectedItem) ? choices[resolution.indexOfSelectedItem] : .viewport
            document?.exportImage(request, resolution: selected, to: output,
                                  replacingExisting: FileManager.default.fileExists(atPath: output.path))
        }
    }

    private func chooseConfigurationSTLArchive(_ comparisonID: UUID) {
        let document = sceneDocument
        guard document.canExportConfigurationSTLArchive,
              document.productConfigurationComparison?.id == comparisonID else { return }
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
        let name = row.name.components(separatedBy: forbidden).joined(separator: "-")
        let stem = String(name.unicodeScalars.prefix(52))
        chooseConfigurationZIP(title: "Export Fabrication Package", name: stem + " Fabrication.zip") { [weak document] url, replace in
            document?.exportConfigurationFabricationPackage(to: url, selection: selection, replacingExisting: replace)
        }
    }

    private func chooseConfigurationZIP(title: String, name: String, write: @escaping (URL, Bool) -> Void) {
        guard let window, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.title = title
        panel.prompt = "Export"
        panel.allowedContentTypes = [.zip]
        panel.allowsOtherFileTypes = false
        panel.nameFieldStringValue = name
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            // AppKit confirms replacement of an existing file. The staging writer checks for changes before installing the archive.
            let replacesExisting = FileManager.default.fileExists(atPath: url.path)
            write(url, replacesExisting)
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let closing = notification.object as? NSWindow {
            if closing === drawingPanel { drawingPanel = nil; return }
            if closing === assemblyDrawingPanel { assemblyDrawingPanel = nil; return }
            if closing === explodedDrawingPanel { explodedDrawingPanel = nil; return }
            if closing === partsListPanel { partsListPanel = nil; return }
            if closing === modelingWorkflowsPanel { modelingWorkflowsPanel = nil; return }
            if closing === dependencyInspectorPanel {
                dependencyInspectorPanel = nil; dependencyBrowser = nil; return
            }
        }
        drawingPanel?.close()
        assemblyDrawingPanel?.close()
        explodedDrawingPanel?.close()
        partsListPanel?.close()
        modelingWorkflowsPanel?.close()
        dependencyInspectorPanel?.close()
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

    func showShopDrawing(body requestedBody: CADID? = nil, section: ShopDrawingLayoutDraft.Section? = nil) {
        guard sceneDocument.canShowShopDrawing else { return }
        let request = (requestedBody ?? sceneDocument.selectedBody).flatMap { bodyID in
            sceneDocument.part.active[bodyID].map { _ in ShopDrawingPanel.BodyRequest(bodyID: bodyID, section: section) }
        }
        if let drawingPanel {
            if let request { drawingBodyRequests.send(request) }
            drawingPanel.makeKeyAndOrderFront(nil)
            return
        }
        let panel = makeDrawingPanel(title: "Shop Drawing",
                                     content: ShopDrawingPanel(document: sceneDocument,
                                                               bodyRequests: drawingBodyRequests.eraseToAnyPublisher(),
                                                               initialRequest: request,
                                                               openPartsList: { [weak self] in self?.showPartsList() }))
        drawingPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func showAssemblyDrawing() {
        guard sceneDocument.canShowAssemblyDrawing else { return }
        if let assemblyDrawingPanel { assemblyDrawingPanel.makeKeyAndOrderFront(nil); return }
        let panel = makeDrawingPanel(title: "Assembly Drawing", content: AssemblyDrawingPanel(document: sceneDocument),
                                     preferredSize: NSSize(width: 1380, height: 880), minimumSize: NSSize(width: 900, height: 600))
        assemblyDrawingPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func showExplodedDrawing() {
        guard sceneDocument.canShowExplodedDrawing else { return }
        if let explodedDrawingPanel { explodedDrawingPanel.makeKeyAndOrderFront(nil); return }
        let panel = makeDrawingPanel(title: "Exploded Assembly Drawing", content: ExplodedAssemblyDrawingPanel(document: sceneDocument))
        explodedDrawingPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func showPartsList() {
        guard sceneDocument.canShowPartsList else { return }
        if let partsListPanel { partsListPanel.makeKeyAndOrderFront(nil); return }
        let content = PartsListPanel(document: sceneDocument, focusDocument: { [weak self] in self?.focusDocument() })
        let hasDensities = sceneDocument.part.package.manifest.bodies.contains { $0.densityKgM3 != nil }
        let panel = makeDrawingPanel(title: "Parts List", content: content,
                                     preferredSize: NSSize(width: hasDensities ? 930 : 746, height: 480),
                                     minimumSize: NSSize(width: 530, height: 340))
        partsListPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    func showModelingWorkflows(library: ModelingWorkflowLibrary, preview: @escaping (MacCadModelingPlan) throws -> Void) {
        if let modelingWorkflowsPanel { modelingWorkflowsPanel.makeKeyAndOrderFront(nil); return }
        let content = ModelingWorkflowsPanel(document: sceneDocument, library: library, focusModel: { [weak self] in
            self?.focusDocument()
        }, preview: preview)
        let panel = makeDrawingPanel(title: "Modeling Workflows", content: content,
                                     preferredSize: NSSize(width: 700, height: 510), minimumSize: NSSize(width: 550, height: 365))
        modelingWorkflowsPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func showDependencyInspector(_ request: SceneDocument.DependencyInspectorRequest) {
        guard window?.attachedSheet == nil else { return }
        if let dependencyInspectorPanel, let dependencyBrowser {
            dependencyBrowser.select(request.root, allowingMissing: true)
            dependencyBrowser.setDirection(request.direction)
            dependencyInspectorPanel.makeKeyAndOrderFront(nil)
            return
        }
        let browser = DependencyInspectorBrowser(root: request.root, part: sceneDocument.part)
        browser.setDirection(request.direction)
        let content = DependencyInspector(browser: browser, document: sceneDocument) { [weak self] id in
            self?.sceneDocument.revealDependency(id)
            self?.focusDocument()
        }
        let panel = makeDrawingPanel(title: "Dependency Inspector", content: content,
                                     preferredSize: NSSize(width: 700, height: 510), minimumSize: NSSize(width: 530, height: 340))
        dependencyBrowser = browser
        dependencyInspectorPanel = panel
        panel.makeKeyAndOrderFront(nil)
    }

    private func makeDrawingPanel<Content: View>(title: String, content: Content,
                                                     preferredSize: NSSize = NSSize(width: 1050, height: 740),
                                                     minimumSize: NSSize = NSSize(width: 700, height: 510)) -> NSPanel {
        let visible = window?.screen?.visibleFrame.size ?? NSSize(width: 1090, height: 780)
        let size = NSSize(width: min(preferredSize.width, visible.width - 40), height: min(preferredSize.height, visible.height - 60))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.tabbingMode = .disallowed
        Application.prepareBackgroundWindow(panel)
        panel.title = title + " — " + (window?.title ?? "MacCad")
        panel.minSize = minimumSize
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.delegate = self
        panel.contentViewController = NSHostingController(rootView: content)
        panel.setContentSize(size)
        panel.center()
        return panel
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
        if sender === drawingPanel || sender === assemblyDrawingPanel || sender === explodedDrawingPanel || sender === partsListPanel
            || sender === modelingWorkflowsPanel || sender === dependencyInspectorPanel {
            return sender.attachedSheet == nil
        }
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
        guard backgroundTests else { return }
        window?.alphaValue = 0
        window?.ignoresMouseEvents = true
    }

    static var backgroundTests: Bool {
        // Signed MCP verification uses the same offscreen rendering path.
        // A normal release launch must always retain its interactive workspace.
        #if !DEBUG
        guard CommandLine.arguments.contains("--mcp") else { return false }
        #endif
        return ProcessInfo.processInfo.environment["MACCAD_BACKGROUND_TESTS"] == "1"
    }

    private static let stepExtensions = ["step", "stp"]
    private static let sketchPasteboardType = NSPasteboard.PasteboardType("org.maccad.sketch-curves")
    private static let sketchClipboardLimit = 32 * 1024 * 1024

    private var windows: [DocumentWindow] = []
    private let documentTabIdentifier = "org.maccad.part." + UUID().uuidString
    private(set) lazy var learning = LearningCenter(application: self)
    private var workspaceSettings: WorkspaceSettingsController?
    private var quitting = false
    private var opening: [URL: (location: NativeDocumentLocation, window: DocumentWindow)] = [:]
    private let documentRecoveryRoot: URL
    let designHistory: DesignHistoryStore = {
        #if DEBUG
        if let scratch = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"], !scratch.isEmpty {
            return DesignHistoryStore(root: URL(fileURLWithPath: scratch).appendingPathComponent("DesignHistory-v1"))
        }
        #endif
        return DesignHistoryStore()
    }()
    private(set) lazy var modelingWorkflows: ModelingWorkflowLibrary = {
        #if DEBUG
        if let scratch = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"], !scratch.isEmpty {
            return ModelingWorkflowLibrary(file: URL(fileURLWithPath: scratch).appendingPathComponent("Workflows-v1.json"))
        }
        #endif
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return ModelingWorkflowLibrary(file: support.appendingPathComponent("MacCad/Workflows-v1.json"))
    }()
    static let temporaryLibraryRoot: URL? = {
        #if DEBUG
        if let scratch = ProcessInfo.processInfo.environment["MACCAD_TEST_SCRATCH"], !scratch.isEmpty {
            return URL(fileURLWithPath: scratch, isDirectory: true).appendingPathComponent("Part Library", isDirectory: true)
        }
        #endif
        return nil
    }()
    let componentLibrary = ComponentLibraryStore(root: Application.temporaryLibraryRoot)
    var mcpLibraryImport: (id: UUID, preview: ComponentLibraryStore.ImportPreview)?
    var mcpLibraryRecovery: (id: UUID, reset: ComponentLibraryStore.ResetToken, rows: [ComponentLibraryStore.DamagedRow])?
    private var libraryController: PartLibraryWindow?
    private var partLibraryWindow: PartLibraryWindow {
        if let libraryController { return libraryController }
        let controller = PartLibraryWindow(store: componentLibrary, capture: { document, bodies in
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
    fileprivate var mcpOutput: FileHandle?
    fileprivate var mcpToolsets: Set<MacCadMCP.Toolset> = []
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
            MCPServer(tools: MacCadMCP.catalog(mcpToolsets), invoke: tools.call).start(output: output) { [weak self] in
                guard let self else { return }
                for window in self.windows where window.sceneDocument.automatedMotor {
                    window.sceneDocument.closeMotor()
                }
                guard self.windows.allSatisfy({ !$0.needsCloseCheck && !$0.sceneDocument.hasPendingSaveRecovery }) else { return }
                NSApp.terminate(nil)
            }
            return
        }
        // Focused hosted tests need neither an untitled document nor recovery UI.
        if Self.backgroundTests { return }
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

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        #if DEBUG
        // Closing a fixture window must not end the hosted XCTest process.
        if NSClassFromString("XCTestCase") != nil { return false }
        #endif
        return mcpOutput == nil
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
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
                return !doc.editing && !doc.saving && manifest.documentId == id && manifest.revision == revision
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
        let attachWorkspace = !Self.backgroundTests || mcpOutput == nil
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
        }, save: { [weak self, weak document] in
            document.flatMap { self?.save($0) }
        }, saveCopy: { [weak self, weak document] in
            if let document { _ = self?.save(document, asCopy: true) }
        }, startsTutorial: startsTutorial, templateName: templateName, untitledName: unusedDocumentName,
           attachWorkspace: attachWorkspace)
        if presentations == nil, mcpOutput == nil, !Self.backgroundTests, NSClassFromString("XCTestCase") == nil {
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
            self.windows.removeAll { $0 === controller }
            self.opening = self.opening.filter { $0.value.window !== controller }
        }
        windows.append(controller)
        if presentations != nil, QualificationOptions.background, let window = controller.window {
            QualificationOptions.showInCorner(window)
        } else if attachWorkspace {
            controller.present(in: mode, beside: target, identifier: documentTabIdentifier)
        }
        return controller
    }

    @objc private func newDocument() { if !quitting { _ = createWindow() } }
    @objc private func newWindow() { if !quitting { _ = createWindow(mode: .windows) } }
    // AppKit also calls this action from the native tab bar's + button.
    @objc func newWindowForTab(_ sender: Any?) { if !quitting { _ = createWindow(mode: .tabs) } }
    @objc private func newFromTemplate(_ sender: NSMenuItem) {
        guard !quitting, let title = sender.representedObject as? String, let template = PartTemplate(rawValue: title) else { return }
        createWindow(templateName: title).sceneDocument.openTemplate(template)
    }
    @objc private func startTutorial() { if !quitting { learning.begin(tour: .firstPart) } }
    @objc private func showWelcome() { learning.show(.welcome) }
    @objc private func showTours() { learning.show(.tours) }
    @objc private func showGallery() { learning.show(.gallery) }
    @objc private func showHelpCenter() { learning.show(.help) }
    @objc private func explainCurrentTool() {
        learning.show(.help, article: current?.currentHelpArticle.id ?? LearningHelp.context(nil).id)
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
            if !Self.backgroundTests { existing.focusDocument() }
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

    @objc private func openFilePanel() {
        if !quitting, let url = chooseOpenURL(types: [.macCadPart] + stepFileTypes, treatsPackagesAsDirectories: false) { openFile(at: url) }
    }
    @objc private func recoverTurning() { presentRecovery(.turning) }
    @objc private func recoverPlate() { presentRecovery(.plate) }

    private func showSheet<Content: View>(_ title: String, when allowed: KeyPath<SceneDocument, Bool>,
                                          minimum: NSSize, preferred: NSSize,
                                          content: (SceneDocument, @escaping () -> NSWindow?) -> Content) {
        guard !quitting, let owner = current, let parent = owner.window, parent.attachedSheet == nil,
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
                    case .turning(let turned):
                        _ = try client.openTurningPreview(turned, linked: linked, in: doc)
                    case .plate(let recovered):
                        try recovered.source.validate()
                        _ = try client.openRecipePreview(recovered.plan, from: doc)
                    }
                } catch { doc.report(error) }
            }
        }
    }

    @objc private func assemblyLens() {
        showSheet("Assembly Lens", when: \.canStartFeature, minimum: NSSize(width: 810, height: 530),
                  preferred: NSSize(width: 990, height: 735)) { doc, close in
            AssemblyLensSheet(document: doc) { _ = close() }
        }
    }

    @objc private func mechanicalDesign() {
        showSheet("Mechanical Design", when: \.canStartFeature, minimum: NSSize(width: 780, height: 530),
                  preferred: NSSize(width: 900, height: 620)) { doc, close in
            MechanicalDesignSheet(document: doc, client: MacCadMCP(application: self)) { _ = close() }
        }
    }

    @objc private func linkedAssemblies() {
        showSheet("Linked Assemblies", when: \.canReviewDesign, minimum: NSSize(width: 710, height: 500),
                  preferred: NSSize(width: 900, height: 590)) { doc, close in
            LinkedAssemblySheet(document: doc, client: MacCadMCP(application: self)) { _ = close() }
        }
    }

    @objc private func linkedDimensions() {
        showSheet("Linked Dimensions", when: \.canLinkDimensions, minimum: NSSize(width: 710, height: 500),
                  preferred: NSSize(width: 900, height: 590)) { doc, close in
            LinkedDimensionsSheet(document: doc, client: MacCadMCP(application: self)) { _ = close() }
        }
    }

    @objc func showDesignChecks() {
        showSheet("Design Checks", when: \.canReviewChecks, minimum: NSSize(width: 760, height: 520),
                  preferred: NSSize(width: 1050, height: 750)) { doc, close in
            DesignChecksSheet(document: doc, client: MacCadMCP(application: self)) { _ = close() }
        }
    }

    @objc private func showDesignHistory() {
        showSheet("Design History", when: \.canReviewDesign, minimum: NSSize(width: 680, height: 480),
                  preferred: NSSize(width: 920, height: 640)) { doc, close in
            DesignHistorySheet(document: doc, store: designHistory) { [weak self] package in
                guard let self, let parent = close() else { return }
                if let package, !self.quitting { self.createWindow(beside: parent).sceneDocument.openCopy(package) }
            }
        }
    }

    @objc private func duplicate() {
        if !quitting, let source = current?.sceneDocument, source.canDuplicate { createWindow().sceneDocument.openCopy(source.part.package) }
    }
    @objc private func saveCopy() { if let current, current.window?.attachedSheet == nil { _ = save(current.sceneDocument, asCopy: true) } }
    @objc private func saveCurrent() { if let current, current.window?.attachedSheet == nil { _ = save(current.sceneDocument) } }
    @objc private func showSaveOrExport() { current?.showSaveOrExport() }
    @objc private func recovery() { Task { await presentRecovery(automatically: false) } }
    @objc private func revert() {
        if let doc = current?.sceneDocument, let url = doc.url, !doc.editing, !doc.saving { _ = reload(doc, from: url, label: "Revert") }
    }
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

    func application(_ application: NSApplication, open urls: [URL]) { if !quitting { urls.forEach(openFile) } }

    private var stepFileTypes: [UTType] { Self.stepExtensions.compactMap { UTType(filenameExtension: $0) } }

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
        if !Self.backgroundTests { NSApp.activate(ignoringOtherApps: true) }
        return window
    }

    func mcpOpen(_ url: URL) async throws -> DocumentWindow {
        let location = NativeDocumentLocation(url)
        if let existing = windowClaiming(location) {
            guard opening.values.allSatisfy({ $0.window !== existing }) else { throw MCPFailure("The document is already opening.") }
            if !Self.backgroundTests { existing.focusDocument() }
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
            showWelcome()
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
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.macCadPart]
        let name = windows.first { $0.sceneDocument === document }?.templateName
        let base = document.url?.deletingPathExtension().lastPathComponent ?? document.recoveryTitle ?? name ?? "Untitled"
        panel.nameFieldStringValue = base + (asCopy ? " Copy" : "") + ".maccad"
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        let canonical = chosen.standardizedFileURL
        guard windowClaiming(NativeDocumentLocation(canonical), ignoring: document) == nil else {
            document.report(SketchError.invalid("That document is already open. Choose another destination."))
            return nil
        }
        return canonical
    }

    @objc private func inspectSTL() {
        guard let window = current?.window, let document = current?.sceneDocument else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "stl") ?? .data]
        panel.prompt = "Inspect Reference"
        panel.beginSheetModal(for: window) { [weak document] result in
            guard result == .OK, let url = panel.url else { return }
            document?.meshInspection = MeshInspection(url: url)
        }
    }
    @objc private func editLocalFace() {
        guard let document = current?.sceneDocument else { return }
        document.localFaceEditor = document.localFaceSelection
    }
    @objc private func openSTEP() { chooseSTEP(addingTo: nil) }
    @objc private func importSTEP() { if let document = current?.sceneDocument { chooseSTEP(addingTo: document) } }
    @objc private func insertReusablePart() { current?.chooseReusablePart() }

    @objc private func showPartLibrary() {
        guard !libraryHasFocus else { return }
        partLibraryWindow.show(for: current?.sceneDocument)
    }

    @objc private func saveBodyToLibrary() {
        guard let document = current?.sceneDocument, document.canCaptureLibraryPart else { return }
        partLibraryWindow.show(for: document, capturing: true)
    }

    @objc private func saveComponentToLibrary() {
        guard let document = current?.sceneDocument, document.libraryComponentCaptureChoice != nil else { return }
        partLibraryWindow.show(for: document, capturingComponent: true)
    }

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
        let units = SketchDXF.Unit.allCases
        let unit = NSPopUpButton()
        unit.addItems(withTitles: units.map(\.rawValue))
        unit.selectItem(withTitle: document.unit.rawValue)
        let profile = NSPopUpButton()
        var rows = [("Output units", unit)]
        if !options.regions.isEmpty {
            profile.addItems(withTitles: [options.contourScopeTitle] + options.regions.map(\.title))
            profile.selectItem(at: 0)
            rows.insert(("Profile", profile), at: 0)
        }
        let panel = NSSavePanel()
        panel.title = "Export Sketch DXF"
        panel.prompt = "Export"
        panel.allowedContentTypes = [sketchDXFType]
        panel.nameFieldStringValue = options.name + ".dxf"
        panel.accessoryView = sketchDXFOptions(rows)
        panel.beginSheetModal(for: window) { [weak document] response in
            guard response == .OK, let document, let url = panel.url, units.indices.contains(unit.indexOfSelectedItem) else { return }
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
        grid.column(at: 0).xPlacement = .trailing
        grid.columnSpacing = 12
        grid.rowSpacing = 7
        grid.frame.size = grid.fittingSize
        return grid
    }

    @objc private func exportCurrent() { chooseExport(.step) }
    @objc private func exportSTL() { chooseExport(.stl) }
    @objc private func exportViewportPNG() { current?.chooseImageExport(.viewport) }
    @objc private func exportSelectedPartPNG() { current?.chooseImageExport(.selectedPart) }
    @objc private func exportSketchPNG() { current?.chooseImageExport(.sketch) }
    @objc private func exportStudioPNG() { current?.chooseImageExport(.studio) }
    @objc private func toggleStudio() { current?.sceneDocument.toggleStudio() }
    @objc private func showShopDrawing() { current?.showShopDrawing() }
    @objc private func showAssemblyDrawing() { current?.showAssemblyDrawing() }
    @objc private func showExplodedDrawing() { current?.showExplodedDrawing() }
    @objc private func showPartsList() { current?.showPartsList() }
    @objc private func showSavedCameraViews() {
        guard let current, current.window?.attachedSheet == nil else { return }
        current.focusDocument()
        current.sceneDocument.showSavedCameraViews()
    }
    @objc private func editExplodedView() { current?.sceneDocument.beginExplodedView() }
    @objc private func editMotor() { current?.sceneDocument.beginMotor() }
    @objc private func exportMotionMovie() { current?.sceneDocument.chooseMovie() }
    @objc private func frameDesigner() { current?.sceneDocument.startFrameDesigner() }
    @objc private func flexEditor() { current?.sceneDocument.flexibleOpen = true }
    @objc private func linkageStudy() { current?.sceneDocument.linkageOpen = true }
    @objc private func synthesis() { current?.sceneDocument.synthesisOpen = true }
    @objc private func editMechanism() { current?.sceneDocument.mechanismOpen = true }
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
    @objc func precisionInspection() { current?.sceneDocument.openPrecisionInspection() }
    @objc private func compoundMotion() { current?.sceneDocument.showCompound(.init()) }
    @objc private func editStructural() { current?.sceneDocument.openStructuralStudy() }
    @objc private func optimizeLoads() { current?.sceneDocument.openLoadOptimization() }
    @objc private func editSuspension() { current?.sceneDocument.openSuspension() }
    @objc private func moveJoint() { current?.sceneDocument.beginMovingJoint() }
    @objc private func editAssemblyMotion() { current?.sceneDocument.beginAssemblyMotion() }
    @objc private func toggleExplodedView() { current?.sceneDocument.toggleSavedExplodedView() }
    @objc private func makeInstanceIndependent() { current?.sceneDocument.beginMakeInstanceIndependent() }
    @objc private func exportGLB() { exportReview("glb") }
    @objc private func exportUSDZ() { exportReview("usdz") }

    private func exportReview(_ format: String) {
        guard let target = current, let window = target.window, window.attachedSheet == nil else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: format) ?? .data]
        panel.nameFieldStringValue = "\((window.title as NSString).deletingPathExtension).\(format)"
        panel.message = "Export visible assembled solids with body finishes and the active Studio decal."
        let revision = target.sceneDocument.part.package.manifest.revision
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                do {
                    _ = try await MacCadMCP(application: self).export(.init(values: [
                        "format": format, "path": url.path, "revision": revision, "overwrite": true
                    ]), from: target)
                } catch {
                    _ = await NSAlert(error: error).beginSheetModal(for: window)
                }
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
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: job.fileExtension) ?? .data]
        panel.nameFieldStringValue = job.fileName
        panel.beginSheetModal(for: window) { [weak document] response in
            if response == .OK, let url = panel.url { document?.exportSelection(job, to: url) }
        }
    }

    @objc private func model(_ sender: NSMenuItem) { current?.sceneDocument.beginCommand(ModelCommand.Kind.allCases[sender.tag]) }
    @objc private func sketchPlaneHole() { current?.sceneDocument.beginSketchPlaneHole() }
    @objc private func captureIntersectingProfileTargets() { current?.sceneDocument.captureIntersectingProfileTargets() }
    @objc private func findCommand() { current?.sceneDocument.showCommandSearch() }
    @objc private func findInNavigator() { current?.sceneDocument.findInNavigator() }
    @objc private func addComponent() {
        guard let current, current.window?.attachedSheet == nil else { return }
        current.sceneDocument.requestComponentCreation()
    }

    @objc private func moveComponent() {
        guard let current, current.window?.attachedSheet == nil else { return }
        current.sceneDocument.requestComponentPlacement()
    }

    @objc private func selectBodyFromNavigator() {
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

    @objc private func measure() { current?.sceneDocument.measure() }
    @objc private func editParameters() { current?.sceneDocument.beginParameterEditing() }
    @objc private func showDependencyInspector() { current?.sceneDocument.requestDependencyInspector() }
    @objc private func showModelingWorkflows() {
        if let current { presentModelingWorkflows(for: current) }
    }

    private func presentModelingWorkflows(for target: DocumentWindow) {
        let document = target.sceneDocument
        target.showModelingWorkflows(library: modelingWorkflows) { [weak self, weak document] plan in
            guard let self, let document else { return }
            try MacCadMCP(application: self).beginPlan(plan, in: document, revision: document.part.package.manifest.revision)
        }
    }
    @objc private func editProductConfigurations() { current?.sceneDocument.beginProductConfigurations() }
    @objc private func manufacturingChecks() { current?.sceneDocument.beginManufacturingChecks() }
    @objc private func toggleFocusMode() { current?.sceneDocument.focusMode.toggle() }
    @objc private func fit() { current?.sceneDocument.fit() }
    @objc private func fitSelection() { current?.sceneDocument.fitSelection() }
    @objc private func isolateSelection() { current?.sceneDocument.isolateSelection() }
    @objc private func exitBodyIsolation() { current?.sceneDocument.exitBodyIsolation() }
    @objc private func showAllBodies() { current?.sceneDocument.setAllBodiesVisible(true) }
    @objc private func hideAllBodies() { current?.sceneDocument.setAllBodiesVisible(false) }
    @objc private func toggleTangentEdges() { current?.sceneDocument.toggleTangentEdges() }
    @objc private func shapeStudy() { current?.sceneDocument.shapeStudyOpen = true }
    @objc private func sculptSurface() { current?.sceneDocument.sculptEditor = SculptEditorItem() }
    @objc private func makeSurface() { current?.sceneDocument.surfaceEditor = .starter }
    @objc private func spatialLoft() { current?.sceneDocument.beginSpatialLoft() }
    @objc private func sketch3D() { current?.sceneDocument.startSpatialSketch() }
    @objc private func wrapOnCylinder() { if let doc = current?.sceneDocument { doc.wrapEditor = doc.wrapSelection } }
    @objc private func engraveText() { current?.sceneDocument.beginEngraving() }
    @objc private func newSketch() { if let doc = current?.sceneDocument { doc.beginSketch(plane: doc.sketchDatum) } }

    @objc private func switchWorkspace(_ sender: NSMenuItem) {
        if SceneDocument.Workspace.allCases.indices.contains(sender.tag) {
            current?.sceneDocument.switchWorkspace(to: SceneDocument.Workspace.allCases[sender.tag])
        }
    }

    @objc private func orient(_ sender: NSMenuItem) {
        if Camera.Orientation.allCases.indices.contains(sender.tag) {
            current?.sceneDocument.orient(Camera.Orientation.allCases[sender.tag],
                                          animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard !quitting else { return false }
        let doc = current?.sceneDocument
        switch menuItem.action {
        case #selector(closeDocument):
            if learning.window?.isKeyWindow == true || workspaceSettings?.window?.isKeyWindow == true { return true }
            if libraryHasFocus { return partLibraryWindow.canClose }
            if let panel = current?.activeDocumentPanel { return panel.attachedSheet == nil }
            return closeTarget?.canRequestClose == true
        case #selector(saveCopy), #selector(saveCurrent): return doc?.canSave == true && current?.window?.attachedSheet == nil
        case #selector(showSaveOrExport): return current?.canShowSaveOrExport == true
        case #selector(revert): return doc.map { $0.url != nil && !$0.editing && !$0.saving } ?? false
        case #selector(duplicate): return doc?.canDuplicate == true
        case #selector(recoverTurning), #selector(recoverPlate): return doc?.canRecoverSolid == true && current?.window?.attachedSheet == nil
        case #selector(mechanicalDesign): return doc?.canStartFeature == true && current?.window?.attachedSheet == nil
        case #selector(assemblyLens): return doc?.canStartFeature == true && doc?.part.active.isEmpty == false && current?.window?.attachedSheet == nil
        case #selector(linkedAssemblies): return doc?.canReviewDesign == true && current?.window?.attachedSheet == nil
        case #selector(linkedDimensions): return doc?.canLinkDimensions == true && current?.window?.attachedSheet == nil
        case #selector(showDesignChecks): return doc?.canReviewChecks == true && current?.window?.attachedSheet == nil
        case #selector(showDesignHistory): return doc?.canReviewDesign == true && current?.window?.attachedSheet == nil
        case #selector(shapeStudy), #selector(makeSurface), #selector(sculptSurface): return doc?.canStartFeature == true && current?.window?.attachedSheet == nil
        case #selector(editLocalFace):
            let edit = doc?.localFaceSelection
            menuItem.title = edit?.menuTitle ?? "Edit Faces…"
            return doc?.canStartFeature == true && edit != nil
        case #selector(inspectSTL): return doc?.editing == false && current?.window?.attachedSheet == nil
        case #selector(importSTEP), #selector(measure): return doc?.editing == false
        case #selector(insertReusablePart):
            return current?.window?.attachedSheet == nil && doc?.canInsertReusablePart == true
        case #selector(saveBodyToLibrary):
            return current?.window?.attachedSheet == nil && doc?.canCaptureLibraryPart == true
        case #selector(saveComponentToLibrary):
            return current?.window?.attachedSheet == nil && doc?.libraryComponentCaptureChoice != nil
        case #selector(importSketchDXF):
            return current?.window?.attachedSheet == nil && doc?.canImportSketchDXF == true
        case #selector(exportSketchDXF):
            return current?.window?.attachedSheet == nil && doc?.sketchDXFExportName != nil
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
            return current?.window?.attachedSheet == nil && doc?.canDeleteSketchSelection == true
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
        case #selector(fit): return current != nil
        case #selector(exportCurrent), #selector(exportSTL), #selector(exportGLB), #selector(exportUSDZ):
            return doc?.canChooseExport == true && current?.window?.attachedSheet == nil
        case #selector(exportViewportPNG): return doc?.canExportImage(.viewport) == true && current?.window?.attachedSheet == nil
        case #selector(exportSelectedPartPNG): return doc?.canExportImage(.selectedPart) == true && current?.window?.attachedSheet == nil
        case #selector(exportSketchPNG): return doc?.canExportImage(.sketch) == true && current?.window?.attachedSheet == nil
        case #selector(spatialLoft), #selector(sketch3D): return doc?.canStartFeature == true
        case #selector(wrapOnCylinder): return doc?.wrapSelection != nil
        case #selector(engraveText): return doc?.canStartFeature == true && (doc?.canSketchOnFace == true || doc?.selectedEngraving != nil)
        case #selector(exportStudioPNG): return doc?.canExportImage(.studio) == true && current?.window?.attachedSheet == nil
        case #selector(toggleFocusMode):
            menuItem.title = doc?.focusMode == true ? "Exit Focus Mode" : "Focus Mode"
            return doc?.canFocusViewport == true
        case #selector(toggleStudio):
            menuItem.title = doc?.showsStudio == true ? "Switch to Model" : "Photo Studio"
            return doc?.showsStudio == true || doc?.canSwitchStudio == true
        case #selector(showShopDrawing): return doc?.canShowShopDrawing == true
        case #selector(showAssemblyDrawing): return doc?.canShowAssemblyDrawing == true
        case #selector(showExplodedDrawing): return doc?.canShowExplodedDrawing == true
        case #selector(showPartsList): return doc?.canShowPartsList == true
        case #selector(showSavedCameraViews): return doc?.canManageSavedCameraViews == true
        case #selector(editExplodedView): return doc?.canEditExplodedView == true
        case #selector(editMotor): return doc?.canBeginMotor == true
        case #selector(exportMotionMovie): return doc?.canExportMovie == true
        case #selector(linkageStudy): return doc?.canRunLinkage == true
        case #selector(frameDesigner), #selector(flexEditor), #selector(synthesis): return doc?.canStartFeature == true
        case #selector(editMechanism): return doc?.canStartFeature == true && doc?.part.active.isEmpty == false
        case #selector(rightAngleDrive), #selector(driveEngineering): return doc?.canStartFeature == true
        case #selector(precisionInspection): return doc?.canStartFeature == true && doc?.part.active.isEmpty == false
        case #selector(compoundMotion): return doc?.canOpenCompound == true
        case #selector(editStructural): return doc?.canStartFeature == true && doc?.part.active.isEmpty == false
        case #selector(optimizeLoads): return doc?.canOptimizeLoads == true
        case #selector(editSuspension): return doc?.canStartFeature == true
        case #selector(moveJoint): return doc?.canMoveJoint == true
        case #selector(editAssemblyMotion): return doc?.canEditAssemblyMotion == true
        case #selector(toggleExplodedView):
            menuItem.title = doc?.isShowingExplodedView == true ? "Show Assembled View" : "Show Exploded View"
            return doc?.canToggleExplodedView == true
        case #selector(selectBodyFromNavigator): return doc.map { !$0.editing && !$0.part.bodies.isEmpty } ?? false
        case #selector(editParameters): return doc?.canEditParameters == true
        case #selector(showDependencyInspector): return current?.window?.attachedSheet == nil && doc?.dependencySelection != nil
        case #selector(showModelingWorkflows): return current != nil
        case #selector(editProductConfigurations): return doc?.canEditProductConfigurations == true
        case #selector(manufacturingChecks): return doc?.canBeginManufacturingChecks == true
        case #selector(findCommand): return doc?.canFindCommand == true
        case #selector(findInNavigator): return doc?.canFindInNavigator == true
        case #selector(addComponent): return current?.window?.attachedSheet == nil && doc?.canManageComponents == true
        case #selector(moveComponent):
            return current?.window?.attachedSheet == nil && (doc.map { $0.canBeginComponentPlacement($0.activeComponentID) } ?? false)
        case #selector(newSketch): return doc?.canStartFeature == true && doc?.commandSearch == false
        case #selector(model): return doc?.canBegin(ModelCommand.Kind.allCases[menuItem.tag]) == true
        case #selector(sketchPlaneHole):
            return current?.window?.attachedSheet == nil && doc?.canBeginSketchPlaneHole == true && doc?.commandSearch == false
        case #selector(captureIntersectingProfileTargets):
            return current?.window?.attachedSheet == nil && doc?.canCaptureIntersectingProfileTargets == true
        case #selector(makeInstanceIndependent):
            return doc?.canMakeInstanceIndependent == true && current?.window?.attachedSheet == nil
        case #selector(switchWorkspace):
            guard let doc, SceneDocument.Workspace.allCases.indices.contains(menuItem.tag) else { return false }
            let active = doc.workspace == SceneDocument.Workspace.allCases[menuItem.tag]
            menuItem.state = active ? .on : .off
            return !active && doc.canSwitchWorkspace
        case #selector(fitSelection): return doc?.canFitSelection == true
        case #selector(isolateSelection): return doc?.canIsolateSelection == true
        case #selector(exitBodyIsolation): return doc?.showsBodyIsolation == true
        case #selector(showAllBodies): return doc?.canSetAllBodiesVisible(true) == true
        case #selector(hideAllBodies): return doc?.canSetAllBodiesVisible(false) == true
        case #selector(toggleTangentEdges):
            guard let doc else { return false }
            menuItem.state = doc.showsTangentEdges ? .on : .off
            return !doc.showsSketchCanvas
        case #selector(orient): return doc.map { !$0.showsSketchCanvas } ?? false
        default: return true
        }
    }

    private func buildMenus() {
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
        func addItems(_ items: [(String, Selector, String)?], target: AnyObject? = self, to menu: NSMenu) {
            for entry in items {
                if let (title, selector, key) = entry { add(title, selector, key: key, target: target, to: menu) }
                else { menu.addItem(.separator()) }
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
            item.target = self
            item.representedObject = template.rawValue
            templates.addItem(item)
        }
        let templateMenuItem = NSMenuItem(title: templates.title, action: nil, keyEquivalent: "")
        templateMenuItem.submenu = templates
        file.addItem(templateMenuItem)
        addItems([("Open…", #selector(openFilePanel), "o"),
                  ("Save", #selector(saveCurrent), "s"), ("Save a Copy…", #selector(saveCopy), ""),
                  ("Save or Export…", #selector(showSaveOrExport), ""),
                  ("Design History…", #selector(showDesignHistory), ""),
                  ("Duplicate", #selector(duplicate), ""), ("Revert to Saved…", #selector(revert), ""),
                  ("Recover Unsaved Documents…", #selector(recovery), ""), nil,
                  ("Insert Reusable Part…", #selector(insertReusablePart), ""),
                  ("Part Library…", #selector(showPartLibrary), ""), ("Save to Part Library…", #selector(saveBodyToLibrary), ""),
                  ("Save Component to Part Library…", #selector(saveComponentToLibrary), ""),
                  ("Open STEP…", #selector(openSTEP), ""), ("Import STEP…", #selector(importSTEP), ""),
                  ("Inspect STL Reference…", #selector(inspectSTL), ""),
                  ("Export STEP…", #selector(exportCurrent), "e"), ("Export STL…", #selector(exportSTL), ""),
                  ("Export GLB…", #selector(exportGLB), ""), ("Export USDZ…", #selector(exportUSDZ), ""),
                  ("Import Sketch DXF…", #selector(importSketchDXF), ""), ("Export Sketch DXF…", #selector(exportSketchDXF), ""),
                  ("Export Viewport PNG…", #selector(exportViewportPNG), ""),
                  ("Export Selected Part PNG…", #selector(exportSelectedPartPNG), ""), ("Export Sketch PNG…", #selector(exportSketchPNG), ""),
                  ("Export Studio PNG…", #selector(exportStudioPNG), ""),
                  ("Export Animation…", #selector(exportMotionMovie), ""),
                  ("Shop Drawing…", #selector(showShopDrawing), ""), ("Assembly Drawing…", #selector(showAssemblyDrawing), ""),
                  ("Exploded Assembly Drawing…", #selector(showExplodedDrawing), ""),
                  ("Parts List…", #selector(showPartsList), ""), nil,
                  ("Close", #selector(closeDocument), "w")], to: file)

        let edit = menu("Edit")
        add("Undo", #selector(undo), key: "z", to: edit)
        add("Redo", #selector(redo), key: "Z", modifiers: [.command, .shift], to: edit)
        edit.addItem(.separator())
        add("Cut", #selector(NSText.cut(_:)), key: "x", target: nil, to: edit)
        addItems([("Copy", #selector(copyInWorkspace(_:)), "c"), ("Paste", #selector(pasteInWorkspace(_:)), "v"),
                  ("Select All", #selector(selectAllInWorkspace(_:)), "a")], to: edit)
        add("Delete Selected Curves", #selector(deleteInWorkspace(_:)), key: "\u{8}", modifiers: [], to: edit)
        add("Find in Navigator", #selector(findInNavigator), key: "f", to: edit)
        add("Cancel Command", #selector(cancelCommand), key: "\u{1b}", modifiers: [], to: edit)

        let modeling = menu("Model")
        addItems([("Find Command…", #selector(findCommand), "k"), ("Parameters…", #selector(editParameters), ""),
                  ("Add Component…", #selector(addComponent), ""), ("Move Component…", #selector(moveComponent), ""),
                  ("Dependency Inspector…", #selector(showDependencyInspector), ""),
                  ("Modeling Workflows…", #selector(showModelingWorkflows), ""),
                  ("Product Configurations…", #selector(editProductConfigurations), ""),
                  ("New Sketch", #selector(newSketch), ""), ("3D Sketch…", #selector(sketch3D), ""),
                  ("Spatial Sweep & Loft…", #selector(spatialLoft), ""), ("Surface…", #selector(makeSurface), ""),
                  ("Sculpt…", #selector(sculptSurface), ""), ("Shape Study…", #selector(shapeStudy), ""), ("Engrave Text…", #selector(engraveText), ""),
                  ("Wrap on Cylinder or Cone…", #selector(wrapOnCylinder), ""),
                  ("Edit Faces…", #selector(editLocalFace), ""), nil], to: modeling)
        for (index, kind) in ModelCommand.Kind.allCases.enumerated() {
            add(kind.rawValue + "…", #selector(model(_:)), tag: index, to: modeling)
            if kind == .hole { add("Hole from Sketch Plane…", #selector(sketchPlaneHole), to: modeling) }
        }
        modeling.addItem(.separator())
        add("Capture Intersecting Targets", #selector(captureIntersectingProfileTargets), to: modeling)
        add("Make Independent…", #selector(makeInstanceIndependent), to: modeling)
        add("Motor Drive…", #selector(editMotor), to: modeling)
        add("Assembly Constraints…", #selector(editMechanism), to: modeling)
        add("Frame Designer…", #selector(frameDesigner), to: modeling)
        add("Flexible Components…", #selector(flexEditor), to: modeling)
        add("Linkage Study…", #selector(linkageStudy), to: modeling)
        add("Synthesize Linkage…", #selector(synthesis), to: modeling)
        add("Right-Angle Drive…", #selector(rightAngleDrive), to: modeling)
        add("Drive Engineering…", #selector(driveEngineering), to: modeling)
        add("Precision Inspection…", #selector(precisionInspection), to: modeling)
        add("Compound Motion…", #selector(compoundMotion), to: modeling)
        add("Structural Study…", #selector(editStructural), to: modeling)
        add("Optimize Under Load…", #selector(optimizeLoads), to: modeling)
        add("Suspension Study…", #selector(editSuspension), to: modeling)
        add("Assembly Motion…", #selector(editAssemblyMotion), to: modeling)
        add("Move Joint", #selector(moveJoint), to: modeling)
        add("Recover Turning…", #selector(recoverTurning), to: modeling)
        add("Recover Plate…", #selector(recoverPlate), to: modeling)
        add("Mechanical Design…", #selector(mechanicalDesign), to: modeling)
        add("Assembly Lens…", #selector(assemblyLens), to: modeling)
        add("Linked Assemblies…", #selector(linkedAssemblies), to: modeling)
        add("Linked Dimensions…", #selector(linkedDimensions), to: modeling)
        add("Design Checks…", #selector(showDesignChecks), to: modeling)
        add("Manufacturing Checks…", #selector(manufacturingChecks), to: modeling)
        add("Measure", #selector(measure), to: modeling)

        let view = menu("View")
        for (index, workspace) in SceneDocument.Workspace.allCases.enumerated() {
            add(workspace.rawValue + " Workspace", #selector(switchWorkspace(_:)), key: String(index + 1), tag: index, to: view)
        }
        view.addItem(.separator())
        addItems([("Exploded View…", #selector(editExplodedView), ""),
                  ("Show Exploded View", #selector(toggleExplodedView), "")], to: view)
        view.addItem(.separator())
        add("Focus Mode", #selector(toggleFocusMode), key: "f", modifiers: [.command, .shift], to: view)
        add("Fit All", #selector(fit), key: "0", to: view)
        add("Fit Selection", #selector(fitSelection), key: "0", modifiers: [.command, .shift], to: view)
        add("Saved Views…", #selector(showSavedCameraViews), to: view)
        add("Photo Studio", #selector(toggleStudio), to: view)
        addItems([("Isolate Selection", #selector(isolateSelection), ""), ("Exit Isolation", #selector(exitBodyIsolation), ""),
                  ("Show All Bodies", #selector(showAllBodies), ""), ("Hide All Bodies", #selector(hideAllBodies), ""),
                  ("Show Tangent Edges", #selector(toggleTangentEdges), "")], to: view)
        add("Select Body…", #selector(selectBodyFromNavigator), key: "b", modifiers: [.command, .option], to: view)
        view.addItem(.separator())
        for (index, orientation) in Camera.Orientation.allCases.enumerated() {
            add(orientation.rawValue, #selector(orient(_:)), tag: index, to: view)
        }
        view.addItem(.separator())
        add("Show Tab Bar", #selector(NSWindow.toggleTabBar(_:)), key: "t", modifiers: [.command, .shift], target: nil, to: view)
        add("Show All Tabs", #selector(NSWindow.toggleTabOverview(_:)), target: nil, to: view)

        let windowMenu = menu("Window")
        add("Show Previous Tab", #selector(NSWindow.selectPreviousTab(_:)), key: "\t",
            modifiers: [.control, .shift], target: nil, to: windowMenu)
        add("Show Next Tab", #selector(NSWindow.selectNextTab(_:)), key: "\t",
            modifiers: [.control], target: nil, to: windowMenu)
        add("Move Tab to New Window", #selector(NSWindow.moveTabToNewWindow(_:)), target: nil, to: windowMenu)
        add("Merge All Windows", #selector(NSWindow.mergeAllWindows(_:)), target: nil, to: windowMenu)
        NSApp.windowsMenu = windowMenu
        let help = menu("Help")
        add("MacCad Help Center", #selector(showHelpCenter), key: "?", to: help)
        add("Help for Current Tool", #selector(explainCurrentTool), key: "\u{F704}", modifiers: [], to: help)
        help.addItem(.separator())
        add("Welcome to MacCad", #selector(showWelcome), to: help)
        add("Guided Tours", #selector(showTours), to: help)
        add("Example Gallery", #selector(showGallery), to: help)
        add("Start MacCad Tutorial", #selector(startTutorial), to: help)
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
app.setActivationPolicy(Application.backgroundTests || QualificationOptions.background ? .accessory : .regular)
app.run()
