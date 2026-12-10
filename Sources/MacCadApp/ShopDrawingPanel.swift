import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch
import os
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension SceneDocument {
    var canShowShopDrawing: Bool {
        !editing && (!part.active.isEmpty || !part.package.manifest.shopDrawings.isEmpty)
    }
}

struct ShopDrawingExportTicket: Sendable {
    enum Interruption: Error, Equatable { case canceled, drawingChanged, closed }

    private let interruption = OSAllocatedUnfairLock<Interruption?>(initialState: nil)

    var reason: Interruption? { interruption.withLock { $0 } }

    func stop(_ reason: Interruption) {
        interruption.withLock { if $0 == nil { $0 = reason } }
    }

    func validate() throws {
        if let reason { throw reason }
    }
}

struct ShopDrawingPanel: View {
    private struct Section: Equatable {
        var fraction: Double
        var axis: ShopDrawingSettings.SectionAxis
        var reversed: Bool

        init(layout: ShopDrawingSettings?) {
            fraction = layout?.sectionFraction ?? 0.5
            axis = layout?.sectionAxis ?? .z
            reversed = layout?.sectionReversed ?? false
        }

        func settings(for body: CADID, dimensions: [ShopDrawingDimension]) throws -> ShopDrawingSettings {
            try ShopDrawingSettings(bodyID: body, sectionFraction: fraction,
                                    sectionAxis: axis, sectionReversed: reversed, dimensions: dimensions)
        }
    }

    private struct Request: Equatable {
        let documentID: CADID
        let revision: UInt64
        let bodyID: CADID
        let meshID: UUID?
        let section: Section
        let dimensions: [ShopDrawingDimension]

        func hasSameGeometry(as other: Self) -> Bool {
            documentID == other.documentID && revision == other.revision && bodyID == other.bodyID
                && meshID == other.meshID && section == other.section
        }
    }

    private struct Preview {
        let request: Request
        let sheet: ShopDrawingSheet
        let pdf: ShopDrawingPDF
        let document: PDFDocument
    }

    private struct Export {
        let request: Request
        let window: ObjectIdentifier?
        let ticket: ShopDrawingExportTicket
        let task: Task<Void, Never>
        var isStopping = false
    }

    @ObservedObject var document: SceneDocument
    @State private var selectedBody: CADID?
    @State private var section: Section
    @State private var dimensions: [ShopDrawingDimension]
    @State private var showsDimensionEditor = false
    @State private var preview: Preview?
    @State private var failure: (Request, String)?
    @State private var feedback: (request: Request, message: String)?
    @State private var export: Export?

    init(document: SceneDocument) {
        self.document = document
        let manifest = document.part.package.manifest
        let preferred = document.selectedBody.flatMap { document.part.active[$0] == nil ? nil : $0 }
        let body = preferred ?? manifest.shopDrawings.first?.bodyID
            ?? manifest.bodies.first { document.part.active[$0.id] != nil }?.id
        let layout = manifest.shopDrawings.first { $0.bodyID == body }
        _selectedBody = State(initialValue: body)
        _section = State(initialValue: Section(layout: layout))
        _dimensions = State(initialValue: layout?.dimensions ?? [])
    }

    private var bodyOptions: [CADID] {
        let manifest = document.part.package.manifest
        var ids = manifest.bodies.filter { document.part.active[$0.id] != nil }.map(\.id)
        for layout in manifest.shopDrawings where !ids.contains(layout.bodyID) { ids.append(layout.bodyID) }
        if let selectedBody, !ids.contains(selectedBody) { ids.append(selectedBody) }
        return ids
    }

    private var request: Request? { drawingRequest(for: document.part) }

    private func drawingRequest(for part: PartEvaluation) -> Request? {
        guard let selectedBody else { return nil }
        let manifest = part.package.manifest
        let meshID = part.active[selectedBody].flatMap { part.versions[$0]?.scene.mesh.id }
        return Request(documentID: manifest.documentId, revision: manifest.revision, bodyID: selectedBody, meshID: meshID,
                       section: section, dimensions: dimensions)
    }

    private var current: Preview? { preview.flatMap { $0.request == request ? $0 : nil } }
    private var currentFailure: String? { failure.flatMap { $0.0 == request ? $0.1 : nil } }
    private var editorSheet: ShopDrawingSheet? {
        guard let request, let preview, preview.request.hasSameGeometry(as: request) else { return nil }
        return preview.sheet
    }

