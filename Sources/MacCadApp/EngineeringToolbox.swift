import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI

/// UI-38. A single index for discovery in the workspace and in an MCP session.
/// Opening an entry always delegates to the existing command and its final validation.
@MainActor
enum EngineeringToolbox {
    enum Group: String, CaseIterable, Encodable {
        case design, check, make, document
        var icon: String {
            switch self {
            case .design: "pencil.and.ruler"
            case .check: "checkmark.seal"
            case .make: "hammer"
            case .document: "doc.richtext"
            }
        }
        var tint: Color {
            switch self {
            case .design: .blue
            case .check: .teal
            case .make: .orange
            case .document: .indigo
            }
        }
    }

    struct Entry: Identifiable, Encodable {
        let id: String
        let group: Group
        let menu: String, title: String, icon: String, output: String
        let ready: Bool, prerequisite: String, reason: String?
        let tools: [String]
        var label: String { title.replacingOccurrences(of: "…", with: "") }

        func matches(_ query: String) -> Bool {
            let text = ([group.rawValue, title, output] + tools).joined(separator: " ")
            return query.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedCaseInsensitiveContains(String($0)) }
        }
    }

    static func recommendation(_ doc: SceneDocument) -> String {
        if doc.selectedFeature != nil && doc.dependencySelection != nil { return "dependencies" }
        if doc.selectedBody != nil || !doc.picks.isEmpty { return "precision" }
        if doc.part.active.count > 1 { return "interference" }
        if !doc.part.active.isEmpty { return "concept" }
        return "sketch"
    }

    static func context(_ doc: SceneDocument) -> String {
        if let feature = doc.selectedFeature, let name = doc.part.package.manifest.features.first(where: { $0.id == feature })?.name {
            return "Feature · \(name)"
        }
        if let pick = doc.picks.last {
            let name = doc.part.package.manifest.bodies.first { $0.id == pick.version.bodyId }?.name ?? "Selection"
            return "\(pick.kind.rawValue) · \(name)"
        }
        if let name = doc.selectedBodyName { return "Body · \(name)" }
        return doc.part.active.isEmpty ? "Start a design" : (doc.part.active.count == 1 ? "Single part" : "Assembly")
    }

    static func entries(in d: SceneDocument, allowed: Set<String>? = nil) -> [Entry] {
        let n = d.part.active.count
        let idle = "Finish the current operation and return to the model."
        let solid = "Create or import a solid body."
        let assembly = "Add a second body to the assembly."
        let visible = "Show a solid body and finish any active export."
        var rows = [Entry]()
        func add(_ id: String, _ group: Group, _ title: String, _ icon: String, _ output: String, _ ready: Bool,
                 _ prerequisite: String, _ names: [String], menu: String = "Model") {
            let tools = names.map { "maccad_" + $0 }.filter { allowed?.contains($0) ?? true }
            guard !tools.isEmpty else { return }
            let reason = d.editing || d.saving || d.isWorking ? idle : prerequisite
            rows.append(Entry(id: id, group: group, menu: menu, title: title, icon: icon, output: output,
                              ready: ready, prerequisite: prerequisite, reason: ready ? nil : reason, tools: tools))
        }
        add("sketch", .design, "New Sketch", "pencil.tip", "Draw a profile on a plane or face, then extrude a solid.",
            d.canStartFeature && !d.commandSearch, idle, ["create_sketch_geometry", "extrude"])
        add("concept", .design, "Concept Studio…", "square.grid.2x2", "Compare alternative dimensions and finishes before applying a design.",
            d.canReviewDesign && n > 0, solid, ["concept_studio", "design_options"])
        add("parameters", .design, "Parameters…", "function", "Drive dimensions with named values and formulas.",
            d.canEditParameters, idle, ["list_parameters", "edit_parameter", "set_parameters"])
        add("dependencies", .design, "Dependency Inspector…", "point.3.connected.trianglepath.dotted", "Trace the upstream inputs and downstream features affected by an edit.",
            d.dependencySelection != nil, "Select a feature or body in the navigator.", ["trace_dependencies"])
        add("hardware", .design, "Place Fasteners…", "wrench.and.screwdriver", "Fit bolts, nuts and washers to mounting holes.",
            d.canStartFeature && n > 0, solid, ["place_fasteners"])
        add("mechanical", .design, "Mechanical Design…", "gearshape.2", "Size mechanical components and insert them into the model.",
            d.canStartFeature, idle, ["mechanical_catalog", "insert_mechanical_part", "design_coupling"])
        add("motion", .design, "Assembly Motion…", "rotate.3d", "Connect bodies with joints and inspect their travel.",
            d.canEditAssemblyMotion, assembly, ["list_joints", "create_joint", "joint_playback"])
        add("dashboard", .check, "Engineering Dashboard…", "gauge.with.dots.needle.67percent", "Review design readiness and follow up on open engineering checks.",
            d.canReviewDesign && n > 0, solid, ["engineering_dashboard"])
        add("precision", .check, "Precision Inspection…", "ruler", "Inspect rims, datum planes and measured tolerances on a solid.",
            d.canStartFeature && n > 0, solid, ["precision", "iso_fit", "tolerance_stack"])
        add("interference", .check, "Engineering Review…", "square.on.square.intersection", "Inspect assembly interference and review collisions or clearance between parts.",
            d.canStartFeature && (n > 1 || d.part.package.manifest.interferenceDecisions != nil), assembly, ["engineering_review", "check_clearances"])
        add("lens", .check, "Assembly Lens…", "scope", "Inspect internal parts and explore the assembly with an X-ray view.",
            d.canStartFeature && n > 0, solid, ["assembly_lens"])
        add("requirements", .check, "Design Checks…", "checklist", "Run saved engineering requirements against the current design.",
            d.canReviewChecks, "Add a second solid or define a design requirement.", ["get_requirements", "verify_design"])
        add("structure", .check, "Structural Study…", "arrow.down.to.line", "Estimate movement under load and review structural margins.",
            d.canStartFeature && n > 0, solid, ["structural"])
        add("manufacturing", .make, "Manufacturing Checks…", "checkmark.circle", "Screen 3D printing, CNC milling or laser cutting constraints.",
            d.canBeginManufacturingChecks, solid, ["manufacturing_checks"])
        add("workshop", .make, "My Workshop…", "wrench.adjustable", "Set a workshop brief and check whether parts fit available stock and machines.",
            d.canStartFeature, idle, ["workshop", "check_buildability"])
        add("print", .make, "Print Studio…", "printer", "Inspect build volume, orientation and fit before STL or 3MF export.",
            d.canChooseExport, visible, ["print_studio", "export_print"], menu: "File")
        add("assemblyPlan", .make, "Construction Planner…", "list.number", "Design a captive axle with bearings or a bushing and prepare its build files.",
            d.canStartFeature, idle, ["construction_planner"])
        add("step", .make, "Export STEP…", "shippingbox", "Exchange solid geometry with another CAD or manufacturing system.",
            d.canChooseExport, visible, ["export_model"], menu: "File")
        add("drawing", .document, "Shop Drawing…", "doc.text", "Dimension a single part for a shop drawing PDF.",
            d.canShowShopDrawing, solid, ["shop_drawing"], menu: "File")
        add("assemblyDrawing", .document, "Assembly Drawing…", "square.stack.3d.up", "Prepare a dimensioned assembly sheet with sections and details.",
            d.canShowAssemblyDrawing, solid, ["assembly_drawing"], menu: "File")
        add("verify", .document, "Verify Drawing…", "doc.text.magnifyingglass", "Compare recognized PDF callouts with the model and review mismatches.",
            d.canReviewDesign, idle, ["verify_drawing"], menu: "File")
        add("exploded", .document, "Exploded View…", "cube.transparent", "Separate components for an exploded assembly illustration.",
            d.canEditExplodedView, solid, ["exploded_view"], menu: "View")
        add("parts", .document, "Parts List…", "tablecells", "Review part quantities and export a bill of materials as CSV.",
            d.canShowPartsList, "Add a feature or solid.", ["parts_list", "export_parts_list_csv"], menu: "File")
        add("book", .document, "Build Book…", "book", "Collect manufacturing information in a build book.",
            d.canShowPartsList, "Add a feature or solid.", ["build_book", "generate_build_book", "export_build_book"], menu: "File")
        add("history", .document, "Design History…", "clock.arrow.circlepath", "Compare revisions and restore a snapshot as an independent copy.",
            d.canReviewDesign, idle, ["changes", "compare_revisions", "save_revision", "restore_snapshot_copy"], menu: "File")
        let suggested = recommendation(d)
        return rows.sorted { a, b in
            if a.ready != b.ready { return a.ready }
            return a.id == suggested && b.id != suggested
        }
    }

    static func item(_ entry: Entry, in menu: NSMenu?) -> NSMenuItem? {
        menu?.items.compactMap(\.submenu).first { $0.title == entry.menu }?.item(withTitle: entry.title)
    }

    static func launch(_ entry: Entry, in document: SceneDocument, parent: NSWindow) async {
        // endSheet can finish on a later run-loop turn. Never let a change of
        // key window dispatch an action to a different document.
        for _ in 0..<25 {
            if parent.attachedSheet == nil && parent.isKeyWindow { break }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
        }
        guard let app = NSApp.delegate as? Application, parent.isKeyWindow, parent.attachedSheet == nil,
              app.mcpWindows.contains(where: { $0.window === parent && $0.sceneDocument === document }),
              let item = item(entry, in: NSApp.mainMenu), let action = item.action, app.validateMenuItem(item),
              NSApp.sendAction(action, to: item.target, from: item) else { NSSound.beep(); return }
    }
}

