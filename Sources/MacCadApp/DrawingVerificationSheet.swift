import MacCadCore
import MacCadPersistence
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct DrawingVerificationSheet: View {
    private typealias V = DrawingVerification
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    var initialURL: URL? = nil
    var initialBody: CADID? = nil

    @State private var choices = [SceneDocument.ExportScope.Body]()
    @State private var selected: CADID?
    @State private var targets = [V.Measurement]()
    @State private var source: V.Source?
    @State private var checks = [V.Check]()
    @State private var bindings = [Int: V.Binding]()
    @State private var focused = 1
    @State private var tolerance = ""
    @State private var scan = false
    @State private var reading: Task<Void, Never>?
    @State private var saving: ShopDrawingExportTicket?
    @State private var error: String?
    @State private var saved: String?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                Label("Verify Drawing", systemImage: "doc.text.magnifyingglass").font(.title2.bold())
                Spacer()
                if reading != nil { ProgressView().controlSize(.small) }
                Toggle("Scan with OCR", isOn: $scan)
                    .help("Read an image-only PDF on this Mac. Each scanned measurement needs confirmation.")
                    .onChange(of: scan) { _, _ in if let source { load(source.url) } }
                Button("Open PDF…", systemImage: "folder") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.pdf]
                    if panel.runModal() == .OK, let url = panel.url { load(url) }
                }
            }.padding(18).disabled(saving != nil || reading != nil)
            Divider()
            HStack(spacing: 0) {
                if let source {
                    VerificationPreview(source: source, checks: checks, focused: focused)
                        .id(source.digest + String(scan))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView("Dimensioned PDF", systemImage: "doc.viewfinder",
                        description: Text("Open a drawing to compare its callouts with a body.\nUse OCR for scans. Unmarked lengths are read in mm."))
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(.quaternary.opacity(0.4))
                }
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    Picker("Body", selection: $selected) {
                        ForEach(choices) { Text($0.label).tag(Optional($0.id)) }
                    }.onChange(of: selected) { _, _ in measure() }
                    HStack {
                        ForEach([V.Outcome.pass, .mismatch, .unchecked], id: \.rawValue) { outcome in
                            Label("\(checks.filter { $0.status == outcome }.count) \(outcome.rawValue)",
                                  systemImage: outcome.icon).foregroundStyle(outcome.color)
                        }
                    }.font(.caption.bold()).monospacedDigit()
                    Divider()
                    if let source, !source.blankPages.isEmpty {
                        Text("No dimensions read on pages " + source.blankPages.map(String.init).joined(separator: ", "))
                            .font(.callout).foregroundStyle(.orange)
                    }
                    ScrollView {
                        LazyVStack(spacing: 4) {
                            ForEach(checks) { check in
                                Button { focus(check.id) } label: {
                                    HStack {
                                        Image(systemName: check.status.icon).foregroundStyle(check.status.color)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(check.row.text).fontWeight(.semibold)
                                            Text("p\(check.row.page) · " + (check.target?.label ?? check.reason))
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        if let worst = check.worst {
                                            Text(worst.formatted(.number.precision(.fractionLength(0...5))) + " mm")
                                                .monospacedDigit().font(.callout)
                                                .help(V.mm(worst) + " mm")
                                        }
                                    }.padding(9).background(Color.accentColor.opacity(check.id == focused ? 0.14 : 0),
                                                            in: RoundedRectangle(cornerRadius: 8)).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityValue(check.status.rawValue)
                            }
                        }
                    }
                    if let check = checks.first(where: { $0.id == focused }) {
                        Divider()
                        assignment(check)
                    }
                    Text("Recognized callouts only. Check the source for omissions, units and general tolerances.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(16).frame(width: 367).disabled(saving != nil)
            }
            Divider()
            HStack {
                if let error { Text(error).foregroundStyle(.red) }
                else { Text(saved ?? source?.url.lastPathComponent ?? "Read-only model comparison").foregroundStyle(.secondary) }
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction).disabled(saving != nil)
                Button("Export Report…", systemImage: "square.and.arrow.up") { export() }
                    .buttonStyle(.borderedProminent).disabled(checks.isEmpty || saving != nil || selected == nil)
            }.padding(16)
        }
        .frame(minWidth: 880, minHeight: 575)
        .onAppear { refresh(); if let initialURL { load(initialURL) } }
        .onChange(of: document.part.evaluationID) { _, _ in saving?.stop(.drawingChanged); refresh() }
        .onDisappear { reading?.cancel(); saving?.stop(.closed) }
    }

    @ViewBuilder private func assignment(_ check: V.Check) -> some View {
        let row = check.row
        HStack {
            Text(row.ocr ? "Confirm OCR reading" : "Model measurement").font(.headline)
            Spacer()
            if check.manual {
                Button("Reset") { bindings[row.id] = nil; compare(); focus(row.id) }.buttonStyle(.link)
            }
        }
        Picker("Measurement", selection: Binding(get: { check.target?.id ?? "none" }, set: { id in
            bindings[row.id] = .init(row: row.id, measurement: id, toleranceMM: bindings[row.id]?.toleranceMM)
            compare()
        })) {
            Text("Unassigned").tag("none")
            ForEach(targets.filter { $0.compatible(row) }) { Text($0.label).tag($0.id) }
        }.labelsHidden()
        if row.low == nil {
            HStack {
                TextField("± mm", text: $tolerance)
                Button("Set tolerance") {
                    guard let value = Double(tolerance), (0...1000).contains(value) else {
                        error = "Enter a tolerance from 0 to 1,000 mm."; return
                    }
                    bindings[row.id] = .init(row: row.id, measurement: check.target?.id ?? "none", toleranceMM: value)
                    compare()
                }
            }
        }
        if let low = check.low, let high = check.high {
            Text("\(V.mm(low)) – \(V.mm(high)) mm  ·  \(check.reason)").font(.callout).foregroundStyle(check.status.color)
        }
    }

    private func focus(_ id: Int) {
        focused = id
        tolerance = bindings[id]?.toleranceMM.map(V.mm) ?? ""
    }

    private func refresh() {
        choices = document.exportScope().visibleBodies
        let preferred = selected ?? initialBody ?? document.selectedBody
        selected = choices.first { $0.id == preferred }?.id ?? choices.first?.id
        measure()
    }

    private func measure() {
        targets = []
        if let selected, let version = document.part.active[selected], let body = document.part.assembledBody(version) {
            targets = V.measurements(body)
        }
        bindings = [:]
        focus(focused)
        compare()
    }

    private func compare() {
        guard let source else { return }
        error = nil
        saved = nil
        do {
            checks = try V.compare(source, to: targets, bindings: Array(bindings.values))
            if let selected {
                document.lastDrawingCheck = .init(document.part, body: selected, source: source, checks: checks)
            }
        }
        catch { checks = []; self.error = error.localizedDescription }
    }

    private func load(_ url: URL) {
        reading?.cancel()
        source = nil
        saved = nil
        error = nil
        checks = []
        bindings = [:]
        focus(1)
        reading = Task {
            do {
                let loaded = try await V.read(url, scan: scan)
                guard !Task.isCancelled else { return }
                source = loaded
                compare()
                focus(checks.first { $0.status != .pass }?.id ?? 1)
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            reading = nil
        }
    }

    private func export() {
        guard let source, let name = choices.first(where: { $0.id == selected })?.label,
              let url = MacCadSavePanel.choose(name: "Drawing Verification.pdf", types: [.pdf]) else { return }
        let ticket = ShopDrawingExportTicket()
        saving = ticket
        error = nil
        let revision = document.part.package.manifest.revision
        let snapshot = checks
        Task {
            defer { saving = nil }
            do {
                try source.validateDestination(url)
                try await STEPDestination.write(to: url, replacingExisting: true, beforeReplacement: { try ticket.validate() }) { file in
                    let data = try V.report(source, body: name, revision: revision, checks: snapshot)
                    try data.write(to: file)
                }
                saved = "Saved " + url.lastPathComponent
            } catch { self.error = error.localizedDescription }
        }
    }
}

