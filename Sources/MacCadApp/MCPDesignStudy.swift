import Foundation
import MacCadCore
import MacCadSketch
import simd

/// A bounded experiment against one committed revision. Retain measurements,
/// never an array of evaluations or a candidate that could bypass preview.
@MainActor final class DesignStudy {
    typealias Object = MacCadMCP.Object
    struct Axis: Codable {
        let name: String
        let values: [Double]
    }
    enum Metric: String, CaseIterable, Codable {
        case volumeMM3, massGrams, widthMM, depthMM, heightMM, gapMM
    }
    struct Constraint: Codable {
        let metric: Metric
        let minimum: Double?
        let maximum: Double?
    }
    enum Direction: String, Codable { case minimize, maximize, target }

    let id = UUID()
    let revision: UInt64
    private let evaluation: UUID
    private let axes: [Axis]
    private let grid: [[Double]]
    private let bodyIDs: [CADID]?
    private let pair: [CADID]?
    private let objective: Metric
    private let direction: Direction
    private let target: Double?
    private let constraints: [Constraint]
    private(set) var task: Task<Void, Never>?
    private var state = "running"
    private var baseline: Object?
    private var rows: [Object] = []
    private var ranking: [(index: Int, score: Double)] = []

    init(_ args: MacCadMCP.Arguments, part: PartEvaluation) throws {
        let m = part.package.manifest
        revision = m.revision
        evaluation = part.evaluationID
        axes = try args.required("axes")
        guard (1...3).contains(axes.count), Set(axes.map(\.name)).count == axes.count else {
            throw MCPFailure("Choose one to three distinct named parameters.")
        }
        var values: [[Double]] = [[]]
        for axis in axes {
            guard let definition = m.parameters?.first(where: { $0.name == axis.name }) else {
                throw MCPFailure("Read list_parameters and choose an existing dimension.")
            }
            guard !m.isParameterLocked(axis.name), try definition.formula.references().isEmpty else {
                throw MCPFailure("“\(axis.name)” is locked or linked. Vary its unlocked driving parameter instead.")
            }
            guard !axis.values.isEmpty, axis.values.count <= 32 / values.count,
                  Set(axis.values).count == axis.values.count, axis.values.allSatisfy(\.isFinite) else {
                throw MCPFailure("Use distinct finite values and 1–32 combinations across all axes.")
            }
            values = values.flatMap { row in axis.values.map { row + [$0] } }
        }
        grid = values
        bodyIDs = try args.optional("bodyIDs")
        pair = try args.optional("clearancePair")
        objective = try args.required("objective")
        direction = try args.optional("direction") ?? .minimize
        target = try args.optional("target")
        constraints = try args.optional("constraints") ?? []
        guard (direction == .target) == (target != nil), target?.isFinite != false else {
            throw MCPFailure("Supply a finite target only with direction target.")
        }
        guard constraints.count <= 6, Set(constraints.map(\.metric)).count == constraints.count else {
            throw MCPFailure("Use at most one interval per metric.")
        }
        for check in constraints {
            guard check.minimum != nil || check.maximum != nil,
                  (check.minimum ?? -.infinity) <= (check.maximum ?? .infinity) else {
                throw MCPFailure("Supply an ordered minimum or maximum for \(check.metric.rawValue).")
            }
        }
        let active = Set(part.assembledBodies.map(\.id))
        if let bodyIDs {
            guard !bodyIDs.isEmpty, Set(bodyIDs).count == bodyIDs.count, Set(bodyIDs).isSubset(of: active) else {
                throw MCPFailure("Choose distinct assembled bodies to measure.")
            }
        } else if part.visibleAssembledBodies.isEmpty { throw MCPFailure("Show a body or supply bodyIDs.") }
        if let pair {
            guard pair.count == 2, pair[0] != pair[1], Set(pair).isSubset(of: active) else {
                throw MCPFailure("Choose two distinct assembled bodies for clearancePair.")
            }
        } else if objective == .gapMM || constraints.contains(where: { $0.metric == .gapMM }) {
            throw MCPFailure("Supply clearancePair to measure gapMM.")
        }
        guard part.rebuildIssues.isEmpty else { throw MCPFailure("Repair the current rebuild before comparing alternatives.") }
    }

    private func current(_ part: PartEvaluation) -> Bool {
        part.evaluationID == evaluation && part.package.manifest.revision == revision
    }

