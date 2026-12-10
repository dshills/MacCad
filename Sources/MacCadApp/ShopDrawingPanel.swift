import AppKit
import MacCadCore
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

extension SceneDocument {
    var canShowShopDrawing: Bool {
        !editing && (!part.active.isEmpty || !part.package.manifest.shopDrawings.isEmpty)
    }
}

struct ShopDrawingPanel: View {
    private struct Request: Equatable {
        let documentID: CADID
        let revision: UInt64
        let bodyID: CADID
        let meshID: UUID?
        let sectionFraction: Double
    }

    private struct Preview {
        let request: Request
        let sheet: ShopDrawingSheet
        let pdf: ShopDrawingPDF
        let document: PDFDocument
    }

    @ObservedObject var document: SceneDocument
    @State private var selectedBody: CADID?
    @State private var sectionFraction = 0.5
    @State private var preview: Preview?
    @State private var failure: (Request, String)?
    @State private var status: String?

    init(document: SceneDocument) {
        self.document = document
        let manifest = document.part.package.manifest
        let preferred = document.selectedBody.flatMap { document.part.active[$0] == nil ? nil : $0 }
        let body = preferred ?? manifest.shopDrawings.first?.bodyID
            ?? manifest.bodies.first { document.part.active[$0.id] != nil }?.id
        _selectedBody = State(initialValue: body)
        _sectionFraction = State(initialValue: manifest.shopDrawings.first { $0.bodyID == body }?.sectionFraction ?? 0.5)
    }

    private var bodyOptions: [CADID] {
        let manifest = document.part.package.manifest
        var ids = manifest.bodies.filter { document.part.active[$0.id] != nil }.map(\.id)
        for layout in manifest.shopDrawings where !ids.contains(layout.bodyID) { ids.append(layout.bodyID) }
        if let selectedBody, !ids.contains(selectedBody) { ids.append(selectedBody) }
        return ids
    }

    private var request: Request? {
        guard let selectedBody else { return nil }
        let manifest = document.part.package.manifest
        let meshID = document.part.active[selectedBody].flatMap { document.part.versions[$0]?.scene.mesh.id }
        return Request(documentID: manifest.documentId, revision: manifest.revision, bodyID: selectedBody, meshID: meshID,
                       sectionFraction: sectionFraction)
    }

    private var current: Preview? { preview.flatMap { $0.request == request ? $0 : nil } }
    private var currentFailure: String? { failure.flatMap { $0.0 == request ? $0.1 : nil } }
    private var savedLayout: ShopDrawingSettings? {
        document.part.package.manifest.shopDrawings.first { $0.bodyID == selectedBody }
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
            if let status {
                Divider()
                Text(status).font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(9)
            }
        }
        .frame(minWidth: 700, minHeight: 510)
        .onChange(of: selectedBody) { _, _ in
            sectionFraction = savedLayout?.sectionFraction ?? 0.5
            status = nil
        }
        .onChange(of: savedLayout?.sectionFraction) { _, value in
            if let value { sectionFraction = value }
        }
        .task(id: request) { await generate(request) }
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
                }.frame(maxWidth: 260)
                Spacer()
                Button("Save Layout", action: saveLayout)
                    .disabled(document.editing || current == nil || savedLayout?.sectionFraction == sectionFraction)
                Button("Export PDF…", action: exportPDF)
                    .buttonStyle(.borderedProminent)
                    .disabled(document.editing || current?.pdf.issues.isEmpty != true)
            }
            HStack(spacing: 10) {
                Text("Section height")
                Slider(value: $sectionFraction, in: ShopDrawingSettings.sectionRange, step: 0.01) {
                    Text("Section height")
                }.labelsHidden().frame(maxWidth: 235)
                Text(sectionFraction.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().frame(width: 42, alignment: .trailing)
                if let current {
                    Text("Z \(current.sheet.length(current.sheet.sectionHeight))").monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 5)
                if document.editing { Text("Showing committed geometry").foregroundStyle(.secondary) }
            }
            .font(.callout)
            .disabled(selectedBody.flatMap { document.part.active[$0] } == nil)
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
            try await Task.sleep(for: .milliseconds(140))
            let name = part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body"
            let sheet = try await ShopDrawingSheet.prepare(for: body, named: name, sectionFraction: key.sectionFraction,
                                                          in: part, geometry: document.geometry)
            try Task.checkCancellation()
            let pdf = try ShopDrawingPDF.render(sheet)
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
        guard let current else { return }
        do {
            let layout = try ShopDrawingSettings(bodyID: current.request.bodyID, sectionFraction: sectionFraction)
            if document.saveShopDrawing(layout) { status = "Layout saved in the part. Save the part to keep it on disk." }
            else { status = document.error ?? "The layout couldn’t be saved." }
        } catch { status = error.localizedDescription }
    }

    private func exportPDF() {
        guard !document.editing, let current, current.pdf.issues.isEmpty else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = current.sheet.bodyName.replacingOccurrences(of: "/", with: "-") + " Drawing.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !document.editing, request == current.request else {
            status = "The part changed. Export the refreshed drawing."
            return
        }
        do {
            try current.pdf.data.write(to: url, options: .atomic)
            status = "Exported \(url.lastPathComponent)"
        } catch { status = error.localizedDescription }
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
