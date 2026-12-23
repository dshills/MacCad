import MacCadSketch
import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import SwiftUI
import UniformTypeIdentifiers

private extension ProcurementCSV.Scope {
    var label: String {
        switch self {
        case .all: "All"
        case .buy: "Buy"
        case .cut: "Cut"
        case .make: "Make"
        case .unassigned: "Unassigned"
        }
    }
}

struct ProcurementPanel: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    @State private var list: ProcurementList
    @State private var scope = ProcurementCSV.Scope.all
    @State private var selection: CADID?
    @State private var edit: ProcurementList.Row?
    @State private var message: String?
    @State private var problem: String?
    @State private var exporting: Task<Void, Never>?
    let back: () -> Void

    init(document: SceneDocument, back: @escaping () -> Void) {
        self.document = document
        self.back = back
        _list = State(initialValue: ProcurementList(part: document.part))
    }

    private var rows: [ProcurementList.Row] { list.rows.filter(scope.includes) }
    private var selected: ProcurementList.Row? { rows.first(where: { $0.id == selection }) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button("Parts", systemImage: "chevron.left", action: back)
                Text("Purchasing & Cut List").font(.headline)
                Spacer()
                Button("Edit…", systemImage: "pencil") { edit = selected }
                    .disabled(selected == nil || !document.canShowPartsList)
                if let exporting {
                    Button("Cancel export") { exporting.cancel() }
                } else {
                    Button("Export CSV…", systemImage: "square.and.arrow.up", action: chooseExport)
                        .disabled(!list.complete || rows.isEmpty || !document.canShowPartsList)
                }
            }.padding(12)
            Picker("Show", selection: $scope) {
                ForEach(ProcurementCSV.Scope.allCases, id: \.self) { scope in
                    Text(scope.label).tag(scope)
                }
            }.labelsHidden().pickerStyle(.segmented)
                .padding(.horizontal, 12).padding(.bottom, 10)
            Divider()
            table
            Divider()
            VStack(alignment: .leading, spacing: 6) {
                if let selected {
                    detail(selected)
                } else {
                    Text("Select a row to review sourcing, dimensions and drawing items.").foregroundStyle(.secondary)
                }
                HStack {
                    Text("Lines  \(rows.count)    ·    Units  \(rows.reduce(0) { $0 + $1.quantity })")
                    Spacer()
                    Text("All priced items").foregroundStyle(.secondary)
                    if list.rows.contains(where: { $0.subtotalUSD != nil }) {
                        Text(list.pricedSubtotalUSD, format: .currency(code:"USD")).bold().monospacedDigit()
                    } else {
                        Text("—").accessibilityLabel("No prices entered")
                    }
                }
                if list.unpricedPurchases > 0 || list.unassignedQuantity > 0 {
                    Text("Unpriced purchases  \(list.unpricedPurchases)    ·    Unassigned  \(list.unassignedQuantity)")
                        .foregroundStyle(style.count)
                }
                if scope == .cut { Text("Model-axis bounds in mm. Allow for kerf and trimming.").foregroundStyle(.secondary) }
                if let problem = problem ?? list.incompleteReasons.first { ErrorBanner(message: problem) }
                if let message { Text(message).foregroundStyle(style.valid) }
            }.font(.callout).padding(12)
        }
        .drawingWindowBackground(style)
        .onChange(of: scope) { _,_ in selection = nil; message = nil }
        .onReceive(document.$part.dropFirst()) { part in
            exporting?.cancel()
            list = ProcurementList(part: part)
            selection = nil; edit = nil; problem = nil; message = nil
        }
        .onDisappear { exporting?.cancel() }
        .sheet(item: $edit) { row in
            PurchaseEditor(row: row) { value in
                document.setProcurement(value, for: Set(row.memberIDs))
            }
        }
    }

    private var table: some View {
        Table(rows, selection: $selection) {
            TableColumn("Part") { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).lineLimit(1)
                    Text(row.part?.code ?? "Assign a source").font(.caption.monospaced()).foregroundStyle(.secondary)
                }.help(row.name)
            }.width(min: 128, ideal: 230)
            TableColumn("Source") { row in
                Text(row.part?.source.rawValue.capitalized ?? "—")
                    .foregroundStyle(row.part == nil ? style.secondary : style.linear)
            }.width(61)
            TableColumn("Qty") { row in Text(row.quantity.formatted()).monospacedDigit() }.width(43)
            TableColumn("Length") { row in
                if let n = row.lengthMM { Text("\(n.formatted()) mm").monospacedDigit() }
                else { Text("—").foregroundStyle(.secondary) }
            }.width(min: 74, ideal: 96)
            TableColumn("Section (mm)") { row in
                if let w = row.widthMM, let t = row.thicknessMM {
                    Text("\(w.formatted()) × \(t.formatted())").monospacedDigit()
                } else { Text("—").foregroundStyle(.secondary) }
            }.width(min: 82, ideal: 110)
            TableColumn("Subtotal") { row in
                if let amount = row.subtotalUSD { Text(amount, format:.currency(code:"USD")).monospacedDigit() }
                else { Text("—").foregroundStyle(.secondary) }
            }.width(min: 84, ideal: 97)
        }
        .scrollContentBackground(.hidden).background(style.ledger)
        .contextMenu(forSelectionType: CADID.self) { ids in
            Button("Edit sourcing…") { edit = rows.first { ids.contains($0.id) } }
                .disabled(ids.isEmpty || !document.canShowPartsList)
        } primaryAction: { ids in
            if document.canShowPartsList { edit = rows.first { ids.contains($0.id) } }
        }
    }

    private func detail(_ row: ProcurementList.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(row.name).fontWeight(.medium).lineLimit(1)
            if let l = row.lengthMM, let w = row.widthMM, let t = row.thicknessMM {
                Text("\(l.formatted()) × \(w.formatted()) × \(t.formatted()) mm · \((l * Double(row.quantity)).formatted()) mm total length")
            }
            let items = row.items.map(String.init).joined(separator:", ")
            Text(([row.part?.material, row.part?.finish, row.part?.manufacturer, row.part?.partNumber].compactMap { $0 }
                + ["Drawing items \(items)"]).joined(separator:" · ")).lineLimit(1).help(items)
            HStack {
                if let mass = row.massKg { Text("\(mass.formatted(.number.precision(.fractionLength(0...3)))) kg total") }
                if let url = row.part?.supplierURL.flatMap({ URL(string:$0) }) { Link("Supplier", destination: url) }
            }
        }
    }

    private func chooseExport() {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil else { return }
        let snapshot = list, filter = scope, current = document.part
        let name = document.url?.deletingPathExtension().lastPathComponent ?? "Model"
        MacCadSavePanel.beginSheet(for: window, name: name + " " + filter.label + ".csv",
                                   types: [.commaSeparatedText], title: "Export Purchasing & Cut List",
                                   prompt: "Export", allowsOther: false) { url in
            guard current.evaluationID == document.part.evaluationID,
                  current.package.manifest.revision == document.part.package.manifest.revision else {
                problem = "The model changed. Export the current list."; return
            }
            let replace = FileManager.default.fileExists(atPath: url.path)
            problem = nil; message = nil
            exporting = Task { @MainActor in
                defer { exporting = nil }
                do {
                    try await ProcurementCSV.write(snapshot, scope: filter, to: url, replacingExisting: replace)
                    message = "Exported \(url.lastPathComponent)"
                } catch is CancellationError { message = "Export cancelled." }
                catch { problem = error.localizedDescription }
            }
        }
    }
}

