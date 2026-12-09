import MacCadCore
import MacCadSketch
import SwiftUI

struct BodyRenameDraft {
    struct Target: Equatable {
        let id: CADID
        let name: String
    }

    private var target: Target?
    private var text = ""

    mutating func update(_ target: Target?, text: String? = nil) {
        self.target = target
        self.text = text ?? target?.name ?? ""
    }

    func text(for target: Target) -> String { self.target == target ? text : target.name }

    func submission(for displayed: Target, selected: Target?) -> String? {
        guard displayed == selected, displayed == target else { return nil }
        return text
    }
}

struct WorkspaceView: View {
    @ObservedObject var document: SceneDocument
    let openSTEP: () -> Void
    let exportToFile: (SceneDocument.ExchangeFormat, String, [GeometryService.ExchangeBody]) -> Void
    @State private var featureName = ""
    @State private var bodyRename = BodyRenameDraft()
    @FocusState private var renameFocus: RenameField?
    @State private var subshape = SceneDocument.Pick.Kind.edge
    @State private var addSelection = false
    @State private var showsSubshapes = false
    @State private var blueprintSplit: Double?
    @State private var viewportSection: ViewportSection?
    @State private var inlineScrub: CADID?
    @State private var modelFocus: ModelFocus?
    @State private var pendingExport: (SceneDocument.ExchangeFormat, String, [GeometryService.ExchangeBody])?
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }
    private var isInlineScrubbing: Bool {
        guard let inlineScrub else { return false }
        return document.command?.id == inlineScrub && document.selectedFeature == inlineScrub
    }

    private enum RenameField: Hashable { case feature, body }

    private struct ModelFocus {
        let feature: CADID
        let field: ModelInputError.Field
        let token = UUID()
    }

    var body: some View {
        VStack(spacing: 0) {
            actions.background(style.window)
            Divider()
            GeometryReader { geometry in
                let ledgerWidth = max(300, geometry.size.width * 0.32)
                HSplitView {
                    ledger.frame(minWidth: 300, idealWidth: max(300, geometry.size.width * 0.31), maxWidth: ledgerWidth)
                    viewport.frame(minWidth: 365, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: document.selectedRecord?.name, initial: true) { _, name in featureName = name ?? "" }
        .onChange(of: bodyRenameTarget, initial: true) { _, target in bodyRename.update(target) }
        .onChange(of: document.selectedFeature) { _, _ in featureName = document.selectedRecord?.name ?? "" }
        .onChange(of: document.command?.id) { _, id in
            if inlineScrub != id { inlineScrub = nil }
            if modelFocus?.feature != id { modelFocus = nil }
        }
        .onChange(of: document.error) { _, error in
            if let error { AccessibilityNotification.Announcement("Error. " + error).post() }
        }
        .onChange(of: document.canApplyPreview) { _, preview in
            if preview { AccessibilityNotification.Announcement("Preview ready. Apply or cancel.").post() }
        }
        .sheet(isPresented: $document.commandSearch) {
            CommandSearch(document: document)
        }
        .sheet(item: $document.exportRequest, onDismiss: openExportSavePanel) { request in
            ExportOptionsView(request: request) { bodies in
                pendingExport = (request.format, request.fileName, bodies)
                document.exportRequest = nil
            } cancel: {
                document.exportRequest = nil
            }
        }
    }

    private func openExportSavePanel() {
        guard let (format, name, bodies) = pendingExport else { return }
        pendingExport = nil
        exportToFile(format, name, bodies)
    }

    private var ledger: some View {
        VStack(spacing: 0) {
            if document.sketch != nil || document.isChoosingSketchPlane
                || (document.command != nil && !isInlineScrubbing) || document.faceRepair != nil
                || document.confirmation != nil || !document.importIssues.isEmpty {
                inspector
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            } else {
                VSplitView {
                    navigator.frame(minHeight: 105, idealHeight: 180, maxHeight: 250)
                    inspector.frame(minHeight: 190, maxHeight: .infinity, alignment: .topLeading)
                }
            }
            if document.confirmation != nil {
                ledgerStatus(document.showsUncommittedGeometry ? "Proposed · Uncommitted" : "Current geometry",
                             icon: "eye", color: document.showsUncommittedGeometry ? style.count : style.secondary)
            } else if let sketch = document.sketch {
                let status = sketch.status
                let title: String = if sketch.draft.entities.isEmpty {
                    "Empty sketch"
                } else if let count = sketch.degreesOfFreedom {
                    count == 0 ? "Fully constrained · 0 DOF" : "\(count) DOF remaining"
                } else {
                    status?.rawValue ?? "Degrees of freedom unavailable"
                }
                ledgerStatus(title, icon: status == .fullyConstrained ? "checkmark.circle" : "scope",
                             color: status == .fullyConstrained ? style.valid : style.count)
            } else if document.isPreviewing {
                ledgerStatus("Preview · Updating", icon: "arrow.clockwise", color: style.count)
            } else if document.preview != nil {
                if document.inputIssue != nil {
                    ledgerStatus("Previous preview · Fix marked inputs", icon: "exclamationmark.circle", color: style.invalid)
                } else {
                    ledgerStatus("Preview · Uncommitted", icon: "eye", color: style.count)
                }
            } else if document.measurementMode == nil, !document.editing {
                let bodies = document.inspectedBodies
                if bodies.count == 1, let body = bodies.first {
                    ledgerStatus(volume(body.scene.properties.volume), icon: "cube", color: style.linear)
                } else if !bodies.isEmpty {
                    ledgerStatus("\(bodies.count) solids · \(volume(totalVolume(of: bodies)))", icon: "cube", color: style.linear)
                }
            }
        }
        .background(contrast == .increased ? AnyShapeStyle(.background) : AnyShapeStyle(style.ledger))
    }

    private func ledgerStatus(_ title: String, icon: String, color: Color) -> some View {
        Label(title, systemImage: icon)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(contrast == .increased ? Color.primary : color)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(style.window, in: RoundedRectangle(cornerRadius: 6))
            .padding(10)
    }

    private var viewport: some View {
        let trail = document.editing ? [] : document.featureTrail
        return ZStack {
            SolidViewportWorkspace(document: document, split: $blueprintSplit, section: $viewportSection,
                                   style: style, trail: trail)
                .accessibilityHidden(document.showsSketchCanvas)
                .allowsHitTesting(!document.showsSketchCanvas)
            if let sketch = document.sketch, document.confirmation == nil {
                SketchCanvas(document: document, tools: document.sketchTools, session: sketch, active: document.showsSketchCanvas)
                    .id(sketch.id)
                    .opacity(document.showsSketchCanvas ? 1 : 0)
                    .allowsHitTesting(document.showsSketchCanvas)
                    .accessibilityHidden(!document.showsSketchCanvas)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            operationProgress.padding(.bottom, trail.isEmpty ? 0 : 45)
        }
    }

    private var operationProgress: some View {
        let cancelPreparation: (() -> Void)? = document.fileFinalizing ? nil : { document.cancelCommand() }
        return VStack(alignment: .trailing, spacing: 6) {
            if document.saving { progressRow("Saving document…") }
            switch document.exportProgress {
            case .writing:
                progressRow("Exporting geometry…", cancelLabel: "Cancel Export") { document.cancelExport() }
            case .canceling:
                progressRow("Canceling export…")
            case nil:
                EmptyView()
            }
            if document.importingSTEP {
                progressRow("Importing STEP…", cancelLabel: "Cancel Import", cancel: cancelPreparation)
            } else if document.isWorking && !document.isPreviewing {
                progressRow("Preparing geometry…", cancel: cancelPreparation)
            }
        }
        .padding(14)
        .background {
            if let observe = document.observeExchangeRedraw {
                ExchangeProgressRedrawProbe(status: .init(importing: document.importingSTEP, export: document.exportProgress),
                                            observe: observe)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }

    private func progressRow(_ title: String, cancelLabel: String = "Cancel", cancel: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(title)
            if let cancel { Button(cancelLabel, action: cancel) }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var actions: some View {
        HStack(spacing: 6) {
            Picker("Workspace", selection: Binding(get: { document.workspace }, set: { document.switchWorkspace(to: $0) })) {
                ForEach(SceneDocument.Workspace.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            .disabled(!document.canSwitchWorkspace)
            Divider().frame(height: 18)
            if document.showsSketchCanvas {
                Spacer()
                Button("Fit", action: document.fit)
            } else if document.inspectingSolidDuringSketch && document.confirmation == nil {
                Text("Sketch draft open").font(.caption).foregroundStyle(.secondary)
                Spacer()
                solidViewControls
            } else {
                Picker("Datum", selection: $document.sketchDatum) {
                    ForEach(DatumPlane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Sketch datum plane").disabled(document.editing)
                Button { document.beginSketch(plane: document.sketchDatum) } label: { Image(systemName: "square.and.pencil") }
                    .disabled(document.editing)
                    .help("New sketch on the selected datum").accessibilityLabel("New Sketch")
                Button(action: document.chooseSketchPlane) { Image(systemName: "viewfinder") }
                    .disabled(document.editing)
                    .help("Pick a datum or planar face in the viewport").accessibilityLabel("Pick Sketch Plane")
                Button("Sketch on Face") { document.beginSketch(onFace: true) }
                    .disabled(document.editing || !document.canSketchOnFace)
                    .help("Select one planar face to sketch on it")
                Divider().frame(height: 18)
                Button("Extrude") { document.beginCommand(.extrude) }.disabled(!document.canBegin(.extrude))
                Button("Hole") { document.beginCommand(.hole) }.disabled(!document.canBegin(.hole))
                    .help("Select one planar face to place a hole")
                Menu("Model") {
                    Button("Find Command…", action: document.showCommandSearch).disabled(!document.canFindCommand)
                    Divider()
                    ForEach(ModelCommand.Kind.allCases.filter { $0 != .extrude && $0 != .hole }, id: \.self) { kind in
                        Button(kind.rawValue) { document.beginCommand(kind) }.disabled(!document.canBegin(kind))
                    }
                }.fixedSize()
                Button {
                    if document.measurementMode == nil { document.measure() }
                    else { document.finishMeasurement() }
                } label: {
                    Image(systemName: "ruler")
                        .foregroundStyle(document.measurementMode == nil ? Color.primary : style.linear)
                }
                .disabled(document.editing).help("Measure").accessibilityLabel("Measure")
                .accessibilityAddTraits(document.measurementMode == nil ? [] : .isSelected)
                Spacer()
                Button(action: document.undo) { Image(systemName: "arrow.uturn.backward") }
                    .disabled(!document.canUndo).accessibilityLabel("Undo").help("Undo")
                Button(action: document.redo) { Image(systemName: "arrow.uturn.forward") }
                    .disabled(!document.canRedo).accessibilityLabel("Redo").help("Redo")
                solidViewControls
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private var solidViewControls: some View {
        Group {
            Picker("Projection", selection: Binding(get: { document.camera.projection },
                                                    set: { document.setProjection($0, animated: !reduceMotion) })) {
                ForEach(Camera.Projection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().accessibilityLabel("Projection")
            Button("Fit", action: document.fit)
        }
    }

    private var navigator: some View {
        let upstreamFailures = document.part.upstreamFailures
        let names = document.bodyDisplayNames
        return ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text("Features").font(.headline).accessibilityAddTraits(.isHeader)
                if document.part.package.manifest.features.isEmpty {
                    Text("Start a sketch on a datum plane.").foregroundStyle(.secondary).font(.caption)
                }
                ForEach(document.part.package.manifest.features) { feature in
                    HStack(spacing: 5) {
                        Button {
                            document.selectFeature(feature.id)
                        } label: {
                            Label(feature.name, systemImage: document.selectedFeature == feature.id ? "checkmark.circle.fill" : feature.parameters.workspaceIcon)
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
                    let name = names.label(for: body.id)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Button { document.selectBody(body.id) } label: {
                                Label(name, systemImage: document.selectedBody == body.id ? "checkmark.circle.fill" : "cube")
                                    .foregroundStyle(selectionColor(document.selectedBody == body.id))
                            }.buttonStyle(.borderless)
                                .accessibilityLabel("\(name), \(record?.visible == false ? "hidden" : "visible")")
                                .accessibilityAddTraits(document.selectedBody == body.id ? .isSelected : [])
                            Spacer()
                            Button { document.toggleBodyVisibility(body.id) } label: {
                                if record?.visible == false, contrast == .increased {
                                    Label("Hidden", systemImage: "eye.slash").font(.caption)
                                } else {
                                    Image(systemName: record?.visible == false ? "eye.slash" : "eye")
                                }
                            }.buttonStyle(.borderless).disabled(document.editing).accessibilityLabel((record?.visible == false ? "Show " : "Hide ") + name)
                        }
                        ForEach(upstreamFailures[body.version] ?? []) { feature in
                            Button {
                                document.selectFeature(feature.id)
                            } label: {
                                Label("Upstream of \(feature.name)", systemImage: "exclamationmark.circle")
                                    .font(.caption).lineLimit(1)
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(contrast == .increased ? Color.primary : style.count)
                            .disabled(document.editing)
                            .help(document.part.states[feature.id]?.message ?? feature.name)
                            .padding(.leading, 17)
                        }
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    @ViewBuilder private var inspector: some View {
        if !document.importIssues.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("Partial STEP Import", systemImage: "exclamationmark.triangle").font(.headline)
                Text("\(document.validImportCount) valid · \(document.importIssues.count) skipped")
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
            downstreamReview(candidate)
        } else if let repair = document.faceRepair {
            FaceReferenceInspector(document: document, repair: repair)
        } else if document.isChoosingSketchPlane {
            sketchPlaneInspector
        } else if let session = document.sketch {
            SketchInspector(document: document, tools: document.sketchTools, session: session).id(session.id)
        } else if let command = document.command, !isInlineScrubbing {
            modeling(command)
        } else if let mode = document.measurementMode {
            measurementInspector(mode)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let feature = document.selectedRecord { featureInspector(feature).id("selectedFeature") }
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
                .onChange(of: document.selectedFeature) { _, selection in
                    if selection != nil { scroll.scrollTo("selectedFeature", anchor: .top) }
                }
            }
        }
    }

    private var sketchPlaneInspector: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Sketch Plane").font(.headline).accessibilityAddTraits(.isHeader)
            Text("Pick a datum plane or a planar face in the viewport.")
                .font(.callout).foregroundStyle(style.secondary)
            HStack(spacing: 8) {
                ForEach(document.sketchSupportDatums, id: \.plane) { datum in
                    Button {
                        document.selectSketchSupport(.datum(datum.plane), generation: document.viewportGeneration)
                    } label: {
                        let rgb = datum.tint * (style.light ? 0.72 : 1)
                        HStack(spacing: 4) {
                            Image(systemName: "square.fill")
                                .foregroundStyle(Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)))
                            Text(datum.plane.rawValue)
                        }
                    }
                    .accessibilityLabel("\(datum.plane.rawValue) datum plane")
                    .disabled(document.isWorking)
                }
            }
            if let error = document.error { errorLabel(error) }
            Spacer()
            Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
        }
        .padding(14)
    }

    private func downstreamReview(_ candidate: PartHistory.Candidate) -> some View {
        let issues = candidate.downstreamProblems
        let section = blueprintSplit == nil ? viewportSection : nil
        let bodies = document.displayPart.visibleBodies
        let anyRetained = bodies.contains { section?.retainsAny(of: $0.scene.properties) ?? true }
        return VStack(alignment: .leading, spacing: 10) {
            Label("Downstream Features", systemImage: "exclamationmark.triangle").font(.headline)
            Picker("Review geometry", selection: Binding(get: { document.reviewView }, set: document.setReviewView)) {
                ForEach(SceneDocument.ReviewView.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if bodies.isEmpty {
                Text("No visible bodies in this view.").font(.caption).foregroundStyle(style.secondary)
            } else if !anyRetained {
                Text("The section cuts away all visible bodies.").font(.caption).foregroundStyle(style.secondary)
            }
            if document.removedBodyCount > 0 {
                removedBodySummary
            }
            Text("\(issues.count) affected \(issues.count == 1 ? "feature" : "features")")
                .font(.caption).foregroundStyle(style.secondary)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(issues) { issue in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline) {
                                Text(issue.name).font(.subheadline.weight(.medium))
                                Spacer(minLength: 8)
                                Text(issue.state.title).font(.caption.weight(.medium))
                                    .foregroundStyle(issue.state.message == nil ? style.secondary : style.count)
                            }
                            Text(issue.message).font(.caption).foregroundStyle(style.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let view = document.reviewFitView(for: issue.id, section: section) {
                                Button(view == document.reviewView ? "Fit Affected Geometry" : "Fit \(view.rawValue) Geometry",
                                       systemImage: "viewfinder") {
                                    document.fitReviewGeometry(for: issue.id, section: section)
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            HStack {
                Button("Cancel Change", action: document.cancelSketchEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Keep Edit", action: document.keepChange).buttonStyle(.borderedProminent)
            }
        }.padding(14)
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
                    .disabled(isInlineScrubbing)
                if !blocked && feature.inputs.contains(where: { if case .face = $0 { true } else { false } }) {
                    Button("Replace Face", action: document.replaceSelectedFace)
                        .disabled(isInlineScrubbing)
                }
            }
            TextField("Feature name", text: $featureName)
                .focused($renameFocus, equals: .feature)
                .onSubmit {
                    guard let accepted = document.renameSelected(featureName) else { return }
                    featureName = accepted
                    renameFocus = nil
                }
                .disabled(isInlineScrubbing)
            HStack {
                Button(feature.enabled ? "Suppress" : "Unsuppress", action: document.toggleSuppressed)
                Button("Delete", role: .destructive, action: document.deleteSelected)
            }.disabled(isInlineScrubbing)
            featureParameters(feature)
            if !document.editing, let feedback = document.part.patternCutDiagnostics[feature.id],
               let pattern = cutPattern(of: feature.parameters) {
                patternFeedback(feedback, pattern: pattern)
            }
            Divider()
        }
    }

    private struct FeatureValue: Identifiable {
        enum Value {
            case text(String), length(Double), angle(Double), count(Int)
        }

        let label: String
        let value: Value
        let input: ModelInputError.Field?
        var id: String { label }

        init(_ label: String, _ value: Value, input: ModelInputError.Field? = nil) {
            self.label = label
            self.value = value
            self.input = input
        }
    }

    @ViewBuilder private func featureParameters(_ feature: Feature) -> some View {
        let values = featureValues(feature.parameters)
        let draft = if isInlineScrubbing, document.command?.id == feature.id {
            document.command
        } else if !document.editing, case .valid? = document.part.states[feature.id] {
            document.modelDraft(for: feature)
        } else {
            nil as ModelCommand?
        }
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(values) { row in
                    let (text, color): (String, Color) = switch row.value {
                    case .text(let text): (text, .primary)
                    case .length(let length): (dimension(length), style.linear)
                    case .angle(let angle): ("\(ModelCommand.angleText(angle))°", style.count)
                    case .count(let count): (count.formatted(), style.count)
                    }
                    LabeledContent(row.label) {
                        if let draft, let field = row.input, let input = numericInput(field, for: draft),
                           let value = input.value(in: draft, unit: document.unit), value.isFinite {
                            let display = switch input.kind {
                            case .length: dimension(value)
                            case .angle: "\(ModelCommand.angleText(value))°"
                            case .count: Int(value).formatted()
                            }
                            let scrub = ModelDimensionField.Scrub(value: value, step: input.step, bounds: input.bounds(at: value),
                                                                  integral: input.kind == .count) { next in
                                scrubFeature(feature.id, input: input, value: next)
                            }
                            ModelDimensionField(label: row.label, value: .constant(display),
                                                submit: { editFeatureValue(feature.id, field: field) },
                                                cancel: document.cancelCommand, scrub: scrub, textColor: color,
                                                activate: { editFeatureValue(feature.id, field: field) },
                                                endScrub: { finishFeatureScrub(feature.id, field: field) })
                                .frame(width: 122, height: 21)
                                .inputFeedback(document.inputIssue?.fields.contains(field) == true ? document.inputIssue?.message : nil,
                                               tint: style.invalid)
                        } else {
                            Text(text).monospacedDigit().foregroundStyle(contrast == .increased ? Color.primary : color)
                        }
                    }
                }
            }
            .font(.caption)
        }
    }

    private func editFeatureValue(_ feature: CADID, field: ModelInputError.Field) {
        guard document.selectedFeature == feature, !document.editing else { return }
        modelFocus = ModelFocus(feature: feature, field: field)
        document.editSelected()
    }

    private func scrubFeature(_ feature: CADID, input: ModelNumericInput, value: Double) {
        guard document.selectedFeature == feature else { return }
        if document.command == nil {
            guard !document.editing else { return }
            inlineScrub = feature
            document.editSelected()
            if document.command?.id != feature { inlineScrub = nil }
        }
        guard inlineScrub == feature, document.command?.id == feature else { return }
        document.changeCommand(livePreview: true) { input.setExact(value, unit: document.unit, in: &$0) }
    }

    private func finishFeatureScrub(_ feature: CADID, field: ModelInputError.Field) {
        guard inlineScrub == feature, document.command?.id == feature else { return }
        modelFocus = ModelFocus(feature: feature, field: field)
        inlineScrub = nil
    }

    private func featureValues(_ parameters: Feature.Parameters) -> [FeatureValue] {
        switch parameters {
        case .extrude(let extrusion):
            let depth: FeatureValue = if extrusion.extent == .throughAll {
                FeatureValue("Depth", .text(extrusion.extent.title))
            } else {
                FeatureValue("Distance", .length(extrusion.distance), input: .amount)
            }
            let direction = extrusion.extent == .throughAll && extrusion.direction == .symmetric
                ? "Both Directions" : extrusion.direction.rawValue.capitalized
            return [depth, FeatureValue("Direction", .text(direction)), FeatureValue("Result", .text(extrusion.mode.title))]
                + patternValues(extrusion.pattern)
        case .revolve(let revolve):
            return [FeatureValue("Angle", .angle(revolve.angle), input: .amount), FeatureValue("Result", .text(revolve.mode.title))]
        case .hole(let hole):
            var values = [FeatureValue("Diameter", .length(hole.diameter), input: .diameter),
                          FeatureValue("Center X", .length(hole.center.x), input: .centerX),
                          FeatureValue("Center Y", .length(hole.center.y), input: .centerY)]
            switch hole.depth {
            case .blind(let depth): values.append(FeatureValue("Blind depth", .length(depth), input: .blindDepth))
            case .throughAll: values.append(FeatureValue("Depth", .text("Through All")))
            }
            switch hole.entrance {
            case .standard:
                values.append(FeatureValue("Entrance", .text("Standard")))
            case .counterbore(let diameter, let depth):
                values += [FeatureValue("Entrance", .text("Counterbore")),
                           FeatureValue("Entrance diameter", .length(diameter), input: .entranceDiameter),
                           FeatureValue("Counterbore depth", .length(depth), input: .entranceDepth)]
            case .countersink(let diameter, let angle):
                values += [FeatureValue("Entrance", .text("Countersink")),
                           FeatureValue("Entrance diameter", .length(diameter), input: .entranceDiameter),
                           FeatureValue("Included angle", .angle(angle), input: .entranceAngle)]
            }
            return values + patternValues(hole.pattern)
        case .fillet(let radius):
            return [FeatureValue("Radius", .length(radius), input: .amount)]
        case .chamfer(let distance):
            return [FeatureValue("Distance", .length(distance), input: .amount)]
        case .transform(let transform):
            let axes = ["X", "Y", "Z"]
            return axes.enumerated().map { index, axis in
                FeatureValue("Move \(axis)", .length(transform.translation[index]), input: .translation(index))
            } + axes.enumerated().map { index, axis in
                FeatureValue("Rotate \(axis)", .angle(transform.rotation[index]), input: .rotation(index))
            }
        case .sketch, .boolean, .importSTEP:
            return []
        }
    }

    private func patternValues(_ pattern: CutPattern?) -> [FeatureValue] {
        switch pattern {
        case .rectangular(let grid):
            var values = [FeatureValue("Pattern", .text("Rectangular")), FeatureValue("Columns", .count(grid.columns), input: .columns),
                          FeatureValue("Rows", .count(grid.rows), input: .rows)]
            if grid.columns > 1 { values.append(FeatureValue("Column spacing", .length(grid.columnSpacing), input: .columnSpacing)) }
            if grid.rows > 1 { values.append(FeatureValue("Row spacing", .length(grid.rowSpacing), input: .rowSpacing)) }
            return values
        case .circular(let circular):
            return [FeatureValue("Pattern", .text("Circular")), FeatureValue("Instances", .count(circular.count), input: .instances),
                    FeatureValue("Pattern center X", .length(circular.center.x), input: .patternCenterX),
                    FeatureValue("Pattern center Y", .length(circular.center.y), input: .patternCenterY),
                    FeatureValue("Sweep", .angle(circular.sweep), input: .sweep)]
        case nil:
            return []
        }
    }

    private func cutPattern(of parameters: Feature.Parameters) -> CutPattern? {
        switch parameters {
        case .hole(let hole): hole.pattern
        case .extrude(let extrusion): extrusion.pattern
        default: nil
        }
    }

    @ViewBuilder private func patternFeedback(_ feedback: CutPatternDiagnostics, pattern: CutPattern) -> some View {
        let missed = feedback.positionsWithoutMaterial
        if !missed.isEmpty {
            let summary = missed.count == 1 ? "1 position misses the stock" : "\(missed.count) positions miss the stock"
            patternFeedbackRow(summary, positions: missed, pattern: pattern)
        }
        let coincident = feedback.coincidentPositions
        if !coincident.isEmpty {
            let summary = coincident.count == 1 ? "1 copy coincides with the seed" : "\(coincident.count) copies coincide with the seed"
            patternFeedbackRow(summary, positions: coincident, pattern: pattern)
        }
    }

    private func patternFeedbackRow(_ summary: String, positions: [Int], pattern: CutPattern) -> some View {
        func label(for position: Int) -> String {
            switch pattern {
            case .rectangular(let grid):
                let index = position - 1
                return "Row \(index / grid.columns + 1) · Column \(index % grid.columns + 1)"
            case .circular:
                return "Position \(position)"
            }
        }
        return DisclosureGroup {
            ScrollView {
                Text(positions.map(label).joined(separator: ", "))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxHeight: 88)
        } label: {
            Label(summary, systemImage: "exclamationmark.circle")
                .foregroundStyle(style.count)
        }
        .font(.caption)
    }

    private func modeling(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(command.kind.rawValue).font(.headline)
                            .accessibilityAddTraits(.isHeader)
                            .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
                        if command.kind.usesProfile {
                            Picker("Profile", selection: Binding(get: { command.profile }, set: document.setCommandProfile)) {
                                Text("Select a sketch").tag(nil as CADID?)
                                profileOptions(command)
                            }
                            .modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
                            if document.showsModelInputs {
                                let prompt = if command.kind != .revolve {
                                    "Pick a visible sketch to change the profile."
                                } else if command.profile != nil && document.axes(in: command.profile).isEmpty {
                                    "Edit the profile to add a construction line."
                                } else {
                                    "Pick a profile or an amber construction axis."
                                }
                                Text(prompt).font(.caption).foregroundStyle(.secondary)
                            }
                            if command.kind != .cut {
                                Picker("Result", selection: field(command, \.mode)) {
                                    ForEach(ExtrudeParameters.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
                                }
                            }
                            if command.kind == .revolve {
                                let axes = document.axes(in: command.profile)
                                Picker("Construction axis", selection: field(command, \.axis)) {
                                    Text("Select a line").tag(nil as CADID?)
                                    if let axis = command.axis, !axes.contains(where: { $0.id == axis }) {
                                        Text("Missing construction line").tag(Optional(axis)).disabled(true)
                                    }
                                    ForEach(Array(axes.enumerated()), id: \.element.id) { index, axis in
                                        Text("Construction line \(index + 1)").tag(Optional(axis.id))
                                    }
                                }
                                .modelInput(.axis, issue: document.inputIssue, tint: style.invalid)
                            } else {
                                Picker("Direction", selection: field(command, \.direction)) {
                                    ForEach(ExtrudeParameters.Direction.allCases, id: \.self) { direction in
                                        Text(command.isThroughCut && direction == .symmetric ? "Both Directions" : direction.rawValue.capitalized)
                                            .tag(direction)
                                    }
                                }
                            }
                        }
                        if command.accepts(.target) {
                            bodyRoleField(.target, command: command)
                        }
                        if command.isExtrudedCut {
                            Picker("Depth", selection: field(command, \.extent)) {
                                ForEach(ExtrudeParameters.Extent.allCases, id: \.self) { Text($0.title).tag($0) }
                            }
                        }
                        if command.kind.usesEdges {
                            if let body = document.edgeTarget(for: command) {
                                missingEdgeControls(command, in: body)
                                Text(command.replacingEdgeIndex == nil ? "Select edges in the viewport or list."
                                     : "Select a replacement in the viewport or list.")
                                    .font(.caption).foregroundStyle(.secondary)
                                edgeList(body: body, command: command)
                                    .modelInput(.edges, issue: document.inputIssue, tint: style.invalid)
                            } else if !command.edgeSlots.isEmpty {
                                Label("Choose an available target before replacing edges.", systemImage: "exclamationmark.link")
                                    .font(.caption).foregroundStyle(style.count)
                            }
                        }
                        if let hole = command.hole {
                            holeFields(hole, command: command)
                        } else if command.kind == .boolean {
                            Picker("Operation", selection: field(command, \.operation)) {
                                ForEach(BooleanOperation.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                            }
                            bodyRoleField(.tool, command: command)
                            if document.preview == nil {
                                Text("The tool is consumed when you apply the operation.").font(.caption).foregroundStyle(.secondary)
                            }
                        } else if command.kind == .transform {
                            transformFields(command)
                        } else if !command.isThroughCut {
                            modelAmount(command)
                        }
                        if command.supportsCutPattern { cutPatternFields(command) }
                        if document.preview != nil {
                            previewGeometry(command)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: document.inputIssue?.fields.first) { _, field in
                    if let field { scroll.scrollTo(field) }
                }
                .onChange(of: modelFocus?.token, initial: true) { _, _ in
                    if let modelFocus, modelFocus.feature == command.id { scroll.scrollTo(modelFocus.field) }
                }
            }
            if let error = document.error ?? document.inputIssue?.message { errorLabel(error) }
            if document.canApplyPreview,
               let feedback = document.preview?.result.patternCutDiagnostics[command.id],
               let pattern = try? command.cutPattern(unit: document.unit) {
                patternFeedback(feedback, pattern: pattern)
            }
            if let removed = document.cutPreviewRemovedVolume {
                LabeledContent("Material removed", value: volume(removed))
                    .font(.caption)
                    .monospacedDigit()
            }
            if document.canEditProblemProfile {
                Button("Edit Profile", action: document.editProblemProfile).disabled(document.isWorking)
            }
            HStack {
                Button("Cancel", action: document.cancelEditing)
                Spacer()
                Button("Show Inputs", action: document.showCommandInputs)
                    .disabled(document.preview == nil && !document.isPreviewing)
                if document.preview != nil || document.isPreviewing {
                    Button("Apply", action: document.applyPreview).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!document.canApplyPreview)
                } else {
                    if document.isPlacingHolePoint {
                        ProgressView().controlSize(.small).accessibilityLabel("Placing point on face")
                    }
                    Button("Preview", action: document.previewCommand).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(document.isWorking || document.isPlacingHolePoint)
                }
            }
        }
        .padding(14)
    }

    private func profileOptions(_ command: ModelCommand) -> some View {
        let earlier = document.part.package.manifest.features.prefix { $0.id != command.id }
        let profiles = earlier.enumerated().filter { document.part.sketches[$0.element.id] != nil }
        let byName = Dictionary(grouping: profiles, by: { $0.element.name })
        return Group {
            if let profile = command.profile, !profiles.contains(where: { $0.element.id == profile }) {
                Text("Unavailable sketch").tag(Optional(profile)).disabled(true)
            }
            ForEach(profiles, id: \.element.id) { index, feature in
                let duplicate = (byName[feature.name]?.count ?? 0) > 1
                Text(duplicate ? "\(feature.name) · Feature \(index + 1)" : feature.name).tag(Optional(feature.id))
            }
        }
    }

    private func modelAmount(_ command: ModelCommand) -> some View {
        let label = "\(command.kind.rawValue) \(command.amountLabel.lowercased())"
        return LabeledContent(command.amountLabel) {
            commandDimension(label, command, input: .amount, autofocus: true)
                .id(command.id)
        }
    }

    private func holeFields(_ hole: HoleCommandDraft, command: ModelCommand) -> some View {
        let unit = document.unit.rawValue
        return VStack(alignment: .leading, spacing: 8) {
            if let target = command.target, let body = document.part.package.manifest.bodies.first(where: { $0.id == target.bodyId }) {
                LabeledContent("Target", value: document.bodyDisplayNames.label(for: body.id, includingVisibility: true))
                    .modelInput(.target, issue: document.inputIssue, tint: style.invalid)
                    .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            }
            Button("Change Support…", systemImage: "link", action: document.changeHoleSupport)
                .disabled(!document.canChangeHoleSupport)
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Center X (\(unit))")
                    commandDimension("Hole center X", command, input: .centerX)
                }
                GridRow {
                    Text("Center Y (\(unit))")
                    commandDimension("Hole center Y", command, input: .centerY)
                }
                GridRow {
                    Text("Diameter (\(unit))")
                    commandDimension("Hole diameter", command, input: .diameter)
                }
            }
            let pickingInput = document.preview == nil && !document.isPreviewing && document.holePatternPick == nil
            Text("Click the selected face to move the hole center.")
                .font(.caption).foregroundStyle(.secondary)
                .opacity(pickingInput ? 1 : 0)
                .accessibilityHidden(!pickingInput)
            Picker("Depth", selection: holeField(hole, \.depthKind)) {
                ForEach(HoleCommandDraft.Depth.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if hole.depthKind == .blind {
                LabeledContent("Blind depth (\(unit))") {
                    commandDimension("Blind depth", command, input: .blindDepth).frame(maxWidth: 112)
                }
            }
            Picker("Entrance", selection: holeField(hole, \.entrance)) {
                ForEach(HoleCommandDraft.Entrance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if hole.entrance != .standard {
                LabeledContent("Entrance diameter (\(unit))") {
                    commandDimension("Entrance diameter", command, input: .entranceDiameter)
                        .frame(maxWidth: 112)
                }
                if hole.entrance == .counterbore {
                    LabeledContent("Counterbore depth (\(unit))") {
                        commandDimension("Counterbore depth", command, input: .entranceDepth).frame(maxWidth: 112)
                    }
                } else {
                    LabeledContent("Included angle (°)") {
                        commandDimension("Countersink included angle", command, input: .entranceAngle).frame(maxWidth: 112)
                    }
                }
            }
        }
    }

    private func holeField<Value>(_ draft: HoleCommandDraft, _ path: WritableKeyPath<HoleCommandDraft, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: path] }, set: { value in document.changeCommand { $0.hole?[keyPath: path] = value } })
    }

    private func cutPatternFields(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Pattern", selection: field(command, \.patternKind)) {
                ForEach(ModelCommand.PatternKind.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            switch command.patternKind {
            case .none: EmptyView()
            case .rectangular: rectangularPatternFields(command)
            case .circular: circularPatternFields(command)
            }
        }
    }

    private func rectangularPatternFields(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text(command.kind == .hole ? "Face axis" : "Sketch axis")
                    Text("Count")
                    Text("Step (\(document.unit.rawValue))")
                }.font(.caption).foregroundStyle(.secondary)
                GridRow {
                    Text("X · Columns")
                    commandDimension("Columns", command, input: .columns)
                        .frame(width: 72)
                    if Dimensions.integer(command.patternColumns) == 1 { Text("—") }
                    else {
                        commandDimension("Column spacing", command, input: .columnSpacing)
                    }
                }
                GridRow {
                    Text("Y · Rows")
                    commandDimension("Rows", command, input: .rows)
                        .frame(width: 72)
                    if Dimensions.integer(command.patternRows) == 1 { Text("—") }
                    else {
                        commandDimension("Row spacing", command, input: .rowSpacing)
                    }
                }
            }
            if HolePatternPick.columnStep.isAvailable(in: command) || HolePatternPick.rowStep.isAvailable(in: command) {
                HStack {
                    if HolePatternPick.columnStep.isAvailable(in: command) { holePatternPickButton(.columnStep) }
                    if HolePatternPick.rowStep.isAvailable(in: command) { holePatternPickButton(.rowStep) }
                }
            }
            Text("Counts include the original. Negative steps reverse an axis.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func circularPatternFields(_ command: ModelCommand) -> some View {
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Instances")
                    commandDimension("Instance count", command, input: .instances)
                }
                GridRow {
                    Text("Center X (\(document.unit.rawValue))")
                    commandDimension("Pattern center X", command, input: .patternCenterX)
                }
                GridRow {
                    Text("Center Y (\(document.unit.rawValue))")
                    commandDimension("Pattern center Y", command, input: .patternCenterY)
                }
                GridRow {
                    Text("Sweep (°)")
                    commandDimension("Pattern sweep", command, input: .sweep)
                }
            }
            if command.hole != nil {
                holePatternPickButton(.center)
            }
            if case .circular(let pattern)? = try? command.cutPattern(unit: document.unit) {
                LabeledContent("Angle step", value: "\(ModelCommand.angleText(pattern.angularStep))°")
                    .monospacedDigit().foregroundStyle(style.count)
            }
            Text(command.kind == .hole
                 ? "The sweep is around the face normal. A negative angle reverses the pattern."
                 : "The sweep is around the sketch normal. A negative angle reverses the pattern.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func holePatternPickButton(_ pick: HolePatternPick) -> some View {
        let active = document.holePatternPick == pick
        return Button(active ? pick.cancelAction : pick.action, systemImage: active ? "xmark" : "scope") {
            document.toggleHolePatternPick(pick)
        }
        .help(pick.prompt)
        .disabled(document.isWorking && !document.isPreviewing)
    }

    private func numericInput(_ field: ModelInputError.Field, for command: ModelCommand) -> ModelNumericInput? {
        let sketchSpace = command.profile.flatMap { document.part.sketches[$0]?.solution.sketch.coordinateSpace } ?? .datum
        return ModelNumericInput(field, for: command, sketchSpace: sketchSpace)
    }

    @ViewBuilder private func commandDimension(_ label: String, _ command: ModelCommand, input field: ModelInputError.Field,
                                               autofocus: Bool = false) -> some View {
        if let input = numericInput(field, for: command) {
            let unit = document.unit
            let binding = Binding(get: { input.text(in: command) ?? "" }, set: { text in
                document.changeCommand { input.setText(text, in: &$0) }
            })
            let scrub = input.value(in: command, unit: unit).flatMap { value -> ModelDimensionField.Scrub? in
                guard value.isFinite else { return nil }
                return ModelDimensionField.Scrub(value: value, step: input.step, bounds: input.bounds(at: value),
                                                 integral: input.kind == .count) { next in
                    document.changeCommand(livePreview: true) { input.setExact(next, unit: unit, in: &$0) }
                }
            }
            let focus = modelFocus?.feature == command.id ? modelFocus : nil
            dimensionInput(label, value: binding, input: field, scrub: scrub,
                           color: input.kind == .length ? style.linear : style.count,
                           autofocus: autofocus && focus == nil, focusRequest: focus?.field == field ? focus?.token : nil)
        }
    }

    private func dimensionInput(_ label: String, value: Binding<String>, input: ModelInputError.Field,
                                scrub: ModelDimensionField.Scrub?, color: Color, autofocus: Bool,
                                focusRequest: UUID?) -> some View {
        let scrubDisabled = document.isWorking && !document.isPreviewing
        return HStack(spacing: scrub?.integral == true ? 4 : 5) {
            ModelDimensionField(label: label, value: value, submit: {
                if document.canApplyPreview { document.applyPreview() }
                else { document.previewCommand() }
            }, cancel: document.cancelCommand, scrub: scrubDisabled ? nil : scrub,
               autofocus: autofocus, textColor: autofocus ? nil : color, focusRequest: focusRequest)
                .frame(height: autofocus ? 23 : 21)
                .modelInput(input, issue: document.inputIssue, tint: style.invalid)
            if let scrub {
                DimensionScrubber(label: label, value: scrub.value, step: scrub.step, bounds: scrub.bounds,
                                  color: color, integral: scrub.integral, change: scrub.change)
                    .disabled(scrubDisabled)
            }
        }
    }

    private func field<Value>(_ command: ModelCommand, _ path: WritableKeyPath<ModelCommand, Value>) -> Binding<Value> {
        Binding(get: { command[keyPath: path] }, set: { value in document.changeCommand { $0[keyPath: path] = value } })
    }

    private func bodyRoleField(_ role: ModelCommand.BodyRole, command: ModelCommand) -> some View {
        let version = command.body(in: role)
        let binding = Binding(get: { version }, set: { document.setCommandBody($0, for: role) })
        let active = document.bodyPickRole == role
        let label = role.rawValue.lowercased()
        return HStack(spacing: 7) {
            Picker(role.rawValue, selection: binding) {
                Text("Select a \(label) body").tag(nil as BodyVersion?)
                bodyOptions(command, including: version, excluding: role == .tool ? command.target?.bodyId : nil)
            }
            .modelInput(role == .target ? .target : .tool, issue: document.inputIssue, tint: style.invalid)
            Button {
                document.toggleBodyPicking(for: role)
            } label: {
                Image(systemName: active ? "cursorarrow.rays" : "cursorarrow")
                    .frame(minWidth: 16)
                    .foregroundStyle(active ? (role == .target ? style.linear : style.count) : Color.primary)
            }
            .help(active ? "Stop choosing the \(label)" : "Pick \(label) in viewport")
            .accessibilityLabel("Pick \(label) in viewport")
            .accessibilityAddTraits(active ? .isSelected : [])
            .disabled(!active && !document.canPickBody(for: role))
        }
    }

    private func bodyOptions(_ command: ModelCommand, including version: BodyVersion?, excluding excluded: CADID? = nil) -> some View {
        let bodies = document.part.bodies(before: command.id).filter { $0.id != excluded }
        let names = document.bodyDisplayNames
        return Group {
            if let version, !bodies.contains(where: { $0.version == version }) {
                Text("Unavailable body").tag(Optional(version)).disabled(true)
            }
            ForEach(bodies, id: \.version) { body in
                Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.version))
            }
        }
    }

    private func transformFields(_ command: ModelCommand) -> some View {
        return Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
            GridRow {
                Text("Axis")
                Text("Rotation (°)")
                Text("Move (\(document.unit.rawValue))")
            }.font(.caption).foregroundStyle(.secondary)
            ForEach(0..<3) { index in
                let axis = ["X", "Y", "Z"][index]
                GridRow {
                    Text(axis)
                    commandDimension("Rotate \(axis) in degrees", command, input: .rotation(index))
                    commandDimension("Move \(axis) in \(document.unit.rawValue)", command, input: .translation(index))
                }
            }
        }
    }

    @ViewBuilder private func missingEdgeControls(_ command: ModelCommand, in body: EvaluatedBody) -> some View {
        let missing = command.missingEdgeIndices(in: body)
        if !missing.isEmpty {
            Label("Missing edge references", systemImage: "exclamationmark.link")
                .font(.subheadline.weight(.medium)).foregroundStyle(style.invalid)
            ForEach(missing, id: \.self) { index in
                let number = index + 1
                let active = command.replacingEdgeIndex == index
                HStack {
                    Button(active ? "Replacing edge \(number)" : "Replace edge \(number)") {
                        document.replaceCommandEdge(at: index)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(active ? style.linear : Color.primary)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    Spacer()
                    Button("Remove") { document.removeMissingCommandEdge(at: index) }
                        .accessibilityLabel("Remove missing edge \(number)")
                }
            }
        }
    }

    private func edgeList(body: EvaluatedBody, command: ModelCommand) -> some View {
        let mesh = body.scene.mesh
        let selected = Set(command.resolvedEdgeKeys(in: body).map(mesh.preferredEdgeReference))
        let rejectedKey = document.inputIssue?.subshapeKey.map(mesh.preferredEdgeReference)
        return ScrollView {
            ForEach(mesh.edges, id: \.key) { edge in
                if let key = mesh.edgeReferences[edge.key] {
                    let rejected = rejectedKey == key
                    Button {
                        document.selectCommandEdge(key, toggling: true)
                    } label: {
                        Label(rejected ? "Edge \(edge.key) · Check selection" : "Edge \(edge.key)",
                              systemImage: rejected ? "exclamationmark.circle" : selected.contains(key) ? "checkmark.square" : "square")
                            .foregroundStyle(rejected ? style.invalid : Color.primary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.buttonStyle(.borderless)
                        .accessibilityAddTraits(selected.contains(key) ? .isSelected : [])
                } else {
                    Label("Edge \(edge.key) · Ambiguous", systemImage: "exclamationmark.link")
                        .font(.caption).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }.frame(maxHeight: 160)
    }

    private func bodyInspector(_ body: EvaluatedBody) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let target = bodyRenameTarget, target.id == body.id {
                let name = Binding(get: { bodyRename.text(for: target) }, set: { text in
                    guard target == bodyRenameTarget else { return }
                    bodyRename.update(target, text: text)
                })
                HStack {
                    TextField("Body name", text: name)
                        .focused($renameFocus, equals: .body)
                        .onSubmit { renameBody(target) }
                    Button("Rename") { renameBody(target) }
                }
                .id(body.id)
            }
            subshapeSelection(body, kind: subshape)
            Button("Measure", action: document.measure).disabled(document.editing)
        }
    }

    private var bodyRenameTarget: BodyRenameDraft.Target? {
        guard let id = document.selectedBody, let name = document.selectedBodyName else { return nil }
        return .init(id: id, name: name)
    }

    private func renameBody(_ target: BodyRenameDraft.Target) {
        guard let name = bodyRename.submission(for: target, selected: bodyRenameTarget),
              let accepted = document.renameBody(target.id, to: name) else { return }
        bodyRename.update(target, text: accepted)
        renameFocus = nil
    }

    private func measurementInspector(_ mode: MeasurementMode) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Measure", systemImage: "ruler").font(.headline)
                    Picker("Measure", selection: Binding(get: { mode }, set: { document.setMeasurementMode($0) })) {
                        ForEach(MeasurementMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    switch document.measurement {
                    case .ready:
                        Text(mode.hint).font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
                    case .working:
                        ProgressView("Measuring…").controlSize(.small)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
                    case .reading(let reading):
                        measurementValue(reading, showKind: mode == .automatic)
                    }
                    unitPicker
                    if mode != .volume, let body = document.focusedBody {
                        subshapeSelection(body, kind: mode.pickKind ?? subshape,
                                          showsType: mode == .automatic, addsByDefault: mode == .distance)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Clear Selection", action: document.clearMeasurementSelection)
                    .disabled(document.selectedBody == nil && document.selectedFeature == nil && document.picks.isEmpty)
                Spacer()
                Button("Done", action: document.finishMeasurement).keyboardShortcut(.cancelAction)
            }
        }
        .padding(14)
    }

    private func measurementValue(_ reading: MeasurementReading, showKind: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if showKind { Text(reading.mode.rawValue).font(.caption.weight(.medium)).foregroundStyle(style.secondary) }
            Text(reading.formatted(in: document.unit))
                .font(.system(.title2, design: .monospaced).weight(.medium))
                .textSelection(.enabled)
                .accessibilityIdentifier("measurement-result")
            if let delta = reading.span?.delta {
                let axes = ["ΔX", "ΔY", "ΔZ"]
                ForEach(0..<3) { axis in
                    LabeledContent(axes[axis], value: dimension(delta[axis]))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(style.window, in: RoundedRectangle(cornerRadius: 7))
    }

    private func subshapeSelection(_ body: EvaluatedBody, kind: SceneDocument.Pick.Kind,
                                   showsType: Bool = true, addsByDefault: Bool = false) -> some View {
        DisclosureGroup("Subshape Selection", isExpanded: $showsSubshapes) {
            if showsSubshapes {
                let mesh = body.scene.mesh
                let items: [UInt32: String] = switch kind {
                case .edge: mesh.edgeReferences
                case .face: mesh.faceReferences
                case .vertex: mesh.vertexReferences
                case .body: [:]
                }
                let ordinals: [UInt32] = switch kind {
                case .face: Set(mesh.faceKeys).sorted()
                case .edge: mesh.edges.map(\.key).sorted()
                case .vertex: mesh.corners.indices.map { UInt32($0 + 1) }
                case .body: []
                }
                if showsType {
                    Picker("Type", selection: $subshape) {
                        ForEach(SceneDocument.Pick.Kind.subshapes, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                if !addsByDefault { Toggle("Add to selection", isOn: $addSelection) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(ordinals, id: \.self) { index in
                            let pick = SceneDocument.Pick(kind: kind, version: body.version, key: items[index] ?? "", meshOrdinal: index)
                            Button {
                                document.select(pick, additive: addsByDefault || addSelection, generation: document.viewportGeneration)
                            } label: {
                                Label("\(kind.rawValue) \(index)",
                                      systemImage: document.picks.contains(pick) ? "checkmark.square" : "square")
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.borderless)
                                .help(pick.key.isEmpty ? "Inspect this subshape. Modeling features require a persistent reference." : "")
                                .accessibilityAddTraits(document.picks.contains(pick) ? .isSelected : [])
                        }
                    }
                }.frame(maxHeight: 140)
            }
        }
    }

    private func selectionColor(_ selected: Bool) -> Color {
        selected && contrast != .increased ? style.linear : .primary
    }

    private func errorLabel(_ message: String) -> some View {
        Label("Error: " + message, systemImage: "exclamationmark.circle.fill")
            .foregroundStyle(contrast == .increased ? Color.primary : Color.red)
            .accessibilityIdentifier("command-error")
    }

    @ViewBuilder private func previewGeometry(_ command: ModelCommand) -> some View {
        let bodies = document.previewViewportBodies
        if bodies.isEmpty {
            Text("No affected bodies are visible.").font(.caption).foregroundStyle(style.secondary)
        } else {
            let includesDownstream = bodies.contains { $0.version.featureId != command.id }
            if includesDownstream {
                Text("Showing the result after downstream features.")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            let names = BodyDisplayNames(document.displayPart.package.manifest.bodies)
            let title = includesDownstream && bodies.count == 1
                ? "Preview · \(names.label(for: bodies[0].id))" : "Preview Geometry"
            geometrySummary(bodies, title: title, showBreakdown: true)
        }
        if document.removedBodyCount > 0 { removedBodySummary }
    }

    @ViewBuilder private func geometrySummary(_ bodies: [EvaluatedBody], fallback: SolidScene? = nil,
                                             title: String = "Geometry", showBreakdown: Bool = false) -> some View {
        if !bodies.isEmpty || fallback != nil { Text(title).font(.headline) }
        if bodies.count > 1 {
            LabeledContent("Solids", value: bodies.count.formatted())
            LabeledContent("Total body volume", value: volume(totalVolume(of: bodies)))
                .accessibilityIdentifier("solid-volume")
            if showBreakdown {
                DisclosureGroup("Result bodies") {
                    let names = BodyDisplayNames(document.displayPart.package.manifest.bodies)
                    ForEach(bodies) { body in
                        LabeledContent(names.label(for: body.id), value: volume(body.scene.properties.volume))
                    }
                }
            }
        } else if let p = (bodies.first?.scene ?? fallback)?.properties {
            let length = p.maximum - p.minimum
            LabeledContent("Solids", value: p.solidCount.formatted())
            LabeledContent("Volume", value: volume(p.volume))
                .accessibilityIdentifier("solid-volume")
            LabeledContent("Width", value: dimension(length.x))
            LabeledContent("Depth", value: dimension(length.y))
            LabeledContent("Height", value: dimension(length.z))
        }
    }

    private var removedBodySummary: some View {
        LabeledContent("Bodies removed", value: document.removedBodyCount.formatted())
            .font(.caption).foregroundStyle(style.secondary)
    }

    @ViewBuilder private var properties: some View {
        let feature = document.selectedFeature != nil
        let result = feature ? document.focusedBody : nil
        let title = result.map { document.bodyDisplayNames.label(for: $0.id, includingVisibility: true) } ?? "Geometry"
        geometrySummary(document.inspectedBodies, fallback: feature ? nil : document.legacyViewportScene,
                        title: title, showBreakdown: feature)
        unitPicker
        Divider()
        HStack {
            Button("Open STEP", action: openSTEP)
            Menu("Export") {
                Button("STEP…") { document.chooseExport(.step) }
                Button("STL…") { document.chooseExport(.stl) }
            }.disabled(!document.canChooseExport)
        }
        Text("OCCT \(document.geometry.version)").font(.caption).foregroundStyle(.secondary)
    }

    private var unitPicker: some View {
        Picker("Units", selection: Binding(get: { document.unit }, set: { document.setUnits($0) })) {
            ForEach(LengthUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.disabled(document.editing)
    }

    private func dimension(_ millimeters: Double) -> String {
        "\(Dimensions.format(millimeters, unit: document.unit)) \(document.unit.rawValue)"
    }

    private func totalVolume(of bodies: [EvaluatedBody]) -> Double {
        bodies.reduce(0) { $0 + $1.scene.properties.volume }
    }

    private func volume(_ cubicMillimeters: Double) -> String {
        let unit = document.unit
        let value = cubicMillimeters / pow(unit.multiplier, 3)
        return "\(Dimensions.formatMeasurement(value, fractionDigits: 3)) \(unit.rawValue)³"
    }

}

private extension View {
    func modelInput(_ field: ModelInputError.Field, issue: ModelInputError?, tint: Color) -> some View {
        inputFeedback(issue.flatMap { $0.fields.contains(field) ? $0.message : nil }, tint: tint)
            .id(field)
    }
}
