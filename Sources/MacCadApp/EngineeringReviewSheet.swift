import SwiftUI
import MacCadCore
import MacCadSketch

/// Only settled previews reach this view. Key the whole badge by the candidate so a new
/// dimension can never display the previous dimension's result, even while debouncing.
@MainActor struct LiveInterferenceBadge: View {
    let base, proposed: PartEvaluation
    let geometry: GeometryService
    @State private var change: InterferenceReview.Change?
    @State private var issue: String?
    @State private var show = false

    private var title: String {
        guard let change else { return issue == nil ? "Checking changed parts…" : "Check unavailable" }
        guard change.after.complete && change.before.complete else { return "Check incomplete" }
        if change.affected.isEmpty { return "Geometry unchanged" }
        if !change.added.isEmpty { return "\(change.added.count) new overlaps" }
        if !change.after.outstanding.isEmpty { return "\(change.after.outstanding.count) pairs to review" }
        if !change.resolved.isEmpty { return "\(change.resolved.count) overlaps resolved" }
        return change.after.findings.isEmpty ? "Changed parts clear" : "Only approved overlaps"
    }

    var body: some View {
        Button { show.toggle() } label: {
            let ok = change?.after.reviewed == true && change?.before.complete == true
            Label(title, systemImage: ok ? "checkmark.circle.fill" : "viewfinder.circle")
                .font(.callout.weight(.medium)).foregroundStyle(ok ? Color.mint : Color.orange)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.black.opacity(0.82), in: Capsule())
        }
        .buttonStyle(.plain).padding(8).help("Review the effect on changed bodies before applying")
        .popover(isPresented: $show) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                if let change {
                    Text("\(change.affected.count) changed bodies · \(change.before.findings.count) → \(change.after.findings.count) overlaps")
                    Text("Checks pairs involving changed solids, including hidden bodies. Open Engineering Review for the entire assembly.")
                        .foregroundStyle(.secondary)
                    let names = MacCadMCP.bodyRecords(in: proposed)
                    ForEach(change.after.findings.prefix(8)) { hit in
                        Text(hit.id.ids.map { names[$0]?.name ?? $0.description }.joined(separator: "  ×  "))
                        Text("\(StudySheet.number(hit.volume)) mm³ · \(hit.approved ? "Approved" : hit.needsReview ? "Recheck" : "Open")").font(.caption)
                    }
                    if change.after.findings.count > 8 { Text("Showing the first eight pairs.") }
                } else if let issue { Text(issue) }
            }.padding().frame(width: 345, alignment: .leading)
        }
        .task {
            do {
                try await Task.sleep(for: .milliseconds(70))
                let diff = try await InterferenceReview.compare(base, proposed, onlyAffected: true, using: geometry)
                if !Task.isCancelled { change = diff }
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }
}


@MainActor struct EngineeringReviewSheet: View {
    @ObservedObject var document: SceneDocument
    let client: MacCadMCP
    let close: () -> Void

    private typealias Pair = InterferenceDecision.Pair
    private struct Trial: Equatable { let name: String, value: Double }
    private struct Input: Equatable { let evaluation: UUID, revision: UInt64, trial: Trial? }
    private struct Detail: Equatable { let input: Input, selection: Pair? }
    @State private var report: InterferenceReview?
    @State private var difference: InterferenceReview.Change?
    @State private var selection: Pair?
    @State private var issue: String?
    @State private var sectionIssue: String?
    @State private var image: NSImage?
    @State private var intent = InterferenceDecision.Intent.pressFit
    @State private var reason = ""
    @State private var saving = false
    @State private var driver = ""
    @State private var linked = [Pair: [String]]()
    @State private var value = ""
    @State private var trial: Trial?
    @State private var search = ""