extension MacCadMCP {
    static let engineeringToolboxTools: [Tool] = [
        tool("engineering_toolbox", "Search native workflows by goal. Returns context, readiness, prerequisites, outputs and equivalent tools in this MCP catalog. Discovery only. Invoke a listed tool separately.",
             ["group": choice(EngineeringToolbox.Group.self), "search": string, "readyOnly": boolean], readOnly: true)
    ]

    func engineeringToolbox(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let group = try args.choice("group", as: EngineeringToolbox.Group.self)
        let query: String = try args.optional("search") ?? ""
        let onlyReady: Bool = try args.optional("readyOnly") ?? false
        guard query.utf8.count <= 256 else { throw MCPFailure("Search with up to 256 UTF-8 bytes.") }
        let allowed = Set(Self.catalog(application.mcpToolsets).map(\.name))
        let rows = EngineeringToolbox.entries(in: doc, allowed: allowed).filter {
            (group == nil || group == $0.group) && (!onlyReady || $0.ready) && $0.matches(query)
        }
        var result: Object = ["revision": doc.part.package.manifest.revision, "bodyCount": doc.part.active.count,
                              "context": EngineeringToolbox.context(doc), "entries": try json(rows)]
        result["recommended"] = rows.first(where: { $0.ready })?.id
        result["body"] = doc.selectedBody?.description
        result["feature"] = doc.selectedFeature?.description
        return result
    }
}

