import MacCadCore
import SwiftUI

struct DocumentParametersView: View {
    private struct Draft: Identifiable, Equatable {
        let id = UUID()
        var name: String
        var kind: ParameterKind
        var text: String
        var original: ParameterFormula?

        func parameter(in unit: LengthUnit) throws -> DocumentParameter {
            let formula = if let original, original.localized() == text { original } else { try ParameterFormula(text, unit: unit) }
            return DocumentParameter(name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, formula: formula)
        }

        mutating func adopt(_ parameter: DocumentParameter) {
            name = parameter.name
            kind = parameter.kind
            text = parameter.formula.localized()
            original = parameter.formula
        }
    }

    @ObservedObject var document: SceneDocument
    @State private var items: [Draft]
    @State private var staged: PartManifest
    @State private var renaming: UUID?
    @State private var newName = ""
    @State private var renameError: String?
    @FocusState private var renameFocused: Bool
    @FocusState private var focusedExpression: UUID?
    @State private var inspectedUses: UUID?

    init(document: SceneDocument) {
        self.document = document
        _staged = State(initialValue: document.part.package.manifest)
        _items = State(initialValue: document.documentParameters.map {
            Draft(name: $0.name, kind: $0.kind, text: $0.formula.localized(), original: $0.formula)
        })
    }

    var body: some View {
        let candidate = Result { try draftManifest() }
        let evaluation = candidate.flatMap { manifest in Result { try manifest.parameterValues() } }
        let values = try? evaluation.get()
        let manifest = try? candidate.get()
        let validDraft = values == nil ? nil : manifest
        let uses = try? manifest?.parameterUsage()
        let hasChanges = manifest != document.part.package.manifest
        let canApply = hasChanges && (validDraft.map(document.canApplyParameterPreview) ?? false)
        VStack(alignment: .leading, spacing: 10) {
            Text("Document Parameters").font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if items.isEmpty {
                        Text("Use parameter names in sketch dimensions and modeling inputs, such as stock_width / 2.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    ForEach($items) { $item in
                        let usage = uses?[item.name] ?? ParameterUsage()
                        parameterRow($item, value: values?[item.name], usage: uses == nil ? nil : usage)
                        if inspectedUses == item.id, uses != nil {
                            usagePanel(item, usage: usage, canOpenFeature: !hasChanges && !document.isWorking)
                        }
                        Divider()
                    }
                    Button("Add Parameter", systemImage: "plus", action: add)
                        .disabled(items.count >= 128)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if document.preview != nil, document.confirmation == nil { comparison }
            if let error = evaluationError(evaluation) ?? document.error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Cancel", action: document.cancelEditing)
                    .keyboardShortcut(.cancelAction)
                Spacer(minLength: 8)
                if document.isPreviewing { ProgressView().controlSize(.small) }
                Button(canApply ? "Apply" : "Preview") {
                    submitDraft(applying: canApply)
                }
                .keyboardShortcut(focusedExpression == nil ? .defaultAction : nil)
                .buttonStyle(.borderedProminent)
                .disabled(validDraft == nil || !hasChanges || document.isWorking)
            }
        }
        .padding(14)
        .onChange(of: validDraft) { _, manifest in document.parameterDraftChanged(manifest) }
    }