    private var part: PartEvaluation { document.part }
    private var input: Input { Input(evaluation: part.evaluationID, revision: part.package.manifest.revision, trial: trial) }
    private var arguments: MacCadMCP.Object {
        var args: MacCadMCP.Object = ["revision": part.package.manifest.revision]
        if let trial { args["variation"] = [["name": trial.name, "value": trial.value]] }
        return args
    }
    private var hit: InterferenceReview.Finding? { report?.findings.first { $0.id == selection } }
    private var approvals: [InterferenceDecision] { part.package.manifest.interferenceDecisions ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: 300)
                Divider()
                VStack(alignment: .leading, spacing: 10) {
                    if let issue { Text(issue).foregroundStyle(.orange).textSelection(.enabled) }
                    if let hit { detail(hit) }
                    else if let report {
                        Spacer()
                        VStack(spacing: 12) {
                            Image(systemName: report.complete ? "checkmark.circle" : "exclamationmark.triangle")
                                .font(.system(size: 46, weight: .light)).foregroundStyle(report.complete ? Color.mint : .orange)
                            Text(report.complete ? "No solid overlaps" : "Some pairs could not be verified").font(.title2)
                            Text("This pose includes hidden parts. Check running clearance and motion separately.")
                                .foregroundStyle(.secondary).multilineTextAlignment(.center)
                        }.frame(maxWidth: .infinity)
                        Spacer()
                    } else if issue == nil {
                        ProgressView("Checking assembled solids…").frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    if hit == nil { Spacer(minLength: 0) }
                }.padding(18).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if !approvals.isEmpty && trial == nil {
                    Menu("Revoke approval…") {
                        let names = document.bodyDisplayNames
                        ForEach(approvals, id: \.pair) { approval in
                            Button(approval.pair.ids.map { names.label(for: $0) }.joined(separator: " × ")) {
                                decide(approval.pair, approve: false)
                            }
                        }
                    }.fixedSize().disabled(saving)
                }
                Text("Approvals retain physical overlaps.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction).disabled(saving)
            }.padding(12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: input) { await load() }
        .task(id: Detail(input: input, selection: hit?.id)) { await inspect() }
    }

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "scope").font(.title).foregroundStyle(.mint)
            VStack(alignment: .leading, spacing: 3) {
                Text("Engineering Review").font(.title2.bold())
                if let trial { Text("Preview only · \(trial.name) = \(StudySheet.number(trial.value))").foregroundStyle(.orange) }
                else { Text("Assembled pose · \(part.active.count) bodies").foregroundStyle(.white.opacity(0.7)) }
            }
            Spacer()
            if let report {
                if !report.complete { Label("Incomplete", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                metric(report.outstanding.count, "Open")
                metric(report.findings.count - report.outstanding.count, "Approved")
                metric(report.probes, "Solid probes")
            }
        }.foregroundStyle(.white).padding(16)
            .background(LinearGradient(colors: [Color(red: 0.06, green: 0.12, blue: 0.20),
                                               Color(red: 0.09, green: 0.24, blue: 0.28)], startPoint: .leading, endPoint: .trailing))
    }

    private func metric(_ n: Int, _ label: String) -> some View {
        VStack(alignment: .trailing) {
            Text(n.formatted()).font(.title3.monospacedDigit().bold())
            Text(label).font(.caption).foregroundStyle(.white.opacity(0.7))
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 10) {
            let drivers = RepairSuggestions.drivers(in: part.package.manifest)
            if let current = drivers.first(where: { $0.name == driver }) ?? drivers.first {
                Text("Try a dimension").font(.headline)
                Picker("Parameter", selection: Binding(get: { current.name }, set: { driver = $0; value = "" })) {
                    ForEach(drivers) { item in
                        Text(item.name + ((hit.flatMap { linked[$0.id] } ?? []).contains(item.name) ? "  ·  linked" : "")).tag(item.name)
                    }
                }.labelsHidden().frame(maxWidth: .infinity)
                HStack {
                    let number = StudySheet.parseDecimal(value)
                    TextField(current.kind == .length ? "mm" : current.kind == .angle ? "degrees" : "value", text: $value)
                    Button("Compare") { if let number { trial = Trial(name: current.name, value: number) } }
                        .disabled(number?.isFinite != true || saving)
                    if trial != nil { Button("Reset") { trial = nil; value = "" } }
                }
                if let diff = difference, diff.before.complete && diff.after.complete {
                    Text("\(diff.affected.count) changed · \(diff.added.count) new · \(diff.resolved.count) resolved").font(.callout)
                }
                Divider()
            }
            if let report, !report.complete {
                Text("Unverified checks · \(report.issues.count)").foregroundStyle(.orange)
                if let first = report.issues.first { Text(String(describing: first)).font(.caption).lineLimit(3) }
            }
            TextField("Find a part", text: $search)
            let names = document.bodyDisplayNames
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(report?.findings ?? []) { item in
                        let labels = item.id.ids.map { names.label(for: $0) }
                        if search.isEmpty || labels.contains(where: { $0.localizedCaseInsensitiveContains(search) }) {
                            Button { selection = item.id } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(labels[0]).fontWeight(.semibold)
                                    Text(labels[1]).foregroundStyle(.secondary)
                                    HStack {
                                        Text(item.approved ? "Approved" : item.needsReview ? "Recheck" : "Open")
                                            .foregroundStyle(item.approved ? Color.secondary : .orange)
                                        Spacer()
                                        Text("\(StudySheet.number(item.volume)) mm³").monospacedDigit()
                                    }.font(.caption)
                                }.lineLimit(1).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                    .background(selection == item.id ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.07),
                                                in: RoundedRectangle(cornerRadius: 8))
                            }.buttonStyle(.plain).disabled(saving)
                        }
                    }
                }
            }
        }.padding(14)
    }

    @ViewBuilder private func detail(_ f: InterferenceReview.Finding) -> some View {
        HStack {
            Text(f.kind.rawValue.capitalized + " overlap").font(.title3.bold())
            Spacer()
            Text(f.fraction.formatted(.percent.precision(.fractionLength(0...3))) + " of smaller body")
        }
        RoundedRectangle(cornerRadius: 10).fill(Color(red: 0.055, green: 0.086, blue: 0.13)).frame(minHeight: 108)
            .overlay {
                if let image { Image(nsImage: image).resizable().scaledToFit() }
                else if let sectionIssue { Text(sectionIssue).foregroundStyle(.white).padding() }
                else { ProgressView("Preparing section…").colorScheme(.dark) }
            }.clipShape(RoundedRectangle(cornerRadius: 10))
        if let inputs = linked[f.id], !inputs.isEmpty {
            Label("Check " + inputs.prefix(3).joined(separator: ", ") + ". Compare a new value to verify the fit.",
                  systemImage: "point.3.connected.trianglepath.dotted").lineLimit(2).help(inputs.joined(separator: ", "))
        } else {
            Text(f.kind.advice).fixedSize(horizontal: false, vertical: true)
        }
        if let d = f.decision {
            Text("\(f.approved ? d.intent.label : "Previous approval needs review") · \(d.reason)")
                .font(.callout).foregroundStyle(.secondary).lineLimit(2).help(d.reason)
        }
        if trial == nil {
            HStack {
                Picker("Intent", selection: $intent) {
                    ForEach(InterferenceDecision.Intent.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                Button(f.approved ? "Update approval" : "Approve overlap") { decide(f.id, approve: true) }
                    .disabled(saving || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            TextField("Why is this overlap intentional?", text: $reason)
        } else { Text("Reset to review approvals on the saved geometry.").foregroundStyle(.secondary) }
    }

    private func load() async {
        report = nil; difference = nil; issue = nil
        do {
            let base = part
            let next: InterferenceReview
            if trial != nil {
                let source = try await client.variedInspection(.init(values: arguments), in: document)
                let diff = try await InterferenceReview.compare(base, source.part, onlyAffected: false, using: document.geometry)
                try source.validate()
                try Task.checkCancellation()
                difference = diff
                next = diff.after
            } else {
                next = try await InterferenceReview.inspect(base, using: document.geometry)
            }
            try Task.checkCancellation()
            let inputs = await MacCadMCP.upstreamDrivers(Array(next.findings.prefix(100)).map(\.id), in: base)
            try Task.checkCancellation()
            linked = inputs
            report = next
            selection = next.findings.first?.id
        } catch { if !Task.isCancelled { issue = error.localizedDescription } }
    }

    private func inspect() async {
        image = nil; sectionIssue = nil
        guard let hit else { return }
        if trial == nil, let preferred = linked[hit.id]?.first, value.isEmpty { driver = preferred }
        intent = hit.decision?.intent ?? .pressFit
        reason = hit.decision?.reason ?? ""
        do {
            var args = arguments
            args["bodyIDs"] = hit.id.ids.map(\.description)
            let (result, images) = try await client.inspectClearance(.init(values: args), in: document)
            try Task.checkCancellation()
            image = images.first.flatMap { NSImage(data: $0) }
            sectionIssue = result["imageUnavailable"] as? String ?? "Section unavailable at this scale."
        } catch { if !Task.isCancelled { sectionIssue = error.localizedDescription } }
    }

    private func decide(_ pair: Pair, approve: Bool) {
        guard !saving, trial == nil else { return }
        let source = part, category = intent, note = reason
        saving = true
        Task {
            defer { saving = false }
            do {
                let updated = try await InterferenceDecision.updating(pair, intent: approve ? category : nil,
                                                                       reason: note, in: source, using: document.geometry)
                guard source.evaluationID == part.evaluationID,
                      source.package.manifest.revision == part.package.manifest.revision else {
                    throw MCPFailure("The assembly changed. Refresh the review.")
                }
                try document.saveInterferenceDecisions(updated)
            } catch { issue = error.localizedDescription }
        }
    }
}
