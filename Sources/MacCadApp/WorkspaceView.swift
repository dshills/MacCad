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

struct NavigatorFilter {
    private let terms: [String]

    init(_ query: String) {
        terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
    }

    var isActive: Bool { !terms.isEmpty }

    func matches(_ labels: String...) -> Bool {
        matches(labels)
    }

    func matches(_ labels: [String]) -> Bool {
        terms.allSatisfy { term in labels.contains { $0.localizedStandardContains(term) } }
    }

    func matchesAssembly(_ names: [String], visibility: String) -> Bool {
        guard isActive else { return true }
        let phrase = terms.joined(separator: " ")
        if names.contains(where: { $0.localizedStandardContains(phrase) }) { return true }
        func isVisibility(_ term: String) -> Bool {
            ["visible", "hidden"].contains(term.lowercased())
        }
        let qualifiers = terms.filter(isVisibility)
        guard !qualifiers.isEmpty, qualifiers.allSatisfy({ $0.caseInsensitiveCompare(visibility) == .orderedSame }) else {
            return false
        }
        let name = terms.filter { !isVisibility($0) }.joined(separator: " ")
        return name.isEmpty || names.contains { $0.localizedStandardContains(name) }
    }
}

struct AssemblyNavigator {
    struct GroupID: Hashable {
        let importFeature: CADID
        let path: [String]
    }

    enum Item: Hashable {
        case group(GroupID)
        case body(CADID)
    }

    struct Group {
        let title: String
        var children: [Item] = []
        var bodies: Set<CADID> = []
    }

    struct Row: Identifiable {
        let id: Item
        let depth: Int
        let title: String?
    }

    private(set) var roots: [Item] = []
    private(set) var groups: [GroupID: Group] = [:]
    private(set) var labelsByBody: [CADID: [String]] = [:]

    init(features: [Feature], activeBodies: Set<CADID>) {
        for feature in features {
            guard case .importSTEP(let source, let parts) = feature.parameters,
                  parts.contains(where: { $0.instancePath.count > 1 && activeBodies.contains($0.bodyId) }) else { continue }
            let root = GroupID(importFeature: feature.id, path: [])
            roots.append(.group(root))
            groups[root] = Group(title: source.isEmpty ? feature.name : source)
            let slots = parts.reduce(into: [[String]: Int]()) { $0[$1.instancePath, default: 0] += 1 }
            for part in parts where activeBodies.contains(part.bodyId) {
                var parent = root
                var labels = [groups[root]?.title ?? source]
                groups[root]?.bodies.insert(part.bodyId)
                let branchLength = part.instancePath.count - (slots[part.instancePath] == 1 ? 1 : 0)
                // STEP import supports depths 0...64. Bound traversal of older package metadata too.
                let end = min(65, max(0, branchLength))
                for index in 0..<end {
                    let id = GroupID(importFeature: feature.id, path: Array(part.instancePath.prefix(index + 1)))
                    if groups[id] == nil {
                        let name = part.instanceNames.indices.contains(index) ? part.instanceNames[index] : ""
                        let number = (groups[parent]?.children.count ?? 0) + 1
                        groups[id] = Group(title: name.isEmpty ? "Assembly \(number)" : name)
                        groups[parent]?.children.append(.group(id))
                    }
                    groups[id]?.bodies.insert(part.bodyId)
                    if let title = groups[id]?.title { labels.append(title) }
                    parent = id
                }
                if let name = part.instanceNames.last, !name.isEmpty, name != labels.last { labels.append(name) }
                labelsByBody[part.bodyId] = labels
                groups[parent]?.children.append(.body(part.bodyId))
            }
        }
    }

    func rows(matching: Set<CADID>, collapsed: Set<GroupID>) -> [Row] {
        var rows: [Row] = []
        func append(_ items: [Item], depth: Int) {
            let titleCounts = items.reduce(into: [String: Int]()) { counts, item in
                if case .group(let id) = item, let group = groups[id] { counts[group.title, default: 0] += 1 }
            }
            var occurrences: [String: Int] = [:]
            for item in items {
                switch item {
                case .body(let id):
                    if matching.contains(id) { rows.append(Row(id: item, depth: depth, title: nil)) }
                case .group(let id):
                    guard let group = groups[id] else { continue }
                    occurrences[group.title, default: 0] += 1
                    guard !group.bodies.isDisjoint(with: matching) else { continue }
                    let title = titleCounts[group.title] == 1 ? group.title
                        : "\(group.title) (\(occurrences[group.title, default: 1]))"
                    rows.append(Row(id: item, depth: depth, title: title))
                    if !collapsed.contains(id) { append(group.children, depth: depth + 1) }
                }
            }
        }
        append(roots, depth: 0)
        return rows
    }

    var breadcrumbsByBody: [CADID: [String]] {
        var result: [CADID: [String]] = [:]
        var path: [String] = []
        for row in rows(matching: Set(labelsByBody.keys), collapsed: []) {
            if path.count > row.depth { path.removeLast(path.count - row.depth) }
            switch row.id {
            case .group:
                if let title = row.title { path.append(title) }
            case .body(let id):
                result[id] = path
            }
        }
        return result
    }
}

struct FeatureReferences {
    struct Link: Identifiable {
        let id: CADID
        let title: String
        let state: FeatureState?
    }

    struct Input: Identifiable {
        let id: Int
        let label: String
        let detail: String?
        let producer: Link?
        let missingProducer: Bool
    }

    struct Dependent: Identifiable {
        let feature: Link
        let roles: [String]
        var id: CADID { feature.id }
    }

    private enum Role: String {
        case datum = "Sketch plane", profile = "Profile", target = "Target body", tool = "Tool body"
        case face = "Support face", edge = "Edge", pathNormal = "Path-normal plane", projectedEdge = "Projected edge"
        case vertex = "Sketch plane vertex", holeLayout = "Layout sketch"

        init(_ input: FeatureInput, for parameters: Feature.Parameters) {
            self = switch input {
            case .datum: .datum
            case .pathNormal: .pathNormal
            case .profile:
                if case .hole = parameters { .holeLayout } else { .profile }
            case .target: .target
            case .tool: .tool
            case .face: .face
            case .edge: .edge
            case .vertex: .vertex
            case .projectedEdge: .projectedEdge
            }
        }
    }

    let inputs: [Input]
    let dependents: [Dependent]

    init(_ feature: Feature, in part: PartEvaluation) {
        let features = part.package.manifest.features
        let links = Self.links(in: part)
        let names = BodyDisplayNames(part.package.manifest.bodies)
        let bodyIDs = Set(part.package.manifest.bodies.map(\.id))
        let edgeInputs = feature.inputs.indices.filter { Role(feature.inputs[$0], for: feature.parameters) == .edge }
        let showsFaceOrdinals = switch feature.parameters {
        case .draft, .twoDistanceChamfer, .distanceAngleChamfer, .hole: true
        default: feature.isMidplaneSketch || feature.isAngledSketch
        }
        inputs = feature.inputs.enumerated().compactMap { index, input in
            let role = Role(input, for: feature.parameters)
            if role == .edge && index != edgeInputs.first { return nil }
            let label: String = switch (role, feature.parameters) {
            case (.target, .bodyPattern), (.target, .bodyMirror): "Source body"
            case (.face, .bodyPattern): "Pattern face"
            case (.datum, .bodyMirror): "Mirror plane"
            case (.face, .bodyMirror): "Mirror face"
            case (.datum, .bodySplit): "Split plane"
            case (.face, .bodySplit): "Split face"
            case (.face, .shell): "Opening face"
            case (.face, .draft): index == 1 ? "Neutral face" : "Drafted wall"
            case (.face, .twoDistanceChamfer), (.face, .distanceAngleChamfer): "Reference face"
            case (.face, .sketch) where feature.isMidplaneSketch: index == 0 ? "First midplane face" : "Second midplane face"
            case (.face, .sketch) where feature.isAngledSketch: "Reference face"
            case (.edge, .sketch) where feature.isAngledSketch: "Hinge edge"
            case (.edge, .revolve): "Axis edge"
            case (.vertex, .sketch): VertexPlaneDraft.Slot(rawValue: index)?.label ?? role.rawValue
            case (.profile, .loft), (.profile, .hollowLoft): "Section \(index + 1)"
            case (.profile, .sweep): index == 0 ? "Section sketch" : "Path sketch"
            case (.face, .extrude(let parameters)) where parameters.extent == .toFace: "End face"
            case (.face, .hole): index == 2 ? "End face" : "Entry face"
            case (.tool, .boolean) where feature.booleanTools.count > 1: "Tool \(index)"
            case (.edge, _) where edgeInputs.count > 1: "\(edgeInputs.count) edge references"
            default: role.rawValue
            }
            let producer = input.producer.flatMap { links[$0] }
            let detail: String?
            switch input {
            case .datum(let plane):
                detail = "\(plane.rawValue) datum"
            case .pathNormal(let path, let segment, let endpoint):
                let segments = part.sketches[path]?.solution.sketch.entities.filter(SweepParameters.isPathSegment)
                if let segments, let index = segments.firstIndex(where: { $0.id == segment }) {
                    let sketch: SketchParameters? = if case .sketch(let parameters) = feature.parameters { parameters } else { nil }
                    let position = endpoint.positionTitle(on: segments[index].curve, angle: sketch?.pathAngle,
                                                          distance: sketch?.pathDistance, unit: part.package.manifest.displayLengthUnit)
                    detail = "Segment \(index + 1) · \(position)"
                } else {
                    detail = "Path segment unavailable"
                }
            case .profile:
                detail = nil
            case .target(let version), .tool(let version), .face(let version, _), .edge(let version, _), .vertex(let version, _),
                    .projectedEdge(let version, _, _):
                if bodyIDs.contains(version.bodyId) {
                    let name = names.label(for: version.bodyId)
                    if showsFaceOrdinals, case .face(_, let key) = input,
                       let mesh = part.versions[version]?.scene.mesh,
                       let ordinal = mesh.faceReferences.first(where: { $0.value == mesh.preferredFaceReference(key) })?.key {
                        detail = "\(name) · Face \(ordinal)"
                    } else if feature.isAngledSketch, case .edge(_, let key) = input,
                              let mesh = part.versions[version]?.scene.mesh,
                              let ordinal = mesh.edgeReferences.first(where: { $0.value == mesh.preferredEdgeReference(key) })?.key {
                        detail = "\(name) · Edge \(ordinal)"
                    } else if case .projectedEdge(_, let key, _) = input,
                              let mesh = part.versions[version]?.scene.mesh,
                              let ordinal = mesh.edgeReferences.first(where: { $0.value == mesh.preferredEdgeReference(key) })?.key {
                        detail = "\(name) · Edge \(ordinal)"
                    } else if case .vertex(_, let key) = input, let mesh = part.versions[version]?.scene.mesh {
                        let ordinal = mesh.vertexReferences.first(where: { $0.value == key })?.key
                        detail = ordinal.map { "\(name) · Vertex \($0)" } ?? "\(name) · Vertex unavailable"
                    } else {
                        detail = producer != nil && part.versions[version] == nil ? "\(name) · Version unavailable" : name
                    }
                } else {
                    detail = "Deleted body"
                }
            }
            return Input(id: index, label: label, detail: detail, producer: producer,
                         missingProducer: input.producer != nil && producer == nil)
        }
        dependents = features.compactMap { candidate in
            var roles: [Role] = []
            for input in candidate.inputs where input.producer == feature.id {
                let role = Role(input, for: candidate.parameters)
                if !roles.contains(role) { roles.append(role) }
            }
            guard !roles.isEmpty, let link = links[candidate.id] else { return nil }
            return Dependent(feature: link, roles: roles.map(\.rawValue))
        }
    }

    static func links(in part: PartEvaluation) -> [CADID: Link] {
        let features = part.package.manifest.features
        let counts = features.reduce(into: [String: Int]()) { $0[$1.name, default: 0] += 1 }
        return Dictionary(uniqueKeysWithValues: features.enumerated().map { index, feature in
            let title = counts[feature.name] == 1 ? feature.name : "\(feature.name) · Feature \(index + 1)"
            return (feature.id, Link(id: feature.id, title: title, state: part.states[feature.id]))
        })
    }
}

