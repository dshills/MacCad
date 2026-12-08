import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class DocumentWindow: NSWindowController, NSWindowDelegate {
    let sceneDocument: SceneDocument
    var didClose: (() -> Void)?
    private let save: () -> Task<Bool, Never>?
    private var observations: Set<AnyCancellable> = []
    private var closeApproved = false
    private var checkingClose = false

    init(document: SceneDocument, openSTEP: @escaping () -> Void, exportSTEP: @escaping () -> Void, exportSTL: @escaping () -> Void,
         save: @escaping () -> Task<Bool, Never>?) {
        self.sceneDocument = document
        self.save = save
        let visible = NSScreen.main?.visibleFrame.size ?? NSSize(width: 1090, height: 750)
        let startingSize = NSSize(width: min(1050, visible.width - 40), height: min(690, visible.height - 60))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: startingSize),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        super.init(window: window)
        window.delegate = self
        window.title = "MacCad"
        window.minSize = NSSize(width: 790, height: 460)
        window.contentViewController = NSHostingController(rootView:
            WorkspaceView(document: document, openSTEP: openSTEP, exportSTEP: exportSTEP, exportSTL: exportSTL))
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

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closeApproved || !needsCloseCheck { return true }
        guard !checkingClose, !sceneDocument.fileFinalizing else { return false }
        Task { [weak self] in
            guard let self, await confirmClose(), sceneDocument.beginCloseFinalization() else { return }
            guard await sceneDocument.discardRecovery() else {
                sceneDocument.abortCloseFinalization()
                return
            }
            closeApproved = true
            sender.close()
        }
        return false
    }

    func confirmClose() async -> Bool {
        guard let window, !checkingClose, window.attachedSheet == nil,
              !sceneDocument.saving, !sceneDocument.fileFinalizing else { return false }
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
    private var windows: [DocumentWindow] = []
    private var quitting = false
    private var opening: [URL: DocumentWindow] = [:]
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
        guard windows.contains(where: \.needsCloseCheck) else { return .terminateNow }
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
            for document in locked {
                guard await document.discardRecovery() else {
                    locked.forEach { $0.abortCloseFinalization() }
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
            }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private var current: DocumentWindow? {
        windows.first { $0.window === NSApp.keyWindow } ?? windows.first { $0.window === NSApp.mainWindow }
    }

    private func createWindow(presentations: ViewportPresentations? = nil) -> DocumentWindow {
        let document = SceneDocument(geometry: geometry)
        document.qualificationPresentations = presentations
        let controller = DocumentWindow(document: document, openSTEP: { [weak self] in self?.openSTEP() },
                                        exportSTEP: { [weak self, weak document] in
            if let document { self?.exportGeometry(document, format: .step) }
        }, exportSTL: { [weak self, weak document] in
            if let document { self?.exportGeometry(document, format: .stl) }
        }, save: { [weak self, weak document] in
            guard let self, let document else { return nil }
            return self.save(document)
        })
        controller.didClose = { [weak self, weak controller] in
            self?.windows.removeAll { $0 === controller }
        }
        windows.append(controller)
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        return controller
    }

    @objc private func newWindow() { _ = createWindow() }

    @objc private func openPartPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.macCadPart]
        panel.treatsFilePackagesAsDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url { openPart(at: url) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !quitting else { return }
        for url in urls where url.pathExtension.lowercased() == "maccad" { openPart(at: url) }
    }

    private func openPart(at url: URL) {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        if let existing = boundWindow(at: canonical) ?? opening[canonical] {
            existing.window?.makeKeyAndOrderFront(nil)
            return
        }
        let window = createWindow()
        opening[canonical] = window
        let operation = window.sceneDocument.openPart(canonical)
        Task { [weak self, weak window] in
            await operation.value
            guard self?.opening[canonical] === window else { return }
            self?.opening[canonical] = nil
        }
    }

    private func boundWindow(at url: URL, ignoring document: SceneDocument? = nil) -> DocumentWindow? {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        let identity = try? FileManager.default.attributesOfItem(atPath: canonical.path)
        return windows.first { window in
            let other = window.sceneDocument
            guard other !== document, let bound = other.url else { return false }
            if bound == canonical { return true }
            guard let device = identity?[.systemNumber] as? NSNumber,
                  let inode = identity?[.systemFileNumber] as? NSNumber,
                  let generation = other.fileGeneration else { return false }
            return device.int32Value == generation.device && inode.uint64Value == generation.inode
        }
    }

    @objc private func duplicate() {
        guard let source = current?.sceneDocument else { return }
        createWindow().sceneDocument.openCopy(source.part.package)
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
        let offers = await RecoveryStore.offers()
        if automatically && offers.isEmpty { return }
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
        guard action != .alertThirdButtonReturn, offers.indices.contains(options.indexOfSelectedItem) else { return }
        do {
            let claim = try RecoveryStore.claim(offers[options.indexOfSelectedItem])
            if action == .alertFirstButtonReturn {
                let package = try await claim.load()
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

    @objc private func undo() {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView { editor.undoManager?.undo() }
        else { current?.sceneDocument.undo() }
    }
    @objc private func redo() {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView { editor.undoManager?.redo() }
        else { current?.sceneDocument.redo() }
    }
    @objc private func cancelCommand() { current?.sceneDocument.cancelEditing() }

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
        guard boundWindow(at: canonical, ignoring: document) == nil, opening[canonical] == nil else {
            document.report(SketchError.invalid("That document is already open. Choose another destination."))
            return nil
        }
        return document.savePart(to: canonical, asCopy: asCopy)
    }

    @objc private func openSTEP() { chooseSTEP(addingTo: nil) }
    @objc private func importSTEP() { if let document = current?.sceneDocument { chooseSTEP(addingTo: document) } }

    private func chooseSTEP(addingTo document: SceneDocument?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["step", "stp"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        (document ?? createWindow().sceneDocument).openSTEP(url)
    }

    @objc private func exportCurrent() {
        if let document = current?.sceneDocument { exportGeometry(document, format: .step) }
    }

    @objc private func exportSTL() {
        if let document = current?.sceneDocument { exportGeometry(document, format: .stl) }
    }

    private func exportGeometry(_ document: SceneDocument, format: SceneDocument.ExchangeFormat) {
        guard !document.editing, !document.isExporting else { return }
        let scope = document.exportScope()
        let groups = [("All Visible", scope.visible), ("Selected Bodies", scope.selected)].filter { !$0.1.isEmpty }
        guard !groups.isEmpty else {
            document.report(SketchError.invalid("Show a body or explicitly select a hidden body to export."))
            return
        }
        let panel = NSSavePanel()
        let suffix = format.rawValue.lowercased()
        panel.allowedContentTypes = [UTType(filenameExtension: suffix) ?? .data]
        panel.nameFieldStringValue = (document.url?.deletingPathExtension().lastPathComponent ?? document.entry?.name ?? "Model") + "." + suffix
        let options = NSPopUpButton()
        groups.forEach { options.addItem(withTitle: "\($0.0) (\($0.1.count))") }
        options.setAccessibilityLabel("Export scope")
        let accessory = NSStackView(views: [NSTextField(labelWithString: format == .stl ? "Export STL (mm)" : "Export STEP"), options])
        accessory.spacing = 10
        panel.accessoryView = accessory
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !scope.problems.isEmpty {
            let alert = NSAlert()
            alert.messageText = "Some features failed or are blocked."
            alert.informativeText = scope.problems.joined(separator: "\n") + "\n\nExport the eligible bodies from this revision?"
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Export")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        document.exportGeometry(groups[options.indexOfSelectedItem].1, format: format, to: url)
    }

    @objc private func model(_ sender: NSMenuItem) {
        current?.sceneDocument.beginCommand(ModelCommand.Kind.allCases[sender.tag])
    }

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
        let names = Dictionary(grouping: records, by: \.name)
        var numbering: [String: Int] = [:]
        for record in records {
            let occurrence = numbering[record.name, default: 0] + 1
            numbering[record.name] = occurrence
            let total = names[record.name]?.count ?? 1
            let suffix = total > 1 ? " (\(occurrence) of \(total))" : ""
            let title = record.name + suffix + (record.visible ? "" : " (hidden)")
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

    @objc private func fit() { current?.sceneDocument.fit() }

    @objc private func orient(_ sender: NSMenuItem) {
        guard Camera.Orientation.allCases.indices.contains(sender.tag) else { return }
        current?.sceneDocument.camera.angles = Camera.Orientation.allCases[sender.tag].angles
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        guard !quitting else { return false }
        switch menuItem.action {
        case #selector(saveCopy), #selector(saveCurrent):
            return current?.sceneDocument.canSave == true
        case #selector(revert):
            guard let document = current?.sceneDocument else { return false }
            return document.url != nil && !document.editing && !document.saving
        case #selector(duplicate): return current != nil
        case #selector(importSTEP): return current?.sceneDocument.editing == false
        case #selector(undo):
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView { return editor.undoManager?.canUndo == true }
            return current?.sceneDocument.canUndo == true
        case #selector(redo):
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView { return editor.undoManager?.canRedo == true }
            return current?.sceneDocument.canRedo == true
        case #selector(cancelCommand): return current != nil
        case #selector(exportCurrent), #selector(exportSTL):
            guard let document = current?.sceneDocument else { return false }
            return document.entry != nil && !document.isWorking && !document.isExporting
        case #selector(selectBodyFromNavigator):
            guard let document = current?.sceneDocument else { return false }
            return !document.editing && !document.part.bodies.isEmpty
        case #selector(measure): return current?.sceneDocument.editing == false
        case #selector(model): return current?.sceneDocument.canBegin(ModelCommand.Kind.allCases[menuItem.tag]) == true
        case #selector(fit), #selector(orient):
            return current != nil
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
        _ = add("Open…", #selector(openPartPanel), key: "o", to: file)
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
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")

        let edit = menu("Edit")
        _ = add("Undo", #selector(undo), key: "z", to: edit)
        add("Redo", #selector(redo), key: "Z", to: edit).keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        add("Cancel Command", #selector(cancelCommand), key: "\u{1b}", to: edit).keyEquivalentModifierMask = []

        let modeling = menu("Model")
        for (index, kind) in ModelCommand.Kind.allCases.enumerated() {
            add(kind.rawValue + "…", #selector(model(_:)), to: modeling).tag = index
        }
        modeling.addItem(.separator())
        _ = add("Measure", #selector(measure), to: modeling)
        let view = menu("View")
        _ = add("Fit All", #selector(fit), key: "0", to: view)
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