    private func parameterRow(_ item: Binding<Draft>, value: ParameterValue?, usage: ParameterUsage?) -> some View {
        let draft = item.wrappedValue
        let count = (usage?.parameters.count ?? 0) + (usage?.features.count ?? 0)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                nameButton(draft)
                Text(valueText(value)).monospacedDigit().lineLimit(1)
                    .layoutPriority(1)
                Button {
                    inspectedUses = inspectedUses == draft.id ? nil : draft.id
                } label: {
                    Label(usage == nil ? "—" : count.formatted(), systemImage: "link")
                        .font(.caption.monospacedDigit())
                }
                .buttonStyle(.borderless)
                .disabled(usage == nil)
                .help("Uses of \(draft.name)")
                .accessibilityLabel("Uses of \(draft.name)")
                .accessibilityValue(count.formatted())
                .accessibilityAddTraits(inspectedUses == draft.id ? .isSelected : [])
                Button {
                    items.removeAll { $0.id == draft.id }
                } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless)
                    .disabled(usage == nil || count > 0)
                    .help(removalHelp(usesAvailable: usage != nil, count: count))
                    .accessibilityLabel("Remove \(draft.name)")
            }
            HStack(spacing: 8) {
                Picker("Type", selection: item.kind) {
                    ForEach(ParameterKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .labelsHidden().fixedSize()
                TextField("Expression", text: item.text)
                    .accessibilityLabel("Expression for \(draft.name)")
                    .focused($focusedExpression, equals: draft.id)
                    .onSubmit {
                        Task { @MainActor in
                            // Read the binding after the field has submitted its final text.
                            await Task.yield()
                            submitDraft(applying: false)
                        }
                    }
            }
        }
    }

    private var comparison: some View {
        let bodies = document.visibleGeometry
        let cubicMillimeters = bodies.reduce(0.0) { $0 + $1.scene.properties.volume }
        let volume = Dimensions.formatMeasurement(cubicMillimeters / pow(document.unit.multiplier, 3), fractionDigits: 3)
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            Picker("Preview geometry", selection: Binding(get: { document.reviewView }, set: document.setReviewView)) {
                ForEach(SceneDocument.ReviewView.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden()
            if !bodies.isEmpty {
                LabeledContent("Visible solid volume", value: "\(volume) \(document.unit.rawValue)³")
            }
            if document.removedBodyCount > 0 {
                LabeledContent("Bodies removed", value: document.removedBodyCount.formatted())
            }
        }.font(.caption)
    }

    private func draftManifest() throws -> PartManifest {
        var manifest = staged
        // Save a Copy rebinds the same committed revision under a new identity.
        manifest.reidentify(document.part.package.manifest.documentId)
        manifest.setParameters(try items.map { try $0.parameter(in: document.unit) })
        return manifest
    }

    private func submitDraft(applying: Bool) {
        guard document.isEditingParameters, !document.isWorking, let manifest = try? draftManifest(),
              manifest != document.part.package.manifest, (try? manifest.parameterValues()) != nil else { return }
        if document.canApplyParameterPreview(manifest) {
            if applying { document.applyParameterPreview(manifest) }
        } else {
            document.previewParameterChanges(manifest)
        }
    }

    private func removalHelp(usesAvailable: Bool, count: Int) -> String {
        if !usesAvailable { return "Finish editing the expressions to check for links" }
        return count > 0 ? "Remove the links before deleting this parameter" : "Remove parameter"
    }

    private func nameButton(_ item: Draft) -> some View {
        Button { requestRename(item) } label: {
            HStack(spacing: 5) {
                Text(item.name).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .frame(maxWidth: .infinity, alignment: .leading)
        .help("Rename \(item.name)")
        .accessibilityLabel("Rename \(item.name)")
        .popover(isPresented: Binding(get: { renaming == item.id }, set: { showing in
            if !showing && renaming == item.id { renaming = nil }
        })) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Rename Parameter").font(.headline)
                TextField("Parameter name", text: $newName)
                    .focused($renameFocused)
                if let renameError {
                    Label(renameError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = nil }.keyboardShortcut(.cancelAction)
                    Button("Rename") { rename(item) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(14)
            .frame(width: 274)
            .defaultFocus($renameFocused, true)
            .onChange(of: newName) { renameError = nil }
        }
    }

    private func usagePanel(_ item: Draft, usage: ParameterUsage, canOpenFeature: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Uses of \(item.name)").font(.subheadline.weight(.medium))
                Spacer()
                Button { inspectedUses = nil } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Hide parameter uses")
            }
            if usage.parameters.isEmpty && usage.features.isEmpty {
                Text("No linked parameters or features.").foregroundStyle(.secondary)
            } else {
                if !canOpenFeature && !usage.features.isEmpty {
                    Text("Apply the pending changes to open a feature.").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(usage.parameters, id: \.self) { name in
                        Button {
                            inspectedUses = items.first { $0.name == name }?.id
                        } label: { Label(name, systemImage: "function") }
                            .buttonStyle(.borderless)
                    }
                    ForEach(usage.features) { feature in
                        HStack {
                            Button {
                                document.cancelEditing()
                                document.selectFeature(feature.id)
                            } label: { Label(feature.name, systemImage: "cube") }
                                .buttonStyle(.borderless)
                                .disabled(!canOpenFeature)
                            Spacer()
                            Text(feature.isLinked ? "Linked formula" : "Downstream feature")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.caption)
    }

    private func requestRename(_ item: Draft) {
        renameError = nil
        newName = item.name
        renaming = item.id
    }

    private func rename(_ item: Draft) {
        do {
            var manifest = try draftManifest()
            try manifest.renameParameter(item.name, to: newName.trimmingCharacters(in: .whitespacesAndNewlines))
            for (index, parameter) in (manifest.parameters ?? []).enumerated() { items[index].adopt(parameter) }
            staged = manifest
            renaming = nil
        } catch { renameError = error.localizedDescription }
    }

    private func evaluationError<Success>(_ evaluation: Result<Success, Error>) -> String? {
        if case .failure(let error) = evaluation { return error.localizedDescription }
        return nil
    }

    private func valueText(_ value: ParameterValue?) -> String {
        guard let value else { return "—" }
        switch value.kind {
        case .length: return "\(Dimensions.format(value.value, unit: document.unit)) \(document.unit.rawValue)"
        case .angle: return "\(Dimensions.formatAngle(value.value))°"
        case .number: return Dimensions.formatMeasurement(value.value, fractionDigits: 6)
        }
    }

    private func add() {
        var used = Set(items.map(\.name))
        used.formUnion(document.documentParameters.map(\.name))
        if let usage = try? draftManifest().parameterUsage() { used.formUnion(usage.keys) }
        var index = 1
        while used.contains("parameter_\(index)") { index += 1 }
        let item = Draft(name: "parameter_\(index)", kind: .length, text: "0")
        items.append(item)
        requestRename(item)
    }
}