    private func parameters(_ base: PartManifest, at index: Int) throws -> PartManifest {
        var proposed = base
        let input = Dictionary(uniqueKeysWithValues: zip(axes.map(\.name), grid[index]))
        let prior = try base.parameterValues()
        let definitions = try (base.parameters ?? []).map { p -> DocumentParameter in
            guard let value = input[p.name] else { return p }
            guard let before = prior[p.name]?.value else { throw MCPFailure("Resolve \(p.name) first.") }
            let requested = p.kind == .angle ? value * (.pi / 180) : value
            let formula = try p.formula.adjusted(from: before, to: requested, as: p.kind)
            return DocumentParameter(name: p.name, kind: p.kind, formula: formula)
        }
        proposed.setParameters(definitions)
        try proposed.bindParameterReferences()
        try proposed.validateConfigurationRules()
        return proposed
    }

    private struct Reading {
        var values: [Metric: Double]
        var problems: [String] = []
        var clearance: String?
        var overlap: Double?

        var object: Object {
            var result: Object = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value as Any) })
            result["clearance"] = clearance
            result["overlapMM3"] = overlap
            result["problems"] = problems
            return result
        }
    }

    private func measure(_ part: PartEvaluation, geometry: GeometryService) async throws -> Reading {
        if let failed = part.package.manifest.features.first(where: { $0.enabled && part.states[$0.id] != .valid }) {
            throw MCPFailure("\(failed.name) — \(part.states[failed.id]?.message ?? "Failed to rebuild")")
        }
        guard part.rebuildIssues.isEmpty else { throw MCPFailure(part.rebuildIssues.joined(separator: " ")) }
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let bodies: [EvaluatedBody]
        if let bodyIDs {
            bodies = bodyIDs.compactMap { part.active[$0].flatMap(part.assembledBody) }
            guard bodies.count == bodyIDs.count else { throw MCPFailure("A measured body became unavailable.") }
        } else { bodies = part.visibleAssembledBodies }
        guard let totals = DesignMetrics(bodies, records: records) else { throw MCPFailure("No bodies to measure.") }
        var r = Reading(values: [.volumeMM3: totals.volume, .widthMM: totals.size.x,
                                 .depthMM: totals.size.y, .heightMM: totals.size.z])
        r.values[.massGrams] = totals.massGrams
        var clearance: BodyClearance?
        if let pair {
            let report = try await ClearanceReport.check(pair, against: nil, minimum: 0, part: part, geometry: geometry)
            guard let gap = report.pairs.first else { throw MCPFailure("The pair could not be measured.") }
            clearance = gap.reading
            r.values[.gapMM] = gap.reading.distance
            r.clearance = gap.status.rawValue
            r.overlap = gap.reading.overlapVolume
            if gap.status != .clear { r.problems.append("Clearance pair has \(gap.status.rawValue).") }
        }
        guard r.values.values.allSatisfy(\.isFinite) else { throw MCPFailure("A measurement is out of range.") }
        if r.values[objective] == nil || constraints.contains(where: { r.values[$0.metric] == nil }) {
            throw MCPFailure("Assign physical densities to all measured bodies for a mass study.")
        }
        for rule in constraints {
            guard let value = r.values[rule.metric] else { continue }
            // A nominal 76.5 mm extent may arrive as 76.50000000000001.
            // Use the kernel's point-aware comparison for minimum gaps.
            let roundoff = 16 * value.ulp
            if let low = rule.minimum, rule.metric == .gapMM
                ? clearance?.fallsBelow(low) == true : low - value > roundoff { r.problems.append("\(rule.metric.rawValue) below \(low)") }
            if let high = rule.maximum, value - high > roundoff { r.problems.append("\(rule.metric.rawValue) above \(high)") }
        }
        return r
    }

    func start(in doc: SceneDocument) {
        task = Task { [weak doc] in
            defer { task = nil }
            guard let doc else { state = "canceled"; return }
            do {
                try check(doc)
                baseline = try await measure(doc.part, geometry: doc.geometry).object
                for index in grid.indices {
                    try check(doc)
                    var row: Object = ["index": index, "values": grid[index]]
                    do {
                        let m = try parameters(doc.part.package.manifest, at: index)
                        let part = m == doc.part.package.manifest ? doc.part : try await doc.prepareParameterCandidate(m).result
                        try check(doc)
                        let reading = try await measure(part, geometry: doc.geometry)
                        row["metrics"] = reading.object
                        if reading.problems.isEmpty, let value = reading.values[objective] {
                            let score = target.map { abs(value - $0) } ?? (direction == .maximize ? -value : value)
                            guard score.isFinite else { throw MCPFailure("Target difference is out of range.") }
                            ranking.append((index, score))
                            row["status"] = "feasible"
                        } else { row["status"] = "rejected" }
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        row["status"] = "failed"
                        row["error"] = String(error.localizedDescription.prefix(512))
                    }
                    try check(doc)
                    rows.append(row)
                    await Task.yield()
                }
                try check(doc)
                state = "completed"
            } catch is CancellationError { state = "canceled" }
            catch {
                state = "failed"
                failure = error.localizedDescription
            }
        }
    }

    private var failure: String?
    private func check(_ doc: SceneDocument) throws {
        try Task.checkCancellation()
        guard current(doc.part), !doc.editing, !doc.saving else {
            throw MCPFailure("The model changed or is busy. Start a new study.")
        }
    }

    func cancel() {
        if let task { state = "canceling"; task.cancel() }
    }

    func receipt(in part: PartEvaluation) -> Object {
        var result: Object = ["studyID": id.uuidString, "revision": revision, "state": state,
                              "current": current(part), "axes": axes.map(\.name), "total": grid.count,
                              "completed": rows.count, "objective": objective.rawValue, "direction": direction.rawValue]
        result["error"] = failure
        result["target"] = target
        result["baseline"] = baseline
        if task == nil {
            result["rows"] = rows
            if state == "completed" {
                result["rankedIndices"] = ranking.sorted { ($0.score, $0.index) < ($1.score, $1.index) }.map(\.index)
            }
        }
        return result
    }

    func preview(_ index: Int, in doc: SceneDocument) throws {
        guard current(doc.part), state == "completed", ranking.contains(where: { $0.index == index }) else {
            throw MCPFailure("Choose a feasible index from a completed study of this revision.")
        }
        let m = try parameters(doc.part.package.manifest, at: index)
        guard m != doc.part.package.manifest else { throw MCPFailure("This row is the current design.") }
        let step: Object = ["command": "maccad_set_parameters", "arguments": ["parameters": try JSONSerialization.jsonObject(with: JSONEncoder().encode(m.parameters))]]
        let plan = try MacCadModelingPlan(label: "Design Study · \(index + 1)", objects: [step])
        let geometry = doc.geometry
        try doc.beginModelingPlan(plan, revision: revision) { history, progress in
            var package = history.current.package
            package.manifest = m
            let candidate = try await history.prepareParameterEdit(package)
            try history.acceptModelingPlanStep(candidate)
            let actual = try await self.measure(history.current, geometry: geometry)
            guard actual.problems.isEmpty else { throw MCPFailure(actual.problems.joined(separator: " ")) }
            progress(1)
            return [["index": index, "metrics": actual.object]]
        }
    }
}

