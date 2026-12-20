import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import simd

struct ProductConfigurationsEditor: View {
    private struct OverrideDraft: Identifiable, Equatable {
        let id: CADID; let name: String; let kind: ParameterKind?
        let original: ParameterFormula; let locked: Bool; var text: String
        var canEdit: Bool { kind != nil && !locked }

        func formula(unit: LengthUnit) throws -> ParameterFormula {
            if text == original.localized() { return original }
            do { return try ParameterFormula(text, unit: unit) }
            catch { throw ModelInputError("\(name): \(error.localizedDescription)") }
        }
    }

    private struct Draft: Equatable {
        let id: CADID?; var name: String; var overrides: [OverrideDraft]
        init(name: String) { id = nil; self.name = name; overrides = [] }

        init(_ configuration: ModelConfiguration, manifest: PartManifest) {
            id = configuration.id; name = configuration.name
            let current = Dictionary(uniqueKeysWithValues: (manifest.parameters ?? []).map { ($0.name, $0) })
            overrides = configuration.overrides.map { override in
                let parameter = manifest.parameterName(for: override.parameterID).flatMap { current[$0] }
                let formula = (try? override.resolvedFormula(in: manifest)) ?? override.formula
                return OverrideDraft(id: override.parameterID, name: parameter?.name ?? override.parameterName,
                                     kind: parameter?.kind, original: formula,
                                     locked: parameter.map { manifest.isParameterLocked($0.name) } ?? false,
                                     text: formula.localized())
            }
        }
    }

    private enum PendingAction {
        case recapture(ModelConfiguration), delete(ModelConfiguration)
        var title: String {
            switch self {
            case .recapture(let c): "Replace “\(c.name)” with the current expressions?"
            case .delete(let c): "Delete “\(c.name)”?"
            }
        }
    }

    @ObservedObject var document: SceneDocument
    let chooseSTLArchive: (UUID) -> Void
    let chooseFabricationPackage: (SceneDocument.ConfigurationFabricationSelection) -> Void
    @State private var editingTable = false
    @State private var editingRules = false; @State private var selected: Set<CADID> = []
    @State private var draft: Draft?; @State private var originalDraft: Draft?
    @State private var draftError: String?; @State private var pendingAction: PendingAction?
    @FocusState private var nameFocused: Bool

    private var configurations: [ModelConfiguration] { document.productConfigurations }
    private var unit: LengthUnit { document.unit }
    private var limit: Int { ConfigurationComparison.maximumVariants }
    private var isBusy: Bool { document.isWorking || document.saving || document.fileFinalizing }
    private var hasUnlockedParameters: Bool {
        let manifest = document.part.package.manifest
        return document.documentParameters.contains { !manifest.isParameterLocked($0.name) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Product Configurations").font(.headline).accessibilityAddTraits(.isHeader)
            if editingRules {
                CompatibilityEditor(manifest: document.part.package.manifest, cancel: { editingRules = false }) { rules in
                    editingRules = false
                    document.updateConfigurationRules(rules)
                }
            } else if let binding = Binding($draft) {
                editForm(binding)
            } else {
                comparisonControls
                Button("Design Table…", systemImage: "tablecells") {
                    document.showCurrentProductGeometry()
                    editingTable = true
                }
                .disabled(isBusy || !hasUnlockedParameters)
                .sheet(isPresented: $editingTable) {
                    FamilyTable(manifest: document.part.package.manifest) {
                        document.updateDesignTable($0)
                    }
                }
                Button("Compatibility Rules (\(document.part.package.manifest.configurationRules.count))", systemImage: "checklist") {
                    document.showCurrentProductGeometry()
                    editingRules = true
                }
                .controlSize(.small)
                .disabled(isBusy || (document.documentParameters.count < 2 && document.part.package.manifest.configurationRules.isEmpty))
                comparisonList
                if !configurations.isEmpty { archiveControls }
                if let id = document.productConfigurationPreviewID, let configuration = configurations.first(where: { $0.id == id }) {
                    HStack {
                        Label(configuration.name, systemImage: "eye").lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Show Current", action: document.showCurrentProductGeometry)
                    }.font(.caption).controlSize(.small)
                    fabricationControls
                }
                if let error = document.error { ErrorBanner(message: error) }
                footer
            }
        }
        .padding(14)
        .onChange(of: configurations) { old, updated in
            selected.formIntersection(updated.map(\.id))
            let oldIDs = Set(old.map(\.id))
            for added in updated where !oldIDs.contains(added.id) && selected.count < limit {
                selected.insert(added.id)
            }
            closeDraft()
        }
        .confirmationDialog(pendingAction?.title ?? "Product Configurations", isPresented: .isPresent($pendingAction),
                            titleVisibility: .visible, presenting: pendingAction) { action in
            switch action {
            case .recapture(let c): Button("Recapture Current") { document.captureProductConfiguration(name: c.name, replacing: c.id) }
            case .delete(let c): Button("Delete", role: .destructive) { document.removeProductConfiguration(c.id) }
            }
        }
    }

