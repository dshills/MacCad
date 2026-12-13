import MacCadCore
import MacCadSketch
import SwiftUI

struct DocumentParametersView: View {
    private struct ScrubBaseline: Equatable {
        let formula: ParameterFormula
        let value: Double
        var lastValue: Double
        var gesture: UUID?
    }

    private struct Draft: Identifiable, Equatable {
        let id = UUID()
        var name: String
        var kind: ParameterKind
        var text: String
        var original: ParameterFormula?
        var scrub: ScrubBaseline?

        func parameter(in unit: LengthUnit) throws -> DocumentParameter {
            let formula = if let original, original.localized() == text { original } else { try ParameterFormula(text, unit: unit) }
            return DocumentParameter(name: name.trimmingCharacters(in: .whitespacesAndNewlines), kind: kind, formula: formula)
        }

        mutating func adopt(_ parameter: DocumentParameter) {
            if name != parameter.name || kind != parameter.kind || original != parameter.formula { scrub = nil }
            name = parameter.name; kind = parameter.kind; setFormula(parameter.formula)
        }

        mutating func setFormula(_ formula: ParameterFormula) { text = formula.localized(); original = formula }
    }

    private struct DraftEvaluation {
        let manifest: PartManifest?
        let values: [String: ParameterValue]?
        let uses: [String: ParameterUsage]?
        let error: String?
        var missingBindings: [MissingParameterBinding] = []
        var missingByName: [String: MissingParameterBinding] = [:]
        var validDraft: PartManifest? { values == nil ? nil : manifest }

        static func evaluate(staged: PartManifest, documentId: CADID, items: [Draft], unit: LengthUnit) -> Self {
            var manifest = staged
            // Save a Copy rebinds the same committed revision under a new identity.
            manifest.reidentify(documentId)
            do {
                manifest.setParameters(try items.map { try $0.parameter(in: unit) })
                try manifest.bindParameterReferences()
            } catch {
                return Self(manifest: nil, values: nil, uses: nil, error: error.localizedDescription)
            }
            let uses = try? manifest.parameterUsage()
            do {
                let resolution = try manifest.parameterResolution()
                return Self(manifest: manifest, values: resolution.values, uses: uses, error: nil,
                            missingBindings: try manifest.missingParameterBindings(), missingByName: resolution.missingByName)
            } catch {
                return Self(manifest: manifest, values: nil, uses: uses, error: error.localizedDescription)
            }
        }
    }

    @ObservedObject var document: SceneDocument
    @State private var items: [Draft]
    @State private var staged: PartManifest
    @State private var evaluation: DraftEvaluation
    @State private var renaming: UUID?
    @State private var newName = ""
    @State private var renameError: String?
    @State private var scrubError: String?
    @State private var linkError: String?
    @State private var scrubbedManifest: PartManifest?
    @State private var filterText = ""
    @State private var revealedParameter: UUID?
    @FocusState private var filterFocused: Bool
    @FocusState private var renameFocused: Bool
    @FocusState private var focusedExpression: UUID?
    @State private var inspectedUses: UUID?
    @State private var showsFormulaHelp = false
    @CurrentWorkspaceStyle private var style

    init(document: SceneDocument) {
        self.document = document
        let initialManifest = document.part.package.manifest
        let initialItems = document.documentParameters.map {
            Draft(name: $0.name, kind: $0.kind, text: $0.formula.localized(), original: $0.formula)
        }
        _staged = State(initialValue: initialManifest)
        _items = State(initialValue: initialItems)
        _evaluation = State(initialValue: DraftEvaluation.evaluate(staged: initialManifest, documentId: initialManifest.documentId,
                                                                   items: initialItems, unit: document.unit))
    }

