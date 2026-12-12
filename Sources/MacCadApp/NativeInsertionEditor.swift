import MacCadCore
import MacCadSketch
import SwiftUI

struct NativeInsertionDraft {
    let id = UUID()
    let sourceName: String
    var libraryOrigin: SIMD3<Double>?
    var source: PartEvaluation?
    var selection: NativePartInsertion.Selection = .all
    var candidate: PartHistory.Candidate?
}

struct NativeInsertionEditor: View {
    private enum Scope: String, CaseIterable { case all = "All Bodies", selected = "Selected Bodies" }
    @ObservedObject var document: SceneDocument
    let draft: NativeInsertionDraft

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Insert Reusable Part").font(.headline).accessibilityAddTraits(.isHeader)
            LabeledContent("Source") {
                Text(draft.sourceName).lineLimit(2)
            }
            if let origin = draft.libraryOrigin {
                let label = origin == .zero ? "World Origin" : "XY Plane"
                LabeledContent("Placement", value: label)
            } else if let source = draft.source { sourceSelection(source) }
            if document.isWorking {
                ProgressView(draft.source == nil ? "Reading native part…" : "Preparing insertion…").controlSize(.small)
            } else if let error = document.error {
                ErrorBanner(message: error)
            } else if draft.candidate != nil {
                previewSummary
            }
            Spacer(minLength: 0)
            footer
        }
        .padding(14)
    }

    private func sourceSelection(_ source: PartEvaluation) -> some View {
        let names = BodyDisplayNames(source.package.manifest.bodies)
        let choices = source.bodies.map { ReusableBodiesPicker.Choice(id: $0.id, name: names.label(for: $0.id, includingVisibility: true)) }
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Insert", selection: Binding(get: { draft.selection == .all ? Scope.all : .selected }, set: { value in
                document.setNativeInsertionSelection(value == .all ? .all : .bodies([]))
            })) {
                ForEach(Scope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            if draft.selection == .all {
                LabeledContent("Bodies", value: choices.count.formatted())
            } else {
                ReusableBodiesPicker(choices: choices, selected: Binding(get: { selectedBodies }, set: {
                    document.setNativeInsertionSelection(.bodies($0))
                }))
            }
        }
    }

    private var selectedBodies: Set<CADID> {
        switch draft.selection {
        case .all: []
        case .body(let id): [id]
        case .bodies(let ids): ids
        }
    }

    private var previewSummary: some View {
        let bodies = document.nativeInsertionPreviewBodies
        return VStack(alignment: .leading, spacing: 7) {
            let count = bodies.count
            Label("Preview · \(count) \(count == 1 ? "body" : "bodies")", systemImage: "eye")
                .font(.caption.weight(.medium))
            Button("Fit Preview", systemImage: "viewfinder", action: document.fitNativeInsertionPreview)
                .buttonStyle(.borderless).controlSize(.small)
                .disabled(bodies.isEmpty)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Cancel", action: document.cancelNativeInsertion).keyboardShortcut(.cancelAction)
            Spacer(minLength: 4)
            Button("Preview") { document.previewNativeInsertion() }
                .disabled(!document.canPreviewNativeInsertion)
            Button("Apply", action: document.applyNativeInsertion)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!document.canApplyNativeInsertion)
        }
        .controlSize(.small)
    }
}

struct ReusableBodiesPicker: View {
    struct Choice: Identifiable {
        let id: CADID
        let name: String
    }

    let choices: [Choice]
    @Binding var selected: Set<CADID>

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("\(selected.count) of \(choices.count) selected").font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Button("Select All") { selected = Set(choices.map(\.id)) }.disabled(selected.count == choices.count)
                Button("Clear") { selected.removeAll() }.disabled(selected.isEmpty)
            }.controlSize(.small)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(choices) { choice in
                        Toggle(choice.name, isOn: Binding(get: { selected.contains(choice.id) }, set: { include in
                            if include { selected.insert(choice.id) } else { selected.remove(choice.id) }
                        }))
                        .toggleStyle(.checkbox).lineLimit(1).help(choice.name)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(CGFloat(choices.count) * 24, 144))
        }
    }
}