struct EngineeringToolboxSheet: View {
    typealias Entry = EngineeringToolbox.Entry
    typealias Group = EngineeringToolbox.Group
    @ObservedObject var document: SceneDocument
    let close: () -> NSWindow?
    @State private var group: Group?
    @State private var selected: String?
    @State private var query = ""
    @State private var readyOnly = false
    @FocusState private var searching: Bool

    var body: some View {
        let all = EngineeringToolbox.entries(in: document)
        let focus = group ?? all.first?.group ?? .design
        let searchingAll = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let rows = all.filter { (searchingAll || $0.group == focus) && (!readyOnly || $0.ready) && $0.matches(query) }
        let choice = rows.first { $0.id == selected } ?? rows.first
        return VStack(spacing: 0) {
            header
            HStack(spacing: 10) {
                ForEach(Group.allCases, id: \.self) { tab in
                    let count = all.filter { $0.group == tab && $0.ready }.count
                    tabButton(tab, count: count, active: !searchingAll && tab == focus)
                }
            }.padding(.horizontal, 20).padding(.bottom, 16)
            Divider()
            if let choice {
                HStack(spacing: 0) {
                    List(rows, selection: Binding(get: { Optional(choice.id) }, set: { selected = $0 })) { entry in
                        HStack(spacing: 10) {
                            Image(systemName: entry.icon).frame(width: 20)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.label).font(.body.weight(.medium))
                                if searchingAll || !entry.ready {
                                    Text(entry.ready ? entry.group.rawValue.capitalized : "Needs setup")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            if !entry.ready { Image(systemName: "info.circle").foregroundStyle(.secondary) }
                        }.padding(.vertical, 6).tag(entry.id)
                    }.listStyle(.sidebar).frame(minWidth: 235, idealWidth: 270, maxWidth: 300)
                    Divider()
                    detail(choice)
                }
            } else {
                ContentUnavailableView {
                    Label("No matching workflows", systemImage: "magnifyingglass")
                } description: {
                    Text("Search by a result such as PDF or a task such as clearance.")
                } actions: {
                    Button("Show All") { query = ""; readyOnly = false }
                }
            }
            Divider()
            HStack {
                Toggle("Ready only", isOn: $readyOnly)
                Spacer()
                Button("Done") { _ = close() }.keyboardShortcut(.cancelAction)
                if let choice {
                    Button("Open \(choice.label)") { launch(choice) }
                        .keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).disabled(!choice.ready)
                }
            }.padding(16)
        }
        .frame(minWidth: 720, minHeight: 515).background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "square.grid.2x2.fill").font(.title).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 3) {
                Text("Engineering Toolbox").font(.title2.bold())
                HStack(spacing: 6) {
                    Text(EngineeringToolbox.context(document)).lineLimit(1)
                    Text("· \(document.part.active.count) bodies · Rev \(document.part.package.manifest.revision)")
                        .fixedSize().monospacedDigit()
                }.font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search all workflows", text: $query).textFieldStyle(.plain).focused($searching)
                if !query.isEmpty {
                    Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).accessibilityLabel("Clear search")
                }
            }.padding(8).frame(width: 215).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
        }.padding(20)
    }

    private func tabButton(_ tab: Group, count: Int, active: Bool) -> some View {
        Button {
            group = tab; selected = nil; query = ""; searching = false
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.icon).font(.title3.weight(.medium)).foregroundStyle(tab.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.rawValue.capitalized).font(.headline)
                    Text("\(count) ready").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }.padding(12).contentShape(Rectangle())
                .background(tab.tint.opacity(active ? 0.17 : 0.05), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(active ? tab.tint : .secondary.opacity(0.22), lineWidth: active ? 1.5 : 1))
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private func detail(_ item: Entry) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 14) {
                    Image(systemName: item.icon).font(.system(size: 25, weight: .medium))
                        .foregroundStyle(item.group.tint).frame(width: 58, height: 58)
                        .background(item.group.tint.opacity(0.14).gradient, in: RoundedRectangle(cornerRadius: 15))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(item.menu) → \(item.title)").font(.callout).foregroundStyle(.secondary)
                        Text(item.label).font(.title.bold())
                    }
                }
                Text(item.output).font(.body).fixedSize(horizontal: false, vertical: true)
                if let reason = item.reason {
                    Label(reason, systemImage: "info.circle").foregroundStyle(.orange)
                } else {
                    Label("Ready to open", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                Divider()
                Label("MCP tools", systemImage: "terminal").font(.headline)
                ForEach(item.tools, id: \.self) { tool in
                    Text(tool).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(22)
        }.id(item.id)
    }

    private func launch(_ item: Entry) {
        guard item.ready, let window = close() else { return }
        Task { await EngineeringToolbox.launch(item, in: document, parent: window) }
    }
}
