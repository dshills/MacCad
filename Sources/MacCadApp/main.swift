import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

@MainActor
private final class MacCadWindow: NSWindow {
    weak var sceneDocument: SceneDocument?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.charactersIgnoringModifiers == "\u{1b}",
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           attachedSheet == nil, let document = sceneDocument, document.sketch != nil || document.command != nil {
            if !event.isARepeat,
               document.isRebuildingSketch || !ModelDimensionField.cancelFocusedValue(in: self) {
                document.cancelCommand()
            }
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class DocumentWindow: NSWindowController, NSWindowDelegate {
    let sceneDocument: SceneDocument
    var didClose: (() -> Void)?
    private let save: () -> Task<Bool, Never>?
    private var observations: Set<AnyCancellable> = []
    private var closeApproved = false
    private var checkingClose = false

    init(document: SceneDocument, openSTEP: @escaping () -> Void,
         exportToFile: @escaping (SceneDocument.ExchangeFormat, String, [GeometryService.ExchangeBody]) -> Void,
         save: @escaping () -> Task<Bool, Never>?) {
        self.sceneDocument = document
        self.save = save
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1090, height: 750)
        let startingSize = NSSize(width: min(1050, visible.width - 40), height: min(690, visible.height - 60))
        let window = MacCadWindow(contentRect: NSRect(origin: .zero, size: startingSize),
                                  styleMask: [.titled, .closable, .resizable, .miniaturizable],
                                  backing: .buffered, defer: false)
        super.init(window: window)
        window.sceneDocument = document
        window.delegate = self
        window.title = "MacCad"
        window.minSize = NSSize(width: 790, height: 460)
        window.contentViewController = NSHostingController(rootView:
            WorkspaceView(document: document, openSTEP: openSTEP, exportToFile: exportToFile))
        window.setContentSize(startingSize)
        window.center()
        document.$url.sink { [weak window] url in
            window?.representedURL = url
            window?.title = url?.deletingPathExtension().lastPathComponent ?? "Untitled — MacCad"
        }.store(in: &observations)
        document.$part.combineLatest(document.$savedRevision).sink { [weak window, weak document] part, saved in
            if document?.url == nil, let title = document?.recoveryTitle { window?.title = title + " — MacCad" }
            window?.isDocumentEdited = part.package.manifest.revision != saved
        }.store(in: &observations)
    }

    required init?(coder: NSCoder) { nil }

    func windowWillClose(_ notification: Notification) {
        sceneDocument.cancelOperations()
        didClose?()
    }

    var needsCloseCheck: Bool { sceneDocument.dirty || sceneDocument.editing || sceneDocument.saving }

    static func canRequestClose(_ document: SceneDocument, hasAttachedSheet: Bool) -> Bool {
        !hasAttachedSheet && !document.saving && !document.fileFinalizing
    }

    var canRequestClose: Bool {
        guard let window, !checkingClose else { return false }
        return Self.canRequestClose(sceneDocument, hasAttachedSheet: window.attachedSheet != nil)
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closeApproved { return true }
        guard canRequestClose else { return false }
        if !needsCloseCheck && !sceneDocument.hasPendingSaveRecovery { return true }
        Task { [weak self] in
            guard let self, await confirmClose(), sceneDocument.beginCloseFinalization() else { return }
            if sceneDocument.dirty {
                guard await sceneDocument.discardRecovery() else {
                    sceneDocument.abortCloseFinalization()
                    return
                }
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
        if sceneDocument.editing {
            let alert = NSAlert()
            alert.messageText = "A command is in progress."
            alert.informativeText = "Continuing keeps your draft and preview in this window."
            alert.addButton(withTitle: "Continue Editing").keyEquivalent = "\u{1b}"
            alert.addButton(withTitle: "Cancel Command and Close")
            guard await closeSheet(alert, for: window) == .alertSecondButtonReturn else { return false }
            sceneDocument.cancelEditing()
        }
        guard sceneDocument.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to this document?"
        alert.informativeText = "Discard removes the unsaved changes in this window."
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        switch await closeSheet(alert, for: window) {
        case .alertFirstButtonReturn:
            guard await save()?.value == true else { return false }
            return !sceneDocument.dirty
        case .alertSecondButtonReturn: return true
        default: return false
        }
    }

    private func closeSheet(_ alert: NSAlert, for window: NSWindow) async -> NSApplication.ModalResponse {
        await withCheckedContinuation { reply in
            alert.beginSheetModal(for: window) { reply.resume(returning: $0) }
        }
    }

}

@MainActor
final class Application: NSObject, NSApplicationDelegate, NSMenuItemValidation {
    private static let stepExtensions = ["step", "stp"]

    private var windows: [DocumentWindow] = []
    private var quitting = false
    private var opening: [URL: (location: NativeDocumentLocation, window: DocumentWindow)] = [:]
    private lazy var geometry = GeometryService(
        resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT", isDirectory: true)
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        if let options = QualificationOptions.from(CommandLine.arguments) {
            let tracker = ViewportPresentations()
            let document = createWindow(presentations: tracker).sceneDocument
            NSApp.activate(ignoringOtherApps: true)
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
        if windows.isEmpty { _ = createWindow() }
        NSApp.activate(ignoringOtherApps: true)
        Task { await self.presentRecovery(automatically: true) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !quitting else { return .terminateLater }
        guard windows.contains(where: { $0.needsCloseCheck || $0.sceneDocument.hasPendingSaveRecovery }) else {
            return .terminateNow
        }
        quitting = true
        Task {
            defer { quitting = false }
            let pending = windows
            var accepted: [ObjectIdentifier: (CADID, UInt64)] = [:]
            for window in pending {
                guard await window.confirmClose() else {
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                let manifest = window.sceneDocument.part.package.manifest
                accepted[ObjectIdentifier(window)] = (manifest.documentId, manifest.revision)
            }
            guard pending == windows, windows.allSatisfy({ window in
                let document = window.sceneDocument
                let manifest = document.part.package.manifest
                guard let (id, revision) = accepted[ObjectIdentifier(window)] else { return false }
                return !document.editing && !document.saving && manifest.documentId == id && manifest.revision == revision
            }) else {
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            var locked: [SceneDocument] = []
            for window in pending {
                let document = window.sceneDocument
                guard document.beginCloseFinalization() else {
                    locked.forEach { $0.abortCloseFinalization() }
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                locked.append(document)
            }
            if locked.allSatisfy({ !$0.dirty }) {
                for document in locked { await document.finishPendingSaveRecovery() }
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            do {
                var discards: [RecoveryStore.QuitDiscard] = []
                for document in locked {
                    discards.append(contentsOf: try await document.prepareRecoveryForQuit())
                }
                try await RecoveryStore.commitQuitDiscards(discards)
            } catch {
                locked.forEach { $0.abortCloseFinalization() }
                (current?.sceneDocument ?? locked.last)?.report(error)
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var current: DocumentWindow? {
        windows.first { $0.window === NSApp.keyWindow } ?? windows.first { $0.window === NSApp.mainWindow }
    }

    private var closeTarget: DocumentWindow? {
        guard let active = NSApp?.keyWindow ?? NSApp?.mainWindow else { return nil }
        return windows.first { $0.window === active }
    }

    private func createWindow(presentations: ViewportPresentations? = nil) -> DocumentWindow {
        let document = SceneDocument(geometry: geometry)
        document.qualificationPresentations = presentations
        let controller = DocumentWindow(document: document, openSTEP: { [weak self] in self?.openSTEP() },
                                        exportToFile: { [weak self, weak document] format, name, bodies in
            guard let document else { return }
            self?.chooseExportDestination(document, format: format, fileName: name, bodies: bodies)
        }, save: { [weak self, weak document] in
            guard let self, let document else { return nil }
            return self.save(document)
        })
        controller.didClose = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.windows.removeAll { $0 === controller }
            self.opening = self.opening.filter { $0.value.window !== controller }
        }
        windows.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    @objc private func newWindow() {
        guard !quitting else { return }
        _ = createWindow()
    }

    @objc private func openFilePanel() {
        guard !quitting else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.macCadPart] + stepFileTypes
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { openFile(at: url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !quitting else { return }
        for url in urls { openFile(at: url) }
    }

    private var stepFileTypes: [UTType] {
        Self.stepExtensions.compactMap { UTType(filenameExtension: $0) }
    }

    private func openFile(at url: URL) {
        guard !quitting else { return }
        let suffix = url.pathExtension.lowercased()
        if suffix == "maccad" {
            openPart(at: url)
        } else if Self.stepExtensions.contains(suffix) {
            createWindow().sceneDocument.openSTEP(url, asNewDocument: true)
        }
    }

    private func openPart(at url: URL) {
        let location = NativeDocumentLocation(url)
        if let existing = windowClaiming(location) {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let window = createWindow()
        opening[location.url] = (location, window)
        let operation = window.sceneDocument.openPart(location.url)
        Task { [weak self, weak window] in
            await operation.value
            guard self?.opening[location.url]?.window === window else { return }
            self?.opening[location.url] = nil
        }
    }

    private func windowClaiming(_ location: NativeDocumentLocation, ignoring document: SceneDocument? = nil) -> DocumentWindow? {
        windows.first { $0.sceneDocument !== document && $0.sceneDocument.ownsNativeLocation(location) }
            ?? opening.values.first { $0.window.sceneDocument !== document && $0.location.matches(location) }?.window
    }

    @objc private func duplicate() {
        guard !quitting, let source = current?.sceneDocument, source.canDuplicate else { return }
        let contents = source.part.package
        createWindow().sceneDocument.openCopy(contents)
    }

    @objc private func saveCopy() {
        guard let document = current?.sceneDocument else { return }
        _ = save(document, asCopy: true)
    }

    @objc private func revert() {
        guard let document = current?.sceneDocument, let url = document.url, !document.editing, !document.saving else { return }
        _ = reload(document, from: url, label: "Revert")
    }

    private func reload(_ document: SceneDocument, from url: URL, label: String) -> Task<Void, Never>? {
        if document.dirty {
            let alert = NSAlert()
            alert.messageText = "Discard unsaved changes?"
            alert.informativeText = "MacCad will validate the saved document before replacing this window’s contents."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: label)
            guard alert.runModal() == .alertSecondButtonReturn else { return nil }
        }
        return document.openPart(url, replacing: true)
    }

    @objc private func recovery() { Task { await presentRecovery(automatically: false) } }

    private func presentRecovery(automatically: Bool) async {
        guard !quitting else { return }
        let offers = await RecoveryStore.offers()
        guard !quitting, !automatically || !offers.isEmpty else { return }
        let alert = NSAlert()
        alert.messageText = offers.isEmpty ? "No documents to recover." : "Recover Unsaved Documents"
        guard !offers.isEmpty else {
            alert.addButton(withTitle: "OK")
            alert.runModal()
            return
        }
        alert.informativeText = "Choose a snapshot from an interrupted editing session."
        let options = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 365, height: 29))
        options.setAccessibilityLabel("Recovery snapshot")
        for offer in offers {
            let stamp = offer.entry.date.formatted(date: .abbreviated, time: .shortened)
            options.addItem(withTitle: "\(offer.entry.title) · \(stamp)" + (offer.divergent ? " · Potentially divergent" : ""))
        }
        alert.accessoryView = options
        alert.addButton(withTitle: "Recover")
        alert.addButton(withTitle: "Discard Snapshot")
        alert.addButton(withTitle: "Later")
        let action = alert.runModal()
        guard !quitting, action != .alertThirdButtonReturn,
              offers.indices.contains(options.indexOfSelectedItem) else { return }
        do {
            let claim = try RecoveryStore.claim(offers[options.indexOfSelectedItem])
            if action == .alertFirstButtonReturn {
                let package = try await claim.load()
                guard !quitting else { return }
                createWindow().sceneDocument.openCopy(package, claim: claim)
            } else if action == .alertSecondButtonReturn {
                try claim.discard()
            }
        } catch {
            current?.sceneDocument.report(error)
        }
    }

    @objc private func saveCurrent() {
        if let document = current?.sceneDocument { _ = save(document) }
    }

    @objc func closeDocument() {
        guard !quitting, let closeTarget, closeTarget.canRequestClose else { return }
        closeTarget.window?.performClose(nil)
    }

    private var textUndoEditor: NSTextView? {
        guard let window = NSApp.keyWindow, let editor = window.firstResponder as? NSTextView else { return nil }
        if current?.sceneDocument.showsSketchCanvas == true,
           ModelDimensionField.hasFocusedCommittedValue(in: window) { return nil }
        return editor
    }

    @objc private func undo() {
        if let editor = textUndoEditor { editor.undoManager?.undo() }
        else { current?.sceneDocument.undo() }
    }
    @objc private func redo() {
        if let editor = textUndoEditor { editor.undoManager?.redo() }
        else { current?.sceneDocument.redo() }
    }
    @objc private func selectAllInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText {
            editor.selectAll(sender)
        } else if let document = current?.sceneDocument, document.showsSketchCanvas, current?.window?.attachedSheet == nil {
            document.selectAllSketchCurves()
        } else {
            NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: sender)
        }
    }
    private static let sketchPasteboardType = NSPasteboard.PasteboardType("org.maccad.sketch-curves")
    private static let sketchClipboardLimit = 32 * 1024 * 1024

    @objc private func copyInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText {
            editor.copy(sender)
            return
        }
        guard let current, current.window?.attachedSheet == nil, current.sceneDocument.showsSketchCanvas else {
            NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: sender)
            return
        }
        let document = current.sceneDocument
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
            let clipboard = NSPasteboard.general
            clipboard.clearContents()
            guard clipboard.writeObjects([item]) else {
                throw SketchError.invalid("The selected curves could not be written to the clipboard.")
            }
        } catch {
            document.report(error)
        }
    }

    @objc private func pasteInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText {
            editor.paste(sender)
            return
        }
        guard let current, current.window?.attachedSheet == nil, current.sceneDocument.showsSketchCanvas else {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: sender)
            return
        }
        let document = current.sceneDocument
        guard document.canPasteSketchCurves else { return }
        guard let data = NSPasteboard.general.data(forType: Self.sketchPasteboardType), data.count <= Self.sketchClipboardLimit else {
            document.report(SketchError.invalid("The clipboard does not contain a supported MacCad sketch."))
            return
        }
        do {
            document.beginSketchPaste(try JSONDecoder().decode(SketchClipboardPayload.self, from: data))
        } catch {
            document.report(SketchError.invalid("The clipboard does not contain a supported MacCad sketch."))
        }
    }

    @objc private func deleteInWorkspace(_ sender: NSMenuItem) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSText {
            editor.deleteBackward(sender)
        } else if current?.window?.attachedSheet == nil {
            current?.sceneDocument.deleteSelectedSketchCurves()
        }
    }
    @objc private func cancelCommand() {
        guard let current else { return }
        if !current.sceneDocument.isRebuildingSketch, current.sceneDocument.sketchTools.marquee == nil,
           let window = current.window, ModelDimensionField.cancelFocusedValue(in: window) { return }
        current.sceneDocument.cancelCommand()
    }

    private func save(_ document: SceneDocument, asCopy: Bool = false) -> Task<Bool, Never>? {
        guard document.canSave else { return nil }
        if let url = document.url, !asCopy {
            let operation = document.savePart(to: url)
            return Task { [weak self, weak document] in
                if await operation.value { return true }
                guard let self, let document else { return false }
                if let message = document.saveLocationFailure {
                    let alert = NSAlert()
                    alert.messageText = "The document couldn’t be saved."
                    alert.informativeText = message + " Your changes are still open."
                    alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
                    alert.addButton(withTitle: "Save a Copy…")
                    guard alert.runModal() == .alertSecondButtonReturn else { return false }
                    return await self.save(document, asCopy: true)?.value ?? false
                }
                guard document.saveConflict else { return false }
                let alert = NSAlert()
                alert.messageText = "The saved document changed."
                alert.informativeText = "Save your changes to a copy, or reload the current file."
                alert.addButton(withTitle: "Cancel")
                alert.addButton(withTitle: "Save a Copy…")
                alert.addButton(withTitle: "Reload…")
                switch alert.runModal() {
                case .alertSecondButtonReturn: return await self.save(document, asCopy: true)?.value ?? false
                case .alertThirdButtonReturn:
                    return await self.reload(document, from: url, label: "Reload")?.value != nil && !document.dirty
                default: return false
                }
            }
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.macCadPart]
        let base = document.url?.deletingPathExtension().lastPathComponent ?? document.recoveryTitle ?? "Untitled"
        panel.nameFieldStringValue = base + (asCopy ? " Copy" : "") + ".maccad"
        guard panel.runModal() == .OK, let chosen = panel.url else { return nil }
        let canonical = chosen.standardizedFileURL
        guard windowClaiming(NativeDocumentLocation(canonical), ignoring: document) == nil else {
            document.report(SketchError.invalid("That document is already open. Choose another destination."))
            return nil
        }
        return document.savePart(to: canonical, asCopy: asCopy)
    }

    @objc private func openSTEP() { chooseSTEP(addingTo: nil) }
    @objc private func importSTEP() { if let document = current?.sceneDocument { chooseSTEP(addingTo: document) } }

    private func chooseSTEP(addingTo document: SceneDocument?) {
        guard !quitting else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = stepFileTypes
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if let document { document.openSTEP(url) }
        else { openFile(at: url) }
    }

    @objc private func exportCurrent() {
        if let current, current.window?.attachedSheet == nil { current.sceneDocument.chooseExport(.step) }
    }

    @objc private func exportSTL() {
        if let current, current.window?.attachedSheet == nil { current.sceneDocument.chooseExport(.stl) }
    }

    private func chooseExportDestination(_ document: SceneDocument, format: SceneDocument.ExchangeFormat,
                                         fileName: String, bodies: [GeometryService.ExchangeBody]) {
        guard !bodies.isEmpty, let window = windows.first(where: { $0.sceneDocument === document })?.window else { return }
        let panel = NSSavePanel()
        let suffix = format.rawValue.lowercased()
        panel.allowedContentTypes = [UTType(filenameExtension: suffix) ?? .data]
        panel.nameFieldStringValue = fileName
        panel.beginSheetModal(for: window) { [weak document] response in
            guard response == .OK, let url = panel.url else { return }
            document?.exportGeometry(bodies, format: format, to: url)
        }
    }

    @objc private func model(_ sender: NSMenuItem) {
        current?.sceneDocument.beginCommand(ModelCommand.Kind.allCases[sender.tag])
    }

    @objc private func findCommand() { current?.sceneDocument.showCommandSearch() }

    @objc private func findInNavigator() { current?.sceneDocument.findInNavigator() }

    @objc private func selectBodyFromNavigator() {
        guard let controller = current, let window = controller.window else { return }
        let document = controller.sceneDocument
        let records = document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }
        if records.count == 1, let record = records.first {
            document.selectBody(record.id)
            return
        }
        guard !records.isEmpty else { return }
        let choice = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 270, height: 26))
        choice.setAccessibilityLabel("Body")
        let names = document.bodyDisplayNames
        for record in records {
            let title = names.label(for: record.id, includingVisibility: true)
            choice.menu?.addItem(NSMenuItem(title: title, action: nil, keyEquivalent: ""))
        }
        if let selected = records.firstIndex(where: { $0.id == document.selectedBody }) {
            choice.selectItem(at: selected)
        }
        let alert = NSAlert()
        alert.messageText = "Select a Body"
        alert.accessoryView = choice
        alert.addButton(withTitle: "Select")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = choice
        alert.beginSheetModal(for: window) { result in
            guard result == .alertFirstButtonReturn, records.indices.contains(choice.indexOfSelectedItem) else { return }
            document.selectBody(records[choice.indexOfSelectedItem].id)
        }
    }