private extension DrawingVerification.Outcome {
    var color: Color {
        switch self { case .pass: .green; case .mismatch: .red; case .unchecked: .orange }
    }
    var icon: String {
        switch self { case .pass: "checkmark.circle.fill"; case .mismatch: "xmark.circle.fill"; case .unchecked: "questionmark.circle" }
    }
}

private struct VerificationPreview: NSViewRepresentable {
    let source: DrawingVerification.Source
    let checks: [DrawingVerification.Check]
    let focused: Int

    final class Coordinator {
        var marks = [PDFAnnotation]()
        var states = [String]()
        var id = 0
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.displayMode = .singlePageContinuous
        view.autoScales = true
        view.document = PDFDocument(data: source.data)
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        let state = context.coordinator
        let states = checks.map { $0.status.rawValue }
        guard let document = view.document, states != state.states || focused != state.id else { return }
        state.states = states
        state.id = focused
        for mark in state.marks { mark.page?.removeAnnotation(mark) }
        state.marks = []
        for check in checks {
            let row = check.row
            guard let page = document.page(at: row.page - 1), !row.bounds.isEmpty else { continue }
            let rect = row.bounds.insetBy(dx: -4, dy: -3)
            let mark = PDFAnnotation(bounds: rect, forType: .square, withProperties: nil)
            let color = NSColor(check.status.color)
            mark.color = row.id == focused ? color : .clear
            mark.interiorColor = color.withAlphaComponent(row.id == focused ? 0.27 : 0.12)
            page.addAnnotation(mark)
            state.marks.append(mark)
            if row.id == focused { view.go(to: rect, on: page) }
        }
    }
}
