import MacCadCore
import MacCadSketch
import SwiftUI

struct ExportBodyChecklist {
    let scope: SceneDocument.ExportScope
    var query = ""
    var selectedOnly = false
    private(set) var selected: Set<CADID>

    init(scope: SceneDocument.ExportScope) {
        self.scope = scope
        selected = scope.initialSelection
    }

    var matching: [SceneDocument.ExportScope.Body] {
        let filter = NavigatorFilter(query)
        return scope.bodies.filter { body in
            guard !selectedOnly || selected.contains(body.id) else { return false }
            let visibility = body.visible ? "Visible" : "Hidden"
            return body.assemblyPath.isEmpty
                ? filter.matches(body.label, visibility)
                : filter.matchesAssembly(body.assemblyPath + [body.label], visibility: visibility)
        }
    }

    var chosen: [SceneDocument.ExportScope.Body] { scope.selectedBodies(selected) }

    func selectedCountOutside(_ shown: Set<CADID>) -> Int { selected.subtracting(shown).count }

    mutating func reviewSelection() {
        query = ""
        selectedOnly = true
    }

    mutating func setSelection(_ ids: Set<CADID>, included: Bool) {
        if included { selected.formUnion(ids) } else { selected.subtract(ids) }
    }
}

struct ExportOptionsView: View {
    private enum Mode: Hashable { case visible, isolated, chosen }

    let request: SceneDocument.ExportRequest
    let chooseFile: ([GeometryService.ExchangeBody]) -> Void
    let cancel: () -> Void
    @State private var mode: Mode
    @State private var checklist: ExportBodyChecklist
    @FocusState private var filtering: Bool

    init(request: SceneDocument.ExportRequest, chooseFile: @escaping ([GeometryService.ExchangeBody]) -> Void,
         cancel: @escaping () -> Void) {
        self.request = request; self.chooseFile = chooseFile; self.cancel = cancel
        _mode = State(initialValue: request.scope.visible.isEmpty ? .chosen : .visible)
        _checklist = State(initialValue: ExportBodyChecklist(scope: request.scope))
    }

    var body: some View {
        let scope = request.scope, visible = scope.visibleBodies, isolated = scope.isolatedBodies
        let items = switch mode {
        case .visible: visible
        case .isolated: isolated
        case .chosen: checklist.chosen
        }
        return VStack(alignment: .leading, spacing: 12) {
            Text("Export \(request.format.rawValue)").font(.headline)
            if request.format == .stl {
                Text("STL coordinates are written in millimeters.").font(.callout).foregroundStyle(.secondary)
            }
            Picker("Export scope", selection: $mode) {
                Text("All Visible (\(visible.count))").tag(Mode.visible)
                if !isolated.isEmpty { Text("Isolated Bodies (\(isolated.count))").tag(Mode.isolated) }
                Text("Choose Bodies (\(checklist.selected.count))").tag(Mode.chosen)
            }
            .pickerStyle(.segmented)
            if mode == .chosen { bodyList }
            if items.isEmpty {
                Text(mode == .visible ? "No bodies are visible." : "Choose at least one body to export.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                scopeSummary(items)
            }
            if !scope.problems.isEmpty {
                Label("Some features failed or are blocked.", systemImage: "exclamationmark.triangle")
                    .font(.callout.weight(.semibold))
                ScrollView {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(scope.problems.enumerated()), id: \.offset) { _, problem in
                            Text(problem).font(.callout).foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                }
                .frame(height: min(100, 22 * CGFloat(scope.problems.count)))
            }
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button(scope.problems.isEmpty ? "Choose File…" : "Export Valid Bodies…") { chooseFile(items.map(\.item)) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).disabled(items.isEmpty)
            }
        }
        .padding(18).frame(width: 450)
    }

    private var bodyList: some View {
        let matches = checklist.matching, matchingIDs = Set(matches.map(\.id))
        let outside = checklist.selectedCountOutside(matchingIDs)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Filter bodies", text: $checklist.query, prompt: Text("Filter bodies"))
                    .textFieldStyle(.roundedBorder).focused($filtering).onSubmit { filtering = false }
                if !checklist.query.isEmpty {
                    Button { checklist.query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear Body Filter")
                }
                Toggle("Selected only", isOn: $checklist.selectedOnly).toggleStyle(.checkbox)
            }
            HStack {
                if !matches.isEmpty {
                    Text("\(matches.count) \(matches.count == 1 ? "body" : "bodies") shown").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Select Shown") { checklist.setSelection(matchingIDs, included: true) }
                    .disabled(matchingIDs.isSubset(of: checklist.selected))
                Button("Clear Shown") { checklist.setSelection(matchingIDs, included: false) }
                    .disabled(matchingIDs.isDisjoint(with: checklist.selected))
            }
            .font(.caption)
            if outside > 0 {
                HStack {
                    Text("\(outside) selected outside the filter").foregroundStyle(.secondary)
                    Spacer()
                    Button("Review Selection") { filtering = false; checklist.reviewSelection() }
                }.font(.caption)
            }
            Group {
                if matches.isEmpty {
                    Text(checklist.selectedOnly && checklist.selected.isEmpty ? "No selected bodies." : "No bodies match the filter.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(matches) { body in
                                let breadcrumb = body.assemblyPath.joined(separator: " › ")
                                Toggle(isOn: Binding(get: { checklist.selected.contains(body.id) },
                                                     set: { checklist.setSelection([body.id], included: $0) })) {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(body.label).lineLimit(1).truncationMode(.middle)
                                            if !breadcrumb.isEmpty {
                                                Text(breadcrumb)
                                                    .font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                                            }
                                        }
                                        Spacer()
                                        if !body.visible { Text("Hidden").font(.caption).foregroundStyle(.secondary) }
                                    }
                                }
                                .toggleStyle(.checkbox)
                                .help(breadcrumb.isEmpty ? body.label : "\(body.label)\n\(breadcrumb)")
                            }
                        }
                        .padding(8)
                    }
                }
            }
            .frame(height: min(224, CGFloat(checklist.scope.bodies.reduce(16) { $0 + ($1.assemblyPath.isEmpty ? 28 : 40) })), alignment: .top)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    private func scopeSummary(_ bodies: [SceneDocument.ExportScope.Body]) -> some View {
        let hidden = bodies.count { !$0.visible }
        let reading = MeasurementReading(mode: .volume, magnitude: bodies.reduce(0.0) { $0 + $1.properties.volume }).formatted(in: request.displayUnit)
        return HStack {
            Text("\(bodies.count) \(bodies.count == 1 ? "body" : "bodies") to export" + (hidden == 0 ? "" : " · \(hidden) hidden"))
            Spacer()
            Text(bodies.count == 1 ? "Volume \(reading)" : "Volume (sum) \(reading)").monospacedDigit()
        }
        .font(.caption).foregroundStyle(.secondary)
    }
}
