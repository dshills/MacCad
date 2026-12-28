import MacCadCore
import MacCadSketch
import SwiftUI

extension DatumPlane {
    var normalAxisLabel: String { self == .xy ? "+Z" : self == .xz ? "−Y" : "+X" }
    var planeAxisLabels: (String, String) { self == .xy ? ("X", "Y") : self == .xz ? ("X", "Z") : ("Y", "Z") }
}

extension LengthUnit {
    func formatEditableLength(_ millimeters: Double) -> String { "\(Dimensions.format(millimeters, unit: self)) \(rawValue)" }
}

private extension RigidTransform.FaceAlignment.NormalRelation {
    var label: String { self == .opposed ? "Opposed" : "Same Direction" }
}

private extension FeatureRepeatParameters.Mode {
    var repeatTitle: String { self == .cut ? "Cut" : "Join" }
}

private extension SpurGearParameters {
    var toothStyle: String {
        if let wormStarts { return wormStarts > 0 ? "Right-hand worm" : "Left-hand worm" }
        if bevelMateTeeth != nil { return helixAngle == 0 ? "Straight bevel" : "Spiral bevel" }
        if herringbone { return "Herringbone" }
        if helixAngle == 0 { return "Straight" }
        return helixAngle > 0 ? "Right-hand helical" : "Left-hand helical"
    }
}

private extension GearRackParameters {
    var toothStyle: String {
        if herringbone { return "Herringbone" }
        return helixAngle == 0 ? "Straight" : "Helical"
    }
    var shiftLabel: String { herringbone ? "Center Shift X" : "End Shift X" }
}

private extension FeatureRepeatParameters.Arrangement {
    var repeatTitle: String {
        switch self { case .linearX: "Linear X"; case .linearY: "Linear Y"; case .circular: "Circular" }
    }
}

private extension SweepParameters.SectionProfile {
    func summary(unit: LengthUnit) -> String {
        switch self {
        case .circle(_, let radius): "Circle Ø\(unit.formatEditableLength(2 * radius))"
        case .rectangle(_, let width, let height):
            "Rectangle \(Dimensions.format(width, unit: unit)) × \(unit.formatEditableLength(height))"
        case .polygon(_, let sides, let radius):
            "\(sides)-sided polygon · max R\(unit.formatEditableLength(radius))"
        case .roundedRectangle(_, let width, let height, let radius):
            "Rounded rectangle \(Dimensions.format(width, unit: unit)) × \(unit.formatEditableLength(height)) · R\(unit.formatEditableLength(radius))"
        }
    }
}

private extension SweepWallSection {
    func size(atOffset offset: Double, unit: LengthUnit) -> String {
        func dimensions(_ width: Double, _ height: Double) -> String {
            "\(Dimensions.format(width + 2 * offset, unit: unit)) × \(unit.formatEditableLength(height + 2 * offset))"
        }
        switch profile {
        case .circle(_, let radius): return "Ø\(unit.formatEditableLength(2 * (radius + offset)))"
        case .rectangle(_, let width, let height): return dimensions(width, height)
        case .roundedRectangle(_, let width, let height, let radius):
            return "\(dimensions(width, height)) · R\(unit.formatEditableLength(radius + offset))"
        case .polygon: return shortestEdge(atOffset: offset).map(unit.formatEditableLength) ?? "—"
        }
    }
}

func enumPicker<V: Hashable & CaseIterable & RawRepresentable>(_ title: String, selection: Binding<V>) -> some View
    where V.AllCases: RandomAccessCollection, V.RawValue == String {
    Picker(title, selection: selection) { ForEach(V.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
}

@MainActor private func bound<V: Sendable>(_ value: V, _ set: @escaping @MainActor @Sendable (V) -> Void) -> Binding<V> {
    Binding(get: { value }, set: set)
}

struct ErrorBanner: View {
    let message: String
    var icon = "exclamationmark.circle", tint: Color = .red, prefix = "", accessibilityID: String? = nil
    var helpTopic: String?

    var body: some View {
        let label = Label(prefix + message, systemImage: icon).foregroundStyle(tint).fixedSize(horizontal: false, vertical: true)
        if let accessibilityID { label.accessibilityIdentifier(accessibilityID) } else { label }
        if let helpTopic, let article = LearningHelp.article(helpTopic), let hint = LearningHelp.suggestion(article, for: message) {
            DisclosureGroup("What can I try?") {
                VStack(alignment: .leading, spacing: 6) {
                    Text(hint).fixedSize(horizontal: false, vertical: true)
                    Button(article.title) {
                        NotificationCenter.default.post(name: .learningHelpRequested, object: helpTopic)
                    }.buttonStyle(.link)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }.font(.callout)
        }
    }
}

struct InspectorFooter: View {
    var cancelTitle = "Cancel", cancelShortcut = true
    let cancel: () -> Void
    let primaryTitle: String
    var primaryShortcut = true, primaryDisabled = false
    let primary: () -> Void

    var body: some View {
        HStack {
            Button(cancelTitle, action: cancel).keyboardShortcut(cancelShortcut ? .cancelAction : nil)
            Spacer()
            Button(primaryTitle, action: primary).buttonStyle(.borderedProminent)
                .keyboardShortcut(primaryShortcut ? .defaultAction : nil).disabled(primaryDisabled)
        }
    }
}

struct ReviewGeometryPicker: View {
    let title: String
    @ObservedObject var document: SceneDocument

    var body: some View {
        enumPicker(title, selection: Binding(get: { document.reviewView }, set: { @MainActor in document.setReviewView($0) }))
            .pickerStyle(.segmented).labelsHidden()
    }
}

struct PickToggleButton: View {
    let active: Bool, title: String, activeTitle: String
    var icon = "cursorarrow", activeIcon = "xmark", iconOnly = false
    let action: () -> Void

    var body: some View {
        let label = active ? activeTitle : title
        if iconOnly {
            Button(action: action) { Image(systemName: active ? activeIcon : icon).frame(minWidth: 16) }
                .help(label).accessibilityLabel(label)
        } else {
            Button(label, systemImage: active ? activeIcon : icon, action: action)
        }
    }
}

struct BodyVersionPicker: View {
    let title: String
    var placeholder = "Choose a body"
    let selection: Binding<BodyVersion?>
    let bodies: [EvaluatedBody]
    let names: BodyDisplayNames
    var missingLabel: ((BodyVersion) -> String)? = nil

    var body: some View {
        Picker(title, selection: selection) {
            Text(placeholder).tag(nil as BodyVersion?)
            if let version = selection.wrappedValue, !bodies.contains(where: { $0.version == version }) {
                Text(missingLabel?(version) ?? "Unavailable · \(names.label(for: version.bodyId))").tag(Optional(version)).disabled(true)
            }
            ForEach(bodies, id: \.version) { body in
                Text(names.label(for: body.id, includingVisibility: true)).tag(Optional(body.version))
            }
        }
    }
}

struct PlanarFacePicker: View {
    let title: String
    let selection: Binding<String?>
    let mesh: DisplayMesh?
    var showsUnavailable = true

    var body: some View {
        Picker(title, selection: selection) {
            Text("Choose a face").tag(nil as String?)
            if showsUnavailable, let key = selection.wrappedValue, mesh?.hasPersistentPlanarFace(for: key) != true {
                Text("Unavailable face").tag(Optional(key)).disabled(true)
            }
            if let mesh {
                ForEach(mesh.persistentPlanarFaceOrdinals.sorted(), id: \.self) { ordinal in
                    if let key = mesh.faceReferences[ordinal] { Text("Face \(ordinal)").tag(Optional(key)) }
                }
            }
        }.disabled(mesh == nil)
    }
}

private struct FaceStartInspector: View {
    @ObservedObject var document: SceneDocument
    let start: SceneDocument.FaceStart
    @CurrentWorkspaceStyle private var style
    @State private var faces: [FaceRow] = []

    private struct FaceRow: Identifiable {
        let id: String
        let ordinal: UInt32
        let direction: String

        static func rows(in mesh: DisplayMesh) -> [Self] {
            var remaining = Set(mesh.persistentPlanarFaceOrdinals)
            var rows: [Self] = []
            for (index, ordinal) in mesh.faceKeys.enumerated() {
                guard remaining.remove(ordinal) != nil, let key = mesh.faceReferences[ordinal] else { continue }
                let n = mesh.vertices[Int(mesh.indices[index * 3])].normal
                let title: String
                if abs(n.z) > 0.99999 { title = n.z > 0 ? "Top · +Z" : "Bottom · −Z" }
                else if abs(n.y) > 0.99999 { title = n.y > 0 ? "Back · +Y" : "Front · −Y" }
                else if abs(n.x) > 0.99999 { title = n.x > 0 ? "Right · +X" : "Left · −X" }
                else { title = "Angled" }
                rows.append(.init(id: key, ordinal: ordinal, direction: title))
                if remaining.isEmpty { break }
            }
            return rows.sorted { $0.ordinal < $1.ordinal }
        }
    }

    var body: some View {
        let bodies = start.bodies
        let names = document.bodyDisplayNames
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 11) {
                Image(systemName: start.missed ? "exclamationmark.triangle" : start.tool.icon)
                    .font(.title2).foregroundStyle(start.missed ? style.count : style.linear)
                    .frame(width: 36, height: 36)
                    .background((start.missed ? style.count : style.linear).opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(start.tool.rawValue).font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                    Text(start.missed ? "No flat face there. Try again or use the list." : start.tool.instruction)
                        .foregroundStyle(start.missed ? style.count : style.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            if bodies.count > 1 {
                BodyVersionPicker(title: "Body", selection: Binding(get: { start.body }, set: { version in
                    if let version { document.browseStartFace(on: version, key: nil) }
                }), bodies: bodies, names: names)
            } else {
                Label(names.label(for: start.body.bodyId), systemImage: "cube").lineLimit(1)
            }
            Text("Choose from \(faces.count) flat \(faces.count == 1 ? "face" : "faces")")
                .font(.callout).foregroundStyle(style.secondary)
            List(faces, selection: Binding<String?>(get: { start.candidate?.key }, set: { key in
                document.browseStartFace(on: start.body, key: key)
            })) { face in
                HStack {
                    Image(systemName: start.candidate?.key == face.id ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(start.candidate?.key == face.id ? style.linear : style.secondary)
                        .accessibilityHidden(true)
                    Text(face.direction)
                    Spacer()
                    Text("Face \(face.ordinal)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(.vertical, 3)
            }
            .listStyle(.inset).accessibilityLabel("Flat faces")
            .frame(maxHeight: max(64, CGFloat(faces.count) * 31 + 12))
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .task(id: start.body) {
                faces = bodies.first { $0.version == start.body }.map { FaceRow.rows(in: $0.scene.mesh) } ?? []
            }
            HStack {
                Button("Cancel", action: document.cancelCommand).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Use Face") {
                    document.acceptStartFace(start.candidate, generation: document.viewportGeneration)
                }.disabled(start.candidate == nil).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent)
            }
            Spacer(minLength: 0)
        }.padding(14)
    }
}

struct BodyRenameDraft {
    struct Target: Equatable { let id: CADID, name: String }
    private var target: Target?
    private var text = ""

    mutating func update(_ target: Target?, text: String? = nil) { self.target = target; self.text = text ?? target?.name ?? "" }
    func text(for target: Target) -> String { self.target == target ? text : target.name }
    func submission(for displayed: Target, selected: Target?) -> String? { displayed == selected && displayed == target ? text : nil }
}

struct NavigatorFilter: Equatable {
    private let terms: [String]
    init(_ query: String) { terms = query.split(whereSeparator: \.isWhitespace).map(String.init) }
    var isActive: Bool { !terms.isEmpty }
    func matches(_ labels: String...) -> Bool { matches(labels) }
    func matches(_ labels: [String]) -> Bool { terms.allSatisfy { term in labels.contains { $0.localizedStandardContains(term) } } }

    /// Rows often share the same component, state and finish. Find the
    /// terms left for the unique name once per combination, per search.
    func rowMatcher() -> (String, [String]) -> Bool {
        var remaining = [[String]: [String]]()
        return { name, fields in
            // Keep the short-circuiting path for long, pasted queries.
            if terms.count > 16 { return matches([name] + fields) }
            let needed: [String]
            if let cached = remaining[fields] { needed = cached }
            else {
                needed = terms.filter { term in !fields.contains { $0.localizedStandardContains(term) } }
                remaining[fields] = needed
            }
            return needed.allSatisfy { name.localizedStandardContains($0) }
        }
    }

    func matchesAssembly(_ names: [String], visibility: String) -> Bool {
        guard isActive else { return true }
        if names.contains(where: { $0.localizedStandardContains(terms.joined(separator: " ")) }) { return true }
        let isVis: (String) -> Bool = { ["visible", "hidden"].contains($0.lowercased()) }
        let qualifiers = terms.filter(isVis)
        guard !qualifiers.isEmpty, qualifiers.allSatisfy({ $0.caseInsensitiveCompare(visibility) == .orderedSame }) else { return false }
        let name = terms.filter { !isVis($0) }.joined(separator: " ")
        return name.isEmpty || names.contains { $0.localizedStandardContains(name) }
    }
}

private enum NavigatorScope: Hashable { case project, activeComponent }

/// One search definition for the sidebar and MCP. Visibility in a query is
/// saved visibility. Isolation additionally respects temporary and component hiding.
@MainActor struct NavigatorBodyResults {
    struct Query: Equatable {
        let filter: NavigatorFilter
        let activeOnly: Bool
        let owner: CADID?
        let byAssembly: Bool
    }
    private let all: [EvaluatedBody]
    var totalBodyCount: Int { all.count }
    let names: BodyDisplayNames
    let records: [CADID: BodyRecord]
    let scoped: [EvaluatedBody]
    let bodies: [EvaluatedBody]
    let matches: Set<CADID>
    let assembly: AssemblyNavigator?
    let hasAssemblies: Bool

    init(_ document: SceneDocument, filter: NavigatorFilter, activeComponentOnly: Bool, byAssembly: Bool, previous: Self?) {
        let part = document.authoringPart, manifest = part.package.manifest
        let names = document.featureInsertion == nil ? document.bodyDisplayNames : BodyDisplayNames(manifest.bodies)
        let records = previous?.records ?? Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0) })
        let components = document.componentRows
        let owners = components.count > 1 ? Dictionary(uniqueKeysWithValues: components.map { ($0.id, $0.name) }) : [:]
        let all = previous?.all ?? part.bodies
        self.all = all
        let scoped = activeComponentOnly ? all.filter { document.componentOwner(ofBody: $0.id) == document.activeComponentID } : all
        let hierarchy = document.featureInsertion == nil ? document.assemblyNavigator
            : AssemblyNavigator(features: manifest.features, activeBodies: Set(part.active.keys))
        let assembly = byAssembly && !hierarchy.roots.isEmpty ? hierarchy : nil
        let groups = filter.isActive ? Dictionary(uniqueKeysWithValues: (manifest.explodedView?.groups ?? []).flatMap { group in
            group.bodyIDs.map { ($0, group.name) }
        }) : [:]
        let matchesRow = filter.rowMatcher()
        let bodies = filter.isActive ? scoped.filter { body in
            let record = records[body.id]
            let visibility = record?.visible == false ? "Hidden" : "Visible"
            let name = names.label(for: body.id)
            var labels: [String] = []
            if let owner = owners[document.componentOwner(ofBody: body.id)] { labels.append(owner) }
            if let finish = record?.appearance.displayName { labels.append(finish) }
            if let group = groups[body.id] { labels.append(group) }
            if let branch = assembly?.labelsByBody[body.id] {
                return filter.matchesAssembly(branch + [name] + labels, visibility: visibility)
            }
            labels.append(visibility)
            return matchesRow(name, labels)
        } : scoped
        self.names = names
        self.records = records
        self.scoped = scoped
        self.bodies = bodies
        self.matches = Set(bodies.map(\.id))
        self.assembly = assembly
        self.hasAssemblies = !hierarchy.roots.isEmpty
    }
}

struct AssemblyNavigator {
    struct GroupID: Hashable { let importFeature: CADID; let path: [String] }
    enum Item: Hashable { case group(GroupID), body(CADID) }
    struct Group { let title: String; var children: [Item] = [], bodies: Set<CADID> = [] }
    struct Row: Identifiable { let id: Item; let depth: Int; let title: String? }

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
                var parent = root, labels = [groups[root]?.title ?? source]
                groups[root]?.bodies.insert(part.bodyId)
                let branchLength = part.instancePath.count - (slots[part.instancePath] == 1 ? 1 : 0)
                // STEP import supports depths 0...64. Bound traversal of older package metadata too.
                for index in 0..<min(65, max(0, branchLength)) {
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
                case .body(let id): if matching.contains(id) { rows.append(Row(id: item, depth: depth, title: nil)) }
                case .group(let id):
                    guard let group = groups[id] else { continue }
                    occurrences[group.title, default: 0] += 1
                    guard !group.bodies.isDisjoint(with: matching) else { continue }
                    let title = titleCounts[group.title] == 1 ? group.title : "\(group.title) (\(occurrences[group.title, default: 1]))"
                    rows.append(Row(id: item, depth: depth, title: title))
                    if !collapsed.contains(id) { append(group.children, depth: depth + 1) }
                }
            }
        }
        append(roots, depth: 0)
        return rows
    }

    // The file node is a browser convenience. STEP product branches
    // begin one level below it. Number by occurrence, never by title.
    var stepGroupsByBody: [CADID:[GeometryService.STEPGroup]] {
        var result: [CADID:[GeometryService.STEPGroup]] = [:]
        var stack: [GeometryService.STEPGroup] = []
        for (index,row) in rows(matching:Set(labelsByBody.keys),collapsed:[]).enumerated() {
            let depth = max(0,row.depth-1)
            if stack.count > depth { stack.removeLast(stack.count-depth) }
            switch row.id {
            case .group(let id):
                if row.depth > 0, let title = groups[id]?.title { stack.append(.init(key:"step/\(index)",name:title)) }
            case .body(let id): result[id] = stack
            }
        }
        return result
    }

    var breadcrumbsByBody: [CADID: [String]] {
        var result: [CADID: [String]] = [:], path: [String] = []
        for row in rows(matching: Set(labelsByBody.keys), collapsed: []) {
            if path.count > row.depth { path.removeLast(path.count - row.depth) }
            switch row.id {
            case .group: if let title = row.title { path.append(title) }
            case .body(let id): result[id] = path
            }
        }
        return result
    }
}

struct FeatureReferences {
    struct Link: Identifiable { let id: CADID, title: String, state: FeatureState? }
    struct Input: Identifiable { let id: Int, label: String, detail: String?, producer: Link?, missingProducer: Bool }
    struct Dependent: Identifiable { let feature: Link, roles: [String]; var id: CADID { feature.id } }

    private enum Role: String {
        case datum = "Sketch plane", profile = "Profile", target = "Target body", source = "Source body", tool = "Tool body"
        case featureSource = "Source feature"
        case face = "Support face", edge = "Edge", pathNormal = "Path-normal plane", projectedEdge = "Projected edge"
        case vertex = "Sketch plane vertex", holeLayout = "Layout sketch"
        init(_ input: FeatureInput, for parameters: Feature.Parameters) {
            self = switch input {
            case .datum: .datum; case .pathNormal: .pathNormal
            case .profile: if case .hole = parameters { .holeLayout } else { .profile }
            case .featureSource: .featureSource
            case .target:
                switch parameters { case .fittedPart, .matchingNut: .source; default: .target }
            case .tool: .tool; case .face: .face; case .edge: .edge
            case .vertex: .vertex; case .projectedEdge: .projectedEdge
            }
        }
    }

    let inputs: [Input], dependents: [Dependent]

    init(_ feature: Feature, in part: PartEvaluation) {
        let features = part.package.manifest.features, links = Self.links(in: part)
        let names = BodyDisplayNames(part.package.manifest.bodies), bodyIDs = Set(part.package.manifest.bodies.map(\.id))
        let edgeInputs = feature.inputs.indices.filter { Role(feature.inputs[$0], for: feature.parameters) == .edge }
        let showsFaceOrdinals = switch feature.parameters {
        case .draft, .localFace, .twoDistanceChamfer, .distanceAngleChamfer, .hole, .thread: true
        default: feature.isMidplaneSketch || feature.isAngledSketch
        }
        inputs = feature.inputs.enumerated().compactMap { index, input in
            let role = Role(input, for: feature.parameters)
            if role == .edge && index != edgeInputs.first { return nil }
            let label: String = switch (role, feature.parameters) {
            case (.target, .bodyPattern), (.target, .pathPattern), (.target, .pointPattern), (.target, .bodyMirror), (.target, .bodyInstance): "Source body"
            case (.profile, .pathPattern): "Path sketch"
            case (.profile, .pointPattern): "Layout sketch"
            case (.source, .matchingNut): "Source screw"
            case (.face, .bodyPattern): "Pattern face"
            case (.datum, .bodyMirror): "Mirror plane"
            case (.face, .bodyMirror): "Mirror face"
            case (.datum, .bodySplit): "Split plane"
            case (.face, .bodySplit): "Split face"
            case (.profile, .bodySplit): "Split sketch plane"
            case (.face, .shell(let p)) where p.method == .thickenSymmetric: "Center surface"
            case (.face, .shell(let p)) where p.method == .thickenTwoSided: "Reference surface"
            case (.face, .shell(let p)): p.method?.isThickening == true ? "Retained surface" : "Opening face"
            case (.face, .draft): index == 1 ? "Neutral face" : "Drafted wall"
            case (.face, .thread): "Cylindrical wall"
            case (.edge, .thread): "Start rim"
            case (.face, .twoDistanceChamfer), (.face, .distanceAngleChamfer): "Reference face"
            case (.face, .sketch) where feature.isMidplaneSketch: index == 0 ? "First midplane face" : "Second midplane face"
            case (.face, .sketch) where feature.isAngledSketch: "Reference face"
            case (.edge, .sketch) where feature.isAngledSketch: "Hinge edge"
            case (.edge, .revolve): "Axis edge"
            case (.profile, .revolve(let p)) where p.thinWallThickness != nil: "Wall path"
            case (.profile, .extrude(let p)) where p.thinWallThickness != nil: "Wall path"
            case (.vertex, .sketch): VertexPlaneDraft.Slot(rawValue: index)?.label ?? role.rawValue
            case (.featureSource, .loft), (.featureSource, .hollowLoft), (.featureSource, .loftOnBody): "Guide rail"
            case (.profile, .loft), (.profile, .hollowLoft): "Section \(index + 1)"
            case (.profile, .loftOnBody): "Section \(index)"
            case (.profile, .sweep): index == 0 ? "Section sketch" : "Path sketch"
            case (.face, .extrude(let p)) where p.extent == .toFace: "End face"
            case (.target, _) where feature.isScopedProfileJoin:
                index == 1 ? "Primary Body" : "Absorbed Body \(index - 1)"
            case (.target, .extrude(let p)) where p.multipleTargets: "Target \(index)"
            case (.target, .revolve(let p)) where p.multipleTargets: "Target \(index)"
            case (.target, .hole) where feature.isSketchPlaneHole: "Stock \(index + 1)"
            case (.target, .hole(let p)) where p.multipleTargets:
                index == 0 ? "Entry Body" : "Additional Stock \(index - 1)"
            case (.target, .repeatFeature) where feature.repeatTargets.count > 1: "Target \(index)"
            case (.face, .hole): index == 2 ? "End face" : "Entry face"
            case (.tool, .boolean) where feature.booleanTools.count > 1: "Tool \(index)"
            case (.edge, _) where edgeInputs.count > 1: "\(edgeInputs.count) edge references"
            default: role.rawValue
            }
            let producer = input.producer.flatMap { links[$0] }
            let detail: String? = switch input {
            case .datum(let plane): "\(plane.rawValue) datum"
            case .pathNormal(let path, let segment, let endpoint): {
                if let segments = part.sketches[path]?.solution.sketch.entities.filter(SweepParameters.isPathSegment),
                   let index = segments.firstIndex(where: { $0.id == segment }) {
                    let sketch: SketchParameters? = if case .sketch(let parameters) = feature.parameters { parameters } else { nil }
                    let position = endpoint.positionTitle(on: segments[index].curve, angle: sketch?.pathAngle,
                                                          distance: sketch?.pathDistance, unit: part.package.manifest.displayLengthUnit)
                    return "Segment \(index + 1) · \(position)"
                }
                return "Path segment unavailable"
            }()
            case .profile, .featureSource: nil
            case .target(let version), .tool(let version), .face(let version, _), .edge(let version, _),
                 .vertex(let version, _), .projectedEdge(let version, _, _):
                Self.bodyInputDetail(input, version: version, bodyIDs: bodyIDs, names: names, mesh: part.versions[version]?.scene.mesh,
                                     showsFaceOrdinals: showsFaceOrdinals, showsAngledEdge: feature.isAngledSketch, hasProducer: producer != nil)
            }
            return Input(id: index, label: label, detail: detail, producer: producer, missingProducer: input.producer != nil && producer == nil)
        }
        dependents = features.compactMap { candidate in
            var roles: [Role] = []
            for input in candidate.inputs where input.producer == feature.id {
                let role = Role(input, for: candidate.parameters); if !roles.contains(role) { roles.append(role) }
            }
            guard !roles.isEmpty, let link = links[candidate.id] else { return nil }
            return Dependent(feature: link, roles: roles.map(\.rawValue))
        }
    }

    private static func bodyInputDetail(_ input: FeatureInput, version: BodyVersion, bodyIDs: Set<CADID>, names: BodyDisplayNames,
                                        mesh: DisplayMesh?, showsFaceOrdinals: Bool, showsAngledEdge: Bool, hasProducer: Bool) -> String {
        guard bodyIDs.contains(version.bodyId) else { return "Deleted body" }
        let name = names.label(for: version.bodyId)
        if showsFaceOrdinals, case .face(_, let key) = input,
           let ordinal = mesh.flatMap({ $0.faceOrdinal(for: $0.preferredFaceReference(key)) }) { return "\(name) · Face \(ordinal)" }
        if case .edge(_, let key) = input, showsAngledEdge,
           let ordinal = mesh.flatMap({ $0.edgeOrdinal(for: $0.preferredEdgeReference(key)) }) { return "\(name) · Edge \(ordinal)" }
        if case .projectedEdge(_, let key, _) = input,
           let ordinal = mesh.flatMap({ $0.edgeOrdinal(for: $0.preferredEdgeReference(key)) }) { return "\(name) · Edge \(ordinal)" }
        if case .vertex(_, let key) = input, let mesh {
            return mesh.vertexOrdinal(for: key).map { "\(name) · Vertex \($0)" } ?? "\(name) · Vertex unavailable"
        }
        return hasProducer && mesh == nil ? "\(name) · Version unavailable" : name
    }

    static func links(in part: PartEvaluation) -> [CADID: Link] {
        let features = part.package.manifest.features
        let counts = features.reduce(into: [String: Int]()) { $0[$1.name, default: 0] += 1 }
        return Dictionary(uniqueKeysWithValues: features.enumerated().map { index, feature in
            (feature.id, Link(id: feature.id, title: counts[feature.name] == 1 ? feature.name : "\(feature.name) · Feature \(index + 1)",
                              state: part.states[feature.id]))
        })
    }
}

private struct ModelFocus {
    let feature: CADID
    let field: ModelInputError.Field
    let token = UUID()
}

private struct ProjectionPicker: View {
    @ObservedObject var viewportCamera: ViewportCamera
    let setProjection: (Camera.Projection) -> Void

    var body: some View {
        enumPicker("Projection", selection: Binding(get: { viewportCamera.value.projection }, set: { @MainActor in setProjection($0) }))
            .labelsHidden().accessibilityLabel("Projection")
    }
}

private struct GeometrySummaryView: View {
    let bodies: [EvaluatedBody]
    var fallback: SolidScene? = nil, title = "Geometry", showBreakdown = false
    let displayManifestBodies: [BodyRecord], unit: LengthUnit

    var body: some View {
        if !bodies.isEmpty || fallback != nil { Text(title).font(.headline) }
        if bodies.count > 1 {
            LabeledContent("Solids", value: bodies.count.formatted())
            LabeledContent("Total body volume", value: unit.formatVolume(bodies.reduce(0) { $0 + $1.scene.properties.volume }))
                .accessibilityIdentifier("solid-volume")
            if showBreakdown {
                DisclosureGroup("Result bodies") {
                    let names = BodyDisplayNames(displayManifestBodies)
                    ForEach(bodies) { LabeledContent(names.label(for: $0.id), value: unit.formatVolume($0.scene.properties.volume)) }
                }
            }
        } else if let p = (bodies.first?.scene ?? fallback)?.properties {
            let length = p.maximum - p.minimum
            LabeledContent("Solids", value: p.solidCount.formatted())
            LabeledContent("Volume", value: unit.formatVolume(p.volume)).accessibilityIdentifier("solid-volume")
            let dimensions = [("Width", length.x), ("Depth", length.y), ("Height", length.z)]
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    ForEach(dimensions, id: \.0) { name, value in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(name).font(.caption).foregroundStyle(.secondary)
                            Text(unit.formatEditableLength(value)).fontWeight(.medium).monospacedDigit()
                        }.fixedSize().frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(dimensions, id: \.0) { name, value in
                        LabeledContent(name, value: unit.formatEditableLength(value))
                    }
                }
            }.padding(9).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 7))
        }
    }
}

private struct PatternFeedbackView: View {
    let feedback: CutPatternDiagnostics, pattern: CutPattern, tint: Color

    var body: some View {
        if !feedback.positionsWithoutMaterial.isEmpty {
            let n = feedback.positionsWithoutMaterial.count
            row(n == 1 ? "1 position misses the stock" : "\(n) positions miss the stock", positions: feedback.positionsWithoutMaterial)
        }
        if !feedback.coincidentPositions.isEmpty {
            let n = feedback.coincidentPositions.count
            row(n == 1 ? "1 copy coincides with the seed" : "\(n) copies coincide with the seed", positions: feedback.coincidentPositions)
        }
    }

    private func row(_ summary: String, positions: [Int]) -> some View {
        func label(_ p: Int) -> String {
            if case .rectangular(let g) = pattern { return "Row \((p - 1) / g.columns + 1) · Column \((p - 1) % g.columns + 1)" }
            return "Position \(p)"
        }
        return DisclosureGroup {
            ScrollView {
                Text(positions.map(label).joined(separator: ", "))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            }.frame(maxHeight: 88)
        } label: { Label(summary, systemImage: "exclamationmark.circle").foregroundStyle(tint) }.font(.caption)
    }
}

enum ModificationGroup: String, CaseIterable {
    case shape = "Shape", finish = "Detail", arrange = "Move & Pattern", mechanical = "Mechanical Parts"

    var symbol: String {
        switch self {
        case .shape: "cube"
        case .finish: "square.dashed"
        case .arrange: "square.grid.2x2"
        case .mechanical: "gearshape"
        }
    }

    var commands: [ModelCommand.Kind] {
        switch self {
        case .shape: [.extrude, .cut, .revolve, .loft, .sweep, .boolean, .bodySplit, .sheetMetal]
        case .finish: [.hole, .thread, .fillet, .chamfer, .shell, .draft]
        case .arrange: [.transform, .bodyScale, .bodyMirror, .bodyPattern, .pathPattern, .pointPattern, .repeatFeature, .bodyInstance]
        case .mechanical: [.spurGear, .gearRack, .leadScrew, .matchingNut, .helicalCoil, .fastenerBlank, .fittedPart]
        }
    }
}

extension SceneDocument {
    /// The Navigator and command center share one ordering. Prefer an explicit
    /// selection over project capabilities. Never inspect file names or run a script.
    var workspaceSuggestions: [CommandSearch.Command] {
        guard canReviewDesign, !isExporting,
              inlineSolidDimensionDraft == nil, measurementMode == nil, playbackDrive == nil,
              !showsSketchCanvas, !showsStudio else { return [] }
        typealias Tool = CommandSearch.Command
        let model = part.package.manifest
        var choices: [Tool] = []
        if let pick = picks.last, pick.kind != .body {
            let pair = Set(picks.suffix(2).map(\.kind))
            switch pair {
            case [.edge, .face]: choices = [.measureEdgeFaceDistance, .measureAngle]
            case [.vertex, .face]: choices = [.measureVertexFaceDistance]
            case [.vertex, .edge]: choices = [.measureVertexEdgeDistance]
            case [.edge]:
                choices = [.modeling(.fillet), .modeling(.chamfer), .measureEdgeDistance]
            case [.face]:
                if picks.count > 1 { choices = [.measureFaceDistance, .measureAngle] }
                else if canSketchOnFace { choices = [.faceSketch, .modeling(.hole), .engrave] }
                else { choices = [.measureWallThickness, .measureFaceDistance] }
            default: choices = [.measure, .fitSelection]
            }
        } else if let feature = selectedRecord {
            if case .sketch = feature.parameters {
                choices = [.modeling(.extrude), .modeling(.revolve), .edit]
            } else {
                choices = [.edit, .dependencyInspector, .drawing(.shop)]
            }
        } else if selectedBody != nil {
            choices = [.printStudio, .drawing(.shop), .massProperties, .saveBodyToLibrary]
        } else if viewportSection != nil || blueprintSplit != nil {
            choices = [.drawing(.shop), .imageExport(.viewport)]
        } else {
            if model.scriptRecipe != nil { choices.append(.scriptStudio) }
            if let study = model.scanStudy, study.scan != nil {
                if !study.needsScale && model.scriptRecipe != nil { choices.append(.fieldFit) }
                choices.append(.scanStudio)
            }
            if model.assemblyDrawing != nil { choices.append(.drawing(.assembly)) }
            if model.motorDrive != nil { choices.append(.playDrive) }
            if !model.configurations.isEmpty { choices.append(.conceptStudio) }
            if model.compoundMotion != nil { choices.append(.compoundMotion) }
            if model.explodedView != nil { choices.append(.drawing(.exploded)) }
            if part.active.count > 1 { choices += [.clearance, .mechanism, .partsList] }
            else if !part.active.isEmpty { choices += [.drawing(.shop), .printStudio, .studio] }
            else if choices.isEmpty { choices = [.sketchPlane, .partLibrary] }
        }
        return Array(choices.lazy.filter { $0.prerequisite(in: self) == nil }.prefix(4))
    }
}

struct WorkspaceView: View {
    private enum RenameField: Hashable { case feature, body }

    @ObservedObject var document: SceneDocument
    let openSTEP: () -> Void
    let exportToFile: (SceneDocument.ExchangeSaveJob) -> Void
    let openShopDrawing: () -> Void
    var openAssemblyDrawing: () -> Void = {}
    let openExplodedDrawing: () -> Void
    let openPartsList: () -> Void
    let openModelingWorkflows: () -> Void
    let chooseImageExport: (SceneDocument.ImageExportSubject) -> Void
    let completeSaveOrExport: (SceneDocument.FileOutput, SceneDocument.SaveOrExportRequest) -> Void
    let openReusablePart: () -> Void
    let openPartLibrary: (SceneDocument.PartLibraryRequest) -> Void
    let dropLibraryPart: (UUID, SIMD3<Double>) -> Bool
    let chooseConfigurationSTLArchive: (UUID) -> Void
    let chooseConfigurationFabricationPackage: (SceneDocument.ConfigurationFabricationSelection) -> Void
    var openDesign: () -> Void = {}
    var showGallery: () -> Void = {}
    var startsTutorial = false
    @State private var dismissedStart = false

    private var showsStart: Bool {
        !dismissedStart && !startsTutorial && document.canOfferDesignStart && !dedicatedInspector &&
            tours.content(in: document) == nil
    }
    @State private var sectionTools = SectionInspectorState()

    private var dockSection: Bool {
        document.viewportSection != nil && !document.editing && !document.showsSketchCanvas
            && document.measurementMode == nil && !document.visibleGeometry.isEmpty
    }
    @State private var startedTutorial = false
    @ObservedObject private var tours = LearningTours.shared
    @State private var featureName = ""
    @State private var bodyRename = BodyRenameDraft()
    @FocusState private var renameFocus: RenameField?
    @State private var contentWidth: CGFloat = 1050
    @State private var shortWindow = false
    @State private var navigatorHidden = false
    @State private var compactInspector = true
    @State private var showMotionInspector = false
    @State private var studioShots = false

    // The transport owns the editing controls until its session ends.
    private var reviewingMotion: Bool {
        document.compoundState != nil || document.robotPlayback != nil ||
        document.linkageState != nil || document.factorySession != nil
    }
    @State private var focusNavigatorSearch = false
    @State private var showProperties = false
    @State private var navigatorQuery = ""
    @State private var navigatorScope = NavigatorScope.project
    @State private var navigatorFocusClear = UUID()
    @State private var subshape = SceneDocument.Pick.Kind.edge
    @State private var addSelection = false
    @State private var showsSubshapes = false
    @State private var showsFeatureReferences = false
    @State private var showsIntermediateBlockers = false
    @State private var inlineScrub: CADID?
    @State private var modelFocus: ModelFocus?
    @State private var pendingExport: SceneDocument.ExchangeSaveJob?
    @State private var pendingFileOutput: (SceneDocument.FileOutput, SceneDocument.SaveOrExportRequest)?
    @State private var bodyGroupMoveRequest: BodyGroupMovePanel.Request?
    @State private var pendingBodyGroupMove: BodyGroupMovePanel.Submission?
    @State private var componentNameRequest: ComponentNamePanel.Request?
    @Environment(\.colorSchemeContrast) private var contrast
    @CurrentWorkspaceStyle private var style
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var isInlineScrubbing: Bool { inlineScrub != nil && document.command?.id == inlineScrub && document.selectedFeature == inlineScrub }

    var body: some View {
        VStack(spacing: 0) {
            if document.playbackDrive == nil && !showsStart {
                actions
                Divider()
            }
            GettingStartedTutorial(document: document)
            if let context = document.assemblyEditingContext {
                AssemblyContextBar(document: document, context: context)
                Divider()
            }
            FactoryPanel(document: document)
            if document.part.package.manifest.factory == nil || document.robotPlayback != nil { RobotPanel(document: document) }
            if document.loadingLoads {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Calculating mass and inertia for \(document.part.assembledBodies.count) bodies…")
                    Spacer()
                    Button("Cancel") { document.closeCompound() }
                }.padding(12)
                Divider()
            } else if let loads = document.dynamicsSession, let rig = document.part.package.manifest.compoundMotion {
                DynamicsPanel(document: document, session: loads, rig: rig)
            } else if let session = document.experienceSession, let rig = document.part.package.manifest.compoundMotion {
                ExperiencePanel(document: document, session: session, rig: rig)
            } else {
                CompoundMotionPanel(document: document)
            }
            LinkagePanel(document: document)
            if let insertion = document.featureInsertion {
                insertionBar(anchor: insertion.anchor, continuingBody: insertion.continuingBody)
                Divider()
            }
            GeometryReader { geometry in
                workspaceColumns(width: geometry.size.width)
            }
        }
        .onAppear {
            if startsTutorial, !startedTutorial {
                startedTutorial = true
                if tours.content(in: document) == nil { tours.start(.firstPart, in: document) }
            }
        }
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { contentWidth = $0 }
        .onGeometryChange(for: Bool.self, of: { $0.size.height < 605 }) { shortWindow = $0 }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button("Toggle Navigator", systemImage: "sidebar.left") {
                    if showsStart { dismissedStart = true; navigatorHidden = false }
                    else { navigatorHidden.toggle() }
                }
                    .keyboardShortcut("s", modifiers: [.control, .command])
                    .help("Toggle Navigator (⌃⌘S)")
                    .disabled(document.playbackDrive != nil || document.focusMode)
            }
            ToolbarItem(placement: .principal) { if !showsStart { workspaceModes } }
            ToolbarItemGroup(placement: .primaryAction) {
                Button("Find Command", systemImage: "magnifyingglass", action: document.showCommandSearch)
                    .help("Find Command (⌘K)").disabled(!document.canFindCommand)
                Button("Save or Export", systemImage: "square.and.arrow.up", action: document.showSaveOrExport)
                    .disabled(!document.canShowSaveOrExport)
            }
        }
        .background(style.window)
        .tint(style.controlTint)
        .onChange(of: reviewingMotion) { _, _ in showMotionInspector = false }
        .onChange(of: document.canFocusViewport) { _, allowed in if !allowed { document.focusMode = false } }
        .onChange(of: document.navigatorSearchRequest) { _, _ in
            document.focusMode = false
            navigatorHidden = false
            compactInspector = false
            focusNavigatorSearch = true
        }
        .onChange(of: document.showsSavedCameraViews) { _, open in if open { document.focusMode = false } }
        .onChange(of: document.showsStudio) { _, _ in document.focusMode = false }
        .onChange(of: document.viewportSection == nil) { _, closed in if !closed { document.focusMode = false } }
        .onChange(of: document.selectedRecord?.name, initial: true) { _, name in featureName = name ?? "" }
        .onChange(of: bodyRenameTarget, initial: true) { _, target in bodyRename.update(target) }
        .onChange(of: document.selectedFeature) { _, _ in
            featureName = document.selectedRecord?.name ?? ""; showsIntermediateBlockers = false
        }
        .onChange(of: document.componentViewReset) { _, _ in navigatorScope = .project }
        .onChange(of: document.componentRows.count > 1) { _, available in
            if !available { navigatorScope = .project }
        }
        .onChange(of: document.command?.id) { _, id in
            if inlineScrub != id { inlineScrub = nil }
            if modelFocus?.feature != id { modelFocus = nil }
        }
        .onChange(of: document.error) { _, error in if let error { AccessibilityNotification.Announcement("Error. " + error).post() } }
        .onChange(of: document.componentCreationRequest) { _, _ in openAddComponent() }
        .onChange(of: document.namedPartCreationRequest) { _, _ in openStartNamedPart() }
        .onChange(of: document.componentPlacementRequest) { _, _ in openMoveComponent() }
        .onChange(of: document.canApplyPreview) { _, preview in
            if preview {
                let action = document.featureInsertion == nil ? "Apply or cancel." : "Review the insertion or cancel."
                AccessibilityNotification.Announcement("Preview ready. " + action).post()
            }
        }
        .modifier(ModelingSheets(document: document))
        .sheet(item: $document.spatialEditor) { item in
            if case .loft(let loft) = item.value { SpatialLoftEditor(document: document, edit: item, loft: loft) }
            else if case .rolled(let sheet) = item.value { RolledSheetPanel(document:document,edit:item,sheet:sheet) }
            else if case .gusset(let plate) = item.value { FrameGussetPanel(document:document,edit:item,plate:plate) }
            else if case .member(let member) = item.value { FrameDesigner(document: document, edit: item, member: member) }
            else { SpatialEditor(document: document, edit: item) }
        }
        .sheet(item: $document.wrapEditor) { WrapEditor(document: document, item: $0) }
        .sheet(item: $document.engravingEditor) { item in EngravingSheet(document: document, item: item) }
        .sheet(isPresented: $document.commandSearch, onDismiss: openRequestedPartCommand) { CommandSearch(document: document) }
        .sheet(item: $bodyGroupMoveRequest, onDismiss: previewBodyGroupMove) { request in
            BodyGroupMovePanel(request: request) { submission in
                pendingBodyGroupMove = submission
                bodyGroupMoveRequest = nil
            }
        }
        .sheet(item: $componentNameRequest) { request in
            ComponentNamePanel(request: request) { name in
                componentNameRequest = nil
                guard let name else { return }
                switch request.operation {
                case .create: document.createComponent(named: name)
                case .rename(let id): document.renameComponent(id, to: name)
                case .startNamedPart(let evaluation):
                    guard document.part.evaluationID == evaluation else {
                        document.report(SketchError.invalid("The part changed. Start the named part again.")); return
                    }
                    document.beginNamedPart(named: name)
                }
            }
        }
        .sheet(item: $document.saveOrExportRequest, onDismiss: openFileOutput) { request in
            SaveOrExportPanel(request: request) { choice in
                guard document.saveOrExportRequest?.id == request.id else { return }
                if let choice, document.matchesSaveOrExport(choice, from: request) {
                    pendingFileOutput = (choice, request)
                } else if choice != nil {
                    document.report(SketchError.invalid("The document or selection changed. Open Save or Export again."))
                }
                document.saveOrExportRequest = nil
            }
        }
        .sheet(item: $document.exportRequest, onDismiss: openExportSavePanel) { request in
            ExportOptionsView(request: request, inspect: { try await document.inspectExportShells(request, bodyIDs: $0) },
                              verifySTEP: { try await document.prepareSTEPExport(request, bodyIDs: $0, asZIP: $1, preserveAssembly: $2) }) { job in
                pendingExport = job; document.exportRequest = nil
            } cancel: { document.exportRequest = nil }
        }
    }

    private func insertionBar(anchor: CADID, continuingBody: Bool) -> some View {
        let name = document.part.package.manifest.features.first { $0.id == anchor }?.name ?? "Selected Feature"
        let discardsSource = document.command?.kind == .bodySplit && document.command?.splitResult == .keepPositive
        return HStack(spacing: 12) {
            Label("Inserting Before \(name)", systemImage: "arrow.turn.down.right")
                .font(.callout.weight(.semibold)).lineLimit(1)
                .help("Inserting Before \(name)").accessibilityIdentifier("feature-insertion-anchor")
            Spacer(minLength: 0)
            Toggle("Continue Body History", isOn: Binding(get: { continuingBody && !discardsSource }, set: { @MainActor in document.setInsertionContinuesBody($0) }))
                .toggleStyle(.checkbox).fixedSize().disabled(!document.canStartFeature || discardsSource)
                .help(discardsSource ? "Keep Positive produces a different body, so the original body’s dependencies stay on the original history."
                      : "Pass the new body version to its next modifying feature when possible.")
            if document.canStartFeature {
                Button("Cancel Insertion", action: document.cancelEditing).keyboardShortcut(.cancelAction).fixedSize()
            }
        }
        .controlSize(.small).padding(.horizontal, 12).padding(.vertical, 6).background(style.linear.opacity(0.10))
    }

    private func openExportSavePanel() {
        guard let job = pendingExport else { return }
        pendingExport = nil; exportToFile(job)
    }

    private func openFileOutput() {
        guard let (choice, request) = pendingFileOutput else { return }
        pendingFileOutput = nil
        Task { @MainActor in
            await Task.yield()
            completeSaveOrExport(choice, request)
        }
    }

    private func openRequestedPartCommand() {
        if document.finishCommandCenter() { return }
        if let action = document.studyAfterCommandSearch {
            document.studyAfterCommandSearch = nil
            NSApp.sendAction(action, to: NSApp.delegate, from: nil)
        }
        else if document.engraveAfterSearch {
            document.engraveAfterSearch = false
            if document.faceToolReady(.engrave) { document.requestFaceTool(.engrave) }
        }
        else if document.takeSaveOrExportRequest() { document.showSaveOrExport() }
        else if document.takeBodyGroupMoveRequest() { openBodyGroupMove() }
        else if document.takeComponentCreationRequest() { openAddComponent() }
        else if document.takeNamedPartCreationRequest() { openStartNamedPart() }
        else if document.takeComponentPlacementRequest() { openMoveComponent() }
        else if let request = document.takePartLibraryRequest() { openPartLibrary(request) }
        else if let drawing = document.takeDrawingRequest() {
            switch drawing {
            case .shop: openShopDrawing()
            case .assembly: openAssemblyDrawing()
            case .exploded: openExplodedDrawing()
            }
        }
        else if document.takePartsListRequest() { openPartsList() }
        else if document.takeModelingWorkflowsRequest() { openModelingWorkflows() }
        else if let request = document.takeDependencyInspectorRequest() {
            document.requestDependencyInspector(request.root, direction: request.direction)
        }
        else if document.takeSavedCameraViewsRequest() { document.showSavedCameraViews() }
        else if let subject = document.takeImageExportRequest() { chooseImageExport(subject) }
        else if document.takeNativeInsertionPickerRequest() { openReusablePart() }
    }

    private func openBodyGroupMove() {
        guard document.canBeginBodyGroupMove else { return }
        bodyGroupMoveRequest = BodyGroupMovePanel.Request(document: document)
    }

    private func previewBodyGroupMove() {
        guard let submission = pendingBodyGroupMove else { return }
        pendingBodyGroupMove = nil
        document.previewBodyGroupMove(submission.targets, transform: submission.transform, revision: submission.revision)
    }

    private func openAddComponent() {
        guard document.canManageComponents else { return }
        componentNameRequest = .init(operation: .create, name: "")
    }

    private func openStartNamedPart() {
        guard document.canStartNamedPart else { return }
        componentNameRequest = .init(operation: .startNamedPart(document.part.evaluationID), name: "")
    }

    private func openRenameComponent(_ id: CADID?, _ name: String) {
        guard document.canManageComponents else { return }
        componentNameRequest = .init(operation: .rename(id), name: name)
    }

    private func openMoveComponent() {
        document.beginComponentPlacement(document.activeComponentID)
    }

    private var dedicatedInspector: Bool {
        document.faceStart != nil || document.sketch != nil || document.isChoosingSketchPlane || document.pathPlane != nil
            || document.midplane != nil || document.angledPlane != nil || document.vertexPlane != nil
            || (document.command != nil && !isInlineScrubbing) || document.faceRepair != nil
            || document.modelingPlan?.isActive == true || document.confirmation != nil || document.isEditingParameters || document.featureMove != nil
            || document.independentInstance != nil || document.nativeInsertion != nil || document.productConfigurationEditorID != nil
            || document.isPreparingBodyGroupMove || document.componentPlacementDraft != nil
            || document.manufacturingChecksEditorID != nil
            || document.motorEditorID != nil || document.explodedEditorID != nil || document.assemblyMotionEditorID != nil || document.suspensionOpen || !document.importIssues.isEmpty
    }

    private var needsInspector: Bool {
        dedicatedInspector || document.effectiveStudioSettings != nil || dockSection ||
        document.measurementMode != nil || document.selectedFeature != nil || document.selectedBody != nil ||
        document.error != nil || document.part.bodies.isEmpty || showProperties ||
        document.workflowRecording != nil || !document.workflowDraft.isEmpty ||
        document.exportedName != nil || document.recoveryStatus != nil
    }

    private func workspaceColumns(width: CGFloat) -> some View {
        let playing = document.playbackDrive != nil
        let focused = playing || (document.focusMode && document.canFocusViewport)
        let wide = document.isEditingParameters || document.productConfigurationEditorID != nil
            || document.manufacturingChecksEditorID != nil
        let start = showsStart
        let hideStudio = reviewingMotion && document.effectiveStudioSettings != nil &&
            !showMotionInspector && document.error == nil && !dedicatedInspector
        let right = !start && !focused && !hideStudio && needsInspector
        let navigator = !start && !focused && !navigatorHidden && !document.showsSketchCanvas &&
            document.effectiveStudioSettings == nil && document.motorEditorID == nil &&
            (!right || width >= (wide ? 1070 : 950) || !dedicatedInspector)
        let compact = navigator && width < 950
        let editor = HSplitView {
            modelCanvas(start: start)
            if right {
                ledger.frame(minWidth: 300, idealWidth: wide ? 420 : 320, maxWidth: wide ? 460 : 360)
            }
        }.frame(minWidth: right ? 666 : 365, maxWidth: .infinity)
        return Group {
            // A hidden navigator can leave its minimum width on the outer
            // split. Bypass that split for a compact standalone editor.
            // Keep the same split throughout a sketch session to preserve
            // its canvas, framing and manually positioned labels in Solid.
            if !navigator && document.sketch == nil {
                editor
            } else {
                HSplitView {
                    if navigator {
                        if compact {
                            compactSidebar(hasInspector: right)
                        } else {
                            navigation.frame(minWidth: 228, idealWidth: 242, maxWidth: 260)
                        }
                    }
                    if compact {
                        modelCanvas(start: start)
                    } else {
                        editor
                    }
                }
            }
        }
    }

    private func modelCanvas(start: Bool) -> some View {
        viewport.frame(minWidth: 365, maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGSize.self, of: { $0.size }, action: document.resizeModelCanvas)
            .overlay {
                if start {
                    NewDesignView(document: document, openDesign: openDesign, showGallery: showGallery,
                                  startNamedPart: openStartNamedPart, dismiss: { dismissedStart = true })
                }
            }
            .overlay(alignment: .bottom) {
                if let motion = document.playbackDrive { DriveTransport(document: document, motion: motion).overlay { spotlight("Motion") } }
            }
    }

    // Keep the list mounted across selection changes to preserve its search, page and disclosure state.
    private func compactSidebar(hasInspector: Bool) -> some View {
        let details = hasInspector && compactInspector
        return VStack(spacing: 0) {
            if hasInspector {
                Picker("Sidebar", selection: $compactInspector) {
                    Label("Navigator", systemImage: "sidebar.left").tag(false)
                    Label("Inspector", systemImage: "slider.horizontal.3").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().padding(10)
                .accessibilityIdentifier("compact-sidebar")
                Divider()
                if details { suggestedTools(singleRow: true) }
            }
            ZStack {
                navigation.opacity(details ? 0 : 1).disabled(details).accessibilityHidden(details)
                if details { ledger }
            }
        }
        .frame(minWidth: hasInspector ? 300 : 228, idealWidth: hasInspector ? 320 : 242,
               maxWidth: hasInspector ? 340 : 260)
        .background(style.ledger)
        .onChange(of: hasInspector) { _, open in if open { compactInspector = true } }
        .onChange(of: document.selectedBody) { _, id in if id != nil { compactInspector = true } }
        .onChange(of: document.selectedFeature) { _, id in if id != nil { compactInspector = true } }
        .onChange(of: document.measurementMode) { _, mode in if mode != nil { compactInspector = true } }
        .onChange(of: dockSection) { _, open in if open { compactInspector = true } }
        .onChange(of: document.error) { _, error in if error != nil { compactInspector = true } }
        .onChange(of: compactInspector) { _, open in if open { navigatorFocusClear = UUID() } }
    }

    private var commandEntry: some View {
        HStack(spacing: 0) {
            Button(action: document.showCommandSearch) {
                HStack(spacing: 5) {
                    Label("Find Command", systemImage: "magnifyingglass")
                    Spacer(minLength: 0)
                    Text("⌘K").foregroundStyle(style.secondary)
                }.padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Search all commands (⌘K)")
            Divider().frame(height: 16)
            Menu("Tools") {
                ForEach(CommandArea.allCases) { area in
                    Button(area.title, systemImage: area.symbol) {
                        document.showCommandCenter(area: area)
                    }
                }
            }
            .menuStyle(.borderlessButton).fixedSize().padding(.horizontal, 7)
            .accessibilityLabel("Browse commands by task")
            .help("Browse Design, Assemble, Analyze, Manufacture and Present")
        }
        .font(.callout).foregroundStyle(style.linear).lineLimit(1)
        .background(style.linear.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
        .disabled(!document.canFindCommand)
        .padding(.horizontal, 12).padding(.top, 10)
    }

    private func runSuggested(_ command: CommandSearch.Command) {
        guard document.canFindCommand, document.workspaceSuggestions.contains(command) else { return }
        command.run(in: document)
        openRequestedPartCommand()
    }

    @ViewBuilder private func suggestedTools(singleRow: Bool) -> some View {
        let tools = document.workspaceSuggestions
        if let first = tools.first {
            let displayed = singleRow ? 1 : 2
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Suggested").font(.callout.weight(.medium)).foregroundStyle(style.secondary)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 4)
                    if tools.count > displayed {
                        Menu("More") {
                            ForEach(tools.dropFirst(displayed), id: \.self) { tool in
                                Button(tool.title, systemImage: tool.symbol) { runSuggested(tool) }
                            }
                        }
                        .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
                        .accessibilityLabel("More suggested commands")
                    }
                }
                ForEach(tools.prefix(displayed), id: \.self) { tool in
                    Button { runSuggested(tool) } label: {
                        HStack(spacing: 7) {
                            Image(systemName: tool.symbol).foregroundStyle(style.linear).frame(width: 17)
                            Text(tool.title).lineLimit(1)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(style.secondary)
                        }
                        .frame(height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tool.title)
                    .accessibilityIdentifier(tool == first ? "suggested-primary" : "suggested-secondary")
                    .help(tool.hint(in: document) ?? tool.title)
                }
            }
            .disabled(!document.canFindCommand)
            .padding(.horizontal, 14).padding(.vertical, 7)
            Divider()
        }
    }

    private var navigation: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Navigator").font(.headline)
                    .overlay { spotlight("Navigator", alternative: "History") }
                Spacer()
                Button("Parameters", systemImage: "function", action: document.beginParameterEditing)
                    .disabled(!document.canEditParameters).help("Parameters")
                Button("Properties", systemImage: showProperties ? "info.circle.fill" : "info.circle") {
                    showProperties.toggle()
                    if showProperties { compactInspector = true }
                }.disabled(dedicatedInspector).help("Document properties and units")
            }
            .labelStyle(.iconOnly).buttonStyle(.plain).padding(.horizontal, 14).padding(.top, 14)
            commandEntry
            NavigatorSidebarView(document: document, style: style, query: $navigatorQuery, scope: $navigatorScope,
                                 clearFocusToken: navigatorFocusClear, focusRequested: $focusNavigatorSearch,
                                 showInspector: { compactInspector = true },
                                 addComponent: openAddComponent, renameComponent: openRenameComponent)
                .disabled(document.inlineSolidDimensionDraft != nil || dedicatedInspector)
            Divider()
            suggestedTools(singleRow: shortWindow)
            HStack {
                Text(document.part.active.count == 1 ? "1 solid" : "\(document.part.active.count) solids")
                Spacer()
                Text(document.unit.rawValue)
            }.font(.callout).foregroundStyle(.secondary).padding(12)
        }.background(style.ledger)
    }

    private var ledger: some View {
        VStack(spacing: 0) {
            if document.effectiveStudioSettings != nil {
                ScrollView {
                    StudioPanel(document: document)
                    if let error = document.error { ErrorBanner(message: error).padding() }
                }
            } else if dedicatedInspector {
                inspector.frame(maxHeight: .infinity, alignment: .topLeading)
            } else {
                Group {
                    if dockSection, let plane = document.viewportSection {
                        ScrollView {
                            VStack(spacing: 12) {
                                HStack {
                                    Label("Section", systemImage: "square.split.diagonal").font(.headline)
                                        .foregroundStyle(style.linear).accessibilityAddTraits(.isHeader)
                                    Spacer()
                                    Button("Done") { document.viewportSection = nil }
                                }
                                SectionInspector(document: document, viewportCamera: document.viewportCamera,
                                                 tools: sectionTools, plane: plane, docked: true)
                                Button("Shop Drawing…", systemImage: "doc.richtext", action: openShopDrawing)
                                    .disabled(!document.canShowShopDrawing)
                                if let error = document.error { ErrorBanner(message: error) }
                            }.padding(12)
                        }.frame(minHeight: 190)
                    } else {
                        inspector.frame(minHeight: 190, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
            }
            if document.workflowRecording != nil || !document.workflowDraft.isEmpty {
                let recording = document.workflowRecording
                Button {
                    openModelingWorkflows()
                } label: {
                    Label(recording.map { "Recording workflow · \($0.steps.count)" } ?? "Workflow draft",
                          systemImage: recording == nil ? "list.bullet.rectangle" : "record.circle")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.buttonStyle(.borderless).font(.caption)
                    .foregroundStyle(recording == nil ? style.linear : .red)
                    .padding(.horizontal, 12).padding(.vertical, 8)
            }
            if document.faceStart == nil && document.effectiveStudioSettings == nil && (!document.part.active.isEmpty || document.part.package.manifest.designRequirements != nil) {
                LiveDesignChecks(document: document)
            }
            if activeTool == nil, document.effectiveStudioSettings == nil, let status = currentLedgerStatus, document.editingGear == nil {
                Label(status.title, systemImage: status.icon).font(.system(.caption, design: .monospaced))
                    .foregroundStyle(contrast == .increased ? Color.primary : status.color)
                    .padding(.horizontal, 10).padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                    .background(style.window, in: RoundedRectangle(cornerRadius: 6)).padding(10)
            }
        }
        .disabled(document.inlineSolidDimensionDraft != nil)
        .background(contrast == .increased && style.theme != .highContrast ? AnyShapeStyle(.background) : AnyShapeStyle(style.ledger))
    }

    private var currentLedgerStatus: (title: String, icon: String, color: Color)? {
        if document.showsManufacturingCorrection {
            return ("Correction Preview · Uncommitted", "eye", style.count)
        }
        if document.productConfigurationEditorID != nil {
            if document.isPreviewing { return ("Comparing Configurations", "arrow.clockwise", style.count) }
            if document.showsUncommittedGeometry { return ("Configuration Preview · Uncommitted", "eye", style.count) }
        }
        if document.confirmation != nil {
            return (document.showsUncommittedGeometry ? "Proposed · Uncommitted" : "Current geometry",
                    "eye", document.showsUncommittedGeometry ? style.count : style.secondary)
        }
        if document.isEditingParameters {
            if document.isPreviewing { return ("Preview · Updating", "arrow.clockwise", style.count) }
            guard document.preview != nil else { return nil }
            if !document.showsUncommittedGeometry { return ("Current geometry", "eye", style.secondary) }
            return document.canApplyPreview ? ("Preview · Uncommitted", "eye", style.count)
                : ("Previous preview", "exclamationmark.circle", style.invalid)
        }
        if let sketch = document.sketch {
            let preview = document.sketchGeometryPreview, displayed = preview?.session ?? sketch
            let status = displayed.status, checkingPreview = document.hasSketchPreviewCommand && document.isPreviewing
            let title = document.isSolvingSketchDraft ? "Solving sketch…"
                : checkingPreview ? "Checking preview…"
                : displayed.draft.entities.isEmpty ? "Empty sketch"
                : displayed.degreesOfFreedom.map { $0 == 0 ? "Fully constrained · 0 DOF" : "\($0) DOF remaining" }
                ?? (status?.rawValue ?? "Degrees of freedom unavailable")
            let solved = status == .fullyConstrained && !document.isSolvingSketchDraft && !checkingPreview
            let previousPreview = (document.sketchMove?.previewIsCurrent == false || document.sketchPattern?.previewIsCurrent == false
                                   || document.sketchMirror?.previewIsCurrent == false || document.sketchOutline?.previewIsCurrent == false)
                && !checkingPreview && preview != nil
            let displayedTitle = previousPreview ? "Previous preview · \(title)" : preview != nil ? "Preview · \(title)" : title
            return (displayedTitle, solved && !previousPreview ? "checkmark.circle" : "scope",
                    solved && !previousPreview ? style.valid : style.count)
        }
        if document.isPreviewing { return ("Preview · Updating", "arrow.clockwise", style.count) }
        if document.preview != nil {
            if document.repeatArrangementDrag != nil { return ("Previous preview · Dragging pattern", "scope", style.count) }
            if !document.canApplyPreview {
                let message = document.inputIssue?.fields.isEmpty == false ? "Fix marked inputs" : "Edit inputs to retry"
                return ("Previous preview · \(message)", "exclamationmark.circle", style.invalid)
            }
            return ("Preview · Uncommitted", "eye", style.count)
        }
        if document.measurementMode == nil, document.canStartFeature {
            let bodies = document.inspectedBodies
            if bodies.count == 1, let body = bodies.first { return (document.unit.formatVolume(body.scene.properties.volume), "cube", style.linear) }
            if !bodies.isEmpty {
                let total = bodies.reduce(0.0) { $0 + $1.scene.properties.volume }
                return ("\(bodies.count) solids · \(document.unit.formatVolume(total))", "cube", style.linear)
            }
        }
        return nil
    }

    private var viewport: some View {
        let trail = document.editing ? [] : document.featureTrail
        return ZStack {
            SolidViewportWorkspace(document: document, viewportCamera: document.viewportCamera,
                                   split: $document.blueprintSplit, section: $document.viewportSection, style: style, trail: trail,
                                   dropLibraryPart: dropLibraryPart, sectionTools: sectionTools,
                                   dockSection: dockSection, focusMode: document.focusMode && document.canFocusViewport)
                .modifier(StudioPreviewFrame(enabled: document.effectiveStudioSettings?.framesForHD == true))
                .accessibilityHidden(document.showsSketchCanvas).allowsHitTesting(!document.showsSketchCanvas)
            if let sketch = document.sketch {
                SketchCanvas(document: document, tools: document.sketchTools, session: sketch, active: document.showsSketchCanvas)
                    .id(sketch.id).opacity(document.showsSketchCanvas ? 1 : 0)
                    .allowsHitTesting(document.showsSketchCanvas).accessibilityHidden(!document.showsSketchCanvas)
            }
        }
        .overlay(alignment: .bottomTrailing) { operationProgress.padding(.bottom, trail.isEmpty ? 0 : 45) }
    }

    private var operationProgress: some View {
        let cancelPreparation: (() -> Void)? = document.fileFinalizing ? nil : { document.cancelCommand() }
        return VStack(alignment: .trailing, spacing: 6) {
            if document.canApplyPreview, let proposed = document.preview?.result,
               document.part.active.count > 1 || proposed.active.count > 1 {
                LiveInterferenceBadge(base: document.part, proposed: proposed, geometry: document.geometry)
                    .id(proposed.evaluationID)
            }
            if document.saving { progressRow("Saving document…") }
            if let fraction = document.movieProgress {
                progressRow("Rendering movie · \(fraction.formatted(.percent.precision(.fractionLength(0))))", cancelLabel: "Cancel Export") {
                    document.cancelExport()
                }
            }
            if case .writing = document.exportProgress {
                progressRow(document.exportActivity ?? "Exporting geometry…", cancelLabel: "Cancel Export") { document.cancelExport() }
            } else if case .canceling = document.exportProgress { progressRow("Canceling export…") }
            if document.importingSTEP { progressRow("Importing STEP…", cancelLabel: "Cancel Import", cancel: cancelPreparation) }
            else if document.isWorking && !document.isPreviewing { progressRow("Preparing geometry…", cancelLabel: "Cancel", cancel: cancelPreparation) }
        }
        .padding(14)
        .background {
            if let observe = document.observeExchangeRedraw {
                ExchangeProgressRedrawProbe(status: .init(importing: document.importingSTEP, export: document.exportProgress), observe: observe)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
        }
    }

    private func progressRow(_ title: String, cancelLabel: String = "Cancel", cancel: (() -> Void)? = nil) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small); Text(title).lineLimit(2)
            if let cancel { Button(cancelLabel, action: cancel).fixedSize() }
        }.padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private func spotlight(_ target: String, alternative: String? = nil) -> some View {
        let active = tours.target(in: document)
        return RoundedRectangle(cornerRadius: 7)
            .strokeBorder(Color.accentColor, lineWidth: 2)
            .padding(-3)
            .opacity(active != nil && (active == target || active == alternative) ? 1 : 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }

    private var workspaceModes: some View {
        let studio = document.effectiveStudioSettings != nil
        let inspect = !studio && (document.blueprintSplit != nil || document.viewportSection != nil)
        return HStack(spacing: 4) {
            Button {
                if studio { document.toggleStudio() }
                if document.isShowingExplodedView { document.showExplodedView(false) }
                document.showBlueprint(false)
                document.showSection(false)
            } label: { modeLabel("Model", "cube", !studio && !inspect) }
            Menu {
                inspectionToggles
                Button("Measure", action: document.measure).disabled(document.editing)
            } label: { modeLabel("Inspect", "scope", inspect) }
                .disabled(!document.canInspectViewport)
            Button(action: document.toggleStudio) { modeLabel("Studio", "square.3.layers.3d", studio) }
                .disabled(!studio && !document.canSwitchStudio)
            Menu {
                Button("Shop Drawing…", action: openShopDrawing).disabled(!document.canShowShopDrawing)
                Button("Assembly Drawing…", action: openAssemblyDrawing).disabled(!document.canShowAssemblyDrawing)
                Button("Exploded Assembly Drawing…", action: openExplodedDrawing).disabled(!document.canShowExplodedDrawing)
                Button("Parts List…", action: openPartsList).disabled(!document.canShowPartsList)
            } label: { modeLabel("Drawing", "doc.richtext", false) }
        }
        .buttonStyle(.plain).menuStyle(.borderlessButton).menuIndicator(.hidden)
        .labelStyle(.titleAndIcon).fixedSize().disabled(document.playbackDrive != nil)
    }

    private func modeLabel(_ title: String, _ symbol: String, _ active: Bool) -> some View {
        Label(title, systemImage: symbol).padding(.horizontal, 10).padding(.vertical, 6)
            .background(active ? Color.accentColor.opacity(0.34) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay { spotlight(title) }
            .contentShape(Rectangle()).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var hasMotionShortcut: Bool {
        let model = document.part.package.manifest
        return model.motorDrive != nil || model.explodedView != nil || document.hasMovableJoint
    }

    private var compactTools: Bool {
        contentWidth < 1030 || (contentWidth < 1200 && hasMotionShortcut)
    }

    private var toolDivider: some View {
        Divider().frame(height: 18).padding(.horizontal, compactTools ? 0 : 3)
    }

    private var modifyMenu: some View {
        Menu("Modify", systemImage: "square.on.square") {
            Button("Find Command…", systemImage: "magnifyingglass", action: document.showCommandSearch)
                .disabled(!document.canFindCommand)
            Button("Parameters…", systemImage: "function", action: document.beginParameterEditing)
                .disabled(!document.canEditParameters)
            Divider()
            ForEach(ModificationGroup.allCases, id: \.self) { group in
                Menu(group.rawValue, systemImage: group.symbol) {
                    ForEach(group.commands, id: \.self) { kind in
                        Button(kind.rawValue) { document.requestModelTool(kind) }.disabled(!document.canRequestModelTool(kind))
                    }
                }
            }
            Divider()
            Menu("Components", systemImage: "square.stack.3d.up") {
                Button("Start Named Part…", action: openStartNamedPart).disabled(!document.canStartNamedPart)
                Button("Add Component…", action: openAddComponent).disabled(!document.canManageComponents)
                Button("Move Component…", action: openMoveComponent)
                    .disabled(!document.canBeginComponentPlacement(document.activeComponentID))
                Button("Product Configurations…", action: document.beginProductConfigurations).disabled(!document.canEditProductConfigurations)
                Button("Move Bodies…", action: openBodyGroupMove).disabled(!document.canBeginBodyGroupMove)
                Button("Make Independent…", action: document.beginMakeInstanceIndependent)
                    .disabled(!document.canMakeInstanceIndependent)
            }
            Menu("Assembly & Motion", systemImage: "gearshape.2") {
                Button("Motor Drive…", action: document.beginMotor).disabled(!document.canBeginMotor)
                Button("Assembly Constraints…") { document.mechanismOpen = true }
                    .disabled(!document.canStartFeature || document.part.active.isEmpty)
                Button("Assembly Motion…", action: document.beginAssemblyMotion).disabled(!document.canEditAssemblyMotion)
            }
            Menu("Analysis", systemImage: "chart.xyaxis.line") {
                Button("Structural Study…", action: document.openStructuralStudy)
                    .disabled(!document.canStartFeature || document.part.active.isEmpty)
                Button("Optimize Under Load…", action: document.openLoadOptimization)
                    .disabled(!document.canOptimizeLoads)
                Button("Suspension Study…", action: document.openSuspension).disabled(!document.canStartFeature)
            }
            Menu("Manufacturing", systemImage: "printer") {
                Button("Print Studio…", systemImage: "printer.fill") { document.printStudioOpen = true }.disabled(!document.canChooseExport)
                Button("Manufacturing Checks…", action: document.beginManufacturingChecks).disabled(!document.canBeginManufacturingChecks)
            }
        }.fixedSize().help("Shape solids, arrange components, run studies or prepare for manufacturing")
    }

    private var measureButton: some View {
        Button {
            if document.measurementMode == nil { document.measure() } else { document.finishMeasurement() }
        } label: { Label("Measure", systemImage: "ruler").foregroundStyle(document.measurementMode == nil ? Color.primary : style.linear) }
        .modifier(CompactToolLabel(compact: compactTools))
        .disabled(document.editing).help("Measure").accessibilityLabel("Measure")
        .accessibilityAddTraits(document.measurementMode == nil ? [] : .isSelected)
    }

    private var inspectionToggles: some View {
        Group {
            Toggle("Blueprint", systemImage: document.blueprintSplit == nil ? "rectangle.split.2x1" : "checkmark.circle.fill",
                   isOn: Binding(get: { document.blueprintSplit != nil }, set: { document.showBlueprint($0) }))
            Toggle("Section", systemImage: document.viewportSection == nil ? "square.split.diagonal" : "checkmark.circle.fill",
                   isOn: Binding(get: { document.viewportSection != nil }, set: { document.showSection($0) }))
                .disabled(document.viewportSection == nil && document.visibleGeometry.isEmpty)
        }
    }

    @ViewBuilder private var inspectionTools: some View {
        Button("Model", systemImage: "chevron.left") {
            document.showBlueprint(false)
            document.showSection(false)
        }.help("Close Blueprint and Section")
        toolDivider
        inspectionToggles.toggleStyle(.button)
        measureButton
        if contentWidth >= 1000 { modifyMenu.overlay { spotlight("Modify") } }
        Spacer(minLength: 0)
        if compactTools {
            viewsMenu
            Button("Fit", action: document.fit)
        } else {
            solidViewControls
        }
        if contentWidth >= 1190 {
            toolDivider
            Button("Export Viewport PNG…", systemImage: "square.and.arrow.up") { chooseImageExport(.viewport) }
                .fixedSize().disabled(!document.canExportImage(.viewport))
                .buttonStyle(WorkspaceActionStyle(style: style))
        }
    }

    @ViewBuilder private var studioTools: some View {
        Button("Model", systemImage: "chevron.left", action: document.toggleStudio)
            .help("Return to the modeling workspace")
        toolDivider
        if !document.editing { MotionControls(document: document).overlay { spotlight("Motion") } }
        if contentWidth >= 1100 {
            Button("Saved Views", systemImage: "bookmark", action: document.showSavedCameraViews)
                .disabled(!document.canManageSavedCameraViews)
                .overlay { spotlight("Saved Views") }
                .popover(isPresented: $document.showsSavedCameraViews) { SavedCameraViews(document: document) }
        }
        Button(contentWidth < 1100 ? "Shots…" : "Shot List & Compare…", systemImage: "photo.stack") { studioShots = true }
            .disabled(!document.canStartFeature || document.isExporting)
            .modifier(CompactToolLabel(compact: contentWidth < 1100))
            .accessibilityLabel("Shot List & Compare")
            .help("Shot List & Compare")
            .sheet(isPresented: $studioShots) { StudioShotSheet(document: document) }
        Spacer(minLength: 0)
        viewsMenu
        if contentWidth >= 1100 {
            ProjectionPicker(viewportCamera: document.viewportCamera) { document.setProjection($0, animated: !reduceMotion) }
        }
        Button("Fit", action: document.fit)
        toolDivider
        Button("Export Studio PNG…", systemImage: "square.and.arrow.up") { chooseImageExport(.studio) }
            .fixedSize().disabled(!document.canExportImage(.studio))
            .buttonStyle(WorkspaceActionStyle(style: style))
    }

    private var activeTool: ModelCommand? {
        guard !isInlineScrubbing, document.sketch == nil, document.confirmation == nil,
              document.explodedEditorID == nil, !document.isShowingExplodedView else { return nil }
        return document.command
    }

    @ViewBuilder
    private func editTools(_ command: ModelCommand) -> some View {
        Label(command.kind.rawValue, systemImage: CommandSearch.Command.modeling(command.kind).symbol)
            .font(.headline)
        toolDivider
        if document.isPreviewing {
            Label("Updating preview…", systemImage: "arrow.triangle.2.circlepath").foregroundStyle(style.secondary)
        } else if document.activeExtrusionDepthField != nil || document.repeatArrangementDrag != nil || document.isDirectBodyPlacementActive {
            Label("Adjusting preview", systemImage: "arrow.up.and.down.and.arrow.left.and.right").foregroundStyle(style.linear)
        } else if document.canApplyPreview {
            Label(document.showsUncommittedGeometry ? "Preview ready · Not applied" : "Showing current model",
                  systemImage: "checkmark.circle").foregroundStyle(style.linear)
        } else if document.inputIssue != nil || document.error != nil {
            Label(document.showsUncommittedGeometry ? "Showing last valid preview" : "Check inputs",
                  systemImage: "exclamationmark.triangle").foregroundStyle(style.count)
            if let field = document.inputIssue?.fields.first, document.numericInput(field, for: command) != nil {
                Button(field == .amount ? "Edit \(command.amountLabel)" : "Go to Field") {
                    modelFocus = ModelFocus(feature: command.id, field: field)
                }
            }
        } else {
            Label(document.preview == nil ? "Set inputs, then preview" : "Previous preview",
                  systemImage: "slider.horizontal.3").foregroundStyle(style.secondary)
        }
        Spacer()
        if compactTools {
            viewsMenu
            Button("Fit", action: document.fit)
        } else {
            solidViewControls
        }
    }

    private var actions: some View {
        // Keep the names of the modeling tools and the saved motion at minimum width.
        let tight = contentWidth < 1080 && hasMotionShortcut
        return HStack(spacing: tight ? 4 : 6) {
            if document.focusMode && document.canFocusViewport {
                Button("Exit Focus Mode", systemImage: "arrow.down.right.and.arrow.up.left") { document.focusMode = false }
                Spacer()
                solidViewControls
            } else {
                if document.sketch != nil {
                    enumPicker("Workspace", selection: Binding(get: { document.workspace }, set: { document.switchWorkspace(to: $0) }))
                    .labelsHidden().pickerStyle(.segmented).fixedSize().disabled(!document.canSwitchWorkspace)
                    Divider().frame(height: 18)
                }
                if document.explodedEditorID != nil || document.isShowingExplodedView {
                    Label(document.isShowingExplodedView ? "Exploded View" : "Assembled View", systemImage: "square.3.layers.3d")
                        .font(.caption).foregroundStyle(.secondary)
                    if document.explodedEditorID == nil {
                        Button("Edit Layout…", action: document.beginExplodedView)
                        Button("Return to Assembled") { document.showExplodedView(false) }
                    }
                    Spacer()
                    solidViewControls
                } else if let start = document.faceStart {
                    Label(start.tool.rawValue, systemImage: start.tool.icon).font(.headline)
                    toolDivider
                    Label("Select a flat face", systemImage: "cursorarrow").foregroundStyle(style.linear)
                    Spacer()
                    if !compactTools { solidViewControls } else { Button("Fit", action: document.fit) }
                } else if let command = activeTool {
                    editTools(command)
                } else if reviewingMotion {
                    if document.effectiveStudioSettings != nil {
                        Toggle(isOn: $showMotionInspector) {
                            Label("Studio Controls", systemImage: "slider.horizontal.3")
                        }.toggleStyle(.button).help("Adjust the lighting and camera during playback")
                    } else {
                        Button("Photo Studio", systemImage: "camera.aperture", action: document.toggleStudio)
                            .disabled(!document.canSwitchStudio)
                    }
                    Spacer()
                    solidViewControls
                } else if document.effectiveStudioSettings != nil {
                    studioTools
                } else if !document.editing && document.canInspectViewport &&
                            (document.blueprintSplit != nil || document.viewportSection != nil) {
                    inspectionTools
                } else if document.showsSketchCanvas {
                    if document.part.active.isEmpty && !document.canProjectSketchEdge && !document.canProjectSketchFaceBoundary {
                        ViewThatFits(in: .horizontal) {
                            if document.canFinishSketchAndModel && document.sketch?.startsNamedPart == false {
                                Label("Finish Sketch to keep the profile, or Finish & Model to preview an extrusion.", systemImage: "cube")
                            } else {
                                Label("Draw a closed shape, then choose Finish Sketch.", systemImage: "pencil.tip")
                            }
                            Text("Finish Sketch to keep your profile")
                            EmptyView()
                        }.font(.callout).foregroundStyle(style.secondary).lineLimit(1)
                    } else {
                        Button("Project Edge", systemImage: "link") { document.beginSketchProjection() }.disabled(!document.canProjectSketchEdge)
                        Button("Project Face Boundary", systemImage: "square.dashed") { document.beginSketchProjection(faceBoundary: true) }
                            .disabled(!document.canProjectSketchFaceBoundary)
                    }
                    Spacer(); historyControls(sketch: true); Button("Fit", action: document.fit)
                } else if document.inspectingSolidDuringSketch && document.confirmation == nil {
                    let prompt = document.sketchEdgeProjection.map { $0.faceBoundary ? "Pick a parallel face" : "Pick an edge to project" } ?? "Sketch draft open"
                    Text(prompt).font(.caption).foregroundStyle(.secondary)
                    Spacer(); solidViewControls
                } else {
                    Menu("Sketch", systemImage: "square.and.pencil") {
                        Button("Pick Sketch Plane", action: document.chooseSketchPlane)
                        Button("Wrap on Cylinder or Cone…") { document.wrapEditor = document.wrapSelection }.disabled(document.wrapSelection == nil)
                        Button("Engrave Text…") { document.requestFaceTool(.engrave) }.disabled(!document.canRequestFaceTool(.engrave))
                        Button("Sketch on Face") { document.requestFaceTool(.sketch) }.disabled(!document.canRequestFaceTool(.sketch))
                        Divider()
                        ForEach(DatumPlane.allCases, id: \.self) { plane in
                            Button("New Sketch on \(plane.rawValue)") {
                                document.sketchDatum = plane
                                document.beginSketch(plane: plane)
                            }
                        }
                    } primaryAction: {
                        if document.canSketchOnFace { document.beginSketch(onFace: true) }
                        else { document.chooseSketchPlane() }
                    }
                    .fixedSize().disabled(!document.canStartFeature)
                    .modifier(CompactToolLabel(compact: contentWidth < 970))
                    .help("Sketch on a face or choose a plane")
                    .overlay { spotlight("Sketch") }
                    SolidOperationToolButton(tool: .extrude, document: document)
                        .overlay { spotlight("Extrude") }
                    toolDivider
                    Button("Hole", systemImage: "circle.circle") { document.requestFaceTool(.hole) }
                        .disabled(!document.canRequestFaceTool(.hole))
                        .help(document.canBegin(.hole) ? "Place a hole on the selection" : "Choose a flat face to place a hole")
                        .modifier(CompactToolLabel(compact: contentWidth < 970))
                    SolidOperationToolButton(tool: .fillet, document: document)
                    SolidOperationToolButton(tool: .chamfer, document: document,
                                             showsTitle: contentWidth >= 1380 || (compactTools && contentWidth >= 860))
                    toolDivider
                    modifyMenu.modifier(CompactToolLabel(compact: tight)).overlay { spotlight("Modify") }
                    measureButton
                    if contentWidth >= 900 {
                        if !compactTools { toolDivider }
                        historyControls(sketch: false)
                    }
                    Spacer(minLength: 0)
                    if compactTools {
                        if !document.editing && document.effectiveStudioSettings == nil &&
                            document.viewportSection == nil && document.blueprintSplit == nil {
                            MotionControls(document: document)
                                .modifier(CompactToolLabel(compact: tight))
                                .overlay { spotlight("Motion") }
                        }
                        viewsMenu.modifier(CompactToolLabel(compact: tight)).overlay { spotlight("Saved Views") }
                        Button("Fit", action: document.fit)
                    } else if document.effectiveStudioSettings == nil && document.viewportSection == nil && document.blueprintSplit == nil {
                        Button("Saved Views", systemImage: "bookmark", action: document.showSavedCameraViews)
                            .overlay { spotlight("Saved Views") }
                            .fixedSize().disabled(!document.canManageSavedCameraViews)
                            .popover(isPresented: $document.showsSavedCameraViews) { SavedCameraViews(document: document) }
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                if !document.editing { MotionControls(document: document).overlay { spotlight("Motion") } }
                                solidViewControls
                            }.fixedSize()
                            HStack(spacing: 6) {
                                if !document.editing { MotionControls(document: document).overlay { spotlight("Motion") } }
                                viewsMenu
                                Button("Fit", action: document.fit)
                            }.fixedSize()
                            HStack(spacing: 4) {
                                if !document.editing { MotionControls(document: document).overlay { spotlight("Motion") } }
                                viewsMenu
                                Button("Fit", action: document.fit)
                            }.labelStyle(.titleOnly).fixedSize()
                        }
                    } else { solidViewControls }
                }
            }
        }
        .controlSize(contentWidth >= 1250 ? .regular : .small)
        .padding(.horizontal, compactTools ? 8 : 12).padding(.vertical, 9)
    }

    private struct CompactToolLabel: ViewModifier {
        let compact: Bool
        // Keep the names in small windows. A ring, ruler or stack alone
        // does not explain whether the action creates, measures or exports.
        func body(content: Content) -> some View {
            if compact { content.labelStyle(.titleOnly) } else { content }
        }
    }

    private func historyControls(sketch: Bool) -> some View {
        let undo = sketch ? "Undo Sketch Edit" : "Undo", redo = sketch ? "Redo Sketch Edit" : "Redo"
        return Group {
            Button(action: document.undo) { Image(systemName: "arrow.uturn.backward") }.disabled(!document.canUndo).accessibilityLabel(undo).help(undo)
            Button(action: document.redo) { Image(systemName: "arrow.uturn.forward") }.disabled(!document.canRedo).accessibilityLabel(redo).help(redo)
        }
    }

    private var solidViewControls: some View {
        Group {
            viewsMenu
            if document.canLightModel {
                ModelLightingMenu(document: document).labelStyle(.iconOnly)
            }
            ProjectionPicker(viewportCamera: document.viewportCamera) { document.setProjection($0, animated: !reduceMotion) }
            Button("Fit", action: document.fit)
        }
    }

    private var viewsMenu: some View {
        let canInspect = document.canInspectViewport
        return Menu {
            if !document.focusMode {
                Button("Focus Mode", systemImage: "arrow.up.left.and.arrow.down.right") { document.focusMode = true }
                    .disabled(!document.canFocusViewport)
            }
            Button("Saved Views…", systemImage: "bookmark", action: document.showSavedCameraViews)
                .disabled(!document.canManageSavedCameraViews)
            Button("Fit", action: document.fit)
            ForEach(Camera.Projection.allCases, id: \.self) { projection in
                Button(projection.rawValue) { document.setProjection(projection, animated: !reduceMotion) }
            }
            ModelLightingMenu(document: document)
            Toggle("Adaptive Detail", isOn: $document.adaptiveDetail)
                .help("Use lighter meshes during camera moves and refine close-ups when you stop.")
            if document.hasMovableJoint {
                Button("Move Joint", action: document.beginMovingJoint).disabled(!document.canMoveJoint)
            }
            Button("Motion Setup…", action: document.beginMotor).disabled(!document.canBeginMotor)
            Section("Inspect") {
                Toggle("Blueprint", isOn: Binding(get: {
                    document.effectiveStudioSettings == nil && !document.isShowingExplodedView && document.blueprintSplit != nil
                }, set: { @MainActor in document.showBlueprint($0) }))
                .disabled(!canInspect)
                Toggle("Section", isOn: Binding(get: {
                    !document.isShowingExplodedView && document.viewportSection != nil
                }, set: { @MainActor in document.showSection($0) }))
                .disabled(!canInspect || (document.viewportSection == nil && document.visibleGeometry.isEmpty))
            }
            Section("Present") {
                Toggle("Photo Studio", isOn: Binding(get: { document.showsStudio }, set: { _ in document.toggleStudio() }))
                    .disabled(!document.canSwitchStudio && !document.showsStudio)
                if document.part.package.manifest.explodedView != nil || document.explodedEditorID != nil {
                    Toggle("Exploded View", isOn: Binding(get: { document.isShowingExplodedView }, set: { @MainActor in document.showExplodedView($0) }))
                        .disabled(!document.canToggleExplodedView)
                    Button("Edit Exploded Layout…", action: document.beginExplodedView)
                        .disabled(!document.canEditExplodedView)
                } else {
                    Button("Exploded View…", action: document.beginExplodedView)
                        .disabled(!document.canEditExplodedView)
                }
            }
            Section("Drawings") {
                Button("Shop Drawing…", action: openShopDrawing).disabled(!document.canShowShopDrawing)
                Button("Assembly Drawing…", action: openAssemblyDrawing).disabled(!document.canShowAssemblyDrawing)
                Button("Exploded Assembly Drawing…", action: openExplodedDrawing).disabled(!document.canShowExplodedDrawing)
            }
        } label: {
            Label("Views", systemImage: "rectangle.on.rectangle")
        }
        .menuStyle(.borderedButton)
        .fixedSize()
        .help("Inspect the model, set up a presentation, or open a drawing")
        .popover(isPresented: Binding(get: {
            document.showsSavedCameraViews && (document.effectiveStudioSettings != nil
                ? contentWidth < 1100
                : compactTools && document.viewportSection == nil && document.blueprintSplit == nil)
        }, set: { if !$0 { document.showsSavedCameraViews = false } })) {
            SavedCameraViews(document: document)
        }
    }

    @ViewBuilder private var inspector: some View {
        if let start = document.faceStart {
            FaceStartInspector(document: document, start: start)
        } else if let plan = document.modelingPlan, plan.isActive {
            modelingPlanInspector(plan)
        } else if document.isPreparingBodyGroupMove {
            VStack(alignment: .leading, spacing: 10) {
                ProgressView("Preparing Move…").controlSize(.small)
                Button("Cancel", action: document.cancelCommand).keyboardShortcut(.cancelAction)
            }.padding(14)
        } else if let placement = document.componentPlacementDraft {
            ZStack(alignment: .topLeading) {
                ComponentPlacementInspector(document: document, draft: placement, style: style).id(placement.id)
                    .opacity(document.hasComponentPlacementReview ? 0 : 1)
                    .disabled(document.hasComponentPlacementReview).accessibilityHidden(document.hasComponentPlacementReview)
                if document.hasComponentPlacementReview, let candidate = document.confirmation { downstreamReview(candidate) }
            }
        } else if let insertion = document.nativeInsertion {
            NativeInsertionEditor(document: document, draft: insertion).id(insertion.id)
        } else if let configurationEditorID = document.productConfigurationEditorID {
            ProductConfigurationsEditor(document: document, chooseSTLArchive: chooseConfigurationSTLArchive,
                                        chooseFabricationPackage: chooseConfigurationFabricationPackage).id(configurationEditorID)
        } else if let checksEditorID = document.manufacturingChecksEditorID {
            ManufacturingChecksEditor(document: document).id(checksEditorID)
        } else if let motorID = document.motorEditorID {
            MotorEditor(document: document).id(motorID)
        } else if document.suspensionOpen {
            SuspensionInspector(document: document).overlay { spotlight("Suspension") }
        } else if let motionEditorID = document.assemblyMotionEditorID {
            if let playback = document.jointPlayback {
                JointPlaybackInspector(document: document, playback: playback).id(motionEditorID)
            } else {
                AssemblyMotionEditor(document: document).id(motionEditorID)
            }
        } else if let explodedEditorID = document.explodedEditorID {
            ExplodedViewEditor(document: document, openDrawing: openExplodedDrawing).id(explodedEditorID)
        } else if !document.importIssues.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Label("Partial STEP Import", systemImage: "exclamationmark.triangle").font(.headline)
                Text("\(document.validImportCount) valid · \(document.importIssues.count) skipped")
                ScrollView {
                    ForEach(Array(document.importIssues.enumerated()), id: \.offset) { Text($1).frame(maxWidth: .infinity, alignment: .leading) }
                }.frame(maxHeight: 220)
                HStack {
                    Button("Cancel") { document.resolveImport(accept: false) }.keyboardShortcut(.cancelAction)
                    Button("Import Valid Bodies") { document.resolveImport(accept: true) }.buttonStyle(.borderedProminent)
                }
            }.padding(14)
        } else if document.isEditingParameters {
            ZStack(alignment: .topLeading) {
                DocumentParametersView(document: document).opacity(document.confirmation == nil ? 1 : 0)
                    .disabled(document.confirmation != nil).accessibilityHidden(document.confirmation != nil)
                if let candidate = document.confirmation { downstreamReview(candidate) }
            }
        } else if let candidate = document.confirmation { downstreamReview(candidate) }
        else if let move = document.featureMove { featureMoveInspector(move) }
        else if let instance = document.independentInstance { independentInstanceInspector(instance) }
        else if let repair = document.faceRepair { FaceReferenceInspector(document: document, repair: repair) }
        else if document.isChoosingSketchPlane { sketchPlaneInspector }
        else if let plane = document.pathPlane { pathPlaneInspector(plane) }
        else if let plane = document.midplane { midplaneInspector(plane) }
        else if let plane = document.angledPlane { angledPlaneInspector(plane) }
        else if let plane = document.vertexPlane { vertexPlaneInspector(plane) }
        else if let session = document.sketch {
            let offsetFocus = modelFocus?.feature == session.id && modelFocus?.field == .planeOffset ? modelFocus?.token : nil
            let projection = document.sketchEdgeProjection
            let showsSketchInspector = projection == nil && (!document.hasSketchPreviewCommand || document.isReviewingSketchClosingEdge)
            ZStack(alignment: .topLeading) {
                SketchInspector(document: document, tools: document.sketchTools, session: session, planeOffsetFocus: offsetFocus).id(session.id)
                    .overlay { spotlight("Precision") }
                    .opacity(showsSketchInspector ? 1 : 0).allowsHitTesting(showsSketchInspector)
                    .disabled(!showsSketchInspector || document.sketchProjectionVisit != nil).accessibilityHidden(!showsSketchInspector)
                if let projection { SketchEdgeProjectionInspector(document: document, projection: projection, style: style) }
                else if let relation = document.sketchRelation {
                    SketchRelationInspector(document: document, tools: document.sketchTools, relation: relation, style: style)
                }
                else if let resize = document.sketchRectangleResize {
                    SketchRectangleResizeInspector(document: document, tools: document.sketchTools, resize: resize, style: style).id(resize.id)
                }
                else if let mirror = document.sketchMirror { SketchMirrorInspector(document: document, mirror: mirror, session: session, style: style) }
                else if let outline = document.sketchOutline { SketchOutlineInspector(document: document, outline: outline, session: session, style: style) }
                else if let fillet = document.sketchFillet { SketchCornerInspector(document: document, corner: fillet, session: session, style: style) }
                else if let paste = document.sketchPaste { SketchPasteInspector(document: document, paste: paste, style: style) }
                else if let move = document.sketchMove { SketchMoveInspector(document: document, move: move, style: style) }
                else if let pattern = document.sketchPattern { SketchPatternInspector(document: document, pattern: pattern, style: style) }
            }
        } else if let command = document.command, !isInlineScrubbing {
            ModelingInspectorView(document: document, command: command, style: style, modelFocus: modelFocus)
        } else if let mode = document.measurementMode { measurementInspector(mode) }
        else {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !document.hasNavigatorEntries && document.canStartNamedPart {
                            Button("Start Named Part…", systemImage: "square.and.pencil", action: openStartNamedPart)
                                .buttonStyle(.borderedProminent)
                                .accessibilityIdentifier("start-named-part")
                        }
                        if let feature = document.selectedRecord { featureInspector(feature).id("selectedFeature") }
                        let part = document.authoringPart
                        if let id = document.selectedBody, let version = part.active[id], let body = part.versions[version] {
                            bodyInspector(body)
                            Divider()
                        }
                        properties
                        if let error = document.error { commandErrorBanner(error) }
                        if let status = document.recoveryStatus { Label(status, systemImage: "clock.arrow.circlepath").font(.caption) }
                        if let filename = document.exportedName { Label("Exported \(filename)", systemImage: "checkmark.circle").font(.caption) }
                    }.padding(14)
                }
                .onChange(of: document.selectedFeature) { _, selection in if selection != nil { scroll.scrollTo("selectedFeature", anchor: .top) } }
            }
        }
    }

    private var sketchPlaneInspector: some View {
        let namedPart = document.startingPartName
        return VStack(alignment: .leading, spacing: 12) {
            Text(namedPart == nil ? "Sketch Plane" : "Choose the First Sketch Plane").font(.headline).accessibilityAddTraits(.isHeader)
            if let namedPart { Text(namedPart).font(.subheadline.weight(.medium)).lineLimit(1) }
            Text(namedPart == nil ? "Pick a datum or planar face in the viewport, or choose a construction plane below."
                 : "Pick a datum below or a supported planar face in the viewport.").font(.callout).foregroundStyle(style.secondary)
            HStack(spacing: 8) {
                ForEach(document.sketchSupportDatums, id: \.plane) { datum in
                    Button { document.selectSketchSupport(.datum(datum.plane), generation: document.viewportGeneration) } label: {
                        let rgb = datum.tint * (style.light ? 0.72 : 1)
                        HStack(spacing: 4) {
                            Image(systemName: "square.fill").foregroundStyle(Color(red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z)))
                            Text(namedPartPlaneLabel(datum.plane))
                        }
                    }.controlSize(.small).accessibilityLabel(namedPartPlaneLabel(datum.plane) + " datum plane").disabled(document.isWorking)
                }
            }
            if namedPart == nil {
                Button("Normal to Path", systemImage: "line.diagonal", action: document.choosePathPlane)
                    .disabled(!document.canChoosePathPlane).help("Create a sketch plane perpendicular to the tangent at a path endpoint")
                Button("Midplane", systemImage: "square.split.1x2", action: document.chooseMidplane)
                    .disabled(!document.canChooseMidplane).help("Create a sketch halfway between two parallel faces")
                Button("At Angle", systemImage: "angle", action: document.chooseAngledPlane)
                    .disabled(!document.canChooseAngledPlane).help("Create a sketch plane that rotates around a straight edge")
                Button("Through Three Vertices", systemImage: "triangle", action: document.chooseVertexPlane)
                    .disabled(!document.canChooseVertexPlane).help("Create a sketch plane through three solid vertices")
            }
            if let error = document.error { commandErrorBanner(error) }
            Spacer()
            Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
        }.padding(14)
    }

    private func namedPartPlaneLabel(_ datum: DatumPlane) -> String {
        switch datum { case .xy: "Top (XY)"; case .xz: "Front (XZ)"; case .yz: "Side (YZ)" }
    }

    private func pathPlaneInspector(_ draft: PathPlaneDraft) -> some View {
        let paths = document.pathPlaneOptions(before: draft.sketchToReplace), labels = FeatureReferences.links(in: document.authoringPart)
        let segments = paths.contains(where: { $0.id == draft.path }) ? document.sweepPathSegments(in: draft.path) : []
        let curve = segments.first { $0.id == draft.segment }?.curve, isCircle = curve?.kind == .circle
        let positions = curve.map(SketchPathEndpoint.supportedPositions) ?? [.start, .end]
        let title = draft.sketchToReplace == nil ? "Normal to Path" : "Edit Path Position"
        let position = Picker("Position", selection: Binding(get: { draft.endpoint }, set: { document.setPathPlaneEndpoint($0) })) {
            ForEach(positions, id: \.self) { Text($0.positionTitle(on: curve)).tag($0) }
            if !positions.contains(draft.endpoint) { Text("Unavailable position").tag(draft.endpoint).disabled(true) }
        }.disabled(curve == nil)
        return VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(isCircle ? "Positive angles run counterclockwise from the path sketch’s +X axis."
                 : "Pick a line, arc, spline, or circle. The section plane follows the tangent at the chosen position.")
                .font(.caption).foregroundStyle(style.secondary)
            Picker("Path sketch", selection: Binding(get: { draft.path }, set: { document.setPathPlanePath($0) })) {
                Text("Select a sketch").tag(nil as CADID?)
                if let path = draft.path, !paths.contains(where: { $0.id == path }) {
                    Text(labels[path].map { "\($0.title) · Unavailable" } ?? "Missing sketch").tag(Optional(path)).disabled(true)
                }
                ForEach(paths) { Text(labels[$0.id]?.title ?? $0.name).tag(Optional($0.id)) }
            }
            Picker("Segment", selection: Binding(get: { draft.segment }, set: { document.setPathPlaneSegment($0) })) {
                Text("Select a segment").tag(nil as CADID?)
                if let segment = draft.segment, !segments.contains(where: { $0.id == segment }) {
                    Text("Missing segment").tag(Optional(segment)).disabled(true)
                }
                ForEach(Array(segments.enumerated()), id: \.element.id) { Text("Segment \($0 + 1) · \($1.curve.kind.rawValue.capitalized)").tag(Optional($1.id)) }
            }.disabled(segments.isEmpty)
            if isCircle { position.pickerStyle(.segmented) }
            else { position }
            if isCircle, draft.endpoint == .customAngle {
                planeAngleField(label: "Path angle", field: .pathAngle, angle: draft.angle, text: draft.angleText,
                                issue: draft.angleIssue, bounds: SketchParameters.pathAngleRange,
                                set: { document.setPathPlaneAngle($0) }, submit: document.openPathPlaneSketch)
            }
            if draft.endpoint.usesPathDistance { pathStationDistanceField(draft) }
            if document.viewportPathPlane != nil { Button("Look at Section Plane", systemImage: "viewfinder") { document.lookAtPathPlane() } }
            if let issue = draft.currentAngleIssue ?? draft.currentDistanceIssue { commandErrorBanner(issue) }
            Spacer()
            InspectorFooter(cancel: document.cancelEditing, primaryTitle: "Open Sketch",
                            primaryDisabled: document.viewportPathPlane == nil || draft.currentAngleIssue != nil
                                || draft.currentDistanceIssue != nil || document.isWorking,
                            primary: document.openPathPlaneSketch)
        }.padding(14)
    }

    @ViewBuilder private func pathStationDistanceField(_ draft: PathPlaneDraft) -> some View {
        let unit = document.unit
        let minimum = SketchParameters.pathDistanceRange.lowerBound
        let maximum = min(SketchParameters.pathDistanceRange.upperBound, (draft.segmentLength ?? 0) - minimum)
        if let length = draft.segmentLength { LabeledContent("Segment length", value: unit.formatEditableLength(length)) }
        supportDimensionField(title: "Distance (\(unit.rawValue))", label: "Path distance", field: .pathDistance,
                              input: draft.distance, text: draft.distanceText,
                              settled: draft.distance.map(document.pathPlaneDistanceText) ?? "",
                              issue: draft.distanceIssue, step: unit.multiplier,
                              bounds: maximum >= minimum ? minimum...maximum : nil, color: style.linear,
                              set: { document.setPathPlaneDistance($0) }, submit: document.openPathPlaneSketch)
    }

    private func midplaneInspector(_ draft: MidplaneDraft) -> some View {
        let bodies = document.midplaneBodies(before: draft.sketchToReplace), names = document.bodyDisplayNames
        let repairing = draft.sketchToReplace != nil
        return constructionPlaneInspector(title: repairing ? "Replace Midplane Faces" : "Sketch on Midplane",
                                          repairing: repairing, canOpen: draft.frame != nil,
                                          checkingInputs: "Checking faces…", openSketch: document.openMidplaneSketch) {
            Text("Choose two parallel faces. The first sets the sketch’s initial normal.").font(.caption).foregroundStyle(style.secondary)
            if bodies.isEmpty {
                Label("No earlier body has a planar face.", systemImage: "exclamationmark.triangle").font(.callout)
            } else {
                enumPicker("Pick in viewport", selection: Binding(get: { draft.focus }, set: { document.focusMidplane($0) }))
                    .pickerStyle(.segmented).help("Choose which face to pick in the viewport").disabled(document.isWorking)
                ForEach(MidplaneDraft.Slot.allCases, id: \.self) { slot in
                    if slot == .second { Divider() }
                    let side = draft[slot], mesh = bodies.first { $0.version == side.body }?.scene.mesh
                    let faceKey = side.face.map { mesh?.preferredFaceReference($0) ?? $0 }
                    VStack(alignment: .leading, spacing: 6) {
                        BodyVersionPicker(title: "\(slot.rawValue) body",
                                          selection: Binding(get: { side.body }, set: { document.setMidplaneBody($0, for: slot) }), bodies: bodies, names: names)
                        PlanarFacePicker(title: "\(slot.rawValue) face",
                                         selection: Binding(get: { faceKey }, set: { document.setMidplaneFace($0, for: slot) }), mesh: mesh)
                    }.disabled(document.isWorking)
                }
            }
            if let spacing = draft.spacing { LabeledContent("Face separation", value: document.unit.formatLength(spacing)).monospacedDigit() }
        }
    }

    private func vertexPlaneInspector(_ draft: VertexPlaneDraft) -> some View {
        let bodies = document.vertexPlaneBodies(before: draft.sketchToReplace), names = document.bodyDisplayNames
        return VStack(alignment: .leading, spacing: 11) {
            Text(draft.sketchToReplace == nil ? "Sketch Through Three Vertices" : "Edit Plane Vertices").font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    Text("Pick solid corners in the viewport or choose them below. Coordinates are in \(document.unit.rawValue).")
                        .font(.caption).foregroundStyle(style.secondary)
                    Picker("Pick in viewport", selection: Binding(get: { draft.focus }, set: { @MainActor in document.focusVertexPlane($0) })) {
                        ForEach(VertexPlaneDraft.Slot.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.pickerStyle(.segmented).help("Choose which vertex to pick in the viewport").disabled(document.isWorking)
                    ForEach(VertexPlaneDraft.Slot.allCases, id: \.self) { slot in
                        let point = draft[slot], mesh = bodies.first { $0.version == point.body }?.scene.mesh
                        VStack(alignment: .leading, spacing: 6) {
                            Divider(); Text(slot.label).font(.callout.weight(.medium))
                            BodyVersionPicker(title: "\(slot.label) body",
                                              selection: Binding(get: { point.body }, set: { document.setVertexPlaneBody($0, for: slot) }),
                                              bodies: bodies, names: names).labelsHidden()
                            Picker("\(slot.label) vertex", selection: Binding(get: { point.key }, set: { document.setVertexPlaneKey($0, for: slot) })) {
                                Text("Choose a vertex").tag(nil as String?)
                                if let key = point.key, mesh?.vertexReferences.values.contains(key) != true {
                                    Text("Unavailable vertex").tag(Optional(key)).disabled(true)
                                }
                                if let mesh {
                                    ForEach(mesh.vertexReferences.keys.sorted(), id: \.self) { ordinal in
                                        let pt = mesh.worldPoint(mesh.corners[Int(ordinal) - 1]) / document.unit.multiplier
                                        let coords = [pt.x, pt.y, pt.z].map { Dimensions.formatMeasurement($0, fractionDigits: 3) }.joined(separator: ", ")
                                        Text("Vertex \(ordinal) · (\(coords))").tag(mesh.vertexReferences[ordinal])
                                    }
                                }
                            }.labelsHidden().disabled(mesh == nil)
                        }.disabled(document.isWorking)
                    }
                    if bodies.isEmpty { commandErrorBanner("No earlier bodies have selectable vertices.") }
                    if document.isWorking { ProgressView("Checking vertices…").controlSize(.small) }
                    else if draft.ready { Label("Plane ready", systemImage: "checkmark.circle").font(.callout) }
                    if let error = document.error { commandErrorBanner(error) }
                    if !draft.ready && draft.placedFrame != nil {
                        Text("Showing the last valid plane.").font(.caption).foregroundStyle(style.secondary)
                    }
                }
            }
            HStack {
                Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
                Spacer()
                Button("Look at Plane") { document.lookAtVertexPlane() }.disabled(draft.placedFrame == nil || document.isWorking)
                Button("Open Sketch", action: document.openVertexPlaneSketch)
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!draft.ready || document.isWorking)
            }
        }.padding(14)
    }

    private func angledPlaneInspector(_ draft: AngledPlaneDraft) -> some View {
        let bodies = document.angledPlaneBodies(before: draft.sketchToReplace)
        let mesh = bodies.first { $0.version == draft.body }?.scene.mesh
        let face = draft.face.map { mesh?.preferredFaceReference($0) ?? $0 }, edge = draft.edge.map { mesh?.preferredEdgeReference($0) ?? $0 }
        let repairing = draft.sketchToReplace != nil
        let submit = repairing ? document.previewConstructionRepair : document.openAngledPlaneSketch
        return constructionPlaneInspector(title: repairing ? "Edit Angled Plane" : "Sketch at Angle", repairing: repairing,
                                          canOpen: draft.frame != nil && draft.angleIssue == nil, checkingInputs: "Checking hinge…",
                                          inputIssue: draft.angleIssue, openSketch: document.openAngledPlaneSketch) {
            Text("Choose a planar face and a straight edge on its boundary.").font(.caption).foregroundStyle(style.secondary)
            if bodies.isEmpty {
                Text("No earlier body has a selectable planar face.").font(.callout).foregroundStyle(style.secondary)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("Pick in viewport", selection: Binding(get: { draft.picking }, set: { document.focusAngledPlane($0) })) {
                        ForEach(AngledPlaneDraft.Picking.allCases, id: \.self) {
                            Text($0.rawValue).tag($0).disabled($0 == .edge && draft.eligibleEdges.isEmpty)
                        }
                    }.pickerStyle(.segmented)
                    BodyVersionPicker(title: "Body", selection: Binding(get: { draft.body }, set: { document.setAngledPlaneBody($0) }),
                                      bodies: bodies, names: document.bodyDisplayNames)
                    PlanarFacePicker(title: "Planar face", selection: Binding(get: { face }, set: { document.setAngledPlaneFace($0) }), mesh: mesh)
                    Picker("Hinge edge", selection: Binding(get: { edge }, set: { document.setAngledPlaneEdge($0) })) {
                        Text("Choose an edge").tag(nil as String?)
                        if let edge, !document.angledPlaneEdgeKeys.contains(edge) { Text("Unavailable edge").tag(Optional(edge)).disabled(true) }
                        ForEach(draft.eligibleEdges, id: \.self) { ordinal in
                            if let key = mesh?.edgeReferences[ordinal] { Text("Edge \(ordinal)").tag(Optional(key)) }
                        }
                    }.disabled(draft.eligibleEdges.isEmpty)
                }.disabled(document.isWorking)
            }
            if !document.isWorking && draft.face != nil && draft.eligibleEdges.isEmpty && document.error == nil {
                Text("Choose a face with a persistent straight edge.").font(.caption).foregroundStyle(style.secondary)
            }
            Divider()
            planeAngleField(label: "Plane angle", field: .planeAngle, angle: draft.angle, text: draft.angleText,
                            issue: draft.angleIssue, bounds: SketchParameters.planeAngleRange,
                            set: { document.setAngledPlaneAngle($0) }, submit: submit)
            if draft.hinge != nil { Text("Positive angles follow the right-hand rule along the arrow.").font(.caption).foregroundStyle(style.secondary) }
        }
    }

    private func constructionPlaneInspector<Inputs: View>(title: String, repairing: Bool, canOpen: Bool,
                                                          checkingInputs: String, inputIssue: String? = nil,
                                                          openSketch: @escaping () -> Void,
                                                          @ViewBuilder inputs: () -> Inputs) -> some View {
        let hasPreview = repairing && document.hasConstructionRepairPreview
        return VStack(alignment: .leading, spacing: 11) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: 11) {
                    if hasPreview {
                        Label("Repair preview ready", systemImage: "checkmark.circle").font(.callout)
                        Text("The viewport shows the rebuilt model.").font(.caption).foregroundStyle(style.secondary)
                        Button("Back to References", systemImage: "arrow.uturn.backward", action: document.showConstructionRepairInputs)
                    } else {
                        inputs()
                    }
                    if repairing, let overlay = document.viewportReferenceRepairOverlay {
                        ReferenceRepairLegend(overlay: overlay)
                        Button("Fit References", systemImage: "viewfinder", action: document.fitConstructionRepairReferences)
                    }
                    if document.isWorking {
                        ProgressView(document.isPreviewing ? "Checking downstream geometry…" : checkingInputs).controlSize(.small)
                    }
                    if let message = inputIssue ?? document.error { commandErrorBanner(message) }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            if repairing {
                if !hasPreview {
                    Button("Edit Sketch", action: openSketch).disabled(!canOpen || document.isWorking)
                        .help("Open the sketch editor to repair sketch links or constraints.")
                }
                InspectorFooter(cancel: document.cancelEditing, primaryTitle: hasPreview ? "Apply Repair" : "Preview Repair",
                                primaryDisabled: hasPreview ? !document.canApplyConstructionRepair : !document.canPreviewConstructionRepair,
                                primary: hasPreview ? document.applyConstructionRepair : document.previewConstructionRepair)
            } else {
                InspectorFooter(cancel: document.cancelEditing, primaryTitle: "Open Sketch",
                                primaryDisabled: !canOpen || document.isWorking, primary: openSketch)
            }
        }.padding(14)
    }

    private func planeAngleField(label: String, field: ModelInputError.Field, angle: SketchDimensionInput, text: String, issue: String?,
                                 bounds: ClosedRange<Double>, set: @escaping @MainActor @Sendable (String) -> Void, submit: @escaping () -> Void) -> some View {
        supportDimensionField(title: "Angle (°)", label: label, field: field, input: angle, text: text,
                              settled: angle.formula?.localized() ?? Dimensions.formatAngle(angle.value),
                              issue: issue, step: .pi / 180, bounds: bounds, color: style.count, set: set, submit: submit)
    }

    private func supportDimensionField(title: String, label: String, field: ModelInputError.Field, input: SketchDimensionInput?,
                                       text: String, settled: String, issue: String?, step: Double, bounds: ClosedRange<Double>?,
                                       color: Color, set: @escaping @MainActor @Sendable (String) -> Void, submit: @escaping () -> Void) -> some View {
        let scrub: ModelDimensionField.Scrub? = if let input, let bounds, issue == nil, !document.isWorking {
            .init(value: input.value, step: step, bounds: bounds) { document.scrubSketchSupport(field, to: $0, gesture: $1) }
        } else { nil }
        return LabeledContent(title) {
            HStack(spacing: 5) {
                if input?.formula != nil { Image(systemName: "function").foregroundStyle(color).help(settled) }
                ModelDimensionField(label: label, value: bound(text, set), submit: submit, cancel: { set(settled) },
                                    scrub: scrub, textColor: color, restoredValueOnEscape: settled)
                    .frame(height: 21).inputFeedback(issue, tint: style.invalid)
                if let scrub {
                    DimensionScrubber(label: label, value: scrub.value, step: scrub.step, bounds: scrub.bounds,
                                      color: color, change: scrub.change)
                }
            }
        }
    }

    private func modelingPlanInspector(_ plan: SceneDocument.ModelingPlanStatus) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Review Modeling Plan", systemImage: "list.bullet.rectangle").font(.headline)
            Text(plan.label).font(.subheadline.weight(.medium)).lineLimit(2)
            if plan.phase == .preparing {
                ProgressView(value: Double(plan.completedSteps), total: Double(plan.stepCount)) {
                    Text(plan.completedSteps == plan.stepCount
                         ? "Preparing review" : "Checking step \(plan.completedSteps + 1) of \(plan.stepCount)")
                }.font(.caption)
            } else if plan.repairConfigurationID != nil {
                ConfigurationRepairSummary(document: document, plan: plan)
            } else {
                ReviewGeometryPicker(title: "Review geometry", document: document)
                LabeledContent("Visible bodies", value: document.visibleGeometry.count.formatted()).font(.caption)
                if plan.commands.isEmpty, let report = plan.results.first {
                    LinkedAssemblyImpact(report: report)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(plan.commands.enumerated()), id: \.offset) { index, command in
                            Label("\(index + 1). \(command.title)", systemImage: "checkmark").font(.caption)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 160)
            }
            HStack {
                Button("Cancel") { document.cancelEditing() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Apply Plan") { document.keepChange() }
                    .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(plan.phase != .ready)
            }
        }.padding(14)
    }

    private func downstreamReview(_ candidate: PartHistory.Candidate) -> some View {
        let issues = candidate.downstreamProblems, section = document.blueprintSplit == nil ? document.viewportSection : nil
        let proposedLinks = FeatureReferences.links(in: candidate.result), currentLinks = FeatureReferences.links(in: document.part)
        let move = document.featureMove, insertion = document.featureInsertion
        let instance = document.independentInstance
        let componentPlacement = document.hasComponentPlacementReview ? document.componentPlacementDraft : nil
        let alignment = componentPlacement == nil ? nil : document.componentAlignment
        let bodyGroupCount = candidate.bodyGroupMoveCount
        let hasWarnings = move == nil ? !issues.isEmpty : issues.contains(where: \.isFailure)
        let position = move.flatMap { draft in draft.destination.map { featureMovePosition($0, in: featureMoveNeighbors(draft), links: currentLinks) } }
        let title: String, applyTitle: String, icon: String
        if componentPlacement != nil {
            title = alignment == nil ? "Review Component Placement" : "Review Component Alignment"
            applyTitle = "Apply Placement"; icon = "move.3d"
        } else if bodyGroupCount > 0 {
            title = "Review Body Move"; applyTitle = "Apply Move"; icon = "move.3d"
        } else if insertion != nil {
            title = "Review Feature Insertion"; applyTitle = issues.isEmpty ? "Insert Feature" : "Keep Insertion"
            icon = "arrow.up.arrow.down"
        } else if move != nil {
            title = "Review Feature Move"; applyTitle = hasWarnings ? "Keep Move" : "Apply Move"
            icon = "arrow.up.arrow.down"
        } else if instance != nil {
            title = "Review Independent Instance"; applyTitle = "Make Independent"; icon = "square.on.square"
        } else {
            title = "Downstream Features"; applyTitle = "Keep Edit"; icon = "arrow.up.arrow.down"
        }
        let bodies = componentPlacement == nil ? document.displayPart.visibleBodies : document.visibleGeometry
        let anyRetained = bodies.contains { section?.retainsAny(of: $0.scene.properties) ?? true }
        return VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: hasWarnings ? "exclamationmark.triangle" : icon).font(.headline)
            if let componentPlacement {
                LabeledContent("Component", value: componentPlacement.componentName).font(.caption)
                if let alignment {
                    if let source = alignment.sources.first(where: { $0.id == alignment.source }) {
                        LabeledContent("Source", value: source.title).font(.caption)
                    }
                    if let destination = alignment.destinations.first(where: { $0.id == alignment.destination }) {
                        LabeledContent("Destination", value: destination.title).font(.caption)
                    }
                    let shown = document.reviewView == .proposed ? candidate.result : document.part
                    let pose = shown.package.manifest.componentPlacement(componentPlacement.componentID)
                    let position = (0..<3).map { Dimensions.format(pose.translation[$0], unit: componentPlacement.unit) }
                    let rotation = (0..<3).map { Dimensions.formatAngle(pose.rotation[$0]) }
                    LabeledContent("XYZ Position (\(componentPlacement.unit.rawValue))", value: position.joined(separator: ", "))
                        .font(.caption.monospacedDigit())
                    LabeledContent("XYZ Rotation (°)", value: rotation.joined(separator: ", "))
                        .font(.caption.monospacedDigit())
                }
            } else if bodyGroupCount > 0 {
                LabeledContent("Bodies moved", value: bodyGroupCount.formatted()).font(.caption)
            } else if let insertion, let anchor = currentLinks[insertion.anchor] {
                LabeledContent("Proposed position", value: "Before \(anchor.title)").font(.caption)
                if let id = candidate.insertionContinuation, let nextFeature = proposedLinks[id] {
                    LabeledContent("Continues into", value: nextFeature.title).font(.caption)
                    if document.canFitContinuation(section: section) {
                        Button("Fit Continued Geometry", systemImage: "viewfinder") { document.fitContinuation(section: section) }
                            .buttonStyle(.borderless).font(.caption).help("Frame this feature in both Current and Proposed.")
                    }
                }
            } else if let move, let position, let feature = currentLinks[move.featureID] {
                Text(feature.title).font(.subheadline.weight(.medium))
                LabeledContent("Proposed position", value: position).font(.caption)
            } else if let instance {
                independentInstanceDetails(instance)
                let count = candidate.result.package.manifest.features.count - document.part.package.manifest.features.count
                Text("Adds \(count) editable \(count == 1 ? "feature" : "features") for this instance.")
                    .font(.caption).foregroundStyle(style.secondary)
            }
            ReviewGeometryPicker(title: "Review geometry", document: document)
            if bodies.isEmpty { Text("No visible bodies in this view.").font(.caption).foregroundStyle(style.secondary) }
            else if !anyRetained { Text("The section cuts away all visible bodies.").font(.caption).foregroundStyle(style.secondary) }
            if componentPlacement != nil, let error = document.error { commandErrorBanner(error) }
            if document.removedBodyCount > 0 {
                LabeledContent("Bodies removed", value: document.removedBodyCount.formatted()).font(.caption).foregroundStyle(style.secondary)
            }
            if !issues.isEmpty || (move == nil && insertion == nil && instance == nil && componentPlacement == nil && bodyGroupCount == 0) {
                Text("\(issues.count) affected \(issues.count == 1 ? "feature" : "features")").font(.caption).foregroundStyle(style.secondary)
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
                            Text(issue.message).font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
                            if let blocker = candidate.result.blockingReference(for: issue.id) {
                                let cause = proposedLinks[blocker.featureID]
                                let causeTitle = cause?.title ?? currentLinks[blocker.featureID]?.title ?? "Deleted feature"
                                let state = cause?.state?.title ?? "Deleted"
                                let label = state == "Deleted" && causeTitle == "Deleted feature" ? causeTitle : "\(causeTitle) · \(state)"
                                Label(label, systemImage: "arrow.turn.down.right").font(.caption).foregroundStyle(style.secondary)
                                    .accessibilityLabel("\(blockingRole(blocker)). \(label)").fixedSize(horizontal: false, vertical: true)
                            }
                            if document.hasReviewProfileIssue(for: issue.id) {
                                Button("Fit Profile Issue", systemImage: "viewfinder") {
                                    document.fitReviewProfileIssue(for: issue.id, section: section)
                                }
                                .buttonStyle(.borderless).font(.caption)
                                .disabled(!document.canFitReviewProfileIssue(for: issue.id, section: section))
                                .help("Show the flagged profile curves in Proposed.")
                            }
                            if let view = document.reviewFitView(for: issue.id, section: section) {
                                Button(view == document.reviewView ? "Fit Affected Geometry" : "Fit \(view.rawValue) Geometry", systemImage: "viewfinder") {
                                    document.fitReviewGeometry(for: issue.id, section: section)
                                }.buttonStyle(.borderless).font(.caption)
                            }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            if document.canReturnToEditorFromReview {
                let backTitle = componentPlacement != nil ? "Back to Placement" : move != nil ? "Back to Feature Move"
                    : document.isEditingParameters ? "Back to Parameters"
                    : document.sketch != nil ? "Back to Sketch" : "Back to Command"
                Button(backTitle, systemImage: "chevron.backward", action: document.returnToEditorFromReview).buttonStyle(.borderless)
            }
            InspectorFooter(cancelTitle: componentPlacement != nil ? "Cancel Placement" : insertion != nil ? "Cancel Insertion" : "Cancel Change",
                            cancel: insertion != nil ? document.cancelEditing : document.cancelSketchEditing,
                            primaryTitle: applyTitle, primaryShortcut: false, primary: document.keepChange)
        }.padding(14)
    }

    private func independentInstanceDetails(_ instance: CADID) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if let bodies = document.linkedInstanceBodies(for: instance) {
                LabeledContent("Source Body", value: document.bodyDisplayNames.label(for: bodies.source))
                LabeledContent("Instance Body", value: document.bodyDisplayNames.label(for: bodies.instance))
            }
        }
        .font(.caption)
    }

    private func independentInstanceInspector(_ instance: CADID) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Make Independent", systemImage: "square.on.square").font(.headline)
            independentInstanceDetails(instance)
            if document.isWorking { ProgressView("Preparing editable history…").controlSize(.small) }
            else if let message = document.error { commandErrorBanner(message) }
            Spacer(minLength: 0)
            Button("Cancel", action: document.cancelEditing).keyboardShortcut(.cancelAction)
        }
        .padding(14)
    }

    private func featureMoveNeighbors(_ move: FeatureMoveDraft) -> [Feature] {
        document.part.package.manifest.features.filter { $0.id != move.featureID }
    }

    private func featureMovePosition(_ index: Int, in neighbors: [Feature], links: [CADID: FeatureReferences.Link]) -> String {
        if neighbors.indices.contains(index) { return "Before \(links[neighbors[index].id]?.title ?? neighbors[index].name)" }
        return neighbors.last.map { "After \(links[$0.id]?.title ?? $0.name)" } ?? "End of History"
    }

    private func featureMoveInspector(_ move: FeatureMoveDraft) -> some View {
        let links = FeatureReferences.links(in: document.part), neighbors = featureMoveNeighbors(move)
        let destinations = move.bounds.allowed.filter { $0 != move.bounds.currentIndex }
        return VStack(alignment: .leading, spacing: 10) {
            Text("Move Feature in History").font(.headline)
            if let feature = links[move.featureID] { Text(feature.title).font(.subheadline.weight(.medium)) }
            LabeledContent("Current position", value: "\(move.bounds.currentIndex + 1) of \(neighbors.count + 1)")
            Picker("Destination", selection: Binding(get: { move.destination }, set: { document.setFeatureMoveDestination($0) })) {
                Text("Choose a position").tag(nil as Int?)
                ForEach(destinations, id: \.self) { Text(featureMovePosition($0, in: neighbors, links: links)).tag(Optional($0)) }
            }.disabled(document.isWorking)
            if let producer = move.bounds.lastProducer.flatMap({ links[$0] }) {
                Label("After required input \(producer.title)", systemImage: "link").font(.caption).foregroundStyle(style.secondary)
            }
            if let dependent = move.bounds.firstDependent.flatMap({ links[$0] }) {
                Label("Before dependent \(dependent.title)", systemImage: "link").font(.caption).foregroundStyle(style.secondary)
            }
            if document.isWorking { ProgressView("Rebuilding history…").controlSize(.small) }
            else if let message = document.error { commandErrorBanner(message) }
            Spacer(minLength: 0)
            InspectorFooter(cancel: document.cancelEditing, primaryTitle: "Preview Move",
                            primaryDisabled: move.destination == nil || document.isWorking, primary: document.previewFeatureMove)
        }.padding(14)
    }

    private func featureInspector(_ feature: Feature) -> some View {
        let part = document.authoringPart
        return VStack(alignment: .leading, spacing: 8) {
            Text(feature.name).font(.headline)
            if let message = part.states[feature.id]?.message {
                Label(message, systemImage: "exclamationmark.link").foregroundStyle(style.count).fixedSize(horizontal: false, vertical: true)
            }
            if case .importSTEP = feature.parameters {} else {
                let blocked = part.states[feature.id]?.title == "Blocked"
                if blocked || document.selectedLocalEdit?.editable != false {
                    Button(blocked ? "Replace Reference" : "Edit Feature", action: document.editSelected)
                        .buttonStyle(.borderedProminent).disabled(document.editing)
                }
                if document.selectedEngraving != nil {
                    Button("Edit Engraving…", systemImage: "character.cursor.ibeam") { document.beginEngraving(edit: true) }
                        .disabled(!document.canStartFeature)
                }
                if document.canRepeatFeature(feature.id) {
                    Button("Repeat Feature…", systemImage: "square.on.square") { document.beginFeatureRepeat(from: feature.id) }
                        .accessibilityIdentifier("repeat-selected-feature")
                }
                if blocked { blockingTrail(for: feature.id) }
                if !blocked && feature.isAngledSketch { Button("Edit Angled Plane", action: document.editAngledPlane).disabled(document.editing) }
                else if !blocked && feature.isMidplaneSketch { Button("Replace Midplane Faces", action: document.replaceSketchMidplane).disabled(document.editing) }
                else if !blocked && feature.isThreeVertexSketch { Button("Edit Plane Vertices", action: document.editVertexPlane).disabled(document.editing) }
                else if !blocked, case .hole(let hole) = feature.parameters, hole.depth == .toFace {
                    HStack {
                        Button("Replace Entry Face", action: document.replaceSelectedFace)
                        Button("Replace End Face", action: document.replaceSelectedHoleEndFace)
                    }.disabled(document.editing)
                } else if !blocked && feature.inputs.contains(where: { if case .face = $0 { true } else { false } }) {
                    Button("Replace Face", action: document.replaceSelectedFace).disabled(document.editing)
                }
            }
            if document.canStartFeature, case .sketch = feature.parameters {
                if document.canDrillSketchPlane(feature.id) {
                    Button("Hole from Sketch Plane…", systemImage: "circle.dotted.circle") {
                        document.beginSketchPlaneHole(from: feature.id)
                    }
                        .accessibilityIdentifier("hole-from-selected-sketch")
                }
                if !document.editing, case .pathNormal? = feature.inputs.first, part.states[feature.id]?.title != "Blocked" {
                    Button("Edit Path Position", action: document.replaceSketchPathPlane)
                }
                if !document.sweepPathSegments(in: feature.id).isEmpty { Button("Sketch Normal to Path", action: document.choosePathPlane) }
            }
            if document.featureInsertion == nil {
                if case .bodyInstance = feature.parameters { makeIndependentButton(for: feature.id) }
                if case .leadScrew = feature.parameters, let screw = feature.outputs.first?.bodyId {
                    matchingNutButton(for: screw)
                    screwDriveButton(for: screw)
                }
                if case .matchingNut = feature.parameters, let nut = feature.outputs.first?.bodyId {
                    screwDriveButton(for: nut)
                }
                if case .bodyInstance = feature.parameters, case .target(let source)? = feature.inputs.first,
                   document.canEditSourceBeforeInstances(source.bodyId) {
                    Button("Edit Source Before Instances…", systemImage: "arrow.turn.down.right") {
                        document.editSourceBeforeInstances(source.bodyId)
                    }
                    .help("Insert model operations on the source so its instances rebuild")
                } else {
                    Button("Insert Before…", systemImage: "arrow.turn.down.right", action: document.beginFeatureInsertion)
                        .disabled(!document.canInsertBeforeSelectedFeature).help("Add a feature at this point in history")
                }
            }
            if part.package.manifest.features.count > 1 {
                Button("Move in History…", systemImage: "arrow.up.arrow.down", action: document.beginFeatureMove)
                    .disabled(document.editing || !document.canMoveSelectedFeature)
            }
            TextField("Feature name", text: $featureName).focused($renameFocus, equals: .feature)
                .onSubmit { guard let accepted = document.renameSelected(featureName) else { return }; featureName = accepted; renameFocus = nil }
                .disabled(document.editing)
            HStack {
                Button(feature.enabled ? "Suppress" : "Unsuppress", action: document.toggleSuppressed)
                Button("Delete", role: .destructive, action: document.deleteSelected)
            }.disabled(document.editing)
            featureParameters(feature)
            if document.canStartFeature, let feedback = part.patternCutDiagnostics[feature.id], let pattern = cutPattern(of: feature.parameters) {
                PatternFeedbackView(feedback: feedback, pattern: pattern, tint: style.count)
            }
            if document.canStartFeature { featureReferences(feature) }
            Divider()
        }
    }

    @ViewBuilder private func blockingTrail(for feature: CADID) -> some View {
        let part = document.authoringPart, path = part.blockingPath(for: feature)
        if let direct = path.first {
            let links = FeatureReferences.links(in: part)
            VStack(alignment: .leading, spacing: 6) {
                Text("Why Blocked").font(.subheadline.weight(.semibold))
                blockingStep(direct, link: links[direct.featureID])
                if path.count > 2 {
                    DisclosureGroup("\(path.count - 2) intermediate \(path.count == 3 ? "step" : "steps")", isExpanded: $showsIntermediateBlockers) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(path.dropFirst().dropLast()), id: \.featureID) { blockingStep($0, link: links[$0.featureID]) }
                        }.padding(.leading, 10)
                    }.font(.caption)
                }
                if let earliest = path.last, path.count > 1 { blockingStep(earliest, link: links[earliest.featureID]) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func blockingStep(_ blocker: BlockingReference, link: FeatureReferences.Link?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(blockingRole(blocker)).foregroundStyle(style.secondary)
            if let link { featureLink(link, showingInNavigator: true) }
            else { Label("Deleted feature", systemImage: "exclamationmark.link").foregroundStyle(style.invalid) }
        }.font(.caption)
    }

    private func blockingRole(_ blocker: BlockingReference) -> String {
        let role: String = switch blocker.field {
        case .profile: "Profile sketch"; case .path: "Path sketch"; case .axis: "Revolve axis"
        case .target: "Target body"; case .tool: "Tool body"; case .edges: "Edge reference"
        case .faces: "Face reference"; case .support: "Support"; default: "Input"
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
                                if let source = input.producer { featureLink(source) }
                                else if input.missingProducer { Label("Deleted feature", systemImage: "exclamationmark.link").foregroundStyle(style.invalid) }
                            }
                        }
                    }
                    if !references.dependents.isEmpty {
                        Text("Used by").fontWeight(.semibold)
                        ForEach(references.dependents) { dep in
                            VStack(alignment: .leading, spacing: 2) {
                                featureLink(dep.feature)
                                Text(dep.roles.joined(separator: " · ")).foregroundStyle(.secondary)
                            }
                        }
                    }
                    if references.inputs.isEmpty && references.dependents.isEmpty { Text("No feature references").foregroundStyle(.secondary) }
                    Button("Trace Dependencies…", systemImage: "point.3.connected.trianglepath.dotted") {
                        document.requestDependencyInspector(.feature(feature.id))
                    }.controlSize(.small)
                }.frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10).padding(.top, 5)
            }
        }.font(.caption)
    }

    private func featureLink(_ feature: FeatureReferences.Link, showingInNavigator: Bool = false) -> some View {
        Button {
            if showingInNavigator,
               let record = document.authoringPart.package.manifest.features.first(where: { $0.id == feature.id }) {
                if !NavigatorFilter(navigatorQuery).matches(record.name, record.parameters.title, feature.state?.title ?? "Pending") {
                    navigatorQuery = ""
                }
                navigatorFocusClear = UUID()
            } else {
                showsFeatureReferences = true
            }
            document.selectFeature(feature.id)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "arrow.turn.down.right").accessibilityHidden(true)
                Text(feature.title).multilineTextAlignment(.leading)
                if let state = feature.state, state != .valid { Text(state.title).foregroundStyle(.secondary) }
            }.fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(.borderless).foregroundStyle(style.linear)
        .help(feature.state?.message ?? "Select \(feature.title)").disabled(!document.canStartFeature)
    }

    private struct FeatureValue: Identifiable {
        enum Value { case text(String), length(Double), angle(Double), count(Int), number(Double) }
        let label: String, value: Value, input: ModelInputError.Field?
        var id: String { label }
        init(_ label: String, _ value: Value, input: ModelInputError.Field? = nil) { self.label = label; self.value = value; self.input = input }
    }

    @ViewBuilder private func featureParameters(_ feature: Feature) -> some View {
        let values = featureValues(feature)
        let draft: ModelCommand? = {
            if isInlineScrubbing, document.command?.id == feature.id { return document.command }
            if !document.editing, case .valid? = document.authoringPart.states[feature.id] { return document.modelDraft(for: feature) }
            return nil
        }()
        if !values.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(values) { row in
                    let (text, color): (String, Color) = {
                        switch row.value {
                        case .text(let t): return (t, .primary)
                        case .length(let l): return (document.unit.formatEditableLength(l), style.linear)
                        case .angle(let a): return ("\(ModelCommand.angleText(a))°", style.count)
                        case .count(let c): return (c.formatted(), style.count)
                        case .number(let n): return (ModelCommand.numberText(n), style.count)
                        }
                    }()
                    LabeledContent(row.label) {
                        if let draft, let field = row.input, let input = document.numericInput(field, for: draft),
                           let value = input.value(in: draft, unit: document.unit), value.isFinite {
                            let display = switch input.kind {
                            case .length: document.unit.formatEditableLength(value)
                            case .angle: "\(ModelCommand.angleText(value))°"
                            case .count: Int(value).formatted()
                            case .number: ModelCommand.numberText(value)
                            }
                            let expression = input.linkedExpression(in: draft, unit: document.unit)
                            HStack(spacing: 4) {
                                if let expression {
                                    Image(systemName: "function").foregroundStyle(style.linear)
                                        .help(expression).accessibilityLabel("Linked expression: \(expression)")
                                }
                                DimensionScrubber(label: row.label, value: value, step: input.step, bounds: input.bounds(at: value),
                                                  color: color, integral: input.kind == .count, displayValue: display,
                                                  activate: { editFeatureValue(feature.id, field: field) },
                                                  endScrub: { finishFeatureScrub(feature.id, field: field) }) { next, gesture in
                                    scrubFeature(feature.id, input: input, value: next, gesture: gesture)
                                }
                                    .inputFeedback(document.inputIssue?.fields.contains(field) == true ? document.inputIssue?.message : nil, tint: style.invalid)
                            }
                        } else if case .sketch = feature.parameters, let field = row.input,
                                  [.planeOffset, .planeAngle, .pathAngle, .pathDistance].contains(field),
                                  !document.editing {
                            Button {
                                if field == .planeAngle { document.editAngledPlane() }
                                else if field == .pathAngle || field == .pathDistance { document.replaceSketchPathPlane() }
                                else { editFeatureValue(feature.id, field: .planeOffset) }
                            } label: {
                                if let formula = feature.expressions.first(where: { $0.field == field })?.formula {
                                    Label(text, systemImage: "function").help(formula.localized())
                                } else { Text(text) }
                            }.buttonStyle(.borderless).monospacedDigit().foregroundStyle(color).accessibilityLabel("Edit \(row.label.lowercased()), \(text)")
                        } else {
                            Text(text).monospacedDigit().foregroundStyle(contrast == .increased ? Color.primary : color)
                        }
                    }
                }
            }.font(.caption)
        }
    }

    private func editFeatureValue(_ feature: CADID, field: ModelInputError.Field) {
        guard document.selectedFeature == feature, !document.editing else { return }
        modelFocus = ModelFocus(feature: feature, field: field); document.editSelected()
    }

    private func scrubFeature(_ feature: CADID, input: ModelNumericInput, value: Double, gesture: UUID?) {
        guard document.selectedFeature == feature else { return }
        if document.command == nil {
            guard !document.editing else { return }
            inlineScrub = feature; document.editSelected()
            if document.command?.id != feature { inlineScrub = nil }
        }
        guard inlineScrub == feature, document.command?.id == feature else { return }
        document.scrubCommand(input, to: value, gesture: gesture)
    }

    private func finishFeatureScrub(_ feature: CADID, field: ModelInputError.Field) {
        guard inlineScrub == feature, document.command?.id == feature else { return }
        modelFocus = ModelFocus(feature: feature, field: field); inlineScrub = nil
    }

    private func featureValues(_ feature: Feature) -> [FeatureValue] {
        func t(_ l: String, _ v: String) -> FeatureValue { .init(l, .text(v)) }
        func len(_ l: String, _ v: Double, _ f: ModelInputError.Field? = nil) -> FeatureValue { .init(l, .length(v), input: f) }
        func ang(_ l: String, _ v: Double, _ f: ModelInputError.Field? = nil) -> FeatureValue { .init(l, .angle(v), input: f) }
        func cnt(_ l: String, _ v: Int, _ f: ModelInputError.Field? = nil) -> FeatureValue { .init(l, .count(v), input: f) }
        func num(_ l: String, _ v: Double, _ f: ModelInputError.Field? = nil) -> FeatureValue { .init(l, .number(v), input: f) }
        let features = document.authoringPart.package.manifest.features
        switch feature.parameters {
        case .extrude(let e):
            let depth: [FeatureValue] = switch e.extent {
            case .distance:
                e.reverseDistance.map { [len("Forward Depth", e.distance, .amount), len("Reverse Depth", $0, .reverseDistance)] }
                    ?? [len("Distance", e.distance, .amount)]
            case .throughAll: [t("Depth", e.extent.title)]
            case .toFace:
                [t("Extent", e.extent.title), t("End Face", document.sweepEndFaceLabel(feature.inputs.last, before: feature.id)),
                 t("Face Coverage", e.requiresEndFaceCoverage ? "Required" : "Support Plane")]
            }
            return thinWallValues(e.thinWallThickness, placement: e.thinWallPlacement) + profileGeometryValues(e.profileCurveIDs, region: e.profileRegion)
                + (e.startOffset.map { [len("Start Offset", $0, .startOffset)] } ?? []) + depth
                + (e.endOffset.map { [len("End Offset", $0, .endOffset)] } ?? [])
                + (e.draftAngle.map { [ang("Draft Angle", $0, .extrudeDraftAngle)] } ?? [])
                + [t("Direction", e.direction.title(for: e.extent)), t("Result", e.mode.title)] + profileScopeValues(feature) + patternValues(e.pattern)
        case .revolve(let r):
            let axis = if r.axis == .referenceEdge, case .edge(let body, let key)? = feature.inputs.last {
                document.revolveAxisEdgeLabel(.init(body: body, key: key))
            } else { ModelCommand.RevolveAxisSource(r.axis).rawValue }
            let dir = ModelCommand.RevolveDirection(r)
            var sweep = [t("Axis", axis), t("Direction", dir.rawValue), ang(dir.angleLabel, r.angle, .amount)]
            if let reverse = r.reverseAngle {
                sweep.append(ang("Reverse Angle", reverse, .reverseAngle))
                if let limits = try? RevolveParameters.angularLimits(angle: r.angle, symmetric: r.symmetric, reverseAngle: reverse) {
                    sweep.append(ang("Total Angle", abs(limits.end - limits.start)))
                }
            }
            return thinWallValues(r.thinWallThickness, placement: r.thinWallPlacement) + profileGeometryValues(r.profileCurveIDs, region: r.profileRegion)
                + sweep + [t("Result", r.mode.title)] + profileScopeValues(feature) + patternValues(r.pattern)
        case .repeatFeature(let r):
            let sourceName = feature.repeatSourceID.flatMap { id in features.first(where: { $0.id == id })?.name }
            let countField: ModelInputError.Field = r.arrangement == .linearX ? .columns : r.arrangement == .linearY ? .rows : .instances
            let base = [t("Source Feature", sourceName ?? "Source unavailable"), t("Operation", r.mode.repeatTitle),
                        t("Arrangement", r.arrangement.repeatTitle), cnt("Count", r.count, countField)]
            if r.arrangement == .circular {
                return base + [len("Center X", r.center.x, .patternCenterX), len("Center Y", r.center.y, .patternCenterY), ang("Sweep", r.sweep, .sweep)]
            }
            return base + [len("Spacing", r.spacing, r.arrangement == .linearX ? .columnSpacing : .rowSpacing), ang("Grid Angle", r.gridAngle, .gridAngle)]
        case .hole(let h):
            var v = (h.preset.map { [t("Hole Size Preset", $0.label)] } ?? []) + [len("Diameter", h.diameter, .diameter)]
            if let dir = h.sketchDirection {
                v += [t("Placement", "Sketch Plane"), t("Direction", dir == .normal ? "Plane Normal" : "Reverse"), cnt("Stock Bodies", feature.holeTargets.count)]
            } else if h.multipleTargets { v.append(cnt("Additional Stock", feature.holeTargets.dropFirst().count)) }
            if let centers = h.sketchCenters {
                let layout = if case .profile(let id)? = feature.inputs.last { features.first { $0.id == id }?.name ?? "Missing sketch" } else { "Missing sketch" }
                v += [t("Layout Sketch", layout), cnt("Selected centers", centers.count)]
            } else if let pitch = h.pitchCircle {
                v += [len("Pitch Diameter", pitch.diameter, .pitchDiameter), ang("Seed Angle", pitch.seedAngle, .seedAngle)]
            } else { v += [len("Center X", h.center.x, .centerX), len("Center Y", h.center.y, .centerY)] }
            switch h.depth {
            case .blind(let d):
                v.append(len(h.drillPointAngle == nil ? "Blind depth" : "Cylindrical depth", d, .blindDepth))
                if let a = h.drillPointAngle, let total = h.totalBlindDepth { v += [ang("Drill point angle", a, .drillPointAngle), len("Total depth to tip", total)] }
            case .throughAll: v.append(t("Depth", "Through All"))
            case .toFace:
                v += [t("Depth", "To Face"), t("End Face", document.sweepEndFaceLabel(feature.inputs.dropFirst(2).first, before: feature.id))]
                if let o = h.endOffset { v.append(len("End Offset", o, .endOffset)) }
            }
            switch h.entrance {
            case .standard: v.append(t("Entrance", "Standard"))
            case .counterbore(let d, let depth): v += [t("Entrance", "Counterbore"), len("Entrance diameter", d, .entranceDiameter), len("Counterbore depth", depth, .entranceDepth)]
            case .countersink(let d, let a): v += [t("Entrance", "Countersink"), len("Entrance diameter", d, .entranceDiameter), ang("Included angle", a, .entranceAngle)]
            }
            if !h.omittedPositions.isEmpty { v.append(cnt("Omitted positions", h.pattern?.holePositions.filter(h.omittedPositions.contains).count ?? 0)) }
            return v + patternValues(h.pattern)
        case .fillet(let r): return [len("Radius", r, .amount)]
        case .cornerFillet, .variableFillet:
            return InlineSolidDimension.fields(of: feature.parameters).map { f, title, val in
                if case .filletMiddlePercent = f { num(title, val, f) } else if case .filletStationPercent = f { num(title, val, f) } else { len(title, val, f) }
            }
        case .chamfer(let d): return [len("Distance", d, .amount)]
        case .twoDistanceChamfer(let c): return referenceChamferValues(feature, method: .twoDistances, distance: c.distance) + [len("Other Distance", c.otherDistance, .otherChamferDistance)]
        case .distanceAngleChamfer(let c): return referenceChamferValues(feature, method: .distanceAngle, distance: c.distance) + [ang("Bevel Angle", c.angle, .chamferAngle)]
        case .transform(let p), .bodyInstance(let p):
            if let a = p.faceAlignment {
                let c = a.referenceKind == .circularEdge, mode: ModelCommand.TransformMode = c ? .circularEdges : .faces
                let none = c ? "Unavailable edge" : "Unavailable face"
                return [t("Mode", mode.rawValue),
                        t(ModelCommand.AlignmentRole.moving.title(for: mode), feature.inputs.dropFirst().first.map(document.alignmentReferenceLabel) ?? none),
                        t(ModelCommand.AlignmentRole.fixed.title(for: mode), feature.inputs.dropFirst(2).first.map(document.alignmentReferenceLabel) ?? none),
                        t(c ? "Axis Directions" : "Face Normals", a.normalRelation.label),
                        len(c ? "Axial Offset" : "Gap", a.gap, .alignmentGap), ang("Twist", a.twist, .alignmentTwist)]
            }
            let axes = ["X", "Y", "Z"]
            let pivot: [FeatureValue] = if case .custom(let pt)? = p.pivot { axes.enumerated().map { len("Pivot \($1)", pt[$0], .pivot($0)) } } else { [] }
            return [t("Rotation Pivot", ModelCommand.TransformPivot(p.pivot).rawValue)] + pivot
                + axes.enumerated().map { len("Move \($1)", p.translation[$0], .translation($0)) }
                + axes.enumerated().map { ang("Rotate \($1)", p.rotation[$0], .rotation($0)) }
        case .fittedPart(let p):
            return [t("Shape", p.kind.title), len("Clearance", p.clearance, .fitClearance), len("Wall Thickness", p.thickness, .amount), t("Position", p.followsSource ? "Follows Source" : "Fixed")]
        case .bodyScale(let p):
            let pivot: [FeatureValue] = if case .custom(let pt)? = p.pivot { ["X", "Y", "Z"].enumerated().map { len("Pivot \($1)", pt[$0], .pivot($0)) } } else { [] }
            return [num("Scale Factor", p.factor, .amount), t("Scale Pivot", ModelCommand.TransformPivot(p.pivot).rawValue)] + pivot
        case .pointPattern(let p):
            let centers = document.pointPatternChoices(in: feature.inputs.dropFirst().first?.producer)
            let seed = centers.firstIndex { $0.id == p.centers.first }.map { "\(centers[$0].curve.kind.rawValue.capitalized) \($0 + 1)" }
            return [t("Result", p.result == .newBody ? "New Bodies" : p.result.title), t("Seed Reference", seed ?? "Missing center"),
                    cnt("Copies", p.centers.count - 1), t("Orientation", "Keep Orientation")]
        case .pathPattern(let p):
            let sketch = feature.inputs.dropFirst().first?.producer, curves = document.pathPatternCurves(in: sketch)
            let curve = curves.firstIndex { $0.id == p.entity }.map { "Curve \($0 + 1) · \(curves[$0].curve.kind.rawValue.capitalized)" }
            let skipped = p.omittedInstances.filter { $0 <= p.count }.sorted()
            var v = [t("Result", p.result == .newBody ? "New Bodies" : p.result.title), t(p.continuation.isEmpty ? "Path" : "First Curve", curve ?? "Unavailable curve"),
                     cnt("Instances", p.count, .instances), cnt("Copies", p.count - skipped.count - 1),
                     t("Direction", p.reverse ? "Reverse" : "Forward"), t("Orientation", p.keepOrientation ? "Keep Orientation" : "Follow Tangent")]
            if !p.continuation.isEmpty { v.append(cnt("Connected Curves", p.continuation.count + 1)) }
            if let pitch = p.pitch { v.append(len(p.endPitch == nil ? "Pitch" : "Start Pitch", pitch, .pathDistance)) }
            if let end = p.endPitch { v.append(len("End Pitch", end, .pathEndPitch)) }
            if let sketch, let draft = document.authoringPart.sketches[sketch]?.solution.sketch, let m = try? PathPatternMetrics(p, in: draft) {
                v += [len("Path Length", m.length)] + (p.endPitch != nil ? [len("Travel", m.travel)] : [])
                    + [p.pitch != nil ? len(m.remainingLabel, m.remaining) : len("Spacing on Path", m.spacing)]
            }
            if !skipped.isEmpty { v.append(t("Omitted", skipped.map(String.init).joined(separator: ", "))) }
            return v
        case .bodyPattern(let p):
            let plane = p.plane?.rawValue ?? feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable face"
            return [t("Result", p.result == .newBody ? "New Bodies" : p.result.title), t("Plane", plane)]
                + (p.keepOrientation ? [t("Orientation", "Keep parallel")] : [])
                + (p.omittedPositions.isEmpty ? [] : [t("Omitted", "\(p.pattern.holePositions.filter(p.omittedPositions.contains).count)")])
                + patternValues(p.pattern, axes: p.plane?.planeAxisLabels ?? ("X", "Y"), axialStep: p.axialStep)
        case .bodyMirror, .bodySplit:
            guard let offset = feature.parameters.solidPlaneCommand?.offset else { return [] }
            let result = if case .bodyMirror(let p) = feature.parameters { p.result.title } else if case .bodySplit(let p) = feature.parameters { p.result.title } else { "" }
            return [t("Result", result), t("Plane", feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable plane"), len("Plane offset", offset, .amount)]
        case .shell(let p):
            if let method = p.method {
                let openings = feature.inputs.dropFirst().dropLast(p.wallThicknesses?.count ?? 0).compactMap { input -> String? in
                    guard case .face(let owner, let key) = input else { return nil }; return document.shellOpeningLabel(key, on: owner)
                }
                let name = method.isThickening ? "Thicken Face" : method == .roundedOutward ? "General Offset · Round" : "General Offset"
                let dir = ModelCommand.ShellDirection(method)
                let base = [t("Method", name), t("Direction", dir.rawValue), t(method.isThickening ? "Surface" : "Openings", method.isSealed ? "Sealed" : openings.joined(separator: ", "))]
                if let out = p.outwardThickness { return base + [len("Inward Thickness", p.thickness, .amount), len("Outward Thickness", out, .outwardThickness), len("Total Thickness", p.thickness + out)] }
                var values = base + [len(dir == .symmetric ? "Total Thickness" : "Wall Thickness", p.thickness, .amount)]
                if let walls = p.wallThicknesses {
                    for (i, input) in feature.inputs.suffix(walls.count).enumerated() {
                        if case .face(let v, let key) = input {
                            values.append(len(document.shellOpeningLabel(key, on: v), walls[i], .shellWall(i)))
                        }
                    }
                }
                return values
            }
            let opening = if case .face(let v, let k)? = feature.inputs.dropFirst().first { document.shellOpeningLabel(k, on: v) } else { "Unavailable opening" }
            var v = [t("Opening", opening), len(p.floorThickness == nil ? "Wall & Floor Thickness" : "Wall Thickness", p.thickness, .amount)]
            if let floor = p.floorThickness { v.append(len("Floor Thickness", floor, .floorThickness)) }
            if let r = p.rim {
                v += [t("Rim", r.kind == .lip ? "Lip" : "Groove"), len("Lip width", r.width, .rimWidth),
                      len("Lip height", r.height, .rimHeight)]
                if r.kind == .groove {
                    v += [len("Side clearance", r.clearance, .rimClearance), len("End clearance", r.endClearance, .rimEndClearance),
                          len("Groove width", r.span), len("Groove depth", r.extent)]
                }
            }
            if let m = p.mounts {
                v += [cnt("Mounting bosses", m.columns * m.rows)] + (m.columns > 1 ? [len("X pitch", m.pitchX, .columnSpacing)] : [])
                    + (m.rows > 1 ? [len("Y pitch", m.pitchY, .rowSpacing)] : []) + [len("Boss height", m.height)]
                    + (m.pilotDepth > 0 ? [len("Pilot depth", m.pilotDepth)] : [])
            }
            return v
        case .draft(let p):
            return [t(p.partingDepth == nil ? "Neutral face" : "Depth reference", feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable face"),
                    cnt("Walls", max(0, feature.inputs.count - 2)), ang("Draft angle", p.angle, .amount)]
                + (p.partingDepth.map { [len("Parting depth", $0, .startOffset)] } ?? [])
        case .thread(let p):
            return [t("Thread Size", p.size?.label ?? "Custom"), len("Nominal Diameter", p.nominalDiameter, p.size == nil ? .threadDiameter : nil),
                    len("Pitch", p.pitch, p.size == nil ? .threadPitch : nil), t("Hand", p.hand == .right ? "Right Hand" : "Left Hand"),
                    t("Entry Profile", p.usesAdvancedGeometry ? "Relieved" : "Legacy"), len("Threaded Length", p.length, .threadLength)]
                + (p.usesAdvancedGeometry ? [len("Start Offset", p.startOffset ?? 0, .threadStartOffset)] : [])
        case .leadScrew(let p): return leadScrewValues(p, editable: true) + [len("Shaft Length", p.length, .threadLength)]
        case .spurGear(let p):
            var v = [t("Gear Type", p.isInternal ? "Internal" : "External"), t("Tooth Style", p.toothStyle),
                     cnt(p.wormStarts != nil ? "Diameter Factor" : "Teeth", p.teeth, .gearTeeth),
                     len("Module", p.module, .gearModule), len(p.wormStarts != nil ? "Length" : "Face Width", p.faceWidth, .amount)]
            if let starts = p.wormStarts { v += [cnt("Starts", abs(starts)), len("Lead", .pi * p.module * Double(abs(starts)))] }
            else if let mate = p.bevelMateTeeth, let apex = p.apexDistance { v += [cnt("Mate Teeth", mate), ang("Spiral Angle", p.helixAngle, .gearHelix), len("Apex Distance", apex)] }
            else { v.append(ang("Helix Angle", p.helixAngle, .gearHelix)) }
            if p.herringbone { v.append(ang("Center Twist", p.centerTwist)) }
            if p.herringbone || p.helixAngle != 0 { v.append(ang("Face Twist", p.faceTwist)) }
            if let rim = p.rimThickness { v.append(len("Rim Thickness", rim, .gearRim)) } else {
                v.append(len("Bore Diameter", p.boreDiameter, .gearBore))
                if let s = p.spokes {
                    v += [cnt("Spokes", s.count, .gearSpokeCount), len("Spoke Width", s.width, .gearSpokeWidth),
                          len("Window Inner Diameter", s.innerDiameter, .gearSpokeInner), len("Window Outer Diameter", s.outerDiameter, .gearSpokeOuter),
                          len("Corner Radius", s.cornerRadius, .gearSpokeRadius), ang("Spoke Angle", s.angle, .gearSpokeAngle)]
                }
                if let h = p.hub {
                    v += [len("Hub Diameter", h.diameter, .gearHubDiameter), len("Start Extension", h.start, .gearHubStart),
                          len("End Extension", h.end, .gearHubEnd), len("Overall Width", p.overallWidth)]
                }
                if let k = p.keyway { v += [len("Keyway Width", k.width, .gearKeyWidth), len("Keyway Depth", k.depth, .gearKeyDepth), ang("Keyway Angle", k.angle, .gearKeyAngle)] }
                if !p.crossAxis { v += [num("Profile Shift", p.profileShift, .gearProfileShift), len("Shift Distance", p.profileShiftDistance)] }
            }
            return v + [len("Tooth Thinning", p.toothThinning, .gearThinning), ang("Phase", p.phase, .gearPhase), ang("Pressure Angle", p.pressureAngleRadians, .gearPressure),
                        len("Base Pitch", p.basePitch), len("Pitch Diameter", p.pitchDiameter), len("Pitch Tooth Thickness", p.pitchToothThickness),
                        len("Outside Diameter", p.outsideDiameter), len("Root Diameter", p.rootDiameter)] + (p.isInternal ? [len("Tip Diameter", p.tipDiameter)] : [])
        case .gearRack(let p):
            return [t("Tooth Style", p.toothStyle), cnt("Teeth", p.teeth, .gearTeeth), len("Module", p.module, .gearModule), len("Face Width", p.faceWidth, .amount),
                    ang("Helix Angle", p.helixAngle, .gearHelix), len(p.shiftLabel, p.spanShift), len("Base Thickness", p.baseThickness, .rackBase),
                    len("Tooth Thinning", p.toothThinning, .gearThinning), len("Travel", p.travel, .rackTravel), ang("Pressure Angle", p.pressureAngleRadians, .gearPressure),
                    len("Left Extension", p.leftExtension, .rackLeftExtension), len("Right Extension", p.rightExtension, .rackRightExtension),
                    len("Circular Pitch", p.circularPitch), len("Base Pitch", p.basePitch), len("Pitch Tooth Thickness", p.pitchToothThickness),
                    len("Toothed Length", p.toothedLength), len("Overall Length", p.length), len("Left End X", p.leftEnd), len("Right End X", p.rightEnd), len("Overall Height", p.overallHeight)]
        case .spatial(.path(let p)): return [t("Stations", String(p.stations.count)), t("Interpolation", p.smooth ? "Smooth" : "Linear")]
        case .spatial(let p): return [t("Shape", p.title)]
        case .helicalCoil(let p):
            let s = ModelCommand.CoilSection(p), hollow = p.wallThickness != nil, tapered = p.endMeanDiameter != nil
            return [t("Section", s.rawValue), t("Diameter Mode", tapered ? "Tapered" : "Cylindrical"),
                    len(tapered ? "Start Mean Diameter" : "Mean Diameter", p.meanDiameter, .coilDiameter)]
                + (p.endMeanDiameter.map { [len("End Mean Diameter", $0, .coilEndDiameter)] } ?? []) + [len(s.sizeLabel, p.wireDiameter, .coilWire)]
                + (p.stripThickness.map { [len("Strip Thickness", $0, .coilStripThickness)] } ?? [])
                + (p.wallThickness.flatMap { w in p.tubeInnerDiameter.map { [len("Wall Thickness", w, .coilWall), len("Tube Inner Diameter", $0)] } } ?? [])
                + (p.endPitch.map { [len("Start Pitch", p.pitch, .coilPitch), len("End Pitch", $0, .coilEndPitch), len("Average Pitch", p.averagePitch)] }
                   ?? [len("Pitch", p.pitch, .coilPitch)])
                + [num("Turns", p.turns, .coilTurns), t("Hand", p.hand.title), ang("Phase", p.phase, .coilPhase),
                   len(tapered ? "Inner Diameter Limit" : hollow ? "Coil Inner Diameter" : "Inner Diameter", p.innerDiameter),
                   len(tapered ? "Outer Diameter Limit" : hollow ? "Coil Outer Diameter" : "Outer Diameter", p.outerDiameter),
                   len("Rise", p.rise), len("Overall Height", p.overallHeight), len(s.lengthLabel, p.wireLength)]
        case .sheetMetal(let p):
            return [t("Form", p.flat ? "Flat" : "Folded"), len("Thickness", p.thickness, .amount), len("Width", p.width), len("Default Radius", p.insideRadius),
                    t("Bends", String(p.bendCount)), t("Punches", String(p.punchCount)), len("Flat Length", p.flatLength), len("Flat Width", p.blankWidth)]
        case .socketHeadFastener(let p):
            let seat: [FeatureValue] = p.seatAlignment.map { s in
                [t("Seat Rim", feature.inputs.first.map(document.alignmentReferenceLabel) ?? "Unavailable rim"),
                 len("Axial Offset", s.gap, .alignmentGap), ang("Rotation", s.twist, .alignmentTwist), t("Flipped", s.normalRelation == .same ? "Yes" : "No")]
            } ?? []
            return [t("Fastener Size", p.size.label), len("Length Below Head", p.length, .amount), len("Shaft Diameter", p.size.nominalDiameter),
                    len("Head Diameter", p.size.socketHead.diameter), len("Head Height", p.size.socketHead.height),
                    len("Hex Across Flats", p.size.socketHead.socketAcrossFlats), len("Socket Depth", p.size.socketHead.socketDepth)] + seat
        case .matchingNut(let p):
            let screw = if case .target(let v)? = feature.inputs.first, let s = document.leadScrewParameters(for: v) { leadScrewValues(s, editable: false) } else { [FeatureValue]() }
            return [len("Nut Length", p.length, .threadLength), len("Radial Clearance", p.radialClearance, .nutClearance)] + screw
        case .sketch(let s):
            return [len("Plane offset", s.planeOffset, .planeOffset)] + (s.planeAngle.map { [ang("Plane angle", $0, .planeAngle)] } ?? [])
                + (s.pathAngle.map { [ang("Path angle", $0, .pathAngle)] } ?? []) + (s.pathDistance.map { [len("Path distance", $0, .pathDistance)] } ?? [])
        case .loft, .hollowLoft, .loftOnBody:
            let sections = feature.inputs.count { if case .profile = $0 { return true }; return false }
            let guide: [FeatureValue] = if case .featureSource? = feature.inputs.last { [t("Guide rail", "Cubic spline")] } else { [] }
            return [t("Result", (feature.parameters.loftMode ?? .newBody).title), cnt("Sections", sections)] + guide
                + (feature.parameters.loftWallThickness.map { [len("Section wall thickness", $0, .amount)] } ?? [])
        case .sweep(let p):
            var v = [t("Result", p.mode.title), cnt("Path segments", p.pathEntityIds.count)]
            if case .profile(let id)? = feature.inputs.first {
                if let sec = document.sweepSectionProfile(for: id) { v.insert(t("Cross Section", sec.summary(unit: document.unit)), at: 0) }
                if case .profile(let path)? = feature.inputs.dropFirst().first, document.sweepPathIsClosed(section: id, path: path, entities: p.pathEntityIds, closesAtStation: p.closesAtStation) {
                    v.append(t("Path", "Closed loop"))
                } else if p.closesAtStation { v.append(t("Path", "Closed loop · Needs repair")) }
            }
            if let wall = p.wallThickness {
                v += [t("Wall Side", p.wallPlacement.rawValue.capitalized), len("Wall Thickness", wall, .amount), len("Inward Offset", p.inwardThickness), len("Outward Offset", p.outwardThickness)]
            }
            return v
        case .boolean(let op, let keep, let partition):
            return [t("Operation", op.title), t("Method", partition ? "Cell Partition" : "Automatic"), t("Keep Tools", keep ? "On" : "Off")]
        case .localFace(let p):
            if let r = p.relief { return [len("Relief", r.depth)] }
            if let d = p.diameter { return [len("Diameter", d)] }
            if let tilt = p.tilt { return [ang("Tilt", tilt.angle), ang("Heading", tilt.heading), len("Pivot offset", tilt.pivotOffset)] }
            if p.operation == .remove { return [t("Faces removed", String(feature.inputs.count - 1))] }
            if p.operation == .replace { return [len("Plane offset", p.distance ?? 0)] }
            return p.distance.map { [len("Face offset", $0)] } ?? [t("Repair", "Through-hole")]
        case .importSTEP: return []
        }
    }

    private func referenceChamferValues(_ feature: Feature, method: ModelCommand.ChamferMethod, distance: Double) -> [FeatureValue] {
        [.init("Method", .text(method.rawValue)),
         .init("Reference Face", .text(feature.inputs.dropFirst().first.map(document.modelPlaneLabel) ?? "Unavailable face")),
         .init("Reference Distance", .length(distance), input: .amount)]
    }

    private func thinWallValues(_ thickness: Double?, placement: ThinWallPlacement) -> [FeatureValue] {
        guard let thickness else { return [] }
        return [.init("Cross Section", .text("Thin Wall")), .init("Wall Side", .text(placement.rawValue.capitalized)),
                .init("Wall Thickness", .length(thickness), input: .thinWallThickness)]
    }

    private func profileGeometryValues(_ ids: [CADID]?, region: SketchRegionReference?) -> [FeatureValue] {
        if region != nil { return [.init("Profile Geometry", .text("Selected region"))] }
        return ids.map { [.init("Profile Geometry", .text($0.count == 1 ? "1 selected curve" : "\($0.count) selected curves"))] } ?? []
    }

    private func patternValues(_ pattern: CutPattern?, axes: (String, String) = ("X", "Y"), axialStep: Double? = nil) -> [FeatureValue] {
        switch pattern {
        case .rectangular(let g):
            var v: [FeatureValue] = [.init("Pattern", .text("Rectangular")), .init("Columns", .count(g.columns), input: .columns),
                                     .init("Rows", .count(g.rows), input: .rows)]
            if g.columns > 1 { v.append(.init("Column spacing", .length(g.columnSpacing), input: .columnSpacing)) }
            if g.rows > 1 { v.append(.init("Row spacing", .length(g.rowSpacing), input: .rowSpacing)) }
            v.append(.init("Grid Angle", .angle(g.angle), input: .gridAngle))
            return v
        case .circular(let c):
            var values: [FeatureValue] = [
                .init("Pattern", .text(axialStep == nil ? "Circular" : "Helical")),
                .init("Instances", .count(c.count), input: .instances),
                .init("Pattern center \(axes.0)", .length(c.center.x), input: .patternCenterX),
                .init("Pattern center \(axes.1)", .length(c.center.y), input: .patternCenterY),
                .init(axialStep == nil ? "Sweep" : "Angle per Step", .angle(c.sweep), input: .sweep)
            ]
            if let axialStep { values.append(.init("Axial Step", .length(axialStep), input: .axialStep)) }
            return values
        case nil: return []
        }
    }

    private func profileScopeValues(_ feature: Feature) -> [FeatureValue] {
        if feature.isScopedProfileJoin {
            return [.init("Bodies Absorbed", .count(feature.profileJoinTargets.dropFirst().count))]
        }
        if feature.isScopedProfileCut { return [.init("Target Bodies", .count(feature.profileCutTargets.count))] }
        return []
    }

    private func cutPattern(of parameters: Feature.Parameters) -> CutPattern? {
        switch parameters {
        case .hole(let h): h.pattern; case .extrude(let e): e.pattern; case .revolve(let r): r.pattern; default: nil
        }
    }

    private func bodyInspector(_ body: EvaluatedBody) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if let target = bodyRenameTarget, target.id == body.id {
                let name = Binding(get: { bodyRename.text(for: target) }, set: { if target == bodyRenameTarget { bodyRename.update(target, text: $0) } })
                HStack {
                    Image(systemName: "cube.fill").foregroundStyle(style.linear).accessibilityHidden(true)
                    TextField("Body name", text: name)
                        .accessibilityLabel("Selected body name")
                        .font(.title3.weight(.semibold)).textFieldStyle(.plain)
                        .focused($renameFocus, equals: .body)
                        .help("Edit the name and press Return to rename this body")
                        .onSubmit { renameBody(target) }
                    let changed = name.wrappedValue != target.name
                    Button {
                        if changed { renameBody(target) } else { renameFocus = .body }
                    } label: {
                        Image(systemName: changed ? "checkmark.circle.fill" : "pencil")
                            .frame(width: 24, height: 24).contentShape(Rectangle())
                    }.buttonStyle(.plain).foregroundStyle(style.linear)
                        .accessibilityLabel(changed ? "Apply Name" : "Rename")
                        .help(changed ? "Apply Name" : "Rename")
                }.id(body.id).disabled(document.editing)
            } else {
                Label("Selected body", systemImage: "cube.fill").font(.headline).foregroundStyle(style.linear)
                    .accessibilityAddTraits(.isHeader)
            }
            if document.canStartFeature {
                if !document.editing, let gear = document.part.package.manifest.features.first(where: {
                    if case .spurGear = $0.parameters { return $0.outputs.contains { $0.bodyId == body.id } }
                    return false
                }) {
                    Button("Edit Gear", systemImage: "gearshape") {
                        document.selectFeature(gear.id)
                        document.editSelected()
                    }.buttonStyle(WorkspaceActionStyle(style: style))
                }
                let links = FeatureReferences.links(in: document.authoringPart)
                if let feature = links[body.version.featureId] {
                    HStack(spacing: 6) {
                        Text("Latest feature").foregroundStyle(.secondary)
                        featureLink(feature)
                    }.font(.caption)
                }
                if let source = document.linkedSource(of: body.id), let feature = links[source.featureId] {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Linked source").foregroundStyle(.secondary)
                        featureLink(feature)
                    }.font(.caption)
                }
            }
            Divider()
            BodyFinishInspector(document: document, bodyID: body.id).id(body.id)
            Divider()
            subshapeSelection(body, kind: subshape)
            HStack {
                Button("Measure", systemImage: "ruler", action: document.measure).disabled(document.editing)
                Button("Isolate", systemImage: "viewfinder", action: document.isolateSelection)
                    .disabled(!document.canIsolateSelection).help("Isolate Selection")
            }
            Button("Shop Drawing…", systemImage: "doc.richtext", action: openShopDrawing)
                .disabled(!document.canShowShopDrawing)
            if document.canStartFeature, !document.editing, let authored = document.part.versions[body.version] {
                RecognitionPanel(document: document, solid: authored)
            }
            Menu("More Body Tools", systemImage: "ellipsis.circle") {
                Button("Trace Dependencies…", systemImage: "point.3.connected.trianglepath.dotted") {
                    document.requestDependencyInspector(.body(body.id))
                }
                Button("Create Linked Instance…", systemImage: "link") { document.beginCommand(.bodyInstance) }
                    .disabled(!document.canBegin(.bodyInstance))
                Button("Build Fitted Part…", systemImage: "shippingbox") { document.beginCommand(.fittedPart) }
                    .disabled(!document.canBegin(.fittedPart))
            }.fixedSize()
            if let instance = document.linkedInstanceFeatureID(for: body.id) { makeIndependentButton(for: instance) }
            if document.leadScrewParameters(for: body.version) != nil { matchingNutButton(for: body.id) }
            screwDriveButton(for: body.id)
            if document.canEditSourceBeforeInstances(body.id) {
                Button("Edit Source Before Instances…", systemImage: "arrow.turn.down.right") {
                    document.editSourceBeforeInstances(body.id)
                }
            }
        }
    }

    private func makeIndependentButton(for instance: CADID) -> some View {
        Button("Make Independent…", systemImage: "square.on.square") { document.beginMakeInstanceIndependent(instance) }
            .disabled(!document.canMakeInstanceIndependent(instance))
            .help("Give this linked instance its own editable feature history")
    }

    private func matchingNutButton(for screw: CADID) -> some View {
        Button("Create Matching Nut…", systemImage: "nut") { document.beginMatchingNut(from: screw) }
            .disabled(!document.canBeginMatchingNut(from: screw))
            .help("Build a linked nut from this screw’s thread dimensions")
    }

    @ViewBuilder private func screwDriveButton(for body: CADID) -> some View {
        if document.canOpenScrewDrive(for: body) {
            let existing = document.screwDrive(for: body) != nil
            Button(existing ? "Edit Screw Drive…" : "Create Screw Drive…", systemImage: "link") {
                document.beginScrewDrive(for: body)
            }.help(existing ? "Adjust how the linked screw and nut are positioned" : "Connect the lead screw and matching nut for motion")
        }
    }

    private func leadScrewValues(_ screw: LeadScrewParameters, editable: Bool) -> [FeatureValue] {
        [.init("Thread Profile", .text(screw.family.title)),
         .init("Hand", .text(screw.hand.title)),
         .init("Nominal Diameter", .length(screw.nominalDiameter), input: editable ? .threadDiameter : nil),
         .init("Pitch", .length(screw.pitch), input: editable ? .threadPitch : nil),
         .init("Starts", .count(screw.starts), input: editable ? .leadStarts : nil),
         .init("Lead", .length(screw.lead))]
    }

    private var bodyRenameTarget: BodyRenameDraft.Target? {
        guard let id = document.selectedBody, let name = document.selectedBodyName else { return nil }
        return .init(id: id, name: name)
    }

    private func renameBody(_ target: BodyRenameDraft.Target) {
        guard let name = bodyRename.submission(for: target, selected: bodyRenameTarget),
              let accepted = document.renameBody(target.id, to: name) else { return }
        bodyRename.update(target, text: accepted); renameFocus = nil
    }

    private func measurementInspector(_ mode: MeasurementMode) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Measure", systemImage: "ruler").font(.headline)
                    enumPicker("Measure", selection: Binding(get: { mode }, set: { document.setMeasurementMode($0) }))
                    if mode == .diameter {
                        enumPicker("Pick", selection: Binding(get: { document.diameterSource }, set: { document.setDiameterSource($0) })).pickerStyle(.segmented)
                    }
                    if mode == .distance {
                        enumPicker("Distance between", selection: Binding(get: { document.distanceSource }, set: { document.setDistanceSource($0) }))
                    }
                    if document.measuresSketchPoints { sketchPointMeasurementPickers }
                    if mode == .angle {
                        enumPicker("Pick", selection: Binding(get: { document.angleSource }, set: { document.setAngleSource($0) })).pickerStyle(.segmented)
                    }
                    if mode == .massProperties { massPropertiesScopeControls }
                    if mode == .clearance {
                        let names = document.bodyDisplayNames
                        ForEach(ClearanceBodyPair.Role.allCases, id: \.self) { role in
                            let other = document.clearanceBodies[role == .first ? .second : .first]
                            Picker(role.rawValue, selection: Binding(get: { document.clearanceBodies[role] }, set: { document.setClearanceBody($0, for: role) })) {
                                Text("Select a body").tag(nil as CADID?)
                                ForEach(document.part.bodies.filter { $0.id != other }) {
                                    Text(names.label(for: $0.id, includingVisibility: true)).tag(Optional($0.id))
                                }
                            }
                        }
                        ViewThatFits(in: .horizontal) {
                            HStack { clearanceActions }
                            VStack(alignment: .leading) { clearanceActions }
                        }
                    }
                    switch document.measuresSketchPoints && document.isWorking ? .working : document.measurement {
                    case .ready:
                        let hint: String? = {
                            switch mode {
                            case .diameter: return document.diameterSource.hint
                            case .distance where document.measuresSketchPoints: return nil
                            case .distance: return document.distanceSource.hint(after: document.picks.first?.kind)
                            case .angle: return document.angleSource.hint(selectingSecond: document.picks.count == 1)
                            case .massProperties where document.massPropertiesScope == .visible:
                                return "Show a body in the navigator or choose Body to inspect a hidden part."
                            case .pitchCircle where document.picks.count == 1: return "Shift-click two more rims on the same plane."
                            case .pitchCircle where document.picks.count == 2: return "Shift-click a third rim on the same plane."
                            default: return mode.hint
                            }
                        }()
                        if let hint {
                            Text(hint).font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    case .working: ProgressView(mode == .clearance ? "Checking bodies…" : "Measuring…").controlSize(.small)
                    case .failed(let message): ErrorBanner(message: message, tint: style.invalid)
                    case .reading(let reading):
                        let title: String? = {
                            switch mode {
                            case .distance: return document.distanceSource.resultTitle
                            case .angle: return document.angleSource.resultTitle
                            case .wallThickness: return "Thickness at Selected Point"
                            default: return nil
                            }
                        }()
                        measurementValue(reading, showKind: mode == .automatic, title: title)
                        if mode == .wallThickness {
                            Text("Click another point to sample the thickness there.").font(.caption).foregroundStyle(style.secondary)
                        }
                    case .pitchCircle(let result): pitchCircleReading(result)
                    case .massProperties, .physicalMassProperties:
                        MassPropertiesInspector(measurement: document.measurement, unit: document.unit, style: style,
                                                densityText: $document.massDensityText)
                    case .clearance(let result):
                        if result.overlapVolume > 0 { measurementValue(.init(mode: .volume, magnitude: result.overlapVolume), title: "Overlap Volume") }
                        else if result.distance > 0 { measurementValue(result.distanceReading, title: "Minimum Clearance") }
                        else { measurementValue(.init(mode: .distance, magnitude: 0), title: "Contact within Tolerance") }
                    }
                    if mode == .wallThickness, document.picks.first?.kind == .face {
                        WallMapButton(document: document)
                    }
                    if let span = document.viewportReading?.span, span.first != span.second {
                        Button("Fit Reading", systemImage: "viewfinder", action: document.fitMeasurementSpan)
                            .disabled(!document.canFitMeasurementSpan)
                            .help("Frame the visible measurement span in the viewport.")
                    }
                    if mode == .pitchCircle, !document.picks.isEmpty { pitchCircleRims }
                    unitPicker
                    if mode.pickKind != .body, mode != .wallThickness, !document.measuresSketchPoints, let body = document.focusedBody {
                        subshapeSelection(body, kind: document.measurementPickKind ?? subshape,
                                          showsType: mode == .automatic,
                                          addsByDefault: mode == .distance || mode == .angle || mode == .pitchCircle)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Button("Clear Selection", action: document.clearMeasurementSelection)
                    .disabled(document.selectedBody == nil && document.selectedFeature == nil && document.picks.isEmpty
                              && document.sketchPointMeasurementSelection.isEmpty
                              && document.clearanceBodies.first == nil && document.clearanceBodies.second == nil)
                Spacer()
                Button("Done", action: document.finishMeasurement).keyboardShortcut(.cancelAction)
            }
        }.padding(14)
    }

    @ViewBuilder private var massPropertiesScopeControls: some View {
        enumPicker("Scope", selection: Binding(get: { document.massPropertiesScope }, set: { document.setMassPropertiesScope($0) }))
            .pickerStyle(.segmented)
        if document.massPropertiesScope == .visible {
            LabeledContent("Visible bodies", value: document.visibleMassBodyCount.formatted()).monospacedDigit()
            Text("Each body contributes its full volume and area, including overlaps and contact faces.")
                .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            let names = document.bodyDisplayNames
            Picker("Body", selection: Binding(get: { document.focusedBody?.id }, set: { body in
                if let body { document.selectBody(body) } else { document.clearMeasurementSelection() }
            })) {
                Text("Select a body").tag(nil as CADID?)
                ForEach(document.part.bodies) { Text(names.label(for: $0.id, includingVisibility: true)).tag(Optional($0.id)) }
            }
        }
        MassDensityEditor(document: document)
    }

    @ViewBuilder private var clearanceActions: some View {
        Button("Fit Pair", systemImage: "viewfinder", action: document.fitSelection)
            .disabled(document.clearanceBodies.first == nil || document.clearanceBodies.second == nil || !document.canFitSelection)
        GroupClearanceButton(document: document).id(document.part.evaluationID)
    }

    @ViewBuilder private var sketchPointMeasurementPickers: some View {
        let options = document.sketchPointMeasurementOptions
        if document.isWorking {
            EmptyView()
        } else if options.isEmpty {
            Text("Show a solved sketch with points to measure.")
                .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            let selected = document.sketchPointMeasurementSelection.count
            if selected < 2 {
                Text(selected == 0 ? document.distanceSource.hint(after: nil) : "Click the other point or choose it by name.")
                    .font(.caption).foregroundStyle(style.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(0..<2) { index in
                let other = document.sketchPointMeasurementEndpoint(at: 1 - index)
                Picker(index == 0 ? "First Point" : "Second Point", selection: Binding(
                    get: { document.sketchPointMeasurementEndpoint(at: index) },
                    set: { document.setSketchPointMeasurementEndpoint($0, at: index) }
                )) {
                    Text("Choose a sketch point").tag(nil as ViewportSketchPath.Reference?)
                    ForEach(options.filter { $0.reference != other }, id: \.reference) { option in
                        Text("\(option.sketchName) · \(option.pointName)").tag(Optional(option.reference))
                    }
                }
                .accessibilityIdentifier(index == 0 ? "sketch-point-measurement-first" : "sketch-point-measurement-second")
            }
        }
    }

    private func pitchCircleReading(_ result: PitchCircleMeasurement) -> some View {
        // Suppress floating-point noise at the world axes without changing the measured center.
        let roundoff = 32 * Double.ulpOfOne * max(1, result.radius, abs(result.center.x), abs(result.center.y), abs(result.center.z))
        return VStack(alignment: .leading, spacing: 8) {
            measurementValue(.init(mode: .diameter, magnitude: result.diameter), title: "Pitch Circle Diameter")
            Text("Center in World Coordinates").font(.caption.weight(.medium)).foregroundStyle(style.secondary)
            ForEach(0..<3) { index in
                let coord = result.center[index]
                let reading = MeasurementReading(mode: .length, magnitude: abs(coord) <= roundoff ? 0 : coord)
                LabeledContent(["X", "Y", "Z"][index], value: reading.formatted(in: document.unit))
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            Text("Shift-click another rim to check whether it lies on the circle.").font(.caption).foregroundStyle(style.secondary)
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
                    Button { document.select(pick, additive: true, generation: document.viewportGeneration) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(.borderless).accessibilityLabel("Remove Rim \(index + 1)").help("Remove Rim \(index + 1)")
                }.font(.caption)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func measurementValue(_ reading: MeasurementReading, showKind: Bool = false, title: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            if let title = title ?? (showKind ? reading.mode.rawValue : nil) {
                Text(title).font(.caption.weight(.medium)).foregroundStyle(style.secondary)
            }
            Text(reading.formatted(in: document.unit)).font(.system(.title2, design: .monospaced).weight(.medium))
                .textSelection(.enabled).accessibilityIdentifier("measurement-result")
            if reading.mode == .angle, document.angleSource == .faces {
                LabeledContent("Supplementary angle", value: MeasurementReading(mode: .angle, magnitude: .pi - reading.magnitude).formatted(in: document.unit))
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
            }
            if reading.mode != .wallThickness, let delta = reading.span?.delta {
                ForEach(0..<3) { axis in
                    LabeledContent(["ΔX", "ΔY", "ΔZ"][axis], value: document.unit.formatEditableLength(delta[axis]))
                        .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                }
            }
        }.padding(10).frame(maxWidth: .infinity, alignment: .leading).background(style.window, in: RoundedRectangle(cornerRadius: 7))
    }

    private func subshapeSelection(_ body: EvaluatedBody, kind: SceneDocument.Pick.Kind,
                                   showsType: Bool = true, addsByDefault: Bool = false) -> some View {
        DisclosureGroup("Subshape Selection", isExpanded: $showsSubshapes) {
            if showsSubshapes {
                let rows = document.namedSubshapePicks(on: body, kind: kind)
                let generation = document.viewportGeneration
                let allowsAdd = document.measurementMode != .diameter
                if showsType {
                    Picker("Type", selection: $subshape) {
                        ForEach(SceneDocument.Pick.Kind.subshapes, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                }
                if allowsAdd && !addsByDefault { Toggle("Add to selection", isOn: $addSelection) }
                if rows.isEmpty {
                    Text("No subshapes match this selection mode.").font(.caption).foregroundStyle(style.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(rows, id: \.meshOrdinal) { pick in
                                Button {
                                    document.selectNamedSubshape(pick, additive: allowsAdd && (addsByDefault || addSelection), generation: generation)
                                } label: {
                                    Label("\(kind.rawValue) \(pick.meshOrdinal ?? 0)",
                                          systemImage: document.isNamedSubshapeSelected(pick) ? "checkmark.square" : "square")
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .buttonStyle(.borderless).disabled(!document.isWithinBodyIsolation(body.id))
                                .help(pick.key.isEmpty ? "Inspect this subshape. Modeling features require a persistent reference." : "")
                                .accessibilityAddTraits(document.isNamedSubshapeSelected(pick) ? .isSelected : [])
                            }
                        }
                    }.frame(maxHeight: 140)
                }
            }
        }
    }

    private func commandErrorBanner(_ message: String) -> some View {
        ErrorBanner(message: message, icon: "exclamationmark.circle.fill",
                    tint: contrast == .increased ? Color.primary : Color.red, prefix: "Error: ", accessibilityID: "command-error")
    }

    @ViewBuilder private var properties: some View {
        let feature = document.selectedFeature != nil
        let title = (feature ? document.focusedBody : nil).map { document.bodyDisplayNames.label(for: $0.id, includingVisibility: true) } ?? "Geometry"
        GeometrySummaryView(bodies: document.inspectedBodies, fallback: feature ? nil : document.legacyViewportScene,
                            title: title, showBreakdown: feature, displayManifestBodies: document.displayPart.package.manifest.bodies, unit: document.unit)
        unitPicker
        Button("Parameters…", systemImage: "function", action: document.beginParameterEditing).disabled(!document.canEditParameters)
        Divider()
        HStack {
            Button("Open STEP", action: openSTEP).disabled(document.featureInsertion != nil)
            Menu("Export") {
                Button("STEP…") { document.chooseExport(.step) }
                Button("STL or 3MF…") { document.chooseExport(.stl) }
            }.disabled(!document.canChooseExport)
        }
    }

    private var unitPicker: some View {
        enumPicker("Units", selection: Binding(get: { document.unit }, set: { document.setUnits($0) })).disabled(document.editing)
    }
}

@MainActor
enum BodyFinishPalette {
    struct Family: Identifiable {
        let id: String
        let presets: [BodyAppearancePreset]
    }

    static let families = [
        Family(id: "Steel, Iron & Light Metals", presets: [.steel, .polishedSteel, .groundSteel, .castIron, .aluminum, .brushedAluminum, .brushedTitanium]),
        Family(id: "Warm Metals", presets: [.brass, .copper, .satinBronze, .polishedGold]),
        Family(id: "Turned Metals", presets: [.turnedAluminum, .turnedSteel, .turnedBrass]),
        Family(id: "Machining & Wear", presets: [.flyCutAluminum, .engravedBrass, .oilFilm, .wornSteel]),
        Family(id: "Knurled Metals", presets: [.knurledSteel, .knurledBrass]),
        Family(id: "Transparent", presets: [.glass, .acrylic, .frostedGlass, .amberGrease]),
        Family(id: "Clearcoat Paint", presets: [.cobaltMetallic, .garnetMetallic, .pearlWhite]),
        Family(id: "Marine", presets: [.mahogany, .marineVarnish, .polishedChrome, .stitchedLeather, .brushedBronze]),
        Family(id: "Precision", presets: [.satinSteel, .hairlineSilver, .engineTurnedGold, .emeraldGlaze, .midnightGlaze, .pianoWalnut]),
        Family(id: "Workshop", presets: [.walnut, .oak, .agedBrass, .leather, .blackLeather, .wovenLinen]),
        Family(id: "Motorsport", presets: [.carbonTwill, .slickRubber, .anodizedTitanium, .forgedMagnesium, .auroraPearl, .milledAluminum, .rossoMetallic]),
        Family(id: "Anodized", presets: [.anodizedBlack, .anodizedBlue, .anodizedRed]),
        Family(id: "Ceramic & Enamel", presets: [.ceramicIvory, .racingEnamel]),
        Family(id: "Polymers", presets: [.plastic, .texturedNylon, .rubber])
    ]

    static func commonFinish(in ids: Set<CADID>, records: [CADID: BodyRecord]) -> BodyAppearancePreset? {
        guard let first = ids.first else { return nil }
        let finish = records[first]?.appearance ?? .default
        return ids.allSatisfy { (records[$0]?.appearance ?? .default) == finish } ? finish : nil
    }

    @ViewBuilder static func rows<Row: View>(@ViewBuilder item: @escaping (BodyAppearancePreset) -> Row) -> some View {
        item(.default)
        ForEach(families) { family in
            Section(family.id) {
                ForEach(family.presets, id: \.self, content: item)
            }
        }
    }

    static func label(_ preset: BodyAppearancePreset, title: String? = nil) -> some View {
        Label {
            Text(title ?? preset.displayName)
        } icon: {
            if let image = swatch(for: preset) {
                Image(nsImage: image).renderingMode(.original)
            } else {
                Image(systemName: "circle.dashed")
            }
        }.labelStyle(.titleAndIcon)
    }

    // Cache the fixed palette. A custom finish can change on every slider tick.
    private static let swatches: [BodyAppearancePreset: NSImage] = {
        var images: [BodyAppearancePreset: NSImage] = [:]
        for preset in BodyAppearancePreset.allCases { images[preset] = drawSwatch(preset) }
        return images
    }()

    static func swatch(for preset: BodyAppearancePreset) -> NSImage? {
        if case .custom = preset { return drawSwatch(preset) }
        return swatches[preset]
    }

    private static func drawSwatch(_ preset: BodyAppearancePreset) -> NSImage? {
        guard let surface = preset.surface else { return nil }
        let gloss = CGFloat(1 - surface.roughness), metal = CGFloat(surface.metallic)
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { bounds in
            func tint(_ scale: CGFloat, white: CGFloat = 0) -> NSColor {
                func component(_ c: Float) -> CGFloat { CGFloat(c) * scale * (1 - white) + white }
                return NSColor(srgbRed: component(surface.color.x), green: component(surface.color.y),
                               blue: component(surface.color.z), alpha: 1)
            }
            // A tighter, brighter highlight indicates polish. Metals reflect a deeper shadow and a brighter rim.
            let colors = [tint(1, white: 0.15 + 0.78 * gloss), tint(1, white: 0.12 + 0.15 * metal),
                          tint(1), tint(0.64 - 0.28 * metal), tint(0.78, white: 0.10 + 0.25 * metal)]
            let stops: [CGFloat] = [0, 0.34 - 0.21 * gloss, 0.49, 0.84, 1]
            guard let gradient = NSGradient(colors: colors, atLocations: stops, colorSpace: .sRGB) else { return false }
            let disk = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            gradient.draw(in: disk, relativeCenterPosition: NSPoint(x: -0.34, y: 0.42))
            NSColor(white: 0.35, alpha: 0.5).setStroke()
            disk.lineWidth = 0.5
            disk.stroke()
            return true
        }
        image.isTemplate = false
        return image
    }
}

struct MaterialLibrary: View {
    @State private var spheres = [BodyAppearancePreset: NSImage]()
    @MainActor private static var cached = [BodyAppearancePreset: NSImage]()
    let current: BodyAppearancePreset
    let face: Bool
    let choose: (BodyAppearancePreset?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""
    @State private var selection: BodyAppearancePreset?
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Image(systemName: "circle.grid.3x3.fill").foregroundStyle(Color.accentColor)
                Text(face ? "Finish Selected Face" : "Material Library").font(.title2.weight(.semibold))
                Spacer()
                TextField("Find a material", text: $search).textFieldStyle(.roundedBorder).frame(width: 184)
            }
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(BodyFinishPalette.families) { family in
                        let items = family.presets.filter {
                            (!face || !$0.translucent) && (search.isEmpty || family.id.localizedCaseInsensitiveContains(search)
                                || $0.displayName.localizedCaseInsensitiveContains(search))
                        }
                        if !items.isEmpty {
                            Text(family.id).font(.headline).foregroundStyle(.secondary)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 92), spacing: 8)], spacing: 8) {
                                ForEach(items, id: \.self) { material in
                                    Button { selection = material } label: {
                                        VStack(spacing: 5) {
                                            if let sphere = spheres[material] ?? BodyFinishPalette.swatch(for: material) {
                                                Image(nsImage: sphere).resizable().interpolation(.high).frame(width: 50, height: 50)
                                            }
                                            Text(material.displayName).font(.caption).lineLimit(2).frame(height: 30)
                                        }
                                        .frame(maxWidth: .infinity).padding(.vertical, 7)
                                        .background(RoundedRectangle(cornerRadius: 9).fill(.quaternary.opacity(0.5)))
                                        .overlay(RoundedRectangle(cornerRadius: 9).stroke(selection == material ? Color.accentColor : .clear, lineWidth: 2))
                                        .padding(2)
                                    }.buttonStyle(.plain).accessibilityAddTraits(selection == material ? .isSelected : [])
                                }
                            }
                        }
                    }
                }.padding(.trailing, 8)
            }
            Divider()
            HStack {
                if face { Button("Use Body Finish") { choose(nil) } }
                Text(selection?.displayName ?? "Choose a material").foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Apply") { if let selection { choose(selection) } }
                    .keyboardShortcut(.defaultAction).disabled(selection == nil)
            }
        }.padding(20).frame(width: 628, height: 556)
            .background(Color(nsColor: .windowBackgroundColor))
            .onAppear { if !face && current != .default { selection = current } }
            .task {
                if Self.cached.isEmpty, let renderer = try? ViewportRenderer(),
                   let pictures = try? await renderer.materialSwatches(BodyAppearancePreset.allCases) {
                    Self.cached = pictures.mapValues { NSImage(cgImage: $0, size: NSSize(width: 64, height: 64)) }
                }
                spheres = Self.cached
            }
    }
}

private struct BodyFinishInspector: View {
    @ObservedObject var document: SceneDocument
    let bodyID: CADID
    @State private var editing = false
    @State private var hex = ""
    @State private var metallic = 0.0
    @State private var roughness = 0.3
    @State private var texture: BodyFinish.Texture?
    @State private var grainScale = 1.0
    @State private var grainAngle = 0.0
    @State private var opacity = 1.0
    @State private var reflectivity = 1.0
    @State private var library = false
    @State private var faceTarget: String?

    private var current: BodyAppearancePreset { document.bodyAppearance(for: bodyID) }
    private var finish: BodyFinish? {
        try? BodyFinish(hex: hex.trimmingCharacters(in: .whitespacesAndNewlines), metallic: metallic, roughness: roughness,
                        texture: texture, grainScale: texture == nil ? nil : grainScale,
                        grainAngleDegrees: texture?.directional == true ? grainAngle : nil,
                        opacity: opacity == 1 ? nil : opacity, reflectivity: reflectivity == 1 ? nil : reflectivity)
    }

    private func setColor(_ r: Double, _ g: Double, _ b: Double) {
        func channel(_ c: Double) -> Int { Int((min(1, max(0, c)) * 255).rounded()) }
        hex = String(format: "#%02X%02X%02X", channel(r), channel(g), channel(b))
    }

    private func start() {
        opacity = Double(current.studioOpacity)
        reflectivity = 1
        if case .custom(let saved) = current {
            opacity = saved.opacity ?? 1
            reflectivity = saved.reflectivity ?? 1
            hex = saved.hex
            metallic = saved.metallic
            roughness = saved.roughness
            texture = saved.texture
            grainScale = saved.grainScale ?? 1
            grainAngle = saved.grainAngleDegrees ?? (saved.texture == .twill ? 45 : 0)
        } else {
            grainScale = 1
            grainAngle = current == .carbonTwill ? 45 : 0
            texture = switch current {
            case .satinSteel: .satin
            case .hairlineSilver: .hairline
            case .engineTurnedGold: .guilloche
            case .emeraldGlaze, .midnightGlaze: .glaze
            case .pianoWalnut: .lacquer
            case .blackLeather, .leather, .stitchedLeather: .leather
            case .walnut, .oak, .mahogany, .marineVarnish: .wood
            case .ceramicIvory: .ceramic
            case .racingEnamel: .enamel
            case .rubber, .slickRubber: .rubber
            case .carbonTwill: .twill
            case .milledAluminum: .milled
            case .auroraPearl: .pearl
            case .rossoMetallic: .metallicFlake
            case .brushedAluminum, .brushedTitanium: .brushed
            case .turnedSteel, .turnedBrass, .turnedAluminum: .turned
            case .cobaltMetallic, .garnetMetallic, .pearlWhite: .metallicFlake
            case .texturedNylon: .textured
            case .anodizedBlack, .anodizedBlue, .anodizedRed: .anodized
            case .polishedGold, .polishedSteel: .polished
            default: nil
            }
            let (color, metal, rough) = current.surface ?? (SIMD3<Float>(repeating: 0.7), 0.22, 0.32)
            setColor(Double(color.x), Double(color.y), Double(color.z))
            metallic = Double(metal)
            roughness = Double(rough)
        }
        editing = true
    }

    private func preview(_ finish: BodyFinish?) {
        if let finish { document.finishPreview = (bodyID, finish) }
        else if document.finishPreview?.body == bodyID { document.finishPreview = nil }
    }

    private var color: Binding<Color> {
        Binding(get: {
            let rgb = finish?.rgb ?? .zero
            return Color(.sRGB, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        }, set: { value in
            guard let rgb = NSColor(value).usingColorSpace(.sRGB) else { return }
            setColor(rgb.redComponent, rgb.greenComponent, rgb.blueComponent)
        })
    }

    private func slider(_ name: String, _ value: Binding<Double>, range: ClosedRange<Double>, step: Double,
                        display: String, accessibility: String? = nil) -> some View {
        VStack(spacing: 2) {
            HStack { Text(name); Spacer(); Text(display).monospacedDigit() }
            Slider(value: value, in: range, step: step).accessibilityLabel(accessibility ?? name)
        }
    }

    var body: some View {
        Picker("Appearance", selection: bound(current) { document.setBodyAppearance($0, for: bodyID) }) {
            BodyFinishPalette.rows { preset in BodyFinishPalette.label(preset).tag(preset) }
            if case .custom = current { BodyFinishPalette.label(current).tag(current) }
        }
        .pickerStyle(.menu).menuOrder(.fixed).disabled(!document.canStartFeature)
        .help("Set the finish shown in the shaded viewport and Photo Studio")
        HStack {
            Button("Material Library…", systemImage: "circle.grid.3x3.fill") {
                faceTarget = nil
                library = true
            }
            Button("Custom Finish…", systemImage: "paintpalette", action: start)
        }
        .controlSize(.small).disabled(!document.canStartFeature)
        .sheet(isPresented: $library) {
            MaterialLibrary(current: current, face: faceTarget != nil) { choice in
                if let key = faceTarget { document.coatFace(choice, on: bodyID, reference: key) }
                else if let choice { document.setBodyAppearance(choice, for: bodyID) }
                library = false
            }
        }
        .popover(isPresented: $editing) { finishEditor }
        if let key = document.finishTarget(bodyID) {
            Button("Finish Selected Face…", systemImage: "paintbrush.pointed") {
                faceTarget = key
                library = true
            }.disabled(!document.canStartFeature)
        }
    }

    private var finishEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            BodyFinishPalette.label(finish.map(BodyAppearancePreset.custom) ?? current, title: "Custom Finish").font(.headline)
            HStack {
                ColorPicker("Color", selection: color, supportsOpacity: false)
                TextField("#RRGGBB", text: $hex).monospaced().accessibilityLabel("Hex color")
            }
            if finish == nil { Text("Use six digits, such as #E85D28.").foregroundStyle(.red).font(.caption) }
            Picker("Surface", selection: $texture) {
                Text("Smooth").tag(nil as BodyFinish.Texture?)
                ForEach(BodyFinish.Texture.allCases, id: \.self) { pattern in
                    Text(pattern == .metallicFlake ? "Metallic flake" : pattern.rawValue.capitalized).tag(Optional(pattern))
                }
            }
            if texture?.directional == true {
                slider(texture == .twill ? "Weave angle" : "Grain direction", $grainAngle, range: -180...180, step: 1,
                       display: String(format: "%.0f°", grainAngle), accessibility: "Grain direction")
            }
            if texture != nil {
                slider("Grain size", $grainScale, range: 0.25...8, step: 0.25, display: String(format: "%.2f×", grainScale))
            }
            slider("Opacity", $opacity, range: 0.01...1, step: 0.01, display: opacity.formatted(.percent.precision(.fractionLength(0))))
            slider("Reflectivity", $reflectivity, range: 0...1, step: 0.01, display: reflectivity.formatted(.percent.precision(.fractionLength(0))))
            slider("Metallic", $metallic, range: 0...1, step: 0.01, display: metallic.formatted(.percent.precision(.fractionLength(0))))
            slider("Roughness", $roughness, range: 0.01...1, step: 0.01, display: roughness.formatted(.percent.precision(.fractionLength(0))))
            HStack {
                Spacer()
                Button("Cancel") { preview(nil); editing = false }.keyboardShortcut(.cancelAction)
                Button("Apply") {
                    preview(nil)
                    if let finish { document.setBodyAppearance(.custom(finish), for: bodyID) }
                    editing = false
                }.keyboardShortcut(.defaultAction).disabled(finish == nil || !document.canStartFeature)
            }
        }
        .padding().frame(width: 266)
        .onAppear { preview(finish) }.onChange(of: finish) { if editing { preview(finish) } }.onDisappear { preview(nil) }
    }
}

private struct ComponentPlacementInspector: View {
    private enum AxisGroup: String, Hashable {
        case position, rotation
        var title: String { self == .position ? "World Position" : "Rotation" }
    }

    private struct Coordinate: Hashable {
        let group: AxisGroup
        let axis: Int
    }

    private struct ExactCoordinate {
        let text: String
        let value: Double
    }

    private static let axes = ["X", "Y", "Z"]
    @ObservedObject var document: SceneDocument
    let draft: SceneDocument.ComponentPlacementDraft
    let style: WorkspaceStyle
    @State private var position: [String]
    @State private var rotation: [String]
    @State private var exactCoordinates: [Coordinate: ExactCoordinate]
    @State private var gapText = "0"
    @FocusState private var focused: Coordinate?
    @FocusState private var gapFocused: Bool

    init(document: SceneDocument, draft: SceneDocument.ComponentPlacementDraft, style: WorkspaceStyle) {
        self.document = document
        self.draft = draft
        self.style = style
        let startingPosition = Self.axes.indices.map { Dimensions.format(draft.placement.translation[$0], unit: draft.unit) }
        let startingRotation = Self.axes.indices.map { Dimensions.formatAngle(draft.placement.rotation[$0]) }
        _position = State(initialValue: startingPosition)
        _rotation = State(initialValue: startingRotation)
        var exact: [Coordinate: ExactCoordinate] = [:]
        for index in Self.axes.indices {
            exact[Coordinate(group: .position, axis: index)] = .init(text: startingPosition[index], value: draft.placement.translation[index])
            exact[Coordinate(group: .rotation, axis: index)] = .init(text: startingRotation[index], value: draft.placement.rotation[index])
        }
        _exactCoordinates = State(initialValue: exact)
    }

    var body: some View {
        let result = Result { try readPlacement() }
        let parsed = try? result.get()
        let preparing = document.isPreparingComponentPlacement
        let dragging = document.isComponentPlacementHandleActive
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label("Move Component", systemImage: "move.3d").font(.headline).accessibilityAddTraits(.isHeader)
                Text(draft.componentName).font(.subheadline.weight(.medium))
                if let alignment = document.componentAlignment {
                    alignmentFields(alignment)
                } else {
                    Button {
                        focused = nil
                        document.beginComponentAlignment()
                    } label: {
                        Label("Align to Component", systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right")
                    }
                    .disabled(!document.canBeginComponentAlignment)
                    .help("Choose matching geometry on two components.")
                    .accessibilityIdentifier("component-align-geometry")
                    axisFields(.position, unit: draft.unit.rawValue, values: $position).disabled(preparing || dragging)
                    axisFields(.rotation, unit: "°", values: $rotation).disabled(preparing || dragging)
                    Text("Drag an arrow or ring in Solid, or enter exact values. Rotation uses X, Y, Z order about the component’s origin.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if preparing {
                    ProgressView("Validating placement…").controlSize(.small)
                } else if document.componentAlignment == nil, case .failure(let error) = result {
                    ErrorBanner(message: error.localizedDescription, tint: style.invalid)
                } else if let error = document.error {
                    ErrorBanner(message: error, tint: style.invalid)
                }
                InspectorFooter(cancelTitle: "Cancel Placement", cancel: document.cancelCommand,
                                primaryTitle: "Preview", primaryDisabled: preparing || dragging ||
                                    !(document.componentAlignment?.canPreview ?? (parsed != nil && parsed != draft.placement))) {
                    if document.componentAlignment != nil {
                        document.previewComponentAlignment()
                    } else if let parsed {
                        document.previewComponentPlacement(parsed.translation, rotation: parsed.rotation, draftID: draft.id)
                    }
                }
            }
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        }
        .defaultFocus($focused, Coordinate(group: .position, axis: 0))
        .onChange(of: parsed, initial: true) { _, placement in
            document.updateComponentPlacementInput(placement, draftID: draft.id)
        }
        .onChange(of: document.componentPlacementHandleEdit) { _, edit in
            guard let edit, edit.draftID == draft.id else { return }
            let group: AxisGroup = edit.rotating ? .rotation : .position
            let text = edit.rotating ? Dimensions.formatAngle(edit.value) : Dimensions.format(edit.value, unit: draft.unit)
            exactCoordinates[Coordinate(group: group, axis: edit.axis)] = .init(text: text, value: edit.value)
            if edit.rotating { rotation[edit.axis] = text } else { position[edit.axis] = text }
        }
        .onChange(of: document.componentAlignment?.kind, initial: true) { _, _ in
            if let gap = document.componentAlignment?.gap { gapText = Dimensions.format(gap, unit: draft.unit) }
        }
        .onChange(of: document.componentAlignment?.gap) { _, gap in
            if let gap, !gapFocused, alignmentGap != gap { gapText = Dimensions.format(gap, unit: draft.unit) }
        }
        .accessibilityIdentifier("component-placement-editor")
    }

    private var alignmentGap: Double? {
        guard let gap = try? Dimensions.length(gapText, unit: draft.unit),
              ComponentPlacement.translationRange.contains(gap) else { return nil }
        return gap
    }

    private func commitAlignmentGap() {
        guard let alignment = document.componentAlignment, alignment.kind == .face else { return }
        document.setComponentAlignmentOptions(gap: alignmentGap, flip: alignment.flip)
    }

    private func alignmentFields(_ alignment: SceneDocument.ComponentAlignmentDraft) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack {
                Text("Align to Component").font(.callout.weight(.semibold))
                Spacer()
                Button("Free Move", action: document.clearComponentAlignment)
                    .accessibilityIdentifier("component-free-move")
            }
            Picker("Geometry", selection: Binding(get: { alignment.kind }, set: { @MainActor in document.beginComponentAlignment($0) })) {
                Text("Faces").tag(ComponentAlignmentReference.Kind.face)
                Text("Edges").tag(ComponentAlignmentReference.Kind.edge)
                Text("Points").tag(ComponentAlignmentReference.Kind.point)
            }
            .labelsHidden().pickerStyle(.segmented).fixedSize(horizontal: false, vertical: true)
            alignmentPicker("Source", choices: alignment.sources, selected: alignment.source,
                            change: document.setComponentAlignmentSource)
            alignmentPicker("Destination", choices: alignment.destinations, selected: alignment.destination,
                            change: document.setComponentAlignmentDestination)
                .disabled(alignment.source == nil)
            if alignment.sources.isEmpty || alignment.destinations.isEmpty {
                Text("Choose another geometry type or show a component with a compatible reference.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if alignment.kind == .face {
                let label = "Gap (\(draft.unit.rawValue))"
                LabeledContent(label) {
                    TextField(label, text: Binding(get: { gapText }, set: { text in
                        gapText = text
                        document.setComponentAlignmentOptions(gap: nil, flip: alignment.flip)
                    }))
                    .labelsHidden().textFieldStyle(.roundedBorder).font(.body.monospacedDigit())
                    .frame(width: 104)
                    .accessibilityIdentifier("component-alignment-gap")
                    .focused($gapFocused)
                    .onSubmit(commitAlignmentGap)
                    .onChange(of: gapFocused) { _, focused in if !focused { commitAlignmentGap() } }
                }
                if alignmentGap == nil {
                    Text("Enter a gap between −100,000 and 100,000 mm.")
                        .font(.caption).foregroundStyle(style.invalid)
                }
                Text("Positive gap moves the source plane along the destination face’s outward normal.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if alignment.kind != .point {
                Toggle(alignment.kind == .face ? "Match Face Normals" : "Reverse Edge Direction",
                       isOn: Binding(get: { alignment.flip }, set: { flip in
                           document.setComponentAlignmentOptions(gap: alignmentGap, flip: flip)
                       }))
                .accessibilityIdentifier("component-alignment-flip")
            }
        }
    }

    private func alignmentPicker(_ label: String, choices: [SceneDocument.ComponentAlignmentChoice],
                                 selected: ComponentAlignmentReference?, change: @escaping (ComponentAlignmentReference?) -> Void)
        -> some View {
        Picker(label, selection: Binding(get: { selected }, set: { @MainActor in change($0) })) {
            Text("Pick in viewport").tag(nil as ComponentAlignmentReference?)
            ForEach(choices) { choice in Text(choice.title).tag(Optional(choice.id)) }
        }
        .pickerStyle(.menu)
        .disabled(choices.isEmpty)
        .accessibilityIdentifier("component-alignment-\(label.lowercased())")
    }

    private func axisFields(_ group: AxisGroup, unit: String, values: Binding<[String]>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(group.title) (\(unit))").font(.callout.weight(.medium))
            HStack(spacing: 8) {
                ForEach(Self.axes.indices, id: \.self) { index in
                    let axis = Self.axes[index]
                    VStack(alignment: .leading, spacing: 3) {
                        Text(axis).font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
                        TextField("\(group.title) \(axis) (\(unit))", text: values[index]).labelsHidden()
                            .font(.body.monospacedDigit()).textFieldStyle(.roundedBorder)
                            .focused($focused, equals: Coordinate(group: group, axis: index))
                            .accessibilityIdentifier("component-\(group.rawValue)-\(axis.lowercased())")
                    }
                }
            }
        }
    }

    private func readPlacement() throws -> ComponentPlacement {
        var translation = draft.placement.translation, angles = draft.placement.rotation
        for index in Self.axes.indices {
            let axis = Self.axes[index]
            if let exact = exactCoordinates[Coordinate(group: .position, axis: index)], exact.text == position[index] {
                translation[index] = exact.value
            } else {
                do { translation[index] = try Dimensions.length(position[index], unit: draft.unit) }
                catch { throw SketchError.invalid("Check World Position \(axis). \(error.localizedDescription)") }
            }
            if let exact = exactCoordinates[Coordinate(group: .rotation, axis: index)], exact.text == rotation[index] {
                angles[index] = exact.value
            } else {
                do { angles[index] = try Dimensions.angle(rotation[index]) }
                catch { throw SketchError.invalid("Check Rotation \(axis). \(error.localizedDescription)") }
            }
        }
        let placement = ComponentPlacement(translation: translation, rotation: angles)
        try placement.validate()
        return placement
    }
}

private struct ComponentNamePanel: View {
    struct Request: Identifiable {
        enum Operation {
            case create, rename(CADID?), startNamedPart(UUID)

            var title: String {
                switch self {
                case .create: "Add Component"
                case .rename: "Rename Component"
                case .startNamedPart: "Start Named Part"
                }
            }

            var confirm: String {
                switch self {
                case .create: "Add"
                case .rename: "Rename"
                case .startNamedPart: "Choose Plane"
                }
            }
        }

        let id = UUID()
        let operation: Operation
        let name: String
    }

    let request: Request
    let finish: (String?) -> Void
    @State private var name: String
    @FocusState private var nameFocused: Bool

    init(request: Request, finish: @escaping (String?) -> Void) {
        self.request = request
        self.finish = finish
        _name = State(initialValue: request.name)
    }

    var body: some View {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let isNamedPart = if case .startNamedPart = request.operation { true } else { false }
        let valid = if isNamedPart { (try? PartComponent.validatedName(name)) != nil } else { !trimmedName.isEmpty && trimmedName != request.name }
        VStack(alignment: .leading, spacing: 14) {
            Text(request.operation.title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            TextField(isNamedPart ? "Part name" : "Component name", text: $name)
                .focused($nameFocused).accessibilityIdentifier("component-name")
            InspectorFooter(cancel: { finish(nil) }, primaryTitle: request.operation.confirm, primaryDisabled: !valid) {
                guard valid else { return }
                finish(trimmedName)
            }
        }
        .padding(22).frame(width: 350)
        .defaultFocus($nameFocused, true)
        .accessibilityIdentifier("component-name-panel")
    }
}

/// The keyboard cursor identifies a visible row, independently of the committed model selection.
enum NavigatorTarget: Hashable {
    case component(CADID?), body(CADID), feature(CADID)

    static func advance(_ cursor: Self?, in rows: [Self], by step: Int) -> Self? {
        guard let index = cursor.flatMap(rows.firstIndex(of:)) else { return step < 0 ? rows.last : rows.first }
        return rows[min(rows.count - 1, max(0, index + step))]
    }

    @MainActor func select(in document: SceneDocument) {
        guard document.canFindInNavigator else { return }
        switch self {
        case .component(let id): document.selectNavigatorComponent(id)
        case .body(let id): document.selectBody(id)
        case .feature(let id): document.selectFeature(id)
        }
    }
}

private struct NavigatorSidebarView: View {
    @ObservedObject var document: SceneDocument
    let style: WorkspaceStyle
    @Binding var query: String
    @Binding var scope: NavigatorScope
    let clearFocusToken: UUID
    @Binding var focusRequested: Bool
    let showInspector: () -> Void
    let addComponent: () -> Void
    let renameComponent: (CADID?, String) -> Void
    private enum Page { case assembly, bodies, history }
    @State private var chosenPage: Page?
    @State private var expandedComponents = Set<CADID?>()
    @State private var collapsedBranches = Set<CADID?>()
    private var page: Page {
        if let chosenPage, chosenPage != .assembly || hasComponents { return chosenPage }
        if hasComponents { return .assembly }
        return document.authoringPart.bodies.isEmpty ? .history : .bodies
    }
    @State private var groupBodiesByAssembly = false
    @State private var collapsedAssemblies: Set<AssemblyNavigator.GroupID> = []
    @FocusState private var searchFocused: Bool
    @State private var cursor: NavigatorTarget?
    @Environment(\.colorSchemeContrast) private var contrast
    private var hasComponents: Bool { document.componentRows.count > 1 }

    private func sidebar(targets: [NavigatorTarget], list: some View) -> some View {
        VStack(spacing: 0) {
            if document.hasNavigatorEntries {
                HStack(spacing: 8) {
                    searchField(targets)
                    if !hasComponents { addComponentButton }
                }
                .padding(.horizontal, 12).padding(.top, 8)
                if searchFocused {
                    HStack {
                        Text("↑ ↓ Navigate  ·  ↩ Select")
                        Spacer()
                        if let cursor, let index = targets.firstIndex(of: cursor) {
                            Text("\(index + 1) of \(targets.count)").monospacedDigit()
                        }
                    }
                    .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 14).padding(.top, 5)
                }
            }
            if document.hasNavigatorEntries {
                Picker("Navigator", selection: Binding(get: { page }, set: { chosenPage = $0 })) {
                    if hasComponents { Text("Assembly").tag(Page.assembly) }
                    Text("Bodies").tag(Page.bodies)
                    Text("History").tag(Page.history)
                }
                .pickerStyle(.segmented).labelsHidden().controlSize(.small)
                .padding(.horizontal, 10).padding(.top, 10)
            }
            if hasComponents { componentToolbar }
            ScrollViewReader { reader in
                list.onChange(of: document.selectedFeature, initial: true) { _, id in
                    if let id, page == .history { reader.scrollTo(NavigatorTarget.feature(id), anchor: .center) }
                }
                .onChange(of: cursor) { _, value in if let value { reader.scrollTo(value) } }
            }
        }
        .onChange(of: focusRequested, initial: true) { _, request in
            guard request else { return }
            focusRequested = false
            searchFocused = document.canFindInNavigator
        }
        .onChange(of: query) { _, _ in cursor = nil }
        .onChange(of: page) { _, _ in cursor = nil }
        .onChange(of: searchFocused) { _, _ in cursor = nil }
        .onChange(of: clearFocusToken) { _, _ in searchFocused = false }
        .onChange(of: document.canFindInNavigator) { _, available in if !available { searchFocused = false } }
        .onChange(of: document.componentViewReset) { _, _ in
            chosenPage = nil
            expandedComponents.removeAll(); collapsedBranches.removeAll()
        }
    }

    private func searchField(_ targets: [NavigatorTarget]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField("Find features, bodies, finishes", text: $query)
                .textFieldStyle(.plain).focused($searchFocused)
                .onKeyPress(.upArrow) { cursor = NavigatorTarget.advance(cursor, in: targets, by: -1); return .handled }
                .onKeyPress(.downArrow) { cursor = NavigatorTarget.advance(cursor, in: targets, by: 1); return .handled }
                .onSubmit {
                    guard let target = cursor ?? targets.first, targets.contains(target) else { return }
                    searchFocused = false
                    select(target)
                }
                .help("Search by name, component, finish, exploded group, visibility or feature state. Use ↑ ↓ and Return to select.")
                .accessibilityHint("Use the up and down arrows to browse, then Return to select.")
                .accessibilityIdentifier("navigator-filter")
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain).accessibilityLabel("Clear navigator filter")
            }
        }
        .font(.caption).padding(.horizontal, 8).padding(.vertical, 5)
        .background(style.window, in: RoundedRectangle(cornerRadius: 6))
        .disabled(!document.canFindInNavigator)
    }

    private func select(_ target: NavigatorTarget) {
        target.select(in: document)
        if case .component = target { return }
        showInspector()
    }

    private var addComponentButton: some View {
        Button(action: addComponent) {
            if document.hasNavigatorEntries {
                Label("Add Component", systemImage: "plus").labelStyle(.iconOnly)
            } else {
                Label("Add Component", systemImage: "plus")
            }
        }
        .buttonStyle(.borderless).controlSize(.small)
        .disabled(!document.canManageComponents)
        .help("Add Component").accessibilityIdentifier("component-create")
    }

    private var componentToolbar: some View {
        let active = document.componentRows.first { $0.id == document.activeComponentID }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Button { chosenPage = page == .assembly ? .bodies : .assembly } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "cube")
                        Text("Active").foregroundStyle(.secondary)
                        Text(active?.name ?? "Root").fontWeight(.semibold).lineLimit(1)
                    }
                }
                .buttonStyle(.borderless)
                .help(page == .assembly ? "Show bodies" : "Show component list")
                .accessibilityLabel("Active component")
                .accessibilityValue(active?.name ?? "Root")
                .accessibilityHint(page == .assembly ? "Shows bodies" : "Shows components")
                .accessibilityIdentifier("navigator-active-component")
                Spacer(minLength: 2)
                if document.hasComponentVisibilityChange {
                    Button("Show All Components", systemImage: "eye", action: document.showAllComponents)
                        .labelStyle(.iconOnly).buttonStyle(.borderless).controlSize(.small)
                        .disabled(!document.canManageComponents)
                        .help("Show All Components")
                        .accessibilityIdentifier("components-show-all")
                }
                addComponentButton
            }
            if page != .assembly {
                Picker("Timeline scope", selection: $scope) {
                Text("Project").tag(NavigatorScope.project)
                Text("Active Component").tag(NavigatorScope.activeComponent)
            }
            .pickerStyle(.segmented).labelsHidden().controlSize(.small)
            .accessibilityIdentifier("component-scope")
            }
        }
        .font(.caption).padding(.horizontal, 12).padding(.top, 8)
    }

    private func visibleRows(_ rows: [SceneDocument.ComponentRow]) -> [SceneDocument.ComponentRow] {
        guard !collapsedBranches.isEmpty else { return rows }
        var hidden = Set<CADID>()
        return rows.filter { row in
            if let parent = row.parentID, hidden.contains(parent) {
                if let id = row.id { hidden.insert(id) }
                return false
            }
            if let id = row.id, collapsedBranches.contains(id) { hidden.insert(id) }
            return true
        }
    }

    @ViewBuilder
    private func hierarchyActions(_ row: SceneDocument.ComponentRow) -> some View {
        if let id = row.id {
            Menu("Move Into", systemImage: "folder") {
                let branch = document.componentTree.branch(id)
                Button("Top Level") {
                    document.nestComponent(id, under: nil, mode: row.rigid ? .rigid : .flexible)
                }.disabled(row.parentID == nil)
                Divider()
                ForEach(document.componentRows.filter { $0.id != nil && !branch.contains($0.id) }) { parent in
                    Button(parent.name) {
                        collapsedBranches.remove(parent.id)
                        document.nestComponent(id, under: parent.id, mode: row.rigid ? .rigid : .flexible)
                    }.disabled(row.parentID == parent.id)
                }
            }.disabled(!document.canManageComponents)
            Button(row.rigid ? "Make Flexible" : "Make Rigid", systemImage: row.rigid ? "lock.open" : "lock") {
                document.nestComponent(id, under: row.parentID, mode: row.rigid ? .flexible : .rigid)
            }.disabled(!document.canManageComponents)
        }
    }

    private func componentList(_ result: NavigatorBodyResults, filter: NavigatorFilter,
                               rows: [SceneDocument.ComponentRow], groups: [CADID?: [EvaluatedBody]],
                               upstreamFailures: [BodyVersion: [Feature]]) -> some View {
        LazyVStack(alignment: .leading, spacing: 3) {
            ForEach(rows, id: \.id) { row in
                let active = row.id == document.activeComponentID
                let visible = document.componentIsVisible(row.id)
                let identifier = row.id.map { String(describing: $0) } ?? "root"
                let expanded = row.hasChildren ? !collapsedBranches.contains(row.id) : expandedComponents.contains(row.id)
                let indent = CGFloat(min(row.depth, 6)) * 12
                let children = groups[row.id] ?? []
                HStack(spacing: 7) {
                    Button {
                        if row.hasChildren {
                            if expanded { collapsedBranches.insert(row.id) } else { collapsedBranches.remove(row.id) }
                        } else if expanded { expandedComponents.remove(row.id) } else { expandedComponents.insert(row.id) }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right").font(.caption).frame(width: 12)
                    }.disabled(children.isEmpty && !row.hasChildren).accessibilityLabel((expanded ? "Collapse " : "Expand ") + row.name)
                    Button {
                        document.selectNavigatorComponent(row.id)
                    } label: {
                        Label(row.name, systemImage: row.rigid ? "lock" : (row.hasChildren ? "square.stack.3d.up" : "cube")).lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .disabled(!document.canManageComponents).help(row.name)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("component-row-\(identifier)")
                    Button { document.setComponentVisible(!visible, for: row.id) } label: {
                        Image(systemName: visible ? "eye" : "eye.slash")
                    }.disabled(!document.canManageComponents)
                    .accessibilityLabel((visible ? "Hide component " : "Show component ") + row.name)
                    .accessibilityIdentifier("component-visibility-\(identifier)")
                }
                .buttonStyle(.plain).padding(.horizontal, 7).frame(height: 29)
                .background(active ? Color.accentColor.opacity(0.38) : .clear, in: RoundedRectangle(cornerRadius: 6))
                .overlay(cursorOutline(.component(row.id)))
                .padding(.leading, indent)
                .id(NavigatorTarget.component(row.id))
                .contextMenu {
                    Button("Isolate", systemImage: "scope") { document.isolateComponent(row.id) }
                        .disabled(!document.canIsolateComponent(row.id))
                    Button("Move Component…", systemImage: "move.3d") { document.beginComponentPlacement(row.id) }
                        .disabled(!document.canBeginComponentPlacement(row.id))
                    hierarchyActions(row)
                    Button("Rename…", systemImage: "pencil") { renameComponent(row.id, row.name) }
                        .disabled(!document.canManageComponents)
                }
                if expanded || filter.isActive {
                    ForEach(children) { child in
                        bodyRow(child, name: result.names.label(for: child.id), hidden: result.records[child.id]?.visible == false,
                                upstreamFailures: upstreamFailures[child.version] ?? [])
                            .padding(.leading, indent + 18)
                    }
                }
            }
        }.accessibilityIdentifier("navigator-component-list")
    }

    private func cursorOutline(_ target: NavigatorTarget) -> some View {
        RoundedRectangle(cornerRadius: 6)
            .stroke(searchFocused && cursor == target ? style.linear : .clear, lineWidth: 2)
            .allowsHitTesting(false)
    }

    var body: some View {
        let part = document.authoringPart, upstreamFailures = part.upstreamFailures
        let filter = NavigatorFilter(query), history = part.package.manifest.features
        let components = document.componentRows, hasComponents = components.count > 1
        let componentScoped = hasComponents && page != .assembly && scope == .activeComponent
        let componentNames = hasComponents ? Dictionary(uniqueKeysWithValues: components.map { ($0.id, $0.name) }) : [:]
        let activeComponent = document.activeComponentID
        let scopedHistory = componentScoped ? history.filter { document.componentOwner(ofFeature: $0.id) == activeComponent } : history
        let result = document.navigatorBodies(filter: filter, activeComponentOnly: componentScoped, byAssembly: groupBodiesByAssembly)
        let scopedBodies = result.scoped, names = result.names, recordsByID = result.records
        let matchesFeature = filter.rowMatcher()
        let features = filter.isActive ? scopedHistory.filter { feature in
            var labels = [feature.parameters.title, part.states[feature.id]?.title ?? "Pending"]
            if hasComponents, let owner = componentNames[document.componentOwner(ofFeature: feature.id)] { labels.append(owner) }
            return matchesFeature(feature.name, labels)
        } : scopedHistory
        let hasAssemblies = result.hasAssemblies, assembly = result.assembly, bodies = result.bodies
        let showTree = page == .bodies && assembly != nil
        let bodiesByID = showTree ? Dictionary(uniqueKeysWithValues: bodies.map { ($0.id, $0) }) : [:]
        let matchingBodyIDs = result.matches
        let groups = page == .assembly ? Dictionary(grouping: bodies) { document.componentOwner(ofBody: $0.id) } : [:]
        let componentRows = filter.isActive ? components.filter { filter.matches($0.name) || groups[$0.id] != nil } : visibleRows(components)
        let assemblyRows = page == .bodies ? assembly?.rows(matching: matchingBodyIDs, collapsed: filter.isActive ? [] : collapsedAssemblies) ?? [] : []
        let ungrouped = showTree ? bodies.filter { assembly?.labelsByBody[$0.id] == nil } : bodies
        let targets: [NavigatorTarget] = {
            guard searchFocused else { return [] }
            switch page {
            case .history: return features.map { .feature($0.id) }
            case .assembly:
                var order = [NavigatorTarget]()
                for row in componentRows {
                    if document.canManageComponents && filter.matches(row.name) { order.append(.component(row.id)) }
                    if filter.isActive || (row.hasChildren ? !collapsedBranches.contains(row.id) : expandedComponents.contains(row.id)) {
                        for child in groups[row.id] ?? [] { order.append(.body(child.id)) }
                    }
                }
                return order
            case .bodies:
                var order = [NavigatorTarget]()
                for row in assemblyRows {
                    if case .body(let id) = row.id { order.append(.body(id)) }
                }
                return order + ungrouped.map { .body($0.id) }
            }
        }()
        let rows = ScrollView {
            LazyVStack(alignment: .leading, spacing: 9) {
                if page == .assembly {
                    componentList(result, filter: filter, rows: componentRows, groups: groups, upstreamFailures: upstreamFailures)
                } else if !hasComponents && !document.hasNavigatorEntries {
                    addComponentButton
                }
                if filter.isActive {
                    if page == .history && features.isEmpty {
                        Text("No matching features").foregroundStyle(.secondary).font(.caption)
                    } else if page != .history && bodies.isEmpty && (page != .assembly || !components.contains(where: { filter.matches($0.name) })) {
                        Text("No matching bodies").foregroundStyle(.secondary).font(.caption)
                    }
                    if page != .history && !features.isEmpty {
                        Button("Show matching features (\(features.count))") { chosenPage = .history }
                            .buttonStyle(.borderless).font(.caption)
                    }
                }
                if page == .history {
                    if !filter.isActive || !features.isEmpty {
                        Text("Features").font(.headline).accessibilityAddTraits(.isHeader)
                        if scopedHistory.isEmpty {
                            Text(componentScoped ? "No features in this component" : "Start a sketch on a datum plane.")
                                .foregroundStyle(.secondary).font(.caption)
                        }
                    }
                    ForEach(features) { feature in
                        let selected = document.selectedFeature == feature.id
                        let owner = hasComponents && !componentScoped ? componentNames[document.componentOwner(ofFeature: feature.id)] : nil
                        let details = [feature.name, owner, part.states[feature.id]?.title ?? "Pending"].compactMap { $0 }.joined(separator: ", ")
                        HStack(spacing: 5) {
                            Button { select(.feature(feature.id)) } label: {
                                Label(feature.name, systemImage: selected ? "checkmark.circle.fill" : feature.parameters.workspaceIcon)
                                    .foregroundStyle(selectionColor(selected)).lineLimit(1)
                            }
                            .buttonStyle(.borderless).disabled(!document.canStartFeature)
                            .accessibilityLabel(details).help(details)
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .onHover { document.timelineBuildStory.hover(feature, in: document, entered: $0) }
                            .contextMenu {
                                if document.canInspectTimelineChange, !feature.outputs.isEmpty {
                                    Button("Compare Before and After…", systemImage: "square.split.2x1") {
                                        document.timelineBuildStory.pin(feature, in: document)
                                    }
                                }
                                if document.canRepeatFeature(feature.id) {
                                    Button("Repeat Feature…", systemImage: "square.on.square") { document.beginFeatureRepeat(from: feature.id) }
                                }
                            }
                            Spacer(minLength: 0)
                            if let owner {
                                Text(owner).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    .frame(maxWidth: 104, alignment: .trailing)
                                    .help(owner).accessibilityHidden(true)
                            }
                            if case .sketch = feature.parameters {
                                let visible = part.sketchVisible(feature.id)
                                Button { document.toggleSketchVisibility(feature.id) } label: { Image(systemName: visible ? "eye" : "eye.slash") }
                                    .buttonStyle(.borderless).disabled(document.editing).accessibilityLabel((visible ? "Hide " : "Show ") + feature.name)
                            }
                        }
                        .overlay(cursorOutline(.feature(feature.id)))
                        .id(NavigatorTarget.feature(feature.id))
                        if let state = part.states[feature.id], state != .valid {
                            Label(state.title, systemImage: state == .suppressed ? "minus.circle" : "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(contrast == .increased ? Color.primary : Color.secondary).accessibilityHidden(true)
                        }
                    }
                }
                if page == .bodies {
                    if !filter.isActive || result.totalBodyCount > 0 {
                        HStack {
                            Text("Bodies").font(.headline).accessibilityAddTraits(.isHeader)
                            Spacer()
                            if hasAssemblies { Toggle("By Assembly", isOn: $groupBodiesByAssembly).toggleStyle(.button).controlSize(.small) }
                            if result.totalBodyCount > 0 {
                                bodyFinishMenu(matching: matchingBodyIDs, records: recordsByID, filtered: filter.isActive || componentScoped)
                                bodyVisibilityMenu(matching: matchingBodyIDs,
                                                   filtered: (filter.isActive || componentScoped) && matchingBodyIDs.count < result.totalBodyCount)
                            }
                        }
                        if scopedBodies.isEmpty {
                            Text(componentScoped ? "No bodies in this component" : document.entry?.name ?? "No bodies")
                                .foregroundStyle(.secondary)
                        }
                    }
                    if let assembly {
                        ForEach(assemblyRows) { row in
                            Group {
                                switch row.id {
                                case .group(let id):
                                    if let group = assembly.groups[id], let title = row.title {
                                        let groupScope = group.bodies.intersection(matchingBodyIDs)
                                        assemblyGroup(id, title: title, visibilityScope: groupScope,
                                                      visible: groupScope.count { recordsByID[$0]?.visible != false }, searching: filter.isActive)
                                    }
                                case .body(let id):
                                    if let body = bodiesByID[id] {
                                        bodyRow(body, name: names.label(for: id), hidden: recordsByID[id]?.visible == false,
                                                upstreamFailures: upstreamFailures[body.version] ?? [])
                                    }
                                }
                            }.padding(.leading, CGFloat(min(row.depth, 6)) * 10)
                        }
                    }
                    ForEach(ungrouped) { body in
                        bodyRow(body, name: names.label(for: body.id), hidden: recordsByID[body.id]?.visible == false,
                                upstreamFailures: upstreamFailures[body.version] ?? [])
                    }
                }
                if page != .history, !filter.isActive, !part.package.manifest.savedCameraViews.isEmpty {
                    Divider().padding(.vertical, 4)
                    Text("Saved Views").font(.headline)
                    ForEach(part.package.manifest.savedCameraViews, id: \.id) { view in
                        Button(view.name, systemImage: "bookmark") { document.recallCameraView(view.id) }
                            .buttonStyle(.plain).disabled(!document.canManageSavedCameraViews)
                    }
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .topLeading)
        }
        return sidebar(targets: targets, list: VStack(spacing: 0) {
            if ((filter.isActive || componentScoped) && !part.active.isEmpty) || document.showsBodyIsolation {
                matchBar(matchingBodyIDs, scoped: filter.isActive || componentScoped)
            }
            rows
        })
    }

    private func matchBar(_ ids: Set<CADID>, scoped: Bool) -> some View {
        let candidates = document.isolationCandidates(in: ids), count = candidates.ids.count
        return HStack(spacing: 6) {
            if scoped {
                Label(ids.count == 1 ? "1 body" : "\(ids.count) bodies", systemImage: "cube")
                    .monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
            } else {
                Label("Isolated", systemImage: "scope").foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if scoped {
                Button("Isolate \(count)", systemImage: "scope") {
                    searchFocused = false
                    document.isolateBodies(ids)
                }
                .disabled(!candidates.canIsolate)
                .help("Isolate \(count) visible matches. Hidden parts stay hidden.")
                .accessibilityIdentifier("navigator-isolate-matches")
            }
            if document.showsBodyIsolation {
                Button("Exit", action: document.exitBodyIsolation)
                    .help("Exit isolation and restore the previous camera.")
                    .accessibilityLabel("Exit Isolation")
                    .accessibilityIdentifier("navigator-exit-isolation")
            }
        }
        .controlSize(.small).buttonStyle(.bordered).font(.caption)
        .padding(.horizontal, 12).padding(.top, 7)
        .accessibilityIdentifier("navigator-matches")
    }

    private func bodyFinishMenu(matching ids: Set<CADID>, records: [CADID: BodyRecord], filtered: Bool) -> some View {
        let scope = filtered ? "Matching Bodies" : "All Bodies"
        let title = "Finish \(scope) (\(ids.count))"
        let current = BodyFinishPalette.commonFinish(in: ids, records: records)
        let status = current?.displayName ?? (ids.isEmpty ? "No bodies" : "Mixed finishes")
        let samples = document.customFinishSamples
        func option(_ preset: BodyAppearancePreset, named name: String? = nil) -> some View {
            Toggle(isOn: Binding(get: { current == preset }, set: { selected in
                if selected { document.setBodyAppearance(preset, for: ids) }
            })) {
                BodyFinishPalette.label(preset, title: name)
            }
        }
        return Menu {
            Text("\(title) · \(status)")
            Divider()
            BodyFinishPalette.rows { preset in option(preset) }
            if !samples.isEmpty {
                Divider()
                Menu("From Document") {
                    ForEach(samples) { sample in
                        option(sample.appearance, named: "\(sample.name) · \(sample.appearance.displayName)")
                    }
                }
            }
        } label: {
            Label(title, systemImage: "paintpalette").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).menuOrder(.fixed).fixedSize().controlSize(.small)
        .help("\(title) · \(status)").accessibilityLabel(title).accessibilityValue(status)
        .disabled(ids.isEmpty || !document.canStartFeature)
    }

    private func bodyVisibilityMenu(matching: Set<CADID>, filtered: Bool) -> some View {
        Menu {
            Button("Show All Bodies", systemImage: "eye") { document.setAllBodiesVisible(true) }
                .disabled(!document.canSetAllBodiesVisible(true))
            Button("Hide All Bodies", systemImage: "eye.slash") { document.setAllBodiesVisible(false) }
                .disabled(!document.canSetAllBodiesVisible(false))
            if filtered {
                Divider()
                visibilityActions("Matching Bodies", ids: matching)
            }
        } label: {
            Label("Body Visibility", systemImage: "eye").labelStyle(.iconOnly)
        }
        .menuStyle(.borderlessButton).fixedSize().controlSize(.small)
        .help("Body visibility actions").accessibilityLabel("Body Visibility")
        .disabled(!document.canSetAllBodiesVisible(true) && !document.canSetAllBodiesVisible(false))
    }

    @ViewBuilder private func visibilityActions(_ scope: String, ids: Set<CADID>) -> some View {
        Button("Show \(scope)", systemImage: "eye") { document.setBodyVisibility(true, for: ids) }
            .disabled(!document.canSetBodyVisibility(true, for: ids))
        Button("Hide \(scope)", systemImage: "eye.slash") { document.setBodyVisibility(false, for: ids) }
            .disabled(!document.canSetBodyVisibility(false, for: ids))
    }

    private func assemblyGroup(_ id: AssemblyNavigator.GroupID, title: String,
                               visibilityScope: Set<CADID>, visible: Int, searching: Bool) -> some View {
        let expanded = searching || !collapsedAssemblies.contains(id)
        let scope = searching ? "Matching Group Bodies" : "Group Bodies"
        let state = "\(visible) of \(visibilityScope.count) \(searching ? "matching " : "")bodies visible"
        let symbol = visible == 0 ? "eye.slash" : visible == visibilityScope.count ? "eye" : "circle.lefthalf.filled"
        return HStack(spacing: 6) {
            Button { if expanded { collapsedAssemblies.insert(id) } else { collapsedAssemblies.remove(id) } } label: {
                Label(title, systemImage: expanded ? "chevron.down" : "chevron.right").lineLimit(1)
            }.disabled(searching).help(title).accessibilityLabel(expanded ? "Collapse \(title)" : "Expand \(title)")
            Spacer(minLength: 4)
            Menu {
                visibilityActions(scope, ids: visibilityScope)
            } label: {
                Label("Visibility for \(title)", systemImage: symbol).labelStyle(.iconOnly)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().controlSize(.small)
            .help(state).accessibilityLabel("Visibility for \(title)").accessibilityValue(state)
            .disabled(!document.canSetBodyVisibility(true, for: visibilityScope) && !document.canSetBodyVisibility(false, for: visibilityScope))
            Button { document.isolateBodies(visibilityScope) } label: { Image(systemName: "scope") }
                .disabled(!document.canIsolateBodies(visibilityScope))
                .help(searching ? "Isolate visible matches in \(title)" : "Isolate visible bodies in \(title)")
                .accessibilityLabel("Isolate \(title)")
        }.buttonStyle(.borderless).font(.caption)
    }

    private func bodyRow(_ body: EvaluatedBody, name: String, hidden: Bool, upstreamFailures: [Feature]) -> some View {
        let checking = document.measurementMode == .clearance, second = checking && document.clearanceBodies.second == body.id
        let selected = (checking ? document.clearanceBodies.first : document.selectedBody) == body.id || second ||
            document.selectedRecord?.outputs.contains(where: { $0.bodyId == body.id }) == true
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Button { select(.body(body.id)) } label: {
                    HStack(spacing: 7) {
                        if let swatch = BodyFinishPalette.swatch(for: document.bodyAppearance(for: body.id)) {
                            Image(nsImage: swatch).accessibilityHidden(true)
                        } else { Image(systemName: "cube") }
                        Text(name).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .foregroundStyle(second && contrast != .increased ? style.count : Color.primary)
                }
                .buttonStyle(.borderless).disabled(!document.canStartFeature)
                .accessibilityLabel("\(name), \(hidden ? "hidden" : "visible")")
                .accessibilityAddTraits(selected ? .isSelected : [])
                Spacer()
                Button { document.toggleBodyVisibility(body.id) } label: {
                    if hidden && contrast == .increased { Label("Hidden", systemImage: "eye.slash").font(.caption) }
                    else { Image(systemName: hidden ? "eye.slash" : "eye") }
                }.buttonStyle(.borderless).disabled(document.editing).accessibilityLabel((hidden ? "Show " : "Hide ") + name)
            }
            .padding(.horizontal, 6).frame(minHeight: 28)
            .background(selected ? Color.accentColor.opacity(0.38) : .clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay(cursorOutline(.body(body.id)))
            .id(NavigatorTarget.body(body.id))
            ForEach(upstreamFailures) { feature in
                Button { document.selectFeature(feature.id) } label: {
                    Label("Upstream of \(feature.name)", systemImage: "exclamationmark.circle").font(.caption).lineLimit(1)
                }
                .buttonStyle(.borderless).foregroundStyle(contrast == .increased ? Color.primary : style.count)
                .disabled(!document.canStartFeature).help(document.authoringPart.states[feature.id]?.message ?? feature.name).padding(.leading, 17)
            }
        }
    }

    private func selectionColor(_ selected: Bool) -> Color { selected && contrast != .increased ? style.linear : .primary }
}

private struct GearToothPreview: View {
    let helixAngle: Double
    let herringbone: Bool
    let heading: String
    let detail: String
    let style: WorkspaceStyle

    init(gear: SpurGearParameters, style: WorkspaceStyle) {
        self.style = style
        helixAngle = gear.helixAngle
        herringbone = gear.herringbone
        if helixAngle == 0 { heading = "Straight teeth" }
        else if !herringbone { heading = gear.toothStyle }
        else { heading = helixAngle > 0 ? "Right-hand then left-hand" : "Left-hand then right-hand" }
        let face = "\(Dimensions.formatAngle(gear.faceTwist))° face twist"
        detail = herringbone ? "\(Dimensions.formatAngle(gear.centerTwist))° center twist · \(face)" : face
    }

    init(rack: GearRackParameters, unit: LengthUnit, style: WorkspaceStyle) {
        self.style = style
        helixAngle = rack.helixAngle
        herringbone = rack.herringbone
        if helixAngle == 0 { heading = "Straight teeth" }
        else if herringbone { heading = helixAngle > 0 ? "Right then left" : "Left then right" }
        else { heading = helixAngle > 0 ? "Leans right" : "Leans left" }
        let shift = (rack.spanShift > 0 ? "+" : "") + unit.formatEditableLength(rack.spanShift)
        detail = "\(rack.shiftLabel)  \(shift)"
    }

    var body: some View {
        let slope = CGFloat(tan(helixAngle))
        let tint = style.linear
        HStack(spacing: 8) {
            Canvas { context, size in
                // The unwrapped pitch cylinders of a pinion and ring both lean right for a positive angle.
                let offset = size.height / 2 * slope
                var teeth = Path()
                for i in -5...5 {
                    let x = size.width / 2 + CGFloat(i) * 11
                    teeth.move(to: CGPoint(x: x, y: size.height))
                    teeth.addLine(to: CGPoint(x: x + offset, y: size.height / 2))
                    teeth.addLine(to: CGPoint(x: herringbone ? x : x + 2 * offset, y: 0))
                }
                context.stroke(teeth, with: .color(tint), lineWidth: 4)
                if herringbone {
                    var center = Path()
                    center.move(to: CGPoint(x: 0, y: size.height / 2))
                    center.addLine(to: CGPoint(x: size.width, y: size.height / 2))
                    context.stroke(center, with: .color(.primary), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
            }
            .frame(width: 56, height: 36)
            .background(tint.opacity(0.1))
            .clipShape(RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(heading).fontWeight(.medium)
                Text(detail)
            }.fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption).monospacedDigit()
        .accessibilityElement(children: .combine)
        .help("Read from the bottom to the top along +Z. Positive angles lean right.")
    }
}

private struct PolygonCircleLoftPreview: View {
    let sides: Int
    let style: WorkspaceStyle

    var body: some View {
        let line = style.linear, emphasis = style.count
        let paired = sides.isMultiple(of: 2)
        HStack(spacing: 10) {
            Canvas { context, size in
                // Normalize section size and position, with the first guide at twelve o’clock.
                let center = CGPoint(x: size.width / 2, y: size.height / 2)
                let radius = min(size.width, size.height) / 2 - 5
                let pitch = 2 * Double.pi / Double(sides), start = -Double.pi / 2 - pitch / 2
                func point(_ index: Int, scale: CGFloat = 1) -> CGPoint {
                    let angle = start + Double(index) * pitch
                    return CGPoint(x: center.x + radius * scale * cos(angle), y: center.y + radius * scale * sin(angle))
                }
                var polygon = Path(), spokes = Path()
                for i in 0..<sides {
                    let vertex = point(i, scale: 0.6)
                    if i == 0 { polygon.move(to: vertex) } else { polygon.addLine(to: vertex) }
                    spokes.move(to: vertex)
                    spokes.addLine(to: point(i))
                }
                polygon.closeSubpath()
                context.stroke(spokes, with: .color(.secondary))
                context.stroke(polygon, with: .color(line), lineWidth: 1.5)
                context.stroke(Path(ellipseIn: CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)),
                               with: .color(line), lineWidth: 1.5)
                if paired {
                    var diameter = Path()
                    diameter.move(to: CGPoint(x: center.x, y: center.y - radius))
                    diameter.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                    context.stroke(diameter, with: .color(.primary), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
                }
                for side in paired ? [0, sides / 2] : [0] {
                    let angle = start + Double(side) * pitch
                    var segment = Path()
                    segment.addArc(center: center, radius: radius, startAngle: .radians(angle),
                                   endAngle: .radians(angle + pitch), clockwise: false)
                    segment.addLine(to: point(side + 1, scale: 0.6))
                    segment.addLine(to: point(side, scale: 0.6))
                    segment.closeSubpath()
                    context.fill(segment, with: .color(emphasis.opacity(0.25)))
                    context.stroke(segment, with: .color(emphasis), lineWidth: 1.5)
                    let arcY = side == 0 ? center.y - radius : center.y + radius
                    for y in [point(side, scale: 0.6).y, arcY] {
                        let dot = Path(ellipseIn: CGRect(x: center.x - 3, y: y - 3, width: 6, height: 6))
                        context.fill(dot, with: .color(emphasis))
                        context.stroke(dot, with: .color(.primary), lineWidth: 1)
                    }
                }
            }
            .frame(width: 70, height: 70)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text("\(sides) sides · \(sides) equal arcs").fontWeight(.medium)
                Text(paired ? "Pair opposite flat midpoints with the ends of the matching circle diameter."
                     : "The dots mark the middle of one flat and its matching arc.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .font(.caption)
        .accessibilityElement(children: .combine)
        .help("Align polygon corners across the sections. Each corner maps to the same angle around the circle’s center. The dots show suggested guide locations.")
    }
}

private struct LoftTurnPreview: View {
    let turns: SceneDocument.PolygonLoftTurns
    let span: Int
    let style: WorkspaceStyle

    var body: some View {
        let angle = turns.radians[span], sides = turns.sides
        let ambiguous = turns.isAmbiguous(at: span)
        let tint = ambiguous ? style.invalid : style.linear
        let degrees = Dimensions.formatAngle(abs(angle)) + "°"
        HStack(spacing: 8) {
            Canvas { context, size in
                // Normalize both radii to show correspondence independently of taper and offsets.
                let radius = min(size.width, size.height) / 2 - 3
                func vertex(_ i: Int, _ r: Double, _ turn: Double) -> CGPoint {
                    let a = 2 * .pi * Double(i) / Double(sides) + turn
                    return CGPoint(x: size.width / 2 + r * cos(a), y: size.height / 2 - r * sin(a))
                }
                var previous = Path(), current = Path(), joins = Path()
                for i in 0..<sides {
                    let from = vertex(i, radius * 0.62, 0), to = vertex(i, radius, angle)
                    if i == 0 { previous.move(to: from); current.move(to: to) }
                    else { previous.addLine(to: from); current.addLine(to: to) }
                    joins.move(to: from)
                    joins.addLine(to: to)
                }
                previous.closeSubpath()
                current.closeSubpath()
                context.stroke(previous, with: .color(.secondary))
                if !ambiguous { context.stroke(joins, with: .color(tint.opacity(0.55))) }
                context.stroke(current, with: .color(tint), lineWidth: 1.5)
            }
            .frame(width: 40, height: 40)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Turn from Section \(span + 1)").foregroundStyle(.secondary)
                if ambiguous {
                    Label("\(degrees) either way", systemImage: "exclamationmark.triangle").foregroundStyle(style.invalid)
                    Text("Add an intermediate section or change the vertex angle.").fixedSize(horizontal: false, vertical: true)
                } else if angle == 0 {
                    Text("Aligned")
                } else {
                    Label(angle > 0 ? "\(degrees) counterclockwise" : "\(degrees) clockwise",
                          systemImage: angle > 0 ? "arrow.counterclockwise" : "arrow.clockwise")
                }
            }
        }
        .font(.caption).monospacedDigit()
        .accessibilityElement(children: .combine)
        .help("Relative to the previous section, looking at the front of Section 1. The diagram shows how vertices connect, independent of size or position.")
    }
}

private struct ModelingInspectorView: View {
    @ObservedObject var document: SceneDocument
    let command: ModelCommand, style: WorkspaceStyle, modelFocus: ModelFocus?
    @State private var openGearSections: Set<GearSection>?
    private enum GearSection: String {
        case teeth = "Teeth", hub = "Hub & Bore", web = "Web", dimensions = "Dimensions"

        init(field: ModelInputError.Field) {
            switch field {
            case .gearSpokeCount, .gearSpokeWidth, .gearSpokeAngle, .gearSpokeRadius, .gearSpokeInner, .gearSpokeOuter: self = .web
            case .gearBore, .gearKeyWidth, .gearKeyDepth, .gearKeyAngle, .gearHubDiameter, .gearHubStart, .gearHubEnd: self = .hub
            default: self = .teeth
            }
        }
    }

    private var gearSections: Set<GearSection> {
        if let openGearSections { return openGearSections }
        if let modelFocus, modelFocus.feature == command.id { return [GearSection(field: modelFocus.field)] }
        return document.editingGear?.spokes == nil ? [.teeth] : [.web]
    }

    private func note(_ text: String, wraps: Bool = true) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: wraps)
    }

    private func binding<T>(_ value: T, _ set: @escaping @MainActor (T) -> Void) -> Binding<T> {
        Binding(get: { value }, set: { @MainActor in set($0) })
    }

    private func liveBinding<T>(_ value: T, _ mutate: @escaping @MainActor (inout ModelCommand, T) -> Void) -> Binding<T> {
        Binding(get: { value }, set: { newValue in document.changeCommand(livePreview: true) { mutate(&$0, newValue) } })
    }

    private func unitDim(_ title: String, label: String, input: ModelInputError.Field, width: CGFloat = 130) -> some View {
        labeledDimension("\(title) (\(document.unit.rawValue))", label: label, input: input, maxWidth: width)
    }

    private func angleDim(_ title: String, label: String, input: ModelInputError.Field, width: CGFloat = 130) -> some View {
        labeledDimension("\(title) (°)", label: label, input: input, maxWidth: width)
    }

    @ViewBuilder
    private func lengthRows(_ items: [(String, Double)]) -> some View {
        let unit = document.unit
        ForEach(items.indices, id: \.self) { index in
            LabeledContent(items[index].0, value: unit.formatEditableLength(items[index].1))
        }
    }

    private func bodyListHeader(_ title: String, count: Int, picking: Bool, pickTitle: String,
                                canPick: Bool, toggle: @escaping () -> Void) -> some View {
        HStack {
            Text(title).font(.callout.weight(.medium))
            Text("\(count)").monospacedDigit().foregroundStyle(style.secondary)
            Spacer()
            PickToggleButton(active: picking, title: pickTitle, activeTitle: "Done Picking", activeIcon: "checkmark",
                             action: toggle).disabled(!picking && !canPick)
        }
    }

    private func addBodyMenu(_ title: String = "Add Body", options: [EvaluatedBody], disabled: Bool,
                             add: @escaping (BodyVersion) -> Void) -> some View {
        let names = document.bodyDisplayNames
        return Menu(title, systemImage: "plus") {
            ForEach(options, id: \.version) { body in
                Button(names.label(for: body.id, includingVisibility: true)) { add(body.version) }
            }
        }.disabled(disabled)
    }

    private func bodyListRow<Extra: View>(_ title: String, accessibility: String? = nil, version: BodyVersion,
                                          choices: [EvaluatedBody], removeTitle: String, removeHelp: String,
                                          issueField: ModelInputError.Field = .target,
                                          select: @escaping @MainActor @Sendable (BodyVersion) -> Void, remove: @escaping () -> Void,
                                          @ViewBuilder extra: () -> Extra = { EmptyView() }) -> some View {
        let names = document.bodyDisplayNames
        let issue = document.inputIssue?.subshapeKey == version.bodyId.description ? document.inputIssue : nil
        return HStack(spacing: 7) {
            Picker(title, selection: bound(version, select)) {
                if !choices.contains(where: { $0.version == version }) {
                    Text("Unavailable · \(names.label(for: version.bodyId))").tag(version).disabled(true)
                }
                ForEach(choices, id: \.version) { Text(names.label(for: $0.id, includingVisibility: true)).tag($0.version) }
            }
            .accessibilityLabel(accessibility ?? title)
            extra()
            Button(removeTitle, systemImage: "minus.circle", action: remove).labelStyle(.iconOnly).help(removeHelp)
        }
        .inputFeedback(issue?.fields.contains(issueField) == true ? issue?.message : nil, tint: style.invalid)
    }

    private func gearSection<Content: View>(_ section: GearSection, @ViewBuilder contents: @escaping () -> Content) -> some View {
        let expanded = Binding(get: { gearSections.contains(section) }, set: { show in
            openGearSections = show ? gearSections.union([section]) : gearSections.subtracting([section])
        })
        return VStack(spacing: 8) {
            Divider()
            DisclosureGroup(isExpanded: expanded) {
                VStack(alignment: .leading, spacing: 10, content: contents).padding(.vertical, 8)
            } label: {
                Text(section.rawValue).font(.headline).padding(.vertical, 5)
            }
        }
    }

    @State private var showsPatternPositions = false
    @State private var showsSweepRoute = false
    @State private var showsPatternRoute = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(document.editingGear == nil ? command.kind.rawValue : "Edit Gear")
                                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                                .modelInput(.support, issue: document.inputIssue, tint: style.invalid)
                            Spacer(minLength: 2)
                            LearningHelpButton(LearningHelp.topic(for: command.kind))
                        }
                        if document.editingGear != nil, let name = command.name {
                            Text(name).foregroundStyle(.secondary)
                        }
                        if command.kind == .loft { loftFields }
                        else if command.kind == .sweep { sweepFields }
                        else if command.kind.usesProfile && !command.kind.patternsBodies {
                            profileFields.disabled(document.isPickingProfileCutTargets || document.isPickingProfileJoinTargets)
                        }
                        if command.sketchHandoffFaceTarget == nil {
                            if command.isProfileCut { profileCutScopeFields }
                            if command.isProfileJoin { profileJoinScopeFields }
                            if command.kind != .sweep && command.kind != .loft && command.accepts(.target) {
                                bodyRoleField(.target).disabled(document.isPickingBooleanTools)
                            }
                        }
                        if command.acceptsSweepExtent {
                            let extents = ExtrudeParameters.Extent.allCases.filter {
                                (command.isExtrudedCut || $0 != .throughAll) && (!command.isScopedProfileOperation || $0 != .toFace)
                            }
                            Picker(command.isExtrudedCut ? "Depth" : "Extent", selection: binding(command.sweepExtent, document.setSweepExtent)) {
                                ForEach(extents, id: \.self) { Text($0.title).tag($0) }
                            }.disabled(document.isPickingProfileCutTargets || document.isPickingProfileJoinTargets)
                        }
                        if command.kind == .fillet {
                            Picker("Method", selection: binding(command.variableFillet ? 1 : command.cornerFillet ? 2 : 0, { mode in
                                if mode == 1 { document.setVariableFillet(true) }
                                else {
                                    document.changeCommand {
                                        $0.variableFillet = false
                                        $0.setCornerFillet(mode == 2, unit: document.unit)
                                    }
                                }
                            })) {
                                Text("Constant Radius").tag(0)
                                Text("Variable Radius").tag(1)
                                Text("Three-Edge Corner").tag(2)
                            }
                        }
                        if command.kind.usesEdges { edgeFields }
                        if let hole = command.hole { holeFields(hole) }
                        else if command.kind == .boolean { booleanFields }
                        else if command.kind.usesRigidPlacement { transformFields }
                        else if command.kind == .fittedPart { fittedPartFields }
                        else if command.kind == .bodyScale { bodyScaleFields }
                        else if command.kind == .bodyPattern { bodyPatternPlaneFields }
                        else if command.kind == .pathPattern { pathPatternFields }
                        else if command.kind == .pointPattern { pointPatternFields }
                        else if command.kind == .repeatFeature { featureRepeatFields }
                        else if command.kind.usesSolidPlane { solidPlaneFields }
                        else if command.kind == .shell { shellFields }
                        else if command.kind == .draft { draftFields }
                        else if command.kind == .thread { threadFields }
                        else if command.kind == .sheetMetal { sheetMetalFields }
                        else if command.kind == .fastenerBlank { fastenerBlankFields }
                        else if command.kind == .leadScrew { leadScrewFields }
                        else if command.kind == .spurGear { spurGearFields }
                        else if command.kind == .gearRack { gearRackFields }
                        else if command.kind == .helicalCoil { helicalCoilFields }
                        else if command.kind == .matchingNut { matchingNutFields }
                        else if command.kind == .chamfer { chamferFields }
                        else if command.cornerFillet { cornerFilletFields }
                        else if command.variableFillet { variableFilletFields }
                        else if command.kind == .revolve { revolveAngleFields }
                        else if command.isToFace { sweepEndFaceFields }
                        else if command.usesTwoSidedDepth { twoSidedDepthFields }
                        else if command.kind != .loft && command.kind != .sweep && !command.isThroughCut { modelAmount }
                        if command.acceptsExtrudeDraftAngle {
                            angleDim("Draft Angle", label: "Draft angle", input: .extrudeDraftAngle)
                                .help("Taper a circle, rounded rectangle or convex polygon with 3 to 16 sides. The start outline stays fixed.")
                            note("Positive narrows toward the end. Negative widens.", wraps: false)
                        } else if command.hasInactiveExtrudeDraftAngle {
                            note("Draft Angle is inactive with these settings. Use Fixed Depth, Solid Profile, and Normal or Reverse.", wraps: false)
                        }
                        if command.supportsPattern { patternFields.disabled(document.isPickingHoleStock) }
                        if document.canApplyPreview && document.editingGear == nil { previewGeometry }
                        if !document.previewFeatureRepeats.isEmpty {
                            featureRepeatPreviewFeedback(document.previewFeatureRepeats)
                        } else {
                            if !document.previewScopedCutRemovals.isEmpty { scopedCutPreviewFeedback }
                            if let join = document.previewScopedProfileJoin { scopedJoinPreviewFeedback(join) }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .onGeometryChange(for: CGFloat.self, of: { $0.size.height }) { _ in
                    // A compact split can remount the inspector after validation.
                    if let field = document.inputIssue?.fields.first, document.numericInput(field, for: command) != nil {
                        scroll.scrollTo(field, anchor: .center)
                    }
                }
                .onChange(of: document.inputIssue, initial: true) { previous, issue in
                    if command.kind == .spurGear, let field = issue?.fields.first {
                        openGearSections = gearSections.union([GearSection(field: field)])
                    }
                    if command.kind == .loft, let key = issue?.subshapeKey,
                       let section = command.loftProfiles.firstIndex(where: { $0?.description == key }) {
                        scroll.scrollTo("loft-section-\(section)", anchor: .center)
                    } else if command.kind == .boolean, let key = issue?.subshapeKey,
                              let tool = command.booleanTools.first(where: { $0.bodyId.description == key }) {
                        scroll.scrollTo(tool, anchor: .center)
                    } else if command.isScopedProfileOperation, let key = issue?.subshapeKey,
                              let target = command.profileOperationTargets.first(where: { $0.bodyId.description == key }) {
                        if command.isScopedProfileJoin, target == command.profileJoinTargets.first {
                            scroll.scrollTo("profile-join-primary", anchor: .center)
                        } else { scroll.scrollTo(target, anchor: .center) }
                    } else if command.kind == .hole, let issue, issue.fields.contains(.target) {
                        let stocks = command.isSketchPlaneHole ? command.sketchHoleTargets : command.additionalHoleTargets
                        if let target = stocks.first(where: { $0.bodyId.description == issue.subshapeKey }) {
                            scroll.scrollTo(target, anchor: .center)
                        } else if command.isSketchPlaneHole || (command.isScopedHole && issue.subshapeKey == nil) {
                            scroll.scrollTo("hole-stock", anchor: .center)
                        } else { scroll.scrollTo("hole-entry", anchor: .center) }
                    } else if command.kind == .repeatFeature, let issue, issue.fields.contains(.target) {
                        if let target = command.repeatTargets.first(where: { $0.bodyId.description == issue.subshapeKey }) {
                            scroll.scrollTo(target, anchor: .center)
                        } else { scroll.scrollTo("feature-repeat-stock", anchor: .center) }
                    } else if let key = issue?.subshapeKey, command.hole?.sketchCenters.contains(where: { $0.description == key }) == true {
                        scroll.scrollTo("hole-layout-centers", anchor: .center)
                    } else if let field = issue?.fields.first, field != previous?.fields.first {
                        scroll.scrollTo(field, anchor: .center)
                    }
                }
                .onChange(of: document.edgeInspection?.pick) { _, pick in if pick != nil { scroll.scrollTo("inspectedEdge", anchor: .top) } }
                .onChange(of: modelFocus?.token, initial: true) { _, _ in
                    if let modelFocus, modelFocus.feature == command.id { scroll.scrollTo(modelFocus.field, anchor: .center) }
                }
            }
            if let error = document.error ?? document.inputIssue?.message,
               !(command.kind == .spurGear && document.inputIssue?.fields.first == .gearSpokeCount && gearSections.contains(.web)) {
                ErrorBanner(message: error, icon: "exclamationmark.circle.fill",
                            tint: contrast == .increased ? Color.primary : Color.red, prefix: "Error: ", accessibilityID: "command-error",
                            helpTopic: LearningHelp.topic(for: command.kind))
            }
            let tangentCount = document.missingTangentEdgeCount
            if tangentCount > 0 {
                Button(tangentCount == 1 ? "Add 1 Tangent Edge" : "Add \(tangentCount) Tangent Edges", action: document.addMissingTangentEdges)
            }
            if document.canApplyPreview, let feedback = document.preview?.result.patternCutDiagnostics[command.id],
               let pattern = try? command.repetitionPattern(unit: document.unit) {
                PatternFeedbackView(feedback: feedback, pattern: pattern, tint: style.count)
            }
            if let removed = document.previewRemovedVolume {
                LabeledContent("Material removed", value: document.unit.formatVolume(removed)).font(.caption).monospacedDigit()
            } else if let added = document.previewScopedProfileJoin?.addedVolume ?? document.previewAddedVolume {
                LabeledContent("Material added", value: document.unit.formatVolume(added)).font(.caption).monospacedDigit()
            }
            if document.preview != nil, let fitPreviewTitle {
                Button(fitPreviewTitle, systemImage: "viewfinder", action: document.fitSelection)
                    .disabled(!document.canFitSelection)
            }
            if let original = document.editingGear {
                Divider()
                if let old = original.spokes?.count, let new = try? command.resolvedSpurGear(unit: document.unit).spokes?.count, old != new {
                    LabeledContent("Spokes", value: "\(old) → \(new)").fontWeight(.semibold)
                }
                if document.canApplyPreview {
                    Label(document.reviewView == .current ? "Showing current gear" : "Preview ready", systemImage: "checkmark")
                        .foregroundStyle(style.linear)
                } else if document.isPreviewing {
                    Label("Updating preview…", systemImage: "arrow.clockwise").foregroundStyle(.secondary)
                } else if document.preview != nil {
                    Text("Showing previous preview").foregroundStyle(style.count)
                }
            }
            HStack {
                Button("Cancel", action: document.cancelEditing)
                Spacer()
                if document.editingGear == nil, document.preview != nil || document.isPreviewing {
                    Button("Show Inputs", action: document.showCommandInputs)
                        .disabled(document.repeatArrangementDrag != nil)
                }
                if document.preview != nil || document.isPreviewing {
                    Button(document.featureInsertion == nil ? "Apply" : "Review Insertion", action: document.applyPreview)
                        .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!document.canApplyPreview)
                } else {
                    if document.isPlacingHolePoint { ProgressView().controlSize(.small).accessibilityLabel("Placing point on face") }
                    Button("Preview", action: document.previewCommand).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(!document.canPreviewCommand)
                }
            }
        }.padding(14)
    }

    private var fitPreviewTitle: String? {
        if command.isScopedHole || command.isSketchPlaneHole { return "Fit Hole Stock" }
        if command.isScopedProfileCut { return "Fit Cut Targets" }
        if command.isScopedProfileJoin { return "Fit Join Bodies" }
        return switch command.kind {
        case .bodyPattern, .pathPattern, .pointPattern, .repeatFeature: "Fit Pattern"
        case .bodyMirror: "Fit Mirror"
        case .bodyInstance: "Fit Source and Instance"
        case .fittedPart: "Fit Source and Part"
        case .matchingNut: "Fit Screw and Nut"
        case .bodySplit: "Fit Split"
        default: nil
        }
    }

    @ViewBuilder private var profileFields: some View {
        if command.acceptsThinWall && command.sketchHandoff == nil {
            Picker("Cross Section", selection: binding(command.usesThinWall, document.setUsesThinWall)) {
                Text("Solid Profile").tag(false); Text("Thin Wall").tag(true)
            }
        }
        VStack(alignment: .leading, spacing: 8) {
            if command.sketchHandoff != nil, let id = command.profile,
               let name = document.authoringPart.package.manifest.features.first(where: { $0.id == id })?.name {
                LabeledContent("Sketch", value: name)
            } else {
                Picker(command.usesThinWall ? "Path" : "Profile", selection: binding(command.profile, document.setCommandProfile)) {
                    Text("Select a sketch").tag(nil as CADID?); profileOptions()
                }
            }
            if document.canEditCommandProfile {
                let title = command.sketchHandoff != nil ? "Edit Sketch" : command.usesThinWall ? "Edit Path" : "Edit Profile"
                Button(title, systemImage: "square.and.pencil", action: document.editCommandProfile)
                    .disabled(document.isWorking || document.fileFinalizing)
            }
            if command.acceptsSelectedContours && command.profile != nil {
                if command.sketchHandoff == nil {
                    Picker("Profile Geometry", selection: binding(command.profileGeometryMode, document.setProfileGeometry)) {
                        Text("Whole Sketch").tag(ModelCommand.ProfileGeometryMode.whole)
                        Text("Selected Contours").tag(ModelCommand.ProfileGeometryMode.contours)
                        Text("Selected Region").tag(ModelCommand.ProfileGeometryMode.region)
                    }
                }
                if let selected = command.profileCurveIDs { profileContourFields(selected: Set(selected)) }
                if command.usesProfileRegion { profileRegionFields }
            }
        }.modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
        if command.usesThinWall { thinWallFields }
        if command.sketchHandoff == nil && document.showsModelInputs && (command.usesThinWall || command.profileGeometryMode == .whole) {
            note(command.usesThinWall ? "Pick one open or closed path of lines and tangent arcs, or one circle. Line corners are mitered."
                 : command.kind != .revolve || command.revolveAxisSource != .constructionLine ? "Pick a visible sketch to change the profile."
                 : "Pick a profile or an amber construction axis.", wraps: false)
        }
        if let stock = command.sketchHandoffFaceTarget {
            LabeledContent("Supporting Body", value: document.bodyDisplayNames.label(for: stock.bodyId))
            Picker("Result", selection: binding(command.mode, document.setSketchHandoffFaceOperation)) {
                if command.mode == .newBody { Text("Choose an operation").tag(ExtrudeParameters.Mode.newBody) }
                Text("Add Material").tag(ExtrudeParameters.Mode.join); Text("Remove Material").tag(ExtrudeParameters.Mode.cut)
            }.accessibilityIdentifier("finish-sketch-face-operation")
        } else if command.kind != .cut {
            Picker("Result", selection: field(\.mode)) { ForEach(ExtrudeParameters.Mode.allCases, id: \.self) { Text($0.title).tag($0) } }
        }
        if command.kind == .revolve {
            revolveAxisFields
            enumPicker("Direction", selection: binding(command.revolveDirection, document.setRevolveDirection))
                .pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("revolve-direction")
        } else {
            if command.acceptsSweepExtent {
                Picker("Start", selection: binding(command.usesStartOffset, document.setUsesStartOffset)) {
                    Text("Sketch Plane").tag(false); Text("Offset Plane").tag(true)
                }.help("In Offset Plane mode, the amber outline in Show Inputs marks the start plane.")
                if command.usesStartOffset {
                    unitDim("Start Offset", label: "Start offset", input: .startOffset)
                    note("Positive offset follows the sketch normal.", wraps: false)
                }
            }
            Picker("Direction", selection: binding(command.direction, document.setSweepDirection)) {
                ForEach(ExtrudeParameters.Direction.allCases.filter { $0.supports(command.sweepExtent) }, id: \.self) { dir in
                    Text(dir.title(for: command.sweepExtent)).tag(dir)
                }
            }
        }
    }

    private var thinWallFields: some View {
        let options = document.thinWallPlacementOptions, placement = command.thinWallPlacement
        return VStack(alignment: .leading, spacing: 7) {
            unitDim("Wall Thickness", label: "Thin wall thickness", input: .thinWallThickness)
            if !options.contains(placement) || document.thinWallAnchorMissing {
                Label("The saved wall direction is unavailable on this path.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(style.invalid)
                HStack {
                    if options.contains(placement), document.thinWallAnchorMissing {
                        Button("Use Current Direction") { document.setThinWallPlacement(placement) }
                    }
                    Button("Reset to Centered") { document.setThinWallPlacement(.centered) }
                }.controlSize(.small)
            } else if options.count > 1 {
                HStack {
                    Text("Wall Side"); Spacer()
                    if placement != .centered {
                        Button("Flip Side", systemImage: "arrow.left.arrow.right", action: document.flipThinWallPlacement)
                            .buttonStyle(.borderless).controlSize(.small)
                            .help("Move the full thickness to the other side of the path.")
                    }
                }
                Picker("Wall Side", selection: binding(command.thinWallPlacement, document.setThinWallPlacement)) {
                    ForEach(options, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                let detail = switch placement {
                case .centered: "Half the thickness extends on each side of the path."
                case .inside: "The sketch defines the outside boundary. The wall extends inward."
                case .outside: "The sketch defines the inside boundary. The wall extends outward."
                case .left, .right: "Left and right follow the arrow in Show Inputs, viewed from the sketch’s positive normal."
                }
                note(detail, wraps: false)
            }
            if command.kind == .revolve { note("Keep the full wall on one side of the revolve axis.", wraps: false) }
        }
    }

    private var profileRegionFields: some View {
        let options = document.profileRegionOptions, unit = document.unit
        return VStack(alignment: .leading, spacing: 7) {
            Picker("Region", selection: binding(command.profileRegion, document.setSelectedProfileRegion)) {
                Text("Select a region").tag(nil as SketchRegionReference?)
                if let reference = command.profileRegion, !options.contains(where: { $0.reference == reference }) {
                    Text("Missing region").tag(Optional(reference))
                }
                ForEach(Array(options.enumerated()), id: \.element.id) { index, region in
                    let area = Dimensions.formatMeasurement(region.area / (unit.multiplier * unit.multiplier), fractionDigits: 3)
                    Text("Region \(index + 1) · \(area) \(unit.rawValue)²").tag(Optional(region.reference))
                }
            }
            PickToggleButton(active: document.isPickingProfileRegion, title: "Pick Region",
                             activeTitle: "Done Picking", activeIcon: "checkmark", action: document.toggleProfileRegionPicking)
                .disabled(options.isEmpty || document.fileFinalizing).accessibilityIdentifier("pick-profile-region")
            if let issue = document.profileRegionIssue { Text(issue).font(.caption).foregroundStyle(style.invalid) }
            else if document.isPickingProfileRegion { note("Click inside a closed region in the viewport.", wraps: false) }
        }
    }

    private func profileContourFields(selected: Set<CADID>) -> some View {
        let contours = document.profileContourOptions
        let sketch = command.profile.flatMap { document.authoringPart.sketches[$0]?.solution.sketch }
        let unavailable = document.unavailableProfileCurves(among: contours)
        let rows = LazyVStack(alignment: .leading, spacing: 5) {
            ForEach(Array(contours.enumerated()), id: \.element.id) { index, contour in
                let included = contour.entities.allSatisfy(selected.contains)
                Toggle("Contour \(index + 1) · \(contour.kindLabel)", isOn: Binding(get: { included }, set: {
                    if $0 != included { document.toggleProfileContour(contour.id) }
                })).toggleStyle(.checkbox).accessibilityIdentifier("extrusion-contour-\(index + 1)")
            }
        }
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                PickToggleButton(active: document.isPickingProfileContour, title: "Pick Contours",
                                 activeTitle: "Done Picking", activeIcon: "checkmark", action: document.toggleProfileContourPicking)
                    .disabled(contours.isEmpty && !document.isPickingProfileContour)
                    .help("Click a contour boundary in the viewport to include or exclude it")
                Button("Clear Contours", action: document.clearProfileContours).disabled(selected.isEmpty)
            }
            if let sketch, !unavailable.isEmpty {
                unavailableContourFields(unavailable, in: sketch)
            }
            if sketch == nil {
                Text("Restore the profile sketch or choose a different one.").font(.caption).foregroundStyle(.secondary)
            } else if contours.isEmpty {
                Text("Edit the sketch to close a contour.").font(.caption).foregroundStyle(.secondary)
            } else {
                if contours.count > 5 { ScrollView { rows }.frame(maxHeight: 125) } else { rows }
                if !document.isPickingProfileContour {
                    Text("Select an outer and inner contour together to leave an opening.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.disabled((document.isWorking && !document.isPreviewing) || document.fileFinalizing)
    }

    private func unavailableContourFields(_ unavailable: Set<CADID>, in sketch: SketchDraft) -> some View {
        let remaining = sketch.entities.enumerated().filter { unavailable.contains($0.element.id) }
        let missing = unavailable.count - remaining.count
        return VStack(alignment: .leading, spacing: 5) {
            DisclosureGroup {
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        if missing > 0 { Text(missing == 1 ? "1 curve missing from the sketch" : "\(missing) curves missing from the sketch") }
                        ForEach(remaining, id: \.element.id) { index, curve in
                            LabeledContent("\(curve.curve.kind.rawValue.capitalized) \(index + 1)",
                                           value: curve.construction ? "Construction" : "Incomplete contour")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(.secondary)
                }.frame(maxHeight: 88)
            } label: {
                Label(unavailable.count == 1 ? "1 unavailable selected curve" : "\(unavailable.count) unavailable selected curves",
                      systemImage: "exclamationmark.link").foregroundStyle(style.invalid)
            }
            Button("Remove Unavailable Curves", action: document.removeUnavailableProfileCurves)
                .help("Keep the complete selected contours")
        }.font(.caption)
    }

    private var revolveAxisFields: some View {
        VStack(alignment: .leading, spacing: 7) {
            enumPicker("Axis", selection: Binding(get: { command.revolveAxisSource }, set: { @MainActor in document.setRevolveAxisSource($0) }))
            switch command.revolveAxisSource {
            case .constructionLine:
                let axes = document.axes(in: command.profile)
                Picker("Line", selection: field(\.axis)) {
                    Text("Select a construction line").tag(nil as CADID?)
                    if let axis = command.axis, !axes.contains(where: { $0.id == axis }) { Text("Missing construction line").tag(Optional(axis)).disabled(true) }
                    ForEach(Array(axes.enumerated()), id: \.element.id) { Text("Construction line \($0 + 1)").tag(Optional($1.id)) }
                }.modelInput(.axis, issue: document.inputIssue, tint: style.invalid)
                if document.showsModelInputs && command.profile != nil && axes.isEmpty {
                    Text("Choose a sketch axis or edit the profile to add a construction line.").font(.caption).foregroundStyle(.secondary)
                }
            case .sketchX, .sketchY:
                Text(command.revolveAxisSource == .sketchX ? "Positive angles turn about sketch +X." : "Positive angles turn about sketch +Y.")
                    .font(.caption).foregroundStyle(.secondary)
            case .referenceEdge:
                let options = document.revolveAxisEdgeOptions(for: command), names = document.bodyDisplayNames
                Picker("Edge", selection: Binding(get: { command.revolveAxisEdge }, set: { edge in
                    if let edge { document.setRevolveAxisEdge(edge.body, key: edge.key) } else { document.clearRevolveAxisEdge() }
                })) {
                    Text("Select an edge").tag(nil as ModelCommand.EdgeSlot?)
                    if let selected = command.revolveAxisEdge, !options.contains(where: { $0.id == selected }) {
                        Text(document.revolveAxisEdgeLabel(selected)).tag(Optional(selected)).disabled(true)
                    }
                    ForEach(options) { option in
                        Text("\(names.label(for: option.id.body.bodyId, includingVisibility: true)) · Edge \(option.ordinal)").tag(Optional(option.id))
                    }
                }.modelInput(.axis, issue: document.inputIssue, tint: style.invalid)
                HStack(spacing: 7) {
                    PickToggleButton(active: document.isPickingRevolveAxisEdge, title: "Pick Axis Edge", activeTitle: "Cancel Pick",
                                     action: document.toggleRevolveAxisEdgePicking)
                        .disabled(!document.isPickingRevolveAxisEdge && !document.canPickRevolveAxisEdge)
                        .help("Pick a straight edge in the profile plane")
                    if document.isPickingRevolveAxisEdge {
                        Button("Fit Axis Choices", systemImage: "viewfinder", action: document.fitRevolveAxisChoices)
                            .disabled(!document.canFitRevolveAxisChoices)
                    }
                }
                if options.isEmpty { Text("No straight reference edges lie in this sketch plane.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var cornerFilletFields: some View {
        unitDim("Corner Radius", label: "Corner radius", input: .amount)
        ForEach(0..<3, id: \.self) { i in
            unitDim("Edge \(i + 1) Radius", label: "Edge \(i + 1) radius", input: .cornerRadius(i))
            unitDim("Setback", label: "Edge \(i + 1) setback", input: .cornerSetback(i))
        }
        note("Pick three edges meeting at one vertex. In pick order, set the radius each edge reaches at its setback from that corner.")
    }

    @ViewBuilder private var edgeFields: some View {
        if let body = document.edgeTarget(for: command) {
            missingEdgeControls(in: body)
            if let scope = document.finishFaceEdgeScope {
                let title = scope == .outer ? "Outer Perimeter" : "All Boundary Loops"
                HStack {
                    Text(title).font(.subheadline.weight(.medium))
                    Spacer()
                    Button("Cancel Picking", action: document.stopFinishFaceEdgePicking)
                }
                PlanarFacePicker(title: "Add edges from face", selection: Binding(get: { nil }, set: {
                    if let key = $0 { document.addFinishFaceEdges(key) }
                }), mesh: body.scene.mesh)
                .disabled(document.isWorking)
            } else {
                let prompt = command.replacingEdgeIndex != nil ? "Select a replacement in the viewport or list."
                    : command.variableFillet ? "Select a straight edge or arc. The fillet follows the open tangent chain."
                    : "Select edges in the viewport or list."
                Text(prompt).font(.caption).foregroundStyle(.secondary)
                if !command.variableFillet {
                    if command.kind == .chamfer && command.chamferMethod == .symmetric && command.edgeSlots.isEmpty {
                        Menu("Break Sharp Edges",systemImage:"cube") {
                            ForEach(EdgeBreakScope.allCases,id:\.self) { scope in
                                let keys = try? scope.references(in:body.scene.mesh)
                                Button("\(scope.title) · \(keys?.count ?? 0)") {
                                    guard let keys else { return }
                                    document.changeCommand(livePreview:true) { draft in
                                        guard draft.id == command.id, draft.edgeSlots.isEmpty else { return }
                                        draft.edgeSlots = keys.map { ModelCommand.EdgeSlot(body:body.version,key:$0) }
                                        draft.amount = "0.1 mm"
                                    }
                                }.disabled(keys == nil)
                            }
                        }.disabled(document.isWorking || !command.hasLiteralLength(.amount, unit:document.unit) || document.part.package.manifest.features.contains(where: { $0.id == command.id }))
                            .help("Start a 0.1 mm edge break. Excludes tangent edges and seams. Review the selected edges before Apply.")
                    }
                    Menu("Add Face Edges", systemImage: "square.on.square") {
                        Button("Outer Perimeter") { document.beginFinishFaceEdgePicking(.outer) }
                        Button("All Boundary Loops") { document.beginFinishFaceEdgePicking(.all) }
                    }
                    .disabled(!document.canPickFinishFaceEdges)
                    .help("Add a planar face’s outer edges, or include its interior loops")
                }
                if let inspection = document.edgeInspection { edgeInspectionDetails(inspection, body: body).id("inspectedEdge") }
                edgeList(body: body).modelInput(.edges, issue: document.inputIssue, tint: style.invalid)
            }
        } else if !command.edgeSlots.isEmpty {
            Label("Choose an available target before replacing edges.", systemImage: "exclamationmark.link").font(.caption).foregroundStyle(style.count)
        }
    }

    private var variableFilletFields: some View {
        let count = command.filletStationCount, limit = VariableFilletParameters.maxStations
        return VStack(alignment: .leading, spacing: 8) {
            FilletRadiusGraph(document:document,command:command)
            unitDim("Start Radius", label: "Start Radius", input: .amount)
            ForEach(0..<count, id: \.self) { filletStationFields(at: $0) }
            HStack {
                Button("Add Station", systemImage: "plus", action: document.appendFilletStation)
                    .disabled(command.suggestedFilletStation(at: count, unit: document.unit) == nil)
                    .help("Add a radius between the last position and the end of the path.")
                Spacer(); note("\(count) of \(limit)", wraps: false)
            }
            note(count == 0 ? "Add stations to control the radius along the path."
                 : "Enter increasing positions from 1% to 99% of the full path. Swap Ends reverses the profile.", wraps: false)
            unitDim("End Radius", label: "End Radius", input: .filletEndRadius)
            if document.isCheckingVariableFilletEndpoints { ProgressView("Checking the fillet path…").controlSize(.small) }
            else if let issue = document.variableFilletEndpointIssue { Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(style.invalid) }
            else if let contour = document.variableFilletContour {
                if contour.edgeCount > 1 { Label("Continues across \(contour.edgeCount) tangent edges", systemImage: "link").font(.caption).foregroundStyle(.secondary) }
                if document.orientedVariableFilletEndpoints != nil {
                    Button("Swap Ends", systemImage: "arrow.left.arrow.right", action: document.swapVariableFilletEnds)
                        .help("Measure the entire radius profile from the opposite end of the path.")
                } else {
                    Button("Use Current Ends", action: document.useCurrentVariableFilletEnds)
                        .help("Replace the saved endpoints with the current ends of the fillet path")
                }
            }
        }.modelInput(.support, issue: document.inputIssue, tint: style.invalid)
    }

    private func filletStationFields(at index: Int) -> some View {
        let number = index + 1
        return VStack(alignment: .leading, spacing: 6) {
            Divider()
            HStack {
                Text("Station \(number)").font(.subheadline.weight(.semibold)); Spacer()
                Button("Insert Before", systemImage: "plus.circle") { document.insertFilletStation(at: index) }
                    .disabled(command.suggestedFilletStation(at: index, unit: document.unit) == nil)
                    .accessibilityLabel("Insert before station \(number)").help("Insert a station before station \(number).")
                Button("Remove Station", systemImage: "minus.circle") { document.removeFilletStation(at: index) }
                    .labelStyle(.iconOnly).accessibilityLabel("Remove station \(number)").help("Remove station \(number).")
            }.buttonStyle(.borderless).controlSize(.small)
            labeledDimension("Position (%)", label: "Station \(number) position", input: .filletPercent(at: index), maxWidth: 130)
            unitDim("Radius", label: "Station \(number) radius", input: .filletRadius(at: index))
        }
    }

    private var chamferFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            enumPicker("Method", selection: binding(command.chamferMethod, document.setChamferMethod))
            if command.usesChamferReferenceFace {
                chamferReferenceFields
                unitDim("Reference Distance", label: "Reference face distance", input: .amount)
                if command.chamferMethod == .distanceAngle {
                    angleDim("Bevel Angle", label: "Bevel angle", input: .chamferAngle)
                    note("The angle is measured from the reference face to the bevel.")
                } else {
                    unitDim("Other Distance", label: "Other face distance", input: .otherChamferDistance)
                }
            } else { modelAmount }
        }
    }

    private var chamferReferenceFields: some View {
        let faces = document.chamferReferenceFaces, body = document.edgeTarget(for: command)
        let current = command.chamferReferenceFace.map { body?.scene.mesh.preferredFaceReference($0) ?? $0 }
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Picker("Reference Face", selection: Binding(get: { current }, set: { if let key = $0 { document.setChamferReferenceFace(key) } })) {
                    if let current {
                        if !faces.contains(where: { $0.key == current }) { Text("Unavailable face").tag(Optional(current)).disabled(true) }
                    } else { Text("Select a face").tag(nil as String?).disabled(true) }
                    ForEach(faces, id: \.key) { Text("Face \($0.ordinal)").tag(Optional($0.key)) }
                }.disabled(faces.isEmpty || !document.canPickModelPlaneFace)
                PickToggleButton(active: document.isPickingModelPlaneFace, title: "Pick Reference Face",
                                 activeTitle: "Cancel Face Pick", iconOnly: true, action: document.toggleModelPlaneFacePicking)
                    .disabled(!document.isPickingModelPlaneFace && !document.canPickModelPlaneFace)
            }
            if document.isCheckingChamferReferenceFaces { ProgressView("Checking edge adjacency…").controlSize(.small) }
            else if let issue = document.chamferReferenceIssue { Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(style.invalid) }
            else if command.edgeSlots.isEmpty { Text("Select edges to find their shared planar faces.").font(.caption).foregroundStyle(.secondary) }
            else if faces.isEmpty, let body, command.missingEdgeIndices(in: body).isEmpty {
                Text("The selected edges have no shared planar face.").font(.caption).foregroundStyle(.secondary)
            }
        }.modelInput(.support, issue: document.inputIssue, tint: style.invalid)
    }

    private var booleanFields: some View {
        let picking = document.isPickingBooleanTools, options = document.booleanToolChoices(for: command)
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Operation", selection: field(\.operation)) {
                ForEach(BooleanOperation.allCases, id: \.self) { Text($0.title).tag($0) }
            }.help("Union combines the bodies. Cut removes all tool volumes. Intersect keeps the volume shared by every body.").disabled(picking)
            bodyListHeader("Tools", count: command.booleanTools.count, picking: picking, pickTitle: "Pick Tools",
                           canPick: document.canPickBody(for: .tool), toggle: document.toggleBooleanToolPicking)
            ForEach(command.booleanTools.indices, id: \.self) { index in
                let version = command.booleanTools[index]
                bodyListRow("Tool \(index + 1)", version: version,
                            choices: document.booleanToolChoices(for: command, replacing: index),
                            removeTitle: "Remove Tool \(index + 1)", removeHelp: "Remove this tool from the Boolean",
                            issueField: .tool, select: { document.setBooleanTool($0, at: index) },
                            remove: { document.setBooleanTool(nil, at: index) }).id(version)
            }
            HStack {
                addBodyMenu("Add Tool", options: options,
                            disabled: options.isEmpty || command.booleanTools.count >= Feature.booleanToolLimit,
                            add: { document.setBooleanTool($0) })
                    .modelInput(.tool, issue: command.booleanTools.isEmpty ? document.inputIssue : nil, tint: style.invalid)
                if document.showsModelInputs {
                    Button("Fit Operands", systemImage: "viewfinder", action: document.fitSelection).disabled(!document.canFitSelection)
                }
            }
            Toggle("Use Cell Partition", isOn: field(\.partitionBoolean))
                .help("Split all operands into cells and merge the selected material. Useful with overlapping tools.")
                .disabled(picking)
            Toggle("Keep Tools", isOn: field(\.keepBooleanTool))
                .help("Retain the selected tools as separate bodies for later features").disabled(picking)
        }
    }

    private var profileCutScopeFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Cut Scope", selection: binding(command.isScopedProfileCut, document.setProfileCutScope)) {
                Text("Single Body").tag(false)
                Text("Multiple Bodies").tag(true).disabled(!command.supportsMultipleProfileCutTargets)
            }
            .help(command.isExtrudedCut ? "Choose the bodies this profile cuts. Multiple Bodies uses Fixed Depth or Through All."
                                       : "Choose the bodies this Revolve cuts.")
            .disabled(document.isPickingProfileCutTargets)
            profileCaptureControls
            if command.isScopedProfileCut { profileCutTargetFields }
        }
    }

    private var profileJoinScopeFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Join Scope", selection: binding(command.isScopedProfileJoin, document.setProfileJoinScope)) {
                Text("Single Body").tag(false)
                Text("Connected Bodies").tag(true).disabled(!command.supportsMultipleProfileJoinTargets)
            }
            .help(command.kind == .extrude ? "Join several bodies into one solid using Fixed Depth." : "Join several bodies into one solid.")
            .disabled(document.isPickingProfileJoinTargets)
            profileCaptureControls
            if command.isScopedProfileJoin { profileJoinTargetFields }
        }
    }

    private var profileCaptureControls: some View {
        let (help, identifier) = if command.isSketchPlaneHole {
            ("Find earlier stock that overlaps the drill volume from the selected centers. Preview checks the holes in each body.", "capture-intersecting-hole-targets")
        } else if command.isProfileJoin {
            ("Find earlier bodies that overlap the profile tool. Pick bodies that only touch it by hand.", "capture-intersecting-join-targets")
        } else {
            ("Find earlier bodies that overlap the cutting tool. Preview checks the resulting cuts.", "capture-intersecting-cut-targets")
        }
        return VStack(alignment: .leading, spacing: 5) {
            if document.isCapturingIntersectingProfileTargets {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Checking intersections…").font(.caption).foregroundStyle(style.secondary)
                    Spacer()
                    Button("Cancel Capture", action: document.cancelIntersectingProfileTargetCapture)
                }
            } else {
                Button("Capture Intersecting Targets", systemImage: "scope") { _ = document.captureIntersectingProfileTargets() }
                    .help(help).disabled(!document.canCaptureIntersectingProfileTargets).accessibilityIdentifier(identifier)
            }
            if let feedback = document.intersectingProfileTargetCaptureFeedback { note(feedback) }
        }
    }

    private func canPickBodies(holding targets: [BodyVersion]) -> Bool {
        let visible = Set(document.authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
        let held = Set(targets)
        return document.commandBodies(for: command).contains { visible.contains($0.id) || held.contains($0.version) }
    }

    private var profileJoinTargetFields: some View {
        let options = document.profileJoinTargetChoices(in: command), limit = Feature.profileCutTargetCount
        let names = document.bodyDisplayNames, issue = document.inputIssue?.subshapeKey == nil ? document.inputIssue : nil
        return VStack(alignment: .leading, spacing: 8) {
            profileJoinPrimaryField
            note("The primary body keeps its name and appearance.", wraps: false)
            bodyListHeader("Bodies to Absorb", count: command.profileJoinTargets.dropFirst().count,
                           picking: document.isPickingProfileJoinTargets, pickTitle: "Pick Join Bodies",
                           canPick: canPickBodies(holding: command.profileJoinTargets), toggle: document.toggleProfileJoinTargetPicking)
            ForEach(command.profileJoinTargets.indices.dropFirst(), id: \.self) { index in
                let version = command.profileJoinTargets[index]
                let choices = document.profileJoinTargetChoices(in: command, replacing: index)
                bodyListRow("Body \(index)", accessibility: "Body to Absorb \(index)", version: version, choices: choices,
                            removeTitle: "Remove Body \(index)", removeHelp: "Remove this body from the Join",
                            select: { document.setProfileJoinTarget($0, at: index) },
                            remove: { document.setProfileJoinTarget(nil, at: index) }) {
                    Button("Make Primary") { document.makeProfileJoinPrimary(version) }.controlSize(.small)
                        .help("Keep \(names.label(for: version.bodyId)) as the surviving body")
                        .disabled(!choices.contains(where: { $0.version == version }))
                }.id(version)
            }
            addBodyMenu("Add Body to Absorb", options: options,
                        disabled: command.profileJoinTargets.isEmpty || options.isEmpty || command.profileJoinTargets.count >= limit.upperBound,
                        add: { document.setProfileJoinTarget($0) })
            if command.profileJoinTargets.count < limit.lowerBound { note("Choose a primary body and at least one body to absorb.", wraps: false) }
        }.modelInput(.target, issue: issue, tint: style.invalid)
    }

    private var profileJoinPrimaryField: some View {
        let primary = command.profileJoinTargets.first, index = primary == nil ? nil : 0, names = document.bodyDisplayNames
        let options = document.profileJoinTargetChoices(in: command, replacing: index)
        let issue = primary.flatMap { document.inputIssue?.subshapeKey == $0.bodyId.description ? document.inputIssue : nil }
        return BodyVersionPicker(title: "Primary Body", placeholder: "Select the body to keep",
                                 selection: Binding(get: { primary }, set: { if let v = $0 { document.setProfileJoinTarget(v, at: index) } }),
                                 bodies: options, names: names) { "Unavailable · \(names.label(for: $0.bodyId))" }
            .inputFeedback(issue?.fields.contains(.target) == true ? issue?.message : nil, tint: style.invalid)
            .id("profile-join-primary")
    }

    private func scopedJoinPreviewFeedback(_ join: ScopedJoinResult) -> some View {
        let names = document.bodyDisplayNames
        return VStack(alignment: .leading, spacing: 5) {
            LabeledContent("Surviving Body", value: names.label(for: join.primary.bodyId))
            Text("Bodies Absorbed").font(.callout.weight(.medium))
            ForEach(join.absorbed, id: \.self) { note(names.label(for: $0.bodyId), wraps: false) }
        }
    }

    private var profileCutTargetFields: some View {
        let options = document.profileCutTargetChoices(in: command), limit = Feature.profileCutTargetCount
        let issue = document.inputIssue?.subshapeKey == nil ? document.inputIssue : nil
        return VStack(alignment: .leading, spacing: 8) {
            bodyListHeader("Target Bodies", count: command.profileCutTargets.count,
                           picking: document.isPickingProfileCutTargets, pickTitle: "Pick Targets",
                           canPick: canPickBodies(holding: command.profileCutTargets), toggle: document.toggleProfileCutTargetPicking)
            ForEach(command.profileCutTargets.indices, id: \.self) { index in
                let version = command.profileCutTargets[index]
                bodyListRow("Target \(index + 1)", version: version,
                            choices: document.profileCutTargetChoices(in: command, replacing: index),
                            removeTitle: "Remove Target \(index + 1)", removeHelp: "Remove this body from the cut",
                            select: { document.setProfileCutTarget($0, at: index) },
                            remove: { document.setProfileCutTarget(nil, at: index) }).id(version)
            }
            addBodyMenu(options: options, disabled: options.isEmpty || command.profileCutTargets.count >= limit.upperBound,
                        add: { document.setProfileCutTarget($0) })
            if command.profileCutTargets.count < limit.lowerBound { note("Choose at least \(limit.lowerBound) bodies. Each target must lose material.", wraps: false) }
        }.modelInput(.target, issue: issue, tint: style.invalid)
    }

    private var scopedCutPreviewFeedback: some View {
        let pattern = try? command.repetitionPattern(unit: document.unit)
        return VStack(alignment: .leading, spacing: 5) {
            Text("Material Removed by Body").font(.callout.weight(.medium))
            ForEach(document.previewScopedCutRemovals, id: \.target) { removal in
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent(document.bodyDisplayNames.label(for: removal.bodyID), value: document.unit.formatVolume(removal.removedVolume))
                        .font(.caption).monospacedDigit()
                    if let pattern, let feedback = removal.patternDiagnostics {
                        PatternFeedbackView(feedback: feedback, pattern: pattern, tint: style.count)
                    }
                }
            }
        }
    }

    private func featureRepeatPreviewFeedback(_ results: [FeatureRepeatResult]) -> some View {
        let names = document.bodyDisplayNames, unit = document.unit
        return VStack(alignment: .leading, spacing: 5) {
            Text(command.repeatMode == .cut ? "Repeated Cuts by Body" : "Repeated Joins by Body").font(.callout.weight(.medium))
            ForEach(results, id: \.target) { result in
                let count = result.positions.count
                let copies = count == 1 ? "1 copy" : "\(count) copies"
                let sign = result.volumeChange < 0 ? "−" : "+"
                LabeledContent(names.label(for: result.target.bodyId),
                               value: "\(copies) · \(sign)\(unit.formatVolume(abs(result.volumeChange)))")
                    .font(.caption).monospacedDigit()
            }
        }.accessibilityIdentifier("feature-repeat-preview-results")
    }

    private func loftSummary(_ sketch: SketchDraft) -> String {
        if let profile = SweepParameters.sectionProfile(in: sketch) { return profile.summary(unit: document.unit) }
        let curves = sketch.entities.filter(\.contributesToProfile)
        if (3...32).contains(curves.count), curves.allSatisfy({ if case .line = $0.curve { true } else { false } }) {
            return "\(curves.count)-sided profile"
        }
        return "Choose a circle, rectangle, rounded rectangle or convex polygon"
    }

    private var loftFields: some View {
        let positions = document.loftPlanePositions(in: command), issue = document.inputIssue
        let turns = document.polygonLoftTurns(in: command)
        let transitionSides = turns == nil ? document.polygonCircleLoftSides(in: command) : nil
        return VStack(alignment: .leading, spacing: 9) {
            Picker("Result", selection: field(\.mode)) {
                ForEach(ExtrudeParameters.Mode.allCases, id: \.self) { Text($0.title).tag($0) }
            }.help("Create a new body, add lofted material, or cut a tapered opening")
            if command.accepts(.target) { bodyRoleField(.target) }
            if let sides = transitionSides {
                PolygonCircleLoftPreview(sides: sides, style: style)
            } else if let turns {
                Text("Loft connects the nearest vertices. Keep each turn under \(Dimensions.formatAngle(turns.limit))°. For a larger twist, add intermediate sections.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Use parallel planes. Combine circles with matching, aligned regular polygons or with aligned rectangles of one corner style. For other convex polygons, match parallel sides. For two guides on an unequal polygon, join matching points on opposite ends. Keep two straight sides parallel to the line between the guides.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Picker("Guide Rail", selection: field(\.loftGuide)) {
                Text("None").tag(nil as CADID?)
                profileOptions(loftGuide: true)
            }.modelInput(.path, issue: issue, tint: style.invalid)
            if let sides = transitionSides {
                Text(sides.isMultiple(of: 2)
                     ? "Use one or two cubic spline guides in one sketch. Touch every outer rim. Match the heights of corresponding control points on opposite guides."
                     : "Odd-sided profiles allow one guide. Use a cubic spline through every outer rim or join spline segments there in one sketch.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if turns != nil {
                Text("Leave the rail off to twist matching regular polygons with 3–16 sides.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if command.loftProfiles.count > 2 {
                Text("Guide one side or two opposite sides with cubic splines in one sketch. Join segments at section rims. Match the control heights on opposite guides.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Join matching rim points with a cubic spline. For two guides in one sketch, cross every rim at opposite points through circle or regular polygon centers or at opposite side midpoints on rectangles. A circle can pair with either rectangle style. Match the control heights.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Toggle("Hollow Loft", isOn: Binding(get: { command.loftHollow }, set: { @MainActor in document.setLoftHollow($0) }))
            if command.loftHollow {
                labeledDimension("Wall Thickness (\(document.unit.rawValue))", label: "Section wall thickness", input: .amount, maxWidth: 130)
                Text(command.mode == .newBody ? "Both ends stay open. The inset is measured in each sketch plane."
                     : "The inset is measured in each sketch plane. The loft adds or removes material only within its walls.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(command.loftProfiles.indices, id: \.self) { index in
                let problem: String? = if let issue, let key = issue.subshapeKey, command.loftProfiles[index]?.description == key {
                    issue.message
                } else { nil }
                VStack(alignment: .leading, spacing: 2) {
                    loftSectionRow(index: index)
                    if let id = command.loftProfiles[index], let sketch = document.authoringPart.sketches[id] {
                        let summary = loftSummary(sketch.solution.sketch)
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Text(summary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            if index > 0, let position = positions[index] {
                                let offset = (position > 0 ? "+" : "") + document.unit.formatEditableLength(position)
                                Text(offset).fixedSize().help("Distance from Section 1").accessibilityLabel("\(offset) from Section 1")
                            }
                        }.font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        if let turns, index > 0 {
                            LoftTurnPreview(turns: turns, span: index - 1, style: style)
                        }
                    }
                    if problem != nil, document.canLookAtLoftSection(at: index) {
                        Button("Inspect Section \(index + 1)", systemImage: "scope") {
                            document.lookAtLoftSection(at: index, animated: !reduceMotion)
                        }.controlSize(.small)
                    }
                }
                .inputFeedback(problem, tint: style.invalid)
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
                Button("Reverse Order", action: document.reverseLoftSections).disabled(!document.canReverseLoftSections)
            }
            HStack {
                Button("Look at Section", systemImage: "scope") { document.lookAtLoftSection(animated: !reduceMotion) }
                    .disabled(!document.canLookAtLoftSection()).help("Frame the focused section and show its sketch outline")
                if document.viewportLoftSectionOutline != nil {
                    Button("Hide Outline", action: document.hideLoftSectionOutline)
                }
            }
        }.modelInput(.profile, issue: issue?.subshapeKey == nil ? issue : nil, tint: style.invalid)
    }

    private func loftSectionRow(index: Int) -> some View {
        let label = "Section \(index + 1)", active = command.loftSectionIndex == index
        return HStack(spacing: 4) {
            Button { document.focusLoftSection(index) } label: {
                Image(systemName: active ? "circle.inset.filled" : "circle").foregroundStyle(active ? style.linear : .secondary)
            }
            .buttonStyle(.plain).help("Focus \(label.lowercased()) for sketch editing or viewport selection").accessibilityLabel("Focus \(label.lowercased())")
            Picker(label, selection: Binding(get: { command.loftProfiles[index] }, set: { document.setLoftProfile($0, at: index) })) {
                Text("Select a sketch").tag(nil as CADID?); profileOptions(section: index)
            }
            Menu {
                Button("Move Earlier", systemImage: "arrow.up") { document.moveLoftSection(index, by: -1) }.disabled(index == 0)
                Button("Move Later", systemImage: "arrow.down") { document.moveLoftSection(index, by: 1) }.disabled(index == command.loftProfiles.count - 1)
                Button("Remove Section", systemImage: "minus.circle") { document.removeLoftSection(index) }
                    .disabled(command.loftProfiles.count <= Feature.loftSectionCount.lowerBound)
            } label: { Image(systemName: "ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("\(label) actions").accessibilityLabel("\(label) actions")
        }
    }

    private var sweepFields: some View {
        let section = document.sweepSectionProfile(for: command.profile)
        let hollowLabel = switch section { case .rectangle?, .roundedRectangle?, .polygon?: "Hollow duct"; default: "Hollow tube" }
        let closed = document.sweepPathIsClosed(section: command.profile, path: command.sweep.pathSketch,
                                              entities: command.sweep.pathEntities,
                                              closesAtStation: command.sweep.closesAtStation)
        return VStack(alignment: .leading, spacing: 9) {
            Picker("Result", selection: field(\.mode)) { ForEach(ExtrudeParameters.Mode.allCases, id: \.self) { Text($0.title).tag($0) } }
                .help("Create a solid, add material along the route, or cut a channel")
            if command.accepts(.target) { bodyRoleField(.target) }
            Text("Center a circle, rectangle, rounded rectangle or convex polygon (3–16 sides) at the path start. For polygons, use the average of the corner positions. Its sketch plane must be perpendicular to the first segment.")
                .font(.caption).foregroundStyle(.secondary)
            Picker("Section", selection: Binding(get: { command.profile }, set: { document.setSweepSection($0) })) {
                Text("Select a section sketch").tag(nil as CADID?); profileOptions(sweepRole: .section)
            }.modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
            if let section { Text(section.summary(unit: document.unit)).font(.caption).foregroundStyle(.secondary).monospacedDigit() }
            Button("Look at Section", systemImage: "scope") { document.lookAtSweepSection(animated: !reduceMotion) }
                .disabled(!document.canLookAtSweepSection).help("Face the section at the start of the path")
            sweepPathFields(closed: closed)
            Toggle(hollowLabel, isOn: Binding(get: { command.sweep.hollow }, set: { @MainActor in document.setSweepHollow($0) }))
            if command.sweep.hollow {
                sweepWallFields
                if closed { Text("Use Section to inspect the enclosed passage.").font(.caption).foregroundStyle(.secondary) }
            }
            Divider()
            HStack(alignment: .center) {
                enumPicker("Focus", selection: Binding(get: { command.sweep.picking }, set: { document.focusSweepReference($0) }))
                    .pickerStyle(.segmented).labelsHidden().help("Choose which sketch to edit or select in the viewport")
                    .disabled(document.sweepPathReplacementIndex != nil)
                Button("Edit Sketch", systemImage: "square.and.pencil", action: document.editCommandProfile)
                    .disabled(!document.canEditCommandProfile || document.isWorking || document.fileFinalizing
                              || document.sweepPathReplacementIndex != nil)
            }
        }
    }

    private var sweepWallFields: some View {
        let wallSide = command.sweep.wallPlacement
        let unit = document.unit
        let guide = switch wallSide {
        case .inward: "Keep the sketch as the outside of the wall."
        case .centered: "Add half the thickness on each side of the sketch."
        case .outward: "Keep the sketch as the inside of the wall."
        }
        return VStack(alignment: .leading, spacing: 7) {
            Picker("Wall Side", selection: Binding(get: { wallSide }, set: { @MainActor in document.setSweepWallPlacement($0) })) {
                ForEach(SweepParameters.WallPlacement.allCases, id: \.self) { side in
                    Text(side.rawValue.capitalized).tag(side)
                }
            }.accessibilityIdentifier("sweep-wall-side")
            Text(guide).font(.caption).foregroundStyle(.secondary)
            modelAmount
            if let section = document.sweepWallSection(for: command.profile) {
                let limit = section.wallLimit(for: wallSide)
                let wall = try? command.dimensionValue(.amount, unit: unit)
                Group {
                    if let limit, limit < SweepParameters.wallThicknessRange.lowerBound {
                        Text("This section has no room for a wall on that side. Change the wall side or edit the sketch.")
                            .foregroundStyle(style.invalid)
                    } else {
                        if let limit, limit < SweepParameters.wallThicknessRange.upperBound,
                           wallSide != .outward || (wall ?? 0) > limit {
                            LabeledContent("Section Wall Limit", value: unit.formatEditableLength(limit))
                                .foregroundStyle((wall ?? 0) > limit ? style.invalid : style.secondary)
                        }
                        if let wall, SweepParameters.wallThicknessRange.contains(wall), wall <= (limit ?? .infinity) {
                            let outer = wallSide.outwardThickness(for: wall)
                            let inner = wallSide.inwardThickness(for: wall)
                            let polygon = section.shortestEdge(atOffset: 0) != nil
                            LabeledContent(polygon ? "Shortest Outer Edge" : "Outside", value: section.size(atOffset: outer, unit: unit))
                            LabeledContent(polygon ? "Shortest Inner Edge" : "Inside", value: section.size(atOffset: -inner, unit: unit))
                        }
                    }
                }.font(.caption).monospacedDigit()
            }
        }
    }

    private func sweepPathFields(closed: Bool) -> some View {
        let draft = command.sweep, options = document.sweepPathSegments(in: draft.pathSketch), count = draft.pathEntities.count
        let isCircle = options.first { $0.id == draft.pathEntities.first }?.curve.kind == .circle
        let routeTitle = if closed { "Closed loop · \(count) segments" }
        else if draft.closesAtStation { "Closed loop · Needs repair" }
        else if count == 1 { "1 segment in route" }
        else { "\(count) segments in route" }
        let labels = Dictionary(uniqueKeysWithValues: options.enumerated().map { index, entity in
            var label = "Segment \(index + 1) · \(entity.curve.kind.rawValue.capitalized)"
            if case .arc(_, _, _, let angle) = entity.curve { label += " \(Dimensions.formatAngle(angle))°" }
            return (entity.id, label)
        })
        let unavailable = draft.pathEntities.filter { labels[$0] == nil }
        let replacements = draft.replacementOptions(from: options).compactMap { candidate in
            labels[candidate.id].map { (id: candidate.id, label: $0) }
        }
        return VStack(alignment: .leading, spacing: 9) {
            Picker("Path sketch", selection: Binding(get: { draft.pathSketch }, set: { document.setSweepPath($0) })) {
                Text("Select a path sketch").tag(nil as CADID?); profileOptions(sweepRole: .path)
            }
            if draft.pathSketch != nil {
                if !isCircle {
                    enumPicker("Route", selection: Binding(get: { draft.route }, set: { document.setSweepRoute($0) })).pickerStyle(.segmented)
                }
                Picker(isCircle ? "Path curve" : "Start segment", selection: Binding(get: { draft.pathEntities.first }, set: { document.setSweepStart($0) })) {
                    Text("Select a segment").tag(nil as CADID?)
                    if let first = draft.pathEntities.first, labels[first] == nil { Text("Missing segment").tag(Optional(first)).disabled(true) }
                    ForEach(options) { entity in if let label = labels[entity.id] { Text(label).tag(Optional(entity.id)) } }
                }
                if let path = draft.pathSketch,
                   let station = document.authoringPart.sweepPathStation(for: command.profile, on: path),
                   draft.pathEntities.first == station.segment {
                    let endpoint = station.position == .distanceFromStart ? "start" : "end"
                    LabeledContent("Sweep start", value: "\(document.unit.formatEditableLength(station.distance)) from \(endpoint)")
                        .font(.caption)
                        .help(draft.closesAtStation
                              ? "The section travels around the full loop and returns to the station."
                              : "The route begins at the section station and follows the rest of the first segment.")
                }
                if isCircle {
                    Text(closed ? "Closed loop · Circle" : "Center the section on the circular path.").font(.caption).foregroundStyle(.secondary)
                } else if draft.route == .connected, let start = draft.pathEntities.first {
                    HStack(alignment: .top) {
                        DisclosureGroup(routeTitle, isExpanded: $showsSweepRoute) {
                            ForEach(Array(draft.pathEntities.enumerated()), id: \.element) { index, id in
                                sweepRouteRow(index: index, label: labels[id], flagged: document.inputIssue?.subshapeKey == id.description,
                                              replacements: replacements)
                            }
                        }.font(.caption)
                        Button("Retrace", systemImage: "arrow.clockwise") { document.setSweepStart(start) }
                            .help("Trace the connected route from the current start segment").disabled(labels[start] == nil)
                    }
                }
            }
        }.modelInput(.path, issue: document.inputIssue, tint: style.invalid)
            .onChange(of: unavailable, initial: true) { _, missing in
                if !missing.isEmpty { showsSweepRoute = true }
            }
    }

    private func sweepRouteRow(index: Int, label: String?, flagged: Bool, replacements: [(id: CADID, label: String)]) -> some View {
        let active = document.sweepPathReplacementIndex == index
        return HStack {
            Text("\(index + 1). \(label ?? "Unavailable")").foregroundStyle(label == nil || flagged ? style.invalid : .secondary)
            Spacer(minLength: 0)
            if !replacements.isEmpty {
                Menu(active ? "Picking…" : "Replace") {
                    Button(active ? "Cancel Picking" : "Pick in Viewport", systemImage: "cursorarrow") {
                        document.toggleSweepPathReplacement(at: index)
                    }
                    Divider()
                    ForEach(replacements, id: \.id) { candidate in
                        Button(candidate.label) {
                            document.replaceSweepPathSegment(at: index, with: candidate.id)
                        }
                    }
                }.controlSize(.small).fixedSize()
                    .accessibilityLabel(active ? "Picking replacement for route segment \(index + 1)" : "Replace route segment \(index + 1)")
                    .disabled(document.isWorking && !document.isPreviewing)
            }
        }
    }

    private func profileOptions(section: Int? = nil, loftGuide: Bool = false, sweepRole: SweepCommandDraft.Picking? = nil) -> some View {
        let part = document.authoringPart, earlier = part.package.manifest.features.prefix { $0.id != command.id }
        let profiles = earlier.enumerated().filter { item in
            if command.kind == .pointPattern { return document.hasPointPatternLayout(item.element.id) }
            if command.kind == .pathPattern {
                return document.hasComponentProfile(item.element.id) && !document.pathPatternCurves(in: item.element.id).isEmpty
            }
            if loftGuide {
                let id = item.element.id
                return document.hasComponentProfile(id) && !command.loftProfiles.contains(id) && document.isLoftRail(id)
            }
            return sweepRole.map { document.sweepSketchAvailable(item.element.id, as: $0, in: command) } ?? document.hasComponentProfile(item.element.id)
        }
        let byName = Dictionary(grouping: profiles, by: { $0.element.name })
        let selection = loftGuide ? command.loftGuide : section.map { command.loftProfiles[$0] } ?? (sweepRole == .path ? command.sweep.pathSketch : command.profile)
        return Group {
            if let profile = selection, !profiles.contains(where: { $0.element.id == profile }) {
                let source = part.package.manifest.features.first { $0.id == profile }
                Text(source.map { "Unavailable · \($0.name)" } ?? "Missing sketch").tag(Optional(profile)).disabled(true)
            }
            ForEach(profiles, id: \.element.id) { index, feature in
                if section.map({ document.loftProfileAvailable(feature.id, at: $0, in: command) }) ?? true {
                    Text((byName[feature.name]?.count ?? 0) > 1 ? "\(feature.name) · Feature \(index + 1)" : feature.name).tag(Optional(feature.id))
                }
            }
        }
    }

    private var modelAmount: some View {
        LabeledContent(command.amountLabel) {
            commandDimension("\(command.kind.rawValue) \(command.amountLabel.lowercased())", input: .amount, autofocus: true).id(command.id)
        }
    }

    private var revolveAngleFields: some View {
        let angles = try? command.revolveAngles(unit: document.unit)
        return VStack(alignment: .leading, spacing: 7) {
            if command.usesTwoSidedRevolve {
                angleDim("Forward Angle", label: "Forward angle", input: .amount)
                angleDim("Reverse Angle", label: "Reverse angle", input: .reverseAngle)
                note("The forward sign sets the direction. Enter a positive reverse angle for the opposite side. Together they can sweep up to 360°.", wraps: false)
            } else { modelAmount }
            if command.revolveSymmetric {
                note("Half the angle sweeps to each side of the sketch. A negative angle swaps the start and end while keeping the same material.", wraps: false)
            }
            if command.revolveDirection != .oneSide, let angles {
                let total = abs(angles.end - angles.start)
                if command.usesTwoSidedRevolve {
                    LabeledContent("Total Angle", value: "\(ModelCommand.angleText(total))°").monospacedDigit().foregroundStyle(style.count)
                }
                if total == 2 * .pi {
                    note("A full turn keeps the seam on the sketch plane. Enter a smaller angle to see both ends.", wraps: false)
                } else {
                    LabeledContent("Start → End", value: "\(ModelCommand.angleText(angles.start))° → \(ModelCommand.angleText(angles.end))°")
                        .monospacedDigit().foregroundStyle(style.count)
                    if document.showsModelInputs, !document.viewportRevolveEndGuides.isEmpty {
                        note("Amber outlines mark the two limits of the sweep.", wraps: false)
                    }
                }
            }
        }
    }

    private var twoSidedDepthFields: some View {
        VStack(alignment: .leading, spacing: 7) {
            unitDim("Forward Depth", label: "Forward depth", input: .amount).help("Measure along the sketch normal from the start plane")
            unitDim("Reverse Depth", label: "Reverse depth", input: .reverseDistance).help("Measure opposite the sketch normal from the start plane")
            if document.showsModelInputs { note("Amber outlines mark the ends of the profile sweep.", wraps: false) }
        }
    }

    private func labeledDimension(_ title: String, label: String, input: ModelInputError.Field, maxWidth: CGFloat = 112) -> some View {
        LabeledContent(title) { commandDimension(label, input: input).frame(maxWidth: maxWidth) }
    }

    private var featureRepeatFields: some View {
        let saved = document.part.package.manifest.features.contains { $0.id == command.id }
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Operation", selection: binding(command.repeatMode, document.setRepeatMode)) {
                Text("Cut").tag(FeatureRepeatParameters.Mode.cut); Text("Join").tag(FeatureRepeatParameters.Mode.join)
            }.pickerStyle(.segmented).disabled(saved)
            repeatSourceField; repeatStockFields
            Picker("Arrangement", selection: bound(command.repeatArrangement) { arrangement in
                document.changeCommand { $0.setRepeatArrangement(arrangement) }
            }) {
                ForEach(FeatureRepeatParameters.Arrangement.allCases, id: \.self) { Text($0.repeatTitle).tag($0) }
            }.accessibilityIdentifier("feature-repeat-arrangement")
            labeledDimension("Count", label: "Repeat count", input: command.repeatCountField)
                .help("The count includes the existing source feature.")
            if command.repeatArrangement == .circular { repeatCircularFields }
            else {
                let axis = command.repeatArrangement == .linearX ? "X" : "Y"
                unitDim("Spacing", label: "Repeat spacing", input: command.repeatSpacingField, width: 112)
                    .help("Use a negative spacing to reverse the repeat direction.")
                angleDim("Grid Angle", label: "Grid angle", input: .gridAngle)
                    .help("Enter −360° to 360° or an angle parameter. Copies keep the source orientation.")
                note("Positive angles turn counterclockwise from +\(axis) on the source plane. Negative spacing reverses the direction.", wraps: false)
                if let layout = try? command.featureRepeatParameters(unit: document.unit), case .rectangular(let grid) = layout.cutPattern {
                    gridStepSummary(grid)
                }
            }
            Button("Look at Source Plane", systemImage: "viewfinder") { document.lookAtRepeatSource() }.disabled(!document.canLookAtRepeatSource)
            repeatArrangementPlan
        }
    }

    @ViewBuilder private var repeatArrangementPlan: some View {
        let handles = RepeatArrangementHandle.allCases.filter { $0.isAvailable(in: command.repeatArrangement) }
        if handles.contains(where: { command.repeatHandleHasFormula($0, unit: document.unit) }) {
            Toggle("Replace formulas when placing", isOn: binding(command.allowsRepeatLiteralPlacement, document.setRepeatPlacementConsent))
                .toggleStyle(.checkbox).help("Dragging or picking replaces only the values you move.")
        }
        if let diagram = document.repeatArrangementDiagram(for: command) {
            Text("Arrangement Plan").font(.caption.weight(.semibold))
            RepeatArrangementView(document: document, diagram: diagram, style: style).frame(height: 170)
                .accessibilityLabel("Repeat Feature arrangement plan")
            note(command.repeatArrangement == .circular
                 ? "Drag the crosshair to move the center or the square to change the sweep."
                 : "Drag the square on the first copy to set signed spacing.")
        } else if command.repeatSource != nil {
            note("The arrangement plan needs a valid source and dimensions. Use the fields above to edit the pattern.")
        }
    }

    private var repeatSourceField: some View {
        let choices = document.repeatSourceChoices(in: command), links = FeatureReferences.links(in: document.authoringPart)
        return VStack(alignment: .leading, spacing: 5) {
            Picker("Source Feature", selection: binding(command.repeatSource, document.setRepeatSource)) {
                Text("Choose a feature").tag(CADID?.none)
                if let selected = command.repeatSource, !choices.contains(where: { $0.id == selected }) {
                    Text(links[selected].map { "Unavailable · \($0.title)" } ?? "Source unavailable").tag(Optional(selected)).disabled(true)
                }
                ForEach(choices) { Text(links[$0.id]?.title ?? $0.name).tag(Optional($0.id)) }
            }.accessibilityIdentifier("feature-repeat-source")
            if document.canRefreshRepeatStock(for: command) {
                Button("Refresh Source Stock", systemImage: "arrow.clockwise") { document.setRepeatSource(command.repeatSource) }
            }
            if command.repeatSource == nil, choices.isEmpty {
                note(command.repeatMode == .cut
                     ? "Choose an earlier single-center Hole or fixed-depth Extrude Cut with available targets."
                     : "Choose an earlier fixed-depth Extrude Join with one available target.")
            }
        }.modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
    }

    @ViewBuilder private var repeatStockFields: some View {
        let issue = document.inputIssue
        if !command.repeatTargets.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(command.repeatTargets.enumerated()), id: \.element) { index, version in
                    LabeledContent(command.repeatTargets.count == 1 ? "Target Body" : "Target \(index + 1)",
                                   value: document.repeatTargetLabel(for: version, in: command))
                        .inputFeedback(issue?.subshapeKey == version.bodyId.description ? issue?.message : nil, tint: style.invalid)
                        .id(version)
                }
            }.modelInput(.target, issue: issue?.subshapeKey == nil ? issue : nil, tint: style.invalid).id("feature-repeat-stock")
        }
    }

    private var repeatCircularFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            unitDim("Center X", label: "Repeat center X", input: .patternCenterX, width: 112)
            unitDim("Center Y", label: "Repeat center Y", input: .patternCenterY, width: 112)
            angleDim("Sweep", label: "Repeat sweep", input: .sweep, width: 112)
                .help("A negative sweep reverses the rotation. A full turn never duplicates the original.")
            PickToggleButton(active: document.isPickingPatternCenter, title: "Pick Center on Source Plane",
                             activeTitle: "Cancel Center Pick", icon: "scope", action: document.togglePatternCenterPicking)
                .disabled(!document.canPickPatternCenter).accessibilityIdentifier("feature-repeat-pick-center")
        }
    }

    @ViewBuilder private func holeFields(_ hole: HoleCommandDraft) -> some View {
        if command.isSketchPlaneHole { sketchPlaneHoleFields(hole) }
        else {
            let picking = document.isPickingHoleStock
            VStack(alignment: .leading, spacing: 8) {
                holeMachiningFields(hole).disabled(picking)
                Divider()
                Label("Entry & stock", systemImage: "square.3.layers.3d").font(.headline).foregroundStyle(style.linear)
                holeEntryFields(hole).disabled(picking)
                Picker("Hole Scope", selection: binding(command.isScopedHole, document.setHoleScope)) {
                    Text("Single Body").tag(false)
                    Text("Stacked Stock").tag(true).disabled(!command.supportsMultipleHoleTargets)
                }.help("Drill the entry body and additional bodies from the same face.").disabled(picking)
                if command.isScopedHole { holeStockFields }
                else if hole.depthKind == .toFace && command.usesMultipleHoleTargets {
                    note("To Face cuts the entry body. Switch to Blind or Through All to use the selected additional stock.")
                }
            }
        }
    }

    private func sketchPlaneHoleFields(_ hole: HoleCommandDraft) -> some View {
        let picking = document.isPickingSketchHoleStock
        return VStack(alignment: .leading, spacing: 8) {
            holeLayoutFields(hole).disabled(picking)
            Picker("Drill Direction", selection: bound(hole.sketchDirection ?? .normal) { direction in
                document.changeCommand { $0.hole?.sketchDirection = direction }
            }) {
                Text("Plane Normal").tag(HoleParameters.SketchDirection.normal); Text("Reverse").tag(HoleParameters.SketchDirection.reverse)
            }.pickerStyle(.segmented).disabled(picking).accessibilityIdentifier("sketch-hole-direction")
            holeMachiningFields(hole).disabled(picking); holeStockFields; profileCaptureControls
        }
    }

    private func holeEntryFields(_ hole: HoleCommandDraft) -> some View {
        let issue = document.inputIssue
        let key = issue?.subshapeKey
        let entryIssue = key == command.target?.bodyId.description || (key == nil && !command.isScopedHole) ? issue : nil
        return VStack(alignment: .leading, spacing: 6) {
            LabeledContent("Entry Face", value: document.modelPlaneLabel(hole.support))
                .modelInput(.target, issue: entryIssue, tint: style.invalid)
                .modelInput(.support, issue: issue, tint: style.invalid)
            Button("Change Support…", systemImage: "link", action: document.changeHoleSupport).disabled(!document.canChangeHoleSupport)
        }.id("hole-entry")
    }

    private var holeStockFields: some View {
        let fromSketch = command.isSketchPlaneHole
        let picking = fromSketch ? document.isPickingSketchHoleStock : document.isPickingHoleStock
        let options = fromSketch ? document.sketchHoleStockChoices(in: command) : document.holeStockChoices(in: command)
        let targets = fromSketch ? command.sketchHoleTargets : command.additionalHoleTargets
        let limit = fromSketch ? HoleParameters.sketchTargetCount.upperBound : HoleParameters.targetCount.upperBound - 1
        let visible = Set(document.authoringPart.package.manifest.bodies.filter(\.visible).map(\.id))
        let canPick = !targets.isEmpty || options.contains { visible.contains($0.id) }
        let issue = document.inputIssue?.subshapeKey == nil ? document.inputIssue : nil
        return VStack(alignment: .leading, spacing: 8) {
            bodyListHeader(fromSketch ? "Stock Bodies" : "Additional Stock", count: targets.count, picking: picking,
                           pickTitle: fromSketch ? "Pick Stock Bodies" : "Pick Additional Stock", canPick: canPick,
                           toggle: fromSketch ? document.toggleSketchHoleStockPicking : document.toggleHoleStockPicking)
            ForEach(Array(targets.enumerated()), id: \.element) { index, target in
                let choices = fromSketch ? document.sketchHoleStockChoices(in: command, replacing: index)
                    : document.holeStockChoices(in: command, replacing: index)
                bodyListRow("Stock \(index + 1)", version: target, choices: choices,
                            removeTitle: "Remove Stock \(index + 1)", removeHelp: "Remove this body from the hole scope",
                            select: { updateHoleStock($0, at: index, fromSketch: fromSketch) },
                            remove: { updateHoleStock(nil, at: index, fromSketch: fromSketch) }).id(target)
            }
            addBodyMenu(options: options, disabled: options.isEmpty || targets.count >= limit,
                        add: { updateHoleStock($0, fromSketch: fromSketch) })
            if targets.isEmpty { note(fromSketch ? "Choose stock along the drill direction." : "Choose a body behind the entry face.", wraps: false) }
        }.modelInput(.target, issue: issue, tint: style.invalid).id("hole-stock")
    }

    private func updateHoleStock(_ version: BodyVersion?, at index: Int? = nil, fromSketch: Bool) {
        if fromSketch { document.setSketchHoleStock(version, at: index) } else { document.setHoleStock(version, at: index) }
    }

    private func holeMachiningFields(_ hole: HoleCommandDraft) -> some View {
        let unit = document.unit, fromSketch = command.isSketchPlaneHole
        return VStack(alignment: .leading, spacing: 8) {
            holePresetFields(hole)
            unitDim("Diameter", label: "Hole diameter", input: .diameter, width: 112).help("A custom diameter clears the preset")
            Picker("Depth", selection: holeField(hole, \.depthKind)) {
                ForEach(HoleCommandDraft.Depth.allCases.filter { !fromSketch || $0 != .toFace }, id: \.self) { Text($0.rawValue).tag($0) }
            }.modelInput(.endFace, issue: fromSketch ? document.inputIssue : nil, tint: style.invalid)
            if hole.depthKind == .blind {
                Picker("Bottom", selection: holeField(hole, \.usesDrillPoint)) {
                    Text("Flat").tag(false); Text("Drill Point").tag(true)
                }.pickerStyle(.segmented)
                let depthLabel = hole.hasActiveDrillPoint ? "Cylindrical depth" : "Blind depth"
                let origin = fromSketch ? "sketch plane" : "support face"
                unitDim(depthLabel, label: depthLabel, input: .blindDepth, width: 112)
                    .help(hole.hasActiveDrillPoint ? "Distance from the \(origin) to the start of the point."
                          : "Distance from the \(origin) to the flat bottom.")
                if hole.hasActiveDrillPoint {
                    angleDim("Drill point angle", label: "Drill point angle", input: .drillPointAngle, width: 112)
                        .help("Included angle at the tip of the drill.")
                    if let total = hole.depthToDrillPoint(unit: unit) {
                        LabeledContent("Total depth to tip", value: unit.formatEditableLength(total)).font(.caption).monospacedDigit()
                    }
                }
            } else if !fromSketch && hole.depthKind == .toFace { sweepEndFaceFields }
            holeEntranceFields(hole, fromSketch: fromSketch)
            if !fromSketch {
                Divider()
                Label("Position", systemImage: "scope").font(.headline).foregroundStyle(style.linear)
                Picker("Placement", selection: binding(hole.usesSketchCenters, document.setUsesHoleSketchCenters)) {
                    Text("Face Coordinates").tag(false); Text("Sketch Centers").tag(true)
                }
                if hole.usesSketchCenters { holeLayoutFields(hole) } else { holeCoordinateFields(hole) }
            }
        }
    }

    @ViewBuilder private func holeEntranceFields(_ hole: HoleCommandDraft, fromSketch: Bool) -> some View {
        let unit = document.unit
        if let preset = hole.preset, case .counterbore(let diameter, let depth)? = preset.socketHeadEntrance {
            VStack(alignment: .leading, spacing: 5) {
                lengthRows([("Counterbore diameter", diameter), ("Counterbore depth", depth)])
                Button("Customize Counterbore") { document.setHolePreset(HolePreset(size: preset.size, kind: .clearance)) }
                    .help("Switch to Clearance and edit the counterbore without changing its current dimensions.")
            }.monospacedDigit()
        } else {
            enumPicker("Entrance", selection: holeField(hole, \.entrance))
            if hole.entrance != .standard {
                unitDim("Entrance diameter", label: "Entrance diameter", input: .entranceDiameter, width: 112)
                    .help(fromSketch ? "Diameter at the sketch plane." : "Diameter at the entry face.")
                if hole.entrance == .counterbore {
                    unitDim("Counterbore depth", label: "Counterbore depth", input: .entranceDepth, width: 112)
                } else {
                    angleDim("Included angle", label: "Countersink included angle", input: .entranceAngle, width: 112)
                    if fromSketch, let depth = try? hole.parameters(unit: unit, pattern: nil).seatDepth {
                        LabeledContent("Countersink depth", value: unit.formatEditableLength(depth)).font(.caption).monospacedDigit()
                    }
                }
            }
        }
        if fromSketch && hole.entrance != .standard {
            note("The seat starts at the sketch plane. Any air gap counts toward seat depth, even with Through All.")
        }
    }

    private func holePresetFields(_ hole: HoleCommandDraft) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Hole Size", selection: bound(hole.preset?.size) { size in
                document.setHolePreset(size.map { HolePreset(size: $0, kind: hole.preset?.kind ?? .clearance) })
            }) { Text("Custom Diameter").tag(nil as HolePreset.Size?); hardwareSizeOptions }.pickerStyle(.menu)
            if let preset = hole.preset {
                Picker("Preset Type", selection: bound(preset.kind) { document.setHolePreset(HolePreset(size: preset.size, kind: $0)) }) {
                    ForEach(HolePreset.Kind.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                if preset.kind == .tapDrill { note("Smooth pilot bore for tapping.", wraps: false) }
            }
        }
    }

    private var hardwareSizeOptions: some View {
        ForEach(HolePreset.Size.Series.allCases, id: \.self) { series in
            Section(series.label) {
                ForEach(HolePreset.Size.allCases.filter { $0.series == series }, id: \.self) { Text($0.label).tag(Optional($0)) }
            }
        }
    }

    private func holeCoordinateFields(_ hole: HoleCommandDraft) -> some View {
        let unit = document.unit, followsCentroid = hole.placementOrigin == .faceCentroid
        let centerAction = command.patternKind == .circular ? "Center Pattern on Face"
            : command.patternKind == .rectangular ? "Center Seed on Face" : "Center Hole on Face"
        let pickingInput = document.preview == nil && !document.isPreviewing && document.holePatternPick == nil
            && !document.isPickingHoleOmissions && !document.isPickingModelPlaneFace
        return Group {
            Picker("Placement Origin", selection: binding(hole.placementOrigin, document.setHolePlacementOrigin)) {
                Text("Authored Frame").tag(HoleParameters.PlacementOrigin.authoredFrame)
                Text("Face Centroid").tag(HoleParameters.PlacementOrigin.faceCentroid)
            }.disabled(!document.canChangeHolePlacementOrigin)
            if followsCentroid {
                note("Offsets follow the face’s area center as the part changes.")
                Button(centerAction, systemImage: "scope", action: document.centerHoleOnFace).disabled(!document.canChangeHolePlacementOrigin)
            }
            if command.patternKind == .circular {
                enumPicker("Seed Placement", selection: bound(hole.seedPlacement) { placement in
                    document.changeCommand { $0.setHoleSeedPlacement(placement, unit: unit) }
                })
            }
            if command.usesPitchCircle {
                unitDim("Pitch Diameter", label: "Pitch Diameter", input: .pitchDiameter, width: 112)
                angleDim("Seed Angle", label: "Seed Angle", input: .seedAngle, width: 112)
            } else {
                unitDim(followsCentroid ? "Offset X" : "Center X", label: followsCentroid ? "Hole offset X" : "Hole center X", input: .centerX, width: 112)
                unitDim(followsCentroid ? "Offset Y" : "Center Y", label: followsCentroid ? "Hole offset Y" : "Hole center Y", input: .centerY, width: 112)
            }
            if pickingInput { note("Click the selected face to move the hole center.", wraps: false) }
        }
    }

    private func layoutCenterLabels(_ curves: [SketchEntity]) -> [(id: CADID, label: String)] {
        curves.enumerated().compactMap { index, entity -> (id: CADID, label: String)? in
            guard let center = HoleParameters.sketchCenter(in: entity.curve) else { return nil }
            let type = entity.curve.kind.rawValue.capitalized
            let coords = "X \(Dimensions.format(center.x, unit: document.unit)) · Y \(document.unit.formatEditableLength(center.y))"
            return (entity.id, "\(type) \(index + 1) · \(coords)")
        }
    }

    private func holeLayoutFields(_ hole: HoleCommandDraft) -> some View {
        let layouts = document.holeLayoutOptions(for: command), names = Dictionary(grouping: layouts, by: \.name)
        let sketch = hole.layoutSketch.flatMap { document.authoringPart.sketches[$0] }
        let curves = sketch?.solution.sketch.entities.filter { HoleParameters.sketchCenter(in: $0.curve) != nil } ?? []
        let ids = Set(curves.map(\.id)), selected = Set(hole.sketchCenters)
        let missing = hole.sketchCenters.enumerated().filter { !ids.contains($0.element) }
        let choices = layoutCenterLabels(curves)
        let replacements = choices.filter { !selected.contains($0.id) }
        let limit = HoleParameters.sketchCenterCount.upperBound, issue = document.inputIssue
        return VStack(alignment: .leading, spacing: 8) {
            Picker(command.isSketchPlaneHole ? "Sketch Plane" : "Layout Sketch",
                   selection: Binding(get: { hole.layoutSketch }, set: { @MainActor in document.setHoleLayoutSketch($0) })) {
                Text("Select a sketch").tag(nil as CADID?)
                if let current = hole.layoutSketch, !layouts.contains(where: { $0.id == current }) {
                    let name = document.authoringPart.package.manifest.features.first { $0.id == current }?.name
                    Text(name.map { "Unavailable · \($0)" } ?? "Missing sketch").tag(Optional(current)).disabled(true)
                }
                ForEach(layouts, id: \.id) { layout in
                    if (names[layout.name]?.count ?? 0) > 1,
                       let index = document.authoringPart.package.manifest.features.firstIndex(where: { $0.id == layout.id }) {
                        Text("\(layout.name) · Feature \(index + 1)").tag(Optional(layout.id))
                    } else { Text(layout.name).tag(Optional(layout.id)) }
                }
            }.modelInput(.profile, issue: issue?.subshapeKey == nil ? issue : nil, tint: style.invalid)
            if layouts.isEmpty {
                Text(command.isSketchPlaneHole ? "Finish a sketch with a point, circle, or arc to place hole centers."
                     : "Finish a parallel sketch with a point, circle, or arc to place hole centers.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if !curves.isEmpty || !missing.isEmpty {
                HStack {
                    Text("\(selected.count.formatted()) selected").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    Spacer()
                    Button("Select All") { document.setHoleSketchCenters(curves.map(\.id)) }.disabled(curves.isEmpty || curves.count > limit || selected == ids)
                    Button("Clear") { document.setHoleSketchCenters([]) }.disabled(selected.isEmpty)
                }
                if curves.count > limit { Text("Select up to \(limit.formatted()) centers.").font(.caption).foregroundStyle(.secondary) }
                ScrollViewReader { scroll in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 5) {
                            ForEach(choices, id: \.id) { choice in
                                holeLayoutCenterRow(choice.id, label: choice.label, hole: hole, missing: false, replacements: replacements)
                            }
                            ForEach(missing, id: \.element) { index, id in
                                holeLayoutCenterRow(id, label: "Missing center \(index + 1)", hole: hole, missing: true, replacements: replacements)
                            }
                        }
                    }
                    .onChange(of: issue?.subshapeKey, initial: true) { _, key in
                        if let id = hole.sketchCenters.first(where: { $0.description == key }) { scroll.scrollTo(id, anchor: .center) }
                    }
                }.frame(height: min(122, CGFloat(curves.count + missing.count) * 24)).id("hole-layout-centers")
                HStack {
                    Button("Look at Layout", systemImage: "scope", action: document.lookAtHoleLayout).disabled(curves.isEmpty)
                    Button("Edit Layout", systemImage: "square.and.pencil", action: document.editCommandProfile)
                        .disabled(!document.canEditCommandProfile || document.isWorking)
                }
            }
        }
    }

    private func holeLayoutCenterRow(_ id: CADID, label: String, hole: HoleCommandDraft, missing: Bool,
                                     replacements: [(id: CADID, label: String)]) -> some View {
        let selected = hole.sketchCenters.contains(id)
        let issue = document.inputIssue?.subshapeKey == id.description ? document.inputIssue?.message : nil
        return HStack(spacing: 5) {
            Toggle(isOn: Binding(get: { selected }, set: { enabled in
                document.setHoleSketchCenters(enabled ? hole.sketchCenters + [id] : hole.sketchCenters.filter { $0 != id })
            })) {
                if missing || issue != nil { Label(label, systemImage: "exclamationmark.circle").foregroundStyle(style.invalid) } else { Text(label) }
            }
            .disabled(!selected && hole.sketchCenters.count >= HoleParameters.sketchCenterCount.upperBound)
            .help(issue ?? (missing ? "Remove this center from the hole layout." : "Use this center in the hole layout."))
            if selected, missing || issue != nil, !replacements.isEmpty {
                Menu("Replace Center") {
                    ForEach(replacements, id: \.id) { choice in
                        Button(choice.label) { document.replaceHoleSketchCenter(id, with: choice.id) }
                    }
                }.menuStyle(.borderlessButton).fixedSize()
            }
        }
        .id(id)
    }

    private func holeField<Value>(_ draft: HoleCommandDraft, _ path: WritableKeyPath<HoleCommandDraft, Value>) -> Binding<Value> {
        Binding(get: { draft[keyPath: path] }, set: { value in document.changeCommand { $0.hole?[keyPath: path] = value } })
    }

    private var pointPatternFields: some View {
        let choices = layoutCenterLabels(document.pointPatternChoices(in: command.profile))
        let centers = command.pointPatternCenters
        let available = Set(choices.map(\.id))
        let missing = centers.dropFirst().filter { !available.contains($0) }
        let all = document.initialPointPatternCenters(in: command.profile, seed: centers.first)
        return VStack(alignment: .leading, spacing: 8) {
            copyResultPicker(field(\.patternResult), newBodyLabel: "New Bodies")
            if command.joinsPatternSource {
                Text("The source and copies must form one connected solid.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Layout Sketch", selection: Binding(get: { command.profile }, set: { document.setCommandProfile($0) })) {
                Text("Select a sketch").tag(nil as CADID?)
                profileOptions()
            }.modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
            if let seed = centers.first {
                Picker("Seed Reference", selection: Binding(get: { seed }, set: { document.setPointPatternSeed($0) })) {
                    if !available.contains(seed) { Text("Missing center").tag(seed).disabled(true) }
                    ForEach(choices, id: \.id) { choice in Text(choice.label).tag(choice.id) }
                }.disabled(choices.isEmpty)
                Text(document.preview == nil
                     ? "Click a point, circle or arc to set reference 1. The seed stays put. Copies keep its offset and orientation."
                     : "Choose Show Inputs to pick a new reference in the viewport.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Text("Copy Centers (\(centers.count - 1))").font(.caption).monospacedDigit()
                    Spacer()
                    Button("Select All") { document.setPointPatternCenters(all) }
                        .disabled(all.count < 2 || Set(all) == Set(centers))
                        .help("Use one center per distinct location, in sketch order.")
                    Button("Clear") { document.setPointPatternCenters([seed]) }.disabled(centers.count == 1)
                        .help("Clear all copies and keep the seed reference.")
                }.modelInput(.instances, issue: document.inputIssue, tint: style.invalid)
                if all.count < 2 && choices.count > BodyPointPatternParameters.countRange.upperBound {
                    Text("Choose up to \(BodyPointPatternParameters.countRange.upperBound - 1) copy centers.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 5) {
                        ForEach(missing, id: \.self) { id in pointPatternCenterRow(id, label: "Missing center", missing: true) }
                        ForEach(choices, id: \.id) { choice in pointPatternCenterRow(choice.id, label: choice.label) }
                    }
                }.frame(height: min(156, CGFloat(choices.count + missing.count) * 26))
                HStack {
                    Button("Look at Layout", systemImage: "scope", action: document.lookAtPointPatternLayout).disabled(choices.isEmpty)
                    Button("Edit Layout", systemImage: "square.and.pencil", action: document.editCommandProfile)
                        .disabled(!document.canEditCommandProfile || document.isWorking)
                }
            }
        }
    }

    private func pointPatternCenterRow(_ id: CADID, label: String, missing: Bool = false) -> some View {
        let centers = command.pointPatternCenters
        let index = centers.firstIndex(of: id)
        let issue = document.inputIssue?.subshapeKey == id.description ? document.inputIssue?.message : nil
        return HStack(spacing: 5) {
            Text(index.map { String($0 + 1) } ?? "").font(.caption.bold()).monospacedDigit()
                .foregroundStyle(index == 0 ? style.count : style.linear).frame(width: 22)
            if index == 0 {
                Label(label, systemImage: "scope").foregroundStyle(style.count).help("Seed reference")
            } else {
                Toggle(isOn: Binding(get: { index != nil }, set: { enabled in
                    document.setPointPatternCenters(enabled ? centers + [id] : centers.filter { $0 != id })
                })) {
                    if missing || issue != nil { Label(label, systemImage: "exclamationmark.circle").foregroundStyle(style.invalid) }
                    else { Text(label) }
                }.toggleStyle(.checkbox)
                    .disabled(index == nil && centers.count >= BodyPointPatternParameters.countRange.upperBound)
                    .help(issue ?? (missing ? "Remove this missing center." : "Include this copy in the pattern."))
            }
        }.font(.callout)
    }

    private var pathPatternFields: some View {
        let curves = document.pathPatternCurves(in: command.profile)
        let selected = curves.first { $0.id == command.pathPatternEntity }
        let count = try? command.patternCount(command.circularCount, field: .instances, unit: document.unit)
        let omitted = Set(command.omittedPathInstances.map { HolePatternPosition.circular(instance: $0) })
        return VStack(alignment: .leading, spacing: 8) {
            copyResultPicker(field(\.patternResult), newBodyLabel: "New Bodies")
            if command.joinsPatternSource {
                Text("The source and copies must form one connected solid.").font(.caption).foregroundStyle(.secondary)
            }
            Picker("Path Sketch", selection: Binding(get: { command.profile }, set: { @MainActor in document.setCommandProfile($0) })) {
                Text("Select a sketch").tag(nil as CADID?)
                profileOptions()
            }.modelInput(.profile, issue: document.inputIssue, tint: style.invalid)
            Toggle("Connected Curves", isOn: Binding(get: { command.connectedPathPattern }, set: { @MainActor in document.setConnectedPathPattern($0) }))
                .help("Follow a chain of 2 to 16 curves in one sketch, with no branches.")
            Picker(command.connectedPathPattern ? "First Curve" : "Curve", selection: Binding(get: { command.pathPatternEntity }, set: {
                document.setPathPatternCurve($0, in: command.profile)
            })) {
                Text("Select a curve").tag(nil as CADID?)
                if let id = command.pathPatternEntity, selected == nil {
                    Text("Missing curve").tag(Optional(id)).disabled(true)
                }
                ForEach(Array(curves.enumerated()), id: \.element.id) { index, entity in
                    Text("Curve \(index + 1) · \(entity.curve.kind.rawValue.capitalized)").tag(Optional(entity.id))
                }
            }.disabled(curves.isEmpty).modelInput(.path, issue: document.inputIssue, tint: style.invalid)
            if command.connectedPathPattern { connectedPathFields(curves) }
            else {
                Text(document.preview == nil ? "Click a sketch line, arc, circle or spline in the viewport to change the path."
                     : "Choose Show Inputs to pick a different path in the viewport.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if document.canEditCommandProfile {
                Button("Edit Path", systemImage: "square.and.pencil", action: document.editCommandProfile)
                    .disabled(document.isWorking || document.fileFinalizing)
            }
            labeledDimension("Instances", label: "Path pattern instances", input: .instances, maxWidth: 100)
                .help("Include the source as position 1. Skipped positions keep their spacing.")
            Toggle("Set Pitch", isOn: Binding(get: { command.fixedPathPitch }, set: { @MainActor in document.setFixedPathPitch($0) }))
                .help("Set the spacing along the path. The pitch values stay fixed when the path length changes.")
            if command.fixedPathPitch { pathPitchFields(count: count) }
            Toggle("Reverse Direction", isOn: field(\.reversePathPattern))
            pathPatternMetrics
            Picker("Orientation", selection: field(\.keepPatternOrientation)) {
                Text("Follow Tangent").tag(false)
                Text("Keep Orientation").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            Text(command.keepPatternOrientation
                 ? "The source stays fixed. Copies keep the same orientation and offset from the path."
                 : "The source stays fixed. Copies rotate with the tangent, including their offset from the path.")
                .font(.caption).foregroundStyle(.secondary)
            if !omitted.isEmpty { Text("Crosses mark skipped positions.").font(.caption).foregroundStyle(.secondary) }
            patternPositions(omitted, bodies: true, pathCount: count)
        }
    }

    @ViewBuilder private func connectedPathFields(_ curves: [SketchEntity]) -> some View {
        let route = command.pathPatternRoute
        let labels = Dictionary(uniqueKeysWithValues: curves.enumerated().map {
            ($1.id, "Curve \($0 + 1) · \($1.curve.kind.rawValue.capitalized)")
        })
        let missing = route.filter { labels[$0] == nil }
        Text("Choose 2 to 16 connected curves with no branches. Pick an end curve for an open path or any curve on a loop.")
            .font(.caption).foregroundStyle(.secondary)
        if let first = route.first {
            HStack(alignment: .top) {
                if route.count > 1 {
                    DisclosureGroup("\(route.count) curves", isExpanded: $showsPatternRoute) {
                        ForEach(Array(route.enumerated()), id: \.element) { index, id in
                            Text("\(index + 1). \(labels[id] ?? "Missing curve")")
                                .foregroundStyle(labels[id] == nil ? style.invalid : style.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.font(.caption)
                }
                Button("Retrace", systemImage: "arrow.clockwise", action: document.retracePathPattern)
                    .help("Replace the saved route with the curves currently connected to the first curve.")
                    .disabled(labels[first] == nil)
            }.onChange(of: missing, initial: true) { _, missing in
                if !missing.isEmpty { showsPatternRoute = true }
            }
        }
        if let issue = command.pathPatternIssue, document.inputIssue == nil {
            ErrorBanner(message: issue, tint: style.invalid)
        }
    }

    @ViewBuilder private func pathPitchFields(count: Int?) -> some View {
        let unit = document.unit.rawValue
        Toggle("Vary Pitch", isOn: Binding(get: { command.variablePathPitch }, set: { @MainActor in document.setVariablePathPitch($0) }))
            .disabled(!command.variablePathPitch && (count ?? 0) < 3)
            .help("Use at least three positions to vary spacing linearly from the first interval to the last.")
        if command.variablePathPitch {
            labeledDimension("Start Pitch (\(unit))", label: "Path pattern start pitch", input: .pathDistance, maxWidth: 130)
            labeledDimension("End Pitch (\(unit))", label: "Path pattern end pitch", input: .pathEndPitch, maxWidth: 130)
            Text("Spacing changes by the same amount at each step, including skipped positions.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else {
            if let count, count < 3 {
                Text("Use at least 3 instances to vary pitch.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            labeledDimension("Pitch (\(unit))", label: "Path pattern pitch", input: .pathDistance, maxWidth: 130)
                .help("Distance along the path between successive positions. Enter at least 0.001 mm.")
        }
    }

    @ViewBuilder private var pathPatternMetrics: some View {
        if let profile = command.profile, let sketch = document.authoringPart.sketches[profile]?.solution.sketch,
           command.pathPatternEntity != nil, command.pathPatternIssue == nil {
            switch Result(catching: { try PathPatternMetrics(command.pathPatternParameters(unit: document.unit), in: sketch) }) {
            case .success(let metrics):
                Group {
                    LabeledContent("Path Length", value: document.unit.formatEditableLength(metrics.length))
                    if command.fixedPathPitch {
                        if command.variablePathPitch {
                            LabeledContent("Travel", value: document.unit.formatEditableLength(metrics.travel))
                                .help("Distance from the source to the last position along the path.")
                        }
                        LabeledContent(metrics.remainingLabel, value: document.unit.formatEditableLength(metrics.remaining))
                            .help("Distance remaining after the last position, including skipped positions in the count.")
                    } else {
                        LabeledContent("Spacing on Path", value: document.unit.formatEditableLength(metrics.spacing))
                    }
                }.font(.caption).monospacedDigit()
                let hint = if metrics.closed {
                    (command.connectedPathPattern ? "Reverse travels around the loop in the opposite direction." : "Start at local +X. Reverse runs clockwise.")
                    + (command.fixedPathPitch ? " Leave at least 0.001 mm before returning to the start." : " The last position is one step from the start.")
                } else if command.fixedPathPitch {
                    "Pitch sets the distance along the path. Reverse measures from the other end."
                } else { "Positions include both endpoints. Reverse starts at the other end." }
                Text(hint).font(.caption).foregroundStyle(.secondary)
            case .failure(let error):
                if command.fixedPathPitch, let fit = document.fittedPathMetrics(for: command),
                   fit.maximumPitch >= SketchParameters.pathDistanceRange.lowerBound {
                    Group {
                        LabeledContent("Path Length", value: document.unit.formatEditableLength(fit.length))
                        LabeledContent(command.usesVariablePathPitch ? "Maximum Mean Pitch" : "Maximum Pitch",
                                       value: document.unit.formatEditableLength(fit.maximumPitch))
                    }.font(.caption).monospacedDigit()
                }
                if document.inputIssue == nil { ErrorBanner(message: error.localizedDescription, tint: style.invalid) }
            }
        }
    }

    private var patternFields: some View {
        let unit = document.unit
        return VStack(alignment: .leading, spacing: 8) {
            if command.kind == .bodyPattern {
                Picker("Pattern", selection: Binding(get: { command.bodyLayout }, set: { layout in
                    document.changeCommand {
                        switch layout {
                        case .rectangular: $0.setPatternKind(.rectangular, unit: unit)
                        case .circular: $0.setPatternKind(.circular, unit: unit)
                        case .helical: $0.setHelicalPattern(true, unit: unit)
                        }
                    }
                })) { ForEach(ModelCommand.BodyLayout.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            } else {
                Picker("Pattern", selection: Binding(get: { command.patternKind }, set: { kind in
                    document.changeCommand { $0.setPatternKind(kind, unit: unit) }
                })) { ForEach(ModelCommand.PatternKind.allCases, id: \.self) { Text($0.rawValue).tag($0) } }
            }
            switch command.patternKind {
            case .none: EmptyView()
            case .rectangular: rectangularPatternFields
            case .circular: circularPatternFields
            }
            if command.kind == .revolve, command.patternKind != .none {
                Text("Each copy moves the profile and its revolve axis together.").font(.caption).foregroundStyle(.secondary)
            }
            if command.patternKind != .none {
                if let hole = command.hole { patternPositions(hole.omittedPositions, bodies: false) }
                else if command.kind == .bodyPattern { patternPositions(command.omittedBodyPositions, bodies: true) }
            }
        }
    }

    private func patternPositions(_ omissions: Set<HolePatternPosition>, bodies: Bool, pathCount: Int? = nil) -> some View {
        func toggle(_ position: HolePatternPosition) {
            guard bodies else { document.toggleHolePatternPosition(position); return }
            if command.kind == .pathPattern, case .circular(let instance) = position {
                document.changeCommand { $0.omittedPathInstances.formSymmetricDifference([instance]) }
                return
            }
            document.changeCommand { $0.omittedBodyPositions.formSymmetricDifference([position]) }
        }
        func restoreAll() {
            if command.kind == .pathPattern { document.changeCommand { $0.omittedPathInstances = [] } }
            else if bodies { document.changeCommand { $0.omittedBodyPositions = [] } }
            else { document.restoreHolePatternPositions() }
        }
        let positions: [HolePatternPosition]
        if command.kind == .pathPattern {
            if let pathCount, (2...CutPattern.maximumInstances).contains(pathCount) {
                positions = (1...pathCount).map { .circular(instance: $0) }
            } else { positions = [] }
        } else { positions = (try? command.repetitionPattern(unit: document.unit))?.holePositions ?? [] }
        let cuts = bodies ? nil : document.currentHolePatternCuts
        let omitted = positions.filter(omissions.contains).count
        let dormant = omissions.subtracting(positions).sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                if !bodies {
                    PickToggleButton(active: document.isPickingHoleOmissions, title: "Pick Positions",
                                     activeTitle: "Done Picking", icon: "scope", activeIcon: "checkmark", action: document.toggleHoleOmissionPicking)
                        .help("Click a hole center in the viewport to omit or restore that position.")
                        .disabled(!document.isPickingHoleOmissions && !document.canPickHoleOmissions)
                }
                if !omissions.isEmpty { Spacer(); Button("Restore All", action: restoreAll) }
            }
            if !positions.isEmpty {
                if bodies {
                    LabeledContent("Copies", value: "\(positions.count - omitted - 1)").font(.caption).monospacedDigit()
                } else {
                    LabeledContent("Cut positions", value: cuts.map { "\($0.cutCount) of \($0.count)" } ?? "Preview to check")
                        .font(.caption).monospacedDigit()
                }
                LabeledContent("Omitted", value: "\(omitted) of \(positions.count)").font(.caption).monospacedDigit()
            }
            if !positions.isEmpty || !dormant.isEmpty {
                DisclosureGroup("Pattern Positions", isExpanded: $showsPatternPositions) {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(positions.enumerated()), id: \.element) { index, position in
                                let included = !omissions.contains(position)
                                let outcome = included ? cuts?.outcome(at: index + 1) : .omitted
                                HStack {
                                    if position.isSeed {
                                        Label("\(position.title) · Seed", systemImage: "pin").foregroundStyle(.secondary)
                                    } else {
                                        Toggle(position.title, isOn: Binding(get: { !omissions.contains(position) },
                                                                             set: { _ in toggle(position) })).toggleStyle(.checkbox)
                                    }
                                    if let outcome, !bodies {
                                        Spacer(minLength: 6)
                                        Text(outcome.rawValue).foregroundStyle(.secondary)
                                    }
                                }
                            }
                            ForEach(dormant, id: \.self) { position in
                                Button("Restore \(position.title)", systemImage: "arrow.uturn.backward") { toggle(position) }
                                    .buttonStyle(.borderless).help("This omitted position is outside the current pattern count.")
                            }
                        }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 132)
                }
            }
        }
    }

    @ViewBuilder private func gridStepSummary(_ grid: RectangularCutPattern, axes: (String, String) = ("X", "Y")) -> some View {
        if grid.angle != 0 || document.numericInput(.gridAngle, for: command)?.linkedExpression(in: command, unit: document.unit) != nil {
            GridStepSummary(unit: document.unit, angle: grid.angle,
                            column: grid.columns > 1 ? grid.offset(row: 0, column: 1) : nil,
                            row: grid.rows > 1 ? grid.offset(row: 1, column: 0) : nil, axes: axes)
        }
    }

    private var rectangularPatternFields: some View {
        let axes = command.kind == .bodyPattern && command.patternFace == nil ? command.patternPlane.planeAxisLabels : ("X", "Y")
        let basis = command.kind == .bodyPattern ? (command.patternFace == nil ? "world" : "face")
            : command.kind == .hole ? "face" : "sketch"
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow { Text("Grid"); Text("Count"); Text("Step (\(document.unit.rawValue))") }.font(.caption).foregroundStyle(.secondary)
                GridRow {
                    Text("Columns"); commandDimension("Columns", input: .columns).frame(width: 72)
                    if (try? command.patternCount(command.patternColumns, field: .columns)) == 1 { Text("—") }
                    else { commandDimension("Column spacing", input: .columnSpacing) }
                }
                GridRow {
                    Text("Rows"); commandDimension("Rows", input: .rows).frame(width: 72)
                    if (try? command.patternCount(command.patternRows, field: .rows)) == 1 { Text("—") }
                    else { commandDimension("Row spacing", input: .rowSpacing) }
                }
            }
            labeledDimension("Grid Angle (°)", label: "Grid angle", input: .gridAngle, maxWidth: 130)
                .help("Enter −360° to 360° or an angle parameter. Copies keep the original orientation.")
            Text("Positive angles turn the grid from \(basis) +\(axes.0) toward +\(axes.1). Copies stay parallel to the original.")
                .font(.caption).foregroundStyle(.secondary)
            if case .rectangular(let grid) = try? command.repetitionPattern(unit: document.unit) {
                gridStepSummary(grid, axes: axes)
            }
            if HolePatternPick.columnStep.isAvailable(in: command) || HolePatternPick.rowStep.isAvailable(in: command) {
                HStack {
                    if HolePatternPick.columnStep.isAvailable(in: command) { holePatternPickButton(.columnStep) }
                    if HolePatternPick.rowStep.isAvailable(in: command) { holePatternPickButton(.rowStep) }
                }
            }
            Text("Counts include the original. Negative steps reverse a grid direction.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var circularPatternFields: some View {
        let axes = command.kind == .bodyPattern && command.patternFace == nil ? command.patternPlane.planeAxisLabels : ("X", "Y")
        let centerTitle = command.hole.map { $0.placementOrigin == .faceCentroid ? "Orbit Offset" : "Orbit Center" } ?? "Center"
        let helical = command.usesHelicalPattern
        let hint: String = switch command.kind {
        case .bodyPattern where helical && command.patternFace != nil:
            "The center is relative to the face centroid. Each step turns about the outward normal and moves along it. Negative values reverse either motion."
        case .bodyPattern where helical:
            "Each step turns about \(command.patternPlane.normalAxisLabel) and moves along it. Negative values reverse either motion."
        case .bodyPattern where command.patternFace != nil:
            "Center coordinates start at the face centroid. A positive sweep turns about its outward normal."
        case .bodyPattern: "Instances include the source. A positive sweep turns around \(command.patternPlane.normalAxisLabel)."
        case .hole where command.usesPitchCircle: "Seed angle starts at local +X and turns toward +Y. A negative sweep reverses the pattern."
        case .hole: "The sweep is around the face normal. A negative angle reverses the pattern."
        default: "The sweep is around the sketch normal. A negative angle reverses the pattern."
        }
        return VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow { Text("Instances"); commandDimension("Instance count", input: .instances) }
                GridRow { Text("\(centerTitle) \(axes.0) (\(document.unit.rawValue))"); commandDimension("Pattern center \(axes.0)", input: .patternCenterX) }
                GridRow { Text("\(centerTitle) \(axes.1) (\(document.unit.rawValue))"); commandDimension("Pattern center \(axes.1)", input: .patternCenterY) }
                if helical {
                    GridRow { Text("Angle per Step (°)"); commandDimension("Angle per step", input: .sweep) }
                        .help("Enter a nonzero rotation up to 360° per step in either direction.")
                    GridRow { Text("Axial Step (\(document.unit.rawValue))"); commandDimension("Axial step", input: .axialStep) }
                        .help("Distance along the pattern axis from one position to the next.")
                } else {
                    GridRow { Text("Sweep (°)"); commandDimension("Pattern sweep", input: .sweep) }
                }
            }
            if command.hole != nil { holePatternPickButton(.center) }
            else if command.kind == .bodyPattern {
                Toggle("Keep Orientation", isOn: field(\.keepPatternOrientation))
                    .help("Move the center of the source bounds around the axis while keeping each copy parallel to the source.")
                let onDatum = command.patternFace == nil
                PickToggleButton(active: document.isPickingPatternCenter,
                                 title: onDatum ? "Pick Center on Datum" : "Pick Center on Pattern Plane",
                                 activeTitle: "Cancel Center Pick", icon: "scope", action: document.togglePatternCenterPicking)
                    .help(onDatum ? "Click the selected datum. Nearby clicks snap to the world origin."
                          : "Click the supporting plane. Nearby clicks snap to the face centroid.")
                    .disabled(!document.canPickPatternCenter)
            } else if command.supportsProfilePattern {
                let offset = command.acceptsSweepExtent && command.usesStartOffset
                PickToggleButton(active: document.isPickingPatternCenter,
                                 title: offset ? "Pick Center on Start Plane" : "Pick Center on Sketch Plane",
                                 activeTitle: "Cancel Center Pick", icon: "scope", action: document.togglePatternCenterPicking)
                    .help(offset ? "Click to place the center on the offset start plane. Nearby profile points and the origin snap."
                          : "Click to place the center on the sketch plane. Nearby sketch points and the origin snap.")
                    .disabled(!document.canPickPatternCenter)
            }
            if helical {
                if let span = command.helicalPatternSpan(unit: document.unit) {
                    LabeledContent("To instance \(span.instance)", value: "\(ModelCommand.angleText(span.angle))° · \(document.unit.formatEditableLength(span.rise))")
                        .monospacedDigit().foregroundStyle(style.count)
                        .help("Total rotation and axial travel from the seed to the last included position.")
                }
                Text("The source is instance 1. Skipped positions leave gaps.").font(.caption).foregroundStyle(.secondary)
            } else if case .circular(let pattern)? = try? command.repetitionPattern(unit: document.unit) {
                LabeledContent("Angle step", value: "\(ModelCommand.angleText(pattern.angularStep))°").monospacedDigit().foregroundStyle(style.count)
            }
            Text(hint).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func holePatternPickButton(_ pick: HolePatternPick) -> some View {
        PickToggleButton(active: document.holePatternPick == pick, title: pick.action, activeTitle: pick.cancelAction, icon: "scope") {
            document.toggleHolePatternPick(pick)
        }.help(pick.prompt).disabled(document.isWorking && !document.isPreviewing)
    }

    @ViewBuilder private func commandDimension(_ label: String, input field: ModelInputError.Field, autofocus: Bool = false) -> some View {
        if let input = document.numericInput(field, for: command) {
            let unit = document.unit
            let binding = Binding(get: { input.text(in: command) ?? "" }, set: { text in document.changeCommand { input.setText(text, in: &$0) } })
            let scrub = input.value(in: command, unit: unit).flatMap { value -> ModelDimensionField.Scrub? in
                guard value.isFinite else { return nil }
                return ModelDimensionField.Scrub(value: value, step: input.step, bounds: input.bounds(at: value),
                                                 integral: input.kind == .count) { next, gesture in
                    document.scrubCommand(input, to: next, gesture: gesture)
                }
            }
            let focus = modelFocus?.feature == command.id ? modelFocus : nil
            let color = input.kind == .length ? style.linear : style.count, scrubDisabled = document.isWorking && !document.isPreviewing
            HStack(spacing: scrub?.integral == true ? 4 : 5) {
                ModelDimensionField(label: label, value: binding, submit: {
                    if document.canApplyPreview { document.applyPreview() } else { document.previewCommand() }
                }, cancel: document.cancelCommand, scrub: scrubDisabled ? nil : scrub,
                   autofocus: autofocus && focus == nil, textColor: autofocus && focus == nil ? nil : color,
                   focusRequest: focus?.field == field ? focus?.token : nil)
                    .frame(height: autofocus && focus == nil ? 23 : 21)
                    .modelInput(field, issue: document.inputIssue, tint: style.invalid)
                if let scrub {
                    DimensionScrubber(label: label, value: scrub.value, step: scrub.step, bounds: scrub.bounds,
                                      color: color, integral: scrub.integral, change: scrub.change).disabled(scrubDisabled)
                }
            }
        }
    }

    private func field<Value>(_ path: WritableKeyPath<ModelCommand, Value>) -> Binding<Value> {
        Binding(get: { command[keyPath: path] }, set: { value in document.changeCommand { $0[keyPath: path] = value } })
    }

    private func bodyRoleField(_ role: ModelCommand.BodyRole) -> some View {
        let version = command.body(in: role), active = document.bodyPickRole == role
        let title = command.bodyRoleTitle(role), label = title.lowercased()
        let bodies = document.commandBodies(for: command, role: role).filter { $0.id != (role == .tool ? command.target?.bodyId : nil) }
        let names = document.bodyDisplayNames
        return HStack(spacing: 7) {
            BodyVersionPicker(title: title, placeholder: "Select a \(label) body",
                              selection: Binding(get: { version }, set: { document.setCommandBody($0, for: role) }),
                              bodies: bodies, names: names) { missing in
                document.authoringPart.package.manifest.bodies.contains { $0.id == missing.bodyId }
                    ? "Unavailable · \(names.label(for: missing.bodyId))" : "Missing body"
            }.modelInput(role == .target ? .target : .tool, issue: document.inputIssue, tint: style.invalid)
            Button { document.toggleBodyPicking(for: role) } label: {
                Image(systemName: active ? "cursorarrow.rays" : "cursorarrow")
                    .frame(minWidth: 16).foregroundStyle(active ? (role == .target ? style.linear : style.count) : Color.primary)
            }
            .help(active ? "Stop choosing the \(label)" : "Pick \(label) in viewport")
            .accessibilityLabel("Pick \(label) in viewport").accessibilityAddTraits(active ? .isSelected : [])
            .disabled(!active && !document.canPickBody(for: role))
        }
    }

    private var fittedPartFields: some View {
        let opening = switch command.fittedPartKind {
        case .enclosure: "Opens along the source’s local +Z axis."
        case .bracket: "The back sits on the source’s local −Y side."
        case .sleeve: "Opens at both ends along the source’s local Z axis."
        }
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Shape", selection: field(\.fittedPartKind)) { ForEach(FittedPartKind.allCases, id: \.self) { Text($0.title).tag($0) } }
            note("Uses the source’s local bounding box. \(opening)")
            unitDim("Clearance", label: "Fit clearance", input: .fitClearance).help("Gap between the source bounds and each adjacent inside wall")
            unitDim("Wall Thickness", label: "Wall thickness", input: .amount)
            Toggle("Follow Source Position", isOn: binding(command.fittedPartFollowsSource, document.setFittedPartFollowsSource))
                .help("Turn off to keep the fitted part in its current position while its size follows the source")
        }
    }

    private var transformFields: some View {
        let circular = command.transformMode == .circularEdges
        let hint = circular ? "Positive offset follows the fixed edge’s axis arrow. Twist turns around that axis."
            : "The face centers line up. Positive gap moves outward from the fixed face. Twist turns around that normal."
        return VStack(alignment: .leading, spacing: 8) {
            if command.kind == .bodyInstance { note("The instance follows its source geometry and keeps its own placement.") }
            else { enumPicker("Mode", selection: binding(command.transformMode, document.setTransformMode)) }
            if command.alignsReferences {
                ForEach(ModelCommand.AlignmentRole.allCases, id: \.self) { alignmentReferenceField($0) }
                Picker(circular ? "Axis Directions" : "Face Normals", selection: field(\.alignmentNormalRelation)) {
                    ForEach(RigidTransform.FaceAlignment.NormalRelation.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                unitDim(circular ? "Axial Offset" : "Gap", label: circular ? "Axial offset" : "Alignment gap", input: .alignmentGap)
                angleDim("Twist", label: "Alignment twist", input: .alignmentTwist)
                note(hint)
            } else {
                transformPivotFields("Rotation Pivot", centroidHint: "Uses the current body’s center of mass before the move.")
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 8) {
                    GridRow { Text("Axis"); Text("Rotation (°)"); Text("Move (\(document.unit.rawValue))") }.font(.caption).foregroundStyle(.secondary)
                    ForEach(0..<3) { index in
                        let axis = ["X", "Y", "Z"][index]
                        GridRow {
                            Text(axis)
                            commandDimension("Rotate \(axis) in degrees", input: .rotation(index))
                            commandDimension("Move \(axis) in \(document.unit.rawValue)", input: .translation(index))
                        }
                    }
                }
                note("Drag viewport arrows to move or rings to rotate.")
            }
        }
    }

    private var bodyScaleFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            labeledDimension("Scale Factor", label: "Scale factor", input: .amount, maxWidth: 130)
            transformPivotFields("Scale Pivot", centroidHint: "Uses the current body’s center of mass before scaling.")
        }
    }

    @ViewBuilder private func transformPivotFields(_ title: String, centroidHint: String) -> some View {
        enumPicker(title, selection: binding(command.transformPivot, document.setTransformPivot))
        if command.transformPivot == .custom {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 6) {
                ForEach(0..<3) { index in
                    let axis = ["X", "Y", "Z"][index]
                    GridRow { Text("Pivot \(axis) (\(document.unit.rawValue))"); commandDimension("Pivot \(axis)", input: .pivot(index)).frame(maxWidth: 130) }
                }
            }
        } else if command.transformPivot == .centroid { note(centroidHint) }
    }

    private func alignmentReferenceField(_ role: ModelCommand.AlignmentRole) -> some View {
        let circular = command.transformMode == .circularEdges, fastener = command.kind == .fastenerBlank
        let title = fastener ? "Seat Rim" : role.title(for: command.transformMode)
        let active = document.isPickingAlignmentReference(role), bodies = document.alignmentBodies(for: role, command: command)
        let reference = command.alignmentReference(for: role).map(document.alignmentReferenceLabel)
            ?? (fastener ? "At origin" : circular ? "Select a circular edge" : "Select a planar face")
        return VStack(alignment: .leading, spacing: 5) {
            LabeledContent(title, value: reference)
            HStack(spacing: 8) {
                PickToggleButton(active: active, title: "Pick \(title)", activeTitle: "Cancel Pick") {
                    document.toggleAlignmentReferencePicking(role)
                }.accessibilityLabel(active ? "Cancel \(title) Pick" : "Pick \(title)")
                    .disabled(!active && !document.canPickAlignmentReferenceInViewport(role))
                if circular {
                    namedAlignmentEdgeMenu(bodies, title: "Choose \(title)") { document.setAlignmentReference($1, on: $0, role: role) }
                } else {
                    namedPlanarFaceMenu(bodies, title: "Choose \(title)") { document.setAlignmentReference($1, on: $0, role: role) }
                }
            }
            if active {
                Button("Fit Reference Bodies", systemImage: "viewfinder", action: document.fitAlignmentChoices)
                    .disabled(!document.canFitAlignmentChoices)
            }
        }.modelInput(role.inputField(for: command.transformMode), issue: document.inputIssue, tint: style.invalid)
    }

    private func namedAlignmentEdgeMenu(_ bodies: [EvaluatedBody], title: String,
                                        select: @escaping (BodyVersion, String) -> Void) -> some View {
        Menu(title) {
            ForEach(bodies) { body in
                let mesh = body.scene.mesh, edges = document.alignmentRims(in: mesh, for: command).sorted { $0.key < $1.key }
                if !edges.isEmpty {
                    Menu(document.bodyDisplayNames.label(for: body.id, includingVisibility: true)) {
                        ForEach(edges, id: \.key) { edge in
                            if let key = mesh.edgeReferences[edge.key] {
                                Button("Edge \(edge.key) · Ø \(document.unit.formatEditableLength(2 * edge.radius))") { select(body.version, key) }
                            }
                        }
                    }
                }
            }
        }.disabled(bodies.isEmpty || !document.canPickModelPlaneFace).help("Choose a saved circular edge by body, including hidden bodies.")
    }

    private func datumPlanePicker(selection: DatumPlane?, fallback: String?) -> some View {
        Picker(command.kind.solidPlaneTitle,
               selection: Binding(get: { selection }, set: { if let v = $0 { document.setModelPlaneDatum(v) } })) {
            if let fallback { Text(fallback).tag(nil as DatumPlane?) }
            ForEach(DatumPlane.allCases, id: \.self) { Text($0.rawValue + " datum").tag(Optional($0)) }
        }
    }

    private enum SplitPlaneChoice: Hashable {
        case datum(DatumPlane), sketch(CADID), face
    }

    private var splitPlanePicker: some View {
        let sketches = document.splitSketchPlaneChoices(before: command.id)
        let selection: SplitPlaneChoice = if let datum = command.solidPlaneDatum {
            .datum(datum)
        } else if let sketch = command.splitSketchPlane {
            .sketch(sketch)
        } else {
            .face
        }
        return Picker(command.kind.solidPlaneTitle, selection: Binding(get: { selection }, set: { choice in
            switch choice {
            case .datum(let datum): document.setModelPlaneDatum(datum)
            case .sketch(let sketch): document.setSplitSketchPlane(sketch)
            case .face: break
            }
        })) {
            if selection == .face {
                Text(document.modelPlaneLabel(command.solidPlane)).tag(SplitPlaneChoice.face)
            } else if let sketch = command.splitSketchPlane, !sketches.contains(where: { $0.id == sketch }) {
                Text(document.modelPlaneLabel(command.solidPlane)).tag(SplitPlaneChoice.sketch(sketch)).disabled(true)
            }
            Section("Origin Planes") {
                ForEach(DatumPlane.allCases, id: \.self) { plane in
                    Text(plane.rawValue + " datum").tag(SplitPlaneChoice.datum(plane))
                }
            }
            if !sketches.isEmpty {
                Section("Sketch Planes") {
                    ForEach(sketches, id: \.id) { sketch in Text(sketch.label).tag(SplitPlaneChoice.sketch(sketch.id)) }
                }
            }
        }
        .help("Choose a solved sketch earlier in the timeline to use its plane, including hidden sketches.")
        .accessibilityIdentifier("split-plane-selector")
    }

    private func copyResultPicker(_ selection: Binding<BodyCopyResult>, newBodyLabel: String) -> some View {
        Picker("Result", selection: selection) {
            Text(newBodyLabel).tag(BodyCopyResult.newBody); Text(BodyCopyResult.joinSource.title).tag(BodyCopyResult.joinSource)
        }.pickerStyle(.segmented)
    }

    private var solidPlaneFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            if command.kind == .bodyMirror {
                copyResultPicker(field(\.mirrorResult), newBodyLabel: "New Body")
                if command.joinsMirrorSource {
                    Text("The reflected solid must share a face or overlap the source.").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                Picker("Sides to keep", selection: field(\.splitResult)) {
                    ForEach(BodySplitParameters.Result.allCases, id: \.self) { result in
                        Text(result.title).tag(result)
                    }
                }
            }
            if command.kind == .bodySplit {
                splitPlanePicker.modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            } else {
                datumPlanePicker(selection: command.solidPlaneDatum,
                                 fallback: command.solidPlaneDatum == nil ? document.modelPlaneLabel(command.solidPlane) : nil)
            }
            HStack(spacing: 8) {
                PickToggleButton(active: document.isPickingModelPlaneFace, title: "Pick Planar Face",
                                 activeTitle: "Cancel Face Pick", action: document.toggleModelPlaneFacePicking)
                    .disabled(!document.canPickModelPlaneFace).help("Choose a planar face on a visible body.")
                if command.kind == .bodyMirror {
                    namedPlanarFaceMenu(document.midplaneBodies(before: command.id), select: document.setModelPlaneFace)
                }
            }.modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            labeledDimension("Plane offset (\(document.unit.rawValue))", label: "Plane offset", input: .amount, maxWidth: 130)
            let normal = command.solidPlaneDatum?.normalAxisLabel
                ?? (command.splitSketchPlane == nil ? "the selected face’s outward normal" : "the sketch plane’s normal (local +Z)")
            if command.kind == .bodySplit {
                if command.solidPlaneDatum != nil {
                    Button("Center on Target", systemImage: "scope", action: document.centerSplitPlane)
                        .disabled(!document.canCenterSplitPlane)
                        .help("Move the datum to the midpoint of the target’s bounds along the plane normal.")
                }
                Text("The positive side follows \(normal). The negative side keeps the source body’s identity, and the positive side has its own.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Positive offset follows \(normal).").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var bodyPatternPlaneFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            copyResultPicker(field(\.patternResult), newBodyLabel: "New Bodies")
            if command.joinsPatternSource { Text("The source and copies must form one connected solid.").font(.caption).foregroundStyle(.secondary) }
            datumPlanePicker(selection: command.patternFace == nil ? command.patternPlane : nil,
                             fallback: command.patternFace.map(document.modelPlaneLabel))
            HStack(spacing: 8) {
                PickToggleButton(active: document.isPickingModelPlaneFace, title: "Pick Planar Face",
                                 activeTitle: "Cancel Face Pick", action: document.toggleModelPlaneFacePicking)
                    .disabled(!document.canPickModelPlaneFace)
                namedPlanarFaceMenu(document.midplaneBodies(before: command.id)) { document.setBodyPatternFace($0, key: $1) }
            }
            Button("Look at Pattern Plane", systemImage: "viewfinder") { document.lookAtPatternPlane(animated: !reduceMotion) }
                .disabled(command.bodyPatternFrame == nil)
        }.modelInput(.support, issue: document.inputIssue, tint: style.invalid)
    }

    private var shellFields: some View {
        let unit = document.unit, centered = command.shellMethod == .thickenSymmetric, twoSided = command.shellMethod == .thickenTwoSided
        return VStack(alignment: .leading, spacing: 8) {
            enumPicker("Method", selection: binding(command.shellMode, document.setShellMode)).disabled(command.mountsEnabled || command.rimEnabled || !command.shellWalls.isEmpty)
            if command.offsetShell {
                if command.thickenFace {
                    enumPicker("Direction", selection: bound(command.shellDirection) { dir in
                        document.changeCommand { $0.setShellDirection(dir, unit: unit) }
                    }).pickerStyle(.menu)
                    let explanation = switch command.shellDirection {
                    case .twoSided: "Set each thickness from the selected surface. The two values add up to the full wall thickness."
                    case .symmetric: "Grow half the total thickness on each side of the selected surface."
                    case .inward, .outward: "Thicken a plane, cylinder, cone, torus, sphere or freeform face along its normal."
                    }
                    note("\(explanation) This replaces the solid. Duplicate it first to keep the original.", wraps: false)
                } else {
                    Picker("Direction", selection: field(\.shellDirection)) {
                        Text("Inward").tag(ModelCommand.ShellDirection.inward); Text("Outward").tag(ModelCommand.ShellDirection.outward)
                    }.pickerStyle(.segmented).labelsHidden()
                    note(command.outwardShell ? "Keep the inside fit. Walls grow outside the original solid."
                         : "Keep the outside size. Walls grow into the original solid.", wraps: false)
                    Toggle("Sealed cavity", isOn: bound(command.sealedShell) { sealed in
                        document.changeCommand { value in
                            value.sealedShell = sealed
                            if !sealed {
                                if let key = value.shellOpening, value.shellWalls.contains(key) { value.shellOpening = nil }
                                value.extraShellOpenings = value.extraShellOpenings.filter { !value.shellWalls.contains($0) }
                                if !value.shellWalls.isEmpty { value.roundedShell = false }
                            }
                        }
                    })
                    note(command.sealedShell ? "Keep every face. Use Section to inspect the enclosed space."
                         : "Choose planes, cylinders or cones, or one torus on a hollow elbow. Shift-click to pick more faces.", wraps: false)
                    if command.outwardShell && !command.sealedShell {
                        Toggle("Round outside corners", isOn: field(\.roundedShell)).disabled(!command.shellWalls.isEmpty)
                            .help("Blend convex corners with a radius equal to the wall thickness.")
                    }
                }
            }
            if !command.sealedShell { shellOpeningFields }
            if twoSided {
                unitDim("Inward Thickness", label: command.amountLabel, input: .amount)
                    .help("Measure from the reference surface into the original solid.")
                unitDim("Outward Thickness", label: "Outward thickness", input: .outwardThickness)
                    .help("Measure from the reference surface away from the original solid.")
            } else {
                unitDim(centered ? "Total Thickness" : "Wall Thickness", label: command.amountLabel, input: .amount)
                    .help(centered ? "Enter the full wall thickness. A 4 mm wall extends 2 mm on either side."
                          : "Measure perpendicular to the outside wall, including on tapered faces.")
            }
            if command.shellMethod?.allowsWallOverrides == true { independentShellWallFields }
            if !command.offsetShell {
                Toggle("Independent Floor Thickness", isOn: bound(command.hasIndependentShellFloor) { enabled in
                    document.changeCommand { $0.setIndependentShellFloor(enabled, unit: unit) }
                })
                if command.hasIndependentShellFloor { unitDim("Floor Thickness", label: "Floor thickness", input: .floorThickness) }
                else { note("The floor uses the wall thickness.", wraps: false) }
                rimFields
                mountingFields
            }
        }
    }

    @ViewBuilder private var independentShellWallFields: some View {
        if let target = command.target {
            let choices = document.independentShellWallChoices
            ForEach(Array(command.shellWalls.enumerated()), id: \.element) { i, key in
                HStack {
                    unitDim(document.shellOpeningLabel(key, on: target), label: "Wall \(i + 1) thickness", input: .shellWall(i))
                    Button("Use default thickness", systemImage: "minus.circle") {
                        document.changeCommand { $0.removeShellWall(key) }
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Menu("Add Independent Wall…") {
                ForEach(choices, id: \.key) { choice in
                    Button(choice.label) { document.changeCommand { $0.addShellWall(choice.key, unit: document.unit) } }
                }
            }.disabled((!command.sealedShell && command.shellOpening == nil) || choices.isEmpty || command.shellWalls.count >= ShellParameters.maxWalls)
            if !command.shellWalls.isEmpty {
                note("Other walls use Wall Thickness. Independent walls keep sharp corners.", wraps: false)
            }
        }
    }

    @ViewBuilder private var rimFields: some View {
        let unit = document.unit
        Divider()
        Toggle("Lip and Groove", isOn: Binding(get: { command.rimEnabled }, set: { enabled in
            document.changeCommand { $0.setRimEnabled(enabled, unit: unit) }
        }))
        if command.rimEnabled {
            Picker("Rim", selection: field(\.rimKind)) {
                Text("Lip").tag(ShellParameters.Rim.Kind.lip)
                Text("Groove").tag(ShellParameters.Rim.Kind.groove)
            }.pickerStyle(.segmented)
            unitDim("Lip Width", label: "Lip width", input: .rimWidth)
            unitDim("Lip Height", label: "Lip height", input: .rimHeight)
            if command.rimKind == .groove {
                unitDim("Each Side", label: "Side clearance", input: .rimClearance)
                unitDim("At Tip", label: "End clearance", input: .rimEndClearance)
                Text("Use the mating lip dimensions. Each side adds clearance to the width. Tip clearance adds depth.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Centers a continuous lip on the wall around the opening.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder private var mountingFields: some View {
        let unit = document.unit
        Divider()
        Toggle("Mounting Bosses", isOn: Binding(get: { command.mountsEnabled }, set: { enabled in
            document.changeCommand {
                if enabled && !$0.mountsConfigured { $0.loadMounts(.init(), unit: unit) }
                $0.mountsEnabled = enabled
            }
        }))
        if command.mountsEnabled {
            let m = command.mounts
            Text("Centered on the floor · \(unit.rawValue)").font(.caption).foregroundStyle(.secondary)
            Stepper("Columns \(m.columns)", value: field(\.mounts.columns), in: 1...(16 / m.rows))
            if m.columns > 1 { labeledDimension("X pitch", label: "Boss X pitch", input: .columnSpacing) }
            Stepper("Rows \(m.rows)", value: field(\.mounts.rows), in: 1...(16 / m.columns))
            if m.rows > 1 { labeledDimension("Y pitch", label: "Boss Y pitch", input: .rowSpacing) }
            mountDimension("Boss diameter", \.mounts.diameter)
            mountDimension("Boss height", \.mounts.height)
            mountDimension("Rib length", \.mounts.ribLength)
            mountDimension("Pilot diameter", \.mounts.pilotDiameter)
            mountDimension("Pilot depth", \.mounts.pilotDepth)
            if m.pilotDepth > 0, let floor = try? command.dimensionValue(command.hasIndependentShellFloor ? .floorThickness : .amount, unit: unit) {
                let remaining = m.height + floor - m.pilotDepth
                if remaining < 0.01 {
                    Label("Pilot too deep for this floor", systemImage: "exclamationmark.triangle").foregroundStyle(style.invalid)
                } else {
                    Label("\(unit.formatEditableLength(remaining)) below pilot", systemImage: "arrow.down.to.line")
                        .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                }
            }
            Text("Depth starts at the boss top. Use zero rib length to omit ribs or zero both pilot values for solid bosses.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func mountDimension(_ name: String, _ path: WritableKeyPath<ModelCommand, Double>) -> some View {
        let mm = document.unit.multiplier
        let value = Binding<Double>(get: { command[keyPath: path] / mm },
                                    set: { new in document.changeCommand { $0[keyPath: path] = new * mm } })
        return HStack {
            Text(name)
            Spacer()
            TextField(name, value: value, format: .number.precision(.fractionLength(0...6)))
                .labelsHidden().multilineTextAlignment(.trailing).frame(maxWidth: 100)
        }
    }

    private var shellOpeningFields: some View {
        let openings = command.target.map { document.shellOpeningChoices(for: $0) } ?? [], unit = document.unit
        let canChooseOpening = document.canPickModelPlaneFace && !openings.isEmpty && !document.isCheckingShellOpenings
        return Group {
            HStack(spacing: 7) {
                Picker(command.thickenFace ? "Surface" : "Opening", selection: Binding(get: { command.shellOpening }, set: { document.setShellOpening($0) })) {
                    if command.shellOpening == nil { Text("Select face").tag(nil as String?).disabled(true) }
                    else if !openings.contains(where: { $0.key == command.shellOpening }) {
                        Text(command.thickenFace ? "Unavailable surface" : "Unavailable opening").tag(command.shellOpening).disabled(true)
                    }
                    ForEach(openings, id: \.key) { choice in
                        let suffix = choice.area.map { " · \(MeasurementReading(mode: .area, magnitude: $0).formatted(in: unit))" } ?? ""
                        Text(choice.label + suffix).tag(Optional(choice.key))
                    }
                }.disabled(!canChooseOpening)
                PickToggleButton(active: document.isPickingModelPlaneFace, title: command.thickenFace ? "Pick Surface" : "Pick Opening Face",
                                 activeTitle: "Cancel Face Pick", iconOnly: true, action: document.toggleModelPlaneFacePicking)
                    .disabled(!canChooseOpening && !document.isPickingModelPlaneFace)
            }.modelInput(.support, issue: document.inputIssue, tint: style.invalid)
            if command.shellMode == .general, let target = command.target {
                let available = openings.filter { $0.key != command.shellOpening && !command.extraShellOpenings.contains($0.key) && !command.shellWalls.contains($0.key) }
                ForEach(command.extraShellOpenings, id: \.self) { key in
                    HStack {
                        Text(document.shellOpeningLabel(key, on: target))
                        Spacer()
                        Button("Remove opening", systemImage: "minus.circle") { document.toggleExtraShellOpening(key) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(!document.canPickModelPlaneFace)
                    }
                }
                Menu("Add Opening…") {
                    ForEach(available, id: \.key) { choice in
                        Button(choice.label) { document.toggleExtraShellOpening(choice.key) }
                    }
                }.disabled(!canChooseOpening || command.shellOpening == nil || available.isEmpty ||
                           command.extraShellOpenings.count >= ShellParameters.maxOpenings - 1)
            }
            if document.isCheckingShellOpenings { ProgressView("Checking opening faces…").controlSize(.small) }
            else if let issue = document.shellOpeningIssue {
                Label(issue, systemImage: "exclamationmark.circle").font(.caption).foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            Button(command.thickenFace ? "Look at Surface" : "Look at Opening", systemImage: "viewfinder") { document.lookAtShellOpening(animated: !reduceMotion) }.disabled(!document.canLookAtShellOpening)
            if let depths = document.shellDepths {
                LabeledContent("Stock Depth", value: unit.formatEditableLength(depths.stock))
                if let cavity = depths.cavity {
                    LabeledContent("Cavity Depth", value: unit.formatEditableLength(cavity))
                }
            }
        }
    }

    private var sweepEndFaceFields: some View {
        let bodies = document.sweepEndFaceBodies(for: command)
        let requiresCoverage = command.acceptsSweepExtent && command.requiresEndFaceCoverage
        let hint: String? = if bodies.isEmpty { "Create an earlier body with a planar face." }
            else if !document.isPickingModelPlaneFace && !document.canPickSweepEndFaceInViewport && document.canPickModelPlaneFace {
                "Use Choose End Face to pick a face on a hidden body."
            } else if command.supportsPattern && command.patternKind != .none && !requiresCoverage { "Choose a plane that every copy can reach." }
            else { nil }
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("End Face", value: document.sweepEndFaceLabel(command.endFace, before: command.id))
                HStack(spacing: 8) {
                    PickToggleButton(active: document.isPickingModelPlaneFace, title: "Pick End Face",
                                     activeTitle: "Cancel Face Pick", action: document.toggleModelPlaneFacePicking)
                        .disabled(!document.isPickingModelPlaneFace && !document.canPickSweepEndFaceInViewport)
                    namedPlanarFaceMenu(bodies, title: "Choose End Face", select: document.setSweepEndFace)
                }
                if document.isPickingModelPlaneFace {
                    Button("Fit End Face Bodies", systemImage: "viewfinder", action: document.fitSweepEndFaceBodies)
                        .disabled(!document.canFitSweepEndFaceBodies)
                }
                if let hint { Text(hint).font(.caption).foregroundStyle(.secondary) }
            }.modelInput(command.endFaceField, issue: document.inputIssue, tint: style.invalid)
            if command.acceptsSweepExtent {
                Toggle("Require Face Coverage", isOn: Binding(get: { command.requiresEndFaceCoverage }, set: { enabled in
                    document.changeCommand { $0.requiresEndFaceCoverage = enabled }
                }))
                .help("Verify the full profile against the selected end face.")
                .accessibilityIdentifier("require-end-face-coverage")
                if requiresCoverage {
                    Text("Each projected profile must fit inside the face and avoid its openings.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            labeledDimension("End Offset (\(document.unit.rawValue))", label: "End offset", input: .endOffset, maxWidth: 130)
            Text("Positive stops short of the face. Negative goes past it.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func namedPlanarFaceMenu(_ bodies: [EvaluatedBody], title: String = "Choose Face",
                                     select: @escaping (BodyVersion, String) -> Void) -> some View {
        Menu(title) {
            ForEach(bodies) { body in
                let mesh = body.scene.mesh, faces = mesh.persistentPlanarFaceOrdinals.sorted()
                if !faces.isEmpty {
                    Menu(document.bodyDisplayNames.label(for: body.id, includingVisibility: true)) {
                        ForEach(faces, id: \.self) { ordinal in
                            if let key = mesh.faceReferences[ordinal] { Button("Face \(ordinal)") { select(body.version, key) } }
                        }
                    }
                }
            }
        }.disabled(bodies.isEmpty || !document.canPickModelPlaneFace).help("Choose a persistent planar face by body, including hidden bodies.")
    }

    private var draftFields: some View {
        let mesh = command.target.flatMap { document.authoringPart.versions[$0]?.scene.mesh }
        let neutralChoices = mesh?.persistentPlanarFaceOrdinals.sorted() ?? []
        let missing = command.draftWalls.filter { !command.draftWallChoices.contains($0) }
        let canSelectAll = !command.draftWallChoices.isEmpty
            && Set(command.draftWalls) != Set(command.draftWallChoices)
        let selectAll = { document.changeCommand { $0.draftWalls = $0.draftWallChoices } }
        func label(_ key: String) -> String { mesh?.faceOrdinal(for: key).map { "Face \($0)" } ?? "Unavailable face" }
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent(command.usesStartOffset ? "Depth Reference" : "Neutral Face", value: command.draftNeutral.map(label) ?? "Choose a face")
                HStack {
                    PickToggleButton(active: document.isPickingModelPlaneFace, title: command.usesStartOffset ? "Pick Reference Face" : "Pick Neutral Face",
                                     activeTitle: "Cancel Face Pick", action: document.toggleModelPlaneFacePicking)
                        .disabled(!document.isPickingModelPlaneFace && !document.canPickModelPlaneFace)
                    Menu("Choose Face") {
                        ForEach(neutralChoices, id: \.self) { ordinal in
                            if let ref = mesh?.faceReferences[ordinal] { Button("Face \(ordinal)") { document.setDraftNeutral(ref) } }
                        }
                    }.disabled(neutralChoices.isEmpty || !document.canPickModelPlaneFace)
                }
            }.modelInput(.support, issue: document.inputIssue, tint: style.invalid)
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
                    PickToggleButton(active: document.isPickingDraftWalls, title: "Pick Walls",
                                     activeTitle: "Done Picking Walls", activeIcon: "checkmark", action: document.toggleDraftWallPicking)
                        .disabled(command.draftWallChoices.isEmpty)
                    Menu("Choose Walls") {
                        Button("Select All Walls", action: selectAll).disabled(!canSelectAll)
                        Button("Clear Walls") { document.changeCommand { $0.draftWalls = [] } }.disabled(command.draftWalls.isEmpty)
                        Divider()
                        ForEach(command.draftWallChoices, id: \.self) { key in
                            Button { document.toggleDraftWall(key) } label: {
                                if command.draftWalls.contains(key) { Label(label(key), systemImage: "checkmark") } else { Text(label(key)) }
                            }
                        }
                    }.disabled(command.draftWallChoices.isEmpty && command.draftWalls.isEmpty)
                }
                if command.draftNeutral != nil && command.draftWallChoices.isEmpty && !document.isWorking {
                    Text("No supported walls meet this face.").font(.caption).foregroundStyle(.secondary)
                }
                if !missing.isEmpty && !document.isWorking {
                    Button("Remove \(missing.count) Unavailable \(missing.count == 1 ? "Wall" : "Walls")") {
                        document.changeCommand { $0.draftWalls.removeAll { missing.contains($0) } }
                    }.foregroundStyle(style.invalid)
                }
            }.modelInput(.faces, issue: document.inputIssue, tint: style.invalid)
            VStack(alignment: .leading, spacing: 6) {
                Text("Draft angle (°)").accessibilityHidden(true)
                commandDimension("Draft angle (°)", input: .amount)
            }
            Toggle("Parting Line", isOn: binding(command.usesStartOffset, document.setUsesStartOffset))
            if command.usesStartOffset {
                unitDim("Parting Depth", label: "Parting depth", input: .startOffset)
                Text("Measure inward from the selected face. The section stays fixed here. Positive angles narrow both ends.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Positive angles narrow the body away from the neutral face. Negative angles widen it.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var threadFields: some View {
        let walls = command.target.map(document.threadWallChoices(on:)) ?? []
        let rims = document.threadRimChoices
        let wall = walls.first { $0.key == document.threadWallRequest?.wall }
        let mesh = command.target.flatMap { document.authoringPart.versions[$0]?.scene.mesh }
        let rim = command.threadRim.flatMap { key in rims.first { $0.key == mesh?.preferredEdgeReference(key) } }
        let stock = rim ?? rims.first
        let unit = document.unit
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Cylindrical Wall", value: wall.map { "Face \($0.ordinal)" }
                               ?? (command.threadWall == nil ? "Choose a face" : "Unavailable face"))
                HStack {
                    threadPickButton(.wall, title: "Pick Wall")
                    Menu("Choose Wall") {
                        ForEach(walls, id: \.ordinal) { wall in
                            Button("Face \(wall.ordinal)") { document.setThreadReference(.wall, key: wall.key) }
                        }
                    }.disabled(walls.isEmpty || !document.canPickThreadReference(.wall))
                }
            }.modelInput(.faces, issue: document.inputIssue, tint: style.invalid)
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Start Rim", value: rim.map { "Rim \($0.ordinal)" }
                               ?? (command.threadRim == nil ? "Choose an end" : "Unavailable rim"))
                HStack {
                    threadPickButton(.rim, title: "Pick Rim")
                    Menu("Choose Rim") {
                        ForEach(rims) { rim in
                            let position = [rim.center.x, rim.center.y, rim.center.z].map { Dimensions.format($0, unit: unit) }.joined(separator: ", ")
                            Button("Rim \(rim.ordinal) · (\(position)) \(unit.rawValue)") { document.setThreadReference(.rim, key: rim.key) }
                        }
                    }.disabled(rims.isEmpty || !document.canPickThreadReference(.rim))
                    if document.isLoadingThreadRims { ProgressView().controlSize(.small) }
                }
                if let issue = document.threadRimIssue { Text(issue).font(.caption).foregroundStyle(style.invalid) }
            }.modelInput(.edges, issue: document.inputIssue, tint: style.invalid)
            if let stock {
                LabeledContent("Form", value: stock.isInternal ? "Internal" : "External")
                LabeledContent(stock.isInternal ? "Pilot Bore" : "Shaft Diameter",
                               value: "\(Dimensions.format(stock.stockDiameter, unit: unit)) \(unit.rawValue)")
                LabeledContent("Available Length", value: "\(Dimensions.format(stock.availableLength, unit: unit)) \(unit.rawValue)")
            }
            threadProfileFields(unit: unit, isInternal: stock?.isInternal == true)
        }
        .task(id: document.threadWallRequest) {
            if let request = document.threadWallRequest { await document.loadThreadRims(request) }
        }
    }

    private func threadProfileFields(unit: LengthUnit, isInternal: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Thread Size", selection: binding(command.threadSize, document.setThreadSize)) {
                Text("Custom Diameter & Pitch").tag(nil as HolePreset.Size?); hardwareSizeOptions
            }.pickerStyle(.menu)
            if let size = command.threadSize {
                LabeledContent("Nominal Diameter", value: size.unit.formatEditableLength(size.nominalDiameter))
                    .modelInput(.threadDiameter, issue: document.inputIssue, tint: style.invalid)
                LabeledContent("Pitch", value: size.unit.formatEditableLength(size.pitch))
                    .modelInput(.threadPitch, issue: document.inputIssue, tint: style.invalid)
                if isInternal {
                    LabeledContent("Catalog Pilot Diameter", value: size.unit.formatEditableLength(HolePreset(size: size, kind: .tapDrill).diameter)).font(.caption)
                }
            } else {
                unitDim("Nominal Diameter", label: "Nominal thread diameter", input: .threadDiameter, width: 112)
                unitDim("Pitch", label: "Thread pitch", input: .threadPitch, width: 112)
            }
            Picker("Hand", selection: binding(command.threadHand, document.setThreadHand)) {
                Text("Right Hand").tag(ThreadParameters.Hand.right); Text("Left Hand").tag(ThreadParameters.Hand.left)
            }
            Toggle("Entry Relief", isOn: binding(command.usesThreadEntryRelief, document.setThreadEntryRelief))
                .disabled(command.threadReliefRequired)
                .help(command.threadReliefRequired ? "Catalog sizes and left-hand threads use an entry relief"
                      : "Enable a relieved entry and start offset for this custom thread")
            unitDim("Threaded Length", label: "Threaded length", input: .threadLength, width: 112)
            if command.usesThreadEntryRelief {
                unitDim("Start Offset", label: "Thread start offset", input: .threadStartOffset, width: 112)
                    .help("Additional setback from the chosen rim along the cylindrical wall")
                note("Use 1–12 pitches of thread and leave room for entry and runout.")
            } else {
                note("The thread starts at the chosen rim. Use 1–32 pitches.")
            }
        }
    }

    private func threadPickButton(_ reference: ModelCommand.ThreadReference, title: String) -> some View {
        let active = document.threadReferencePick == reference
        return PickToggleButton(active: active, title: title, activeTitle: "Cancel Pick") {
            document.toggleThreadReferencePicking(reference)
        }.disabled(!active && !document.canPickThreadReference(reference))
    }

    @ViewBuilder private var sheetMetalFields: some View {
        labeledDimension("Thickness", label: "Sheet thickness", input: .amount, maxWidth: 130)
        SheetMetalEditor(draft: field(\.sheet), unit: document.unit,
                         resolution: Result { try command.resolvedSheet(unit: document.unit).sheet })
    }

    @ViewBuilder private var gearSizeFields: some View {
        let unit = document.unit, teeth = command.gearTeethRange
        let module = command.kind == .gearRack ? GearRackParameters.moduleRange : SpurGearParameters.moduleRange
        let pressure = command.gearPressureRange, worm = command.wormStarts != nil
        labeledDimension(worm ? "Diameter Factor" : "Teeth", label: worm ? "Pitch diameter in modules" : "Tooth count",
                         input: .gearTeeth, maxWidth: 130)
            .help(worm ? "Pitch diameter divided by module, 12–60." : "Choose \(teeth.lowerBound)–\(teeth.upperBound) teeth.")
        unitDim("Module", label: "Gear module", input: .gearModule)
            .help("Use \(unit.formatEditableLength(module.lowerBound)) to \(unit.formatEditableLength(module.upperBound)).")
        angleDim("Pressure Angle", label: "Pressure angle", input: .gearPressure)
            .help("Choose \(ModelCommand.angleText(pressure.lowerBound))° to \(ModelCommand.angleText(pressure.upperBound))°. Smaller angles require more gear teeth.")
        note(worm ? "The axial pitch is π times the module. Diameter factor sets the pitch diameter in modules."
             : "Match the transverse module and pressure angle of the mating gear. Both are measured in the XY plane.")
        let title = worm ? "Length" : command.bevelMateTeeth == nil ? "Face Width" : "Axial Width"
        unitDim(title, label: title, input: .amount).help("Width along +Z.")
    }

    private var toothThinningField: some View {
        unitDim("Tooth Thinning", label: "Tooth thinning", input: .gearThinning)
            .help("Remove up to 25% of the module from each tooth at the pitch line. Thinning on both parts adds to the pair’s backlash.")
    }

    @ViewBuilder private var coilDiameterFields: some View {
        let unit = document.unit
        if command.coilSection != .strip {
            Picker("Diameter Mode", selection: liveBinding(command.coilTapered) { $0.setCoilTapered($1, unit: unit) }) {
                Text("Cylindrical").tag(false); Text("Tapered").tag(true)
            }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("coil-diameter-mode")
        }
        if command.coilTapered {
            unitDim("Start Mean Diameter", label: "Start mean diameter", input: .coilDiameter).help("Centerline diameter at the first section, at Z = 0.")
            unitDim("End Mean Diameter", label: "End mean diameter", input: .coilEndDiameter).help("Centerline diameter at the final section. Use a larger value to expand as the coil rises.")
            note("The centerline diameter changes evenly from start to end. Keep the section diameter at or below half the smaller value.")
        } else {
            unitDim("Mean Diameter", label: "Coil mean diameter", input: .coilDiameter).help("Diameter measured through the center of the section.")
        }
    }

    @ViewBuilder private var coilPitchFields: some View {
        let unit = document.unit
        if command.coilSection != .strip {
            Picker("Pitch", selection: liveBinding(command.coilVariablePitch) { $0.setCoilVariablePitch($1, unit: unit) }) {
                Text("Constant").tag(false); Text("Variable").tag(true)
            }.pickerStyle(.segmented).accessibilityIdentifier("coil-pitch-mode")
        }
        if command.coilVariablePitch {
            unitDim("Start Pitch", label: "Start pitch", input: .coilPitch).help("Local rise per turn at the first section, at Z = 0.")
            unitDim("End Pitch", label: "End pitch", input: .coilEndPitch).help("Local rise per turn at the last section. Increase this to spread the turns apart near the top.")
            note("Pitch changes linearly with turn count. Rise equals the average pitch times the number of turns.")
        } else {
            unitDim("Pitch", label: "Coil pitch", input: .coilPitch).help("Rise per turn along +Z. Leave space between adjacent turns.")
        }
    }

    @ViewBuilder private var coilSectionFields: some View {
        let unit = document.unit
        Picker("Section", selection: liveBinding(command.coilSection) { $0.setCoilSection($1, unit: unit) }) {
            ForEach(ModelCommand.CoilSection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.menu).accessibilityIdentifier("coil-section")
        if command.coilSection == .strip {
            note("Rectangular strip winds at a constant diameter and pitch. Width runs radially across the coil.")
        }
        coilDiameterFields
        switch command.coilSection {
        case .strip:
            unitDim("Strip Width", label: "Strip width", input: .coilWire).help("Radial width from the inner edge to the outer edge. Use up to half the mean diameter.")
            unitDim("Strip Thickness", label: "Strip thickness", input: .coilStripThickness).help("Thickness perpendicular to the width and the coil centerline. Leave clearance between turns.")
        case .tube:
            unitDim("Tube Outer Diameter", label: "Tube outer diameter", input: .coilWire).help("The tube’s outer diameter stays fixed when you change wall thickness.")
            unitDim("Wall Thickness", label: "Wall thickness", input: .coilWall).help("Leave an opening of at least 0.02 mm inside the tube.")
        case .wire:
            unitDim("Wire Diameter", label: "Wire diameter", input: .coilWire)
                .help(command.coilTapered ? "Use round wire up to half the smaller mean diameter." : "Use round wire up to half the mean diameter.")
        }
    }

    private var helicalCoilFields: some View {
        let unit = document.unit, hollow = command.coilHollow
        let winding = command.coilHand == .right ? "counterclockwise" : "clockwise"
        let coil = Result { try command.resolvedHelicalCoil(unit: unit) }
        return VStack(alignment: .leading, spacing: 8) {
            coilSectionFields; coilPitchFields
            labeledDimension("Turns", label: "Coil turns", input: .coilTurns, maxWidth: 130).help("Use 0.25 to 40 turns. Fractional turns set the end position.")
            Picker("Hand", selection: field(\.coilHand)) { ForEach(LeadScrewHand.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
            angleDim("Phase", label: "Coil phase", input: .coilPhase).help("Start angle measured counterclockwise from +X, from −360° to 360°.")
            note("Viewed from +Z, the coil winds \(winding) as it rises. The first end is centered at Z = 0. Both cuts are perpendicular to the centerline.")
            Divider()
            switch coil {
            case .success(let p):
                Group {
                    if let bore = p.tubeInnerDiameter { LabeledContent("Tube Inner Diameter", value: unit.formatEditableLength(bore)) }
                    if p.endMeanDiameter != nil {
                        LabeledContent("Inner Diameter Limit", value: unit.formatEditableLength(p.innerDiameter)).help("Conservative lower bound on the opening through the coil.")
                        LabeledContent("Outer Diameter Limit", value: unit.formatEditableLength(p.outerDiameter)).help("Conservative upper bound on the outside diameter of the coil.")
                    } else {
                        lengthRows([(hollow ? "Coil Inner Diameter" : "Inner Diameter", p.innerDiameter),
                                    (hollow ? "Coil Outer Diameter" : "Outer Diameter", p.outerDiameter)])
                    }
                    if p.endPitch != nil { LabeledContent("Average Pitch", value: unit.formatEditableLength(p.averagePitch)) }
                    LabeledContent("Rise", value: unit.formatEditableLength(p.rise)).help("Axial distance between the centers of the end faces.")
                    LabeledContent("Overall Height", value: unit.formatEditableLength(p.overallHeight))
                    LabeledContent(command.coilSection.lengthLabel, value: unit.formatEditableLength(p.wireLength)).help("Length along the helical centerline.")
                }.font(.caption).monospacedDigit()
            case .failure(let error):
                if document.inputIssue == nil { ErrorBanner(message: error.localizedDescription, tint: style.invalid) }
            }
        }
    }

    private var gearRackFields: some View {
        let unit = document.unit, result = Result { try command.resolvedGearRack(unit: unit) }
        return VStack(alignment: .leading, spacing: 8) {
            gearSizeFields; gearHelixControls
            if case .success(let rack) = result, rack.herringbone || rack.helixAngle != 0 { GearToothPreview(rack: rack, unit: unit, style: style) }
            note("For a pinion above the rack (+Y) with its axis along +Z, use the same signed helix angle.")
            if command.herringbone { note("The teeth shift to the center of the face width, then return to their starting X positions.") }
            unitDim("Base Thickness", label: "Rack base thickness", input: .rackBase).help("Distance from the tooth roots to the bottom of the rack.")
            toothThinningField
            unitDim("Travel", label: "Rack travel", input: .rackTravel).help("Move the rack along X. One circular pitch moves the rack by one tooth.")
            note("Travel centers the tooth run at this X coordinate on the start face (Z = 0). The pitch line stays at Y = 0 and the teeth point along +Y.")
            Divider()
            Text("Mounting Extensions").font(.subheadline.weight(.medium))
            unitDim("Left Extension", label: "Left extension", input: .rackLeftExtension).help("Extend the base toward −X. Enter 0 for no extension.")
            unitDim("Right Extension", label: "Right extension", input: .rackRightExtension).help("Extend the base toward +X. Enter 0 for no extension.")
            note("The base grows automatically to support shifted teeth. Extensions add flat mounting surfaces beyond that length.")
            Divider()
            switch result {
            case .success(let rack):
                Group {
                    lengthRows([("Circular Pitch", rack.circularPitch), ("Base Pitch", rack.basePitch),
                                ("Pitch Tooth Thickness", rack.pitchToothThickness), ("Toothed Length", rack.toothedLength),
                                ("Overall Length", rack.length), ("Left End X", rack.leftEnd),
                                ("Right End X", rack.rightEnd), ("Overall Height", rack.overallHeight)])
                    LabeledContent("Tooth Run Center", value: rack.teeth.isMultiple(of: 2) ? "Tooth gap" : "Tooth")
                }.font(.caption).monospacedDigit()
            case .failure(let error):
                if document.inputIssue == nil { ErrorBanner(message: error.localizedDescription, tint: style.invalid) }
            }
        }
    }

    @ViewBuilder private var gearHelixControls: some View {
        let unit = document.unit, rack = command.kind == .gearRack
        angleDim("Helix Angle", label: "Helix angle", input: .gearHelix)
            .help(rack ? "Enter −45° to 45°. Positive angles lean from +Z toward +X. Use 0° for straight teeth."
                  : "Enter up to ±45° at the pitch cylinder. Seen from +Z, a positive helix starts counterclockwise.")
        Toggle("Herringbone", isOn: liveBinding(command.herringbone) { $0.setHerringbone($1, unit: unit) })
            .help("Reverse the helix at the center so the teeth line up at both ends of the face width.")
    }

    @ViewBuilder private func gearHelixField(_ gear: SpurGearParameters?) -> some View {
        let limit = command.gearHelixLimit(unit: document.unit)
        gearHelixControls
        if let gear, gear.herringbone || gear.helixAngle != 0 { GearToothPreview(gear: gear, style: style) }
        if command.internalGear {
            note(command.herringbone
                 ? "For a +Z pinion, match the first half’s signed helix angle and align the center planes where the teeth reverse."
                 : "With both axes along +Z, use the same signed helix angle for the ring and its pinion.")
        } else if command.herringbone {
            note("The angle sets the first half. The teeth reverse at the center and return to the starting phase.")
        }
        if limit < SpurGearParameters.helixAngleRange.upperBound {
            let degrees = (limit / .pi * 180 * 10_000).rounded(.down) / 10_000
            note("Keep the helix within ±\(degrees.formatted())° for a \(command.herringbone ? "center" : "face") twist of at most 90°.")
        } else if !command.herringbone {
            note("Use 0° for straight teeth, positive for right-hand or negative for left-hand.")
        }
    }

    @ViewBuilder private var gearSpokeFields: some View {
        let unit = document.unit
        Picker("Style", selection: liveBinding(command.gearSpokes) { $0.setGearSpokes($1, unit: unit) }) {
            Text("Solid").tag(false); Text("Spoked").tag(true)
        }.help("Cut rounded windows between straight radial spokes.")
        if command.gearSpokes {
            labeledDimension("Spokes", label: "Spoke count", input: .gearSpokeCount, maxWidth: 130)
            if let issue = document.inputIssue, issue.fields.contains(.gearSpokeCount) {
                Text(issue.message).font(.caption).foregroundStyle(style.invalid)
            } else if let input = document.numericInput(.gearSpokeCount, for: command),
                      let text = input.text(in: command), Int(text) == nil, let count = input.value(in: command, unit: unit) {
                Label("\(text) = \(count.formatted())", systemImage: "link").font(.caption)
                    .foregroundStyle(style.linear).help("Entering a number replaces this expression for this gear.")
            }
            unitDim("Spoke Width", label: "Spoke width", input: .gearSpokeWidth)
            unitDim("Inner Diameter", label: "Window inner diameter", input: .gearSpokeInner)
            unitDim("Outer Diameter", label: "Window outer diameter", input: .gearSpokeOuter)
            unitDim("Corner Radius", label: "Window corner radius", input: .gearSpokeRadius)
            angleDim("Spoke Angle", label: "Spoke angle", input: .gearSpokeAngle)
            note("The windows span the two diameters. Angle turns the first spoke from +X independently of the teeth.")
        }
    }

    @ViewBuilder private var gearHubFields: some View {
        Toggle("Integral Hub", isOn: liveBinding(command.gearHub) { $0.gearHub = $1 }).help("Extend a cylindrical hub beyond either tooth face.")
        if command.gearHub {
            unitDim("Hub Diameter", label: "Hub diameter", input: .gearHubDiameter)
            unitDim("Start Extension", label: "Start extension", input: .gearHubStart)
            unitDim("End Extension", label: "End extension", input: .gearHubEnd)
            note("Start extends toward −Z and end toward +Z. Use zero for a flush face.")
        }
    }

    @ViewBuilder private var gearKeywayFields: some View {
        Toggle("Bore Keyway", isOn: liveBinding(command.gearKeyway) { $0.gearKeyway = $1 }).help("Cut a straight slot through the bore for a parallel key.")
        if command.gearKeyway {
            unitDim("Keyway Width", label: "Keyway width", input: .gearKeyWidth)
            unitDim("Radial Depth", label: "Keyway depth", input: .gearKeyDepth)
            angleDim("Keyway Angle", label: "Keyway angle", input: .gearKeyAngle)
            note("Depth starts at the bore radius. Angle turns from +X toward +Y independently of the teeth.")
        }
    }

    @ViewBuilder private var crossAxisGearControls: some View {
        let unit = document.unit
        let style = command.wormStarts != nil ? "Worm" : command.bevelMateTeeth != nil ? "Bevel" : "Cylindrical"
        Picker("Form", selection: liveBinding(style) { cmd, form in
            cmd.bevelMateTeeth = form == "Bevel" ? 32 : nil; cmd.wormStarts = form == "Worm" ? 1 : nil
            if cmd.crossAxisGear {
                cmd.gearHub = false; cmd.setGearSpokes(false, unit: unit); cmd[.gearProfileShift] = "0"; cmd.setHerringbone(false, unit: unit)
            }
            if form == "Worm" { cmd[.gearHelix] = "0" }
        }) { ForEach(["Cylindrical", "Bevel", "Worm"], id: \.self) { Text($0) } }
        if let mate = command.bevelMateTeeth {
            Stepper("Mate · \(mate) teeth", value: liveBinding(mate) { $0.bevelMateTeeth = $1 }, in: SpurGearParameters.teethRange)
        }
        if let starts = command.wormStarts {
            Stepper("Starts · \(abs(starts))", value: liveBinding(abs(starts)) { $0.wormStarts = starts < 0 ? -$1 : $1 }, in: 1...4)
            Toggle("Left-hand worm", isOn: liveBinding(starts < 0) { $0.wormStarts = $1 ? -abs(starts) : abs(starts) })
        }
    }

    private var spurGearFields: some View {
        let unit = document.unit, gear = Result { try command.resolvedSpurGear(unit: unit, includeBore: false) }
        return VStack(alignment: .leading, spacing: 8) {
            gearSection(.teeth) {
                Picker("Gear Type", selection: binding(command.internalGear, document.setInternalGear)) {
                    Text("External").tag(false); Text("Internal").tag(true)
                }.pickerStyle(.segmented).labelsHidden().accessibilityIdentifier("spur-gear-type")
                if !command.internalGear { crossAxisGearControls }
                gearSizeFields
                if command.bevelMateTeeth != nil {
                    angleDim("Spiral Angle", label: "Spiral angle", input: .gearHelix)
                    note("Use 0° for straight teeth. Opposite spiral angles mesh on perpendicular shafts. The small end faces +Z.")
                } else if command.wormStarts == nil { gearHelixField(try? gear.get()) }
                if command.internalGear {
                    unitDim("Rim Thickness", label: "Rim thickness", input: .gearRim).help("Radial distance from the tooth roots to the outside of the ring.")
                    note("The teeth point inward. A thicker rim increases the outside diameter.")
                } else if !command.crossAxisGear {
                    labeledDimension("Profile Shift", label: "Profile shift coefficient", input: .gearProfileShift, maxWidth: 130)
                        .help("Enter a unitless coefficient from −0.5 to 0.5. Multiply by the module to get the radial shift.")
                    note("Positive shift helps small pinions avoid undercut. The pitch diameter stays fixed.")
                }
                toothThinningField
                angleDim("Phase", label: "Gear phase", input: .gearPhase)
                    .help("Rotate the first tooth by up to one turn in either direction. Positive angles turn from +X toward +Y.")
                note("Thinning removes arc length at the pitch circle. Phase sets the first tooth’s angle from +X on the start face.")
            }
            if !command.internalGear {
                gearSection(.hub) {
                    unitDim("Bore Diameter", label: "Bore diameter", input: .gearBore)
                        .help("Leave at least 0.1 mm of material between the bore and the tooth roots.")
                    note("Enter 0 for a solid center.", wraps: false)
                    if !command.crossAxisGear { gearHubFields }
                    gearKeywayFields
                }
                if !command.crossAxisGear { gearSection(.web) { gearSpokeFields } }
            }
            gearSection(.dimensions) {
                switch gear {
                case .success(let blank):
                    Group {
                        LabeledContent("Pitch Diameter", value: unit.formatEditableLength(blank.pitchDiameter))
                        if let starts = blank.wormStarts {
                            LabeledContent("Lead", value: unit.formatEditableLength(.pi * blank.module * Double(abs(starts))))
                        } else { LabeledContent("Base Pitch", value: unit.formatEditableLength(blank.basePitch)) }
                        if let apex = blank.apexDistance, let angle = blank.pitchConeAngle {
                            LabeledContent("Pitch Cone", value: ModelCommand.angleText(angle) + "°")
                            lengthRows([("Apex Distance", apex), ("Small Pitch Ø", blank.pitchDiameter * blank.endScale)])
                        }
                        lengthRows([("Pitch Tooth Thickness", blank.pitchToothThickness), ("Outside Diameter", blank.outsideDiameter), ("Root Diameter", blank.rootDiameter)])
                        if blank.isInternal {
                            LabeledContent("Tip Diameter", value: unit.formatEditableLength(blank.tipDiameter)).help("Diameter of the opening at the inward tooth tips.")
                        } else {
                            if !blank.crossAxis {
                                LabeledContent("Shift Distance", value: unit.formatEditableLength(blank.profileShiftDistance)).help("Radial shift at the tooth root and tip.")
                            }
                            LabeledContent("Maximum Bore", value: unit.formatEditableLength(blank.maximumBoreDiameter))
                            if blank.hub != nil { LabeledContent("Overall Width", value: unit.formatEditableLength(blank.overallWidth)) }
                        }
                    }.font(.caption).monospacedDigit()
                case .failure(let error):
                    if document.inputIssue == nil { ErrorBanner(message: error.localizedDescription, tint: style.invalid) }
                }
                note(command.wormStarts != nil ? "Axial trapezoidal thread. Match the wheel helix to the lead angle and check contact."
                     : command.bevelMateTeeth != nil ? "Tapered involute sections for layout. Width runs from the large end along +Z."
                     : "Fitted involute teeth with sharp roots. The tooth face width runs from the XY origin along +Z.")
            }
        }
    }

    private var leadScrewFields: some View {
        let unit = document.unit, pitch = try? command.dimensionValue(.threadPitch, unit: unit)
        let starts = try? command.leadScrewStarts(unit: unit), shaftLimit = (starts ?? 1) >= 3 ? 10 : 14
        let pitchRange = LeadScrewParameters.pitchRange
        let pitchLower = Dimensions.format(pitchRange.lowerBound, unit: unit), pitchUpper = Dimensions.format(pitchRange.upperBound, unit: unit)
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Thread Profile", selection: field(\.leadScrewFamily)) { ForEach(LeadScrewFamily.allCases, id: \.self) { Text($0.title).tag($0) } }
                .help("Trapezoidal uses a 30° profile. Acme uses a 29° profile.")
            Picker("Hand", selection: field(\.leadScrewHand)) { ForEach(LeadScrewHand.allCases, id: \.self) { Text($0.title).tag($0) } }
            labeledDimension("Starts", label: "Thread starts", input: .leadStarts).help("One to four independent helices around the shaft")
            unitDim("Nominal Diameter", label: "Screw diameter", input: .threadDiameter)
                .help("At least three pitches and at most \(unit.formatEditableLength(LeadScrewParameters.diameterRange.upperBound))")
            unitDim("Pitch", label: "Screw pitch", input: .threadPitch).help("Supported pitch \(pitchLower)–\(pitchUpper) \(unit.rawValue)")
            unitDim("Shaft Length", label: "Shaft length", input: .threadLength)
            if let pitch, pitchRange.contains(pitch), let starts, LeadScrewParameters.startsRange.contains(starts) {
                LabeledContent("Lead per Turn", value: unit.formatEditableLength(pitch * Double(starts))).font(.caption).monospacedDigit()
            }
            note("Use 1–4 starts, \(pitchLower)–\(pitchUpper) \(unit.rawValue) pitch, and a shaft 5–\(shaftLimit) pitches long.")
        }
    }

    private var fastenerBlankFields: some View {
        let size = command.fastenerSize, dims = size.socketHead, unit = size.unit
        return VStack(alignment: .leading, spacing: 8) {
            Picker("Fastener Size", selection: Binding(get: { Optional(command.fastenerSize) }, set: { if let s = $0 { document.changeCommand { $0.fastenerSize = s } } })) {
                hardwareSizeOptions
            }.pickerStyle(.menu)
            unitDim("Length Below Head", label: "Length below head", input: .amount)
            LabeledContent("Shaft Diameter", value: unit.formatEditableLength(size.nominalDiameter))
            LabeledContent("Head", value: "Ø\(unit.formatEditableLength(dims.diameter)) × \(unit.formatEditableLength(dims.height))")
            LabeledContent("Hex Across Flats", value: unit.formatEditableLength(dims.socketAcrossFlats))
            LabeledContent("Socket Depth", value: unit.formatEditableLength(dims.socketDepth))
            note("Smooth shaft with a blind hex socket.", wraps: false)
            Divider()
            alignmentReferenceField(.fixed)
            if command.alignmentFixedReference != nil {
                unitDim("Axial Offset", label: "Fastener axial offset", input: .alignmentGap)
                angleDim("Rotation", label: "Fastener rotation", input: .alignmentTwist)
                Toggle("Flip Fastener", isOn: Binding(get: { command.alignmentNormalRelation == .same }, set: { f in document.changeCommand { $0.alignmentNormalRelation = f ? .same : .opposed } }))
                note("The head follows the rim. Positive offset moves outward from the seat.")
                Button("Use Origin", action: document.placeFastenerAtOrigin).help("Detach the fastener from the rim and place it at the origin.")
            } else {
                note("Pick a full circular rim on a flat face. For a recessed head, choose a rim on the counterbore floor.")
            }
        }
    }

    private var matchingNutFields: some View {
        let unit = document.unit, screw = command.target.flatMap(document.leadScrewParameters(for:))
        return VStack(alignment: .leading, spacing: 8) {
            unitDim("Nut Length", label: "Nut length", input: .threadLength)
            unitDim("Radial Clearance", label: "Nut radial clearance", input: .nutClearance).help("Clearance per side. Enter 2.5–10% of the screw pitch.")
            if let screw {
                LabeledContent("Thread Profile", value: screw.family.title)
                LabeledContent("Hand", value: screw.hand.title)
                lengthRows([("Nominal Diameter", screw.nominalDiameter), ("Pitch", screw.pitch)])
                LabeledContent("Starts", value: screw.starts.formatted())
                LabeledContent("Lead per Turn", value: unit.formatEditableLength(screw.lead)).font(.caption).monospacedDigit()
                note("Use a nut 4.75–\(screw.starts >= 3 ? 6 : 8) pitches long. Leave at least one extra pitch of screw length.")
            }
        }
    }

    @ViewBuilder private func missingEdgeControls(in body: EvaluatedBody) -> some View {
        let missing = command.missingEdgeIndices(in: body)
        if let overlay = document.viewportReferenceRepairOverlay { ReferenceRepairLegend(overlay: overlay) }
        if !missing.isEmpty {
            Label("Missing edge references", systemImage: "exclamationmark.link").font(.subheadline.weight(.medium)).foregroundStyle(style.invalid)
            ForEach(missing, id: \.self) { index in
                let number = index + 1, active = command.replacingEdgeIndex == index
                HStack {
                    Button(active ? "Replacing edge \(number)" : "Replace edge \(number)") { document.replaceCommandEdge(at: index) }
                        .buttonStyle(.borderless).foregroundStyle(active ? style.linear : Color.primary).accessibilityAddTraits(active ? .isSelected : [])
                    Spacer()
                    Button("Remove") { document.removeMissingCommandEdge(at: index) }.accessibilityLabel("Remove missing edge \(number)")
                }
            }
        }
    }

    private func edgeList(body: EvaluatedBody) -> some View {
        let mesh = body.scene.mesh, selected = Set(command.resolvedEdgeKeys(in: body).map(mesh.preferredEdgeReference))
        let rejectedKey = document.inputIssue?.subshapeKey.map(mesh.preferredEdgeReference), suggested = Set(document.inputIssue?.missingTangentEdges ?? [])
        let edges = command.variableFillet ? mesh.edges.filter { $0.isStraight || $0.isCircular } : mesh.edges
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 4) {
                ForEach(edges, id: \.key) { edge in
                    if let key = mesh.edgeReferences[edge.key] {
                        let rejected = rejectedKey == key, tangent = suggested.contains(key)
                        let label = rejected ? "Edge \(edge.key) · Check selection" : tangent ? "Edge \(edge.key) · Tangent continuation" : "Edge \(edge.key)"
                        let icon = rejected ? "exclamationmark.circle" : tangent ? "link" : (selected.contains(key) ? "checkmark.square" : "square")
                        HStack {
                            Button { document.selectCommandEdge(key, toggling: true) } label: {
                                Label(label, systemImage: icon)
                                    .foregroundStyle(rejected ? style.invalid : tangent ? style.count : Color.primary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.accessibilityAddTraits(selected.contains(key) ? .isSelected : [])
                            Button { document.inspectCommandEdge(key, generation: document.viewportGeneration) } label: {
                                Image(systemName: "scope").foregroundStyle(document.edgeInspection?.pick.key == key ? style.count : style.secondary)
                            }
                            .help("Inspect edge \(edge.key)").accessibilityLabel("Inspect edge \(edge.key)")
                            .disabled(!document.canPickInViewport || document.bodyPickRole != nil)
                        }.buttonStyle(.borderless)
                    } else {
                        Label("Edge \(edge.key) · Ambiguous", systemImage: "exclamationmark.link")
                            .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }.frame(maxHeight: 160)
    }

    private func edgeInspectionDetails(_ inspection: SceneDocument.EdgeInspection, body: EvaluatedBody) -> some View {
        let key = inspection.pick.key, replacing = command.replacingEdgeIndex != nil
        let selected = command.resolvedEdgeKeys(in: body).contains { body.scene.mesh.preferredEdgeReference($0) == key }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Edge \(inspection.ordinal)", systemImage: "scope").foregroundStyle(style.count)
                Spacer()
                Button(action: document.clearEdgeInspection) { Image(systemName: "xmark") }
                    .help("Close edge inspection").accessibilityLabel("Close Edge Inspection")
            }.buttonStyle(.borderless)
            switch inspection.reading {
            case .working: ProgressView("Measuring edge…").controlSize(.small)
            case .measured(let length, let centroid):
                LabeledContent("Length", value: MeasurementReading(mode: .length, magnitude: length).formatted(in: document.unit))
                let coords = (0..<3).map { Dimensions.format(centroid[$0], unit: document.unit) }.joined(separator: ", ")
                LabeledContent("Centroid", value: "(\(coords)) \(document.unit.rawValue)")
            case .failed(let message): Text(message).foregroundStyle(style.invalid).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Fit Edge", systemImage: "viewfinder", action: document.fitInspectedEdge).disabled(!document.canFitInspectedEdge)
                Spacer()
                Button(replacing ? "Use as Replacement" : selected ? "Remove Edge" : "Add Edge") {
                    document.selectCommandEdge(key, toggling: true)
                }.disabled(replacing && selected)
            }
        }.font(.caption).monospacedDigit().padding(8).background(style.window, in: RoundedRectangle(cornerRadius: 6))
    }

    @ViewBuilder private var previewGeometry: some View {
        let bodies = document.previewViewportBodies, includesDownstream = bodies.contains { $0.version.featureId != command.id }
        let splitBodies = command.kind == .bodySplit ? document.previewBodies : []
        let manifestBodies = document.displayPart.package.manifest.bodies, names = BodyDisplayNames(manifestBodies)
        if let source = document.splitPreviewSourceID, !splitBodies.isEmpty {
            if includesDownstream { Text("Showing the result after downstream features.").font(.caption).foregroundStyle(style.secondary) }
            GeometrySummaryView(bodies: splitBodies, title: "Split Result", displayManifestBodies: manifestBodies, unit: document.unit)
            ForEach(splitBodies) { body in
                let side = body.id == source ? "Negative side" : "Positive side"
                LabeledContent("\(side) · \(names.label(for: body.id))", value: document.unit.formatVolume(body.scene.properties.volume))
            }
        } else if bodies.isEmpty {
            Text("No affected bodies are visible.").font(.caption).foregroundStyle(style.secondary)
        } else {
            if includesDownstream { Text("Showing the result after downstream features.").font(.caption).foregroundStyle(style.secondary) }
            let title = command.kind.patternsBodies && !includesDownstream ? (document.previewJoinsCopySource ? "Joined Pattern" : "Pattern Copies")
                : command.kind == .bodyMirror && !includesDownstream ? (document.previewJoinsCopySource ? "Joined Body" : "Mirrored Body")
                : includesDownstream && bodies.count == 1 ? "Preview · \(names.label(for: bodies[0].id))" : "Preview Geometry"
            GeometrySummaryView(bodies: bodies, title: title, showBreakdown: true, displayManifestBodies: manifestBodies, unit: document.unit)
        }
        if document.removedBodyCount > 0 {
            LabeledContent("Bodies removed", value: document.removedBodyCount.formatted()).font(.caption).foregroundStyle(style.secondary)
        }
    }
}

extension SceneDocument {
    func sweepWallSection(for id: CADID?) -> SweepWallSection? {
        guard let id, let sketch = authoringPart.sketches[id]?.solution.sketch else { return nil }
        return SweepWallSection(sketch: sketch)
    }

    func numericInput(_ field: ModelInputError.Field, for command: ModelCommand) -> ModelNumericInput? {
        let sketchSpace = command.kind.usesProfile
            ? (command.profile.flatMap { authoringPart.sketches[$0]?.solution.sketch.coordinateSpace } ?? .datum) : .datum
        let section = command.kind == .sweep && command.sweep.hollow && field == .amount ? sweepWallSection(for: command.profile) : nil
        let pitchLimit = (field == .pathDistance || field == .pathEndPitch) && command.fixedPathPitch
            ? fittedPathMetrics(for: command)?.maximumPitch : nil
        return ModelNumericInput(field, for: command, sketchSpace: sketchSpace, unit: unit,
                                 sweepSection: section, pathPitchLimit: pitchLimit)
    }
}

private extension View {
    func modelInput(_ field: ModelInputError.Field, issue: ModelInputError?, tint: Color) -> some View {
        inputFeedback(issue.flatMap { $0.fields.contains(field) ? $0.message : nil }, tint: tint).id(field)
    }
}

private struct RecognitionPanel: View {
    @ObservedObject var document: SceneDocument
    let solid: EvaluatedBody
    @State private var open = false
    @State private var matches: [GeometryService.RecognizedFace] = []
    @State private var message: String?
    @State private var filter = "All"

    var body: some View {
        Button("Recognize Features…", systemImage: "viewfinder") { open = true }
            .sheet(isPresented: $open) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Recognize Features").font(.title2.bold())
                    Text("Select a candidate face to inspect it or use Edit Face. Equal dimensions and axis directions share a family.").foregroundStyle(.secondary)
                    if let message { Text(message) }
                    else if matches.isEmpty { ProgressView() }
                    else {
                        Picker("Type", selection: $filter) {
                            Text("All").tag("All")
                            ForEach(GeometryService.RecognizedFace.Kind.allCases, id: \.rawValue) { item in
                                Text(item.rawValue.capitalized).tag(item.rawValue)
                            }
                        }.pickerStyle(.segmented)
                        List(matches.filter { filter == "All" || filter == $0.kind.rawValue }) { row in
                            Button {
                                guard let displayed = document.part.assembledBody(solid.version),
                                      let pick = document.namedSubshapePicks(on: displayed, kind: .face)
                                    .first(where: { $0.meshOrdinal == row.id }) else {
                                    message = "Cannot locate this face. Reopen the current solid."
                                    return
                                }
                                open = false
                                document.selectNamedSubshape(pick, additive: false, generation: document.viewportGeneration)
                            } label: {
                                HStack {
                                    Text("\(row.kind.rawValue.capitalized) · \(row.id)").bold()
                                    Spacer()
                                    if row.radius > 0 { Text(String(format: "R %.3g mm", row.radius)) }
                                    if row.angle > 0 { Text(String(format: "%.3g°", row.angle)) }
                                    if row.depth > 0 { Text(String(format: "↕ %.3g mm", row.depth)) }
                                    Text("Family \(row.family)").foregroundStyle(.secondary)
                                }.monospacedDigit().contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(row.reference == nil)
                        }
                    }
                    HStack { Spacer(); Button("Close") { open = false }.keyboardShortcut(.cancelAction) }
                }.padding(20).frame(width: 530, height: 420).task(id: solid.scene.mesh.id) {
                    message = nil
                    matches = []
                    filter = "All"
                    do {
                        let found = try await document.geometry.recognizeFeatures(in: solid.scene)
                        guard !Task.isCancelled else { return }
                        matches = found
                        if found.isEmpty { message = "No analytic features found on this body." }
                    } catch { if !Task.isCancelled { message = error.localizedDescription } }
                }
            }
    }
}

extension SceneDocument {
    // This page can load an example in place. Never cover a file, an undo history or a pending edit.
    var canOfferDesignStart: Bool {
        url == nil && !dirty && canStartFeature && canManageComponents && !canRedo && !canUndo && !hasNavigatorEntries &&
            legacyViewportScene == nil && !showsStudio && measurementMode == nil && error == nil &&
            recoveryStatus == nil && workflowRecording == nil && workflowDraft.isEmpty
    }
}

/// Overlay the live viewport so the same document and camera carry through to modeling.
private struct NewDesignView: View {
    @ObservedObject var document: SceneDocument
    let openDesign: () -> Void
    let showGallery: () -> Void
    let startNamedPart: () -> Void
    let dismiss: () -> Void
    @CurrentWorkspaceStyle private var style
    @State private var selected = 213

    private static let projects = [
        (id: 213, name: "Denebola", file: "213-denebola-spoked-drive.webp", tip: "Select the center wheel and choose Edit Gear to change the spokes."),
        (id: 278, name: "Portofino", file: "278-portofino.png", tip: "Run Compound Motion to turn the wheel and watch the rudder follow."),
        (id: 294, name: "Galvani", file: "294-galvani.webp", tip: "Choose Jog Axes to move the spindle and tilt the table.")
    ]

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 580 || proxy.size.width < 940
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button("Open…", systemImage: "folder", action: openDesign).help("Open MacCad, STEP or IGES (⌘O)")
                    Button("Find Command", systemImage: "magnifyingglass", action: document.showCommandSearch)
                        .disabled(!document.canFindCommand).help("Find Command (⌘K)")
                    Spacer()
                    Text("Units · " + document.unit.rawValue).foregroundStyle(style.secondary)
                        .help("Choose Blank Workspace to change document units.")
                    Divider().frame(height: 16)
                    Button("Blank Workspace", systemImage: "rectangle.expand.vertical", action: dismiss)
                        .help("Show the modeling tools, navigator and document units")
                }.buttonStyle(.borderless).padding(.horizontal, 20).frame(height: 44)
                Divider()
                ScrollView {
                    HStack(alignment: .center, spacing: compact ? 30 : 62) {
                        creation(compact).frame(width: compact ? 268 : 330, alignment: .leading)
                        examples(compact)
                    }
                    .frame(maxWidth: 1070)
                    .padding(.horizontal, compact ? 28 : 50)
                    .padding(.vertical, compact ? 16 : 40)
                    .frame(maxWidth: .infinity, minHeight: max(0, proxy.size.height - 46))
                }
            }
        }
        .foregroundStyle(style.ink)
        .background(RadialGradient(colors: [style.linear.opacity(style.light ? 0.09 : 0.12), .clear],
                                   center: UnitPoint(x: 0.77, y: 0.43), startRadius: 10, endRadius: 650))
        .background(style.paper)
    }

    private func creation(_ compact: Bool) -> some View {
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            Label("NEW DESIGN", systemImage: "square.and.pencil")
                .font(.caption.bold()).tracking(1.6).foregroundStyle(style.linear)
            Text("Start a sketch").font(.system(size: compact ? 28 : 36, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)
            Text("Choose a plane to draw on.").foregroundStyle(style.secondary)
            HStack(spacing: 9) {
                plane(.xy, "Top", style.linear)
                plane(.xz, "Front", style.valid)
                plane(.yz, "Side", style.count)
            }
            Divider()
            Button("Start Named Part…", systemImage: "cube", action: startNamedPart)
                .disabled(!document.canStartNamedPart).accessibilityIdentifier("start-named-part")
            Button("Add Component…", systemImage: "plus.square.on.square", action: document.requestComponentCreation)
                .disabled(!document.canManageComponents)
            Button("Create Your First Part", systemImage: "play.circle") {
                LearningTours.shared.start(.firstPart, in: document)
            }.help("Follow the guided tour in this document")
        }
        .font(.body.weight(.medium)).buttonStyle(.plain)
    }

    private func plane(_ plane: DatumPlane, _ name: String, _ tint: Color) -> some View {
        Button { document.beginSketch(plane: plane) } label: {
            VStack(spacing: 5) {
                PlaneDiagram(plane: plane, tint: tint).frame(width: 38, height: 38)
                Text(name).font(.headline)
                Text(plane.rawValue).font(.caption.monospaced()).foregroundStyle(style.secondary)
            }.frame(maxWidth: .infinity).padding(.vertical, 12).contentShape(Rectangle())
        }
        .buttonStyle(StartTileStyle(tint: tint, style: style))
        .accessibilityLabel("Start sketch on \(name) (\(plane.rawValue))")
        .accessibilityIdentifier("start-sketch-" + plane.rawValue)
    }

    private func openCopy(_ item: LearningExample) {
        guard document.canOfferDesignStart else { return }
        _ = document.openLearningExample(item)
    }

    @ViewBuilder private func examples(_ compact: Bool) -> some View {
        if let project = Self.projects.first(where: { $0.id == selected }),
           let item = LearningGallery.shared.example(project.id) {
            VStack(alignment: .leading, spacing: compact ? 10 : 15) {
                HStack {
                    Text("EXAMPLE MODELS").font(.caption.bold()).tracking(1.3).foregroundStyle(style.secondary)
                    Spacer()
                    Button("Browse All", systemImage: "square.grid.2x2", action: showGallery)
                        .buttonStyle(.link).help("Open the Example Gallery")
                }
                VStack(alignment: .leading, spacing: 0) {
                    Button { openCopy(item) } label: {
                        LearningMedia(file: project.file, animates: false).id(project.id)
                            .aspectRatio(16/9, contentMode: .fit).frame(maxWidth: .infinity)
                            .background(Color(red: 0.055, green: 0.071, blue: 0.093)).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityLabel("Open a copy of " + item.title)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 5) {
                            Text(item.title).font(.headline)
                            Text(project.tip).font(.callout).foregroundStyle(style.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 0)
                        Button("Open Copy") { openCopy(item) }
                            .buttonStyle(WorkspaceActionStyle(style: style))
                            .help("Open an editable copy of " + item.title)
                    }.padding(compact ? 12 : 18)
                }
                .background(style.ledger)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(style.ink.opacity(0.12)))
                Picker("Featured model", selection: $selected) {
                    ForEach(Self.projects, id: \.id) { project in Text(project.name).tag(project.id) }
                }.pickerStyle(.segmented).labelsHidden()
            }.frame(maxWidth: .infinity)
        }
    }
}

private struct PlaneDiagram: View {
    let plane: DatumPlane
    let tint: Color

    var body: some View {
        Canvas { context, _ in
            let top = CGPoint(x: 19, y: 1), left = CGPoint(x: 3, y: 10), right = CGPoint(x: 35, y: 10)
            let center = CGPoint(x: 19, y: 19), bottom = CGPoint(x: 19, y: 37)
            func face(_ datum: DatumPlane, _ points: [CGPoint]) {
                var outline = Path()
                outline.addLines(points)
                outline.closeSubpath()
                context.fill(outline, with: .color(plane == datum ? tint.opacity(0.65) : .secondary.opacity(0.08)))
                context.stroke(outline, with: .color(plane == datum ? tint : .secondary), lineWidth: 1.2)
            }
            face(.xy, [left, top, right, center])
            face(.xz, [left, center, bottom, CGPoint(x: 3, y: 28)])
            face(.yz, [right, center, bottom, CGPoint(x: 35, y: 28)])
        }.accessibilityHidden(true)
    }
}

private struct WorkspaceActionStyle: ButtonStyle {
    let style: WorkspaceStyle
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.body.weight(.semibold)).lineLimit(1)
            .padding(.horizontal, 12).frame(height: 30)
            .foregroundStyle(style.linear)
            .background(style.linear.opacity(configuration.isPressed ? 0.26 : 0.14), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(style.linear.opacity(0.38)))
            .opacity(enabled ? 1 : 0.5)
    }
}

private struct StartTileStyle: ButtonStyle {
    let tint: Color
    let style: WorkspaceStyle
    @State private var hovering = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background(style.ledger)
            .overlay(tint.opacity(configuration.isPressed ? 0.22 : hovering ? 0.09 : 0).allowsHitTesting(false))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hovering ? tint : style.ink.opacity(0.16)))
            .onHover { hovering = $0 }
    }
}

/// Edit through the normal numeric scrub path so named parameter expressions,
/// the unit system and deferred model previews work just as they do for fields.
private struct FilletRadiusGraph: View {
    @ObservedObject var document: SceneDocument
    let command: ModelCommand
    struct Handle {
        let x, r: Double
        let radius: ModelNumericInput
        let position: ModelNumericInput?
    }
    struct Drag {
        let id = UUID()
        let index: Int
        let horizontal: Bool
        let ceiling: Double
        let start: Handle
    }
    @State private var drag: Drag?

    private var handles: [Handle] {
        let count = command.filletStationCount
        var result: [Handle] = []
        for i in 0...(count+1) {
            let field: ModelInputError.Field = i == 0 ? .amount : i > count ? .filletEndRadius : .filletRadius(at:i-1)
            guard let radius = document.numericInput(field,for:command),
                  let r = radius.value(in:command,unit:document.unit), VariableFilletParameters.radiusRange.contains(r) else { return [] }
            let position = (i > 0 && i <= count) ? document.numericInput(.filletPercent(at:i-1),for:command) : nil
            let x: Double
            if i == 0 { x = 0 }
            else if i > count { x = 100 }
            else if let p = position?.value(in:command,unit:document.unit), (1...99).contains(p), p > result[i-1].x { x = p }
            else { return [] }
            result.append(Handle(x:x,r:r,radius:radius,position:position))
        }
        return result
    }

    private func draw(_ context: inout GraphicsContext, points: [CGPoint]) {
        var line = Path()
        for (i,p) in points.enumerated() {
            if i == 0 { line.move(to:p) } else { line.addLine(to:p) }
        }
        context.stroke(line,with:.color(.accentColor),lineWidth:2)
        for (i,p) in points.enumerated() {
            var guide = Path()
            guide.move(to:p); guide.addLine(to:CGPoint(x:p.x,y:90))
            context.stroke(guide,with:.color(.secondary.opacity(0.45)),style:.init(lineWidth:1,dash:[3,2]))
            let dot = Path(ellipseIn:CGRect(x:p.x-5,y:p.y-5,width:10,height:10))
            context.fill(dot,with:.color(i == drag?.index ? .orange : .accentColor))
            context.stroke(dot,with:.color(.white),lineWidth:1)
        }
    }

    private func move(_ value: DragGesture.Value, nodes: [Handle], points: [CGPoint], width: Double, ceiling: Double) {
        if drag == nil {
            let distances = points.map { hypot($0.x-value.startLocation.x,$0.y-value.startLocation.y) }
            guard let i = distances.indices.min(by:{ distances[$0] < distances[$1] }), distances[i] < 14 else { return }
            let sideways = nodes[i].position != nil && abs(value.translation.width) > abs(value.translation.height)
            drag = Drag(index:i,horizontal:sideways,ceiling:ceiling,start:nodes[i])
        }
        guard let drag, nodes.indices.contains(drag.index), document.command?.id == command.id else { return }
        if drag.horizontal, let pos = drag.start.position, drag.index > 0, drag.index+1 < nodes.count {
            let x = (drag.start.x + 100.0*Double(value.translation.width)/width).rounded()
            let lo = floor(nodes[drag.index-1].x)+1, hi = ceil(nodes[drag.index+1].x)-1
            if lo <= hi { document.scrubCommand(pos,to:max(lo,min(hi,x)),gesture:drag.id) }
        } else {
            let r = drag.start.r - Double(value.translation.height)*drag.ceiling/76
            document.scrubCommand(drag.start.radius,to:max(0.001,min(100_000,min(drag.ceiling,(r*1000).rounded()/1000))),gesture:drag.id)
        }
    }

    var body: some View {
        let nodes = handles
        if let high = nodes.map(\.r).max() {
            let ceiling = drag?.ceiling ?? high * 1.3
            GeometryReader { proxy in
                let width = max(Double(proxy.size.width) - 24, 1)
                let points: [CGPoint] = nodes.map { node in
                    let x = 12.0 + width * node.x / 100.0
                    let y = 90.0 - 76.0 * node.r / ceiling
                    return CGPoint(x:x,y:y)
                }
                Canvas { context, _ in draw(&context,points:points) }
                    .background(.quaternary,in:RoundedRectangle(cornerRadius:8))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance:2).onChanged { value in
                        move(value,nodes:nodes,points:points,width:width,ceiling:ceiling)
                    }.onEnded { _ in drag = nil })
            }.frame(height:96).accessibilityHidden(true)
            Text("Drag up for radius or sideways for station position.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct ModelingSheets: ViewModifier {
    @ObservedObject var document: SceneDocument
    func body(content: Content) -> some View {
        content
            .sheet(item: $document.meshInspection) { MeshReferencePanel(request: $0, document: document) }
            .sheet(item: $document.localFaceEditor) { LocalFaceEditor(document: document, item: $0) }
            .sheet(isPresented: $document.printStudioOpen) { PrintStudioSheet(document: document) }
            .sheet(isPresented: $document.shapeStudyOpen) { ShapeStudyPanel(document: document) }
            .sheet(item: $document.sculptEditor) { SculptEditor(document: document, item: $0) }
            .sheet(item: $document.surfaceEditor) { SurfaceEditor(document: document, item: $0) }
            .sheet(isPresented: $document.factoryEditorOpen) { FactoryEditor(document: document) }
            .sheet(isPresented: $document.robotSetupOpen) { RobotSetupEditor(document: document) }
            .sheet(isPresented: $document.flexibleOpen) { FlexibleEditor(document: document) }
            .sheet(isPresented: $document.linkageOpen) { LinkageEditor(document: document) }
            .sheet(isPresented: $document.motionDesignerOpen) { MotionDesigner(document: document) }
            .sheet(isPresented: $document.camDesignerOpen) { CamDesignerEditor(document: document) }
            .sheet(isPresented: $document.constructionPlannerOpen) { ConstructionPlannerEditor(document: document) }
        .sheet(isPresented: $document.writingMachineOpen) { WritingMachineEditor(document: document) }
        .sheet(isPresented: $document.acousticEditorOpen) { AcousticEditor(document: document) }
        .sheet(isPresented: $document.flexibleMotionOpen) { FlexibleMotionEditor(document: document) }
        .sheet(isPresented: $document.mechanicalScoreOpen) { InstrumentEditor(document: document) }
        .sheet(isPresented: $document.roseEngineOpen) { RoseEngineEditor(document: document) }
        .sheet(isPresented: $document.ornamentalGeometryOpen) { OrnamentalGeometryEditor(document: document) }
        .sheet(isPresented: $document.synthesisOpen) { SynthesisEditor(document: document) }
            .sheet(isPresented: $document.mechanismOpen) { AssemblyMechanismEditor(document: document) }
    }
}