private struct PurchaseEditor: View {
    @Environment(\.dismiss) var dismiss
    @State private var draft: PartProcurement
    @State private var price: String
    @State private var problem: String?
    let row: ProcurementList.Row
    let save: (PartProcurement?) -> Bool

    init(row: ProcurementList.Row, save: @escaping (PartProcurement?) -> Bool) {
        self.row = row
        self.save = save
        var value = row.part ?? PartProcurement(code: "", source: .buy)
        if row.part == nil { value.description = row.name }
        _draft = State(initialValue: value)
        _price = State(initialValue: value.unitPrice.map { String($0) } ?? "")
    }

    var body: some View {
        VStack(alignment:.leading, spacing:12) {
            Text("Edit sourcing").font(.title2.bold())
            Text("\(row.name)    ·    Units  \(row.quantity)    ·    Bodies  \(row.memberIDs.count)")
                .lineLimit(2).foregroundStyle(.secondary)
            Form {
                Picker("Source", selection: $draft.source) {
                    ForEach(PartProcurement.Source.allCases, id:\.self) { Text($0.rawValue.capitalized).tag($0) }
                }.pickerStyle(.segmented)
                if draft.source == .cut {
                    Picker("Length along", selection: Binding(get: { draft.lengthAxis ?? .x }, set: { draft.lengthAxis = $0 })) {
                        ForEach(PartProcurement.Axis.allCases, id:\.self) { Text($0.rawValue.uppercased()).tag($0) }
                    }.pickerStyle(.segmented)
                }
                TextField("Code", text:$draft.code)
                field("Description", \.description)
                field("Material", \.material)
                field("Finish", \.finish)
                field("Manufacturer", \.manufacturer)
                field("Part number", \.partNumber)
                field("Supplier URL", \.supplierURL, prompt:"https://…")
                TextField("USD per unit", text:$price, prompt:Text("Optional"))
            }
            if let problem { ErrorBanner(message: problem) }
            HStack {
                if row.part != nil {
                    Button("Clear") { if save(nil) { dismiss() } }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply", action:apply).keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:465)
    }

    private func field(_ label: String, _ path: WritableKeyPath<PartProcurement,String?>, prompt: String = "Optional") -> some View {
        TextField(label, text: Binding(get: { draft[keyPath:path] ?? "" }, set: {
            draft[keyPath:path] = $0.isEmpty ? nil : $0
        }), prompt: Text(prompt))
    }

    private func apply() {
        var value = draft
        value.lengthAxis = value.source == .cut ? (draft.lengthAxis ?? .x) : nil
        value.unitPrice = Double(price)
        guard price.isEmpty || value.unitPrice != nil else { problem = "Use a USD amount such as 12.50."; return }
        do {
            try value.validate()
            if value == row.part || save(value) { dismiss() }
            else { problem = "No change applied. Check that the document is ready for edits." }
        } catch { problem = error.localizedDescription }
    }
}
