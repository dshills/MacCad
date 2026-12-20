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
    private enum Scope: String, CaseIterable {
        case all = "All Bodies", selected = "Selected Bodies", component = "Component"
    }

    private struct ComponentChoice: Identifiable {
        let id: CADID
        let name: String
        let bodies: Int
        let sketches: Int
    }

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
                if scope == .component { LabeledContent("Anchor", value: "Component Origin") }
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
        let bodies = source.bodies.map { ReusableBodiesPicker.Choice(id: $0.id, name: names.label(for: $0.id, includingVisibility: true)) }
        let components = componentChoices(in: source)
        let scopes: [Scope] = bodies.isEmpty ? [.all, .component] : (components.isEmpty ? [.all, .selected] : Scope.allCases)
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Insert Scope", selection: Binding(get: { scope }, set: { setScope($0, firstComponent: components.first?.id) })) {
                ForEach(scopes, id: \.self) { choice in
                    Text(choice == .all && bodies.isEmpty ? "Full Model" : choice.rawValue).tag(choice)
                }
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .accessibilityLabel("Insert Scope")
            .accessibilityIdentifier("native-insertion-scope")
            switch draft.selection {
            case .all:
                if bodies.isEmpty {
                    LabeledContent("Sketches", value: components.reduce(0) { $0 + $1.sketches }.formatted())
                } else {
                    LabeledContent("Bodies", value: bodies.count.formatted())
                }
            case .body, .bodies:
                ReusableBodiesPicker(choices: bodies, selected: Binding(get: { selectedBodies }, set: {
                    document.setNativeInsertionSelection(.bodies($0))
                }))
            case .component(let id):
                componentPicker(components, selected: id)
            }
        }
    }

    private var scope: Scope {
        switch draft.selection {
        case .all: .all
        case .body, .bodies: .selected
        case .component: .component
        }
    }

    private func setScope(_ scope: Scope, firstComponent: CADID?) {
        switch scope {
        case .all: document.setNativeInsertionSelection(.all)
        case .selected: document.setNativeInsertionSelection(.bodies([]))
        case .component:
            if let firstComponent { document.setNativeInsertionSelection(.component(firstComponent)) }
        }
    }

    private func componentChoices(in source: PartEvaluation) -> [ComponentChoice] {
        let manifest = source.package.manifest
        let choices = NativePartInsertion.reusableComponents(in: manifest)
        guard !choices.isEmpty else { return [] }
        let root = manifest.components.first?.id ?? manifest.documentId
        let ownership = manifest.componentOwnership
        var sketchCounts = [CADID: Int]()
        for feature in manifest.features {
            if case .sketch = feature.parameters { sketchCounts[ownership.features[feature.id] ?? root, default: 0] += 1 }
        }
        var bodyCounts = source.active.keys.reduce(into: [CADID: Int]()) { counts, id in
            counts[ownership.bodies[id] ?? root, default: 0] += 1
        }
        for node in manifest.componentHierarchy.ordered.reversed() {
            guard let parent = node.component.parentID else { continue }
            bodyCounts[parent, default: 0] += bodyCounts[node.component.id] ?? 0
            sketchCounts[parent, default: 0] += sketchCounts[node.component.id] ?? 0
        }
        return choices.map { component in
            ComponentChoice(id: component.id, name: component.name, bodies: bodyCounts[component.id] ?? 0, sketches: sketchCounts[component.id] ?? 0)
        }
    }

    private func componentPicker(_ choices: [ComponentChoice], selected id: CADID) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Source Component", selection: Binding(get: { id }, set: {
                document.setNativeInsertionSelection(.component($0))
            })) {
                ForEach(choices) { choice in Text(choice.name).lineLimit(1).tag(choice.id) }
            }
            .pickerStyle(.menu).accessibilityIdentifier("native-insertion-source-component")
            if draft.candidate == nil, let choice = choices.first(where: { $0.id == id }) {
                Text(selectionSummary(bodies: choice.bodies, sketches: choice.sketches))
                    .font(.caption).foregroundStyle(.secondary)
                    .accessibilityIdentifier("native-insertion-component-counts")
            }
        }
    }

    private var selectedBodies: Set<CADID> {
        switch draft.selection {
        case .all, .component: []
        case .body(let id): [id]
        case .bodies(let ids): ids
        }
    }

    private var previewSummary: some View {
        let bodies = document.nativeInsertionPreviewBodies.count
        let includesSketchCount = scope == .component || draft.source?.bodies.isEmpty == true
        let summary = selectionSummary(bodies: bodies, sketches: includesSketchCount ? document.nativeInsertionPreviewSketchCount : nil)
        return VStack(alignment: .leading, spacing: 7) {
            Label("Preview · \(summary)", systemImage: "eye")
                .font(.caption.weight(.medium))
            Button("Fit Preview", systemImage: "viewfinder", action: document.fitNativeInsertionPreview)
                .buttonStyle(.borderless).controlSize(.small)
                .disabled(!document.canFitNativeInsertionPreview)
        }
    }

    private func selectionSummary(bodies: Int, sketches: Int?) -> String {
        let solids = "\(bodies.formatted()) \(bodies == 1 ? "body" : "bodies")"
        guard let sketches else { return solids }
        return "\(solids) · \(sketches.formatted()) \(sketches == 1 ? "sketch" : "sketches")"
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button("Cancel", action: document.cancelNativeInsertion).keyboardShortcut(.cancelAction)
            Spacer(minLength: 4)
            Button("Preview") { document.previewNativeInsertion() }
                .disabled(!document.canPreviewNativeInsertion)
                .accessibilityIdentifier("native-insertion-preview")
            Button("Apply", action: document.applyNativeInsertion)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(!document.canApplyNativeInsertion)
                .accessibilityIdentifier("native-insertion-apply")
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
                        Toggle(choice.name, isOn: .contains(choice.id, in: $selected))
                            .toggleStyle(.checkbox).lineLimit(1).help(choice.name)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }.frame(height: min(CGFloat(choices.count) * 24, 144))
        }
    }
}
