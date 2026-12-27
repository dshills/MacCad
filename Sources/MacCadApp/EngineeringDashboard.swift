import MacCadCore
import MacCadSketch
import SwiftUI

/// UI-39. A brief can change without rebuilding, and previews can change
/// geometry without advancing the revision. Check both before showing results.
struct EngineeringDashboard: Encodable {
    struct Stamp: Equatable {
        let evaluation: UUID
        let revision: UInt64
        init(_ part: PartEvaluation) {
            evaluation = part.evaluationID
            revision = part.package.manifest.revision
        }
    }
    enum State: String, Encodable { case pass, fail, review, stale, unchecked }
    struct Row: Encodable {
        let title, detail: String
        let state: State
        let tool: String
        init(_ title: String, _ detail: String, _ state: State, _ tool: String) {
            self.title = title
            self.detail = detail
            self.state = state
            self.tool = "maccad_" + tool
        }
    }
    struct Evidence: Equatable {
        let stamp: Stamp
        let body: CADID
        let digest: String
        let passed, mismatched, unchecked: Int
        init(_ part: PartEvaluation, body: CADID, source: DrawingVerification.Source, checks: [DrawingVerification.Check]) {
            stamp = Stamp(part)
            self.body = body
            digest = source.digest
            passed = checks.filter { $0.status == .pass }.count
            mismatched = checks.filter { $0.status == .mismatch }.count
            unchecked = checks.count - passed - mismatched + source.blankPages.count
        }
        func row(_ part: PartEvaluation) -> Row {
            let label = part.package.manifest.bodies.first { $0.id == body }?.name ?? "Removed body"
            guard stamp == Stamp(part) else {
                return Row("Drawing verification", "Recheck \(label). The last comparison was at revision \(stamp.revision).", .stale, "verify_drawing")
            }
            let status: State = mismatched > 0 ? .fail : passed == 0 || unchecked > 0 ? .review : .pass
            return Row("Drawing verification", "\(label) · \(passed) matched · \(mismatched) discrepancies · \(unchecked) unchecked callouts or blank pages. PDF \(digest.prefix(8)) at comparison.", status, "verify_drawing")
        }
    }
    let revision: UInt64
    let bodyCount: Int
    let massGrams: Double?
    let sizeMM: SIMD3<Double>?
    let rows: [Row]
    let state: State
    let drawingSHA256: String?
    let scope = "Active bodies including hidden parts. Static pose. Drawing evidence refers to the last compared PDF bytes in this session."

    @MainActor static func evaluate(_ doc: SceneDocument, interference: Bool) async throws -> Self {
        let part = doc.part, target = Stamp(part), manifest = part.package.manifest
        let evidence = doc.lastDrawingCheck
        let source = MacCadMCP.InspectionSource(part: part, details: [:]) {
            try Task.checkCancellation()
            guard Stamp(doc.part) == target, doc.lastDrawingCheck == evidence, doc.canReviewDesign else {
                throw MCPFailure("Finish editing and run the dashboard again on the current revision.")
            }
        }
        try source.validate()
        let issues = part.states.values.compactMap(\.message)
        let count = part.active.count
        var rows = [Row("Model rebuild", issues.first ?? "\(count) active bodies · \(manifest.features.count) features",
                        !issues.isEmpty ? .fail : count == 0 ? .unchecked : .pass, "design_brief")]
        let workshop = try await MacCadMCP.runDetached { WorkshopReport(part: part) }
        try source.validate()
        if manifest.workshop == nil || workshop.checks.isEmpty {
            rows.append(Row("Workshop brief", "Set a mass, cost, size or tooling target in My Workshop.", .unchecked, "set_design_brief"))
        } else {
            for check in workshop.checks {
                rows.append(Row(check.title, check.detail, State(rawValue: check.state.rawValue) ?? .review, "check_buildability"))
            }
        }
        if manifest.designRequirements != nil {
            do {
                let requirements = try MacCadMCP.requirements(.init(values: ["requirements":"saved"]), in: manifest)
                let report = try await requirements.evaluate(source, geometry: doc.geometry, requirePass: false, detail: .summary)
                let detail = report.failed.isEmpty ? "\(report.rows.count) saved checks evaluated." : report.failed.joined(separator: " · ")
                let status: State = !report.failed.isEmpty ? .fail : report.rows.isEmpty ? .unchecked : .pass
                rows.append(Row("Design checks", detail, status, "verify_design"))
            } catch {
                try source.validate()
                rows.append(Row("Design checks", error.localizedDescription, .review, "verify_design"))
            }
        } else {
            rows.append(Row("Design checks", "Add a saved requirement in Design Checks.", .unchecked, "set_requirements"))
        }
        if count > 1 {
            if interference {
                let scan = try await AssemblyInterference.survey(in: part, involving: Set(part.active.keys), motorFraction: nil, using: doc.geometry)
                let result = scan.report
                let status: State = !result.overlaps.isEmpty ? .fail : !result.isComplete || result.hasViolation ? .review : .pass
                let detail = "\(result.overlaps.count) overlaps · \(scan.probes) solid probes · \(result.isComplete ? "complete" : "incomplete") · static pose"
                rows.append(Row("Interference", detail, status, "check_assembly"))
            } else {
                rows.append(Row("Interference", "Run the static check to inspect the assembled solids.", .unchecked, "check_assembly"))
            }
        }
        rows.append(evidence?.row(part) ?? Row("Drawing verification", "Compare a PDF with one body in Verify Drawing.", .unchecked, "verify_drawing"))
        try source.validate()
        let state: State = rows.contains { $0.state == .fail } ? .fail : rows.allSatisfy { $0.state == .pass } ? .pass : .review
        return Self(revision: target.revision, bodyCount: count, massGrams: workshop.massGrams,
                    sizeMM: workshop.sizeMM, rows: rows, state: state, drawingSHA256: evidence?.digest)
    }
}

