import AppKit
import MacCadCore
import MacCadPersistence
import SwiftUI
import UniformTypeIdentifiers

extension SceneDocument {
    var canShowPartsList: Bool { !editing && (!part.active.isEmpty || !part.package.manifest.features.isEmpty) }
}

struct PartsListPanel: View {
    @ObservedObject var document: SceneDocument
    private let focusDocument: () -> Void
    @CurrentWorkspaceStyle private var style
    @State private var list: PartsList
    @State private var exporting: Task<Void, Never>?
    @State private var status: String?
    @State private var exportError: String?

    init(document: SceneDocument, focusDocument: @escaping () -> Void = {}) {
        self.document = document; self.focusDocument = focusDocument
        _list = State(initialValue: PartsList.build(from: document.part))
    }

    @State private var purchasing = false

    var body: some View {
        if purchasing {
            ProcurementPanel(document: document) { purchasing = false }
        } else {
            inventory
        }
    }

    private var inventory: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Parts List").font(.headline)
                Spacer()
                if exporting != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Exporting parts list")
                    Button("Cancel Export") { exporting?.cancel() }
                } else {
                    Button("Purchasing…", systemImage: "cart") { purchasing = true }
                        .disabled(!document.canShowPartsList)
                    Button("Edit Densities…", systemImage: "scalemass", action: editDensities)
                        .disabled(!document.canShowPartsList || document.commandSearch || list.rows.isEmpty)
                        .help("Open Measure → Mass Properties → Saved for the first body missing a density, including hidden bodies.")
                    Button("Export CSV…", systemImage: "square.and.arrow.up", action: chooseExport)
                        .disabled(!list.isComplete || list.rows.isEmpty)
                }
            }.padding(14)
            Divider()
            if list.rows.isEmpty {
                ContentUnavailableView("No Current Solids", systemImage: "cube.transparent")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Table(list.rows) {
                    TableColumn("Item") { row in count(row.item) }.width(min: 35, ideal: 45)
                    TableColumn("Part") { row in
                        if let number = row.assemblyItem {
                            let path = row.assemblyPath.joined(separator: " › ")
                            HStack {
                                Text(number).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                Text(row.name).lineLimit(1)
                            }.help(path.isEmpty ? row.name : path + " › " + row.name)
                        } else { Text(row.name).lineLimit(1) }
                    }.width(min: 145, ideal: 240)
                    TableColumn("Quantity") { row in count(row.quantity) }.width(min: 65, ideal: 78)
                    TableColumn("Hidden") { row in count(row.hiddenQuantity) }.width(min: 60, ideal: 64)
                    TableColumn("Unit Volume") { row in
                        Text(document.unit.formatVolume(row.unitVolumeMM3)).monospacedDigit().lineLimit(1)
                    }.width(min: 90, ideal: 126)
                    TableColumn("Solids per Unit") { row in count(row.solidCount) }.width(min: 86, ideal: 105)
                    if list.hasDensities {
                        TableColumn("Unit Mass") { row in unitMass(row) }.width(min: 91, ideal: 116)
                        TableColumn("Mass Subtotal") { row in subtotal(row) }.width(min: 100, ideal: 124)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(style.ledger)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 13) {
                    Text("\(list.rows.count) items · \(list.totalQuantity) occurrences")
                    if list.hiddenQuantity > 0 { Text("\(list.hiddenQuantity) hidden") }
                    Spacer(minLength: 4)
                    Text(document.unit.formatVolume(list.totalVolumeMM3)).monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary)
                if !list.rows.isEmpty { massSummary }
                if !list.isComplete {
                    DisclosureGroup("Model needs repair before CSV export") {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(list.incompleteReasons.enumerated()), id: \.offset) { _, reason in
                                    Text(reason).fixedSize(horizontal: false, vertical: true)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.frame(maxHeight: 96)
                    }.foregroundStyle(.orange)
                }
                if let exportError { ErrorBanner(message: exportError) }
                if let status { Text(status).font(.caption).foregroundStyle(.secondary) }
            }.padding(14)
        }
        .drawingWindowBackground(style)
        .onReceive(document.$part) { part in
            guard !matches(part, list) else { return }
            exporting?.cancel(); status = nil; exportError = nil
            list = PartsList.build(from: part)
        }
        .onDisappear { exporting?.cancel() }
    }

    private func count(_ value: Int) -> some View { Text(value.formatted()).monospacedDigit() }

    private func mass(_ kilograms: Double) -> some View {
        let style = FloatingPointFormatStyle<Double>.number.precision(.significantDigits(1...6))
        let scientific = kilograms < 0.00001 || kilograms >= 10_000_000
        let value = kilograms.formatted(scientific ? style.notation(.scientific) : style)
        return Text("\(value) kg").monospacedDigit().lineLimit(1).minimumScaleFactor(0.85)
    }

    @ViewBuilder private func unitMass(_ row: PartsList.Row) -> some View {
        if row.hasMixedDensities {
            Text("Mixed").foregroundStyle(style.count)
                .help("Copies of this design have different saved densities. The subtotal uses each copy’s own density.")
        } else if let value = row.unitMassKg, let density = row.densityKgM3 {
            mass(value).help("Saved density · \(ModelCommand.numberText(density)) kg/m³")
        } else {
            Text("—").foregroundStyle(.secondary).accessibilityLabel("Unit mass unavailable")
        }
    }

    @ViewBuilder private func subtotal(_ row: PartsList.Row) -> some View {
        if let value = row.totalMassKg {
            mass(value).help("Mass of all copies of this design, including hidden bodies.")
        } else if row.missingDensityCount > 0 {
            Text("\(row.missingDensityCount) missing").foregroundStyle(style.count)
                .help("Assign a density to every copy to calculate this subtotal.")
        } else {
            Text("Unavailable").foregroundStyle(style.invalid).help("Check the saved densities for this design.")
        }
    }

    @ViewBuilder private var massSummary: some View {
        if !list.hasDensities {
            Text("To show mass, assign body densities in Measure → Mass Properties → Saved.")
                .font(.caption).foregroundStyle(.secondary)
        } else {
            HStack(spacing: 8) {
                if list.isComplete, let total = list.totalMassKg {
                    Label("Total mass", systemImage: "scalemass").font(.callout.weight(.medium))
                    mass(total).font(.headline).textSelection(.enabled)
                    if list.hiddenQuantity > 0 {
                        Text("Includes hidden bodies").font(.caption).foregroundStyle(.secondary)
                    }
                } else if list.isComplete && list.missingDensityCount > 0 {
                    let saved = list.totalQuantity - list.missingDensityCount
                    Label("Total mass pending", systemImage: "exclamationmark.triangle").foregroundStyle(style.count)
                    Text("\(saved) of \(list.totalQuantity) bodies have saved densities.").foregroundStyle(.secondary)
                } else {
                    Label(list.isComplete ? "Total mass unavailable. Check the saved densities." : "Repair the model to calculate total mass.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(style.invalid)
                }
            }.font(.callout)
        }
    }

    private func editDensities() {
        guard document.canShowPartsList, !document.commandSearch, isCurrent(list) else { return }
        let ids = Set(list.rows.flatMap(\.memberIDs))
        let firstMissing = document.part.package.manifest.bodies.first { ids.contains($0.id) && $0.densityKgM3 == nil }
        let selected = document.focusedBody.flatMap { ids.contains($0.id) ? $0.id : nil }
        guard let id = firstMissing?.id ?? selected ?? list.rows.first?.memberIDs.first else { return }
        document.measureMassProperties(); document.setMassPropertiesScope(.body)
        document.setMassDensitySource(.saved); document.selectBody(id); focusDocument()
    }

    private func chooseExport() {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil, exporting == nil, list.isComplete, !list.rows.isEmpty else { return }
        let snapshot = list
        let name = document.url?.deletingPathExtension().lastPathComponent ?? "Model"
        MacCadSavePanel.beginSheet(for: window, name: name + " Parts.csv", types: [.commaSeparatedText],
                                   title: "Export Parts List", prompt: "Export", allowsOther: false) {
            export(snapshot, to: $0)
        }
    }

    private func export(_ snapshot: PartsList, to url: URL) {
        guard isCurrent(snapshot) else { exportError = "The model changed. Export the refreshed parts list."; return }
        status = nil; exportError = nil
        let replacingExisting = FileManager.default.fileExists(atPath: url.path)
        exporting = Task { @MainActor in
            defer { exporting = nil }
            let observation = document.$part.dropFirst().sink { if !matches($0, snapshot) { exporting?.cancel() } }
            defer { observation.cancel() }
            do {
                try await PartsListCSV.write(snapshot, to: url, replacingExisting: replacingExisting)
                status = "Exported \(url.lastPathComponent)"
            } catch is CancellationError {
                status = isCurrent(snapshot) ? "Export canceled." : "The model changed. Export the refreshed parts list."
            } catch { exportError = error.localizedDescription }
        }
    }

    private func matches(_ part: PartEvaluation, _ snapshot: PartsList) -> Bool {
        part.evaluationID == snapshot.evaluationID && part.package.manifest.revision == snapshot.revision
            && part.package.manifest.documentId == snapshot.documentID
    }
    private func isCurrent(_ snapshot: PartsList) -> Bool { matches(document.part, snapshot) }
}