    @objc private func measure() { current?.sceneDocument.measure() }
    @objc private func editParameters() { current?.sceneDocument.beginParameterEditing() }

    @objc private func fit() { current?.sceneDocument.fit() }
    @objc private func fitSelection() { current?.sceneDocument.fitSelection() }
    @objc private func isolateSelection() { current?.sceneDocument.isolateSelection() }
    @objc private func exitBodyIsolation() { current?.sceneDocument.exitBodyIsolation() }
    @objc private func toggleTangentEdges() { current?.sceneDocument.toggleTangentEdges() }

    @objc private func newSketch() {
        guard let document = current?.sceneDocument else { return }
        document.beginSketch(plane: document.sketchDatum)
    }

    @objc private func switchWorkspace(_ sender: NSMenuItem) {
        guard SceneDocument.Workspace.allCases.indices.contains(sender.tag) else { return }
        current?.sceneDocument.switchWorkspace(to: SceneDocument.Workspace.allCases[sender.tag])
    }

    @objc private func orient(_ sender: NSMenuItem) {
        guard Camera.Orientation.allCases.indices.contains(sender.tag) else { return }
        current?.sceneDocument.orient(Camera.Orientation.allCases[sender.tag],
                                      animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard !quitting else { return false }
        switch menuItem.action {
        case #selector(closeDocument): return closeTarget?.canRequestClose == true
        case #selector(saveCopy), #selector(saveCurrent):
            return current?.sceneDocument.canSave == true
        case #selector(revert):
            guard let document = current?.sceneDocument else { return false }
            return document.url != nil && !document.editing && !document.saving
        case #selector(duplicate): return current?.sceneDocument.canDuplicate == true
        case #selector(importSTEP): return current?.sceneDocument.editing == false
        case #selector(undo):
            let editor = textUndoEditor
            menuItem.title = editor == nil && current?.sceneDocument.showsSketchCanvas == true ? "Undo Sketch Edit" : "Undo"
            if let editor { return editor.undoManager?.canUndo == true }
            return current?.sceneDocument.canUndo == true
        case #selector(redo):
            let editor = textUndoEditor
            menuItem.title = editor == nil && current?.sceneDocument.showsSketchCanvas == true ? "Redo Sketch Edit" : "Redo"
            if let editor { return editor.undoManager?.canRedo == true }
            return current?.sceneDocument.canRedo == true
        case #selector(selectAllInWorkspace):
            let inSketch = current?.sceneDocument.showsSketchCanvas == true && current?.window?.attachedSheet == nil
            if NSApp.keyWindow?.firstResponder is NSText {
                menuItem.title = "Select All"
                return true
            }
            menuItem.title = inSketch ? "Select All Sketch Curves" : "Select All"
            if inSketch { return current?.sceneDocument.canSelectAllSketchCurves == true }
            return NSApp.target(forAction: #selector(NSText.selectAll(_:)), to: nil, from: menuItem) != nil
        case #selector(deleteInWorkspace):
            if let editor = NSApp.keyWindow?.firstResponder as? NSText {
                menuItem.title = "Delete"
                return editor.isEditable
            }
            menuItem.title = "Delete Selected Curves"
            return current?.window?.attachedSheet == nil && current?.sceneDocument.canDeleteSketchSelection == true
        case #selector(copyInWorkspace), #selector(pasteInWorkspace):
            let copying = menuItem.action == #selector(copyInWorkspace)
            let textAction = copying ? #selector(NSText.copy(_:)) : #selector(NSText.paste(_:))
            if let editor = NSApp.keyWindow?.firstResponder as? NSText {
                menuItem.title = copying ? "Copy" : "Paste"
                return copying ? editor.selectedRange.length > 0 : editor.isEditable
            }
            if let current, current.window?.attachedSheet == nil, current.sceneDocument.showsSketchCanvas {
                menuItem.title = copying ? "Copy Sketch Curves" : "Paste Sketch Curves"
                if copying { return current.sceneDocument.canCopySketchCurves }
                return current.sceneDocument.canPasteSketchCurves
                    && NSPasteboard.general.availableType(from: [Self.sketchPasteboardType]) != nil
            }
            menuItem.title = copying ? "Copy" : "Paste"
            return NSApp.target(forAction: textAction, to: nil, from: menuItem) != nil
        case #selector(cancelCommand): return current != nil
        case #selector(exportCurrent), #selector(exportSTL):
            return current?.sceneDocument.canChooseExport == true && current?.window?.attachedSheet == nil
        case #selector(selectBodyFromNavigator):
            guard let document = current?.sceneDocument else { return false }
            return !document.editing && !document.part.bodies.isEmpty
        case #selector(measure): return current?.sceneDocument.editing == false
        case #selector(editParameters): return current?.sceneDocument.canEditParameters == true
        case #selector(findCommand): return current?.sceneDocument.canFindCommand == true
        case #selector(findInNavigator): return current?.sceneDocument.canFindInNavigator == true
        case #selector(newSketch): return current?.sceneDocument.canStartFeature == true && current?.sceneDocument.commandSearch == false
        case #selector(model): return current?.sceneDocument.canBegin(ModelCommand.Kind.allCases[menuItem.tag]) == true
        case #selector(switchWorkspace):
            guard let document = current?.sceneDocument,
                  SceneDocument.Workspace.allCases.indices.contains(menuItem.tag) else { return false }
            let active = document.workspace == SceneDocument.Workspace.allCases[menuItem.tag]
            menuItem.state = active ? .on : .off
            return !active && document.canSwitchWorkspace
        case #selector(fit):
            return current != nil
        case #selector(fitSelection):
            return current?.sceneDocument.canFitSelection == true
        case #selector(isolateSelection):
            return current?.sceneDocument.canIsolateSelection == true
        case #selector(exitBodyIsolation):
            return current?.sceneDocument.showsBodyIsolation == true
        case #selector(toggleTangentEdges):
            guard let document = current?.sceneDocument else { return false }
            menuItem.state = document.showsTangentEdges ? .on : .off
            return !document.showsSketchCanvas
        case #selector(orient):
            return current.map { !$0.sceneDocument.showsSketchCanvas } ?? false
        default:
            return true
        }
    }

    private func buildMenus() {
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let menu = NSMenu(title: title)
            let item = NSMenuItem()
            item.submenu = menu
            main.addItem(item)
            return menu
        }
        func add(_ title: String, _ selector: Selector, key: String = "", to menu: NSMenu) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: selector, keyEquivalent: key)
            item.target = self
            menu.addItem(item)
            return item
        }

