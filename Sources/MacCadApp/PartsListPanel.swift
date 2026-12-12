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
    @Environment(\.colorScheme) private var colorScheme
    @State private var list: PartsList
    @State private var exporting: Task<Void, Never>?
    @State private var status: String?
    @State private var exportError: String?

    init(document: SceneDocument) {
        self.document = document
        _list = State(initialValue: PartsList.build(from: document.part))
    }

    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Parts List").font(.headline)
                Spacer()
                if exporting != nil {
                    ProgressView().controlSize(.small).accessibilityLabel("Exporting parts list")
                    Button("Cancel Export") { exporting?.cancel() }
                } else {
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
                    TableColumn("Part", value: \.name).width(min: 180, ideal: 257)
                    TableColumn("Quantity") { row in count(row.quantity) }.width(min: 65, ideal: 78)
                    TableColumn("Hidden") { row in count(row.hiddenQuantity) }.width(min: 60, ideal: 64)
                    TableColumn("Unit Volume") { row in
                        Text(document.unit.formatVolume(row.unitVolumeMM3)).monospacedDigit().lineLimit(1)
                    }.width(min: 90, ideal: 126)
                    TableColumn("Solids per Unit") { row in count(row.solidCount) }.width(min: 86, ideal: 105)
                }
                .scrollContentBackground(.hidden)
                .background(style.ledger)
            }
            Divider()
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 13) {
                    Text("\(list.rows.count) designs · \(list.totalQuantity) occurrences")
                    if list.hiddenQuantity > 0 { Text("\(list.hiddenQuantity) hidden") }
                    Spacer(minLength: 4)
                    Text(document.unit.formatVolume(list.totalVolumeMM3)).monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary)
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
        .background(style.window)
        .onReceive(document.$part) { part in
            guard list.evaluationID != part.evaluationID || list.revision != part.package.manifest.revision
                    || list.documentID != part.package.manifest.documentId else { return }
            exporting?.cancel()
            status = nil; exportError = nil
            list = PartsList.build(from: part)
        }
        .onDisappear { exporting?.cancel() }
    }

    private func count(_ value: Int) -> some View { Text(value.formatted()).monospacedDigit() }

    private func chooseExport() {
        guard let window = NSApp.keyWindow, window.attachedSheet == nil, exporting == nil, list.isComplete, !list.rows.isEmpty else { return }
        let snapshot = list
        let panel = NSSavePanel()
        panel.title = "Export Parts List"
        panel.prompt = "Export"
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.allowsOtherFileTypes = false
        let name = document.url?.deletingPathExtension().lastPathComponent ?? "Model"
        panel.nameFieldStringValue = name + " Parts.csv"
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            export(snapshot, to: url)
        }
    }

    private func export(_ snapshot: PartsList, to url: URL) {
        guard isCurrent(snapshot) else { exportError = "The model changed. Export the refreshed parts list."; return }
        status = nil; exportError = nil
        let replacingExisting = FileManager.default.fileExists(atPath: url.path)
        exporting = Task { @MainActor in
            defer { exporting = nil }
            let observation = document.$part.dropFirst().sink { part in
                if part.evaluationID != snapshot.evaluationID || part.package.manifest.revision != snapshot.revision
                    || part.package.manifest.documentId != snapshot.documentID { exporting?.cancel() }
            }
            defer { observation.cancel() }
            do {
                try await PartsListCSV.write(snapshot, to: url, replacingExisting: replacingExisting)
                status = "Exported \(url.lastPathComponent)"
            } catch is CancellationError {
                status = isCurrent(snapshot) ? "Export canceled." : "The model changed. Export the refreshed parts list."
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private func isCurrent(_ snapshot: PartsList) -> Bool {
        let part = document.part
        return part.evaluationID == snapshot.evaluationID && part.package.manifest.revision == snapshot.revision
            && part.package.manifest.documentId == snapshot.documentID
    }
}
