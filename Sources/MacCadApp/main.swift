import AppKit
import Combine
import MacCadCore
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

    init(document: SceneDocument, openSTEP: @escaping () -> Void, exportSTEP: @escaping () -> Void,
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
            WorkspaceView(document: document, openSTEP: openSTEP, exportSTEP: exportSTEP))
        window.setContentSize(startingSize)
        window.center()
        document.$url.sink { [weak window] url in
            window?.representedURL = url
            window?.title = url?.deletingPathExtension().lastPathComponent ?? "Untitled — MacCad"
        }.store(in: &observations)
        document.$part.combineLatest(document.$savedRevision).sink { [weak window] part, saved in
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
        guard !checkingClose else { return false }
        checkingClose = true
        Task { [weak self] in
            guard let self else { return }
            if await confirmClose() {
                closeApproved = true
                sender.close()
            }
            checkingClose = false
        }
        return false
    }

    func confirmClose() async -> Bool {
        guard !sceneDocument.saving else { return false }
        if sceneDocument.editing {
            let alert = NSAlert()
            alert.messageText = "A command is in progress."
            alert.addButton(withTitle: "Continue Editing")
            alert.addButton(withTitle: "Cancel Command and Close")
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
            sceneDocument.cancelEditing()
        }
        guard sceneDocument.dirty else { return true }
        let alert = NSAlert()
        alert.messageText = "Save changes to this document?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Discard")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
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
    private var windows: [DocumentWindow] = []
    private var quitting = false
    private lazy var geometry = GeometryService(
        resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT", isDirectory: true)
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        buildMenus()
        if windows.isEmpty { _ = createWindow() }
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard windows.contains(where: \.needsCloseCheck) else { return .terminateNow }
        guard !quitting else { return .terminateLater }
        quitting = true
        Task {
            var accepted: [ObjectIdentifier: (CADID, UInt64)] = [:]
            for window in windows {
                guard await window.confirmClose() else {
                    quitting = false
                    sender.reply(toApplicationShouldTerminate: false)
                    return
                }
                let manifest = window.sceneDocument.part.package.manifest
                accepted[ObjectIdentifier(window)] = (manifest.documentId, manifest.revision)
            }
            quitting = false
            let stillApproved = windows.allSatisfy { window in
                let document = window.sceneDocument
                let manifest = document.part.package.manifest
                guard let (id, revision) = accepted[ObjectIdentifier(window)] else { return false }
                return !document.editing && !document.saving && manifest.documentId == id && manifest.revision == revision
            }
            sender.reply(toApplicationShouldTerminate: stillApproved)
        }
        return .terminateLater
    }

    private var current: DocumentWindow? {
        windows.first { $0.window === NSApp.keyWindow } ?? windows.first { $0.window === NSApp.mainWindow }
    }

    private func createWindow() -> DocumentWindow {
        let document = SceneDocument(geometry: geometry)
        let controller = DocumentWindow(document: document, openSTEP: { [weak self] in self?.openSTEP() },
                                        exportSTEP: { [weak self, weak document] in
            if let document { self?.exportSTEP(document) }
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
        for url in urls where url.pathExtension.lowercased() == "maccad" { openPart(at: url) }
    }

    private func openPart(at url: URL) {
        let canonical = url.standardizedFileURL.resolvingSymlinksInPath()
        if let existing = windows.first(where: { $0.sceneDocument.url?.standardizedFileURL.resolvingSymlinksInPath() == canonical }) {
            existing.window?.makeKeyAndOrderFront(nil)
        } else {
            createWindow().sceneDocument.openPart(canonical)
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

    private func save(_ document: SceneDocument) -> Task<Bool, Never>? {
        guard document.canSave else { return nil }
        if let url = document.url { return document.savePart(to: url) }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.macCadPart]
        panel.nameFieldStringValue = "Untitled.maccad"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return document.savePart(to: url)
    }

    @objc private func openSTEP() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = ["step", "stp"].compactMap { UTType(filenameExtension: $0) }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        createWindow().sceneDocument.openSTEP(url)
    }

    @objc private func exportCurrent() {
        if let document = current?.sceneDocument { exportSTEP(document) }
    }

    private func exportSTEP(_ document: SceneDocument) {
        guard let entry = document.entry, !document.isWorking, !document.isExporting else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "step") ?? .data]
        panel.nameFieldStringValue = entry.name + ".step"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        document.exportSTEP(to: url)
    }

    @objc private func fit() { current?.sceneDocument.fit() }

    @objc private func orient(_ sender: NSMenuItem) {
        guard Camera.Orientation.allCases.indices.contains(sender.tag) else { return }
        current?.sceneDocument.camera.angles = Camera.Orientation.allCases[sender.tag].angles
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(saveCurrent):
            return current?.sceneDocument.canSave == true
        case #selector(undo):
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView { return editor.undoManager?.canUndo == true }
            return current?.sceneDocument.canUndo == true
        case #selector(redo):
            if let editor = NSApp.keyWindow?.firstResponder as? NSTextView { return editor.undoManager?.canRedo == true }
            return current?.sceneDocument.canRedo == true
        case #selector(cancelCommand): return current?.sceneDocument.editing == true
        case #selector(exportCurrent):
            guard let document = current?.sceneDocument else { return false }
            return document.entry != nil && !document.isWorking && !document.isExporting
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
        file.addItem(.separator())
        _ = add("Open STEP…", #selector(openSTEP), to: file)
        _ = add("Export STEP…", #selector(exportCurrent), key: "e", to: file)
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
        _ = add("Cancel Command", #selector(cancelCommand), to: edit)

        let view = menu("View")
        _ = add("Fit All", #selector(fit), key: "0", to: view)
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
