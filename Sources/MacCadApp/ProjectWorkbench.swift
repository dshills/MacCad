import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI

@MainActor struct ProjectWorkbench: View {
    typealias Member = EngineeringProject.Member
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void
    @State private var nodes = [Member]()
    @State private var selected: CADID?
    @State private var parameter = ""
    @State private var expressions = ""
    @State private var axes: [MacCadMCP.ProjectAxis] = []
    @State private var objective = "volume"
    @State private var shared = false
    @State private var minimum = ""
    @State private var arrayIDs = Set<CADID>()
    @State private var columns = "4"
    @State private var rows = "2"
    @State private var pitchX = "100"
    @State private var pitchY = "60"
    @State private var circular = false
    @State private var instanceName = "Station"
    @State private var targets = Set<CADID>()
    @State private var point = "0, 0, 0"
    @State private var axis = "0, 0, 1"
    @State private var diameter = "5"
    @State private var timeline = [ProjectArchive.Revision]()
    @State private var deferred = [ProjectArchive.Entry]()
    @State private var sizeLimit = "10"
    @State private var displayStride = 1
    @State private var display: ProjectDisplay?
    @State private var branch = "main"
    @State private var busy = false
    @State private var message = ""
    @State private var preview: EngineeringProject.Proposal?
    @State private var difference: NSImage?
    @State private var frames = [CGImage]()
    @State private var ranking = [String]()
    private var service: EngineeringProject { client.application.engineeringProject }
    private var node: Member? { nodes.first { $0.id == selected } }
    private var parameters: [DocumentParameter] { node?.manifest.parameters ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "point.3.connected.trianglepath.dotted").font(.title).foregroundStyle(.tint)
                VStack(alignment: .leading) {
                    Text("Engineering Project").font(.title2.bold())
                    Text(deferred.isEmpty ? "Review sources and dependents together." : "Lightweight assembly · \(deferred.count) deferred").foregroundStyle(.secondary)
                }
                Spacer()
                TextField("Branch", text: $branch).frame(width: 104)
                Menu("Save…") {
                    Button("Checkpoint…") { save() }
                    Button("Issue Workshop Package…") { save(issue: true) }
                }.fixedSize().disabled(nodes.isEmpty)
                Button("Compare…", action: restore).disabled(nodes.isEmpty)
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("BUILD ORDER").font(.caption.bold()).foregroundStyle(.secondary).padding(.horizontal)
                    List(nodes, id: \.id, selection: $selected) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            Label(item.name, systemImage: item.sources.isEmpty ? "cube" : "square.stack.3d.up")
                                .fontWeight(.medium).lineLimit(2)
                            Text("Rev \(item.stamp.revision) · \(item.original.active.count) \(item.original.active.count == 1 ? "body" : "bodies")").foregroundStyle(.secondary)
                                .font(.caption).monospacedDigit()
                        }.tag(item.id).padding(.vertical, 4)
                    }
                    if !deferred.isEmpty {
                        Menu("Resolve Source") {
                            Button("All Sources") { resolve(nil) }
                            Divider()
                            ForEach(deferred, id: \.designID) { entry in
                                Button(entry.name) { resolve(entry.designID) }
                            }
                        }.padding(.horizontal)
                    }
                    Button("Reload Dependencies", systemImage: "arrow.clockwise", action: reload).padding(.horizontal)
                }.padding(.vertical).frame(width: 218)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        displayOptions
                        if deferred.isEmpty { arrayEditor }
                        if let node {
                            revisionBrowser(node)
                            let parents = node.downstream(in: nodes)
                            ForEach(parents, id: \.id) { parent in
                                Button(parent.sources.contains(node.id) ? "Used by \(parent.name)" : "Affects \(parent.name)", systemImage: "arrow.turn.down.right") { selected = parent.id }
                                    .buttonStyle(.link)
                            }
                            ForEach(nodes.filter { node.sources.contains($0.id) }, id: \.id) { child in
                                Button("Depends on \(child.name)", systemImage: "arrow.turn.up.left") { selected = child.id }
                                    .buttonStyle(.link)
                            }
                            if !parameters.isEmpty {
                                Picker("Parameter", selection: $parameter) {
                                    ForEach(parameters) { p in Text("\(p.name)   ·   \(p.formula.text)").tag(p.name) }
                                }
                                TextField("New formula or alternatives separated by |", text: $expressions)
                                HStack {
                                    Toggle("Match this parameter across designs", isOn: $shared)
                                    Spacer()
                                    Button("Find passing edit", systemImage: "checkmark.shield") { review("regress") }
                                        .disabled(shared || expressions.isEmpty || expressions.contains("|"))
                                        .help("Test the target, then search back toward the current value if a rebuild or check fails.")
                                }
                                Text("Use | to compare alternatives by assembled volume. Only proposals that pass saved checks qualify.")
                                    .font(.callout).foregroundStyle(.secondary)
                            }
                            optimization
                            HStack {
                                TextField("Optional clearance (mm)", text: $minimum).frame(maxWidth: 186)
                                Spacer()
                                if !node.manifest.configurations.isEmpty {
                                    Menu("Configuration") {
                                        ForEach(node.manifest.configurations) { config in
                                            Button(config.name) { review("preview", edits: [.init(designID: node.id, configurationID: config.id)]) }
                                        }
                                    }.fixedSize()
                                }
                                Button("Preview", systemImage: "eye") { review("preview") }
                            }
                            if document.part.active.count > 1 { stackEditor }
                            Divider()
                            ForEach(ranking.indices, id: \.self) { i in Text(ranking[i]).font(.callout).monospacedDigit() }
                            if let preview {
                                Text(preview.ready ? "Ready for review" : "Review results").font(.headline)
                                if !frames.isEmpty {
                                    HStack {
                                        ForEach(frames.indices, id: \.self) { i in
                                            VStack {
                                                Image(decorative: frames[i], scale: 1).resizable().scaledToFit().cornerRadius(6)
                                                Text(i == 0 ? "Current assembly" : "Proposed assembly").font(.caption)
                                            }
                                        }
                                    }
                                }
                                if let difference {
                                    Image(nsImage: difference).resizable().scaledToFit().cornerRadius(6)
                                }
                                ForEach(preview.impacts, id: \.id) { item in
                                    let r = item.comparison.report
                                    let delta = r.current.volumeMM3 - r.snapshot.volumeMM3
                                    DisclosureGroup {
                                        if !item.delta.reviewSheets.isEmpty {
                                            Label("Review \(item.delta.reviewSheets.count) drawing layouts", systemImage: "doc.text.magnifyingglass")
                                                .foregroundStyle(.orange)
                                        }
                                        if !item.delta.complete { Text("Parts list incomplete").foregroundStyle(.orange) }
                                        ForEach(item.delta.parts) { row in
                                            Text("\(row.name) · Qty \(row.previous) → \(row.proposed) · Δ \(row.volumeChangeMM3.formatted()) mm³")
                                                .monospacedDigit()
                                        }
                                        ForEach(r.changes) { change in
                                            HStack {
                                                Text("\(change.name) · \(change.kind == "changed" ? change.reasons.joined(separator: ", ") : change.kind)")
                                                Spacer()
                                                if preview.ready && change.kind == "changed" {
                                                    Button("Material…") { compareBody(change.id, in: item.id, plan: preview.id) }
                                                }
                                            }
                                        }
                                        Text("\(item.drawingCount) associative drawing layouts · \(item.checks.count) check groups")
                                    } label: {
                                        Text("\(item.name) · \(r.changes.count) bodies · Δ \(delta.formatted(.number.precision(.fractionLength(2)))) mm³")
                                    }
                                }
                                ForEach(preview.issues.indices, id: \.self) { i in Text(preview.issues[i]).foregroundStyle(.orange) }
                            }
                        }
                    }.padding(18).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(message).font(.callout).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
                Spacer()
                Button("Roll Back…") { review("rollback") }.disabled(nodes.isEmpty)
                Button("Done") { clear(); close() }.keyboardShortcut(.cancelAction)
                Button("Apply Project", action: apply).buttonStyle(.borderedProminent).disabled(preview?.ready != true)
            }.padding(14)
        }.background(Color(nsColor: .windowBackgroundColor)).disabled(busy).onAppear(perform: reload)
            .onChange(of: selected) { _, _ in clear(); timeline = []; parameter = parameters.first?.name ?? ""; expressions = "" }
            .onChange(of: expressions) { _, _ in clear() }
            .onChange(of: parameter) { _, _ in clear() }
            .onChange(of: minimum) { _, _ in clear() }
            .onChange(of: shared) { _, _ in clear() }
    }

    private func revisionBrowser(_ member: Member) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(member.name).font(.title3.bold())
                Spacer()
                Button("Find Revisions…", systemImage: "clock.arrow.circlepath") {
                    guard let folder = Self.choose("Search Folder") else { return }
                    run {
                        let result = try await ProjectArchive.history(in: folder, containing: member.id)
                        timeline = result.rows
                        message = "\(timeline.count) revisions · \(result.invalid.count) unreadable indexes."
                    }
                }
            }
            if !timeline.isEmpty {
                DisclosureGroup("Saved revisions and where used (\(timeline.count))") {
                    ForEach(timeline) { row in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("\(row.branch) · Rev \(row.revision) · \(row.created.formatted())")
                                Text(row.location.lastPathComponent).font(.caption).foregroundStyle(.secondary)
                                if !row.indexed { Text("Legacy index · dependencies unknown").font(.caption) }
                                else if !row.usedBy.isEmpty { Text("Used by " + row.usedBy.joined(separator: ", ")).font(.caption) }
                            }
                            Spacer()
                            if row.issued { Image(systemName: "shippingbox").help("Workshop index present") }
                            Button("Preview Adoption") { review("adopt", path: row.location) }
                        }
                    }
                }
            }
        }
    }

    private var optimization: some View {
        DisclosureGroup("Optimize linked parameters") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Enter choices above separated by |. Add one row per parameter, then test all combinations against the saved checks.").foregroundStyle(.secondary)
                HStack {
                    Button("Add Choices") {
                        do {
                            let formulas = try expressions.components(separatedBy: "|").map {
                                try Self.formula($0, for: parameter, in: parameters)
                            }
                            let next = axes + [.init(designID: shared ? nil : selected, parameter: parameter, formulas: formulas)]
                            let count = try MacCadMCP.expandGrid(next).count
                            clear()
                            axes = next
                            message = "\(count) combinations. Add more choices or choose Optimize."
                        } catch { message = error.localizedDescription }
                    }.disabled(parameter.isEmpty || expressions.isEmpty)
                    Picker("Minimize", selection: $objective) {
                        Text("Volume").tag("volume")
                        Text("Mass").tag("mass")
                        Text("Bodies changed").tag("fewestChanges")
                    }.onChange(of: objective) { _, _ in clear() }
                    Button("Optimize") { review("optimize") }.disabled(axes.isEmpty)
                }
                ForEach(axes.indices, id: \.self) { i in
                    let axis = axes[i]
                    HStack {
                        Text(nodes.first(where: { $0.id == axis.designID })?.name ?? "All").foregroundStyle(.secondary)
                        Text(axis.parameter).bold()
                        Text(axis.formulas.map(\.text).joined(separator: " | ")).lineLimit(2)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle") { clear(); axes.remove(at: i) }.labelStyle(.iconOnly)
                    }
                }
            }.padding(.top, 6)
        }
    }

    private var displayOptions: some View {
        DisclosureGroup("Assembly detail and display cost") {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("Minimum size (mm)")
                    TextField("mm", text: $sizeLimit).frame(width: 70)
                    Button("Simplify") {
                        do { try display?.simplify(document); clear(); close() }
                        catch { message = error.localizedDescription }
                    }.disabled(display?.retained.isEmpty != false)
                    Button("Full Detail") { document.exitBodyIsolation(); clear(); close() }
                }
                Picker("Show repeated components", selection: $displayStride) {
                    Text("All").tag(1)
                    ForEach([2, 4, 10, 25, 50, 100], id: \.self) { n in Text("1 in \(n)").tag(n) }
                }.onChange(of: displayStride) { _, _ in updateDisplay() }
                if let display {
                    Text("\(display.components) components · \(display.definitions) solid definitions · \(display.sharedOccurrences) shared copies")
                    Text("\(display.bodies) bodies  →  \(display.retained.count)  ·  \(display.triangles) triangles  →  \(display.retainedTriangles)")
                        .fontWeight(.medium).monospacedDigit()
                    Text("Keep bodies by longest bounding-box side. Only the canvas changes.").foregroundStyle(.secondary)
                    ForEach(display.mostDetailed) { item in
                        HStack {
                            Text(item.name).lineLimit(1)
                            Spacer()
                            Text("\(item.triangles) triangles").monospacedDigit().foregroundStyle(.secondary)
                        }.font(.callout)
                    }
                } else { Text("Enter a nonnegative size.").foregroundStyle(.orange) }
            }.padding(.vertical, 6)
        }.onChange(of: sizeLimit) { _, _ in updateDisplay() }
    }

    private func updateDisplay() {
        display = Double(sizeLimit).flatMap { try? ProjectDisplay(document.part, minimumSizeMM: $0, every: displayStride) }
    }

    private func resolve(_ id: CADID?) {
        guard let archive = service.archives[document.projectHistory.sessionId] else { return }
        run {
            _ = try await archive.load(id.map { Set([$0]) } ?? Set(deferred.map(\.designID)), in: client.application)
            reload()
        }
    }

    private var arrayEditor: some View {
        DisclosureGroup("Shared component array") {
            VStack(alignment: .leading, spacing: 8) {
                Text("Choose one or more solids from the same component. Locations include the original. Each copy can move independently.").foregroundStyle(.secondary)
                List(document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }) { body in
                    Toggle(body.name, isOn: Binding(get: { arrayIDs.contains(body.id) }, set: { value in
                        if value { arrayIDs.insert(body.id) } else { arrayIDs.remove(body.id) }
                        clear()
                    }))
                }.frame(height: 100)
                HStack {
                    TextField("Name", text: $instanceName)
                    Toggle("Around Z", isOn: $circular)
                }
                HStack {
                    Text(circular ? "Stations" : "Columns")
                    TextField("", text: $columns)
                    if !circular { Text("Rows"); TextField("", text: $rows) }
                    Text(circular ? "Center X, Y" : "Pitch X, Y")
                    TextField("X", text: $pitchX)
                    TextField("Y", text: $pitchY)
                    Text("mm")
                }
                Button("Preview Array") { review("array") }.disabled(arrayIDs.isEmpty)
            }.padding(.top, 6).onChange(of: [columns, rows, pitchX, pitchY, instanceName, String(circular)]) { _, _ in clear() }
        }
    }

    private var stackEditor: some View {
        DisclosureGroup("Drill through the assembled stack") {
            VStack(alignment: .leading) {
                Text("Choose solids in the root assembly. Enter a point on the centerline and an axis toward the drill.").font(.callout).foregroundStyle(.secondary)
                List(document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }) { body in
                    Toggle(body.name, isOn: Binding(get: { targets.contains(body.id) }, set: { value in
                        if value { targets.insert(body.id) } else { targets.remove(body.id) }
                    }))
                }.frame(height: 116)
                HStack {
                    Text("Point (mm)")
                    TextField("X, Y, Z", text: $point)
                    Text("Axis")
                    TextField("X, Y, Z", text: $axis)
                }
                HStack {
                    Text("Diameter (mm)")
                    TextField("mm", text: $diameter).frame(width: 72)
                    Spacer()
                    Button("Preview Drill (\(targets.count))") { review("drill") }.disabled(targets.count < 2)
                }
            }.padding(.top, 6)
        }.onChange(of: targets) { _, _ in clear() }.onChange(of: point) { _, _ in clear() }
            .onChange(of: axis) { _, _ in clear() }.onChange(of: diameter) { _, _ in clear() }
    }

    private func drilledPackages() async throws -> [CADID: PartPackage] {
        func vector(_ text: String) throws -> SIMD3<Double> {
            let numbers = text.components(separatedBy: ",").map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == 3, let x = numbers[0], let y = numbers[1], let z = numbers[2] else {
                throw MCPFailure("Use three numbers separated by commas.")
            }
            return SIMD3(x, y, z)
        }
        guard let d = Double(diameter) else { throw MCPFailure("Enter a diameter in mm.") }
        let drill = try StackDrill(bodies: targets.sorted(), point: vector(point), axis: vector(axis), diameter: d)
        return try await drill.packages(root: document.part, designs: Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.original) }), geometry: document.geometry)
    }

    private func compareBody(_ body: CADID, in design: CADID, plan: CADID) {
        difference = nil
        run {
            let (doc, source) = try service.proposed(plan, root: document, design: design, in: client.application)
            let (report, pngs) = try await client.materialReport(body, in: doc, before: doc.part, source: source, image: true)
            difference = pngs.first.flatMap { NSImage(data: $0) }
            let removed = (report["removedMM3"] as? Double)?.formatted() ?? "—"
            let added = (report["addedMM3"] as? Double)?.formatted() ?? "—"
            message = "\(removed) mm³ removed · \(added) mm³ added. " + (report["imageUnavailable"] as? String ?? "")
        }
    }

    private func clear() {
        if let preview { service.cancel(preview.id) }
        preview = nil; ranking = []; frames = []; difference = nil
    }

    private func reload() {
        clear()
        axes = []; timeline = []
        updateDisplay()
        deferred = service.archives[document.projectHistory.sessionId]?.missing(in: client.application) ?? []
        do {
            nodes = try EngineeringProject.graph(document, in: client.application)
            selected = nodes.first?.id
            parameter = parameters.first?.name ?? ""
            expressions = ""
            message = "Preview without a formula to refresh stale links."
        } catch {
            nodes = []
            message = deferred.isEmpty ? error.localizedDescription : "Resolve the remaining sources to edit this project."
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        busy = true
        message = "Reviewing project…"
        Task {
            defer { busy = false }
            do { try await work() } catch { message = error.localizedDescription }
        }
    }

    private func save(issue: Bool = false) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = issue ? "Workshop.maccadproject" : "Assembly.maccadproject"
        guard panel.runModal() == .OK, let path = panel.url else { return }
        run {
            if issue {
                let revision = try await ProjectArchive.issue(nodes, to: path, branch: branch, in: client.application)
                message = "Issued \(revision.branch) · \(revision.files.count) files in Workshop."
                return
            }
            let archive = try await ProjectArchive.write(nodes, to: path, branch: branch, in: client.application)
            message = "Saved \(archive.branch) · \(archive.members.count) documents."
        }
    }

    static func choose(_ prompt: String = "Choose Project") -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = prompt
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Read a bare number in the unit the parameter was authored with.
    static func formula(_ text: String, for name: String, in parameters: [DocumentParameter]) throws -> ParameterFormula {
        try ParameterFormula(text.trimmingCharacters(in: .whitespaces),
                             unit: parameters.first { $0.name == name }?.formula.lengthUnit ?? .mm)
    }

    private func restore() {
        if let url = Self.choose() { review("restore", path: url) }
    }

    private func review(_ action: String, edits: [EngineeringProject.Edit] = [], path: URL? = nil) {
        clear()
        run {
            let gap = Double(minimum)
            guard minimum.isEmpty || (gap?.isFinite == true && (gap ?? -1) >= 0) else { throw MCPFailure("Enter a nonnegative clearance in mm.") }
            var restoring: [CADID: PartPackage]?
            var changes = edits
            var drilling = [CADID: PartPackage]()
            var adopting = [CADID: PartPackage]()
            if action == "optimize" {
                let variants = try MacCadMCP.expandGrid(axes)
                let scores = try await client.rankProject(variants, nodes: nodes, minimum: gap, objective: objective)
                ranking = scores.rows.map { row in
                    let suffix = objective == "volume" ? " mm³" : objective == "mass" ? " kg" : " bodies"
                    let value = (row["score"] as? Double).map { $0.formatted() + suffix }
                    let reason = (row["issues"] as? [String])?.first ?? "No result"
                    return (row["name"] as? String ?? "") + " · " + (value ?? reason)
                }
                guard let best = scores.best else { throw MCPFailure("No combination passed.") }
                changes = best.changes
             } else if action == "array" {
                guard let x = Double(pitchX), let y = Double(pitchY) else { throw MCPFailure("Enter X and Y in mm.") }
                let array = ComponentArray(bodies: arrayIDs.sorted(), name: instanceName, columns: Int(columns) ?? 0,
                                           rows: circular ? 1 : (Int(rows) ?? 0), columnMM: x, rowMM: y,
                                           centerMM: circular ? SIMD3(x,y,0) : nil)
                drilling[document.part.package.manifest.documentId] = try array.package(in: document.part)
            } else if action == "drill" { drilling = try await drilledPackages() }
            else if action == "rollback" { restoring = try service.prior(nodes) }
            else if action == "adopt", let path, let selected {
                adopting = try await ProjectArchive.adopting(selected, from: path, into: nodes)
            } else if let path {
                let (archive, packages) = try await ProjectArchive.read(path)
                guard archive.rootID == nodes.last?.id else { throw MCPFailure("Select a checkpoint for this assembly.") }
                restoring = packages
            } else if edits.isEmpty && !expressions.isEmpty {
                let options = expressions.components(separatedBy: "|")
                guard options.count <= 12 else { throw MCPFailure("Compare up to twelve alternatives at once.") }
                let variants = try options.map { text -> MacCadMCP.ProjectVariant in
                    let formula = try Self.formula(text, for: parameter, in: parameters)
                    return .init(name: text, changes: [.init(designID: shared ? nil : selected, parameter: parameter, formula: formula)])
                }
                if action == "regress" {
                    let result = try await service.regress(nodes, in: client.application,
                        change: variants[0].changes[0], minimumMM: gap)
                    ranking = result.trials.map { trial in
                        let message = trial.issues.first ?? "Passed · \(trial.changedBodies) changed bodies"
                        return "\(trial.value.formatted(.number.precision(.fractionLength(0...6)))) · \(message)"
                    }
                    guard let selected = result.selected else { throw MCPFailure("No tested edit passed.") }
                    changes = [selected]
                    ranking.append((result.targetPassed ? "Target passed" : "Suggested edit") + " · " + (selected.formula?.text ?? ""))
                } else if variants.count > 1 {
                    let scores = try await client.rankProject(variants, nodes: nodes, minimum: gap)
                    ranking = scores.rows.map { row in
                        let volume = (row["volumeMM3"] as? Double)?.formatted() ?? "—"
                        let state = row["ready"] as? Bool == true ? "\(volume) mm³" : ((row["issues"] as? [String])?.first ?? "No change")
                        return (row["name"] as? String ?? "") + " · " + state
                    }
                    guard let best = scores.best else { throw MCPFailure("No alternative passed.") }
                    changes = best.changes
                } else { changes = variants[0].changes }
            }
            let plan = try await service.preview(nodes, in: client.application, changes: changes,
                                                 restoring: restoring, adopting: adopting, drilling: drilling, minimumMM: gap, images: true)
            if let root = plan.impacts.last { frames = try await root.comparison.images() }
            try EngineeringProject.validate(plan.stamps, in: client.application)
            preview = plan
            if plan.ready { service.stage(plan) }
            message = plan.updates.isEmpty ? "No changes." : "\(plan.updates.count) documents affected. Save separately after applying."
        }
    }

    private func apply() {
        guard let preview else { return }
        do {
            _ = try service.apply(preview.id, root: document, in: client.application)
            reload()
            message = "Applied. Save a checkpoint or save each document. Re-export changed sheets."
        } catch { clear(); message = error.localizedDescription }
    }
}
