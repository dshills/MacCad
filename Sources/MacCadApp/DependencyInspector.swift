import MacCadCore
import MacCadSketch
import SwiftUI

@MainActor
final class DependencyInspectorBrowser: ObservableObject {
    @Published private(set) var root: DependencyNode.ID
    @Published private(set) var direction: DependencyTrace.Direction = .inputs
    @Published private(set) var trace: DependencyTrace?
    @Published private(set) var page = 0

    private var documentID: CADID
    private var revision: UInt64
    private var graph: DependencyGraph
    private var previous: [DependencyNode.ID] = []
    private var next: [DependencyNode.ID] = []
    private var predecessor: [DependencyNode.ID: DependencyNode] = [:]

    init(root: DependencyNode.ID, part: PartEvaluation) {
        let manifest = part.package.manifest
        self.root = root
        documentID = manifest.documentId
        revision = manifest.revision
        graph = DependencyGraph(part)
        refreshTrace()
    }

    var node: DependencyNode? { graph.node(root) }
    var canGoBack: Bool { !previous.isEmpty }
    var canGoForward: Bool { !next.isEmpty }
    var entries: [DependencyTrace.Entry] { trace?.page(page) ?? [] }

    func update(from part: PartEvaluation) {
        let manifest = part.package.manifest
        guard manifest.documentId != documentID || manifest.revision != revision else { return }
        if manifest.documentId != documentID {
            previous.removeAll()
            next.removeAll()
        }
        documentID = manifest.documentId
        revision = manifest.revision
        graph = DependencyGraph(part)
        refreshTrace()
    }

    func select(_ id: DependencyNode.ID, allowingMissing: Bool = false) {
        guard id != root, let node = graph.node(id), allowingMissing || node.status != .missing else { return }
        previous.append(root)
        next.removeAll()
        changeRoot(to: id)
    }

    func goBack() {
        guard let id = previous.popLast() else { return }
        next.append(root)
        changeRoot(to: id)
    }

    func goForward() {
        guard let id = next.popLast() else { return }
        previous.append(root)
        changeRoot(to: id)
    }

    func setDirection(_ direction: DependencyTrace.Direction) {
        guard self.direction != direction else { return }
        self.direction = direction
        page = 0
        refreshTrace()
    }

    func setPage(_ index: Int) {
        guard let trace, (0..<trace.pageCount).contains(index) else { return }
        page = index
    }

    func path(to entry: DependencyTrace.Entry) -> String? {
        guard entry.distance > 1 else { return nil }
        var labels = [entry.node.title], current = entry.via
        var remaining = entry.distance
        while current.id != root, remaining > 0, labels.count < 6 {
            labels.append(current.title)
            guard let via = predecessor[current.id] else { break }
            current = via
            remaining -= 1
        }
        if current.id != root { labels.append("…") }
        labels.append(node?.title ?? "Selection")
        let ordered = direction == .outputs ? Array(labels.reversed()) : labels
        return ordered.joined(separator: " → ")
    }

    private func changeRoot(to id: DependencyNode.ID) {
        root = id
        page = 0
        refreshTrace()
    }

    private func refreshTrace() {
        guard graph.node(root) != nil else {
            trace = nil; predecessor = [:]; page = 0
            return
        }
        let updated = graph.trace(from: root, in: direction)
        predecessor = Dictionary(uniqueKeysWithValues: updated.entries.map { ($0.node.id, $0.via) })
        trace = updated
        page = min(page, max(0, updated.pageCount - 1))
    }
}

