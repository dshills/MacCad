import MacCadCore
import MacCadSketch
import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var document: SceneDocument
    let openSTEP: () -> Void
    let exportSTEP: () -> Void
    let exportSTL: () -> Void
    @StateObject private var tools = SketchTools()
    @State private var plane = DatumPlane.xy
    @State private var featureName = ""
    @State private var bodyName = ""
    @State private var subshape = SceneDocument.Pick.Kind.edge
    @State private var addSelection = false
    @Environment(\.colorSchemeContrast) private var contrast

    private var inspectorBackground: some ShapeStyle {
        contrast == .increased ? AnyShapeStyle(.background) : AnyShapeStyle(.regularMaterial)
    }

    var body: some View {
        VStack(spacing: 0) {
            actions
            Divider()
            HSplitView {
                navigator.frame(minWidth: 170, idealWidth: 200, maxWidth: 260)
                ZStack(alignment: .bottomLeading) {
                    if let sketch = document.sketch {
                        SketchCanvas(document: document, tools: tools, session: sketch).id(sketch.id)
                    } else {
                        MetalViewport(document: document)
                    }
                    if document.isWorking || document.isExporting || document.saving {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(document.saving ? "Saving document…" : document.isExporting ? "Exporting geometry…" : "Preparing geometry…")
                            if document.isExporting { Button("Cancel Export", action: document.cancelExport) }
                            if document.isWorking && !document.fileFinalizing { Button("Cancel", action: document.cancelEditing) }
                        }
                        .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(14)
                    }
                }
                .frame(minWidth: 365, maxWidth: .infinity, maxHeight: .infinity)
                inspector
                    .frame(minWidth: 220, idealWidth: 280, maxWidth: 405)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background(inspectorBackground)
            }
        }
        .onChange(of: document.sketch?.id) { _, _ in
            tools.choose(.select)
            tools.selection = []
        }
        .onChange(of: document.selectedRecord?.name, initial: true) { _, name in featureName = name ?? "" }
        .onChange(of: document.selectedBodyName, initial: true) { _, name in bodyName = name ?? "" }
        .onChange(of: document.selectedFeature) { _, _ in featureName = document.selectedRecord?.name ?? "" }
        .onChange(of: document.error) { _, error in
            if let error { AccessibilityNotification.Announcement("Error. " + error).post() }
        }
        .onChange(of: document.preview != nil) { _, preview in
            if preview { AccessibilityNotification.Announcement("Preview ready. Apply or cancel.").post() }
        }
    }

    private var actions: some View {
        HStack(spacing: 9) {
            if document.sketch != nil {
                ForEach(SketchTools.Tool.allCases, id: \.self) { tool in
                    Button { tools.choose(tool) } label: { Text(tool.rawValue) }
                        .tint(tools.tool == tool ? Color.accentColor : nil)
                        .accessibilityAddTraits(tools.tool == tool ? [.isSelected] : [])
                }
                Spacer()
                Text("Click to draw · Shift-click to select points · Drag to move")
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                Picker("Datum", selection: $plane) {
                    ForEach(DatumPlane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Sketch datum plane").disabled(document.editing)
                Button { document.beginSketch(plane: plane) } label: { Label("Sketch", systemImage: "pencil") }
                    .disabled(document.editing)
                Button("Sketch on Face") { document.beginSketch(onFace: true) }
                    .disabled(document.editing || document.picks.last?.kind != .face)
                Divider().frame(height: 18)
                Button("Extrude") { document.beginCommand(.extrude) }.disabled(!document.canBegin(.extrude))
                Menu("Model") {
                    ForEach(ModelCommand.Kind.allCases.filter { $0 != .extrude }, id: \.self) { kind in
                        Button(kind.rawValue) { document.beginCommand(kind) }.disabled(!document.canBegin(kind))
                    }
                }.fixedSize()
                Spacer()
                Button(action: document.undo) { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!document.canUndo).accessibilityLabel("Undo").help("Undo")
                Button(action: document.redo) { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!document.canRedo).accessibilityLabel("Redo").help("Redo")
                Picker("Projection", selection: $document.camera.projection) {
                    ForEach(Camera.Projection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Projection")
                Button("Fit", action: document.fit)
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var navigator: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text("Features").font(.headline).accessibilityAddTraits(.isHeader)
                if document.part.package.manifest.features.isEmpty {
                    Text("Start a sketch on a datum plane.").foregroundStyle(.secondary).font(.caption)
                }
                ForEach(document.part.package.manifest.features) { feature in
                    HStack(spacing: 5) {
                        Button {
                            document.selectedFeature = feature.id
                        } label: {
                            Label(feature.name, systemImage: document.selectedFeature == feature.id ? "checkmark.circle.fill" : icon(for: feature))
                                .foregroundStyle(selectionColor(document.selectedFeature == feature.id))
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderless).disabled(document.editing)
                        .accessibilityLabel("\(feature.name), \(document.part.states[feature.id]?.title ?? "Pending")")
                        .accessibilityAddTraits(document.selectedFeature == feature.id ? .isSelected : [])
                        Spacer(minLength: 0)
                        if case .sketch = feature.parameters {
                            Button { document.toggleSketchVisibility(feature.id) } label: {
                                Image(systemName: document.part.sketchVisible(feature.id) ? "eye" : "eye.slash")
                            }.buttonStyle(.borderless).disabled(document.editing).accessibilityLabel((document.part.sketchVisible(feature.id) ? "Hide " : "Show ") + feature.name)
                        }
                    }
                    if let state = document.part.states[feature.id], state != .valid {
                        Label(state.title, systemImage: state == .suppressed ? "minus.circle" : "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                            .accessibilityHidden(true)
                    }
                }
                Divider()
                Text("Bodies").font(.headline).accessibilityAddTraits(.isHeader)
                if document.part.bodies.isEmpty {
                    Text(document.entry?.name ?? "No bodies").foregroundStyle(.secondary)
                }
                ForEach(document.part.bodies) { body in
                    let record = document.part.package.manifest.bodies.first { $0.id == body.id }
                    HStack {
                        Button { document.selectBody(body.id) } label: {
                            Label(record?.name ?? "Body", systemImage: document.selectedBody == body.id ? "checkmark.circle.fill" : "cube")
                                .foregroundStyle(selectionColor(document.selectedBody == body.id))
                        }.buttonStyle(.borderless)
                            .accessibilityLabel("\(record?.name ?? "Body"), \(record?.visible == false ? "hidden" : "visible")")
                            .accessibilityAddTraits(document.selectedBody == body.id ? .isSelected : [])
                        Spacer()
                        Button { document.toggleBodyVisibility(body.id) } label: {
                            if record?.visible == false, contrast == .increased {
                                Label("Hidden", systemImage: "eye.slash").font(.caption)
                            } else {
                                Image(systemName: record?.visible == false ? "eye.slash" : "eye")
                            }
                        }.buttonStyle(.borderless).disabled(document.editing).accessibilityLabel((record?.visible == false ? "Show " : "Hide ") + (record?.name ?? "Body"))
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(inspectorBackground)
    }

    @ViewBuilder private var inspector: some View {
        if !document.importIssues.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("Partial STEP Import", systemImage: "exclamationmark.triangle").font(.headline)
                Text("\(document.validImportCount) valid solids · \(document.importIssues.count) skipped items")
                ScrollView {
                    ForEach(Array(document.importIssues.enumerated()), id: \.offset) { _, issue in
                        Text(issue).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.frame(maxHeight: 220)
                HStack {
                    Button("Cancel") { document.resolveImport(accept: false) }.keyboardShortcut(.cancelAction)
                    Button("Import Valid Bodies") { document.resolveImport(accept: true) }.buttonStyle(.borderedProminent)
                }
            }.padding(14)
        } else if let candidate = document.confirmation {
            VStack(alignment: .leading, spacing: 12) {
                Label("Downstream Features", systemImage: "exclamationmark.triangle").font(.headline)
                Text("Review the affected features before keeping this change.")
                ForEach(Array(candidate.downstreamProblems.enumerated()), id: \.offset) { _, problem in
                    Text(problem).foregroundStyle(.orange)
                }
                HStack {
                    Button("Cancel Change", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                    Button("Keep Edit", action: document.keepChange).buttonStyle(.borderedProminent)
                }
            }.padding(14)
        } else if let session = document.sketch {
            SketchInspector(document: document, tools: tools, session: session).id(session.id)
        } else if let command = document.command {
            modeling(command)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let feature = document.selectedRecord { featureInspector(feature) }
                    if let id = document.selectedBody, let version = document.part.active[id], let body = document.part.versions[version] {
                        bodyInspector(body)
                    }
                    properties
                    if let error = document.error { errorLabel(error) }
                    if let status = document.recoveryStatus { Label(status, systemImage: "clock.arrow.circlepath").font(.caption) }
                    if let filename = document.exportedName { Label("Exported \(filename)", systemImage: "checkmark.circle").font(.caption) }
                }
                .padding(14)
            }
        }
    }

    private func featureInspector(_ feature: Feature) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(feature.name).font(.headline)
            if let state = document.part.states[feature.id], let message = state.message {
                Label(message, systemImage: "exclamationmark.link").foregroundStyle(.orange)
            }
            if case .importSTEP = feature.parameters {} else {
                let blocked = document.part.states[feature.id]?.title == "Blocked"
                Button(blocked ? "Replace Reference" : "Edit Feature", action: document.editSelected)
                    .buttonStyle(.borderedProminent)
            }
            TextField("Feature name", text: $featureName).onSubmit { document.renameSelected(featureName) }
            HStack {
                Button(feature.enabled ? "Suppress" : "Unsuppress", action: document.toggleSuppressed)
                Button("Delete", role: .destructive, action: document.deleteSelected)
            }
            Divider()
        }
    }

    private func modeling(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(command.kind.rawValue).font(.headline)
                .accessibilityAddTraits(.isHeader)
            if command.kind.usesProfile {
                Picker("Profile", selection: field(command, \.profile)) {
                    Text("Select a sketch").tag(nil as CADID?)
                    ForEach(document.part.package.manifest.features.filter { document.part.sketches[$0.id] != nil }) {
                        Text($0.name).tag(Optional($0.id))
                    }
                }.onChange(of: command.profile) { _, id in
                    let axis = document.axes(in: id).first?.id
                    document.changeCommand { $0.axis = axis }
                }
                if command.kind != .cut {
                    Picker("Result", selection: field(command, \.mode)) {
                        ForEach(ExtrudeParameters.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                if command.kind == .revolve {
                    Picker("Construction axis", selection: field(command, \.axis)) {
                        Text("Select a line").tag(nil as CADID?)
                        ForEach(Array(document.axes(in: command.profile).enumerated()), id: \.element.id) { index, axis in
                            Text("Construction line \(index + 1)").tag(Optional(axis.id))
                        }
                    }
                } else {
                    Picker("Direction", selection: field(command, \.direction)) {
                        ForEach(ExtrudeParameters.Direction.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                    }
                }
            }
            if command.needsTarget {
                Picker("Target", selection: field(command, \.target)) {
                    Text("Select a body").tag(nil as BodyVersion?)
                    bodyOptions(including: command.target)
                }.onChange(of: command.target) { _, value in
                    document.changeCommand {
                        $0.edges = []
                        if $0.tool?.bodyId == value?.bodyId { $0.tool = nil }
                    }
                }
            }
            if command.kind.usesEdges, let target = command.target, let body = document.part.versions[target] {
                Text("Select edges in the viewport or list.").font(.caption).foregroundStyle(.secondary)
                edgeList(body: body, command: command)
            }
            if command.kind == .boolean {
                Picker("Operation", selection: field(command, \.operation)) {
                    ForEach(BooleanOperation.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                Picker("Tool", selection: field(command, \.tool)) {
                    Text("Select a body").tag(nil as BodyVersion?)
                    bodyOptions(including: command.tool, excluding: command.target?.bodyId)
                }
                Text("The tool is consumed when you apply the operation.").font(.caption).foregroundStyle(.secondary)
            } else if command.kind == .transform {
                transformFields(command)
            } else {
                LabeledContent(command.amountLabel) {
                    ModelDimensionField(label: "\(command.kind.rawValue) \(command.amountLabel.lowercased())",
                                        value: field(command, \.amount), submit: document.previewCommand,
                                        cancel: document.cancelEditing)
                        .id(command.id)
                        .frame(height: 23)
                }
            }
            if let error = document.error { errorLabel(error) }
            if document.preview != nil {
                Label("Preview · Changes are uncommitted", systemImage: "eye")
                    .foregroundStyle(contrast == .increased ? Color.primary : Color.orange)
                geometrySummary
            }
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                if document.preview != nil {
                    Button("Apply", action: document.applyPreview).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                } else {
                    Button("Preview", action: document.previewCommand).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(document.isWorking)
                }
            }
        }
        .padding(14)
    }

    private func field<Value>(_ command: ModelCommand, _ path: WritableKeyPath<ModelCommand, Value>) -> Binding<Value> {
        Binding(get: { command[keyPath: path] }, set: { value in document.changeCommand { $0[keyPath: path] = value } })
    }

    private func bodyOptions(including version: BodyVersion?, excluding excluded: CADID? = nil) -> some View {
        let bodies = document.part.bodies.filter { $0.id != excluded && ($0.id != version?.bodyId || $0.version == version) }
        let historical = version.flatMap { saved in bodies.contains(where: { $0.version == saved }) ? nil : document.part.versions[saved] }
        return ForEach(bodies + (historical.map { [$0] } ?? []), id: \.version) { body in
            let record = document.part.package.manifest.bodies.first { $0.id == body.id }
            Text((record?.name ?? "Body") + (record?.visible == false ? " (hidden)" : "")).tag(Optional(body.version))
        }
    }

    private func transformFields(_ command: ModelCommand) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text("Axis")
                Text("Rotation (°)")
                Text("Move (\(document.unit.rawValue))")
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(0..<3) { index in
                let axis = ["X", "Y", "Z"][index]
                GridRow {
                    Text(axis)
                    TextField("Rotate \(axis)", text: field(command, \ModelCommand.rotation[index])).labelsHidden()
                        .accessibilityLabel("Rotate \(axis) in degrees")
                    TextField("Move \(axis)", text: field(command, \ModelCommand.translation[index])).labelsHidden()
                        .accessibilityLabel("Move \(axis) in \(document.unit.rawValue)")
                }
            }
        }
    }

    private func edgeList(body: EvaluatedBody, command: ModelCommand) -> some View {
        let mesh = body.scene.mesh
        return ScrollView {
            ForEach(mesh.edges, id: \.key) { edge in
                if let key = mesh.edgeReferences[edge.key] {
                    Button {
                        document.changeCommand { value in
                            if let i = value.edges.firstIndex(of: key) { value.edges.remove(at: i) }
                            else { value.edges.append(key) }
                        }
                    } label: {
                        Label("Edge \(edge.key)", systemImage: command.edges.contains(key) ? "checkmark.square" : "square")
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.borderless)
                        .accessibilityAddTraits(command.edges.contains(key) ? .isSelected : [])
                } else {
                    Label("Edge \(edge.key) · Ambiguous", systemImage: "exclamationmark.link")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxHeight: 160)
    }

    private func bodyInspector(_ body: EvaluatedBody) -> some View {
        let mesh = body.scene.mesh
        let items = switch subshape {
        case .edge: mesh.edgeReferences
        case .face: mesh.faceReferences
        case .vertex: mesh.vertexReferences
        }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Body name", text: $bodyName).onSubmit { document.renameBody(body.id, to: bodyName) }
                Button("Rename") { document.renameBody(body.id, to: bodyName) }
            }
            DisclosureGroup("Subshape Selection") {
                Picker("Type", selection: $subshape) {
                    ForEach(SceneDocument.Pick.Kind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                Toggle("Add to selection", isOn: $addSelection)
                ScrollView {
                    ForEach(items.keys.sorted(), id: \.self) { index in
                        if let key = items[index] {
                            let pick = SceneDocument.Pick(kind: subshape, version: body.version, key: key)
                            Button {
                                document.select(pick, additive: addSelection, generation: document.viewportGeneration)
                            } label: {
                                Label("\(subshape.rawValue) \(index)",
                                      systemImage: document.picks.contains(pick) ? "checkmark.square" : "square")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.borderless)
                                .accessibilityAddTraits(document.picks.contains(pick) ? .isSelected : [])
                        }
                    }
                }.frame(maxHeight: 140)
            }
            Button("Measure", action: document.measure)
            if let result = document.measurement { Text(result).accessibilityIdentifier("measurement-result") }
        }
    }

    private func selectionColor(_ selected: Bool) -> Color {
        selected && contrast != .increased ? .accentColor : .primary
    }

    private func errorLabel(_ message: String) -> some View {
        Label("Error: " + message, systemImage: "exclamationmark.circle.fill")
            .foregroundStyle(contrast == .increased ? Color.primary : Color.red)
            .accessibilityIdentifier("command-error")
    }

    @ViewBuilder private var geometrySummary: some View {
        Text("Geometry").font(.headline)
        if let p = (document.selectedScene ?? document.entry?.scene)?.properties {
            let length = p.maximum - p.minimum
            let unit = document.unit
            let volume = p.volume / pow(unit.multiplier, 3)
            LabeledContent("Solids", value: p.solidCount.formatted())
            LabeledContent("Volume", value: "\(volume.formatted(.number.precision(.fractionLength(0...3)))) \(unit.rawValue)³")
                .accessibilityIdentifier("solid-volume")
            LabeledContent("Width", value: dimension(length.x))
            LabeledContent("Depth", value: dimension(length.y))
            LabeledContent("Height", value: dimension(length.z))
        }
    }

    @ViewBuilder private var properties: some View {
        geometrySummary
        Picker("Units", selection: Binding(get: { document.unit }, set: { document.setUnits($0) })) {
            ForEach(LengthUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.disabled(document.editing)
        Divider()
        HStack {
            Button("Open STEP", action: openSTEP)
            Menu("Export") {
                Button("STEP…", action: exportSTEP)
                Button("STL…", action: exportSTL)
            }.disabled(document.entry == nil || document.editing || document.isExporting)
        }
        Text("OCCT \(document.geometry.version)").font(.caption).foregroundStyle(.secondary)
    }

    private func dimension(_ millimeters: Double) -> String {
        "\(Dimensions.format(millimeters, unit: document.unit)) \(document.unit.rawValue)"
    }

    private func icon(for feature: Feature) -> String {
        switch feature.parameters {
        case .sketch: return "pencil.and.outline"
        case .extrude(let p): return p.mode == .cut ? "scissors" : "cube"
        case .revolve: return "arrow.trianglehead.clockwise.rotate.90"
        case .boolean: return "square.on.square"
        case .chamfer: return "triangle"
        case .transform: return "move.3d"
        case .fillet: return "link"
        case .importSTEP: return "square.and.arrow.down"
        }
    }
}
