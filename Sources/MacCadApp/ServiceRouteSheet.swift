import SwiftUI
import MacCadCore
import MacCadSketch

/// An authored service path is a read-only inspection of one assembled evaluation.
@MainActor
struct ServiceRouteSheet: View {
    @ObservedObject var document: SceneDocument
    private let checksOnOpen: Bool
    @Environment(\.dismiss) private var dismiss

    private struct Move: Identifiable, Equatable {
        let id = UUID()
        var bodies: [CADID]
        var axis = RemovalPlanner.Direction.up
        var exits = true
        var distance = "10"
    }
    @State private var moves = [Move]()
    @State private var margin = "2"
    @State private var plan: RemovalPlanner.Plan?
    @State private var image: NSImage?
    @State private var page = 1
    @State private var issue: String?
    @State private var running = false
    @State private var job: Task<Void, Never>?

    init(document: SceneDocument, initial: [CADID], suggested: [RemovalPlanner.Pull] = []) {
        self.document = document
        let seed = suggested.last?.bodies == initial ? suggested : []
        checksOnOpen = !seed.isEmpty
        _moves = State(initialValue: seed.isEmpty ? [Move(bodies: initial)] : seed.map {
            Move(bodies: $0.bodies, axis: $0.direction, exits: $0.exits, distance: String($0.distance))
        })
    }