struct WorkspaceView: View {
    @ObservedObject var document: SceneDocument
    let openSTEP: () -> Void
    let exportToFile: (SceneDocument.ExchangeFormat, String, [GeometryService.ExchangeBody]) -> Void
    @State private var featureName = ""
    @State private var bodyRename = BodyRenameDraft()
    @FocusState private var renameFocus: RenameField?
    @State private var navigatorQuery = ""
    @State private var groupBodiesByAssembly = false
    @State private var collapsedAssemblies: Set<AssemblyNavigator.GroupID> = []
    @FocusState private var navigatorSearchFocused: Bool
    @State private var subshape = SceneDocument.Pick.Kind.edge
    @State private var addSelection = false
    @State private var showsSubshapes = false
    @State private var showsHolePatternPositions = false
    @State private var showsFeatureReferences = false
    @State private var showsIntermediateBlockers = false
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
            if let insertion = document.featureInsertion {
                insertionBar(anchor: insertion.anchor, continuingBody: insertion.continuingBody)
                Divider()
            }
            GeometryReader { geometry in
                let ledgerWidth = if document.isEditingParameters {
                    max(300, min(460, geometry.size.width - 365))
                } else {
                    max(300, geometry.size.width * 0.32)
                }
                let idealWidth = document.isEditingParameters ? ledgerWidth : max(300, geometry.size.width * 0.31)
                HSplitView {
                    ledger.frame(minWidth: 300, idealWidth: idealWidth, maxWidth: ledgerWidth)
                    viewport.frame(minWidth: 365, maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .onChange(of: document.selectedRecord?.name, initial: true) { _, name in featureName = name ?? "" }
        .onChange(of: bodyRenameTarget, initial: true) { _, target in bodyRename.update(target) }
        .onChange(of: document.selectedFeature) { _, _ in
            featureName = document.selectedRecord?.name ?? ""
            showsIntermediateBlockers = false
        }
        .onChange(of: document.navigatorSearchRequest) { _, _ in navigatorSearchFocused = true }
        .onChange(of: document.canFindInNavigator) { _, available in
            if !available { navigatorSearchFocused = false }
        }
        .onChange(of: document.command?.id) { _, id in
            if inlineScrub != id { inlineScrub = nil }
            if modelFocus?.feature != id { modelFocus = nil }
        }
        .onChange(of: document.error) { _, error in
            if let error { AccessibilityNotification.Announcement("Error. " + error).post() }
        }
        .onChange(of: document.canApplyPreview) { _, preview in
            if preview {
                let action = document.featureInsertion == nil ? "Apply or cancel." : "Review the insertion or cancel."
                AccessibilityNotification.Announcement("Preview ready. " + action).post()
            }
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

    private func insertionBar(anchor: CADID, continuingBody: Bool) -> some View {
        let name = document.part.package.manifest.features.first { $0.id == anchor }?.name ?? "Selected Feature"
        return HStack(spacing: 12) {
            Label("Inserting Before \(name)", systemImage: "arrow.turn.down.right")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .help("Inserting Before \(name)")
                .accessibilityIdentifier("feature-insertion-anchor")
            Spacer(minLength: 0)
            Toggle("Continue Body History", isOn: Binding(get: { continuingBody }, set: document.setInsertionContinuesBody))
                .toggleStyle(.checkbox)
                .fixedSize()
                .disabled(!document.canStartFeature)
                .help("Pass the new body version to its next modifying feature when possible.")
            if document.canStartFeature {
                Button("Cancel Insertion", action: document.cancelEditing)
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(style.linear.opacity(0.10))
    }

    private func openExportSavePanel() {
        guard let (format, name, bodies) = pendingExport else { return }
        pendingExport = nil
        exportToFile(format, name, bodies)
    }

    private var ledger: some View {
        VStack(spacing: 0) {
            if document.sketch != nil || document.isChoosingSketchPlane || document.pathPlane != nil
                || document.midplane != nil || document.angledPlane != nil || document.vertexPlane != nil
                || (document.command != nil && !isInlineScrubbing) || document.faceRepair != nil
                || document.confirmation != nil || document.isEditingParameters || document.featureMove != nil
                || !document.importIssues.isEmpty {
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
            } else if document.isEditingParameters {
                if document.isPreviewing {
                    ledgerStatus("Preview · Updating", icon: "arrow.clockwise", color: style.count)
                } else if document.preview != nil {
                    if !document.showsUncommittedGeometry {
                        ledgerStatus("Current geometry", icon: "eye", color: style.secondary)
                    } else if document.canApplyPreview {
                        ledgerStatus("Preview · Uncommitted", icon: "eye", color: style.count)
                    } else {
                        ledgerStatus("Previous preview", icon: "exclamationmark.circle", color: style.invalid)
                    }
                }
            } else if let sketch = document.sketch {
                let preview = document.sketchGeometryPreview
                let displayed = preview?.session ?? sketch
                let status = displayed.status
                let checkingPreview = document.hasSketchPreviewCommand && document.isPreviewing
                let title: String = if document.isSolvingSketchDraft {
                    "Solving sketch…"
                } else if checkingPreview {
                    "Checking preview…"
                } else if displayed.draft.entities.isEmpty {
                    "Empty sketch"
                } else if let count = displayed.degreesOfFreedom {
                    count == 0 ? "Fully constrained · 0 DOF" : "\(count) DOF remaining"
                } else {
                    status?.rawValue ?? "Degrees of freedom unavailable"
                }
                let solved = status == .fullyConstrained && !document.isSolvingSketchDraft && !checkingPreview
                let previousPreview = (document.sketchMove?.previewIsCurrent == false || document.sketchPattern?.previewIsCurrent == false
                                       || document.sketchMirror?.previewIsCurrent == false)
                    && !checkingPreview && preview != nil
                let displayedTitle = if previousPreview { "Previous preview · \(title)" }
                    else if preview != nil { "Preview · \(title)" }
                    else { title }
                ledgerStatus(displayedTitle, icon: solved && !previousPreview ? "checkmark.circle" : "scope",
                             color: solved && !previousPreview ? style.valid : style.count)
            } else if document.isPreviewing {
                ledgerStatus("Preview · Updating", icon: "arrow.clockwise", color: style.count)
            } else if document.preview != nil {
                if !document.canApplyPreview {
                    let message = document.inputIssue?.fields.isEmpty == false ? "Fix marked inputs" : "Edit inputs to retry"
                    ledgerStatus("Previous preview · \(message)", icon: "exclamationmark.circle", color: style.invalid)
                } else {
                    ledgerStatus("Preview · Uncommitted", icon: "eye", color: style.count)
                }
            } else if document.measurementMode == nil, document.canStartFeature {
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
            if let sketch = document.sketch {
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
                Button("Project Edge", systemImage: "link") { document.beginSketchProjection() }
                    .disabled(!document.canProjectSketchEdge)
                Button("Project Face Boundary", systemImage: "square.dashed") {
                    document.beginSketchProjection(faceBoundary: true)
                }
                .disabled(!document.canProjectSketchFaceBoundary)
                Spacer()
                historyControls(sketch: true)
                Button("Fit", action: document.fit)
            } else if document.inspectingSolidDuringSketch && document.confirmation == nil {
                if let projection = document.sketchEdgeProjection {
                    Text(projection.faceBoundary ? "Pick a parallel face" : "Pick an edge to project")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Sketch draft open").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                solidViewControls
            } else {
                Picker("Datum", selection: $document.sketchDatum) {
                    ForEach(DatumPlane.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().accessibilityLabel("Sketch datum plane").disabled(!document.canStartFeature)
                Button { document.beginSketch(plane: document.sketchDatum) } label: { Image(systemName: "square.and.pencil") }
                    .disabled(!document.canStartFeature)
                    .help("New sketch on the selected datum").accessibilityLabel("New Sketch")
                Button(action: document.chooseSketchPlane) { Image(systemName: "viewfinder") }
                    .disabled(!document.canStartFeature)
                    .help("Choose a datum, planar face, or construction plane").accessibilityLabel("Pick Sketch Plane")
                Button("Sketch on Face") { document.beginSketch(onFace: true) }
                    .disabled(!document.canStartFeature || !document.canSketchOnFace)
                    .help("Select one planar face to sketch on it")
                Divider().frame(height: 18)
                Button("Extrude") { document.beginCommand(.extrude) }.disabled(!document.canBegin(.extrude))
                Button("Hole") { document.beginCommand(.hole) }.disabled(!document.canBegin(.hole))
                    .help("Select one planar face to place a hole")
                Menu("Model") {
                    Button("Find Command…", action: document.showCommandSearch).disabled(!document.canFindCommand)
                    Button("Parameters…", action: document.beginParameterEditing).disabled(!document.canEditParameters)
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
                historyControls(sketch: false)
                solidViewControls
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func historyControls(sketch: Bool) -> some View {
        let undo = sketch ? "Undo Sketch Edit" : "Undo"
        let redo = sketch ? "Redo Sketch Edit" : "Redo"
        return Group {
            Button(action: document.undo) { Image(systemName: "arrow.uturn.backward") }
                .disabled(!document.canUndo).accessibilityLabel(undo).help(undo)
            Button(action: document.redo) { Image(systemName: "arrow.uturn.forward") }
                .disabled(!document.canRedo).accessibilityLabel(redo).help(redo)
        }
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
        VStack(spacing: 0) {
            if document.hasNavigatorEntries { navigatorSearchField }
            navigatorList
        }
    }

    private var navigatorSearchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Filter features and bodies", text: $navigatorQuery)
                .textFieldStyle(.plain)
                .focused($navigatorSearchFocused)
                .onSubmit { navigatorSearchFocused = false }
                .accessibilityIdentifier("navigator-filter")
            if !navigatorQuery.isEmpty {
                Button {
                    navigatorQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear navigator filter")
            }
        }
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(style.window, in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .disabled(!document.canFindInNavigator)
    }

    private var navigatorList: some View {
        let part = document.authoringPart
        let upstreamFailures = part.upstreamFailures
        let records = part.package.manifest.bodies
        let recordsByID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        let names = BodyDisplayNames(records)
        let filter = NavigatorFilter(navigatorQuery)
        let history = part.package.manifest.features
        let features = history.filter { feature in
            filter.matches(feature.name, feature.parameters.title, part.states[feature.id]?.title ?? "Pending")
        }
        let hasAssemblies = history.contains { feature in
            guard case .importSTEP(_, let parts) = feature.parameters else { return false }
            return parts.contains { $0.instancePath.count > 1 && part.active[$0.bodyId] != nil }
        }
        let assembly = groupBodiesByAssembly && hasAssemblies
            ? AssemblyNavigator(features: history, activeBodies: Set(part.active.keys)) : nil
        let bodies = part.bodies.filter { body in
            let name = names.label(for: body.id)
            let visibility = recordsByID[body.id]?.visible == false ? "Hidden" : "Visible"
            if let path = assembly?.labelsByBody[body.id] {
                return filter.matchesAssembly(path + [name], visibility: visibility)
            }
            return filter.matches(name, visibility)
        }
        let bodiesByID = Dictionary(uniqueKeysWithValues: bodies.map { ($0.id, $0) })
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                if filter.isActive && features.isEmpty && bodies.isEmpty {
                    Text("No matching features or bodies").foregroundStyle(.secondary).font(.caption)
                }
                if !filter.isActive || !features.isEmpty {
                    Text("Features").font(.headline).accessibilityAddTraits(.isHeader)
                    if history.isEmpty {
                        Text("Start a sketch on a datum plane.").foregroundStyle(.secondary).font(.caption)
                    }
                }
                ForEach(features) { feature in
                    HStack(spacing: 5) {
                        Button {
                            document.selectFeature(feature.id)
                        } label: {
                            Label(feature.name, systemImage: document.selectedFeature == feature.id ? "checkmark.circle.fill" : feature.parameters.workspaceIcon)
                                .foregroundStyle(selectionColor(document.selectedFeature == feature.id))
                                .lineLimit(1)
                        }
                        .buttonStyle(.borderless).disabled(!document.canStartFeature)
                        .accessibilityLabel("\(feature.name), \(part.states[feature.id]?.title ?? "Pending")")
                        .accessibilityAddTraits(document.selectedFeature == feature.id ? .isSelected : [])
                        Spacer(minLength: 0)
                        if case .sketch = feature.parameters {
                            Button { document.toggleSketchVisibility(feature.id) } label: {
                                Image(systemName: part.sketchVisible(feature.id) ? "eye" : "eye.slash")
                            }.buttonStyle(.borderless).disabled(document.editing).accessibilityLabel((part.sketchVisible(feature.id) ? "Hide " : "Show ") + feature.name)
                        }
                    }
                    if let state = part.states[feature.id], state != .valid {
                        Label(state.title, systemImage: state == .suppressed ? "minus.circle" : "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(contrast == .increased ? Color.primary : Color.secondary)
                            .accessibilityHidden(true)
                    }
                }
                if !filter.isActive || !bodies.isEmpty || hasAssemblies {
                    if !filter.isActive || !features.isEmpty { Divider() }
                    HStack {
                        Text("Bodies").font(.headline).accessibilityAddTraits(.isHeader)
                        Spacer()
                        if hasAssemblies {
                            Toggle("By Assembly", isOn: $groupBodiesByAssembly)
                                .toggleStyle(.button)
                                .controlSize(.small)
                        }
                    }
                    if part.bodies.isEmpty {
                        Text(document.entry?.name ?? "No bodies").foregroundStyle(.secondary)
                    }
                }
                if let assembly {
                    let collapsed = filter.isActive ? [] : collapsedAssemblies
                    ForEach(assembly.rows(matching: Set(bodiesByID.keys), collapsed: collapsed)) { row in
                        Group {
                            switch row.id {
                            case .group(let id):
                                if let group = assembly.groups[id], let title = row.title {
                                    assemblyGroup(id, title: title, bodies: group.bodies, searching: filter.isActive)
                                }
                            case .body(let id):
                                if let body = bodiesByID[id] {
                                    bodyNavigationRow(body, name: names.label(for: id),
                                                      hidden: recordsByID[id]?.visible == false,
                                                      upstreamFailures: upstreamFailures[body.version] ?? [])
                                }
                            }
                        }
                        .padding(.leading, CGFloat(min(row.depth, 6)) * 10)
                    }
                }
                ForEach(bodies.filter { assembly?.labelsByBody[$0.id] == nil }) { body in
                    bodyNavigationRow(body, name: names.label(for: body.id), hidden: recordsByID[body.id]?.visible == false,
                                      upstreamFailures: upstreamFailures[body.version] ?? [])
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func assemblyGroup(_ id: AssemblyNavigator.GroupID, title: String, bodies: Set<CADID>, searching: Bool) -> some View {
        let expanded = searching || !collapsedAssemblies.contains(id)
        return HStack(spacing: 6) {
            Button {
                if expanded { collapsedAssemblies.insert(id) }
                else { collapsedAssemblies.remove(id) }
            } label: {
                Label(title, systemImage: expanded ? "chevron.down" : "chevron.right")
                    .lineLimit(1)
            }
            .disabled(searching)
            .help(title)
            .accessibilityLabel(expanded ? "Collapse \(title)" : "Expand \(title)")
            Spacer(minLength: 4)
            Button {
                document.isolateBodies(bodies)
            } label: {
                Image(systemName: "scope")
            }
            .disabled(!document.canIsolateBodies(bodies))
            .help("Isolate visible bodies in \(title)")
            .accessibilityLabel("Isolate \(title)")
        }
        .buttonStyle(.borderless)
        .font(.caption)
    }

    private func bodyNavigationRow(_ body: EvaluatedBody, name: String, hidden: Bool,
                                   upstreamFailures: [Feature]) -> some View {
        let checkingInterference = document.measurementMode == .clearance
        let second = checkingInterference && document.clearanceBodies.second == body.id
        let first = checkingInterference ? document.clearanceBodies.first : document.selectedBody
        let selected = first == body.id || second
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { document.selectBody(body.id) } label: {
                    Label(name, systemImage: selected ? "checkmark.circle.fill" : "cube")
                        .foregroundStyle(second && contrast != .increased ? style.count : selectionColor(selected))
                }
                .buttonStyle(.borderless)
                .disabled(!document.canStartFeature)
                .accessibilityLabel("\(name), \(hidden ? "hidden" : "visible")")
                .accessibilityAddTraits(selected ? .isSelected : [])
                Spacer()
                Button { document.toggleBodyVisibility(body.id) } label: {
                    if hidden && contrast == .increased {
                        Label("Hidden", systemImage: "eye.slash").font(.caption)
                    } else {
                        Image(systemName: hidden ? "eye.slash" : "eye")
                    }
                }
                .buttonStyle(.borderless)
                .disabled(document.editing)
                .accessibilityLabel((hidden ? "Show " : "Hide ") + name)
            }
            ForEach(upstreamFailures) { feature in
                Button {
                    document.selectFeature(feature.id)
                } label: {
                    Label("Upstream of \(feature.name)", systemImage: "exclamationmark.circle")
                        .font(.caption).lineLimit(1)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(contrast == .increased ? Color.primary : style.count)
                .disabled(!document.canStartFeature)
                .help(document.authoringPart.states[feature.id]?.message ?? feature.name)
                .padding(.leading, 17)
            }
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
        } else if document.isEditingParameters {
            ZStack(alignment: .topLeading) {
                DocumentParametersView(document: document)
                    .opacity(document.confirmation == nil ? 1 : 0)
                    .disabled(document.confirmation != nil)
                    .accessibilityHidden(document.confirmation != nil)
                if let candidate = document.confirmation { downstreamReview(candidate) }
            }
        } else if let candidate = document.confirmation {
            downstreamReview(candidate)
        } else if let move = document.featureMove {
            featureMoveInspector(move)
        } else if let repair = document.faceRepair {
            FaceReferenceInspector(document: document, repair: repair)
        } else if document.isChoosingSketchPlane {
            sketchPlaneInspector
        } else if let plane = document.pathPlane {
            pathPlaneInspector(plane)
        } else if let plane = document.midplane {
            midplaneInspector(plane)
        } else if let plane = document.angledPlane {
            angledPlaneInspector(plane)
        } else if let plane = document.vertexPlane {
            vertexPlaneInspector(plane)
        } else if let session = document.sketch {
            let offsetFocus = modelFocus?.feature == session.id && modelFocus?.field == .planeOffset
                ? modelFocus?.token : nil
            let projection = document.sketchEdgeProjection
            let mirror = document.sketchMirror
            let outline = document.sketchOutline
            let fillet = document.sketchFillet
            let paste = document.sketchPaste
            let move = document.sketchMove
            let showsSketchInspector = projection == nil && !document.hasSketchPreviewCommand
            ZStack(alignment: .topLeading) {
                SketchInspector(document: document, tools: document.sketchTools, session: session,
                                planeOffsetFocus: offsetFocus).id(session.id)
                    .opacity(showsSketchInspector ? 1 : 0)
                    .allowsHitTesting(showsSketchInspector)
                    .disabled(!showsSketchInspector)
                    .accessibilityHidden(!showsSketchInspector)
                if let projection {
                    SketchEdgeProjectionInspector(document: document, projection: projection, style: style)
                } else if let mirror {
                    SketchMirrorInspector(document: document, mirror: mirror, session: session, style: style)
                } else if let outline {
                    SketchOutlineInspector(document: document, outline: outline, session: session, style: style)
                } else if let fillet {
                    SketchCornerInspector(document: document, corner: fillet, session: session, style: style)
                } else if let paste {
                    SketchPasteInspector(document: document, paste: paste, style: style)
                } else if let move {
                    SketchMoveInspector(document: document, move: move, style: style)
                } else if let pattern = document.sketchPattern {
                    SketchPatternInspector(document: document, pattern: pattern, style: style)
                }
            }
        } else if let command = document.command, !isInlineScrubbing {
            modeling(command)
        } else if let mode = document.measurementMode {
            measurementInspector(mode)
        } else {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if let feature = document.selectedRecord { featureInspector(feature).id("selectedFeature") }
                        let part = document.authoringPart
                        if let id = document.selectedBody, let version = part.active[id], let body = part.versions[version] {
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
            Text("Pick a datum or planar face in the viewport, or choose a construction plane below.")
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
            Button("Normal to Path", systemImage: "line.diagonal", action: document.choosePathPlane)
                .disabled(!document.canChoosePathPlane)
                .help("Create a sketch plane perpendicular to the tangent at a path endpoint")
            Button("Midplane", systemImage: "square.split.1x2", action: document.chooseMidplane)
                .disabled(!document.canChooseMidplane)
                .help("Create a sketch halfway between two parallel faces")
            Button("At Angle", systemImage: "angle", action: document.chooseAngledPlane)
                .disabled(!document.canChooseAngledPlane)
                .help("Create a sketch plane that rotates around a straight edge")
            Button("Through Three Vertices", systemImage: "triangle", action: document.chooseVertexPlane)
                .disabled(!document.canChooseVertexPlane)
                .help("Create a sketch plane through three solid vertices")
            if let error = document.error { errorLabel(error) }
            Spacer()
            Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
        }
        .padding(14)
    }

    private func pathPlaneInspector(_ draft: PathPlaneDraft) -> some View {
        let paths = document.pathPlaneOptions(before: draft.sketchToReplace)
        let labels = FeatureReferences.links(in: document.authoringPart)
        let segments = paths.contains(where: { $0.id == draft.path }) ? document.sweepPathSegments(in: draft.path) : []
        let curve = segments.first { $0.id == draft.segment }?.curve
        let isCircle = curve?.kind == .circle
        let positions = curve.map(SketchPathEndpoint.supportedPositions) ?? [.start, .end]
        let title = draft.sketchToReplace == nil ? "Normal to Path" : "Edit Path Position"
        let position = Picker("Position", selection: Binding(get: { draft.endpoint }, set: { document.setPathPlaneEndpoint($0) })) {
            ForEach(positions, id: \.self) { endpoint in
                Text(endpoint.positionTitle(on: curve)).tag(endpoint)
            }
            if !positions.contains(draft.endpoint) { Text("Unavailable position").tag(draft.endpoint).disabled(true) }
        }
        .disabled(curve == nil)
        return VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text(isCircle ? "Positive angles run counterclockwise from the path sketch’s +X axis."
                 : "Pick a line, arc, spline, or circle. The section plane follows the tangent at the chosen position.")
                .font(.caption).foregroundStyle(style.secondary)
            Picker("Path sketch", selection: Binding(get: { draft.path }, set: { document.setPathPlanePath($0) })) {
                Text("Select a sketch").tag(nil as CADID?)
                if let path = draft.path, !paths.contains(where: { $0.id == path }) {
                    Text(labels[path].map { "\($0.title) · Unavailable" } ?? "Missing sketch")
                        .tag(Optional(path)).disabled(true)
                }
                ForEach(paths) { feature in
                    Text(labels[feature.id]?.title ?? feature.name).tag(Optional(feature.id))
                }
            }
            Picker("Segment", selection: Binding(get: { draft.segment }, set: { document.setPathPlaneSegment($0) })) {
                Text("Select a segment").tag(nil as CADID?)
                if let segment = draft.segment, !segments.contains(where: { $0.id == segment }) {
                    Text("Missing segment").tag(Optional(segment)).disabled(true)
                }
                ForEach(Array(segments.enumerated()), id: \.element.id) { index, entity in
                    Text("Segment \(index + 1) · \(entity.curve.kind.rawValue.capitalized)").tag(Optional(entity.id))
                }
            }
            .disabled(segments.isEmpty)
            if isCircle { position.pickerStyle(.segmented) }
            else { position }
            if isCircle, draft.endpoint == .customAngle { pathStationAngleField(draft) }
            if draft.endpoint.usesPathDistance { pathStationDistanceField(draft) }
            if document.viewportPathPlane != nil {
                Button("Look at Section Plane", systemImage: "viewfinder") {
                    document.lookAtPathPlane()
                }
            }
            if let issue = draft.currentAngleIssue ?? draft.currentDistanceIssue { errorLabel(issue) }
            Spacer()
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open Sketch", action: document.openPathPlaneSketch)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(document.viewportPathPlane == nil || draft.currentAngleIssue != nil
                              || draft.currentDistanceIssue != nil || document.isWorking)
            }
        }
        .padding(14)
    }

    private func pathStationAngleField(_ draft: PathPlaneDraft) -> some View {
        let scrub = if draft.angle.formula == nil && draft.angleIssue == nil {
            ModelDimensionField.Scrub(value: draft.angle.value, step: .pi / 180, bounds: SketchParameters.pathAngleRange) { value, _ in
                document.setPathPlaneAngle(Dimensions.formatAngle(value))
            }
        } else { nil as ModelDimensionField.Scrub? }
        let value = Binding(get: { draft.angleText }, set: { document.setPathPlaneAngle($0) })
        let settled = draft.angle.formula?.localized() ?? Dimensions.formatAngle(draft.angle.value)
        return LabeledContent("Angle (°)") {
            HStack(spacing: 5) {
                if draft.angle.formula != nil {
                    Image(systemName: "function").foregroundStyle(style.count).help(settled)
                }
                ModelDimensionField(label: "Path angle", value: value, submit: document.openPathPlaneSketch,
                                    cancel: { document.setPathPlaneAngle(settled) }, scrub: scrub,
                                    textColor: style.count, restoredValueOnEscape: settled)
                    .frame(height: 21)
                    .inputFeedback(draft.angleIssue, tint: style.invalid)
            }
        }
    }

    @ViewBuilder private func pathStationDistanceField(_ draft: PathPlaneDraft) -> some View {
        let unit = document.unit
        let settled = draft.distance.map(document.pathPlaneDistanceText) ?? ""
        let value = Binding(get: { draft.distanceText }, set: { document.setPathPlaneDistance($0) })
        let minimum = SketchParameters.pathDistanceRange.lowerBound
        let maximum = min(SketchParameters.pathDistanceRange.upperBound, (draft.segmentLength ?? 0) - minimum)
        let scrub: ModelDimensionField.Scrub? = if let distance = draft.distance, distance.formula == nil,
                                                  draft.distanceIssue == nil, maximum >= minimum {
            .init(value: distance.value, step: unit.multiplier, bounds: minimum...maximum) { newValue, _ in
                document.setPathPlaneDistance(document.pathPlaneDistanceText(SketchDimensionInput(value: newValue)))
            }
        } else { nil }
        if let length = draft.segmentLength {
            LabeledContent("Segment length", value: dimension(length))
        }
        LabeledContent("Distance (\(unit.rawValue))") {
            HStack(spacing: 5) {
                if draft.distance?.formula != nil {
                    Image(systemName: "function").foregroundStyle(style.linear).help(settled)
                }
                ModelDimensionField(label: "Path distance", value: value, submit: document.openPathPlaneSketch,
                                    cancel: { document.setPathPlaneDistance(settled) }, scrub: scrub, textColor: style.linear,
                                    restoredValueOnEscape: settled)
                    .frame(height: 21)
                    .inputFeedback(draft.distanceIssue, tint: style.invalid)
            }
        }
    }

    private func midplaneInspector(_ draft: MidplaneDraft) -> some View {
        let bodies = document.midplaneBodies(before: draft.sketchToReplace)
        return VStack(alignment: .leading, spacing: 11) {
            Text(draft.sketchToReplace == nil ? "Sketch on Midplane" : "Replace Midplane Faces")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text("Choose two parallel faces. The first sets the sketch’s initial normal.")
                .font(.caption).foregroundStyle(style.secondary)
            if bodies.isEmpty {
                Label("No earlier body has a planar face.", systemImage: "exclamationmark.triangle")
                    .font(.callout)
            } else {
                Picker("Pick in viewport", selection: Binding(get: { draft.focus }, set: { document.focusMidplane($0) })) {
                    ForEach(MidplaneDraft.Slot.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .help("Choose which face to pick in the viewport")
                .disabled(document.isWorking)
                ForEach(MidplaneDraft.Slot.allCases, id: \.self) { slot in
                    if slot == .second { Divider() }
                    midplaneFaceFields(draft[slot], slot: slot, bodies: bodies)
                }
            }
            if document.isWorking {
                ProgressView("Checking faces…").controlSize(.small)
            } else if let spacing = draft.spacing {
                let value = Dimensions.formatMeasurement(spacing / document.unit.multiplier, fractionDigits: 6)
                LabeledContent("Face separation", value: "\(value) \(document.unit.rawValue)").monospacedDigit()
            }
            if let error = document.error { errorLabel(error) }
            Spacer()
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open Sketch", action: document.openMidplaneSketch)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(draft.frame == nil || document.isWorking)
            }
        }
        .padding(14)
    }

    private func midplaneFaceFields(_ side: MidplaneDraft.Side, slot: MidplaneDraft.Slot, bodies: [EvaluatedBody]) -> some View {
        let names = document.bodyDisplayNames
        let mesh = bodies.first { $0.version == side.body }?.scene.mesh
        let faceKey = side.face.map { mesh?.preferredFaceReference($0) ?? $0 }
        return VStack(alignment: .leading, spacing: 6) {
            Picker("\(slot.rawValue) body", selection: Binding(get: { side.body }, set: { document.setMidplaneBody($0, for: slot) })) {
                Text("Choose a body").tag(nil as BodyVersion?)
                if let body = side.body, mesh == nil {
                    Text("Unavailable · \(names.label(for: body.bodyId))").tag(Optional(body)).disabled(true)
                }
                ForEach(bodies, id: \.version) { body in
                    Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.version))
                }
            }
            Picker("\(slot.rawValue) face", selection: Binding(get: { faceKey }, set: { document.setMidplaneFace($0, for: slot) })) {
                Text("Choose a face").tag(nil as String?)
                if let faceKey, mesh?.planarFaceKeys.contains(where: { mesh?.faceReferences[$0] == faceKey }) != true {
                    Text("Unavailable face").tag(Optional(faceKey)).disabled(true)
                }
                if let mesh {
                    ForEach(mesh.planarFaceKeys.sorted(), id: \.self) { ordinal in
                        if let key = mesh.faceReferences[ordinal] { Text("Face \(ordinal)").tag(Optional(key)) }
                    }
                }
            }
            .disabled(mesh == nil)
        }
        .disabled(document.isWorking)
    }

    private func vertexPlaneInspector(_ draft: VertexPlaneDraft) -> some View {
        let bodies = document.vertexPlaneBodies(before: draft.sketchToReplace)
        return VStack(alignment: .leading, spacing: 11) {
            Text(draft.sketchToReplace == nil ? "Sketch Through Three Vertices" : "Edit Plane Vertices")
                .font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    Text("Pick solid corners in the viewport or choose them below. Coordinates are in \(document.unit.rawValue).")
                        .font(.caption).foregroundStyle(style.secondary)
                    Picker("Pick in viewport", selection: Binding(get: { draft.focus }, set: document.focusVertexPlane)) {
                        ForEach(VertexPlaneDraft.Slot.allCases, id: \.self) { Text($0.label).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .help("Choose which vertex to pick in the viewport")
                    .disabled(document.isWorking)
                    ForEach(VertexPlaneDraft.Slot.allCases, id: \.self) { slot in
                        vertexPlaneFields(draft[slot], slot: slot, bodies: bodies)
                    }
                    if bodies.isEmpty { errorLabel("No earlier bodies have selectable vertices.") }
                    if document.isWorking {
                        ProgressView("Checking vertices…").controlSize(.small)
                    } else if draft.ready {
                        Label("Plane ready", systemImage: "checkmark.circle").font(.callout)
                    }
                    if let error = document.error { errorLabel(error) }
                    if !draft.ready && draft.placedFrame != nil {
                        Text("Showing the last valid plane.").font(.caption).foregroundStyle(style.secondary)
                    }
                }
            }
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Look at Plane") { document.lookAtVertexPlane() }
                    .disabled(draft.placedFrame == nil || document.isWorking)
                Button("Open Sketch", action: document.openVertexPlaneSketch)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(!draft.ready || document.isWorking)
            }
        }
        .padding(14)
    }

    private func vertexPlaneFields(_ point: VertexPlaneDraft.Point, slot: VertexPlaneDraft.Slot,
                                   bodies: [EvaluatedBody]) -> some View {
        let names = document.bodyDisplayNames
        let mesh = bodies.first { $0.version == point.body }?.scene.mesh
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text(slot.label).font(.callout.weight(.medium))
            Picker("\(slot.label) body", selection: Binding(get: { point.body }, set: { document.setVertexPlaneBody($0, for: slot) })) {
                Text("Choose a body").tag(nil as BodyVersion?)
                if let body = point.body, mesh == nil {
                    Text("Unavailable · \(names.label(for: body.bodyId))").tag(Optional(body)).disabled(true)
                }
                ForEach(bodies, id: \.version) { body in
                    Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.version))
                }
            }
            .labelsHidden()
            Picker("\(slot.label) vertex", selection: Binding(get: { point.key }, set: { document.setVertexPlaneKey($0, for: slot) })) {
                Text("Choose a vertex").tag(nil as String?)
                if let key = point.key, mesh?.vertexReferences.values.contains(key) != true {
                    Text("Unavailable vertex").tag(Optional(key)).disabled(true)
                }
                if let mesh {
                    ForEach(mesh.vertexReferences.keys.sorted(), id: \.self) { ordinal in
                        Text(vertexPlaneCornerLabel(ordinal, mesh: mesh)).tag(mesh.vertexReferences[ordinal])
                    }
                }
            }
            .labelsHidden()
            .disabled(mesh == nil)
        }
        .disabled(document.isWorking)
    }

    private func vertexPlaneCornerLabel(_ ordinal: UInt32, mesh: DisplayMesh) -> String {
        let point = mesh.worldPoint(mesh.corners[Int(ordinal) - 1]) / document.unit.multiplier
        let coordinates = [point.x, point.y, point.z].map { Dimensions.formatMeasurement($0, fractionDigits: 3) }
        return "Vertex \(ordinal) · (\(coordinates.joined(separator: ", ")))"
    }

    private func angledPlaneInspector(_ draft: AngledPlaneDraft) -> some View {
        let bodies = document.angledPlaneBodies(before: draft.sketchToReplace)
        let mesh = bodies.first { $0.version == draft.body }?.scene.mesh
        return VStack(alignment: .leading, spacing: 11) {
            Text(draft.sketchToReplace == nil ? "Sketch at Angle" : "Edit Angled Plane")
                .font(.headline).accessibilityAddTraits(.isHeader)
            Text("Choose a planar face and a straight edge on its boundary.")
                .font(.caption).foregroundStyle(style.secondary)
            if bodies.isEmpty {
                Text("No earlier body has a selectable planar face.")
                    .font(.callout).foregroundStyle(style.secondary)
            } else {
                angledPlaneSupportFields(draft, bodies: bodies, mesh: mesh)
            }
            if document.isWorking {
                ProgressView("Checking hinge…").controlSize(.small)
            } else if draft.face != nil && draft.eligibleEdges.isEmpty && document.error == nil {
                Text("Choose a face with a persistent straight edge.")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            Divider()
            angledPlaneAngleField(draft)
            if draft.hinge != nil {
                Text("Positive angles follow the right-hand rule along the arrow.")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            if let message = draft.angleIssue ?? document.error { errorLabel(message) }
            Spacer()
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Open Sketch", action: document.openAngledPlaneSketch)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(draft.frame == nil || draft.angleIssue != nil || document.isWorking)
            }
        }
        .padding(14)
    }

    private func angledPlaneSupportFields(_ draft: AngledPlaneDraft, bodies: [EvaluatedBody], mesh: DisplayMesh?) -> some View {
        let names = document.bodyDisplayNames
        let face = draft.face.map { mesh?.preferredFaceReference($0) ?? $0 }
        let edge = draft.edge.map { mesh?.preferredEdgeReference($0) ?? $0 }
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Pick in viewport", selection: Binding(get: { draft.picking }, set: { document.focusAngledPlane($0) })) {
                ForEach(AngledPlaneDraft.Picking.allCases, id: \.self) {
                    Text($0.rawValue).tag($0).disabled($0 == .edge && draft.eligibleEdges.isEmpty)
                }
            }
            .pickerStyle(.segmented)
            Picker("Body", selection: Binding(get: { draft.body }, set: { document.setAngledPlaneBody($0) })) {
                Text("Choose a body").tag(nil as BodyVersion?)
                if let body = draft.body, mesh == nil {
                    Text("Unavailable · \(names.label(for: body.bodyId))").tag(Optional(body)).disabled(true)
                }
                ForEach(bodies, id: \.version) { body in
                    Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.version))
                }
            }
            Picker("Planar face", selection: Binding(get: { face }, set: { document.setAngledPlaneFace($0) })) {
                Text("Choose a face").tag(nil as String?)
                if let face, mesh?.planarFaceKeys.contains(where: { mesh?.faceReferences[$0] == face }) != true {
                    Text("Unavailable face").tag(Optional(face)).disabled(true)
                }
                if let mesh {
                    ForEach(mesh.planarFaceKeys.sorted(), id: \.self) { ordinal in
                        if let key = mesh.faceReferences[ordinal] { Text("Face \(ordinal)").tag(Optional(key)) }
                    }
                }
            }
            .disabled(mesh == nil)
            Picker("Hinge edge", selection: Binding(get: { edge }, set: { document.setAngledPlaneEdge($0) })) {
                Text("Choose an edge").tag(nil as String?)
                if let edge, !document.angledPlaneEdgeKeys.contains(edge) {
                    Text("Unavailable edge").tag(Optional(edge)).disabled(true)
                }
                ForEach(draft.eligibleEdges, id: \.self) { ordinal in
                    if let key = mesh?.edgeReferences[ordinal] { Text("Edge \(ordinal)").tag(Optional(key)) }
                }
            }
            .disabled(draft.eligibleEdges.isEmpty)
        }
        .disabled(document.isWorking)
    }

    private func angledPlaneAngleField(_ draft: AngledPlaneDraft) -> some View {
        let scrub = if draft.angle.formula == nil && draft.angleIssue == nil {
            ModelDimensionField.Scrub(value: draft.angle.value, step: .pi / 180, bounds: SketchParameters.planeAngleRange) { value, _ in
                document.setAngledPlaneAngle(Dimensions.formatAngle(value))
            }
        } else { nil as ModelDimensionField.Scrub? }
        let angle = Binding(get: { draft.angleText }, set: { document.setAngledPlaneAngle($0) })
        let settledText = draft.angle.formula?.localized() ?? Dimensions.formatAngle(draft.angle.value)
        return LabeledContent("Angle (°)") {
            HStack(spacing: 5) {
                if draft.angle.formula != nil {
                    Image(systemName: "function").foregroundStyle(style.count).help(settledText)
                }
                ModelDimensionField(label: "Plane angle", value: angle, submit: document.openAngledPlaneSketch,
                                    cancel: { document.setAngledPlaneAngle(settledText) }, scrub: scrub,
                                    textColor: style.count, restoredValueOnEscape: settledText)
                    .frame(height: 21)
                    .inputFeedback(draft.angleIssue, tint: style.invalid)
            }
        }
    }

    private func downstreamReview(_ candidate: PartHistory.Candidate) -> some View {
        let issues = candidate.downstreamProblems
        let proposedLinks = FeatureReferences.links(in: candidate.result)
        let currentLinks = FeatureReferences.links(in: document.part)
        let move = document.featureMove
        let insertion = document.featureInsertion
        let position = move.flatMap { draft in
            draft.destination.map { featureMovePosition($0, in: featureMoveNeighbors(draft), links: currentLinks) }
        }
        let title = if insertion != nil { "Review Feature Insertion" }
            else if move != nil { "Review Feature Move" } else { "Downstream Features" }
        let applyTitle = if insertion != nil { issues.isEmpty ? "Insert Feature" : "Keep Insertion" }
            else if move != nil { issues.isEmpty ? "Apply Move" : "Keep Move" } else { "Keep Edit" }
        let section = blueprintSplit == nil ? viewportSection : nil
        let bodies = document.displayPart.visibleBodies
        let anyRetained = bodies.contains { section?.retainsAny(of: $0.scene.properties) ?? true }
        return VStack(alignment: .leading, spacing: 10) {
            Label(title,
                  systemImage: issues.isEmpty ? "arrow.up.arrow.down" : "exclamationmark.triangle")
                .font(.headline)
            if let insertion, let anchor = currentLinks[insertion.anchor] {
                LabeledContent("Proposed position", value: "Before \(anchor.title)").font(.caption)
                if let id = candidate.insertionContinuation, let nextFeature = proposedLinks[id] {
                    LabeledContent("Continues into", value: nextFeature.title).font(.caption)
                    if document.canFitContinuation(section: section) {
                        Button("Fit Continued Geometry", systemImage: "viewfinder") {
                            document.fitContinuation(section: section)
                        }
                        .buttonStyle(.borderless)
                        .font(.caption)
                        .help("Frame this feature in both Current and Proposed.")
                    }
                }
            } else if let move, let position, let feature = currentLinks[move.featureID] {
                Text(feature.title).font(.subheadline.weight(.medium))
                LabeledContent("Proposed position", value: position)
                    .font(.caption)
            }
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
            if !issues.isEmpty || (move == nil && insertion == nil) {
                Text("\(issues.count) affected \(issues.count == 1 ? "feature" : "features")")
                    .font(.caption).foregroundStyle(style.secondary)
            }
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
                            if let blocker = candidate.result.blockingReference(for: issue.id) {
                                let cause = proposedLinks[blocker.featureID]
                                let title = cause?.title ?? currentLinks[blocker.featureID]?.title ?? "Deleted feature"
                                let state = cause?.state?.title ?? "Deleted"
                                let label = state == "Deleted" && title == "Deleted feature" ? title : "\(title) · \(state)"
                                Label(label, systemImage: "arrow.turn.down.right")
                                    .font(.caption).foregroundStyle(style.secondary)
                                    .accessibilityLabel("\(blockingRole(blocker)). \(label)")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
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
            if document.canReturnToEditorFromReview {
                let title = if move != nil { "Back to Feature Move" }
                    else if document.isEditingParameters { "Back to Parameters" }
                    else if document.sketch != nil { "Back to Sketch" } else { "Back to Command" }
                Button(title, systemImage: "chevron.backward",
                       action: document.returnToEditorFromReview)
                    .buttonStyle(.borderless)
            }
            HStack {
                if insertion != nil {
                    Button("Cancel Insertion", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                } else {
                    Button("Cancel Change", action: document.cancelSketchEditing).keyboardShortcut(.cancelAction)
                }
                Spacer()
                Button(applyTitle, action: document.keepChange).buttonStyle(.borderedProminent)
            }
        }.padding(14)
    }

    private func featureMoveNeighbors(_ move: FeatureMoveDraft) -> [Feature] {
        document.part.package.manifest.features.filter { $0.id != move.featureID }
    }

    private func featureMovePosition(_ index: Int, in neighbors: [Feature], links: [CADID: FeatureReferences.Link]) -> String {
        if neighbors.indices.contains(index) {
            let next = neighbors[index]
            return "Before \(links[next.id]?.title ?? next.name)"
        }
        if let last = neighbors.last { return "After \(links[last.id]?.title ?? last.name)" }
        return "End of History"
    }

    private func featureMoveInspector(_ move: FeatureMoveDraft) -> some View {
        let links = FeatureReferences.links(in: document.part)
        let neighbors = featureMoveNeighbors(move)
        let destinations = move.bounds.allowed.filter { $0 != move.bounds.currentIndex }
        let destination = Binding(get: { move.destination }, set: { document.setFeatureMoveDestination($0) })
        return VStack(alignment: .leading, spacing: 10) {
            Text("Move Feature in History").font(.headline)
            if let feature = links[move.featureID] { Text(feature.title).font(.subheadline.weight(.medium)) }
            LabeledContent("Current position", value: "\(move.bounds.currentIndex + 1) of \(neighbors.count + 1)")
            Picker("Destination", selection: destination) {
                Text("Choose a position").tag(nil as Int?)
                ForEach(destinations, id: \.self) { index in
                    Text(featureMovePosition(index, in: neighbors, links: links)).tag(Optional(index))
                }
            }
            .disabled(document.isWorking)
            if let producer = move.bounds.lastProducer.flatMap({ links[$0] }) {
                Label("After required input \(producer.title)", systemImage: "link")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            if let dependent = move.bounds.firstDependent.flatMap({ links[$0] }) {
                Label("Before dependent \(dependent.title)", systemImage: "link")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            if document.isWorking {
                ProgressView("Rebuilding history…").controlSize(.small)
            } else if let message = document.error {
                errorLabel(message)
            }
            Spacer(minLength: 0)
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview Move", action: document.previewFeatureMove)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(move.destination == nil || document.isWorking)
            }
        }
        .padding(14)
    }

    private func featureInspector(_ feature: Feature) -> some View {
        let part = document.authoringPart
        return VStack(alignment: .leading, spacing: 8) {
            Text(feature.name).font(.headline)
            if let state = part.states[feature.id], let message = state.message {
                Label(message, systemImage: "exclamationmark.link").foregroundStyle(style.count)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if case .importSTEP = feature.parameters {} else {
                let blocked = part.states[feature.id]?.title == "Blocked"
                Button(blocked ? "Replace Reference" : "Edit Feature", action: document.editSelected)
                    .buttonStyle(.borderedProminent)
                    .disabled(document.editing)
                if blocked { blockingTrail(for: feature.id) }
                if !blocked && feature.isAngledSketch {
                    Button("Edit Angled Plane", action: document.editAngledPlane)
                        .disabled(document.editing)
                } else if !blocked && feature.isMidplaneSketch {
                    Button("Replace Midplane Faces", action: document.replaceSketchMidplane)
                        .disabled(document.editing)
                } else if !blocked && feature.isThreeVertexSketch {
                    Button("Edit Plane Vertices", action: document.editVertexPlane)
                        .disabled(document.editing)
                } else if !blocked, case .hole(let hole) = feature.parameters, hole.depth == .toFace {
                    HStack {
                        Button("Replace Entry Face", action: document.replaceSelectedFace)
                        Button("Replace End Face", action: document.replaceSelectedHoleEndFace)
                    }
                    .disabled(document.editing)
                } else if !blocked && feature.inputs.contains(where: { if case .face = $0 { true } else { false } }) {
                    Button("Replace Face", action: document.replaceSelectedFace)
                        .disabled(document.editing)
                }
            }
            if document.canStartFeature, case .sketch = feature.parameters {
                if !document.editing, case .pathNormal? = feature.inputs.first,
                   part.states[feature.id]?.title != "Blocked" {
                    Button("Edit Path Position", action: document.replaceSketchPathPlane)
                }
                if !document.sweepPathSegments(in: feature.id).isEmpty {
                    Button("Sketch Normal to Path", action: document.choosePathPlane)
                }
            }
            if document.featureInsertion == nil {
                Button("Insert Before…", systemImage: "arrow.turn.down.right", action: document.beginFeatureInsertion)
                    .disabled(!document.canInsertBeforeSelectedFeature)
                    .help("Add a feature at this point in history")
            }
            if part.package.manifest.features.count > 1 {
                Button("Move in History…", systemImage: "arrow.up.arrow.down", action: document.beginFeatureMove)
                    .disabled(document.editing || !document.canMoveSelectedFeature)
            }
            TextField("Feature name", text: $featureName)
                .focused($renameFocus, equals: .feature)
                .onSubmit {
                    guard let accepted = document.renameSelected(featureName) else { return }
                    featureName = accepted
                    renameFocus = nil
                }
                .disabled(document.editing)
            HStack {
                Button(feature.enabled ? "Suppress" : "Unsuppress", action: document.toggleSuppressed)
                Button("Delete", role: .destructive, action: document.deleteSelected)
            }.disabled(document.editing)
            featureParameters(feature)
            if document.canStartFeature, let feedback = part.patternCutDiagnostics[feature.id],
               let pattern = cutPattern(of: feature.parameters) {
                patternFeedback(feedback, pattern: pattern)
            }
            if document.canStartFeature {
                featureReferences(feature)
            }
            Divider()
        }
    }

    @ViewBuilder private func blockingTrail(for feature: CADID) -> some View {
        let part = document.authoringPart
        let path = part.blockingPath(for: feature)
        if let direct = path.first {
            let links = FeatureReferences.links(in: part)
            VStack(alignment: .leading, spacing: 6) {
                Text("Why Blocked").font(.subheadline.weight(.semibold))
                blockingStep(direct, link: links[direct.featureID])
                if path.count > 2 {
                    DisclosureGroup("\(path.count - 2) intermediate \(path.count == 3 ? "step" : "steps")",
                                    isExpanded: $showsIntermediateBlockers) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(path.dropFirst().dropLast()), id: \.featureID) { step in
                                blockingStep(step, link: links[step.featureID])
                            }
                        }
                        .padding(.leading, 10)
                    }
                    .font(.caption)
                }
                if let earliest = path.last, path.count > 1 {
                    blockingStep(earliest, link: links[earliest.featureID])
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func blockingStep(_ blocker: BlockingReference, link: FeatureReferences.Link?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(blockingRole(blocker)).foregroundStyle(style.secondary)
            if let link {
                featureLink(link, showingInNavigator: true)
            } else {
                Label("Deleted feature", systemImage: "exclamationmark.link").foregroundStyle(style.invalid)
            }
        }
        .font(.caption)
    }

    private func blockingRole(_ blocker: BlockingReference) -> String {
        let role: String = switch blocker.field {
        case .profile: "Profile sketch"
        case .path: "Path sketch"
        case .axis: "Revolve axis"
        case .target: "Target body"
        case .tool: "Tool body"
        case .edges: "Edge reference"
        case .faces: "Face reference"
        case .support: "Support"
        default: "Input"
        }
        return switch blocker.reason {
        case .unavailableInput: role
        case .consumedBody: "\(role) consumed by"
        case .missingReference: "\(role) unavailable on"
        }
    }

    private func featureReferences(_ feature: Feature) -> some View {
        DisclosureGroup("References", isExpanded: $showsFeatureReferences) {
            if showsFeatureReferences {
                let references = FeatureReferences(feature, in: document.authoringPart)
                VStack(alignment: .leading, spacing: 8) {
                    if !references.inputs.isEmpty {
                        Text("Inputs").fontWeight(.semibold)
                        ForEach(references.inputs) { input in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(input.label).foregroundStyle(.secondary)
                                if let detail = input.detail { Text(detail) }
                                if let source = input.producer {
                                    featureLink(source)
                                } else if input.missingProducer {
                                    Label("Deleted feature", systemImage: "exclamationmark.link")
                                        .foregroundStyle(style.invalid)
                                }
                            }
                        }
                    }
                    if !references.dependents.isEmpty {
                        Text("Used by").fontWeight(.semibold)
                        ForEach(references.dependents) { dependent in
                            VStack(alignment: .leading, spacing: 2) {
                                featureLink(dependent.feature)
                                Text(dependent.roles.joined(separator: " · ")).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if references.inputs.isEmpty && references.dependents.isEmpty {
                        Text("No feature references").foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 10)
                .padding(.top, 5)
            }
        }
        .font(.caption)
    }

    private func featureLink(_ feature: FeatureReferences.Link, showingInNavigator: Bool = false) -> some View {
        Button {
            if showingInNavigator,
               let record = document.authoringPart.package.manifest.features.first(where: { $0.id == feature.id }) {
                if !NavigatorFilter(navigatorQuery).matches(record.name, record.parameters.title, feature.state?.title ?? "Pending") {
                    navigatorQuery = ""
                }
                navigatorSearchFocused = false
            } else {
                showsFeatureReferences = true
            }
            document.selectFeature(feature.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "arrow.turn.down.right")
                    .accessibilityHidden(true)
                Text(feature.title).multilineTextAlignment(.leading)
                if let state = feature.state, state != .valid {
                    Text(state.title).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(style.linear)
        .help(feature.state?.message ?? "Select \(feature.title)")
        .disabled(!document.canStartFeature)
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
        let values = featureValues(feature)
        let draft = if isInlineScrubbing, document.command?.id == feature.id {
            document.command
        } else if !document.editing, case .valid? = document.authoringPart.states[feature.id] {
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
                                                                  integral: input.kind == .count) { next, _ in
                                scrubFeature(feature.id, input: input, value: next)
                            }
                            let expression = input.linkedExpression(in: draft, unit: document.unit)
                            HStack(spacing: 4) {
                                if let expression {
                                    Image(systemName: "function").foregroundStyle(style.linear)
                                        .help(expression).accessibilityLabel("Linked expression: \(expression)")
                                }
                                ModelDimensionField(label: row.label, value: .constant(display),
                                                submit: { editFeatureValue(feature.id, field: field) },
                                                cancel: document.cancelCommand, scrub: expression == nil ? scrub : nil, textColor: color,
                                                activate: { editFeatureValue(feature.id, field: field) },
                                                endScrub: { finishFeatureScrub(feature.id, field: field) })
                                    .frame(width: 122, height: 21)
                                    .inputFeedback(document.inputIssue?.fields.contains(field) == true ? document.inputIssue?.message : nil,
                                                   tint: style.invalid)
                            }
                        } else if let field = row.input, [.planeOffset, .planeAngle, .pathAngle, .pathDistance].contains(field),
                                  !document.editing {
                            Button {
                                if field == .planeAngle { document.editAngledPlane() }
                                else if field == .pathAngle || field == .pathDistance { document.replaceSketchPathPlane() }
                                else { editFeatureValue(feature.id, field: .planeOffset) }
                            } label: {
                                if let formula = feature.expressions.first(where: { $0.field == field })?.formula {
                                    Label(text, systemImage: "function").help(formula.localized())
                                } else {
                                    Text(text)
                                }
                            }
                            .buttonStyle(.borderless)
                            .monospacedDigit()
                            .foregroundStyle(color)
                            .accessibilityLabel("Edit \(row.label.lowercased()), \(text)")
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

    private func featureValues(_ feature: Feature) -> [FeatureValue] {
        switch feature.parameters {
        case .extrude(let extrusion):
            let depth: [FeatureValue]
            switch extrusion.extent {
            case .distance:
                depth = [FeatureValue("Distance", .length(extrusion.distance), input: .amount)]
            case .throughAll:
                depth = [FeatureValue("Depth", .text(extrusion.extent.title))]
            case .toFace:
                let face = document.sweepEndFaceLabel(feature.inputs.last, before: feature.id)
                depth = [FeatureValue("Extent", .text(extrusion.extent.title)), FeatureValue("End Face", .text(face))]
            }
            let direction = extrusion.extent == .throughAll && extrusion.direction == .symmetric
                ? "Both Directions" : extrusion.direction.rawValue.capitalized
            let crossSection = extrusion.thinWallThickness.map {
                [FeatureValue("Cross Section", .text("Thin Wall")),
                 FeatureValue("Wall Thickness", .length($0), input: .thinWallThickness)]
            } ?? []
            let start = extrusion.startOffset.map { [FeatureValue("Start Offset", .length($0), input: .startOffset)] } ?? []
            return crossSection + profileGeometryValues(extrusion.profileCurveIDs) + start + depth
                + [FeatureValue("Direction", .text(direction)), FeatureValue("Result", .text(extrusion.mode.title))]
                + patternValues(extrusion.pattern)
        case .revolve(let revolve):
            let axis: String
            if revolve.axis == .referenceEdge, case .edge(let body, let key)? = feature.inputs.last {
                axis = document.revolveAxisEdgeLabel(.init(body: body, key: key))
            } else {
                axis = ModelCommand.RevolveAxisSource(revolve.axis).rawValue
            }
            return profileGeometryValues(revolve.profileCurveIDs)
                + [FeatureValue("Axis", .text(axis)), FeatureValue("Angle", .angle(revolve.angle), input: .amount),
                   FeatureValue("Result", .text(revolve.mode.title))]
                + patternValues(revolve.pattern)
        case .hole(let hole):
            var values = [FeatureValue("Diameter", .length(hole.diameter), input: .diameter)]
            if let centers = hole.sketchCenters {
                let layoutName: String = if case .profile(let id)? = feature.inputs.last {
                    document.authoringPart.package.manifest.features.first { $0.id == id }?.name ?? "Missing sketch"
                } else {
                    "Missing sketch"
                }
                values += [FeatureValue("Layout Sketch", .text(layoutName)),
                           FeatureValue("Selected centers", .count(centers.count))]
            } else if let pitch = hole.pitchCircle {
                values += [FeatureValue("Pitch Diameter", .length(pitch.diameter), input: .pitchDiameter),
                           FeatureValue("Seed Angle", .angle(pitch.seedAngle), input: .seedAngle)]
            } else {
                values += [FeatureValue("Center X", .length(hole.center.x), input: .centerX),
                           FeatureValue("Center Y", .length(hole.center.y), input: .centerY)]
            }
            switch hole.depth {
            case .blind(let depth):
                let label = hole.drillPointAngle == nil ? "Blind depth" : "Cylindrical depth"
                values.append(FeatureValue(label, .length(depth), input: .blindDepth))
                if let angle = hole.drillPointAngle, let total = hole.totalBlindDepth {
                    values += [FeatureValue("Drill point angle", .angle(angle), input: .drillPointAngle),
                               FeatureValue("Total depth to tip", .length(total))]
                }
            case .throughAll: values.append(FeatureValue("Depth", .text("Through All")))
            case .toFace:
                let face = document.sweepEndFaceLabel(feature.inputs.dropFirst(2).first, before: feature.id)
                values += [FeatureValue("Depth", .text("To Face")), FeatureValue("End Face", .text(face))]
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
            if !hole.omittedPositions.isEmpty {
                let active = hole.pattern?.holePositions.filter(hole.omittedPositions.contains).count ?? 0
                values.append(FeatureValue("Omitted positions", .count(active)))
            }
            return values + patternValues(hole.pattern)
        case .fillet(let radius):
            return [FeatureValue("Radius", .length(radius), input: .amount)]
        case .variableFillet(let parameters):
            return [FeatureValue("Start Radius", .length(parameters.startRadius), input: .amount),
                    FeatureValue("End Radius", .length(parameters.endRadius), input: .filletEndRadius)]
        case .chamfer(let distance):
            return [FeatureValue("Distance", .length(distance), input: .amount)]
        case .twoDistanceChamfer(let chamfer):
            return referenceChamferValues(feature, method: .twoDistances, distance: chamfer.distance)
                + [FeatureValue("Other Distance", .length(chamfer.otherDistance), input: .otherChamferDistance)]
        case .distanceAngleChamfer(let chamfer):
            return referenceChamferValues(feature, method: .distanceAngle, distance: chamfer.distance)
                + [FeatureValue("Bevel Angle", .angle(chamfer.angle), input: .chamferAngle)]
        case .transform(let transform):
            if let alignment = transform.faceAlignment {
                let circular = alignment.referenceKind == .circularEdge
                let mode: ModelCommand.TransformMode = circular ? .circularEdges : .faces
                let unavailable = circular ? "Unavailable edge" : "Unavailable face"
                let moving = feature.inputs.dropFirst().first.map(document.alignmentReferenceLabel) ?? unavailable
                let fixed = feature.inputs.dropFirst(2).first.map(document.alignmentReferenceLabel) ?? unavailable
                return [FeatureValue("Mode", .text(mode.rawValue)),
                        FeatureValue(ModelCommand.AlignmentRole.moving.title(for: mode), .text(moving)),
                        FeatureValue(ModelCommand.AlignmentRole.fixed.title(for: mode), .text(fixed)),
                        FeatureValue(circular ? "Axis Directions" : "Face Normals", .text(alignmentDirectionLabel(alignment.normalRelation))),
                        FeatureValue(circular ? "Axial Offset" : "Gap", .length(alignment.gap), input: .alignmentGap),
                        FeatureValue("Twist", .angle(alignment.twist), input: .alignmentTwist)]
            }
            let axes = ["X", "Y", "Z"]
            return axes.enumerated().map { index, axis in
                FeatureValue("Move \(axis)", .length(transform.translation[index]), input: .translation(index))
            } + axes.enumerated().map { index, axis in
                FeatureValue("Rotate \(axis)", .angle(transform.rotation[index]), input: .rotation(index))
            }
        case .bodyPattern(let parameters):
            let plane = parameters.plane?.rawValue ?? feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable face"
            let result = parameters.result == .newBody ? "New Bodies" : parameters.result.title
            return [FeatureValue("Result", .text(result)), FeatureValue("Plane", .text(plane))]
                + patternValues(parameters.pattern, axes: parameters.plane.map(patternAxes) ?? ("X", "Y"))
        case .bodyMirror, .bodySplit:
            guard let offset = feature.parameters.solidPlaneCommand?.offset else { return [] }
            let plane = feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable plane"
            let result = if case .bodyMirror(let mirror) = feature.parameters {
                [FeatureValue("Result", .text(mirror.result.title))]
            } else { [FeatureValue]() }
            return result + [FeatureValue("Plane", .text(plane)),
                             FeatureValue("Plane offset", .length(offset), input: .amount)]
        case .shell(let parameters):
            let opening: String
            if case .face(let version, let key)? = feature.inputs.dropFirst().first {
                opening = document.shellOpeningLabel(key, on: version)
            } else {
                opening = "Unavailable opening"
            }
            let wallLabel = parameters.floorThickness == nil ? "Wall & Floor Thickness" : "Wall Thickness"
            var values = [FeatureValue("Opening", .text(opening)),
                          FeatureValue(wallLabel, .length(parameters.thickness), input: .amount)]
            if let floor = parameters.floorThickness {
                values.append(FeatureValue("Floor Thickness", .length(floor), input: .floorThickness))
            }
            return values
        case .draft(let parameters):
            let neutral = feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable face"
            return [FeatureValue("Neutral face", .text(neutral)),
                    FeatureValue("Walls", .count(max(0, feature.inputs.count - 2))),
                    FeatureValue("Draft angle", .angle(parameters.angle), input: .amount)]
        case .sketch(let sketch):
            var values = [FeatureValue("Plane offset", .length(sketch.planeOffset), input: .planeOffset)]
            if let angle = sketch.planeAngle { values.append(FeatureValue("Plane angle", .angle(angle), input: .planeAngle)) }
            if let angle = sketch.pathAngle { values.append(FeatureValue("Path angle", .angle(angle), input: .pathAngle)) }
            if let distance = sketch.pathDistance { values.append(FeatureValue("Path distance", .length(distance), input: .pathDistance)) }
            return values
        case .loft:
            return [FeatureValue("Sections", .count(feature.inputs.count))]
        case .hollowLoft(let thickness):
            return [FeatureValue("Sections", .count(feature.inputs.count)),
                    FeatureValue("Section wall thickness", .length(thickness), input: .amount)]
        case .sweep(let parameters):
            var values = [FeatureValue("Result", .text(parameters.mode.title)),
                          FeatureValue("Path segments", .count(parameters.pathEntityIds.count))]
            if case .profile(let id)? = feature.inputs.first {
                if let section = document.sweepSectionProfile(for: id) {
                    values.insert(FeatureValue("Cross Section", .text(sectionProfileText(section))), at: 0)
                }
                if case .profile(let path)? = feature.inputs.dropFirst().first,
                   document.sweepPathIsClosed(section: id, path: path, entities: parameters.pathEntityIds,
                                              closesAtStation: parameters.closesAtStation) {
                    values.append(FeatureValue("Path", .text("Closed loop")))
                } else if parameters.closesAtStation {
                    values.append(FeatureValue("Path", .text("Closed loop · Needs repair")))
                }
            }
            if let thickness = parameters.wallThickness {
                values.append(FeatureValue("Wall thickness", .length(thickness), input: .amount))
            }
            return values
        case .boolean(let operation, let keepTool):
            return [FeatureValue("Operation", .text(operation.title)),
                    FeatureValue("Keep Tools", .text(keepTool ? "On" : "Off"))]
        case .importSTEP:
            return []
        }
    }

    private func referenceChamferValues(_ feature: Feature, method: ModelCommand.ChamferMethod,
                                        distance: Double) -> [FeatureValue] {
        let face = feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable face"
        return [FeatureValue("Method", .text(method.rawValue)),
                FeatureValue("Reference Face", .text(face)),
                FeatureValue("Reference Distance", .length(distance), input: .amount)]
    }

    private func profileGeometryValues(_ ids: [CADID]?) -> [FeatureValue] {
        guard let ids else { return [] }
        let count = ids.count == 1 ? "1 selected curve" : "\(ids.count) selected curves"
        return [FeatureValue("Profile Geometry", .text(count))]
    }

    private func patternValues(_ pattern: CutPattern?, axes: (String, String) = ("X", "Y")) -> [FeatureValue] {
        switch pattern {
        case .rectangular(let grid):
            var values = [FeatureValue("Pattern", .text("Rectangular")), FeatureValue("Columns", .count(grid.columns), input: .columns),
                          FeatureValue("Rows", .count(grid.rows), input: .rows)]
            if grid.columns > 1 { values.append(FeatureValue("Column spacing", .length(grid.columnSpacing), input: .columnSpacing)) }
            if grid.rows > 1 { values.append(FeatureValue("Row spacing", .length(grid.rowSpacing), input: .rowSpacing)) }
            return values
        case .circular(let circular):
            return [FeatureValue("Pattern", .text("Circular")), FeatureValue("Instances", .count(circular.count), input: .instances),
                    FeatureValue("Pattern center \(axes.0)", .length(circular.center.x), input: .patternCenterX),
                    FeatureValue("Pattern center \(axes.1)", .length(circular.center.y), input: .patternCenterY),
                    FeatureValue("Sweep", .angle(circular.sweep), input: .sweep)]
        case nil:
            return []
        }
    }

    private func cutPattern(of parameters: Feature.Parameters) -> CutPattern? {
        switch parameters {
        case .hole(let hole): hole.pattern
        case .extrude(let extrusion): extrusion.pattern
        case .revolve(let revolve): revolve.pattern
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
                        if command.kind == .loft {
                            loftFields(command)
                        } else if command.kind == .sweep {
                            sweepFields(command)
                        } else if command.kind.usesProfile {
                            if command.acceptsSweepExtent { extrusionCrossSection(command) }
                            modelingProfileFields(command)
                            if document.showsModelInputs && (command.usesThinWall || command.profileCurveIDs == nil) {
                                let prompt = if command.usesThinWall {
                                    "Pick one unbranched sketch path or one circle. Line corners are mitered, and arcs must join tangentially."
                                } else if command.kind != .revolve || command.revolveAxisSource != .constructionLine {
                                    "Pick a visible sketch to change the profile."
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
                                revolveAxisFields(command)
                            } else {
                                if command.acceptsSweepExtent { extrusionStartFields(command) }
                                Picker("Direction", selection: field(command, \.direction)) {
                                    ForEach(ExtrudeParameters.Direction.allCases.filter { !command.isToFace || $0 != .symmetric }, id: \.self) { direction in
                                        Text(command.isThroughCut && direction == .symmetric ? "Both Directions" : direction.rawValue.capitalized)
                                            .tag(direction)
                                    }
                                }
                            }
                        }
                        if command.kind != .sweep && command.accepts(.target) {
                            bodyRoleField(.target, command: command)
                                .disabled(document.isPickingBooleanTools)
                        }
                        if command.acceptsSweepExtent {
                            let extents = ExtrudeParameters.Extent.allCases.filter { command.isExtrudedCut || $0 != .throughAll }
                            Picker(command.isExtrudedCut ? "Depth" : "Extent",
                                   selection: Binding(get: { command.sweepExtent }, set: { document.setSweepExtent($0) })) {
                                ForEach(extents, id: \.self) { Text($0.title).tag($0) }
                            }
                        }
                        if command.kind == .fillet {
                            Picker("Method", selection: Binding(get: { command.variableFillet }, set: document.setVariableFillet)) {
                                Text("Constant Radius").tag(false)
                                Text("Variable Radius").tag(true)
                            }
                        }
                        if command.kind.usesEdges {
                            if let body = document.edgeTarget(for: command) {
                                missingEdgeControls(command, in: body)
                                let prompt = if command.replacingEdgeIndex != nil { "Select a replacement in the viewport or list." }
                                    else if command.variableFillet { "Select a straight edge or arc. The fillet follows the open tangent chain." }
                                    else { "Select edges in the viewport or list." }
                                Text(prompt)
                                    .font(.caption).foregroundStyle(.secondary)
                                if let inspection = document.edgeInspection {
                                    edgeInspectionDetails(inspection, body: body, command: command).id("inspectedEdge")
                                }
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
                            booleanFields(command)
                        } else if command.kind == .transform {
                            transformFields(command)
                        } else if command.kind == .bodyPattern {
                            bodyPatternPlaneFields(command)
                        } else if command.kind.usesSolidPlane {
                            solidPlaneFields(command)
                        } else if command.kind == .shell {
                            shellFields(command)
                        } else if command.kind == .draft {
                            draftFields(command)
                        } else if command.kind == .chamfer {
                            chamferFields(command)
                        } else if command.variableFillet {
                            variableFilletFields(command)
                        } else if command.isToFace {
                            sweepEndFaceFields(command)
                        } else if command.kind != .loft && command.kind != .sweep && !command.isThroughCut {
                            modelAmount(command)
                        }
                        if command.supportsPattern { patternFields(command) }
                        if document.preview != nil {
                            previewGeometry(command)
                            let fitTitle: String? = switch command.kind {
                            case .bodyMirror: "Fit Mirror"
                            case .bodyPattern: "Fit Pattern"
                            case .bodySplit: "Fit Split"
                            default: nil
                            }
                            if let fitTitle {
                                Button(fitTitle, systemImage: "viewfinder", action: document.fitSelection)
                                    .disabled(!document.canFitSelection)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: document.inputIssue, initial: true) { previous, issue in
                    if command.kind == .loft, let key = issue?.subshapeKey,
                       let section = command.loftProfiles.firstIndex(where: { $0?.description == key }) {
                        scroll.scrollTo("loft-section-\(section)", anchor: .center)
                    } else if command.kind == .boolean, let key = issue?.subshapeKey,
                              let tool = command.booleanTools.first(where: { $0.bodyId.description == key }) {
                        scroll.scrollTo(tool, anchor: .center)
                    } else if let key = issue?.subshapeKey,
                              command.hole?.sketchCenters.contains(where: { $0.description == key }) == true {
                        scroll.scrollTo("hole-layout-centers", anchor: .center)
                    } else if let field = issue?.fields.first, field != previous?.fields.first {
                        scroll.scrollTo(field)
                    }
                }
                .onChange(of: document.edgeInspection?.pick) { _, pick in
                    if pick != nil { scroll.scrollTo("inspectedEdge", anchor: .top) }
                }
                .onChange(of: modelFocus?.token, initial: true) { _, _ in
                    if let modelFocus, modelFocus.feature == command.id { scroll.scrollTo(modelFocus.field) }
                }
            }
            if let error = document.error ?? document.inputIssue?.message { errorLabel(error) }
            let tangentCount = document.missingTangentEdgeCount
            if tangentCount > 0 {
                Button(tangentCount == 1 ? "Add 1 Tangent Edge" : "Add \(tangentCount) Tangent Edges",
                       action: document.addMissingTangentEdges)
            }
            if document.canApplyPreview,
               let feedback = document.preview?.result.patternCutDiagnostics[command.id],
               let pattern = try? command.repetitionPattern(unit: document.unit) {
                patternFeedback(feedback, pattern: pattern)
            }
            if let removed = document.previewRemovedVolume {
                LabeledContent("Material removed", value: volume(removed))
                    .font(.caption)
                    .monospacedDigit()
            } else if let added = document.previewAddedVolume {
                LabeledContent("Material added", value: volume(added))
                    .font(.caption)
                    .monospacedDigit()
            }
            HStack {
                Button("Cancel", action: document.cancelEditing)
                Spacer()
                Button("Show Inputs", action: document.showCommandInputs)
                    .disabled(document.preview == nil && !document.isPreviewing)
                if document.preview != nil || document.isPreviewing {
                    Button(document.featureInsertion == nil ? "Apply" : "Review Insertion", action: document.applyPreview)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!document.canApplyPreview)
                } else {
                    if document.isPlacingHolePoint {
                        ProgressView().controlSize(.small).accessibilityLabel("Placing point on face")
                    }
                    Button("Preview", action: document.previewCommand).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                        .disabled(!document.canPreviewCommand)
                }
            }
        }
        .padding(14)
    }

    private func loftFields(_ command: ModelCommand) -> some View {
        let positions = document.loftPlanePositions(in: command)
        let issue = document.inputIssue
        return VStack(alignment: .leading, spacing: 9) {
            Text("Use parallel planes and align the rectangle sides. Choose one corner style for all rectangles. Circles work with either style.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Toggle("Hollow Loft", isOn: Binding(get: { command.loftHollow }, set: document.setLoftHollow))
            if command.loftHollow {
                LabeledContent("Wall Thickness (\(document.unit.rawValue))") {
                    commandDimension("Section wall thickness", command, input: .amount).frame(maxWidth: 130)
                }
                Text("Both ends stay open. The inset is measured in each sketch plane.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(command.loftProfiles.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 2) {
                    loftSectionRow(command, index: index)
                    if let summary = loftSectionSummary(command.loftProfiles[index]) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(summary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if index > 0, let position = positions[index] {
                                let offset = (position > 0 ? "+" : "") + dimension(position)
                                Text(offset).fixedSize()
                                    .help("Distance from Section 1")
                                    .accessibilityLabel("\(offset) from Section 1")
                            }
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                    }
                }
                .inputFeedback(command.loftProfiles[index]?.description == issue?.subshapeKey && issue?.subshapeKey != nil
                               ? issue?.message : nil, tint: style.invalid)
                .id("loft-section-\(index)")
            }
            HStack {
                Button("Add Section", systemImage: "plus", action: document.addLoftSection)
                    .disabled(command.loftProfiles.count >= Feature.loftSectionCount.upperBound)
                Button("Edit Sketch", systemImage: "square.and.pencil", action: document.editCommandProfile)
                    .disabled(!document.canEditCommandProfile || document.isWorking || document.fileFinalizing)
            }
            HStack {
                if command.loftProfiles.count > 2 {
                    Button("Sort by Plane", systemImage: "arrow.up.arrow.down", action: document.orderLoftSectionsByPlane)
                        .disabled(!document.canOrderLoftSectionsByPlane)
                        .help("Order sections by plane position, keeping the direction from the first selection to the last")
                }
                Button("Reverse Order", action: document.reverseLoftSections)
                    .disabled(!document.canReverseLoftSections)
            }
            Button("Look at Section", systemImage: "scope", action: document.lookAtLoftSection)
                .disabled(!document.canLookAtLoftSection)
                .help("Look along the normal of the focused sketch plane")
        }
        .modelInput(.profile, issue: issue?.subshapeKey == nil ? issue : nil, tint: style.invalid)
    }

    private func loftSectionSummary(_ id: CADID?) -> String? {
        guard let id, let sketch = document.authoringPart.sketches[id] else { return nil }
        return SweepParameters.sectionProfile(in: sketch.solution.sketch).map(sectionProfileText)
            ?? "Choose one rectangle, rounded rectangle, or circle"
    }

    private func loftSectionRow(_ command: ModelCommand, index: Int) -> some View {
        let label = "Section \(index + 1)"
        return HStack(spacing: 4) {
            Button {
                document.focusLoftSection(index)
            } label: {
                Image(systemName: command.loftSectionIndex == index ? "circle.inset.filled" : "circle")
                    .foregroundStyle(command.loftSectionIndex == index ? style.linear : .secondary)
            }
            .buttonStyle(.plain)
            .help("Focus \(label.lowercased()) for sketch editing or viewport selection")
            .accessibilityLabel("Focus \(label.lowercased())")
            Picker(label, selection: Binding(get: { command.loftProfiles[index] },
                                             set: { document.setLoftProfile($0, at: index) })) {
                Text("Select a sketch").tag(nil as CADID?)
                profileOptions(command, section: index)
            }
            Menu {
                Button("Move Earlier", systemImage: "arrow.up") { document.moveLoftSection(index, by: -1) }
                    .disabled(index == 0)
                Button("Move Later", systemImage: "arrow.down") { document.moveLoftSection(index, by: 1) }
                    .disabled(index == command.loftProfiles.count - 1)
                Button("Remove Section", systemImage: "minus.circle") { document.removeLoftSection(index) }
                    .disabled(command.loftProfiles.count <= Feature.loftSectionCount.lowerBound)
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("\(label) actions")
            .accessibilityLabel("\(label) actions")
        }
    }

    private func sweepFields(_ command: ModelCommand) -> some View {
        let section = document.sweepSectionProfile(for: command.profile)
        let hollowLabel = switch section {
        case .rectangle?, .roundedRectangle?: "Hollow duct"
        default: "Hollow tube"
        }
        let closed = document.sweepPathIsClosed(section: command.profile, path: command.sweep.pathSketch,
                                              entities: command.sweep.pathEntities,
                                              closesAtStation: command.sweep.closesAtStation)
        return VStack(alignment: .leading, spacing: 9) {
            Picker("Result", selection: field(command, \.mode)) {
                ForEach(ExtrudeParameters.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Create a solid, add material along the route, or cut a channel")
            if command.accepts(.target) {
                bodyRoleField(.target, command: command)
            }
            Text("Center a circle, rectangle, or rounded rectangle at the path start. Its sketch plane must be perpendicular to the first segment.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("Section", selection: Binding(get: { command.profile }, set: { document.setSweepSection($0) })) {
                Text("Select a section sketch").tag(nil as CADID?)
                profileOptions(command, sweepRole: .section)
            }
            .modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
            if let section {
                Text(sectionProfileText(section)).font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
            Button("Look at Section", systemImage: "scope") {
                document.lookAtSweepSection(animated: !reduceMotion)
            }
            .disabled(!document.canLookAtSweepSection)
            .help("Face the section at the start of the path")

            sweepPathFields(command, closed: closed)

            Toggle(hollowLabel, isOn: field(command, \.sweep.hollow))
            if command.sweep.hollow {
                modelAmount(command)
                if closed {
                    Text("Use Section to inspect the enclosed passage.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Divider()
            HStack(alignment: .center) {
                Picker("Focus", selection: Binding(get: { command.sweep.picking }, set: { document.focusSweepReference($0) })) {
                    ForEach(SweepCommandDraft.Picking.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .help("Choose which sketch to edit or select in the viewport")
                Button("Edit Sketch", systemImage: "square.and.pencil", action: document.editCommandProfile)
                    .disabled(!document.canEditCommandProfile || document.isWorking || document.fileFinalizing)
            }
        }
    }

    private func sectionProfileText(_ section: SweepParameters.SectionProfile) -> String {
        switch section {
        case .circle(_, let radius):
            return "Circle Ø\(dimension(2 * radius))"
        case .rectangle(_, let width, let height):
            let unit = document.unit
            return "Rectangle \(Dimensions.format(width, unit: unit)) × \(dimension(height))"
        case .roundedRectangle(_, let width, let height, let radius):
            let unit = document.unit
            return "Rounded rectangle \(Dimensions.format(width, unit: unit)) × \(dimension(height)) · R\(dimension(radius))"
        }
    }

    private func sweepPathFields(_ command: ModelCommand, closed: Bool) -> some View {
        let draft = command.sweep
        let options = document.sweepPathSegments(in: draft.pathSketch)
        let count = draft.pathEntities.count
        let isCircle = options.first { $0.id == draft.pathEntities.first }?.curve.kind == .circle
        let routeTitle = if closed { "Closed loop · \(count) segments" }
        else if draft.closesAtStation { "Closed loop · Needs repair" }
        else if count == 1 { "1 segment in route" }
        else { "\(count) segments in route" }
        let labels = Dictionary(uniqueKeysWithValues: options.enumerated().map { index, segment in
            let name = segment.curve.kind.rawValue.capitalized
            return (segment.id, "Segment \(index + 1) · \(name)")
        })
        return VStack(alignment: .leading, spacing: 9) {
            Picker("Path sketch", selection: Binding(get: { draft.pathSketch }, set: { document.setSweepPath($0) })) {
                Text("Select a path sketch").tag(nil as CADID?)
                profileOptions(command, sweepRole: .path)
            }
            if draft.pathSketch != nil {
                if !isCircle {
                    Picker("Route", selection: Binding(get: { draft.route }, set: { document.setSweepRoute($0) })) {
                        ForEach(SweepCommandDraft.Route.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                }
                Picker(isCircle ? "Path curve" : "Start segment", selection: Binding(get: { draft.pathEntities.first }, set: { document.setSweepStart($0) })) {
                    Text("Select a segment").tag(nil as CADID?)
                    if let first = draft.pathEntities.first, labels[first] == nil {
                        Text("Missing segment").tag(Optional(first)).disabled(true)
                    }
                    ForEach(options) { entity in
                        if let label = labels[entity.id] { Text(label).tag(Optional(entity.id)) }
                    }
                }
                if let path = draft.pathSketch,
                   let station = document.authoringPart.sweepPathStation(for: command.profile, on: path),
                   draft.pathEntities.first == station.segment {
                    let endpoint = station.position == .distanceFromStart ? "start" : "end"
                    LabeledContent("Sweep start", value: "\(dimension(station.distance)) from \(endpoint)")
                        .font(.caption)
                        .help(draft.closesAtStation
                              ? "The section travels around the full loop and returns to the station."
                              : "The route begins at the section station and follows the rest of the first segment.")
                }
                if isCircle {
                    Text(closed ? "Closed loop · Circle" : "Center the section on the circular path.")
                        .font(.caption).foregroundStyle(.secondary)
                } else if draft.route == .connected, let start = draft.pathEntities.first {
                    HStack {
                        DisclosureGroup(routeTitle) {
                            ForEach(Array(draft.pathEntities.enumerated()), id: \.element) { index, id in
                                let invalid = labels[id] == nil || document.inputIssue?.subshapeKey == id.description
                                Text("\(index + 1). \(labels[id] ?? "Missing segment")")
                                    .foregroundStyle(invalid ? style.invalid : .secondary)
                            }
                        }
                        .font(.caption)
                        Button("Retrace", systemImage: "arrow.clockwise") { document.setSweepStart(start) }
                            .help("Trace the connected route from the current start segment")
                            .disabled(labels[start] == nil)
                    }
                }
            }
        }
        .modelInput(.path, issue: document.inputIssue, tint: style.invalid)
    }

    private func profileOptions(_ command: ModelCommand, section: Int? = nil,
                                sweepRole: SweepCommandDraft.Picking? = nil) -> some View {
        let part = document.authoringPart
        let earlier = part.package.manifest.features.prefix { $0.id != command.id }
        let profiles = earlier.enumerated().filter { item in
            if let sweepRole { return document.sweepSketchAvailable(item.element.id, as: sweepRole, in: command) }
            return part.sketches[item.element.id] != nil
        }
        let byName = Dictionary(grouping: profiles, by: { $0.element.name })
        let selection = if let section { command.loftProfiles[section] }
            else if sweepRole == .path { command.sweep.pathSketch }
            else { command.profile }
        return Group {
            if let profile = selection, !profiles.contains(where: { $0.element.id == profile }) {
                let source = part.package.manifest.features.first { $0.id == profile }
                Text(source.map { "Unavailable · \($0.name)" } ?? "Missing sketch")
                    .tag(Optional(profile)).disabled(true)
            }
            ForEach(profiles, id: \.element.id) { index, feature in
                if section.map({ document.loftProfileAvailable(feature.id, at: $0, in: command) }) ?? true {
                    let duplicate = (byName[feature.name]?.count ?? 0) > 1
                    Text(duplicate ? "\(feature.name) · Feature \(index + 1)" : feature.name).tag(Optional(feature.id))
                }
            }
        }
    }

    private func extrusionCrossSection(_ command: ModelCommand) -> some View {
        Group {
            Picker("Cross Section", selection: Binding(get: { command.usesThinWall }, set: document.setUsesThinWall)) {
                Text("Solid Profile").tag(false)
                Text("Thin Wall").tag(true)
            }
            if command.usesThinWall {
                LabeledContent("Wall Thickness (\(document.unit.rawValue))") {
                    commandDimension("Thin wall thickness", command, input: .thinWallThickness).frame(maxWidth: 130)
                }
                .help("Thickness is centered on the sketch path")
            }
        }
    }

    private func revolveAxisFields(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker("Axis", selection: Binding(get: { command.revolveAxisSource }, set: document.setRevolveAxisSource)) {
                ForEach(ModelCommand.RevolveAxisSource.allCases, id: \.self) { source in
                    Text(source.rawValue).tag(source)
                }
            }
            switch command.revolveAxisSource {
            case .constructionLine:
                let axes = document.axes(in: command.profile)
                Picker("Line", selection: field(command, \.axis)) {
                    Text("Select a construction line").tag(nil as CADID?)
                    if let axis = command.axis, !axes.contains(where: { $0.id == axis }) {
                        Text("Missing construction line").tag(Optional(axis)).disabled(true)
                    }
                    ForEach(Array(axes.enumerated()), id: \.element.id) { index, axis in
                        Text("Construction line \(index + 1)").tag(Optional(axis.id))
                    }
                }
                .modelInput(.axis, issue: document.inputIssue, tint: style.invalid)
                if document.showsModelInputs && command.profile != nil && axes.isEmpty {
                    Text("Choose a sketch axis or edit the profile to add a construction line.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            case .sketchX, .sketchY:
                Text(command.revolveAxisSource == .sketchX ? "Positive angles turn about sketch +X."
                     : "Positive angles turn about sketch +Y.")
                    .font(.caption).foregroundStyle(.secondary)
            case .referenceEdge:
                let options = document.revolveAxisEdgeOptions(for: command)
                let names = document.bodyDisplayNames
                HStack(spacing: 7) {
                    Picker("Edge", selection: Binding(get: { command.revolveAxisEdge }, set: { edge in
                        if let edge { document.setRevolveAxisEdge(edge.body, key: edge.key) }
                        else { document.clearRevolveAxisEdge() }
                    })) {
                        Text("Select an edge").tag(nil as ModelCommand.EdgeSlot?)
                        if let selected = command.revolveAxisEdge, !options.contains(where: { $0.id == selected }) {
                            Text(document.revolveAxisEdgeLabel(selected)).tag(Optional(selected)).disabled(true)
                        }
                        ForEach(options) { option in
                            Text("\(names.label(for: option.id.body.bodyId, includingVisibility: true)) · Edge \(option.ordinal)")
                                .tag(Optional(option.id))
                        }
                    }
                    .modelInput(.axis, issue: document.inputIssue, tint: style.invalid)
                    Button(action: document.toggleRevolveAxisEdgePicking) {
                        Image(systemName: document.isPickingRevolveAxisEdge ? "cursorarrow.rays" : "cursorarrow")
                            .foregroundStyle(document.isPickingRevolveAxisEdge ? style.count : Color.primary)
                    }
                    .disabled(!document.isPickingRevolveAxisEdge && !document.canPickRevolveAxisEdge)
                    .accessibilityLabel("Pick axis edge in viewport")
                    .help(document.isPickingRevolveAxisEdge ? "Stop choosing the axis edge" : "Pick a straight edge in the profile plane")
                }
                if options.isEmpty {
                    Text("No straight reference edges lie in this sketch plane.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func modelingProfileFields(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker(command.usesThinWall ? "Path" : "Profile",
                   selection: Binding(get: { command.profile }, set: document.setCommandProfile)) {
                Text("Select a sketch").tag(nil as CADID?)
                profileOptions(command)
            }
            if document.canEditCommandProfile {
                Button(command.usesThinWall ? "Edit Path" : "Edit Profile",
                       systemImage: "square.and.pencil", action: document.editCommandProfile)
                    .disabled(document.isWorking || document.fileFinalizing)
            }
            if command.acceptsSelectedContours && command.profile != nil {
                Picker("Profile Geometry", selection: Binding(get: { command.profileCurveIDs != nil },
                                                               set: document.setUsesSelectedContours)) {
                    Text("Whole Sketch").tag(false)
                    Text("Selected Contours").tag(true)
                }
                if let selected = command.profileCurveIDs {
                    profileContourFields(selected: Set(selected))
                }
            }
        }
        .modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
    }

    private func profileContourFields(selected: Set<CADID>) -> some View {
        let contours = document.profileContourOptions
        let rows = LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(Array(contours.enumerated()), id: \.element.id) { index, contour in
                let included = contour.entities.allSatisfy(selected.contains)
                Toggle("Contour \(index + 1) · \(contour.kindLabel)", isOn: Binding(get: { included }, set: { value in
                    if value != included { document.toggleProfileContour(contour.id) }
                }))
                .toggleStyle(.checkbox)
                .accessibilityIdentifier("extrusion-contour-\(index + 1)")
            }
        }
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Button(document.isPickingProfileContour ? "Done Picking" : "Pick Contours",
                       systemImage: document.isPickingProfileContour ? "checkmark" : "cursorarrow",
                       action: document.toggleProfileContourPicking)
                    .disabled(contours.isEmpty && !document.isPickingProfileContour)
                    .help("Click a contour boundary in the viewport to include or exclude it")
                Button("Clear Contours", action: document.clearProfileContours)
                    .disabled(selected.isEmpty)
            }
            if document.hasUnavailableProfileContours {
                Label("The sketch changed. Clear the selection and choose its current contours.",
                      systemImage: "exclamationmark.link")
                    .font(.caption).foregroundStyle(style.invalid)
            }
            if contours.isEmpty {
                Text("Edit the sketch to close a contour.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                if contours.count > 5 {
                    ScrollView { rows }.frame(maxHeight: 125)
                } else {
                    rows
                }
                if !document.isPickingProfileContour {
                    Text("Select an outer and inner contour together to leave an opening.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .disabled((document.isWorking && !document.isPreviewing) || document.fileFinalizing)
    }

    private func extrusionStartFields(_ command: ModelCommand) -> some View {
        Group {
            Picker("Start", selection: Binding(get: { command.usesStartOffset }, set: document.setUsesStartOffset)) {
                Text("Sketch Plane").tag(false)
                Text("Offset Plane").tag(true)
            }
            .help("In Offset Plane mode, the amber outline in Show Inputs marks the start plane.")
            if command.usesStartOffset {
                LabeledContent("Start Offset (\(document.unit.rawValue))") {
                    commandDimension("Start offset", command, input: .startOffset).frame(maxWidth: 130)
                }
                Text("Positive offset follows the sketch normal.")
                    .font(.caption).foregroundStyle(style.secondary)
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

    private func variableFilletFields(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent("Start Radius (\(document.unit.rawValue))") {
                commandDimension("Start Radius", command, input: .amount).frame(maxWidth: 130)
            }
            LabeledContent("End Radius (\(document.unit.rawValue))") {
                commandDimension("End Radius", command, input: .filletEndRadius).frame(maxWidth: 130)
            }
            if document.isCheckingVariableFilletEndpoints {
                ProgressView("Checking the fillet path…").controlSize(.small)
            } else if let issue = document.variableFilletEndpointIssue {
                Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(style.invalid)
            } else if let contour = document.variableFilletContour {
                if contour.edgeCount > 1 {
                    Label("Continues across \(contour.edgeCount) tangent edges", systemImage: "link")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if document.orientedVariableFilletEndpoints != nil {
                    Button("Swap Ends", systemImage: "arrow.left.arrow.right", action: document.swapVariableFilletEnds)
                        .help("Move each radius to the other endpoint")
                } else {
                    Button("Use Current Ends", action: document.useCurrentVariableFilletEnds)
                        .help("Replace the saved endpoints with the current ends of the fillet path")
                }
            }
        }
        .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
    }

    private func chamferFields(_ command: ModelCommand) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Method", selection: Binding(get: { command.chamferMethod },
                                                set: { document.setChamferMethod($0) })) {
                ForEach(ModelCommand.ChamferMethod.allCases, id: \.self) { method in
                    Text(method.rawValue).tag(method)
                }
            }
            if command.usesChamferReferenceFace {
                chamferReferenceFields(command)
                LabeledContent("Reference Distance (\(document.unit.rawValue))") {
                    commandDimension("Reference face distance", command, input: .amount)
                        .frame(maxWidth: 130)
                }
                if command.chamferMethod == .distanceAngle {
                    LabeledContent("Bevel Angle (°)") {
                        commandDimension("Bevel angle", command, input: .chamferAngle)
                            .frame(maxWidth: 130)
                    }
                    Text("The angle is measured from the reference face to the bevel.")
                        .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    LabeledContent("Other Distance (\(document.unit.rawValue))") {
                        commandDimension("Other face distance", command, input: .otherChamferDistance)
                            .frame(maxWidth: 130)
                    }
                }
            } else {
                modelAmount(command)
            }
        }
    }

    private func chamferReferenceFields(_ command: ModelCommand) -> some View {
        let faces = document.chamferReferenceFaces
        let body = document.edgeTarget(for: command)
        let current = command.chamferReferenceFace.map { key in
            body?.scene.mesh.preferredFaceReference(key) ?? key
        }
        let selection = Binding(get: { current }, set: { key in
            if let key { document.setChamferReferenceFace(key) }
        })
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Picker("Reference Face", selection: selection) {
                    if let current {
                        if !faces.contains(where: { $0.key == current }) {
                            Text("Unavailable face").tag(Optional(current)).disabled(true)
                        }
                    } else {
                        Text("Select a face").tag(nil as String?).disabled(true)
                    }
                    ForEach(faces.map(\.key), id: \.self) { key in
                        if let candidate = faces.first(where: { $0.key == key }) {
                            Text("Face \(candidate.ordinal)").tag(Optional(key))
                        }
                    }
                }
                .disabled(faces.isEmpty || !document.canPickModelPlaneFace)
                Button(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick Reference Face",
                       systemImage: document.isPickingModelPlaneFace ? "xmark" : "cursorarrow",
                       action: document.toggleModelPlaneFacePicking)
                    .labelStyle(.iconOnly)
                    .help(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick Reference Face")
                    .disabled(!document.isPickingModelPlaneFace && !document.canPickModelPlaneFace)
            }
            if document.isCheckingChamferReferenceFaces {
                ProgressView("Checking edge adjacency…").controlSize(.small)
            } else if let issue = document.chamferReferenceIssue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(style.invalid)
            } else if command.edgeSlots.isEmpty {
                Text("Select edges to find their shared planar faces.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if faces.isEmpty, let body, command.missingEdgeIndices(in: body).isEmpty {
                Text("The selected edges have no shared planar face.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
    }

    private func holeFields(_ hole: HoleCommandDraft, command: ModelCommand) -> some View {
        let unit = document.unit
        return VStack(alignment: .leading, spacing: 8) {
            if let target = command.target,
               let body = document.authoringPart.package.manifest.bodies.first(where: { $0.id == target.bodyId }) {
                LabeledContent("Target", value: document.bodyDisplayNames.label(for: body.id, includingVisibility: true))
                    .modelInput(.target, issue: document.inputIssue, tint: style.invalid)
                    .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            }
            Button("Change Support…", systemImage: "link", action: document.changeHoleSupport)
                .disabled(!document.canChangeHoleSupport)
            Picker("Placement", selection: Binding(get: { hole.usesSketchCenters }, set: document.setUsesHoleSketchCenters)) {
                Text("Face Coordinates").tag(false)
                Text("Sketch Centers").tag(true)
            }
            if hole.usesSketchCenters {
                holeLayoutFields(hole, command: command)
            } else {
                holeCoordinateFields(hole, command: command)
            }
            LabeledContent("Diameter (\(unit.rawValue))") {
                commandDimension("Hole diameter", command, input: .diameter).frame(maxWidth: 112)
            }
            Picker("Depth", selection: holeField(hole, \.depthKind)) {
                ForEach(HoleCommandDraft.Depth.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if hole.depthKind == .blind {
                Picker("Bottom", selection: holeField(hole, \.usesDrillPoint)) {
                    Text("Flat").tag(false)
                    Text("Drill Point").tag(true)
                }
                .pickerStyle(.segmented)
                let depthLabel = hole.hasActiveDrillPoint ? "Cylindrical depth" : "Blind depth"
                LabeledContent("\(depthLabel) (\(unit.rawValue))") {
                    commandDimension(depthLabel, command, input: .blindDepth).frame(maxWidth: 112)
                }
                .help(hole.hasActiveDrillPoint ? "Distance from the support face to the start of the point."
                      : "Distance from the support face to the flat bottom.")
                if hole.hasActiveDrillPoint {
                    LabeledContent("Drill point angle (°)") {
                        commandDimension("Drill point angle", command, input: .drillPointAngle).frame(maxWidth: 112)
                    }
                    .help("Included angle at the tip of the drill.")
                    if let total = hole.depthToDrillPoint(unit: unit) {
                        LabeledContent("Total depth to tip", value: dimension(total))
                            .font(.caption).monospacedDigit()
                    }
                }
            } else if hole.depthKind == .toFace {
                sweepEndFaceFields(command)
            }
            Picker("Entrance", selection: holeField(hole, \.entrance)) {
                ForEach(HoleCommandDraft.Entrance.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if hole.entrance != .standard {
                LabeledContent("Entrance diameter (\(unit.rawValue))") {
                    commandDimension("Entrance diameter", command, input: .entranceDiameter)
                        .frame(maxWidth: 112)
                }
                if hole.entrance == .counterbore {
                    LabeledContent("Counterbore depth (\(unit.rawValue))") {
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

    private func holeCoordinateFields(_ hole: HoleCommandDraft, command: ModelCommand) -> some View {
        let unit = document.unit
        let followsCentroid = hole.placementOrigin == .faceCentroid
        let centerAction = switch command.patternKind {
        case .circular: "Center Pattern on Face"
        case .rectangular: "Center Seed on Face"
        case .none: "Center Hole on Face"
        }
        let pickingInput = document.preview == nil && !document.isPreviewing && document.holePatternPick == nil
            && !document.isPickingHoleOmissions && !document.isPickingModelPlaneFace
        return Group {
            Picker("Placement Origin", selection: Binding(get: { hole.placementOrigin }, set: document.setHolePlacementOrigin)) {
                Text("Authored Frame").tag(HoleParameters.PlacementOrigin.authoredFrame)
                Text("Face Centroid").tag(HoleParameters.PlacementOrigin.faceCentroid)
            }
            .disabled(!document.canChangeHolePlacementOrigin)
            if followsCentroid {
                Text("Offsets follow the face’s area center as the part changes.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button(centerAction, systemImage: "scope", action: document.centerHoleOnFace)
                    .disabled(!document.canChangeHolePlacementOrigin)
            }
            if command.patternKind == .circular {
                Picker("Seed Placement", selection: Binding(get: { hole.seedPlacement }, set: { placement in
                    document.changeCommand { $0.setHoleSeedPlacement(placement, unit: unit) }
                })) {
                    ForEach(HoleCommandDraft.SeedPlacement.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
            }
            if command.usesPitchCircle {
                LabeledContent("Pitch Diameter (\(unit.rawValue))") {
                    commandDimension("Pitch Diameter", command, input: .pitchDiameter).frame(maxWidth: 112)
                }
                LabeledContent("Seed Angle (°)") {
                    commandDimension("Seed Angle", command, input: .seedAngle).frame(maxWidth: 112)
                }
            } else {
                LabeledContent("\(followsCentroid ? "Offset X" : "Center X") (\(unit.rawValue))") {
                    commandDimension(followsCentroid ? "Hole offset X" : "Hole center X", command, input: .centerX).frame(maxWidth: 112)
                }
                LabeledContent("\(followsCentroid ? "Offset Y" : "Center Y") (\(unit.rawValue))") {
                    commandDimension(followsCentroid ? "Hole offset Y" : "Hole center Y", command, input: .centerY).frame(maxWidth: 112)
                }
            }
            if pickingInput {
                Text("Click the selected face to move the hole center.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func holeLayoutFields(_ hole: HoleCommandDraft, command: ModelCommand) -> some View {
        let layouts = document.holeLayoutOptions(for: command)
        let names = Dictionary(grouping: layouts, by: \.name)
        let sketch = hole.layoutSketch.flatMap { document.authoringPart.sketches[$0] }
        let curves = sketch?.solution.sketch.entities.filter { HoleParameters.sketchCenter(in: $0.curve) != nil } ?? []
        let ids = Set(curves.map(\.id))
        let missing = hole.sketchCenters.filter { !ids.contains($0) }
        let selected = Set(hole.sketchCenters)
        let limit = HoleParameters.sketchCenterCount.upperBound
        let issue = document.inputIssue
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Layout Sketch", selection: Binding(get: { hole.layoutSketch }, set: document.setHoleLayoutSketch)) {
                Text("Select a sketch").tag(nil as CADID?)
                if let current = hole.layoutSketch, !layouts.contains(where: { $0.id == current }) {
                    let name = document.authoringPart.package.manifest.features.first { $0.id == current }?.name
                    Text(name.map { "Unavailable · \($0)" } ?? "Missing sketch").tag(Optional(current)).disabled(true)
                }
                ForEach(layouts, id: \.id) { layout in
                    if (names[layout.name]?.count ?? 0) > 1,
                       let index = document.authoringPart.package.manifest.features.firstIndex(where: { $0.id == layout.id }) {
                        Text("\(layout.name) · Feature \(index + 1)").tag(Optional(layout.id))
                    } else {
                        Text(layout.name).tag(Optional(layout.id))
                    }
                }
            }
            .modelInput(.profile, issue: issue?.subshapeKey == nil ? issue : nil, tint: style.invalid)
            if layouts.isEmpty {
                Text("Finish a parallel sketch with a circle or arc to place hole centers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !curves.isEmpty || !missing.isEmpty {
                HStack {
                    Text("\(selected.count.formatted()) selected")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("Select All") { document.setHoleSketchCenters(curves.map(\.id)) }
                        .disabled(curves.isEmpty || curves.count > limit || selected == ids)
                    Button("Clear") { document.setHoleSketchCenters([]) }.disabled(selected.isEmpty)
                }
                if curves.count > limit {
                    Text("Select up to \(limit.formatted()) centers.").font(.caption).foregroundStyle(.secondary)
                }
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(Array(curves.enumerated()), id: \.element.id) { index, entity in
                                if let center = HoleParameters.sketchCenter(in: entity.curve) {
                                    let type = entity.curve.kind == .circle ? "Circle" : "Arc"
                                    let coordinates = "X \(Dimensions.format(center.x, unit: document.unit)) · Y \(dimension(center.y))"
                                    holeLayoutCenterRow(entity.id, label: "\(type) \(index + 1) · \(coordinates)", hole: hole, missing: false)
                                }
                            }
                            ForEach(Array(missing.enumerated()), id: \.element) { index, id in
                                holeLayoutCenterRow(id, label: "Missing center \(index + 1)", hole: hole, missing: true)
                            }
                        }
                    }
                    .onChange(of: issue?.subshapeKey, initial: true) { _, key in
                        if let id = hole.sketchCenters.first(where: { $0.description == key }) {
                            scroll.scrollTo(id, anchor: .center)
                        }
                    }
                }
                .frame(height: min(122, CGFloat(curves.count + missing.count) * 24))
                .id("hole-layout-centers")
                HStack {
                    Button("Look at Layout", systemImage: "scope", action: document.lookAtHoleLayout).disabled(curves.isEmpty)
                    Button("Edit Layout", systemImage: "square.and.pencil", action: document.editCommandProfile)
                        .disabled(!document.canEditCommandProfile || document.isWorking)
                }
            }
        }
    }

    private func holeLayoutCenterRow(_ id: CADID, label: String, hole: HoleCommandDraft, missing: Bool) -> some View {
        let selected = hole.sketchCenters.contains(id)
        let issue = document.inputIssue?.subshapeKey == id.description ? document.inputIssue?.message : nil
        return Toggle(isOn: Binding(get: { selected }, set: { enabled in
            let ids = enabled ? hole.sketchCenters + [id] : hole.sketchCenters.filter { $0 != id }
            document.setHoleSketchCenters(ids)
        })) {
            if missing || issue != nil {
                Label(label, systemImage: "exclamationmark.circle").foregroundStyle(style.invalid)
            } else {
                Text(label)
            }
        }
        .disabled(!selected && hole.sketchCenters.count >= HoleParameters.sketchCenterCount.upperBound)
        .help(issue ?? (missing ? "Remove the missing center and select its replacement." : "Use this center in the hole layout."))
        .id(id)
    }

    private func holeField<Value>(_ draft: HoleCommandDraft, _ path: WritableKeyPath<HoleCommandDraft, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: path] }, set: { value in document.changeCommand { $0.hole?[keyPath: path] = value } })
    }

    private func patternFields(_ command: ModelCommand) -> some View {
        let kinds: [ModelCommand.PatternKind] = command.kind == .bodyPattern ? [.rectangular, .circular] : ModelCommand.PatternKind.allCases
        let unit = document.unit
        let patternKind = Binding(get: { command.patternKind }, set: { kind in
            document.changeCommand { $0.setPatternKind(kind, unit: unit) }
        })
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Pattern", selection: patternKind) {
                ForEach(kinds, id: \.self) { Text($0.rawValue).tag($0) }
            }
            switch command.patternKind {
            case .none: EmptyView()
            case .rectangular: rectangularPatternFields(command)
            case .circular: circularPatternFields(command)
            }
            if command.kind == .revolve, command.patternKind != .none {
                Text("Each copy moves the profile and its construction axis together.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let hole = command.hole, command.patternKind != .none {
                holePatternPositions(command, hole: hole)
            }
        }
    }

    private func holePatternPositions(_ command: ModelCommand, hole: HoleCommandDraft) -> some View {
        let pattern = try? command.repetitionPattern(unit: document.unit)
        let positions = pattern?.holePositions ?? []
        let omitted = positions.filter(hole.omittedPositions.contains).count
        let dormant = hole.omittedPositions.subtracting(positions).sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(document.isPickingHoleOmissions ? "Done Picking" : "Pick Positions",
                       systemImage: document.isPickingHoleOmissions ? "checkmark" : "scope",
                       action: document.toggleHoleOmissionPicking)
                    .help("Click a hole center in the viewport to omit or restore that position.")
                    .disabled(!document.isPickingHoleOmissions && !document.canPickHoleOmissions)
                if !hole.omittedPositions.isEmpty {
                    Spacer()
                    Button("Restore All", action: document.restoreHolePatternPositions)
                }
            }
            if !positions.isEmpty {
                LabeledContent("Omitted", value: "\(omitted) of \(positions.count)")
                    .font(.caption).monospacedDigit()
            }
            if !positions.isEmpty || !dormant.isEmpty {
                DisclosureGroup("Pattern Positions", isExpanded: $showsHolePatternPositions) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(positions, id: \.self) { position in
                                if position.isSeed {
                                    Label("\(position.title) · Seed", systemImage: "pin")
                                        .foregroundStyle(.secondary)
                                } else {
                                    Toggle(position.title, isOn: Binding(
                                        get: { !hole.omittedPositions.contains(position) },
                                        set: { _ in document.toggleHolePatternPosition(position) }
                                    )).toggleStyle(.checkbox)
                                }
                            }
                            ForEach(dormant, id: \.self) { position in
                                Button("Restore \(position.title)", systemImage: "arrow.uturn.backward") {
                                    document.toggleHolePatternPosition(position)
                                }
                                .buttonStyle(.borderless)
                                .help("This omitted position is outside the current pattern count.")
                            }
                        }
                        .font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 132)
                }
            }
        }
    }

    private func patternAxes(_ plane: DatumPlane) -> (String, String) {
        switch plane {
        case .xy: ("X", "Y")
        case .xz: ("X", "Z")
        case .yz: ("Y", "Z")
        }
    }

    private func rectangularPatternFields(_ command: ModelCommand) -> some View {
        let axes = command.kind == .bodyPattern && command.patternFace == nil ? patternAxes(command.patternPlane) : ("X", "Y")
        let basis = switch command.kind {
        case .bodyPattern: command.patternFace == nil ? "World axis" : "Face axis"
        case .hole: "Face axis"
        default: "Sketch axis"
        }
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text(basis)
                    Text("Count")
                    Text("Step (\(document.unit.rawValue))")
                }.font(.caption).foregroundStyle(.secondary)
                GridRow {
                    Text("\(axes.0) · Columns")
                    commandDimension("Columns", command, input: .columns)
                        .frame(width: 72)
                    if (try? command.patternCount(command.patternColumns, field: .columns)) == 1 { Text("—") }
                    else {
                        commandDimension("Column spacing", command, input: .columnSpacing)
                    }
                }
                GridRow {
                    Text("\(axes.1) · Rows")
                    commandDimension("Rows", command, input: .rows)
                        .frame(width: 72)
                    if (try? command.patternCount(command.patternRows, field: .rows)) == 1 { Text("—") }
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
        let axes = command.kind == .bodyPattern && command.patternFace == nil ? patternAxes(command.patternPlane) : ("X", "Y")
        let centerTitle = if let hole = command.hole {
            hole.placementOrigin == .faceCentroid ? "Orbit Offset" : "Orbit Center"
        } else { "Center" }
        let hint: String = switch command.kind {
        case .bodyPattern where command.patternFace != nil:
            "Center coordinates start at the face centroid. A positive sweep turns about its outward normal."
        case .bodyPattern:
            switch command.patternPlane {
            case .xy: "Instances include the source. A positive sweep turns around +Z."
            case .xz: "Instances include the source. A positive sweep turns around −Y."
            case .yz: "Instances include the source. A positive sweep turns around +X."
            }
        case .hole where command.usesPitchCircle: "Seed angle starts at local +X and turns toward +Y. A negative sweep reverses the pattern."
        case .hole: "The sweep is around the face normal. A negative angle reverses the pattern."
        default: "The sweep is around the sketch normal. A negative angle reverses the pattern."
        }
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    Text("Instances")
                    commandDimension("Instance count", command, input: .instances)
                }
                GridRow {
                    Text("\(centerTitle) \(axes.0) (\(document.unit.rawValue))")
                    commandDimension("Pattern center \(axes.0)", command, input: .patternCenterX)
                }
                GridRow {
                    Text("\(centerTitle) \(axes.1) (\(document.unit.rawValue))")
                    commandDimension("Pattern center \(axes.1)", command, input: .patternCenterY)
                }
                GridRow {
                    Text("Sweep (°)")
                    commandDimension("Pattern sweep", command, input: .sweep)
                }
            }
            if command.hole != nil {
                holePatternPickButton(.center)
            } else if command.kind == .bodyPattern {
                if command.patternFace == nil {
                    patternCenterPickButton("Pick Center on Datum", help: "Click the selected datum. Nearby clicks snap to the world origin.")
                } else {
                    patternCenterPickButton("Pick Center on Pattern Plane", help: "Click the supporting plane. Nearby clicks snap to the face centroid.")
                }
            } else if command.supportsProfilePattern && command.acceptsSweepExtent && command.usesStartOffset {
                patternCenterPickButton("Pick Center on Start Plane", help: "Click to place the center on the offset start plane. Nearby profile points and the origin snap.")
            } else if command.supportsProfilePattern {
                patternCenterPickButton("Pick Center on Sketch Plane", help: "Click to place the center on the sketch plane. Nearby sketch points and the origin snap.")
            }
            if case .circular(let pattern)? = try? command.repetitionPattern(unit: document.unit) {
                LabeledContent("Angle step", value: "\(ModelCommand.angleText(pattern.angularStep))°")
                    .monospacedDigit().foregroundStyle(style.count)
            }
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func patternCenterPickButton(_ title: String, help: String) -> some View {
        Button(document.isPickingPatternCenter ? "Cancel Center Pick" : title,
               systemImage: document.isPickingPatternCenter ? "xmark" : "scope",
               action: document.togglePatternCenterPicking)
        .help(help)
        .disabled(!document.canPickPatternCenter)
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
        let sketchSpace = if command.kind.usesProfile {
            command.profile.flatMap { document.authoringPart.sketches[$0]?.solution.sketch.coordinateSpace } ?? .datum
        } else { SketchCoordinateSpace.datum }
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
                guard value.isFinite, input.linkedExpression(in: command, unit: unit) == nil else { return nil }
                return ModelDimensionField.Scrub(value: value, step: input.step, bounds: input.bounds(at: value),
                                                 integral: input.kind == .count) { next, _ in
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

    private func booleanFields(_ command: ModelCommand) -> some View {
        let picking = document.isPickingBooleanTools
        let names = document.bodyDisplayNames
        let options = document.booleanToolChoices(for: command)
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Operation", selection: field(command, \.operation)) {
                ForEach(BooleanOperation.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .help("Union combines the bodies. Cut removes all tool volumes. Intersect keeps the volume shared by every body.")
            .disabled(picking)
            HStack {
                Text("Tools").font(.callout.weight(.medium))
                Text("\(command.booleanTools.count)").monospacedDigit().foregroundStyle(style.secondary)
                Spacer()
                Button(picking ? "Done Picking" : "Pick Tools", systemImage: picking ? "checkmark" : "cursorarrow",
                       action: document.toggleBooleanToolPicking)
                    .disabled(!picking && !document.canPickBody(for: .tool))
            }
            ForEach(command.booleanTools.indices, id: \.self) { index in
                booleanToolRow(index, command: command)
                    .id(command.booleanTools[index])
            }
            Menu("Add Tool", systemImage: "plus") {
                ForEach(options, id: \.version) { body in
                    Button(names.label(for: body.id, includingVisibility: true)) { document.setBooleanTool(body.version) }
                }
            }
            .disabled(options.isEmpty || command.booleanTools.count >= Feature.booleanToolLimit)
            .modelInput(.tool, issue: command.booleanTools.isEmpty ? document.inputIssue : nil, tint: style.invalid)
            Toggle("Keep Tools", isOn: field(command, \.keepBooleanTool))
                .help("Retain the selected tools as separate bodies for later features")
                .disabled(picking)
        }
    }

    private func booleanToolRow(_ index: Int, command: ModelCommand) -> some View {
        let version = command.booleanTools[index]
        let choices = document.booleanToolChoices(for: command, replacing: index)
        let available = choices.contains { $0.version == version }
        let names = document.bodyDisplayNames
        let issue = document.inputIssue
        let rowIssue = issue?.subshapeKey == version.bodyId.description ? issue : nil
        return HStack(spacing: 7) {
            Picker("Tool \(index + 1)", selection: Binding(get: { version }, set: { document.setBooleanTool($0, at: index) })) {
                if !available {
                    Text("Unavailable · \(names.label(for: version.bodyId))").tag(version).disabled(true)
                }
                ForEach(choices, id: \.version) { body in
                    Text(names.label(for: body.id, includingVisibility: true)).tag(body.version)
                }
            }
            .modelInput(.tool, issue: rowIssue, tint: style.invalid)
            Button("Remove Tool \(index + 1)", systemImage: "minus.circle") {
                document.setBooleanTool(nil, at: index)
            }
            .labelStyle(.iconOnly)
            .help("Remove this tool from the Boolean")
        }
    }

    private func bodyRoleField(_ role: ModelCommand.BodyRole, command: ModelCommand) -> some View {
        let version = command.body(in: role)
        let binding = Binding(get: { version }, set: { document.setCommandBody($0, for: role) })
        let active = document.bodyPickRole == role
        let title = command.bodyRoleTitle(role)
        let label = title.lowercased()
        return HStack(spacing: 7) {
            Picker(title, selection: binding) {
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
        let bodies = document.commandBodies(for: command).filter { $0.id != excluded }
        let names = document.bodyDisplayNames
        return Group {
            if let version, !bodies.contains(where: { $0.version == version }) {
                let source = document.authoringPart.package.manifest.bodies.contains { $0.id == version.bodyId }
                Text(source ? "Unavailable · \(names.label(for: version.bodyId))" : "Missing body")
                    .tag(Optional(version)).disabled(true)
            }
            ForEach(bodies, id: \.version) { body in
                Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.version))
            }
        }
    }

    private func transformFields(_ command: ModelCommand) -> some View {
        let circular = command.transformMode == .circularEdges
        let offsetTitle = circular ? "Axial Offset" : "Gap"
        let hint = circular
            ? "Positive offset follows the fixed edge’s axis arrow. Twist turns around that axis."
            : "The face centers line up. Positive gap moves outward from the fixed face. Twist turns around that normal."
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Mode", selection: Binding(get: { command.transformMode }, set: document.setTransformMode)) {
                ForEach(ModelCommand.TransformMode.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            if command.alignsReferences {
                ForEach(ModelCommand.AlignmentRole.allCases, id: \.self) { role in
                    alignmentReferenceField(role, command: command)
                }
                Picker(circular ? "Axis Directions" : "Face Normals", selection: field(command, \.alignmentNormalRelation)) {
                    ForEach(RigidTransform.FaceAlignment.NormalRelation.allCases, id: \.self) { relation in
                        Text(alignmentDirectionLabel(relation)).tag(relation)
                    }
                }
                LabeledContent("\(offsetTitle) (\(document.unit.rawValue))") {
                    commandDimension(circular ? "Axial offset" : "Alignment gap", command, input: .alignmentGap).frame(maxWidth: 130)
                }
                LabeledContent("Twist (°)") {
                    commandDimension("Alignment twist", command, input: .alignmentTwist).frame(maxWidth: 130)
                }
                Text(hint)
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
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
                            commandDimension("Rotate \(axis) in degrees", command, input: .rotation(index))
                            commandDimension("Move \(axis) in \(document.unit.rawValue)", command, input: .translation(index))
                        }
                    }
                }
            }
        }
    }

    private func alignmentDirectionLabel(_ relation: RigidTransform.FaceAlignment.NormalRelation) -> String {
        relation == .opposed ? "Opposed" : "Same Direction"
    }

    private func alignmentReferenceField(_ role: ModelCommand.AlignmentRole, command: ModelCommand) -> some View {
        let circular = command.transformMode == .circularEdges
        let title = role.title(for: command.transformMode)
        let active = document.isPickingAlignmentReference(role)
        let bodies = document.alignmentBodies(for: role, command: command)
        let reference = command.alignmentReference(for: role).map(document.alignmentReferenceLabel)
            ?? (circular ? "Select a circular edge" : "Select a planar face")
        return VStack(alignment: .leading, spacing: 5) {
            LabeledContent(title, value: reference)
            HStack(spacing: 8) {
                Button(active ? "Cancel Pick" : "Pick \(title)",
                       systemImage: active ? "xmark" : "cursorarrow") {
                    document.toggleAlignmentReferencePicking(role)
                }
                .accessibilityLabel(active ? "Cancel \(title) Pick" : "Pick \(title)")
                .disabled(!active && !document.canPickAlignmentReferenceInViewport(role))
                if circular {
                    namedAlignmentEdgeMenu(bodies, title: "Choose \(title)") { version, key in
                        document.setAlignmentReference(key, on: version, role: role)
                    }
                } else {
                    namedPlanarFaceMenu(bodies, title: "Choose \(title)") { version, key in
                        document.setAlignmentReference(key, on: version, role: role)
                    }
                }
            }
        }
        .modelInput(role.inputField(for: command.transformMode), issue: document.inputIssue, tint: style.invalid)
    }

    private func namedAlignmentEdgeMenu(_ bodies: [EvaluatedBody], title: String,
                                        select: @escaping (BodyVersion, String) -> Void) -> some View {
        Menu(title) {
            ForEach(bodies) { body in
                let mesh = body.scene.mesh
                let edges = mesh.circularEdges.filter { mesh.edgeReferences[$0.key] != nil }.sorted { $0.key < $1.key }
                if !edges.isEmpty {
                    Menu(document.bodyDisplayNames.label(for: body.id, includingVisibility: true)) {
                        ForEach(edges, id: \.key) { edge in
                            if let key = mesh.edgeReferences[edge.key] {
                                Button("Edge \(edge.key) · Ø \(dimension(2 * edge.radius))") { select(body.version, key) }
                            }
                        }
                    }
                }
            }
        }
        .disabled(bodies.isEmpty || !document.canPickModelPlaneFace)
        .help("Choose a saved circular edge by body, including hidden bodies.")
    }

    private func solidPlaneFields(_ command: ModelCommand) -> some View {
        let datum = Binding(get: { command.solidPlaneDatum }, set: { value in
            if let value { document.setModelPlaneDatum(value) }
        })
        let offsetDirection = switch command.solidPlaneDatum {
        case .xy: "+Z"
        case .xz: "−Y"
        case .yz: "+X"
        case nil: "the selected face’s outward normal"
        }
        return VStack(alignment: .leading, spacing: 8) {
            if command.kind == .bodyMirror {
                copyResultPicker(field(command, \.mirrorResult), newBodyLabel: "New Body")
                if command.joinsMirrorSource {
                    Text("The reflected solid must share a face or overlap the source.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Picker(command.kind.solidPlaneTitle, selection: datum) {
                if command.solidPlaneDatum == nil {
                    Text(document.modelPlaneLabel(command.solidPlane)).tag(nil as DatumPlane?)
                }
                ForEach(DatumPlane.allCases, id: \.self) { plane in
                    Text(plane.rawValue + " datum").tag(Optional(plane))
                }
            }
            HStack(spacing: 8) {
                Button(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick Planar Face",
                       systemImage: document.isPickingModelPlaneFace ? "xmark" : "cursorarrow",
                       action: document.toggleModelPlaneFacePicking)
                    .disabled(!document.canPickModelPlaneFace)
                    .help("Choose a planar face on a visible body.")
                if command.kind == .bodyMirror {
                    namedPlanarFaceMenu(document.midplaneBodies(before: command.id), select: document.setModelPlaneFace)
                }
            }
            .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            LabeledContent("Plane offset (\(document.unit.rawValue))") {
                commandDimension("Plane offset", command, input: .amount).frame(maxWidth: 130)
            }
            Text("Positive offset follows \(offsetDirection).")
                .font(.caption)
                .foregroundStyle(.secondary)
            if command.kind == .bodySplit {
                if command.solidPlaneDatum != nil {
                    Button("Center on Target", systemImage: "scope", action: document.centerSplitPlane)
                        .disabled(!document.canCenterSplitPlane)
                        .help("Move the datum to the midpoint of the target’s bounds along the plane normal.")
                }
                Text("The negative side keeps the target name. The positive side becomes a new body.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func copyResultPicker(_ selection: Binding<BodyCopyResult>, newBodyLabel: String) -> some View {
        Picker("Result", selection: selection) {
            Text(newBodyLabel).tag(BodyCopyResult.newBody)
            Text(BodyCopyResult.joinSource.title).tag(BodyCopyResult.joinSource)
        }
        .pickerStyle(.segmented)
    }

    private func bodyPatternPlaneFields(_ command: ModelCommand) -> some View {
        let datum = Binding(get: { command.patternFace == nil ? command.patternPlane : nil }, set: { value in
            if let value { document.setModelPlaneDatum(value) }
        })
        let bodies = document.midplaneBodies(before: command.id)
        return VStack(alignment: .leading, spacing: 8) {
            copyResultPicker(field(command, \.patternResult), newBodyLabel: "New Bodies")
            if command.joinsPatternSource {
                Text("The source and copies must form one connected solid.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker(command.kind.solidPlaneTitle, selection: datum) {
                if let face = command.patternFace {
                    Text(document.modelPlaneLabel(face)).tag(nil as DatumPlane?)
                }
                ForEach(DatumPlane.allCases, id: \.self) { Text($0.rawValue + " datum").tag(Optional($0)) }
            }
            HStack(spacing: 8) {
                Button(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick Planar Face",
                       systemImage: document.isPickingModelPlaneFace ? "xmark" : "cursorarrow",
                       action: document.toggleModelPlaneFacePicking)
                    .disabled(!document.canPickModelPlaneFace)
                namedPlanarFaceMenu(bodies) { document.setBodyPatternFace($0, key: $1) }
            }
            Button("Look at Pattern Plane", systemImage: "viewfinder") {
                document.lookAtPatternPlane(animated: !reduceMotion)
            }.disabled(command.bodyPatternFrame == nil)
        }
        .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
    }

    private func shellFields(_ command: ModelCommand) -> some View {
        let openings = command.target.map { document.shellOpeningChoices(for: $0) } ?? []
        let canChooseOpening = document.canPickModelPlaneFace && !openings.isEmpty && !document.isCheckingShellOpenings
        let opening = Binding(get: { command.shellOpening }, set: { document.setShellOpening($0) })
        let unit = document.unit
        let independentFloor = Binding(get: { command.hasIndependentShellFloor }, set: { enabled in
            document.changeCommand { $0.setIndependentShellFloor(enabled, unit: unit) }
        })
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                Picker("Opening", selection: opening) {
                    if command.shellOpening == nil {
                        Text("Select opening face").tag(nil as String?).disabled(true)
                    } else if !openings.contains(where: { $0.key == command.shellOpening }) {
                        Text("Unavailable opening").tag(command.shellOpening).disabled(true)
                    }
                    ForEach(openings, id: \.key) { choice in
                        if let area = choice.area {
                            let formatted = MeasurementReading(mode: .area, magnitude: area).formatted(in: unit)
                            Text("\(choice.label) · \(formatted)").tag(Optional(choice.key))
                        } else {
                            Text(choice.label).tag(Optional(choice.key))
                        }
                    }
                }
                .disabled(!canChooseOpening)
                Button {
                    document.toggleModelPlaneFacePicking()
                } label: {
                    Image(systemName: document.isPickingModelPlaneFace ? "xmark" : "cursorarrow")
                        .frame(minWidth: 16)
                }
                .help(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick Opening Face")
                .accessibilityLabel(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick Opening Face")
                .disabled(!canChooseOpening && !document.isPickingModelPlaneFace)
            }
            .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            if document.isCheckingShellOpenings {
                ProgressView("Checking opening faces…").controlSize(.small)
            } else if let issue = document.shellOpeningIssue {
                Label(issue, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(style.invalid)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button("Look at Opening", systemImage: "viewfinder") {
                document.lookAtShellOpening(animated: !reduceMotion)
            }.disabled(!document.canLookAtShellOpening)
            if let depths = document.shellDepths {
                LabeledContent("Stock Depth", value: dimension(depths.stock))
                if let cavity = depths.cavity {
                    LabeledContent("Cavity Depth", value: dimension(cavity))
                }
            }
            LabeledContent("Wall Thickness (\(unit.rawValue))") {
                commandDimension("Wall thickness", command, input: .amount).frame(maxWidth: 130)
            }
            .help("Measure perpendicular to the outside wall, including on tapered faces.")
            Toggle("Independent Floor Thickness", isOn: independentFloor)
            if command.hasIndependentShellFloor {
                LabeledContent("Floor Thickness (\(unit.rawValue))") {
                    commandDimension("Floor thickness", command, input: .floorThickness).frame(maxWidth: 130)
                }
            } else {
                Text("The floor uses the wall thickness.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func sweepEndFaceFields(_ command: ModelCommand) -> some View {
        let label = document.sweepEndFaceLabel(command.endFace, before: command.id)
        let bodies = document.sweepEndFaceBodies(for: command)
        return VStack(alignment: .leading, spacing: 8) {
            LabeledContent("End Face", value: label)
            HStack(spacing: 8) {
                Button(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick End Face",
                       systemImage: document.isPickingModelPlaneFace ? "xmark" : "cursorarrow",
                       action: document.toggleModelPlaneFacePicking)
                    .disabled(!document.isPickingModelPlaneFace && !document.canPickSweepEndFaceInViewport)
                namedPlanarFaceMenu(bodies, title: command.kind == .hole ? "Choose End Face" : "Choose Face",
                                    select: document.setSweepEndFace)
            }
            let hint = if bodies.isEmpty { "Create an earlier body with a planar face." }
                else if command.supportsPattern && command.patternKind != .none {
                    "Each copy ends on the same plane. Choose a face that every copy can reach."
                } else if command.kind == .hole {
                    "The hole ends at the plane of the selected face."
                } else {
                    "The sweep ends at the plane of the selected face."
                }
            Text(hint)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .modelInput(command.endFaceField, issue: document.inputIssue, tint: style.invalid)
    }

    private func namedPlanarFaceMenu(_ bodies: [EvaluatedBody], title: String = "Choose Face",
                                     select: @escaping (BodyVersion, String) -> Void) -> some View {
        Menu(title) {
            ForEach(bodies) { body in
                let mesh = body.scene.mesh
                let faces = mesh.planarFaceKeys.sorted().filter { mesh.faceReferences[$0] != nil }
                if !faces.isEmpty {
                    Menu(document.bodyDisplayNames.label(for: body.id, includingVisibility: true)) {
                        ForEach(faces, id: \.self) { ordinal in
                            if let key = mesh.faceReferences[ordinal] {
                                Button("Face \(ordinal)") { select(body.version, key) }
                            }
                        }
                    }
                }
            }
        }
        .disabled(bodies.isEmpty || !document.canPickModelPlaneFace)
        .help("Choose a persistent planar face by body, including hidden bodies.")
    }

    private func draftFields(_ command: ModelCommand) -> some View {
        let target = command.target.flatMap { document.authoringPart.versions[$0] }
        let references = target?.scene.mesh.faceReferences ?? [:]
        let neutralChoices = target?.scene.mesh.planarFaceKeys.sorted().filter { references[$0] != nil } ?? []
        let missing = command.draftWalls.filter { !command.draftWallChoices.contains($0) }
        let canSelectAll = !command.draftWallChoices.isEmpty
            && Set(command.draftWalls) != Set(command.draftWallChoices)
        let selectAll = { document.changeCommand { $0.draftWalls = $0.draftWallChoices } }
        func label(_ key: String) -> String {
            references.first(where: { $0.value == key }).map { "Face \($0.key)" } ?? "Unavailable face"
        }
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Neutral Face", value: command.draftNeutral.map(label) ?? "Choose a face")
                HStack {
                    Button(document.isPickingModelPlaneFace ? "Cancel Face Pick" : "Pick Neutral Face",
                           systemImage: document.isPickingModelPlaneFace ? "xmark" : "cursorarrow",
                           action: document.toggleModelPlaneFacePicking)
                        .disabled(!document.isPickingModelPlaneFace && !document.canPickModelPlaneFace)
                    Menu("Choose Face") {
                        ForEach(neutralChoices, id: \.self) { ordinal in
                            if let reference = references[ordinal] {
                                Button("Face \(ordinal)") { document.setDraftNeutral(reference) }
                            }
                        }
                    }
                    .disabled(neutralChoices.isEmpty || !document.canPickModelPlaneFace)
                }
            }
            .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    LabeledContent("Walls", value: "\(command.draftWalls.count) selected")
                    Spacer(minLength: 6)
                    if command.draftWallChoices.count > 1 {
                        Button("Select All Walls", action: selectAll)
                            .disabled(!canSelectAll)
                            .help("Select every eligible wall around the neutral face.")
                    }
                }
                HStack {
                    Button(document.isPickingDraftWalls ? "Done Picking Walls" : "Pick Walls",
                           systemImage: document.isPickingDraftWalls ? "checkmark" : "cursorarrow",
                           action: document.toggleDraftWallPicking)
                        .disabled(command.draftWallChoices.isEmpty)
                    Menu("Choose Walls") {
                        Button("Select All Walls", action: selectAll)
                            .disabled(!canSelectAll)
                        Button("Clear Walls") { document.changeCommand { $0.draftWalls = [] } }
                            .disabled(command.draftWalls.isEmpty)
                        Divider()
                        ForEach(command.draftWallChoices, id: \.self) { key in
                            Button {
                                document.toggleDraftWall(key)
                            } label: {
                                if command.draftWalls.contains(key) { Label(label(key), systemImage: "checkmark") }
                                else { Text(label(key)) }
                            }
                        }
                    }
                    .disabled(command.draftWallChoices.isEmpty && command.draftWalls.isEmpty)
                }
                if command.draftNeutral != nil && command.draftWallChoices.isEmpty && !document.isWorking {
                    Text("No supported walls meet this face.").font(.caption).foregroundStyle(.secondary)
                }
                if !missing.isEmpty && !document.isWorking {
                    Button("Remove \(missing.count) Unavailable \(missing.count == 1 ? "Wall" : "Walls")") {
                        document.changeCommand { $0.draftWalls.removeAll { missing.contains($0) } }
                    }
                    .foregroundStyle(style.invalid)
                }
            }
            .modelInput(.faces, issue: document.inputIssue, tint: style.invalid)
            VStack(alignment: .leading, spacing: 6) {
                Text("Draft angle (°)")
                    .accessibilityHidden(true)
                commandDimension("Draft angle (°)", command, input: .amount)
            }
            Text("Positive angles narrow the body away from the neutral face. Negative angles widen it.")
                .font(.caption).foregroundStyle(.secondary)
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
        let suggested = Set(document.inputIssue?.missingTangentEdges ?? [])
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(command.variableFillet ? mesh.edges.filter { $0.isStraight || $0.isCircular } : mesh.edges, id: \.key) { edge in
                    if let key = mesh.edgeReferences[edge.key] {
                        let rejected = rejectedKey == key
                        let tangent = suggested.contains(key)
                        let label = if rejected { "Edge \(edge.key) · Check selection" }
                        else if tangent { "Edge \(edge.key) · Tangent continuation" }
                        else { "Edge \(edge.key)" }
                        let icon = if rejected { "exclamationmark.circle" }
                        else if tangent { "link" }
                        else { selected.contains(key) ? "checkmark.square" : "square" }
                        HStack {
                            Button {
                                document.selectCommandEdge(key, toggling: true)
                            } label: {
                                Label(label, systemImage: icon)
                                    .foregroundStyle(rejected ? style.invalid : tangent ? style.count : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .accessibilityAddTraits(selected.contains(key) ? .isSelected : [])
                            Button {
                                document.inspectCommandEdge(key, generation: document.viewportGeneration)
                            } label: {
                                Image(systemName: "scope")
                                    .foregroundStyle(document.edgeInspection?.pick.key == key ? style.count : style.secondary)
                            }
                            .help("Inspect edge \(edge.key)")
                            .accessibilityLabel("Inspect edge \(edge.key)")
                            .disabled(!document.canPickInViewport || document.bodyPickRole != nil)
                        }
                        .buttonStyle(.borderless)
                    } else {
                        Label("Edge \(edge.key) · Ambiguous", systemImage: "exclamationmark.link")
                            .font(.caption).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.frame(maxHeight: 160)
    }

    private func edgeInspectionDetails(_ inspection: SceneDocument.EdgeInspection, body: EvaluatedBody,
                                       command: ModelCommand) -> some View {
        let key = inspection.pick.key
        let selected = command.resolvedEdgeKeys(in: body).contains { body.scene.mesh.preferredEdgeReference($0) == key }
        let replacing = command.replacingEdgeIndex != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Edge \(inspection.ordinal)", systemImage: "scope").foregroundStyle(style.count)
                Spacer()
                Button(action: document.clearEdgeInspection) { Image(systemName: "xmark") }
                    .help("Close edge inspection").accessibilityLabel("Close Edge Inspection")
            }
            .buttonStyle(.borderless)
            switch inspection.reading {
            case .working:
                ProgressView("Measuring edge…").controlSize(.small)
            case .measured(let length, let centroid):
                LabeledContent("Length", value: MeasurementReading(mode: .length, magnitude: length).formatted(in: document.unit))
                let coordinates = (0..<3).map { Dimensions.format(centroid[$0], unit: document.unit) }.joined(separator: ", ")
                LabeledContent("Centroid", value: "(\(coordinates)) \(document.unit.rawValue)")
            case .failed(let message):
                Text(message).foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Fit Edge", systemImage: "viewfinder", action: document.fitInspectedEdge)
                    .disabled(!document.canFitInspectedEdge)
                Spacer()
                Button(replacing ? "Use as Replacement" : selected ? "Remove Edge" : "Add Edge") {
                    document.selectCommandEdge(key, toggling: true)
                }
                .disabled(replacing && selected)
            }
        }
        .font(.caption)
        .monospacedDigit()
        .padding(8)
        .background(style.window, in: RoundedRectangle(cornerRadius: 6))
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
                .disabled(document.editing)
            }
            if document.canStartFeature,
               let source = FeatureReferences.links(in: document.authoringPart)[body.version.featureId] {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Latest feature").foregroundStyle(.secondary)
                    featureLink(source)
                }
                .font(.caption)
            }
            subshapeSelection(body, kind: subshape)
            HStack {
                Button("Measure", action: document.measure).disabled(document.editing)
                Button("Isolate Selection", action: document.isolateSelection)
                    .disabled(!document.canIsolateSelection)
            }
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
                    if mode == .diameter {
                        Picker("Pick", selection: Binding(get: { document.diameterSource }, set: { document.setDiameterSource($0) })) {
                            ForEach(GeometryService.DiameterSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if mode == .distance {
                        Picker("Pick", selection: Binding(get: { document.distanceSource }, set: { document.setDistanceSource($0) })) {
                            ForEach(DistanceMeasurementSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if mode == .angle {
                        Picker("Pick", selection: Binding(get: { document.angleSource }, set: { document.setAngleSource($0) })) {
                            ForEach(AngleMeasurementSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    if mode == .massProperties { massPropertiesBodyPicker }
                    if mode == .clearance {
                        clearanceBodyPickers
                        Button("Fit Pair", systemImage: "viewfinder", action: document.fitSelection)
                            .disabled(document.clearanceBodies.first == nil || document.clearanceBodies.second == nil
                                      || !document.canFitSelection)
                    }
                    switch document.measurement {
                    case .ready:
                        let hint = switch mode {
                        case .diameter: document.diameterSource.hint
                        case .distance: document.distanceSource.hint(selectingSecond: document.picks.count == 1)
                        case .angle: document.angleSource.hint(selectingSecond: document.picks.count == 1)
                        case .pitchCircle where document.picks.count == 1: "Shift-click two more rims on the same plane."
                        case .pitchCircle where document.picks.count == 2: "Shift-click a third rim on the same plane."
                        default: mode.hint
                        }
                        Text(hint)
                            .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
                    case .working:
                        ProgressView(mode == .clearance ? "Checking bodies…" : "Measuring…").controlSize(.small)
                    case .failed(let message):
                        Label(message, systemImage: "exclamationmark.circle")
                            .foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
                    case .reading(let reading):
                        let title: String? = switch mode {
                        case .distance: document.distanceSource.resultTitle
                        case .angle: document.angleSource.resultTitle
                        case .wallThickness: "Thickness at Selected Point"
                        default: nil
                        }
                        measurementValue(reading, showKind: mode == .automatic, title: title)
                        if mode == .wallThickness {
                            Text("Click another point to sample the thickness there.")
                                .font(.caption).foregroundStyle(style.secondary)
                        }
                    case .pitchCircle(let result):
                        pitchCircleReading(result)
                    case .massProperties(let properties):
                        MassPropertiesInspector(properties: properties, unit: document.unit, style: style,
                                                densityText: $document.massDensityText)
                    case .clearance(let result):
                        if result.overlapVolume > 0 {
                            measurementValue(.init(mode: .volume, magnitude: result.overlapVolume), title: "Overlap Volume")
                        } else if result.distance > 0 {
                            measurementValue(result.distanceReading, title: "Minimum Clearance")
                        } else {
                            measurementValue(.init(mode: .distance, magnitude: 0), title: "Contact within Tolerance")
                        }
                    }
                    if mode == .pitchCircle, !document.picks.isEmpty { pitchCircleRims }
                    unitPicker
                    if mode.pickKind != .body, mode != .wallThickness, let body = document.focusedBody {
                        subshapeSelection(body, kind: document.measurementPickKind ?? subshape,
                                          showsType: mode == .automatic,
                                          addsByDefault: mode == .distance || mode == .angle || mode == .pitchCircle)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Clear Selection", action: document.clearMeasurementSelection)
                    .disabled(document.selectedBody == nil && document.selectedFeature == nil && document.picks.isEmpty
                              && document.clearanceBodies.first == nil && document.clearanceBodies.second == nil)
                Spacer()
                Button("Done", action: document.finishMeasurement).keyboardShortcut(.cancelAction)
            }
        }
        .padding(14)
    }

    private func pitchCircleReading(_ result: PitchCircleMeasurement) -> some View {
        // Suppress floating-point noise at the world axes without changing the measured center.
        let scale = max(1, result.radius, abs(result.center.x), abs(result.center.y), abs(result.center.z))
        let roundoff = 32 * Double.ulpOfOne * scale
        return VStack(alignment: .leading, spacing: 8) {
            measurementValue(.init(mode: .diameter, magnitude: result.diameter), title: "Pitch Circle Diameter")
            Text("Center in World Coordinates").font(.caption.weight(.medium)).foregroundStyle(style.secondary)
            ForEach(0..<3) { index in
                let coordinate = result.center[index]
                let reading = MeasurementReading(mode: .length, magnitude: abs(coordinate) <= roundoff ? 0 : coordinate)
                LabeledContent(["X", "Y", "Z"][index], value: reading.formatted(in: document.unit))
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Text("Shift-click another rim to check whether it lies on the circle.")
                .font(.caption).foregroundStyle(style.secondary)
        }
    }

    private var pitchCircleRims: some View {
        let names = document.bodyDisplayNames
        return GroupBox("Selected Rims") {
            ForEach(Array(document.picks.enumerated()), id: \.offset) { index, pick in
                HStack(spacing: 6) {
                    Text("Rim \(index + 1)").fontWeight(.semibold)
                    Text(names.label(for: pick.version.bodyId)).lineLimit(1).foregroundStyle(style.secondary)
                    Spacer()
                    Button {
                        document.select(pick, additive: true, generation: document.viewportGeneration)
                    } label: {
                        Image(systemName: "xmark.circle")
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove Rim \(index + 1)")
                    .help("Remove Rim \(index + 1)")
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var massPropertiesBodyPicker: some View {
        let names = document.bodyDisplayNames
        return Picker("Body", selection: Binding(get: { document.focusedBody?.id }, set: { body in
            if let body { document.selectBody(body) }
            else { document.clearMeasurementSelection() }
        })) {
            Text("Select a body").tag(nil as CADID?)
            ForEach(document.part.bodies) { body in
                Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.id))
            }
        }
    }

    private var clearanceBodyPickers: some View {
        let names = document.bodyDisplayNames
        return ForEach(ClearanceBodyPair.Role.allCases, id: \.self) { role in
            let other = document.clearanceBodies[role == .first ? .second : .first]
            Picker(role.rawValue,
                   selection: Binding(get: { document.clearanceBodies[role] },
                                      set: { document.setClearanceBody($0, for: role) })) {
                Text("Select a body").tag(nil as CADID?)
                ForEach(document.part.bodies.filter { $0.id != other }) { body in
                    Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.id))
                }
            }
        }
    }

    private func measurementValue(_ reading: MeasurementReading, showKind: Bool = false, title: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title = title ?? (showKind ? reading.mode.rawValue : nil) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(style.secondary)
            }
            Text(reading.formatted(in: document.unit))
                .font(.system(.title2, design: .monospaced).weight(.medium))
                .textSelection(.enabled)
                .accessibilityIdentifier("measurement-result")
            if reading.mode == .angle, document.angleSource == .faces {
                let supplementary = MeasurementReading(mode: .angle, magnitude: .pi - reading.magnitude)
                LabeledContent("Supplementary angle", value: supplementary.formatted(in: document.unit))
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            if reading.mode != .wallThickness, let delta = reading.span?.delta {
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
                case .edge: mesh.edges.lazy.filter { !document.measuresCircularEdgesOnly || $0.isCircular }.map(\.key).sorted()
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
                                .disabled(!document.isWithinBodyIsolation(body.id))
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
        let includesDownstream = bodies.contains { $0.version.featureId != command.id }
        let splitBodies = command.kind == .bodySplit ? document.previewBodies : []
        if let negative = splitBodies.first(where: { $0.id == command.target?.bodyId }),
           let positive = splitBodies.first(where: { $0.id != negative.id }) {
            if includesDownstream {
                Text("Showing the result after downstream features.")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            let names = BodyDisplayNames(document.displayPart.package.manifest.bodies)
            geometrySummary(splitBodies, title: "Split Result")
            LabeledContent("Negative side · \(names.label(for: negative.id))", value: volume(negative.scene.properties.volume))
            LabeledContent("Positive side · \(names.label(for: positive.id))", value: volume(positive.scene.properties.volume))
        } else if bodies.isEmpty {
            Text("No affected bodies are visible.").font(.caption).foregroundStyle(style.secondary)
        } else {
            if includesDownstream {
                Text("Showing the result after downstream features.")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            let names = BodyDisplayNames(document.displayPart.package.manifest.bodies)
            let title = if command.kind == .bodyPattern, !includesDownstream {
                    document.previewJoinsCopySource ? "Joined Pattern" : "Pattern Copies"
                }
                else if command.kind == .bodyMirror, !includesDownstream, document.previewJoinsCopySource { "Joined Body" }
                else if command.kind == .bodyMirror, !includesDownstream { "Mirrored Body" }
                else if includesDownstream && bodies.count == 1 { "Preview · \(names.label(for: bodies[0].id))" }
                else { "Preview Geometry" }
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
        Button("Parameters…", systemImage: "function", action: document.beginParameterEditing)
            .disabled(!document.canEditParameters)
        Divider()
        HStack {
            Button("Open STEP", action: openSTEP)
                .disabled(document.featureInsertion != nil)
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