extension MacCadMCP {
    static var designStudyTools: [Tool] {
        let metric = choice(DesignStudy.Metric.allCases.map(\.rawValue))
        let axis = modelingObject(["name": string, "values": ["type": "array", "items": number,
            "minItems": 1, "maxItems": 32] as Object], requiring: ["name", "values"])
        let interval = modelingObject(["metric": metric, "minimum": number, "maximum": number], requiring: ["metric"])
        return [
            tool("design_study", "Start a cancellable parameter grid of 1–32 combinations. Use independent unlocked dimensions in mm, degrees or numbers. Measures visible assembled bodies unless bodyIDs supplied. Width/depth/height are X/Y/Z spans. A clearancePair requires a positive gap. Saved densities required for mass. Poll study_status. No model changes.",
                 ["revision": integer, "axes": ["type": "array", "items": axis, "minItems": 1, "maxItems": 3] as Object,
                  "bodyIDs": strings, "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                  "constraints": ["type": "array", "items": interval, "maxItems": 6] as Object,
                  "objective": metric, "direction": choice(["minimize", "maximize", "target"]), "target": number],
                 requiring: ["revision", "axes", "objective"]),
            tool("study_status", "Read progress and ranked feasible row indices for the latest design study. Values follow axis order. Check current before preview.",
                 ["studyID": string], requiring: ["studyID"], readOnly: true),
            tool("cancel_study", "Cancel the current study without changing the document.", ["studyID": string], requiring: ["studyID"]),
            tool("preview_study", "Rebuild one feasible row by its zero-based index in a native plan preview. Inspect plan_status, then apply_plan or cancel_plan.",
                 ["revision": integer, "studyID": string, "index": integer], requiring: ["revision", "studyID", "index"])
        ]
    }

    func studyCall(_ name: String, _ args: Arguments, in doc: SceneDocument) throws -> Object {
        if name == "maccad_design_study" {
            try requireRevision(args, in: doc)
            guard doc.designStudy?.task == nil else { throw MCPFailure("Finish or cancel the running study first.") }
            let study = try DesignStudy(args, part: doc.part)
            doc.designStudy = study
            study.start(in: doc)
            return study.receipt(in: doc.part)
        }
        let id: UUID = try args.required("studyID")
        guard let study = doc.designStudy, study.id == id else { throw MCPFailure("No matching study for this document.") }
        if name == "maccad_preview_study" {
            try requireRevision(args, in: doc)
            try study.preview(args.required("index"), in: doc)
            return planStatus(in: doc)
        }
        if name == "maccad_cancel_study" { study.cancel() }
        return study.receipt(in: doc.part)
    }
}