    private var bodies: [BodyRecord] {
        document.part.package.manifest.bodies.filter { document.part.active[$0.id] != nil }
    }
    private var groups: [ExplodedViewLayout.Group] {
        document.part.package.manifest.explodedView?.groups ?? []
    }
    private func name(_ ids: [CADID]) -> String {
        if let group = groups.first(where: { $0.bodyIDs == ids }) { return group.name }
        if ids.count > 1 { return "\(ids.count) bodies" }
        return bodies.first(where: { $0.id == ids.first })?.name ?? "Choose parts"
    }
    private var pages: Int { ((plan?.serviceSteps?.count ?? 0) + 2) / 3 }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label("Service Route", systemImage: "wrench.and.screwdriver").font(.title2.bold())
                Spacer()
                Text("Exit margin")
                TextField("mm", text: $margin).frame(width: 56).textFieldStyle(.roundedBorder)
                Text("mm").foregroundStyle(.secondary)
            }.padding(16)
            Divider()
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Move one part or rigid group at a time. Use Move to change direction, then Exit to set the group aside.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    ScrollView {
                        VStack(spacing: 9) {
                            ForEach(Array(moves.enumerated()), id: \.element.id) { index, move in
                                row(index, move)
                            }
                        }
                    }
                    HStack {
                        Button("Add move", systemImage: "plus") {
                            guard let last = moves.last else { return }
                            moves.append(Move(bodies: last.exits ? [] : last.bodies))
                        }.disabled(moves.count >= 9)
                        Spacer()
                        if running {
                            Button("Cancel") { invalidate() }
                        } else {
                            Button("Check route") { check() }.buttonStyle(.borderedProminent)
                                .keyboardShortcut(.defaultAction)
                        }
                    }
                }.padding(16).frame(width: 355)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    ZStack {
                        Color(red: 0.025, green: 0.055, blue: 0.095)
                        if let image {
                            Image(nsImage: image).resizable().scaledToFit()
                        } else if running {
                            ProgressView("Checking service access…").colorScheme(.dark)
                        } else {
                            VStack(spacing: 12) {
                                Image(systemName: "cube.transparent").font(.system(size: 42)).foregroundStyle(.cyan)
                                Text("Removal and installation").font(.headline)
                                Text("Check the entire path against the other parts, including hidden bodies.")
                                    .multilineTextAlignment(.center).frame(maxWidth: 275)
                            }.foregroundStyle(.white)
                        }
                    }.clipShape(RoundedRectangle(cornerRadius: 12))
                    if let issue { Text(issue).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                    if let plan { result(plan) }
                    Text("Contact is allowed. Check internal fits, joint release, tool access and space outside the model separately.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(16)
            }
            Divider()
            HStack {
                if pages > 1 {
                    Button("Previous") { show(page - 1) }.disabled(page <= 1 || running)
                    Text("\(page) / \(pages)").monospacedDigit()
                    Button("Next") { show(page + 1) }.disabled(page >= pages || running)
                }
                Spacer()
                if let plan, plan.status == .clear {
                    Button("Export Installation…", systemImage: "film") {
                        document.chooseMovie(installation: plan.steps)
                    }.disabled(!document.canExportMovie)
                }
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(14)
        }
        .frame(minWidth: 800, idealWidth: 950, minHeight: 520, idealHeight: 635)
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear { if checksOnOpen { check() } }
        .onChange(of: moves) { invalidate() }
        .onChange(of: margin) { invalidate() }
        .onChange(of: document.part.evaluationID) { invalidate() }
        .onDisappear { invalidate() }
    }

    @ViewBuilder private func row(_ index: Int, _ move: Move) -> some View {
        let binding = Binding(
            get: { moves.first { $0.id == move.id } ?? move },
            set: { value in
                if let i = moves.firstIndex(where: { $0.id == move.id }) { moves[i] = value }
            })
        VStack(spacing: 8) {
            HStack {
                Text("\(index + 1)").bold().monospacedDigit().frame(width: 22)
                RouteParts(ids: binding.bodies, name: name(move.bodies), bodies: bodies, groups: groups)
                Spacer()
                Button("Earlier", systemImage: "arrow.up") { moves.swapAt(index - 1, index) }
                    .labelStyle(.iconOnly).disabled(index == 0)
                Button("Delete", systemImage: "trash") { moves.remove(at: index) }
                    .labelStyle(.iconOnly).disabled(moves.count == 1)
            }
            HStack {
                Picker("Axis", selection: binding.axis) {
                    ForEach(RemovalPlanner.Direction.allCases, id: \.self) { axis in
                        Text(axis.rawValue.uppercased()).tag(axis)
                    }
                }.labelsHidden().frame(width: 62)
                Picker("Travel", selection: binding.exits) {
                    Text("Move").tag(false)
                    Text("Exit").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 120)
                if !move.exits {
                    TextField("mm", text: binding.distance).textFieldStyle(.roundedBorder)
                    Text("mm").foregroundStyle(.secondary)
                } else { Spacer() }
            }
        }.padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    @ViewBuilder private func result(_ plan: RemovalPlanner.Plan) -> some View {
        if plan.status == .clear {
            Label("Verified · install in this order", systemImage: "checkmark.circle.fill")
                .font(.headline).foregroundStyle(.green)
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(plan.steps.reversed().enumerated()), id: \.offset) { i, step in
                        let direction = step.direction.rawValue
                        let sign = direction.hasPrefix("+") ? "−" : "+"
                        Text("\(i + 1). \(name(step.bodies))  ·  \(sign)\(direction.suffix(1).uppercased())  \(StudySheet.number(step.distance)) mm")
                            .monospacedDigit().frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: 100)
        } else if let steps = plan.serviceSteps, let stop = steps.last {
            Label("Move \(steps.count) · \(plan.status.rawValue.capitalized)", systemImage: "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(.orange)
            if let trace = plan.serviceStop {
                if trace.hitBy == 0 {
                    Text("This group overlaps another part at the start of the move.")
                } else if let low = trace.clearThrough, let high = trace.hitBy {
                    let lower = String(format: "%.3f", (low * 1000).rounded(.down) / 1000)
                    let upper = String(format: "%.3f", (high * 1000).rounded(.up) / 1000)
                    let precision = trace.localized(within: RemovalPlanner.serviceResolutionMM)
                        ? "0.01 mm check" : "coarse bounds"
                    Text("Clear through \(lower) mm · blocked by \(upper) mm (\(precision))").monospacedDigit()
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(bodies.filter { stop.blocked.contains($0.id) || stop.unknown.contains($0.id) }) { body in
                        let earliest = plan.serviceStop?.lastProbe.blocked.contains(body.id) == true
                        let reason = earliest ? "Blocks by upper bound" : stop.blocked.contains(body.id) ? "Blocks route" : "Unverified"
                        Text("\(reason) · \(body.name)\(body.visible ? "" : " (hidden)")").frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }.frame(maxHeight: 78)
            Text(stop.blocked.isEmpty ? "The sweep could not be proved clear." : "Move the obstruction first or change direction before reaching it.")
                .font(.callout)
        }
    }

    private func invalidate() {
        job?.cancel()
        job = nil
        plan = nil
        page = 1
        running = false
        issue = nil
        image = nil
    }

    private func check() {
        invalidate()
        guard let target = moves.last?.bodies, let offset = StudySheet.parseDecimal(margin) else {
            issue = "Enter the exit margin in mm."
            return
        }
        let steps = moves.map { move in
            RemovalPlanner.ServiceStep(bodyIDs: move.bodies, direction: move.axis,
                                       distanceMM: move.exits ? nil : StudySheet.parseDecimal(move.distance) ?? -1)
        }
        let part = document.part
        running = true
        job = Task {
            do {
                let result = try await RemovalPlanner.service(in: part, target: target, steps: steps,
                                                             offset: offset, using: document.geometry)
                try Task.checkCancellation()
                guard part.evaluationID == document.part.evaluationID else { return }
                plan = result
                show(result.status == .clear ? 1 : pages)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription; running = false }
            }
        }
    }

    private func show(_ number: Int) {
        guard let plan else { return }
        page = number
        running = true
        image = nil
        issue = nil
        job = Task {
            do {
                let data = try await MacCadMCP.removalSheet(plan, in: document.part, page: number, camera: document.camera)
                try Task.checkCancellation()
                image = NSImage(data: data)
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
            if !Task.isCancelled { running = false }
        }
    }
}

private struct RouteParts: View {
    @Binding var ids: [CADID]
    let name: String
    let bodies: [BodyRecord]
    let groups: [ExplodedViewLayout.Group]
    @State private var picking = false
    @State private var query = ""

    var body: some View {
        Button { query = ""; picking = true } label: {
            Text(name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        }.popover(isPresented: $picking) {
            VStack(alignment: .leading, spacing: 10) {
                TextField("Find parts or groups", text: $query).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading) {
                        ForEach(groups.filter { matches($0.name) }) { group in
                            Button("\(group.name)  ·  \(group.bodyIDs.count) parts") { ids = group.bodyIDs }
                        }
                        Divider()
                        ForEach(bodies.filter { matches($0.name) }) { part in
                            Toggle(part.name, isOn: Binding(
                                get: { ids.contains(part.id) },
                                set: { include in
                                    if include { ids.append(part.id) } else { ids.removeAll { $0 == part.id } }
                                }))
                        }
                    }
                }
                HStack {
                    Button("Clear") { ids = [] }
                    Spacer()
                    Button("Use \(ids.count) selected") { picking = false }.disabled(ids.isEmpty)
                }
            }.padding(14).frame(width: 290, height: 350)
        }
    }
    private func matches(_ name: String) -> Bool { query.isEmpty || name.localizedCaseInsensitiveContains(query) }
}
