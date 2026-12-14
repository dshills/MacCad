import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

struct AssemblyDrawingPanel: View {
    typealias Layout = AssemblyDrawingSettings
    @ObservedObject var document: SceneDocument
    @State private var layout: Layout
    @State private var cached: (Source, AssemblyDrawing)?
    @State private var preview: (Request, PDFDocument, Data)?
    @State private var failure: (Request, String)?
    @State private var feedback: String?
    @State private var ticket: ShopDrawingExportTicket?
    @State private var exportingWindow: ObjectIdentifier?
    @State private var dimension = Layout.Dimension.width

    private struct Source: Equatable {
        let evaluation: UUID
        let revision: UInt64
        let visible: [CADID]
        let axis: ShopDrawingSettings.SectionAxis
        let fraction: Double
    }

    private struct Request: Equatable {
        let source: Source
        let layout: Layout
        let title: String
    }

    init(document: SceneDocument) {
        self.document = document
        _layout = State(initialValue: document.part.package.manifest.assemblyDrawing ?? Layout())
    }

    private var saved: Layout? { document.part.package.manifest.assemblyDrawing }
    private func request(for part: PartEvaluation) -> Request {
        let source = Source(evaluation: part.evaluationID, revision: part.package.manifest.revision,
                            visible: part.visibleBodies.map(\.id), axis: layout.axis, fraction: layout.fraction)
        let title = document.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
        return Request(source: source, layout: layout, title: title)
    }
    private var request: Request { request(for: document.part) }
    private var ready: Bool { preview?.0 == request && document.canShowAssemblyDrawing && ticket == nil }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Label("Assembly Drawing", systemImage: "square.stack.3d.up").font(.headline)
                Text("A3  ·  \(document.part.package.manifest.displayLengthUnit.rawValue)").foregroundStyle(.secondary)
                Spacer()
                Button("Revert") { layout = saved ?? Layout() }.disabled(layout == (saved ?? Layout()))
                Button("Save Layout") {
                    feedback = document.saveAssemblyDrawing(layout) ? "Layout applied. Save the model to keep it on disk." : document.error
                }.disabled(!ready || layout == saved || document.saving)
                Button("Export PDF…", action: exportPDF).buttonStyle(.borderedProminent).disabled(!ready)
            }.padding(13)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        sectionControls
                        Divider()
                        dimensionControls
                        Divider()
                        titleControls
                    }.padding(16)
                }.frame(width: 306).disabled(ticket != nil)
                Divider()
                ZStack {
                    if let preview {
                        ShopDrawingPreview(document: preview.1)
                            .opacity(preview.0 == request ? 1 : 0.16)
                            .allowsHitTesting(preview.0 == request)
                    }
                    if let failure, failure.0 == request {
                        ContentUnavailableView("Drawing unavailable", systemImage: "doc.text.magnifyingglass", description: Text(failure.1))
                            .background(.regularMaterial)
                    } else if preview?.0 != request {
                        ProgressView("Building sheets…")
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                Text(feedback ?? (document.canShowAssemblyDrawing ? "Visible components in their assembled positions   ·   Dimensions follow model edits." : "Finish editing the model to save or export."))
                    .lineLimit(2)
                Spacer()
                if ticket != nil { ProgressView().controlSize(.small) }
                if preview?.0 == request { Text("\(preview?.1.pageCount ?? 0) sheets").monospacedDigit() }
            }.font(.callout).foregroundStyle(.secondary).padding(10)
        }
        .task(id: request) { await generate(request) }
        .onChange(of: saved) { old, new in
            if layout == (old ?? Layout()) { layout = new ?? Layout() }
        }
        .onChange(of: layout) { _, _ in feedback = nil; ticket?.stop(.drawingChanged) }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if let window = notification.object as? NSWindow, ObjectIdentifier(window) == exportingWindow { ticket?.stop(.closed) }
        }
        .onChange(of: document.url) { _, _ in ticket?.stop(.drawingChanged) }
        .onReceive(document.$part) { part in
            if let ticket, preview?.0 != request(for: part) { ticket.stop(.drawingChanged) }
        }
        .onDisappear { ticket?.stop(.closed) }
    }

    private var sectionControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Section A–A", systemImage: "square.split.diagonal.2x2").font(.headline)
            Picker("Cut plane", selection: $layout.axis) {
                ForEach(ShopDrawingSettings.SectionAxis.allCases, id: \.self) { axis in Text(axis.planeLabel).tag(axis) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Slider(value: $layout.fraction, in: 0...1) { Text("Position") }.labelsHidden()
                TextField("Cut", value: $layout.fraction, format: .percent.precision(.fractionLength(0...4)))
                    .monospacedDigit().frame(width: 77).multilineTextAlignment(.trailing)
                Button("Center") { layout.fraction = 0.5 }
            }
            if let cached, cached.0 == request.source {
                let unit = cached.1.unit
                let position = (cached.1.cutPosition / unit.multiplier).formatted(.number.precision(.fractionLength(0...5)))
                Text("\(layout.axis.rawValue.uppercased()) = \(position) \(unit.rawValue)   ·   \(cached.1.items.filter { $0.cut != nil }.count) cut")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Picker("Detail B", selection: $layout.detailBodyID) {
                Text("None").tag(CADID?.none)
                if let id = layout.detailBodyID, !document.part.visibleBodies.contains(where: { $0.id == id }) {
                    Text("Unavailable component").tag(Optional(id))
                }
                ForEach(document.part.visibleBodies, id: \.id) { body in
                    Text(document.bodyDisplayNames.label(for: body.id)).tag(Optional(body.id))
                }
            }
            Text("Enlarge a smaller component cut by A–A. The highlighted envelope follows that part.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var dimensionControls: some View {
        let offset = Binding<Double>(get: { layout.offsets[dimension.rawValue] ?? 0 },
                                    set: { layout.offsets[dimension.rawValue] = $0 == 0 ? nil : $0 })
        return VStack(alignment: .leading, spacing: 9) {
            Label("Dimension placement", systemImage: "ruler").font(.headline)
            Picker("Dimension", selection: $dimension) {
                Text("Front · width").tag(Layout.Dimension.width)
                Text("Front · height").tag(Layout.Dimension.height)
                Text("Right · depth").tag(Layout.Dimension.depth)
                Group {
                    Text("Section · horizontal position").tag(Layout.Dimension.positionX)
                    Text("Section · vertical position").tag(Layout.Dimension.positionY)
                    Text("Detail · width").tag(Layout.Dimension.detailWidth)
                    Text("Detail · height").tag(Layout.Dimension.detailHeight)
                }.disabled(layout.detailBodyID == nil)
            }.labelsHidden()
            .onChange(of: layout.detailBodyID) { _, id in
                if id == nil { dimension = .width }
            }
            HStack {
                Slider(value: offset, in: -6...6, step: 0.5)
                Text("\(offset.wrappedValue, specifier: "%.1f") mm").monospacedDigit().frame(width: 64)
                Button("Auto") { offset.wrappedValue = 0 }
            }
            Text("Paper offset from the automatic position.").font(.callout).foregroundStyle(.secondary)
        }
    }

    private var titleControls: some View {
        VStack(alignment: .leading, spacing: 9) {
            Label("Title block", systemImage: "rectangle.bottomthird.inset.filled").font(.headline)
            TextField("Model title", text: $layout.title).help("Drawing title. Leave blank to use the model name.")
            TextField("Organization", text: $layout.organization).help("Organization")
            TextField("Drawing number", text: $layout.number).help("Drawing number")
            HStack {
                TextField("Drawn by", text: $layout.drawnBy).help("Drawn by")
                TextField("Checked by", text: $layout.checkedBy).help("Checked by")
            }
            Divider()
            HStack {
                Label("Revision history", systemImage: "clock.arrow.circlepath").font(.headline)
                Spacer()
                Button("Add revision", systemImage: "plus") {
                    var row = Layout.Revision()
                    row.date = Date.now.formatted(.iso8601.year().month().day())
                    row.author = layout.drawnBy
                    layout.revisions.append(row)
                }.labelStyle(.iconOnly).disabled(layout.revisions.count >= 100)
            }
            ForEach(Array(layout.revisions.indices.reversed()), id: \.self) { index in
                VStack(spacing: 5) {
                    HStack {
                        TextField("Rev", text: $layout.revisions[index].code).frame(width: 55)
                        TextField("Date", text: $layout.revisions[index].date)
                        Button("Remove", systemImage: "minus.circle") { layout.revisions.remove(at: index) }.labelStyle(.iconOnly)
                    }
                    TextField("Author", text: $layout.revisions[index].author)
                    TextField("Change description", text: $layout.revisions[index].change, axis: .vertical)
                        .lineLimit(1...4)
                }
            }
        }
    }

    private func generate(_ key: Request) async {
        guard key != preview?.0 else { return }
        do {
            try await Task.sleep(for: .milliseconds(180))
            guard key == request else { return }
            let drawing: AssemblyDrawing
            if let cached, cached.0 == key.source {
                drawing = cached.1
            } else {
                drawing = try await AssemblyDrawing.prepare(for: document.part, geometry: document.geometry,
                                                             settings: key.layout, reusing: cached?.1)
                try Task.checkCancellation()
                guard key == request else { return }
                cached = (key.source, drawing)
            }
            let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(key.layout, title: key.title) }
            try Task.checkCancellation()
            guard key == request, let page = PDFDocument(data: pdf.data), page.pageCount > 0 else {
                throw ShopDrawingError.message("Unable to open the drawing sheets.")
            }
            failure = nil
            preview = (key, page, pdf.data)
        } catch is CancellationError {
            return
        } catch {
            if key == request { failure = (key, error.localizedDescription) }
        }
    }

    private func exportPDF() {
        guard ready, let snapshot = preview else { return }
        let window = NSApp.keyWindow
        let save = NSSavePanel()
        save.allowedContentTypes = [.pdf]
        save.nameFieldStringValue = snapshot.0.title.replacingOccurrences(of: "/", with: "-") + " Assembly.pdf"
        guard save.runModal() == .OK, let url = save.url else { return }
        guard window?.isVisible != false, ready, snapshot.0 == request else {
            feedback = "The drawing changed. Export the refreshed sheets."
            return
        }
        let guardTicket = ShopDrawingExportTicket()
        ticket = guardTicket
        exportingWindow = window.map(ObjectIdentifier.init)
        let data = snapshot.2
        Task {
            defer { ticket = nil; exportingWindow = nil }
            do {
                try await STEPDestination.write(to: url, beforeReplacement: { try guardTicket.validate() }) { staged in
                    try data.write(to: staged)
                }
                feedback = "Exported \(url.lastPathComponent)"
            } catch is ShopDrawingExportTicket.Interruption {
                feedback = "Export stopped because the drawing changed."
            } catch { feedback = error.localizedDescription }
        }
    }
}
