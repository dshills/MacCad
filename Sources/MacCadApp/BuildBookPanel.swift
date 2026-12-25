import AppKit
import Combine
import MacCadCore
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct BuildBookPanel: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    private struct Key: Equatable {
        let evaluation: UUID, revision: UInt64, url: URL?, templates: [CADID]
    }
    private struct Preview {
        let key: Key, book: BuildBook, bytes: Data, pdf: PDFDocument
    }
    @State private var templates: [CADID] = []
    @State private var preview: Preview?
    @State private var failure: String?
    @State private var targetSheet: Int?
    @State private var feedback: String?
    @State private var saving: Task<Void, Never>?
    @State private var ticket: ShopDrawingExportTicket?
    @State private var exportingWindow: ObjectIdentifier?
    @State private var lastExport: Key?

    private var request: Key {
        Key(evaluation: document.part.evaluationID, revision: document.part.package.manifest.revision,
            url: document.url, templates: templates)
    }
    private var current: Preview? { preview?.key == request ? preview : nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Build Book", systemImage: "book.closed.fill").font(.headline)
                Spacer()
                if saving != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel Export") { cancel(.canceled) }
                } else {
                    Group {
                        Button("Export PDF…", systemImage: "doc.richtext") { save(package: false) }
                        Button("Manufacturing ZIP…", systemImage: "shippingbox") { save(package: true) }
                            .help("Include the book, verified STEP, JSON and CSV files. Hidden parts are included.")
                    }.disabled(current == nil || !document.canShowPartsList || document.saving || document.isExporting)
                }
            }.padding(14)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Revision \(request.revision)").font(.title3.bold()).monospacedDigit()
                        if let lastExport, lastExport != request {
                            Label("The last export is out of date.", systemImage: "clock.badge.exclamationmark")
                                .foregroundStyle(.orange)
                        }
                        templateMenu
                        if let current { navigation(current) }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
                }.frame(width: 220).background(style.ledger)
                Divider()
                Group {
                    if let current { ShopDrawingPreview(document: current.pdf, targetSheet: $targetSheet) }
                    else if let failure {
                        ContentUnavailableView("Book unavailable", systemImage: "doc.text.magnifyingglass", description: Text(failure))
                    } else { ProgressView("Illustrating assembly steps…") }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if let feedback { Divider(); Text(feedback).font(.caption).padding(10) }
        }
        .drawingWindowBackground(style)
        .task(id: request) { await generate(request) }
        .onReceive(document.$part) { part in
            if part.evaluationID != preview?.key.evaluation || part.package.manifest.revision != preview?.key.revision {
                cancel(.drawingChanged)
            }
        }
        .onReceive(document.$url) { url in if url != preview?.key.url { cancel(.drawingChanged) } }
        .onChange(of: request) { feedback = nil; targetSheet = nil }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { n in
            if let w = n.object as? NSWindow, ObjectIdentifier(w) == exportingWindow { cancel(.closed) }
        }
        .onDisappear { cancel(.closed) }
    }

    private var templateMenu: some View {
        VStack(alignment: .leading, spacing: 7) {
            Menu("1:1 templates (\(templates.count))") {
                Button("Clear templates") { templates.removeAll() }.disabled(templates.isEmpty)
                Divider()
                ForEach(document.inventory.rows) { row in
                    if let id = row.memberIDs.first {
                        let included = templates.contains(id)
                        Button {
                            if included { templates.removeAll { $0 == id } } else { templates.append(id) }
                        } label: {
                            Label("\(row.item) · \(row.name)", systemImage: included ? "checkmark.circle.fill" : "circle")
                        }.disabled(!included && templates.count >= 12)
                    }
                }
            }.disabled(saving != nil)
            Text("Choose up to 12 items. Check the printed 50 mm bar.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func navigation(_ p: Preview) -> some View {
        let guide = p.book.guide
        let prepPage = p.book.preparationPage
        let startPage = p.book.firstAssemblyPage
        return VStack(alignment: .leading, spacing: 10) {
            Button("Cover · \(guide.quantity) bodies") { targetSheet = 1 }
            Button("Shopping & cut list") { targetSheet = 2 }
            Button("Tools & review") { targetSheet = prepPage }
            Divider()
            Text(guide.sequence).font(.caption.bold()).foregroundStyle(.secondary)
            ForEach(guide.steps, id: \.number) { step in
                Button("\(step.number)   \(step.label)") { targetSheet = startPage + step.number - 1 }
                    .lineLimit(2).multilineTextAlignment(.leading)
            }
            Divider()
            Button("Final checks") { targetSheet = startPage + guide.steps.count }
            if !templates.isEmpty { Button("Templates") { targetSheet = p.pdf.pageCount - templates.count + 1 } }
            ForEach(Array(guide.review.enumerated()), id: \.offset) { _, note in
                Text(note).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }.buttonStyle(.link)
    }

    private func generate(_ key: Key) async {
        guard key == request, preview?.key != key else { return }
        preview = nil; failure = nil
        do {
            try await Task.sleep(for: .milliseconds(145))
            guard key == request else { return }
            let list = document.inventory
            let selected = key.templates.compactMap { id in list.rows.first { $0.memberIDs.first == id }?.item }
            guard selected.count == key.templates.count else {
                throw ShopDrawingError.message("The model changed. Clear templates and select the current parts.")
            }
            let title = key.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
            let book = try BuildBook(part: document.part, title: title, templateItems: selected)
            let bytes = try await book.pdf(geometry: document.geometry, ticket: ShopDrawingExportTicket())
            try Task.checkCancellation()
            guard request == key else { return }
            guard let pdf = PDFDocument(data: bytes), pdf.pageCount > 0 else {
                throw ShopDrawingError.message("MacCad couldn’t open the illustrated book.")
            }
            preview = Preview(key: key, book: book, bytes: bytes, pdf: pdf)
        } catch is CancellationError { return }
        catch { if key == request { failure = error.localizedDescription } }
    }

    private func cancel(_ reason: ShopDrawingExportTicket.Interruption) {
        ticket?.stop(reason); saving?.cancel()
    }

    private func save(package: Bool) {
        guard let p = current, saving == nil else { return }
        let w = NSApp.keyWindow
        let suffix = package ? " Manufacturing.zip" : " Build Book.pdf"
        guard let url = MacCadSavePanel.choose(name: p.book.guide.title + suffix, types: [package ? .zip : .pdf]),
              w?.isVisible != false, p.key == request, document.canShowPartsList, !document.saving, !document.isExporting else { return }
        let t = ShopDrawingExportTicket()
        ticket = t; feedback = nil; exportingWindow = w.map(ObjectIdentifier.init)
        saving = Task {
            defer { ticket = nil; saving = nil; exportingWindow = nil }
            do {
                try await p.book.write(p.bytes, to: url, overwrite: true, geometry: document.geometry, ticket: t)
                lastExport = p.key
                feedback = "Exported revision \(p.key.revision) to \(url.path)"
            } catch {
                feedback = t.reason == .drawingChanged ? "The model changed. Export the refreshed book." :
                    (t.reason == nil ? error.localizedDescription : "Export canceled.")
            }
        }
    }
}
