import MacCadCore
import MacCadSketch
import SwiftUI

struct ClearanceGroups: Equatable {
    enum Group { case a, b }

    private(set) var membership: [CADID: Group] = [:]
    var minimumText = "0"

    mutating func assign(_ ids: [CADID], to group: Group?) {
        for id in ids { membership[id] = group }
    }

    var countA: Int { membership.values.filter { $0 == .a }.count }
    var countB: Int { membership.count - countA }
    var pairCount: Int {
        let a = countA, b = countB
        return b == 0 ? a * (a - 1) / 2 : a * b
    }

    func check(part: PartEvaluation, geometry: GeometryService) async throws -> ClearanceReport {
        let active = part.bodies.map(\.id)
        let first = active.filter { membership[$0] == .a }
        let second = active.filter { membership[$0] == .b }
        guard first.count + second.count == membership.count else { throw ClearanceReport.InputError.groups }
        let minimum = try Dimensions.length(minimumText, unit: part.package.manifest.displayLengthUnit)
        return try await ClearanceReport.check(first, against: second.isEmpty ? nil : second,
                                               minimum: minimum, part: part, geometry: geometry)
    }
}

struct GroupClearanceButton: View {
    @ObservedObject var document: SceneDocument
    @State private var showing = false
    @State private var groups = ClearanceGroups()
    @State private var report: ClearanceReport?
    @State private var request: UUID?
    @State private var error: String?
    @State private var search = ""
    @State private var issuesOnly = false

    var body: some View {
        Button("Check Groups…", systemImage: "square.stack.3d.up") { showing = true }
            .disabled(document.isWorking || document.part.active.count < 2)
            .sheet(isPresented: $showing) {
                panel
                    .onChange(of: groups) { _, _ in resetReport() }
                    .task(id: request) { await runCheck() }
                    .onDisappear { request = nil }
            }
    }

    private func resetReport() {
        request = nil
        error = nil
        report = nil
        issuesOnly = false
    }

    private func runCheck() async {
        guard let request else { return }
        let snapshot = document.part
        defer { if request == self.request { self.request = nil } }
        do {
            let result = try await groups.check(part: snapshot, geometry: document.geometry)
            guard !Task.isCancelled, request == self.request, snapshot.evaluationID == document.part.evaluationID else { return }
            report = result
        } catch {
            if !Task.isCancelled && request == self.request { self.error = error.localizedDescription }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Group Clearance").font(.title2.bold()).accessibilityAddTraits(.isHeader)
            Text("Compare every body in A with every body in B. Leave B empty to compare pairs within A.")
            Divider()
            HStack(spacing: 16) {
                selection.frame(width: 315).disabled(request != nil)
                Divider()
                results.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            Divider()
            HStack {
                Text("Minimum gap (\(document.unit.rawValue))")
                TextField("Minimum gap", text: $groups.minimumText).labelsHidden().frame(width: 82)
                    .disabled(request != nil)
                Text("\(groups.pairCount) pairs").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if request != nil {
                    Button("Stop") { request = nil }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Close") { showing = false }.keyboardShortcut(.cancelAction)
                    Button("Check Pairs") { resetReport(); request = UUID() }
                        .disabled(!(1...ClearanceReport.limit).contains(groups.pairCount) || document.isWorking)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }.padding(20).frame(width: 810, height: 550)
    }

    private var selection: some View {
        let names = document.bodyDisplayNames
        let matches = document.part.bodies.map(\.id).filter {
            search.isEmpty || names.label(for: $0).localizedCaseInsensitiveContains(search)
        }
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("A · \(groups.countA)     B · \(groups.countB)").font(.headline).monospacedDigit()
                Spacer()
                Button("Clear Groups") { groups.assign(Array(groups.membership.keys), to: nil) }
                    .disabled(groups.membership.isEmpty)
            }
            TextField("Filter bodies", text: $search).textFieldStyle(.roundedBorder)
            HStack {
                Text("\(matches.count) shown").foregroundStyle(.secondary)
                Spacer()
                Button("Assign to A") { groups.assign(matches, to: .a) }
                Button("Assign to B") { groups.assign(matches, to: .b) }
            }.controlSize(.small).disabled(matches.isEmpty)
            List(matches, id: \.self) { id in
                let label = names.label(for: id, includingVisibility: true)
                HStack {
                    Text(label).lineLimit(1).help(label)
                    Spacer()
                    Picker(label, selection: Binding(get: { groups.membership[id] }, set: { groups.assign([id], to: $0) })) {
                        Text("–").tag(nil as ClearanceGroups.Group?)
                        Text("A").tag(Optional(ClearanceGroups.Group.a))
                        Text("B").tag(Optional(ClearanceGroups.Group.b))
                    }.pickerStyle(.segmented).labelsHidden().frame(width: 105)
                }
            }.listStyle(.bordered)
        }
    }

    @ViewBuilder private var results: some View {
        if request != nil {
            ProgressView("Measuring \(groups.pairCount) pairs…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let report {
            let names = document.bodyDisplayNames
            let rows = report.pairs.filter { !issuesOnly || $0.status != .clear }
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label("\(report.pairs.count - report.issueCount) of \(report.pairs.count) clear",
                          systemImage: report.issueCount > 0 ? "exclamationmark.triangle" : "checkmark.circle")
                        .font(.headline)
                    Spacer()
                    Toggle("Issues only", isOn: $issuesOnly).disabled(report.issueCount == 0)
                }
                Text("Closest first. Select a pair to inspect it in the viewport.").foregroundStyle(.secondary)
                List(rows.indices, id: \.self) { index in
                    let pair = rows[index]
                    Button {
                        document.inspectClearancePair(pair)
                        showing = false
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(names.label(for: pair.first, includingVisibility: true))
                                Text(names.label(for: pair.second, includingVisibility: true)).foregroundStyle(.secondary)
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 3) {
                                status(pair.status).font(.callout.weight(.medium))
                                    .foregroundStyle(pair.status == .clear ? Color.secondary : Color.orange)
                                Text(pair.status == .overlap
                                     ? document.unit.formatVolume(pair.reading.overlapVolume, fractionDigits: 6)
                                     : document.unit.formatLength(pair.reading.distance)).monospacedDigit()
                            }
                            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                        }.padding(.vertical, 3).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }.listStyle(.bordered)
            }
        } else if let error {
            Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
        } else if groups.pairCount > ClearanceReport.limit {
            ContentUnavailableView("Too many pairs", systemImage: "square.stack.3d.up",
                                   description: Text("Choose smaller groups to check up to \(ClearanceReport.limit) pairs at a time."))
        } else {
            ContentUnavailableView("Check assembled bodies", systemImage: "ruler",
                                   description: Text("Assign the filtered bodies to A or B, then choose Check Pairs. Contact and overlap always count as issues."))
        }
    }

    private func status(_ status: ClearanceReport.Status) -> Text {
        switch status {
        case .overlap: Text("Overlap")
        case .contact: Text("Contact")
        case .belowMinimum: Text("Below minimum")
        case .clear: Text("Clear")
        }
    }
}
