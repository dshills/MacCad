import MacCadCore
import MacCadSketch
import SwiftUI

struct WorkspaceView: View {
    @ObservedObject var document: SceneDocument
    let openSTEP: () -> Void
    let exportSTEP: () -> Void
    @StateObject private var tools = SketchTools()
    @State private var plane = DatumPlane.xy
    @State private var featureName = ""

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
                            Text(document.saving ? "Saving document…" : document.isExporting ? "Writing STEP…" : "Preparing geometry…")
                            if document.isWorking { Button("Cancel", action: document.cancelEditing) }
                        }
                        .padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                        .padding(14)
                    }
                }
                .frame(minWidth: 365, maxWidth: .infinity, maxHeight: .infinity)
                inspector
                    .frame(minWidth: 220, idealWidth: 280, maxWidth: 405)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                    .background(.regularMaterial)
            }
        }
        .onChange(of: document.sketch?.id) { _, _ in
            tools.choose(.select)
            tools.selection = []
        }
        .onChange(of: document.selectedRecord?.name, initial: true) { _, name in featureName = name ?? "" }
        .onChange(of: document.selectedFeature) { _, _ in featureName = document.selectedRecord?.name ?? "" }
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
                Button("Extrude") { document.beginCommand(.extrude) }
                    .disabled(document.editing || document.part.sketches.isEmpty)
                Button("Cut") { document.beginCommand(.cut) }
                    .disabled(document.editing || document.part.sketches.isEmpty || document.part.bodies.isEmpty)
                Button("Fillet") { document.beginCommand(.fillet) }
                    .disabled(document.editing || document.part.bodies.isEmpty)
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
                Text("Features").font(.headline)
                if document.part.package.manifest.features.isEmpty {
                    Text("Start a sketch on a datum plane.").foregroundStyle(.secondary).font(.caption)
                }
                ForEach(document.part.package.manifest.features) { feature in
                    HStack(spacing: 5) {
                        Button {
                            document.selectedFeature = feature.id
                        } label: {
                            Label(feature.name, systemImage: icon(for: feature))
                                .foregroundStyle(document.selectedFeature == feature.id ? Color.accentColor : Color.primary)
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderless).disabled(document.editing)
                        .accessibilityLabel("\(feature.name), \(document.part.states[feature.id]?.title ?? "Pending")")
                        Spacer(minLength: 0)
                        if case .sketch = feature.parameters {
                            Button { document.toggleSketchVisibility(feature.id) } label: {
                                Image(systemName: document.part.sketchVisible(feature.id) ? "eye" : "eye.slash")
                            }.buttonStyle(.borderless).disabled(document.editing).accessibilityLabel("Toggle sketch visibility")
                        }
                    }
                    if let state = document.part.states[feature.id], state != .valid {
                        Text(state.title).font(.caption).foregroundStyle(state == .suppressed ? Color.secondary : Color.orange)
                    }
                }
                Divider()
                Text("Bodies").font(.headline)
                if document.part.bodies.isEmpty {
                    Text(document.entry?.name ?? "No bodies").foregroundStyle(.secondary)
                }
                ForEach(document.part.bodies) { body in
                    let record = document.part.package.manifest.bodies.first { $0.id == body.id }
                    HStack {
                        Button { document.selectedBody = body.id } label: {
                            Label(record?.name ?? "Body", systemImage: "cube")
                                .foregroundStyle(document.selectedBody == body.id ? Color.accentColor : Color.primary)
                        }.buttonStyle(.borderless)
                        Spacer()
                        Button { document.toggleBodyVisibility(body.id) } label: {
                            Image(systemName: record?.visible == false ? "eye.slash" : "eye")
                        }.buttonStyle(.borderless).disabled(document.editing).accessibilityLabel("Toggle body visibility")
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(.regularMaterial)
    }

    @ViewBuilder private var inspector: some View {
        if let candidate = document.confirmation {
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
                    properties
                    if let error = document.error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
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
            if command.kind != .fillet {
                Picker("Profile", selection: Binding(get: { command.profile }, set: { value in document.changeCommand { $0.profile = value } })) {
                    Text("Select a sketch").tag(nil as CADID?)
                    ForEach(document.part.package.manifest.features.filter { document.part.sketches[$0.id] != nil }) {
                        Text($0.name).tag(Optional($0.id))
                    }
                }
                Picker("Direction", selection: Binding(get: { command.direction }, set: { value in document.changeCommand { $0.direction = value } })) {
                    ForEach(ExtrudeParameters.Direction.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
            }
            if command.kind != .extrude {
                Picker("Target", selection: Binding(get: { command.target }, set: { value in document.changeCommand { $0.target = value; $0.edges = [] } })) {
                    Text("Select a body").tag(nil as BodyVersion?)
                    ForEach(commandTargets(command), id: \.version) { body in
                        Text(document.part.package.manifest.bodies.first { $0.id == body.id }?.name ?? "Body")
                            .tag(Optional(body.version))
                    }
                }
            }
            if command.kind == .fillet, let target = command.target, let body = document.part.versions[target] {
                Text("Select edges in the viewport or list.").font(.caption).foregroundStyle(.secondary)
                edgeList(body: body, command: command)
            }
            TextField(command.kind == .fillet ? "Radius" : "Distance",
                      text: Binding(get: { command.amount }, set: { text in document.changeCommand { $0.amount = text } }))
                .accessibilityLabel(command.kind == .fillet ? "Fillet radius" : "Extrude distance")
            if let error = document.error { Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            if document.preview != nil {
                Label("Preview · Changes are uncommitted", systemImage: "eye").foregroundStyle(.orange)
                properties
            }
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                if document.preview != nil {
                    Button("Apply", action: document.applyPreview).buttonStyle(.borderedProminent)
                } else {
                    Button("Preview", action: document.previewCommand).buttonStyle(.borderedProminent).disabled(document.isWorking)
                }
            }
        }
        .padding(14)
    }

    private func commandTargets(_ command: ModelCommand) -> [EvaluatedBody] {
        if let target = command.target, let historical = document.part.versions[target],
           document.part.active[target.bodyId] != target {
            return document.part.bodies.filter { $0.id != target.bodyId } + [historical]
        }
        return document.part.bodies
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
                } else {
                    Label("Edge \(edge.key) · Ambiguous", systemImage: "exclamationmark.link")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxHeight: 160)
    }

    @ViewBuilder private var properties: some View {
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
        Picker("Units", selection: Binding(get: { document.unit }, set: document.setUnits)) {
            ForEach(LengthUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.disabled(document.editing)
        Divider()
        HStack {
            Button("Open STEP", action: openSTEP)
            Button("Export STEP", action: exportSTEP).disabled(document.entry == nil || document.editing || document.isExporting)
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
        case .fillet: return "link"
        case .importSTEP: return "square.and.arrow.down"
        }
    }
}