    private var comparisonControls: some View {
        HStack(spacing: 8) {
            Button("Save Current…", systemImage: "plus") { openDraft(Draft(name: availableName())) }
                .disabled(isBusy || !hasUnlockedParameters || configurations.count >= ModelConfiguration.maximumCount)
                .help("Capture the current document parameter expressions")
            Spacer(minLength: 4)
            if !configurations.isEmpty {
                Text("\(selected.count) of \(limit)").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                Button("Compare") { document.compareProductConfigurations(configurations.map(\.id).filter { selected.contains($0) }) }
                    .disabled(isBusy || selected.isEmpty)
            }
        }.controlSize(.small)
    }

    private var comparisonList: some View {
        let rows = document.productConfigurationComparison?.rows ?? []
        return ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                if configurations.isEmpty {
                    Text(hasUnlockedParameters ? "Save the current parameter expressions to create your first configuration."
                         : "Add or unlock a document parameter to save a configuration.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ForEach(configurations) { configuration in
                    configurationRow(configuration, result: rows.first { $0.id == configuration.id })
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var archiveControls: some View {
        let comparison = document.productConfigurationComparison
        let comparisonMatchesSelection = comparison.map { Set($0.rows.map(\.id)) == selected } ?? false
        return VStack(alignment: .leading, spacing: 4) {
            Button("Export Drawings & BOMs…", systemImage: "doc.on.doc") {
                guard let comparison else { return }
                let stem = document.url?.deletingPathExtension().lastPathComponent ?? "Assembly"
                guard let url = MacCadSavePanel.choose(name: stem + " Drawings.zip", types: [.zip],
                    title: "Export Configuration Drawings and Parts Lists", allowsOther: false) else { return }
                document.exportConfigurationDrawings(to: url, comparisonID: comparison.id,
                    replacingExisting: FileManager.default.fileExists(atPath: url.path))
            }
            .disabled(!document.canExportConfigurationSTLArchive || !comparisonMatchesSelection)
            .help("Export an assembly PDF and a parts list CSV for each compared configuration")
            Button("Export STL Archive…", systemImage: "archivebox") {
                if let comparison { chooseSTLArchive(comparison.id) }
            }
            .disabled(!document.canExportConfigurationSTLArchive || !comparisonMatchesSelection)
            .help("Export a binary STL for each solid in the selected configurations, plus the configuration manifest")
            if let path = document.exportedName, URL(fileURLWithPath: path).pathExtension.lowercased() == "zip" {
                Label("Exported \(URL(fileURLWithPath: path).lastPathComponent)", systemImage: "checkmark.circle")
                    .font(.caption).lineLimit(1).help(path)
            }
        }.controlSize(.small)
    }

    private var fabricationControls: some View {
        let bodies = document.configurationFabricationBodies
        let nameCounts = Dictionary(grouping: bodies, by: \.name).mapValues(\.count)
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text("Fabrication Package").font(.caption.weight(.semibold))
            if bodies.isEmpty {
                Text("The package needs a successful rebuild with 1–\(ConfigurationFabricationPackage.maximumBodies) solid bodies.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Picker("Drawing Body", selection: Binding(get: { document.configurationFabricationDrawingBodyID },
                                                          set: { @MainActor in document.selectConfigurationFabricationDrawingBody($0) })) {
                    Text("Choose a body").tag(nil as CADID?)
                    ForEach(Array(bodies.enumerated()), id: \.element.id) { index, body in
                        let name = (nameCounts[body.name] ?? 0) > 1 ? "\(body.name) · Body \(index + 1)" : body.name
                        Text(name).tag(Optional(body.id))
                    }
                }.disabled(isBusy)
                Button("Export Fabrication Package…", systemImage: "archivebox") {
                    if let selection = document.configurationFabricationSelection { chooseFabricationPackage(selection) }
                }
                .disabled(!document.canExportConfigurationFabricationPackage)
                .help("Export this variant’s editable model, verified STEP and separate STLs, parts list, and a middle-Z SVG drawing of the selected body")
            }
        }.controlSize(.small)
    }

    private func configurationRow(_ configuration: ModelConfiguration, result: ConfigurationComparison.Row?) -> some View {
        let isPreviewed = document.productConfigurationPreviewID == configuration.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Toggle(configuration.name, isOn: Binding(get: { selected.contains(configuration.id) }, set: { value in
                    if value && selected.count < limit { selected.insert(configuration.id) }
                    if !value { selected.remove(configuration.id) }
                    document.clearProductConfigurationComparison()
                }))
                .toggleStyle(.checkbox).lineLimit(2).disabled(isBusy || !selected.contains(configuration.id) && selected.count >= limit)
                .help("Include \(configuration.name) in the comparison")
                Spacer(minLength: 3)
                if let result, result.result != nil, result.error == nil {
                    Button(isPreviewed ? "Previewing" : "Preview") { document.previewProductConfiguration(configuration.id) }
                        .disabled(isPreviewed || isBusy).controlSize(.small)
                }
                Menu {
                    Button("Edit…") { openDraft(Draft(configuration, manifest: document.part.package.manifest)) }
                    Button("Recapture Current…") {
                        document.showCurrentProductGeometry(); pendingAction = .recapture(configuration)
                    }
                        .disabled(!hasUnlockedParameters)
                    Divider()
                    Button("Delete…", role: .destructive) { pendingAction = .delete(configuration) }
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("Actions for \(configuration.name)")
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().disabled(isBusy)
            }
            if let result {
                if let message = result.error {
                    Label(message, systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                } else {
                    let bodies = result.bodies
                    Text("\(bodies.count) \(bodies.count == 1 ? "body" : "bodies") · \(unit.formatVolume(bodies.reduce(0.0) { $0 + $1.volume }))")
                        .font(.caption).monospacedDigit()
                    if let size = boundsSize(bodies) {
                        LabeledContent("Overall Size", value: dimensions(size)).font(.caption).monospacedDigit()
                    }
                    if !bodies.isEmpty {
                        DisclosureGroup("Body Details") {
                            ForEach(bodies, id: \.id) { body in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(body.name).fontWeight(.medium)
                                    Text("\(dimensions(body.maximum - body.minimum)) · \(unit.formatVolume(body.volume))")
                                        .foregroundStyle(.secondary).monospacedDigit()
                                }.padding(.vertical, 2).frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }.font(.caption)
                    }
                }
            }
            Divider()
        }
    }

    private var footer: some View {
        HStack {
            Button("Cancel", action: document.cancelProductConfigurations).keyboardShortcut(.cancelAction)
            Spacer(minLength: 5)
            if isBusy { ProgressView().controlSize(.small) }
            Button("Apply", action: document.applyProductConfiguration)
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!document.canApplyProductConfiguration)
        }.controlSize(.small)
    }