struct DependencyInspector: View {
    @ObservedObject var browser: DependencyInspectorBrowser
    @ObservedObject var document: SceneDocument
    let reveal: (DependencyNode.ID) -> Void
    @Environment(\.colorScheme) private var colorScheme
    private var style: WorkspaceStyle { WorkspaceStyle(light: colorScheme == .light) }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            header
            directionPicker
            if browser.trace?.returnsToRoot == true {
                Label("This path leads back to the selected item.", systemImage: "arrow.trianglehead.clockwise")
                    .font(.caption).foregroundStyle(style.count)
            }
            Divider()
            if !browser.entries.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(browser.entries, id: \.node.id) { entry in
                            row(entry)
                            Divider()
                        }
                    }
                }.id(ScrollPosition(root: browser.root, direction: browser.direction, page: browser.page))
                footer
            } else {
                Text(emptyMessage).font(.callout).foregroundStyle(style.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(17)
        .background(style.window)
    }

    private struct ScrollPosition: Hashable {
        let root: DependencyNode.ID
        let direction: DependencyTrace.Direction
        let page: Int
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 11) {
            HStack(spacing: 2) {
                Button(action: browser.goBack) { Image(systemName: "chevron.left") }
                    .disabled(!browser.canGoBack).help("Previous selection")
                Button(action: browser.goForward) { Image(systemName: "chevron.right") }
                    .disabled(!browser.canGoForward).help("Next selection")
            }
            let current = browser.node
            VStack(alignment: .leading, spacing: 4) {
                Text(current?.title ?? "Unavailable selection").font(.title2.weight(.semibold)).textSelection(.enabled)
                if let current {
                    HStack(spacing: 8) {
                        Text(current.kind.title).foregroundStyle(style.secondary)
                        if let name = status(current.status) { statusLabel(name, for: current.status) }
                        else if let state = evaluationStatus(current) { Label(state, systemImage: "exclamationmark.circle").foregroundStyle(style.invalid) }
                        if let detail = current.detail, detail != current.kind.title {
                            Text(detail).foregroundStyle(style.secondary).lineLimit(2)
                        }
                    }.font(.caption)
                }
            }
            Spacer(minLength: 0)
            if let current, document.canRevealDependency(current.id) {
                Button("Show in Workspace") { reveal(current.id) }.controlSize(.small)
            }
        }
    }

    private var directionPicker: some View {
        Picker("Direction", selection: Binding(get: { browser.direction }, set: browser.setDirection)) {
            Text("Inputs").tag(DependencyTrace.Direction.inputs)
            Text("Affected Outputs").tag(DependencyTrace.Direction.outputs)
        }.pickerStyle(.segmented).labelsHidden()
    }

    private func row(_ entry: DependencyTrace.Entry) -> some View {
        let node = entry.node
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: icon(for: node.kind)).foregroundStyle(style.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    if node.status == .missing {
                        Text(node.title).fontWeight(.medium)
                    } else {
                        Button(node.title) { browser.select(node.id) }
                            .buttonStyle(.plain).fontWeight(.medium).foregroundStyle(style.linear)
                            .help("Trace dependencies for \(node.title)")
                    }
                    Text(node.kind.title).font(.caption).foregroundStyle(style.secondary)
                    if let name = status(node.status) { statusLabel(name, for: node.status) }
                    else if let state = evaluationStatus(node) {
                        Label(state, systemImage: "exclamationmark.circle").font(.caption2).foregroundStyle(style.invalid)
                    }
                }
                Text(entry.relationships.joined(separator: " · "))
                    .font(.caption).foregroundStyle(style.ink)
                if let path = browser.path(to: entry) {
                    Text(path).font(.caption2).foregroundStyle(style.secondary).lineLimit(2)
                }
                if let detail = node.detail, node.status != .available {
                    Text(detail).font(.caption2).foregroundStyle(style.secondary).lineLimit(2)
                }
            }
            Spacer(minLength: 12)
            Text(entry.distance == 1 ? "Direct" : "\(entry.distance.formatted()) steps")
                .font(.caption2.monospacedDigit()).foregroundStyle(style.secondary)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var footer: some View {
        HStack {
            let count = browser.trace?.entries.count ?? 0
            Text("\(count.formatted()) \(count == 1 ? "item" : "items")")
                .font(.caption).foregroundStyle(style.secondary)
            Spacer()
            if let trace = browser.trace, trace.pageCount > 1 {
                Button { browser.setPage(browser.page - 1) } label: { Image(systemName: "chevron.left") }
                    .disabled(browser.page == 0).accessibilityLabel("Previous page")
                Text("\(browser.page + 1) of \(trace.pageCount)").monospacedDigit().font(.caption)
                Button { browser.setPage(browser.page + 1) } label: { Image(systemName: "chevron.right") }
                    .disabled(browser.page + 1 >= trace.pageCount).accessibilityLabel("Next page")
            }
        }
    }

    private var emptyMessage: String {
        if browser.node == nil { return "Choose a feature, sketch, body, or parameter in the workspace to trace its dependencies." }
        return browser.direction == .inputs ? "No authored inputs" : "No affected outputs"
    }

    private func status(_ value: DependencyNode.Status) -> String? {
        switch value {
        case .available: nil
        case .suppressed: "Suppressed"
        case .missing: "Missing"
        case .malformedExpression: "Invalid expression"
        case .consumed: "Consumed"
        }
    }

    private func evaluationStatus(_ node: DependencyNode) -> String? {
        guard case .feature(let id) = node.id,
              let state = document.part.states[id], state != .valid, state != .suppressed else { return nil }
        return state.title
    }

    private func statusLabel(_ name: String, for value: DependencyNode.Status) -> some View {
        let color = value == .missing || value == .malformedExpression ? style.invalid : style.count
        return Text(name).font(.caption2.weight(.medium)).foregroundStyle(color)
            .padding(.horizontal, 5).padding(.vertical, 2)
            .background(color.opacity(0.1), in: RoundedRectangle(cornerRadius: 4))
    }

    private func icon(for kind: DependencyNode.Kind) -> String {
        switch kind {
        case .parameter: "function"
        case .sketch, .sketchEntity: "pencil.and.outline"
        case .feature: "square.stack.3d.up"
        case .body: "cube"
        case .drawing: "doc.richtext"
        case .joint, .screwDrive: "link"
        case .configuration: "slider.horizontal.3"
        }
    }
}