    var body: some View {
        let hasChanges = evaluation.manifest != document.part.package.manifest
        let canApply = hasChanges && (evaluation.validDraft.map(document.canApplyParameterPreview) ?? false)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ViewThatFits(in: .horizontal) {
                    Text("Document Parameters").fixedSize()
                    Text("Parameters")
                }.font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 6)
                Button { showsFormulaHelp.toggle() } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("Functions", systemImage: "function").fixedSize()
                        Image(systemName: "function")
                    }
                }
                .controlSize(.small)
                .accessibilityLabel("Formula Help")
                .help("Show functions, units and example formulas")
                .popover(isPresented: $showsFormulaHelp) { formulaHelp }
                Button("Add Parameter", systemImage: "plus", action: add).controlSize(.small).fixedSize().disabled(items.count >= 128)
            }
            if !items.isEmpty { filterField }
            parameterList(canOpenFeature: !hasChanges && !document.isWorking)
            if document.preview != nil, document.confirmation == nil { comparison }
            if let error = evaluation.error ?? linkError ?? scrubError ?? document.error { ErrorBanner(message: error) }
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Button("Configurations…") {
                    document.cancelEditing(); document.beginProductConfigurations()
                }.disabled(hasChanges || document.isWorking || document.saving || document.featureInsertion != nil
                           || document.documentParameters.isEmpty && document.productConfigurations.isEmpty)
                Spacer(minLength: 8)
                if document.isPreviewing { ProgressView().controlSize(.small) }
                Button(canApply ? "Apply" : "Preview") { submitDraft(applying: canApply) }
                    .keyboardShortcut(focusedExpression == nil && !filterFocused && renaming == nil ? .defaultAction : nil)
                    .buttonStyle(.borderedProminent)
                    .disabled(evaluation.validDraft == nil || !hasChanges || document.isWorking)
            }
        }
        .padding(14)
        .onAppear {
            refreshEvaluation()
            if let name = document.dependencyParameterReveal?.name { showDependentParameter(named: name) }
        }
        .onChange(of: document.dependencyParameterReveal) { _, reveal in
            if let reveal { showDependentParameter(named: reveal.name) }
        }
        .onChange(of: items) { refreshEvaluation() }
        .onChange(of: staged) { refreshEvaluation() }
        .onChange(of: document.unit) { refreshEvaluation() }
        .onChange(of: document.part.package.manifest.documentId) { refreshEvaluation() }
        .onChange(of: evaluation.manifest) { _, manifest in
            if let scrubbedManifest, manifest == scrubbedManifest {
                document.previewParameterScrub(evaluation.validDraft)
            } else {
                document.parameterDraftChanged(evaluation.validDraft)
            }
        }
    }

    private var formulaHelp: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Formula Help", systemImage: "function").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { showsFormulaHelp = false } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).accessibilityLabel("Close formula help")
            }
            Text("Use lowercase function names with parentheses. Choose Length, Angle or Number to match the result.")
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                GridRow { Text("sin  cos  tan").monospaced(); Text("Angle → Number") }
                GridRow { Text("asin acos atan").monospaced(); Text("Number → Angle") }
                GridRow { Text("sqrt").monospaced(); Text("Square root of a number or area") }
                GridRow { Text("abs").monospaced(); Text("Absolute value, same units") }
            }
            Text("Angles default to degrees. Add `rad` for radians. For a length, try `80 mm * sin(30)`.")
                .foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Divider()
            Text("Right triangle").font(.subheadline.weight(.semibold))
            formulaExampleTable
            Text("Select an expression to copy it. Define the named parameters above it first.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .padding(16)
        .frame(width: 396)
    }

    static func formulaExamples() throws -> [DocumentParameter] {
        try [
            .init(name: "arm", kind: .length, formula: .init("100 mm", unit: .mm)),
            .init(name: "tilt", kind: .angle, formula: .init("asin(3 / 5)", unit: .mm)),
            .init(name: "rise", kind: .length, formula: .init("arm * sin(tilt)", unit: .mm)),
            .init(name: "run", kind: .length, formula: .init("sqrt(arm * arm - rise * rise)", unit: .mm)),
            .init(name: "gap", kind: .length, formula: .init("abs(run - arm)", unit: .mm))
        ]
    }

    @ViewBuilder private var formulaExampleTable: some View {
        switch Result(catching: {
            let examples = try Self.formulaExamples()
            return (examples, try DocumentParameter.values(of: examples))
        }) {
        case .success(let (examples, values)):
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 7) {
                GridRow {
                    Text("Name")
                    Text("Expression")
                    Text("Result").gridColumnAlignment(.trailing)
                }.fontWeight(.medium).foregroundStyle(.secondary)
                ForEach(examples) { example in
                    GridRow {
                        Text(example.name)
                        Text(verbatim: example.formula.localized()).monospaced().textSelection(.enabled)
                        Text(valueText(values[example.name]?.value, kind: example.kind)).monospacedDigit()
                    }
                }
            }.font(.caption)
        case .failure(let error):
            ErrorBanner(message: error.localizedDescription)
        }
    }

    private var filterField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Filter parameters", text: $filterText)
                .textFieldStyle(.plain)
                .focused($filterFocused)
                .onSubmit { filterFocused = false }
            if !filterText.isEmpty {
                Button { filterText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear parameter filter")
            }
        }
        .font(.caption).padding(.horizontal, 8).padding(.vertical, 5)
        .background(style.window, in: RoundedRectangle(cornerRadius: 6))
    }

    private func parameterList(canOpenFeature: Bool) -> some View {
        let filter = NavigatorFilter(filterText)
        return ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !evaluation.missingBindings.isEmpty { missingLinks }
                    if items.isEmpty {
                        Text("Use parameter names in sketch dimensions, modeling inputs, and shop drawing section coordinates.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else if filter.isActive && !items.contains(where: { filter.matches($0.name) }) {
                        Text("No matching parameters").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach($items) { $item in
                        if filter.matches(item.name) {
                            let usage = evaluation.uses?[item.name] ?? ParameterUsage()
                            VStack(alignment: .leading, spacing: 10) {
                                parameterRow($item, value: evaluation.values?[item.name], usage: evaluation.uses == nil ? nil : usage)
                                if let issue = evaluation.missingByName[item.name] {
                                    Label("Value unavailable · \(issue.symbol)", systemImage: "exclamationmark.link")
                                        .font(.caption).foregroundStyle(.orange)
                                }
                                if inspectedUses == item.id, evaluation.uses != nil {
                                    usagePanel(item, usage: usage, canOpenFeature: canOpenFeature)
                                }
                                Divider()
                            }.id(item.id)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .onChange(of: revealedParameter) { _, id in
                if let id { scroll.scrollTo(id, anchor: .top); revealedParameter = nil }
            }
        }
    }

    private func refreshEvaluation() {
        evaluation = DraftEvaluation.evaluate(staged: staged, documentId: document.part.package.manifest.documentId,
                                              items: items, unit: document.unit)
    }

    private var missingLinks: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Missing Parameter Links").font(.subheadline.weight(.semibold))
            ForEach(evaluation.missingBindings, id: \.parameterID) { issue in
                HStack {
                    Label(issue.symbol, systemImage: "exclamationmark.link").foregroundStyle(.orange)
                    Spacer(minLength: 8)
                    Menu("Rebind…") {
                        ForEach(evaluation.manifest?.parameters ?? []) { replacement in
                            Button(replacement.name) { rebind(issue, to: replacement.name) }
                        }
                    }
                    .fixedSize().controlSize(.small)
                    .disabled(evaluation.manifest?.parameters?.isEmpty != false || document.isWorking)
                    .help("Choose a current parameter for the saved link to \(issue.symbol)")
                }
            }
            Divider()
        }.font(.caption)
    }

    private func remove(_ item: Draft) {
        do {
            let remaining = items.filter { $0.id != item.id }
            staged = try draftManifest(remaining)
            clearScrubPreviewSource()
            items = remaining
            linkError = nil
        } catch { linkError = error.localizedDescription }
    }

    private func rebind(_ issue: MissingParameterBinding, to name: String) {
        do {
            var manifest = try draftManifest()
            try manifest.bindParameterReferences()
            guard let destination = manifest.parameterIdentity(named: name) else { return }
            try manifest.rebindMissingParameter(issue.parameterID, to: destination)
            clearScrubPreviewSource()
            for (index, parameter) in (manifest.parameters ?? []).enumerated() { items[index].adopt(parameter) }
            staged = manifest
            linkError = nil
        } catch { linkError = error.localizedDescription }
    }

    private func parameterRow(_ item: Binding<Draft>, value: ParameterValue?, usage: ParameterUsage?) -> some View {
        let draft = item.wrappedValue
        let count = (usage?.parameters.count ?? 0) + (usage?.features.count ?? 0) + (usage?.drawings.count ?? 0)
        let locked = staged.isParameterLocked(draft.name)
        let live = document.part.package.manifest
        let liveName = staged.parameterIdentity(named: draft.name).flatMap(live.parameterName(for:)) ?? draft.name
        let needsAppliedUnlock = live.isParameterLocked(liveName)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                nameButton(draft)
                parameterScrubber(draft, value: value?.value, locked: locked).layoutPriority(1)
                Button { toggleLock(draft) } label: {
                    Image(systemName: locked ? "lock.fill" : "lock.open").frame(width: 13)
                }
                .buttonStyle(.borderless).disabled(document.isWorking && !document.isPreviewing)
                .help(locked ? "Unlock \(draft.name) to edit its expression" : "Lock \(draft.name) to protect its expression")
                .accessibilityLabel(locked ? "Unlock \(draft.name)" : "Lock \(draft.name)")
                Button { inspectedUses = inspectedUses == draft.id ? nil : draft.id } label: {
                    Label(usage == nil ? "—" : count.formatted(), systemImage: "link").font(.caption.monospacedDigit())
                }
                .buttonStyle(.borderless).disabled(usage == nil)
                .help("Uses of \(draft.name)").accessibilityLabel("Uses of \(draft.name)")
                .accessibilityValue(count.formatted())
                .accessibilityAddTraits(inspectedUses == draft.id ? .isSelected : [])
                Button { remove(draft) } label: { Image(systemName: "minus.circle") }
                    .buttonStyle(.borderless).disabled(locked || needsAppliedUnlock || evaluation.validDraft == nil)
                    .help(locked || needsAppliedUnlock ? "Apply an unlock before deleting this parameter"
                          : count > 0 ? "Stage removal and review the affected links" : "Remove parameter")
                    .accessibilityLabel("Remove \(draft.name)")
            }
            HStack(spacing: 8) {
                Picker("Type", selection: editingBinding(item, \.kind)) {
                    ForEach(ParameterKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .labelsHidden().fixedSize().disabled(locked)
                TextField("Expression", text: editingBinding(item, \.text))
                    .accessibilityLabel("Expression for \(draft.name)")
                    .focused($focusedExpression, equals: draft.id)
                    .disabled(locked)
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

    private func parameterScrubber(_ draft: Draft, value: Double?, locked: Bool) -> some View {
        let amount = value ?? draft.scrub?.lastValue
        return DimensionScrubber(label: draft.name, value: amount ?? 0, step: draft.kind == .angle ? .pi / 180 : 1,
                                 bounds: -Double.greatestFiniteMagnitude...Double.greatestFiniteMagnitude,
                                 color: draft.kind == .length ? style.linear : style.count,
                                 displayValue: valueText(amount, kind: draft.kind), canScrub: amount != nil && !locked,
                                 activate: { if !locked { focusedExpression = draft.id } }) { amount, gesture in
            scrubParameter(draft.id, from: value, to: amount, gesture: gesture)
        }
    }

    private func editingBinding<Value: Equatable>(_ item: Binding<Draft>, _ keyPath: WritableKeyPath<Draft, Value>) -> Binding<Value> {
        Binding(get: { item.wrappedValue[keyPath: keyPath] }, set: { value in
            var updated = item.wrappedValue
            guard updated[keyPath: keyPath] != value else { return }
            updated[keyPath: keyPath] = value; updated.scrub = nil
            clearScrubPreviewSource()
            item.wrappedValue = updated
        })
    }

    private func scrubParameter(_ id: UUID, from currentValue: Double?, to value: Double, gesture: UUID?) {
        guard let index = items.firstIndex(where: { $0.id == id }), !staged.isParameterLocked(items[index].name) else { return }
        var updated = items[index]
        guard let anchor = currentValue ?? updated.scrub?.lastValue else { return }
        do {
            let current = try updated.parameter(in: document.unit).formula
            var baseline = (formula: current, value: anchor)
            if let previous = updated.scrub {
                let continuing = gesture != nil && gesture == previous.gesture
                // A dependency can move this value between gestures while the user's adjustment stays constant.
                let rebased = continuing ? previous.value : previous.value + (anchor - previous.lastValue)
                if rebased.isFinite { baseline = (previous.formula, rebased) }
            }
            let tolerance = 4 * max(1, abs(value), abs(baseline.value)).ulp
            let destination = abs(value - baseline.value) <= tolerance ? baseline.value : value
            let adjusted = try baseline.formula.adjusted(from: baseline.value, to: destination, as: updated.kind)
            guard adjusted != current else { return }
            updated.setFormula(adjusted)
            var drafts = items; drafts[index] = updated
            let manifest = try draftManifest(drafts)
            let evaluated = (try? manifest.parameterResolution().values)?[updated.name]?.value
            drafts[index].scrub = ScrubBaseline(formula: baseline.formula, value: baseline.value,
                                                lastValue: evaluated ?? destination, gesture: gesture)
            scrubError = nil; scrubbedManifest = manifest; items = drafts
        } catch { scrubError = error.localizedDescription }
    }

    private func clearScrubPreviewSource() { scrubbedManifest = nil; scrubError = nil }

    private func toggleLock(_ item: Draft) {
        do {
            var manifest = staged
            if !(manifest.parameters ?? []).contains(where: { $0.name == item.name }) { manifest = try draftManifest() }
            let locks = !manifest.isParameterLocked(item.name)
            try manifest.setParameterLocked(item.name, locked: locks)
            if locks, focusedExpression == item.id { focusedExpression = nil }
            clearScrubPreviewSource(); staged = manifest
        } catch { scrubError = error.localizedDescription }
    }

    private var comparison: some View {
        let bodies = document.visibleGeometry
        let volume = document.unit.formatVolume(bodies.reduce(0.0) { $0 + $1.scene.properties.volume })
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            ReviewGeometryPicker(title: "Preview geometry", document: document)
            if !bodies.isEmpty { LabeledContent("Visible solid volume", value: volume) }
            if document.removedBodyCount > 0 { LabeledContent("Bodies removed", value: document.removedBodyCount.formatted()) }
        }.font(.caption)
    }

    private func draftManifest(_ drafts: [Draft]? = nil) throws -> PartManifest {
        var manifest = staged
        manifest.reidentify(document.part.package.manifest.documentId)
        manifest.setParameters(try (drafts ?? items).map { try $0.parameter(in: document.unit) })
        return manifest
    }

    private func submitDraft(applying: Bool) {
        refreshEvaluation()
        guard document.isEditingParameters, !document.isWorking, let manifest = evaluation.validDraft,
              manifest != document.part.package.manifest else { return }
        if document.canApplyParameterPreview(manifest) {
            if applying { document.applyParameterPreview(manifest) }
        } else {
            document.previewParameterChanges(manifest)
        }
    }

    private func nameButton(_ item: Draft) -> some View {
        Button { requestRename(item) } label: {
            HStack(spacing: 5) {
                Text(item.name).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "pencil").font(.caption).foregroundStyle(.secondary)
            }.contentShape(Rectangle())
        }
        .buttonStyle(.borderless).frame(maxWidth: .infinity, alignment: .leading)
        .help("Rename \(item.name)").accessibilityLabel("Rename \(item.name)")
        .popover(isPresented: Binding(get: { renaming == item.id }, set: { if !$0 && renaming == item.id { renaming = nil } })) {
            VStack(alignment: .leading, spacing: 9) {
                Text("Rename Parameter").font(.headline)
                TextField("Parameter name", text: $newName).focused($renameFocused).onSubmit { rename(item) }
                if let renameError { ErrorBanner(message: renameError) }
                HStack {
                    Spacer()
                    Button("Cancel") { renaming = nil }.keyboardShortcut(.cancelAction)
                    Button("Rename") { rename(item) }.keyboardShortcut(.defaultAction)
                }
            }
            .padding(14).frame(width: 274).defaultFocus($renameFocused, true)
            .onChange(of: newName) { renameError = nil }
        }
    }

    private func usagePanel(_ item: Draft, usage: ParameterUsage, canOpenFeature: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Uses of \(item.name)").font(.subheadline.weight(.medium))
                Spacer()
                Button { inspectedUses = nil } label: { Image(systemName: "xmark.circle") }
                    .buttonStyle(.borderless).accessibilityLabel("Hide parameter uses")
            }
            if usage.parameters.isEmpty && usage.features.isEmpty && usage.drawings.isEmpty {
                Text("No linked parameters, features, or drawings.").foregroundStyle(.secondary)
            } else {
                if !canOpenFeature && !usage.features.isEmpty {
                    Text("Apply the pending changes to open a feature.").foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(usage.parameters, id: \.self) { name in
                        Button { showDependentParameter(named: name) } label: { Label(name, systemImage: "function") }
                            .buttonStyle(.borderless)
                    }
                    ForEach(usage.features) { feature in
                        HStack {
                            Button {
                                document.cancelEditing(); document.selectFeature(feature.id)
                            } label: { Label(feature.name, systemImage: "cube") }
                                .buttonStyle(.borderless).disabled(!canOpenFeature)
                            Spacer()
                            Text(feature.isLinked ? "Linked formula" : "Downstream feature").foregroundStyle(.secondary)
                        }
                    }
                    ForEach(usage.drawings) { drawing in
                        HStack {
                            Label(drawing.name, systemImage: "doc.text")
                            Spacer()
                            Text("Drawing section").foregroundStyle(.secondary)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Trace Dependencies…", systemImage: "point.3.connected.trianglepath.dotted") {
                document.requestParameterDependencies(named: item.name)
            }.controlSize(.small)
                .disabled(!canOpenFeature)
        }.font(.caption)
    }

    private func showDependentParameter(named name: String) {
        guard let item = items.first(where: { $0.name == name }) else { return }
        if !NavigatorFilter(filterText).matches(name) { filterText = "" }
        inspectedUses = item.id
        revealedParameter = item.id
    }

    private func requestRename(_ item: Draft) {
        filterFocused = false
        renameError = nil
        newName = item.name
        renaming = item.id
    }

    private func rename(_ item: Draft) {
        do {
            var manifest = try draftManifest()
            try manifest.renameParameter(item.name, to: newName.trimmingCharacters(in: .whitespacesAndNewlines))
            clearScrubPreviewSource()
            for (index, parameter) in (manifest.parameters ?? []).enumerated() { items[index].adopt(parameter) }
            staged = manifest; renaming = nil
        } catch { renameError = error.localizedDescription }
    }

    private func valueText(_ value: Double?, kind: ParameterKind) -> String {
        guard let value else { return "—" }
        switch kind {
        case .length: return "\(Dimensions.format(value, unit: document.unit)) \(document.unit.rawValue)"
        case .angle: return "\(Dimensions.formatAngle(value))°"
        case .number: return Dimensions.formatMeasurement(value, fractionDigits: 6)
        }
    }

    private func add() {
        var used = Set(items.map(\.name))
        used.formUnion(document.documentParameters.map(\.name))
        if let usage = evaluation.uses { used.formUnion(usage.keys) }
        var index = 1
        while used.contains("parameter_\(index)") { index += 1 }
        let item = Draft(name: "parameter_\(index)", kind: .length, text: "0")
        // Allocate a configuration parameter identity once, before evaluating repeated previews of this draft.
        if let parameter = try? item.parameter(in: document.unit) {
            var manifest = staged
            manifest.setParameters((manifest.parameters ?? []).filter { $0.name != parameter.name } + [parameter])
            staged = manifest
        }
        clearScrubPreviewSource()
        filterText = ""
        items.append(item)
        revealedParameter = item.id
        requestRename(item)
    }
}