    private func editForm(_ binding: Binding<Draft>) -> some View {
        let item = binding.wrappedValue
        return VStack(alignment: .leading, spacing: 9) {
            Text(item.id == nil ? "Save Current Configuration" : "Edit Configuration").font(.subheadline.weight(.medium))
            LabeledContent("Name") {
                TextField("Configuration name", text: binding.name).focused($nameFocused)
                    .onSubmit { submitDraft(binding.wrappedValue) }
            }.defaultFocus($nameFocused, true)
            if item.id != nil {
                ScrollView {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Parameter Overrides").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        ForEach(binding.overrides) { override in overrideRow(override) }
                        if item.overrides.contains(where: { !$0.canEdit }) {
                            Text("Recapture from the current model to replace locked or unavailable overrides.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else { Spacer(minLength: 0) }
            if let error = draftError ?? document.error { ErrorBanner(message: error) }
            HStack {
                Button("Cancel", action: closeDraft).keyboardShortcut(.cancelAction).disabled(isBusy)
                Spacer(minLength: 5)
                if isBusy { ProgressView().controlSize(.small) }
                Button(item.id == nil ? "Save" : "Save Changes") { submitDraft(item) }
                    .buttonStyle(.borderedProminent).disabled(isBusy || item.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        || item.id != nil && item == originalDraft)
            }.controlSize(.small)
        }.onChange(of: item) { draftError = nil }
    }

    private func overrideRow(_ binding: Binding<OverrideDraft>) -> some View {
        let row = binding.wrappedValue
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 5) {
                Text(row.name).fontWeight(.medium)
                if let kind = row.kind { Text(kind.rawValue.capitalized).foregroundStyle(.secondary) }
                if row.locked { Image(systemName: "lock").accessibilityLabel("Locked") }
                if row.kind == nil { Text("Unavailable").foregroundStyle(.secondary) }
            }
            TextField("Override expression", text: binding.text)
                .disabled(isBusy || !row.canEdit).accessibilityLabel("Override expression for \(row.name)")
            Divider()
        }
    }

    private func openDraft(_ draft: Draft) {
        document.showCurrentProductGeometry()
        self.draft = draft; originalDraft = draft; draftError = nil
    }

    private func closeDraft() { draft = nil; originalDraft = nil; draftError = nil }

    private func submitDraft(_ item: Draft) {
        guard !isBusy else { return }
        let name = item.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        if let id = item.id {
            guard item != originalDraft else { return }
            do {
                var overrides: [CADID: ParameterFormula] = [:]
                for row in item.overrides where row.canEdit && row.text != row.original.localized() {
                    let formula = try row.formula(unit: unit)
                    if formula != row.original { overrides[row.id] = formula }
                }
                if overrides.isEmpty, name == originalDraft?.name { closeDraft(); return }
                document.editProductConfiguration(id, name: name, overriding: overrides)
            } catch { draftError = error.localizedDescription }
        } else {
            document.captureProductConfiguration(name: name)
        }
    }

    private func availableName() -> String {
        let names = Set(configurations.map { $0.name.lowercased() })
        var index = 1
        while names.contains("configuration \(index)") { index += 1 }
        return "Configuration \(index)"
    }

    private func boundsSize(_ bodies: [ConfigurationBody]) -> SIMD3<Double>? {
        guard let first = bodies.first else { return nil }
        let minimum = bodies.dropFirst().reduce(first.minimum) { simd_min($0, $1.minimum) }
        let maximum = bodies.dropFirst().reduce(first.maximum) { simd_max($0, $1.maximum) }
        return maximum - minimum
    }

    private func dimensions(_ size: SIMD3<Double>) -> String {
        [size.x, size.y, size.z].map { Dimensions.format($0, unit: unit) }.joined(separator: " × ") + " " + unit.rawValue
    }
}

private struct CompatibilityEditor: View {
    struct Row: Identifiable { let id = UUID(); var left, right: CADID; var relation: ConfigurationRule.Relation }
    let manifest: PartManifest; let cancel: () -> Void; let apply: ([ConfigurationRule]) -> Void
    @State private var rows: [Row]

    init(manifest: PartManifest, cancel: @escaping () -> Void, apply: @escaping ([ConfigurationRule]) -> Void) {
        self.manifest = manifest; self.cancel = cancel; self.apply = apply
        _rows = State(initialValue: manifest.configurationRules.map { Row(left: $0.left, right: $0.right, relation: $0.relation) })
    }

    private var ids: [CADID] { (manifest.parameters ?? []).compactMap { manifest.parameterIdentity(named: $0.name) } }

    private var preview: Result<PartManifest, Error> {
        Result {
            var next = manifest
            try next.setConfigurationRules(rows.map { try ConfigurationRule(left: $0.left, relation: $0.relation, right: $0.right) })
            return next
        }
    }

    private func parameter(_ title: String, _ value: Binding<CADID>) -> some View {
        Picker(title, selection: value) {
            if manifest.parameterName(for: value.wrappedValue) == nil { Text("Deleted parameter").tag(value.wrappedValue) }
            ForEach(ids, id: \.self) { id in Text(manifest.parameterName(for: id) ?? "Missing").tag(id) }
        }.labelsHidden().accessibilityLabel(title)
    }

    var body: some View {
        let result = preview
        VStack(alignment: .leading, spacing: 10) {
            Text("Compatibility Rules").font(.headline)
            Text("Each configuration must pass before use. Requires and excludes use Number options with 0 for off and 1 for on.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(alignment: .leading, spacing: 9) {
                    ForEach($rows) { $row in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                parameter("Parameter", $row.left)
                                Button("Remove rule", systemImage: "minus.circle") {
                                    let id = row.id; rows.removeAll { $0.id == id }
                                }.labelStyle(.iconOnly).buttonStyle(.borderless)
                            }
                            CasePicker("Relationship", selection: $row.relation, label: \.label).labelsHidden()
                            parameter("Other parameter", $row.right)
                        }.padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
                    }
                    Button("Add Rule", systemImage: "plus") {
                        guard ids.count >= 2 else { return }
                        rows.append(Row(left: ids[0], right: ids[1], relation: .lessThan))
                    }.disabled(ids.count < 2 || rows.count >= PartManifest.maximumConfigurationRules)
                    Divider()
                    switch result {
                    case .failure(let error): ErrorBanner(message: error.localizedDescription)
                    case .success(let proposed):
                        Text("Option check").font(.headline)
                        ForEach(proposed.configurations) { variant in
                            let issue = diagnostic(variant, in: proposed)
                            Label(variant.name, systemImage: issue == nil ? "checkmark.circle" : "exclamationmark.triangle")
                                .foregroundStyle(issue == nil ? Color.primary : Color.orange)
                            if let issue { Text(issue).font(.caption).fixedSize(horizontal: false, vertical: true) }
                        }
                    }
                }
            }
            HStack {
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply Rules") {
                    if let proposed = try? result.get() { apply(proposed.configurationRules) }
                }.disabled((try? result.get()) == nil || (try? result.get().configurationRules) == manifest.configurationRules)
            }
        }.controlSize(.small)
    }

    private func diagnostic(_ variant: ModelConfiguration, in manifest: PartManifest) -> String? {
        var trial = manifest
        do { try trial.applyConfiguration(variant.id); return nil }
        catch { return error.localizedDescription }
    }
}

