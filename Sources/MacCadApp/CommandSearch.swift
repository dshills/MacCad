import MacCadCore
import SwiftUI

struct CommandSearch: View {
    enum Command: Hashable {
        case modeling(ModelCommand.Kind)
        case sketchTool(SketchTools.Tool)
        case sketch, sketchPlane, faceSketch, edit, measure, fit, fitSelection

        var title: String {
            switch self {
            case .modeling(let kind): kind.rawValue
            case .sketchTool(let tool): tool.rawValue
            case .sketch: "New Sketch"
            case .sketchPlane: "Pick Sketch Plane"
            case .faceSketch: "Sketch on Face"
            case .edit: "Edit Feature"
            case .measure: "Measure"
            case .fit: "Fit All"
            case .fitSelection: "Fit Selection"
            }
        }

        var keywords: String {
            switch self {
            case .modeling(.hole): "drill blind through countersink counterbore bolt circle"
            case .modeling(.cut): "pocket rectangular circular pattern array through"
            case .modeling(.fillet): "round roundover radius edge"
            case .modeling(.chamfer): "bevel edge"
            case .modeling(.boolean): "join union subtract bodies"
            case .modeling(.transform): "translate move rotate body"
            case .modeling(.extrude): "raise protrusion thickness"
            case .modeling(.revolve): "turn spin lathe"
            case .sketchTool(.select): "cursor point"
            case .sketchTool(.line): "draw segment"
            case .sketchTool(.rectangle): "draw box corners"
            case .sketchTool(.circle): "draw round center radius"
            case .sketchTool(.arc): "draw curve three points"
            case .sketchTool(.trim): "remove span"
            case .sketch, .faceSketch: "draw plane profile"
            case .sketchPlane: "datum xy xz yz support"
            case .edit: "change dimensions parameters history"
            case .measure: "distance length area volume"
            case .fit: "zoom view all"
            case .fitSelection: "zoom selected detail focus"
            }
        }

        @MainActor func prerequisite(in document: SceneDocument) -> String? {
            switch self {
            case .sketchTool:
                return document.canChooseSketchTool ? nil : "Finish the current sketch interaction"
            case .modeling(let kind):
                if document.canBegin(kind) { return nil }
                switch kind {
                case .hole: return "Select one planar face"
                case .extrude: return "Finish a closed sketch"
                case .cut: return "Finish a closed sketch and create a body"
                case .revolve: return "Finish a sketch with a construction axis"
                case .boolean: return "Create or import two bodies"
                case .chamfer, .fillet, .transform: return "Create or import a solid"
                }
            case .faceSketch:
                return document.canSketchOnFace ? nil : "Select one planar face"
            case .edit:
                guard let selected = document.selectedRecord else { return "Select a feature" }
                if case .importSTEP = selected.parameters { return "Choose an editable modeling feature" }
                return nil
            case .fitSelection:
                return document.canFitSelection ? nil : "Select a visible sketch, body, or subshape"
            case .sketch, .sketchPlane, .measure, .fit:
                return nil
            }
        }

        @MainActor static func matching(_ query: String, in document: SceneDocument) -> [Self] {
            let entries: [Self]
            if document.showsSketchCanvas {
                entries = SketchTools.Tool.allCases.map(Self.sketchTool)
            } else if !document.editing {
                let modeling = ModelCommand.Kind.allCases.map(Self.modeling)
                entries = [.sketch, .sketchPlane, .faceSketch] + modeling + [.edit, .measure, .fit, .fitSelection]
            } else {
                return []
            }
            let words = query.split(whereSeparator: \.isWhitespace)
            return entries.filter { command in
                let text = "\(command.title) \(command.keywords)"
                return words.allSatisfy { text.localizedCaseInsensitiveContains($0) }
            }.sorted { a, b in
                a.prerequisite(in: document) == nil && b.prerequisite(in: document) != nil
            }
        }

        @MainActor func run(in document: SceneDocument) {
            guard prerequisite(in: document) == nil else { return }
            document.commandSearch = false
            switch self {
            case .modeling(let kind): document.beginCommand(kind)
            case .sketchTool(let tool): document.sketchTools.choose(tool)
            case .sketch: document.beginSketch(plane: document.sketchDatum)
            case .sketchPlane: document.chooseSketchPlane()
            case .faceSketch: document.beginSketch(onFace: true)
            case .edit: document.editSelected()
            case .measure: document.measure()
            case .fit: document.fit()
            case .fitSelection: document.fitSelection()
            }
        }
    }

    @ObservedObject var document: SceneDocument
    @State private var query = ""
    @State private var selection: Command?
    @FocusState private var searchFocused: Bool

    private var hasQuery: Bool { query.contains { !$0.isWhitespace } }

    private var matches: [Command] { Command.matching(query, in: document) }

    private var runnable: [Command] { matches.filter { $0.prerequisite(in: document) == nil } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 9) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a CAD command", text: $query)
                    .textFieldStyle(.plain).font(.title3)
                    .focused($searchFocused).onSubmit {
                        let candidates = runnable
                        if let command = candidates.first(where: { $0 == selection }) ?? (hasQuery ? candidates.first : nil) {
                            command.run(in: document)
                        }
                    }
                    .onKeyPress(.upArrow) { move(-1); return .handled }
                    .onKeyPress(.downArrow) { move(1); return .handled }
                Button("Cancel") { document.commandSearch = false }.keyboardShortcut(.cancelAction)
            }
            .padding(14)
            Divider()
            ScrollViewReader { scroll in
                ScrollView {
                    if matches.isEmpty {
                        Text("No matching commands").foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(14)
                    } else {
                        VStack(spacing: 3) {
                            ForEach(matches, id: \.self) { command in
                                let prerequisite = command.prerequisite(in: document)
                                Button { command.run(in: document) } label: {
                                    HStack(spacing: 10) {
                                        Text(command.title)
                                        Spacer()
                                        if let prerequisite {
                                            Text(prerequisite).font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                    .padding(.vertical, 7).padding(.horizontal, 9)
                                    .background(selection == command ? Color.accentColor.opacity(0.16) : .clear,
                                                in: RoundedRectangle(cornerRadius: 5))
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).disabled(prerequisite != nil).id(command)
                            }
                        }
                        .padding(8)
                    }
                }
                .onChange(of: selection) { _, command in if let command { scroll.scrollTo(command) } }
            }
        }
        .frame(width: 460, height: 350)
        .defaultFocus($searchFocused, true)
        .onChange(of: query) { _, _ in selection = hasQuery ? runnable.first : nil }
    }

    private func move(_ offset: Int) {
        let enabled = runnable
        guard !enabled.isEmpty else { return }
        guard let current = selection.flatMap({ enabled.firstIndex(of: $0) }) else {
            selection = offset > 0 ? enabled.first : enabled.last
            return
        }
        selection = enabled[min(enabled.count - 1, max(0, current + offset))]
    }
}