    private var savedLayout: ShopDrawingSettings? {
        document.part.package.manifest.shopDrawings.first { $0.bodyID == selectedBody }
    }
    private var hasLayoutChanges: Bool {
        savedLayout.map { Section(layout: $0) != section || $0.dimensions != dimensions } ?? true
    }
    private var canSaveLayout: Bool {
        guard !document.editing, hasLayoutChanges, let current else { return false }
        return current.request.dimensions.allSatisfy {
            let resolved = current.sheet.resolve($0)
            return resolved.issue == nil && resolved.value != nil
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            Divider()
            if let current {
                ShopDrawingPDFView(document: current.document)
                if !current.pdf.issues.isEmpty { issues(current.pdf.issues) }
            } else if let currentFailure {
                ContentUnavailableView("Drawing unavailable", systemImage: "doc.text.magnifyingglass",
                                       description: Text(currentFailure))
            } else if selectedBody == nil {
                ContentUnavailableView("Choose a Body", systemImage: "cube")
            } else {
                ProgressView("Updating drawing…").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let feedback, feedback.request == request {
                Divider()
                Text(feedback.message).font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(9)
            }
        }
        .frame(minWidth: 700, minHeight: 510)
        .onChange(of: selectedBody) { _, _ in
            loadLayout(savedLayout)
        }
        .onChange(of: savedLayout) { _, layout in
            loadLayout(layout)
        }
        .onChange(of: request) { _, key in
            if let export, export.request != key { stopExport(.drawingChanged) }
            if feedback?.request != key { feedback = nil }
        }
        .onReceive(document.$part) { part in
            if let export, export.request != drawingRequest(for: part) { stopExport(.drawingChanged) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if let export, let window = notification.object as? NSWindow, export.window == ObjectIdentifier(window) {
                stopExport(.closed)
            }
        }
        .onDisappear { stopExport(.closed) }
        .task(id: request) { await generate(request) }
        .sheet(isPresented: $showsDimensionEditor) {
            if let editorSheet {
                ShopDrawingDimensionEditor(sheet: editorSheet, dimensions: $dimensions)
            } else {
                VStack(spacing: 16) {
                    if let currentFailure { Text(currentFailure) }
                    else { ProgressView("Updating drawing…") }
                    Button("Done") { showsDimensionEditor = false }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(20)
                .frame(minWidth: 460, minHeight: 200)
            }
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Picker("Body", selection: $selectedBody) {
                    if selectedBody == nil { Text("Choose a body").tag(nil as CADID?) }
                    ForEach(bodyOptions, id: \.self) { id in
                        let name = document.part.package.manifest.bodies.first { $0.id == id }?.name ?? "Saved body"
                        let available = document.part.active[id] != nil
                        Text(available ? name : "\(name) · Unavailable").tag(Optional(id))
                    }
                }.frame(maxWidth: 260).disabled(export != nil)
                Spacer()
                if document.editing {
                    Text("Showing committed geometry").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                }
                Button("Hole Dimensions…") { showsDimensionEditor = true }
                    .disabled(export != nil || document.editing || editorSheet == nil)
                Button("Save Layout", action: saveLayout)
                    .disabled(export != nil || !canSaveLayout)
                if let export {
                    ProgressView().controlSize(.small)
                    Button(export.isStopping ? "Canceling…" : "Cancel Export") { stopExport(.canceled) }
                        .disabled(export.isStopping)
                } else {
                    Button("Export PDF…", action: exportPDF)
                        .buttonStyle(.borderedProminent)
                        .disabled(document.editing || current?.pdf.issues.isEmpty != true)
                }
            }
            HStack(spacing: 10) {
                Text("Section plane")
                Picker("Section plane", selection: $section.axis) {
                    ForEach(ShopDrawingSettings.SectionAxis.allCases.reversed(), id: \.self) { axis in
                        Text(axis.planeLabel).tag(axis)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                Toggle("Reverse View", isOn: $section.reversed)
                    .toggleStyle(.checkbox)
                    .fixedSize()
                    .help("Look through the section plane from the opposite side")
                Slider(value: $section.fraction, in: ShopDrawingSettings.sectionRange, step: 0.01) {
                    Text("Section position")
                }
                .labelsHidden()
                .frame(minWidth: 90, maxWidth: 235)
                .help("Set a position between the body’s lower and upper bounds along the section axis")
                Text(section.fraction.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().frame(width: 42, alignment: .trailing)
                if let current {
                    Text("\(section.axis.rawValue.uppercased()) \(current.sheet.length(current.sheet.sectionCoordinate))")
                        .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 5)
            }
            .font(.callout)
            .disabled(export != nil || selectedBody.flatMap { document.part.active[$0] } == nil)
        }.padding(12)
    }

    private func issues(_ messages: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("PDF export unavailable", systemImage: "exclamationmark.triangle").font(.callout.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                        Text(message).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: 75)
        }.font(.callout).padding(10).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func generate(_ key: Request?) async {
        guard let key else { return }
        let part = document.part
        guard let version = part.active[key.bodyID], let body = part.versions[version] else {
            failure = (key, "The saved drawing’s body is unavailable. Restore it in the model or choose another body.")
            return
        }
        do {
            let sheet: ShopDrawingSheet
            if let preview, preview.request.hasSameGeometry(as: key) {
                sheet = preview.sheet
            } else {
                try await Task.sleep(for: .milliseconds(140))
                let name = part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body"
                sheet = try await ShopDrawingSheet.prepare(for: body, named: name, sectionFraction: key.section.fraction,
                                                           sectionAxis: key.section.axis, sectionReversed: key.section.reversed,
                                                           in: part, geometry: document.geometry)
            }
            try Task.checkCancellation()
            let pdf = try ShopDrawingPDF.render(sheet, dimensions: key.dimensions)
            guard let rendered = PDFDocument(data: pdf.data), rendered.pageCount == 1 else {
                throw ShopDrawingError.message("MacCad couldn’t open the generated sheet.")
            }
            guard key == request else { return }
            failure = nil
            preview = Preview(request: key, sheet: sheet, pdf: pdf, document: rendered)
        } catch is CancellationError {
            return
        } catch {
            if key == request { failure = (key, error.localizedDescription) }
        }
    }

    private func saveLayout() {
        guard canSaveLayout, let current else { return }
        do {
            let layout = try current.request.section.settings(for: current.request.bodyID,
                                                              dimensions: current.request.dimensions)
            if document.saveShopDrawing(layout) { report("Layout saved in the part. Save the part to keep it on disk.") }
            else { report(document.error ?? "The layout couldn’t be saved.") }
        } catch { report(error.localizedDescription) }
    }

    private func loadLayout(_ layout: ShopDrawingSettings?) {
        section = Section(layout: layout)
        dimensions = layout?.dimensions ?? []
    }

    private func report(_ message: String) {
        if let request { feedback = (request, message) }
    }

    private func exportPDF() {
        guard export == nil, !document.editing, let current, current.pdf.issues.isEmpty else { return }
        let window = NSApp.keyWindow
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = current.sheet.bodyName.replacingOccurrences(of: "/", with: "-") + " Drawing.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard window?.isVisible != false, !document.editing, request == current.request else {
            report("The part changed. Export the refreshed drawing.")
            return
        }

        feedback = nil
        let key = current.request, data = current.pdf.data
        let ticket = ShopDrawingExportTicket()
        let task = Task {
            defer { export = nil }
            do {
                try await STEPDestination.write(to: url, beforeReplacement: { try ticket.validate() }) { stagedFile in
                    try Task.checkCancellation()
                    try data.write(to: stagedFile)
                }
                if request == key { report("Exported \(url.path)") }
                else { report("Exported revision \(key.revision) to \(url.path)") }
            } catch {
                if error is CancellationError || error is ShopDrawingExportTicket.Interruption {
                    switch ticket.reason {
                    case .drawingChanged: report("The part changed. Export the refreshed drawing.")
                    case .canceled: report("PDF export canceled.")
                    case .closed, nil: break
                    }
                } else {
                    report(error.localizedDescription)
                }
            }
        }
        export = Export(request: key, window: window.map(ObjectIdentifier.init), ticket: ticket, task: task)
    }

    private func stopExport(_ reason: ShopDrawingExportTicket.Interruption) {
        guard let export, !export.isStopping else { return }
        export.ticket.stop(reason)
        export.task.cancel()
        self.export?.isStopping = true
    }
}

private struct ShopDrawingPDFView: NSViewRepresentable {
    let document: PDFDocument

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePage
        view.displaysPageBreaks = false
        return view
    }

    func updateNSView(_ view: PDFView, context: Context) {
        guard view.document !== document else { return }
        view.document = document
        view.autoScales = true
    }
}
