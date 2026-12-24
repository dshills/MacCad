import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var interferenceDecisionTool: Tool {
        tool("set_interference", "Record why a measured overlap is intentional in the current assembled pose, or revoke that decision. The approval is tied to the measured geometry. Does not suppress physical failures. Undoable. Save the document to persist.",
             ["revision": integer, "bodyIDs": array(string, min: 2, max: 2, unique: true),
              "action": choice(["approve", "revoke"]), "intent": choice(InterferenceDecision.Intent.self), "reason": string],
             requiring: ["revision", "bodyIDs", "action"])
    }

    func setInterference(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let ids: [CADID] = try args.required("bodyIDs"), action: String = try args.required("action")
        let intent = try args.choice("intent", as: InterferenceDecision.Intent.self)
        let reason: String = try args.optional("reason") ?? ""
        guard ids.count == 2, ids[0] != ids[1],
              action == "approve" ? intent != nil && !reason.isEmpty : action == "revoke" && !args.hasAny(["intent","reason"]) else {
            throw MCPFailure("Approve a pair with intent and reason, or revoke using the pair alone.")
        }
        let source = try await inspectionSource(args, in: doc)
        let decisions = try await InterferenceDecision.updating(.init(ids[0], ids[1]), intent: intent, reason: reason,
                                                                in: source.part, using: doc.geometry)
        try source.validate()
        try doc.saveInterferenceDecisions(decisions)
        return ["revision": doc.part.package.manifest.revision, "approvalCount": decisions.count, "approved": intent != nil]
    }

    static var engineeringReviewTool: Tool {
        inspectTool("engineering_review", """
        Review physical interference, prior approvals, suggested corrections and optional manufacturing checks. Use a ready plan, study, configuration or variation to compare with the current document. affectedOnly limits both collision scans to pairs touching changed solids. Without a comparison, select bodyIDs or inspect the whole assembly. Use offset and limit to page findings. includeDrivers traces editable parameters upstream of each pair (default on for full scans, off for affectedOnly). motorFraction checks one saved drive pose, never inheriting static approvals. Supply process for a full model manufacturing review and includeStacks to resolve all saved tolerance stacks. Both return before and after measurements for comparisons. No mutation. Only physicalClear with complete and scope all means the whole pose is clear.
        """, ["bodyIDs":uniqueStrings, "motorFraction":range(0...1), "affectedOnly":boolean,
              "includeDrivers":boolean, "includeStacks":boolean, "offset":integer, "limit":intRange(1...100), "process":choice(ManufacturingChecks.Process.self)],
              requiring:["revision"])
    }

    static func approvalObject(_ d: InterferenceDecision) -> Object {
        ["bodyIDs": d.pair.ids.map(\.description), "intent": d.intent.rawValue, "reason":d.reason, "approvedVolumeMM3":d.volume]
    }

    func engineeringReview(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let source = try await variedInspection(args, in: doc)
        let comparison = args.hasAny(["variation","planId","studyID","configurationID"])
        let affected: Bool = try args.optional("affectedOnly") ?? false
        let requested: [CADID]? = try args.optional("bodyIDs")
        let fraction: Double? = try args.optional("motorFraction")
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 25
        let stacks: Bool = try args.optional("includeStacks") ?? false
        guard offset >= 0, (1...100).contains(limit), comparison ? requested == nil && fraction == nil : !affected,
              fraction == nil || (!args.has("process") && !stacks) else {
            throw MCPFailure("Use affectedOnly for comparisons. Select bodies or drive position only for the current model. Manufacturing checks use the saved position.")
        }
        let part = source.part, base = doc.part
        var result = source.details
        let report: InterferenceReview
        var prior = [InterferenceDecision.Pair:InterferenceReview.Finding]()
        let start = ContinuousClock.now
        if comparison {
            let diff = try await InterferenceReview.compare(base, part, onlyAffected: affected, using: doc.geometry)
            try source.validate()
            report = diff.after
            prior = Dictionary(uniqueKeysWithValues: diff.before.findings.map { ($0.id,$0) })
            result["affectedBodyIDs"] = diff.affected.sorted().map(\.description)
            result["before"] = Self.reviewSummary(diff.before)
            result["comparisonComplete"] = report.complete && diff.before.complete
            if diff.before.complete && report.complete {
                result["added"] = diff.added.map { $0.id.ids.map(\.description) }
                result["resolved"] = diff.resolved.map { $0.id.ids.map(\.description) }
            }
        } else {
            report = try await InterferenceReview.inspect(part, ids: requested.map(Set.init), motorFraction: fraction, using: doc.geometry)
        }
        try source.validate()
        let elapsed = start.duration(to: .now).components
        result["collisionMilliseconds"] = Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15
        result.merge(Self.reviewSummary(report)) { _, v in v }
        result["scope"] = affected ? "affected" : requested == nil ? "all" : "selected"
        result["motorFraction"] = fraction
        result["bodyIDs"] = requested?.map(\.description)
        result["offset"] = offset
        result["approvals"] = (part.package.manifest.interferenceDecisions ?? []).map(Self.approvalObject)
        let names = Self.bodyRecords(in: part)
        let page = report.findings.dropFirst(offset).prefix(limit)
        if offset < report.findings.count && page.count < report.findings.count - offset { result["nextOffset"] = offset + page.count }
        let trace: Bool = try args.optional("includeDrivers") ?? !affected
        let inputs = trace ? await Self.upstreamDrivers(page.map(\.id), in: part) : [:]
        result["findings"] = page.map { f -> Object in
            let ids = f.id.ids
            var row: Object = ["bodyIDs":ids.map(\.description), "names":ids.map { names[$0]?.name ?? $0.description },
                               "volumeMM3":f.volume, "fractionOfSmaller":f.fraction, "classification":f.kind.rawValue,
                               "disposition":f.approved ? "approved" : f.needsReview ? "recheck" : "open",
                               "suggestion": f.kind.advice]
            if trace { row["drivers"] = inputs[f.id] ?? [] }
            row["beforeVolumeMM3"] = prior[f.id]?.volume
            row["decision"] = f.decision.map(Self.approvalObject)
            var inspection = args.values.filter { Self.inspectionFields[$0.key] != nil || $0.key == "motorFraction" || $0.key == "document" }
            inspection["bodyIDs"] = ids.map(\.description)
            row["inspectClearance"] = inspection
            if fraction == nil, let move = Self.separation(for: f.id, in: part) {
                row["trialSeparation"] = ["body":f.id.first.description, "translationMM":[move.x,move.y,move.z],
                                          "scope":"Bounds for this pair only. Preview and recheck other bodies and joints."]
            }
            return row
        }
        if let process = try args.choice("process", as: ManufacturingChecks.Process.self) {
            let manufacturing = try await ManufacturingChecks.evaluate(part, settings: .defaults(for: process), using: doc.geometry)
            result["manufacturing"] = manufacturingReport(manufacturing)
            if comparison {
                try source.validate()
                let original = try await ManufacturingChecks.evaluate(base, settings: .defaults(for: process), using: doc.geometry)
                result["beforeManufacturing"] = manufacturingReport(original)
            }
        }
        if stacks {
            result["stacks"] = try await Self.reviewStacks(part, using: doc.geometry)
            if comparison {
                try source.validate()
                result["beforeStacks"] = try await Self.reviewStacks(base, using: doc.geometry)
            }
        }
        result["adjustableParameters"] = RepairSuggestions.drivers(in: part.package.manifest).map(\.name)
        try source.validate()
        return result
    }

    /// Follow the actual feature graph. This narrows a repair search without guessing
    /// whether a larger value increases or decreases clearance.
    static func upstreamDrivers(_ pairs: [InterferenceDecision.Pair], in part: PartEvaluation) async -> [InterferenceDecision.Pair: [String]] {
        guard !pairs.isEmpty else { return [:] }
        let options = RepairSuggestions.drivers(in: part.package.manifest).map(\.name)
        guard !options.isEmpty else { return [:] }
        return await Task.detached {
            let graph = DependencyGraph(part)
            var byBody = [CADID: Set<DependencyNode.ID>]()
            for id in Set(pairs.flatMap(\.ids)) {
                let inputs = graph.trace(from: .body(id), in: .inputs).entries
                byBody[id] = Set(inputs.lazy.filter { $0.node.kind == .parameter }.map(\.id))
            }
            var result = [InterferenceDecision.Pair: [String]]()
            for pair in pairs {
                let inputs = (byBody[pair.first] ?? []).union(byBody[pair.second] ?? [])
                result[pair] = options.filter { inputs.contains(graph.parameter(named: $0)) }
            }
            return result
        }.value
    }

    static func reviewStacks(_ part: PartEvaluation, using geometry: GeometryService) async throws -> [Object] {
        var rows = [Object]()
        for (name, study) in (part.package.manifest.toleranceStudies ?? [:]).sorted(by: { $0.key < $1.key }) {
            try Task.checkCancellation()
            var row: Object = ["name": name]
            do {
                let r = try await StackAnalysis.resolve(study, in: part, using: geometry)
                row["worstCasePass"] = r.worstCasePass
                row["worstCaseMM"] = [r.worstCaseMM.x, r.worstCaseMM.y]
                row["nominalMM"] = r.nominalMM
                row["simulatedYieldPercent"] = r.simulatedYieldPercent
                row["centerCorrectionMM"] = r.centerCorrectionMM
                row["toleranceScale"] = r.toleranceScale
            } catch is CancellationError { throw CancellationError() }
            catch { row["unverified"] = error.localizedDescription }
            rows.append(row)
        }
        return rows
    }

    static func reviewSummary(_ report: InterferenceReview) -> Object {
        ["complete":report.complete, "physicalClear":report.complete && report.findings.isEmpty, "reviewed":report.reviewed,
         "overlapCount":report.findings.count, "openCount":report.outstanding.count,
         "solidProbes":report.probes, "issues":report.issues.map(assemblyIssue)]
    }

    /// Shortest single-axis translation separating the two bounding boxes with 0.01 mm to spare.
    nonisolated static func separation(for pair: InterferenceDecision.Pair, in part: PartEvaluation) -> SIMD3<Double>? {
        guard let a = part.active[pair.first].flatMap(part.assembledBody)?.scene.properties,
              let b = part.active[pair.second].flatMap(part.assembledBody)?.scene.properties else { return nil }
        var best: SIMD3<Double>?
        for axis in 0..<3 {
            for step in [b.minimum[axis] - a.maximum[axis] - 0.01, b.maximum[axis] - a.minimum[axis] + 0.01] {
                if best == nil || abs(step) < simd_length(best ?? .zero) {
                    var move = SIMD3<Double>.zero
                    move[axis] = step
                    best = move
                }
            }
        }
        return best
    }
}