        let app = menu("MacCad")
        app.addItem(withTitle: "About MacCad", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        app.addItem(withTitle: "Quit MacCad", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let file = menu("File")
        _ = add("New", #selector(newWindow), key: "n", to: file)
        _ = add("Open…", #selector(openFilePanel), key: "o", to: file)
        _ = add("Save", #selector(saveCurrent), key: "s", to: file)
        _ = add("Save a Copy…", #selector(saveCopy), to: file)
        _ = add("Duplicate", #selector(duplicate), to: file)
        _ = add("Revert to Saved…", #selector(revert), to: file)
        _ = add("Recover Unsaved Documents…", #selector(recovery), to: file)
        file.addItem(.separator())
        _ = add("Open STEP…", #selector(openSTEP), to: file)
        _ = add("Import STEP…", #selector(importSTEP), to: file)
        _ = add("Export STEP…", #selector(exportCurrent), key: "e", to: file)
        _ = add("Export STL…", #selector(exportSTL), to: file)
        file.addItem(.separator())
        _ = add("Close", #selector(closeDocument), key: "w", to: file)

        let edit = menu("Edit")
        _ = add("Undo", #selector(undo), key: "z", to: edit)
        add("Redo", #selector(redo), key: "Z", to: edit).keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        _ = add("Copy", #selector(copyInWorkspace(_:)), key: "c", to: edit)
        _ = add("Paste", #selector(pasteInWorkspace(_:)), key: "v", to: edit)
        _ = add("Select All", #selector(selectAllInWorkspace(_:)), key: "a", to: edit)
        add("Delete Selected Curves", #selector(deleteInWorkspace(_:)), key: "\u{8}", to: edit).keyEquivalentModifierMask = []
        _ = add("Find in Navigator", #selector(findInNavigator), key: "f", to: edit)
        add("Cancel Command", #selector(cancelCommand), key: "\u{1b}", to: edit).keyEquivalentModifierMask = []

        let modeling = menu("Model")
        _ = add("Find Command…", #selector(findCommand), key: "k", to: modeling)
        _ = add("Parameters…", #selector(editParameters), to: modeling)
        _ = add("New Sketch", #selector(newSketch), to: modeling)
        modeling.addItem(.separator())
        for (index, kind) in ModelCommand.Kind.allCases.enumerated() {
            add(kind.rawValue + "…", #selector(model(_:)), to: modeling).tag = index
        }
        modeling.addItem(.separator())
        _ = add("Measure", #selector(measure), to: modeling)
        let view = menu("View")
        for (index, workspace) in SceneDocument.Workspace.allCases.enumerated() {
            add(workspace.rawValue + " Workspace", #selector(switchWorkspace(_:)), key: String(index + 1), to: view).tag = index
        }
        view.addItem(.separator())
        _ = add("Fit All", #selector(fit), key: "0", to: view)
        add("Fit Selection", #selector(fitSelection), key: "0", to: view).keyEquivalentModifierMask = [.command, .shift]
        _ = add("Isolate Selection", #selector(isolateSelection), to: view)
        _ = add("Exit Isolation", #selector(exitBodyIsolation), to: view)
        _ = add("Show Tangent Edges", #selector(toggleTangentEdges), to: view)
        add("Select Body…", #selector(selectBodyFromNavigator), key: "b", to: view).keyEquivalentModifierMask = [.command, .option]
        view.addItem(.separator())
        for (index, orientation) in Camera.Orientation.allCases.enumerated() {
            add(orientation.rawValue, #selector(orient(_:)), to: view).tag = index
        }
        NSApp.windowsMenu = menu("Window")
        NSApp.mainMenu = main
    }
}

private extension UTType {
    static let macCadPart = UTType(exportedAs: "org.maccad.part", conformingTo: .package)
}

let app = NSApplication.shared
let application = Application()
app.delegate = application
app.setActivationPolicy(.regular)
app.run()
