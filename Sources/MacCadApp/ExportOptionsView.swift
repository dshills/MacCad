import MacCadCore
import MacCadSketch
import SwiftUI

struct ExportOptionsView: View {
    private enum Mode: Hashable { case visible, chosen }

    let request: SceneDocument.ExportRequest
    let chooseFile: ([GeometryService.ExchangeBody]) -> Void
    let cancel: () -> Void
    private let titles: [CADID: String]
    @State private var mode: Mode
    @State private var selected: Set<CADID>

    init(request: SceneDocument.ExportRequest, chooseFile: @escaping ([GeometryService.ExchangeBody]) -> Void,
         cancel: @escaping () -> Void) {
        self.request = request
        self.chooseFile = chooseFile
        self.cancel = cancel
        _mode = State(initialValue: request.scope.visible.isEmpty ? .chosen : .visible)
        _selected = State(initialValue: request.scope.initialSelection)
        let counts = Dictionary(grouping: request.scope.bodies, by: \.item.name).mapValues(\.count)
        var seen: [String: Int] = [:]
        titles = Dictionary(uniqueKeysWithValues: request.scope.bodies.map { body in
            let name = body.item.name
            let index = seen[name, default: 0] + 1
            seen[name] = index
            let count = counts[name, default: 1]
            return (body.id, count == 1 ? name : "\(name) (\(index) of \(count))")
        })
    }

    var body: some View {
        let scope = request.scope
        let visible = scope.visible
        let items = mode == .visible ? visible : scope.chosen(selected)
        return VStack(alignment: .leading, spacing: 12) {
            Text("Export \(request.format.rawValue)").font(.headline)
            if request.format == .stl {
                Text("STL coordinates are written in millimeters.").font(.callout).foregroundStyle(.secondary)
            }
            Picker("Export scope", selection: $mode) {
                Text("All Visible (\(visible.count))").tag(Mode.visible)
                Text("Choose Bodies (\(selected.count))").tag(Mode.chosen)
            }
            .pickerStyle(.segmented)
            if mode == .chosen { bodyList }
            if items.isEmpty {
                Text(mode == .visible ? "No bodies are visible." : "Choose at least one body to export.")
                    .font(.callout).foregroundStyle(.secondary)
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
                Button(scope.problems.isEmpty ? "Choose File…" : "Export Valid Bodies…") { chooseFile(items) }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .disabled(items.isEmpty)
            }
        }
        .padding(18)
        .frame(width: 450)
    }

    private var bodyList: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 8) {
                ForEach(request.scope.bodies) { body in
                    Toggle(isOn: Binding(get: { selected.contains(body.id) }, set: { include in
                        if include { selected.insert(body.id) }
                        else { selected.remove(body.id) }
                    })) {
                        HStack {
                            Text(titles[body.id] ?? body.item.name)
                            Spacer()
                            if !body.visible { Text("Hidden").font(.caption).foregroundStyle(.secondary) }
                        }
                    }
                    .toggleStyle(.checkbox)
                }
            }
            .padding(8)
        }
        .frame(height: min(224, 28 * CGFloat(request.scope.bodies.count) + 16))
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 6))
    }
}