extension MacCadMCP {
    static var engineeringDashboardTool: Tool {
        tool("engineering_dashboard", "Inspect the current model, mass, envelope, workshop limits, saved checks and the last session drawing comparison. Set interference to true for a static all-body check. Stale and unchecked results require review.",
             ["revision": integer, "interference": boolean], requiring: ["revision"], readOnly: true)
    }

    func engineeringDashboard(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let report = try await EngineeringDashboard.evaluate(doc, interference: args.optional("interference") ?? false)
        try requireRevision(args, in: doc)
        guard let result = try json(report) as? Object else { throw MCPFailure("Could not encode dashboard.") }
        return result
    }
}

struct EngineeringDashboardSheet: View {
    typealias Dashboard = EngineeringDashboard
    @ObservedObject var document: SceneDocument
    let close: () -> Void
    @State private var loaded: (Request, Dashboard)?
    @State private var error: String?
    @State private var interference = false
    private struct Request: Equatable {
        let stamp: Dashboard.Stamp
        let evidence: Dashboard.Evidence?
        let interference: Bool
    }

    var body: some View {
        let request = Request(stamp: Dashboard.Stamp(document.part), evidence: document.lastDrawingCheck, interference: interference)
        VStack(spacing: 0) {
            HStack {
                Label("Engineering Dashboard", systemImage: "gauge.with.dots.needle.50percent")
                    .font(.title2.bold())
                Spacer()
                Text("Revision \(request.stamp.revision)").foregroundStyle(.secondary)
            }.padding(20)
            Divider()
            if let (target, report) = loaded, target == request {
                summary(report)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(report.rows.indices, id: \.self) { i in
                            line(report.rows[i])
                            Divider()
                        }
                    }.padding(.horizontal, 24)
                }
            } else if let error {
                Text(error).padding().frame(maxHeight: .infinity)
            } else {
                ProgressView("Checking revision \(request.stamp.revision)…").frame(maxHeight: .infinity)
            }
            Divider()
            HStack {
                if document.part.active.count > 1 {
                    Toggle("Include static interference", isOn: $interference)
                }
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }.padding(16)
        }
        .task(id: request) {
            error = nil
            loaded = nil
            do {
                let result = try await Dashboard.evaluate(document, interference: request.interference)
                try Task.checkCancellation()
                loaded = (request, result)
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func summary(_ report: Dashboard) -> some View {
        let mass = report.massGrams.map { String(format: "%.2f kg", $0 / 1000) } ?? "Unknown mass"
        let size = report.sizeMM.map { String(format: "%.1f × %.1f × %.1f mm", $0.x, $0.y, $0.z) } ?? "Unknown size"
        return HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                Text(document.part.package.manifest.workshop?.title ?? "Assembly").font(.headline)
                Text("\(report.bodyCount) bodies   ·   \(mass)   ·   \(size)").monospacedDigit()
            }
            Spacer()
            Text(report.state == .fail ? "Action needed" : report.state == .pass ? "Checks passed" : "Review needed")
                .font(.headline).foregroundStyle(tint(report.state))
        }.padding(20).background(tint(report.state).opacity(0.08))
    }

    private func tint(_ status: Dashboard.State) -> Color {
        switch status {
        case .pass: .teal
        case .fail: .red
        case .review, .stale: .orange
        case .unchecked: .secondary
        }
    }

    private func line(_ row: Dashboard.Row) -> some View {
        let symbols: [Dashboard.State: String] = [.pass: "checkmark.circle.fill", .fail: "xmark.circle.fill",
                 .stale: "clock.arrow.circlepath", .review: "exclamationmark.circle", .unchecked: "circle.dashed"]
        return HStack(spacing: 14) {
            Image(systemName: symbols[row.state] ?? "circle").font(.title3)
                .foregroundStyle(tint(row.state)).frame(width: 22)
            VStack(alignment: .leading, spacing: 3) {
                Text(row.title).font(.headline)
                Text(row.detail).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Text(row.state.rawValue.capitalized).font(.callout.bold()).foregroundStyle(tint(row.state))
        }.padding(.vertical, 11)
    }
}