private struct FamilyTable: View {
    typealias Option = ModelConfiguration.Option
    struct Column: Hashable {
        let kind: Option.Kind
        let id: CADID
    }
    struct Row: Identifiable {
        let id = UUID()
        var saved: CADID?
        var name: String
        var formulas: [String: String]
        var units: [String: LengthUnit]
        var options: [Column: String]
        var number = ""
        var parent: CADID?
        var inherited = Set<CADID>()
        var properties = ""
    }
    let manifest: PartManifest
    let apply: ([DesignTableRow]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var rows: [Row]
    @State private var columns: [Column]
    @State private var error: String?
    @State private var kind = Option.Kind.feature
    @State private var query = ""
    private var parameters: [String] { (manifest.parameters ?? []).map(\.name).filter { !manifest.isParameterLocked($0) } }

    init(manifest: PartManifest, apply: @escaping ([DesignTableRow]) -> Void) {
        self.manifest = manifest; self.apply = apply
        var list: [Column] = []
        let drafts = manifest.configurations.map { configuration in
            var row = Row(saved: configuration.id, name: configuration.name, formulas: [:], units: [:], options: [:])
            row.number = configuration.partNumber ?? ""
            row.parent = configuration.family?.parentID
            row.inherited = Set(configuration.family?.inherited ?? [])
            row.properties = (configuration.properties ?? [:]).map { "\($0.key)=\($0.value)" }.sorted().joined(separator:"\n")
            for entry in configuration.overrides {
                if let name = manifest.parameterName(for: entry.parameterID),
                   let formula = try? entry.resolvedFormula(in: manifest) {
                    row.formulas[name] = formula.localized()
                    row.units[name] = formula.lengthUnit
                }
            }
            for option in configuration.choices {
                let col = Column(kind: option.kind, id: option.target)
                if !list.contains(col) { list.append(col) }
                row.options[col] = option.value
            }
            return row
        }
        _columns = State(initialValue: list)
        _rows = State(initialValue: drafts)
    }

    private func targets(_ kind: Option.Kind) -> [(id: CADID, name: String)] {
        switch kind {
        case .feature: manifest.features.map { ($0.id, $0.name) }
        case .component, .substitute: manifest.components.dropFirst().map { ($0.id, $0.name) }
        case .jointPosition: manifest.assemblyJoints.map { ($0.id, $0.name + ($0.kind.isAngular ? " (°)" : " (mm)")) }
        case .patternCount: manifest.features.filter { f in
            f.parameters.expressionFields.contains { $0.0 == .columns || $0.0 == .instances || $0.0 == .rows }
        }.map { ($0.id, $0.name) }
        case .density, .finish: manifest.bodies.map { ($0.id, $0.name) }
        }
    }

    private func addRow() {
        var row = Row(saved: nil, name: "Variant \(rows.count + 1)", formulas: [:], units: [:], options: [:])
        for p in manifest.parameters ?? [] {
            row.formulas[p.name] = p.formula.localized()
            row.units[p.name] = p.formula.lengthUnit
        }
        rows.append(row)
    }

    private func submit() {
        do {
            let changes = try rows.map { row in
                let values = try parameters.compactMap { name -> DesignTableRow.Cell? in
                    guard let text = row.formulas[name], let unit = row.units[name] else { return nil }
                    return .init(parameter: name, formula: try ParameterFormula(text, unit: unit))
                }
                let options = columns.compactMap { col -> Option? in
                    guard let value = row.options[col], !value.isEmpty else { return nil }
                    return Option(kind: col.kind, target: col.id, value: value)
                }
                var properties = [String:String]()
                for line in row.properties.split(separator:"\n") {
                    let pair = line.split(separator:"=",maxSplits:1).map { $0.trimmingCharacters(in:.whitespaces) }
                    guard pair.count == 2, properties.updateValue(pair[1], forKey:pair[0]) == nil else {
                        throw SketchError.invalid("Use one unique key=value per line in \(row.name).")
                    }
                }
                let family = ModelConfiguration.Family(parentID:row.parent, inherited:row.inherited.isEmpty ? nil : row.inherited.sorted(),
                    partNumber:row.number.isEmpty ? nil : row.number, properties:properties.isEmpty ? nil : properties)
                return DesignTableRow(configurationID: row.saved, name: row.name, values: values, options: options, family:family)
            }
            var trial = manifest
            try trial.updateDesignTable(changes)
            apply(changes)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }

    @ViewBuilder private func option(_ col: Column, value: Binding<String>) -> some View {
        if col.kind == .density { TextField("kg/m³", text: value) }
        else if col.kind == .jointPosition { TextField("Position", text: value) }
        else if col.kind == .patternCount { TextField("Count", text: value) }
        else {
            Picker("", selection: value) {
                Text("Keep current").tag("")
                if col.kind == .finish {
                    ForEach(BodyAppearancePreset.allCases, id: \.self) { Text($0.rawValue).tag($0.rawValue) }
                } else {
                    if col.kind == .substitute {
                        ForEach(manifest.components.dropFirst().filter { $0.id != col.id }) { c in
                            Text(c.name).tag(c.id.description)
                        }
                    } else {
                    ForEach((manifest.parameters ?? []).filter { $0.kind == .number }, id: \.name) { p in
                        if let id = manifest.parameterIdentity(named:p.name) { Text("If " + p.name).tag("if:" + id.description) }
                    }
                    Text("Enabled").tag("on")
                    Text("Suppressed").tag("off")
                    }
                }
            }.labelsHidden()
        }
    }

    private func familyCells(_ binding: Binding<Row>) -> some View {
        let row = binding.wrappedValue
        return Group {
            TextField("Part number", text: binding.number).frame(width: 126)
            Picker("Derived from", selection: Binding(get: { row.parent }, set: { id in
                binding.parent.wrappedValue = id
                let cells = manifest.configurations.first(where: { $0.id == id })?.overrides.map(\.id) ?? []
                let own = Set(row.formulas.keys.compactMap { manifest.parameterIdentity(named:$0) })
                binding.inherited.wrappedValue = own.intersection(cells)
            })) {
                Text("Independent").tag(CADID?.none)
                ForEach(manifest.configurations.filter { $0.id != row.saved }) { p in Text(p.name).tag(Optional(p.id)) }
            }.labelsHidden().frame(width: 136)
            TextField("key=value",text:binding.properties,axis:.vertical).lineLimit(1...4).frame(width:145)
                .help("Custom properties, one key=value per line")
        }
    }

    private func formulaCell(_ binding: Binding<Row>, _ name: String) -> some View {
        let row = binding.wrappedValue
        let id = manifest.parameterIdentity(named:name)
        let linked = id.map(row.inherited.contains) ?? false
        return HStack(spacing: 4) {
            if let id, row.parent != nil {
                Button {
                    if linked { binding.wrappedValue.inherited.remove(id) }
                    else { binding.wrappedValue.inherited.insert(id) }
                } label: { Image(systemName: linked ? "link" : "link.badge.plus") }
                    .buttonStyle(.borderless).help(linked ? "Override this cell" : "Inherit from parent")
            }
            if linked { Text("Inherited").foregroundStyle(.secondary) }
            else {
                TextField("Unbound",text:Binding(get:{ binding.wrappedValue.formulas[name] ?? "" },
                    set:{ binding.wrappedValue.formulas[name] = $0 })).disabled(row.units[name] == nil)
            }
        }.frame(width:138,alignment:.leading)
    }

    private var grid: some View {
        ScrollView([.vertical, .horizontal]) {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 8) {
                GridRow {
                    Text("Configuration").frame(width: 165, alignment: .leading)
                    Text("Part number")
                    Text("Derived from")
                    Text("Properties")
                    ForEach(parameters, id: \.self) { Text($0).frame(width: 138, alignment: .leading) }
                    ForEach(columns, id: \.self) { col in
                        VStack(alignment: .leading) {
                            Text(col.kind.rawValue.capitalized).foregroundStyle(.secondary)
                            Text(targets(col.kind).first { $0.id == col.id }?.name ?? "Missing target")
                        }.frame(width: 158, alignment: .leading).lineLimit(1).help(col.id.description)
                    }
                }.font(.caption.weight(.semibold))
                Divider()
                ForEach($rows) { $row in
                    GridRow {
                        TextField("Name", text: $row.name).frame(width: 165)
                        familyCells($row)
                        ForEach(parameters, id: \.self) { name in formulaCell($row,name) }
                        ForEach(columns, id: \.self) { col in
                            option(col, value: Binding(get: { row.options[col] ?? "" }, set: { row.options[col] = $0 })).frame(width: 158)
                        }
                        if row.saved == nil {
                            Button("Remove", systemImage: "minus.circle") { rows.removeAll { $0.id == row.id } }.labelStyle(.iconOnly)
                        }
                    }.monospacedDigit()
                }
            }.padding(12)
        }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 10))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Design Table", systemImage: "tablecells").font(.title2.weight(.semibold))
            Text("Edit formulas and options together. Compare the saved rows to rebuild their geometry.").foregroundStyle(.secondary)
            HStack {
                Button("Add Row", systemImage: "plus", action: addRow).disabled(rows.count >= ModelConfiguration.maximumCount)
                Spacer()
                Picker("Column", selection: $kind) {
                    ForEach(Option.Kind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.fixedSize()
                TextField("Find by name", text: $query).frame(width: 140)
                Menu("Add Column") {
                    ForEach(Array(targets(kind).filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }.prefix(60)), id: \.id) { item in
                        let col = Column(kind: kind, id: item.id)
                        Button(item.name + " · " + item.id.description.prefix(6)) { columns.append(col) }.disabled(columns.contains(col))
                    }
                }.fixedSize()
            }
            grid
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Text("Blank options inherit from the parent or keep the current model value.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save Table", action: submit).keyboardShortcut(.defaultAction).disabled(rows.isEmpty)
            }
        }.padding(22).frame(minWidth: 760, idealWidth: 860, minHeight: 360, idealHeight: 480)
        .onAppear { if rows.isEmpty { addRow() } }
    }
}
