import Foundation
import MacCadCore
import MacCadSketch
import simd

extension ParameterValue {
    var studyValue: Double { kind == .angle ? value * 180 / .pi : value }
    var studyLabel: String {
        let unit = kind == .angle ? "°" : kind == .length ? " mm" : ""
        return StudySheet.number(studyValue) + unit
    }
}

/// A bounded experiment against one committed revision. Retain measurements,
/// never an array of evaluations or a candidate that could bypass preview.
@MainActor final class DesignStudy {
    typealias Object = MacCadMCP.Object
    struct Axis: Codable {
        let name: String
        let values: [Double]
    }
    enum Direction: String, Codable { case minimize, maximize, target }

    struct Tradeoff: Codable {
        let metric: DesignChecks.Metric
        let direction: Direction
        let target: Double?
    }

    /// Both values are costs (smaller is better). Keep ties, and only
    /// eliminate a row when one other row is at least as good on both axes.
    struct Score {
        let index: Int
        let score: Double
        let secondary: Double

        func dominates(_ other: Score) -> Bool {
            score <= other.score && secondary <= other.secondary &&
            (score < other.score || secondary < other.secondary)
        }

        static func ordered(_ lhs: Score, _ rhs: Score) -> Bool {
            (lhs.score, lhs.secondary, lhs.index) < (rhs.score, rhs.secondary, rhs.index)
        }
    }

    private var frontier: [Score] {
        ranking.filter { row in !ranking.contains { $0.dominates(row) } }.sorted(by: Score.ordered)
    }

    private static func cost(_ value: Double, direction: Direction, target: Double?) throws -> Double {
        let score = target.map { abs(value - $0) } ?? (direction == .maximize ? -value : value)
        guard score.isFinite else { throw MCPFailure("Target difference is out of range.") }
        return score
    }

    let id = UUID()
    let revision: UInt64
    private let evaluation: UUID
    private let axes: [Axis]
    private var grid: [[Double]]
    private let tolerance: Double?
    private let trialLimit: Int
    private let optimizing: Bool

    // Bounded deterministic search. Cover corners, then interleave low-discrepancy
    // global points with a shrinking search around the best verified candidate.
    struct Search {
        let limits: [Axis]
        let count: Int
        init(_ axes: [Axis], trials: Int) throws {
            guard (8...512).contains(trials), (1...3).contains(axes.count),
                  axes.allSatisfy({ $0.values.count == 2 && $0.values[1] > $0.values[0] &&
                      ($0.values[1] - $0.values[0]).isFinite }) else {
                throw MCPFailure("Choose 8–512 trials and two increasing finite bounds for each of 1–3 drivers.")
            }
            limits = axes
            count = trials
        }

        private func fraction(_ index: Int, _ base: Int) -> Double {
            var n = index, x = 0.0, scale = 1.0
            while n > 0 {
                scale /= Double(base)
                x += Double(n % base) * scale
                n /= base
            }
            return x
        }

        func point(_ index: Int, around best: [Double]? = nil) -> [Double] {
            let corners = 1 << limits.count
            return limits.indices.map { i in
                let range = limits[i].values
                if index < corners { return range[(index >> i) & 1] }
                let lower = range[0], upper = range[1]
                let u = fraction(index - corners + 1, [2,3,5][i])
                if let best {
                    let radius = (upper - lower) * pow(0.5, 2 + 10 * Double(index) / Double(count))
                    let lo = max(lower, best[i] - radius), hi = min(upper, best[i] + radius)
                    return lo + (hi - lo) * u
                }
                return min(upper, max(lower, lower + (upper - lower) * u))
            }
        }
    }
    private let isCornerStudy: Bool
    private let materialLimits: MaterialLimits?
    private let allowedBodyIDs: [CADID]?
    private let repair: RepairSearch?
    let configuration: ModelConfiguration?
    private var objectiveName: String { repair == nil ? objective.rawValue : "editSteps" }
    private let probes: DesignProbes?
    private let paired: PairedGoal?
    private var termination: String?
    private let checks: DesignChecks
    private let requirements: DesignRequirements?
    private let objective: DesignChecks.Metric
    private let direction: Direction
    private let target: Double?
    private(set) var task: Task<Void, Never>?
    private var state = "running"
    private var baseline: Object?
    private var rows: [Object] = []
    private let tradeoff: Tradeoff?
    private var ranking: [Score] = []

    init(_ args: MacCadMCP.Arguments, part: PartEvaluation, probing: Bool = false, repairing: Bool = false) throws {
        var m = part.package.manifest
        if let id: CADID = try args.optional("configurationID") {
            guard repairing, let size = m.configurations.first(where: { $0.id == id }) else {
                throw MCPFailure("Choose one saved size to repair.")
            }
            configuration = size
            try m.applyConfiguration(id)
        } else { configuration = nil }
        revision = m.revision
        evaluation = part.evaluationID
        let goal = args.values["parameter"] != nil
        let searchTrials: Int? = try args.optional("searchTrials")
        optimizing = searchTrials != nil
        guard !optimizing || (!goal && !repairing && !probing && args.values["axes"] != nil && args.values["targets"] == nil) else {
            throw MCPFailure("Use searchTrials with a design study and bounded axes.")
        }
        isCornerStudy = args.values["deviations"] != nil && args.values["axes"] == nil
        probes = probing ? try DesignProbes(args, in: m) : nil
        paired = args.values["targets"] == nil ? nil : try PairedGoal(args, in: m)
        requirements = repairing || args.values["requirements"] != nil ? try MacCadMCP.requirements(args, in: m) : nil
        materialLimits = try MaterialLimits(args)
        allowedBodyIDs = try args.optional("allowedBodyIDs")
        if let allowedBodyIDs {
            guard Set(allowedBodyIDs).count == allowedBodyIDs.count, Set(allowedBodyIDs).isSubset(of: part.active.keys) else {
                throw MCPFailure("Use distinct current body IDs for allowedBodyIDs.")
            }
        }
        if let materialLimits {
            guard materialLimits.rules.allSatisfy({ part.active[$0.body] != nil }) else {
                throw MCPFailure("Use current body IDs for material limits.")
            }
        }
        if repairing, let requirements {
            repair = try RepairSearch(args, in: m, checks: requirements, materialBodies: materialLimits?.rules.count ?? 0)
        } else { repair = nil }
        if let repair {
            axes = zip(repair.drivers, repair.candidates[0].values).map { Axis(name: $0.name, values: [$1]) }
            _ = try Self.combinations(axes, in: m, maxAxes: 3)
            if let configuration {
                let captured = Set(configuration.overrides.map(\.parameterID))
                for axis in axes {
                    guard let id = m.parameterIdentity(named: axis.name), captured.contains(id) else {
                        throw MCPFailure("Choose drivers captured in this configuration.")
                    }
                }
            }
            trialLimit = repair.candidates.count
            tolerance = nil
        } else if let paired {
            axes = paired.drivers.map { Axis(name: $0.name, values: [$0.lower, $0.upper]) }
            trialLimit = try args.optional("maxTrials") ?? 24
            guard (3...32).contains(trialLimit) else { throw MCPFailure("Use 3–32 paired trials.") }
            tolerance = paired.primary.tolerance
        } else if let probes {
            axes = probes.axes
            trialLimit = 32
            tolerance = nil
        } else if goal {
            let low: Double = try args.required("lower")
            let high: Double = try args.required("upper")
            let accuracy: Double = try args.required("tolerance")
            trialLimit = try args.optional("maxTrials") ?? 24
            guard low < high, (high - low).isFinite, accuracy.isFinite, accuracy > 0, (2...32).contains(trialLimit) else {
                throw MCPFailure("Supply increasing finite bounds, positive output tolerance and 2–32 trials.")
            }
            axes = [Axis(name: try args.required("parameter"), values: [low, high])]
            tolerance = accuracy
        } else {
            axes = try isCornerStudy ? Self.cornerAxes(args.required("deviations"), in: m) : args.required("axes")
            tolerance = nil
            trialLimit = searchTrials ?? 32
        }
        if let searchTrials {
            let search = try Search(axes, trials:searchTrials)
            _ = try Self.combinations(axes, in:m, maxAxes:3)
            grid = (0..<searchTrials).map { search.point($0) }
            guard Set(grid).count == grid.count else {
                throw MCPFailure("These bounds are too narrow to distinguish all requested trials.")
            }
        } else {
            grid = try paired == nil ? repair?.candidates.map(\.values) ?? probes?.grid ?? Self.combinations(axes, in: m, maxAxes: isCornerStudy ? 5 : 3) : []
        }
        // Repair measures the usual geometry for comparison, but ranks by edit count.
        objective = try repairing ? .volumeMM3 : paired?.primary.metric ?? args.required("objective")
        tradeoff = try args.optional("tradeoff")
        if let tradeoff {
            guard !goal, !isCornerStudy, tradeoff.metric != objective,
                  (tradeoff.direction == .target) == (tradeoff.target != nil),
                  tradeoff.target?.isFinite != false else {
                throw MCPFailure("For a design grid, choose a different tradeoff metric and give a target only with direction target.")
            }
        }
        checks = try DesignChecks(args, in: part, objective: objective, secondary: paired?.secondary.metric ?? tradeoff?.metric)
        // The client explicitly opts into a larger workload with searchTrials.
        // Keep the original limits on ordinary grids, solves and repairs.
        let scale = optimizing ? 64 : 1
        func checkWork(_ perRow: Int, _ cap: Int, _ label: String, rows: Int) throws {
            let limit = scale * cap
            guard perRow * rows <= limit else {
                throw MCPFailure("This study allows up to \(limit) \(label). Reduce the study to \(limit / max(1,perRow)) trials or simplify the checks.")
            }
        }
        try checkWork(materialLimits?.rules.count ?? 0, 32, "material comparisons", rows:grid.count)
        try checkWork(requirements?.pinCount ?? 0, 128, "fixture pins", rows:grid.count)
        try checkWork(requirements?.probeCount ?? 0, 32, "line probes", rows:grid.count)
        try checkWork(requirements?.assemblyCount ?? 0, 8 * (repair?.solutionLimit ?? 1), "assembly or removal checks", rows:grid.count)
        try checkWork(requirements?.driveSamples ?? 0, 64, "drive positions", rows:grid.count)
        try checkWork(requirements?.travelCount ?? 0, 8, "motion checks", rows:grid.count)
        try checkWork(checks.cornerCount + (requirements?.cornerCount ?? 0), 32, "tolerance corners", rows:grid.count)
        direction = goal || paired != nil ? .target : try args.optional("direction") ?? .minimize
        target = try paired?.primary.target ?? args.optional("target")
        guard (direction == .target) == (target != nil), target?.isFinite != false else {
            throw MCPFailure("Supply a finite target only with direction target.")
        }
    }

    fileprivate static func combinations(_ axes: [Axis], in m: PartManifest, maxAxes: Int) throws -> [[Double]] {
        guard (1...maxAxes).contains(axes.count), Set(axes.map(\.name)).count == axes.count else {
            throw MCPFailure("Choose 1–\(maxAxes) distinct named parameters.")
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
        return values
    }

    /// Each bit chooses the low or high input on one axis. The last axis
    /// varies fastest, so XOR of one bit pairs corners differing only there.
    struct Deviation: Decodable {
        let name: String
        let lower: Double
        let upper: Double
    }

    fileprivate static func cornerAxes(_ limits: [Deviation], in m: PartManifest) throws -> [Axis] {
        let current = try m.parameterValues()
        return try limits.map { band in
            guard band.lower <= 0, band.upper >= 0, band.lower < band.upper,
                  let input = current[band.name] else {
                throw MCPFailure("Use a named driver with signed deviations spanning zero and distinct endpoints.")
            }
            let nominal = input.studyValue
            return Axis(name: band.name, values: [nominal + band.lower, nominal + band.upper])
        }
    }

    private func cornerReport() -> Object {
        let measured = rows.map { ($0["metrics"] as? Object)?[objective.rawValue] as? Double }
        let failed = measured.indices.filter { measured[$0] == nil }
        let rejected = rows.indices.filter { rows[$0]["status"] as? String == "rejected" }
        let nominalPassed = (baseline?["problems"] as? [String])?.isEmpty == true
        var result: Object = ["nominalPassed": nominalPassed, "failedIndices": failed, "rejectedIndices": rejected,
                              "allSamplesPassed": nominalPassed && failed.isEmpty && rejected.isEmpty,
                              "complete": failed.isEmpty]
        // Missing geometry must never yield an apparently safe range.
        guard failed.isEmpty else { return result }
        let values = measured.compactMap { $0 }
        guard let low = values.min(), let high = values.max(), let first = values.firstIndex(of: low),
              let last = values.firstIndex(of: high) else { return result }
        result["minimum"] = low
        result["maximum"] = high
        result["minimumIndex"] = first
        result["maximumIndex"] = last
        var effects = [Object]()
        for i in axes.indices {
            let mask = 1 << (axes.count - 1 - i)
            var deltas = [Double]()
            for j in values.indices where j & mask == 0 {
                deltas.append(values[j | mask] - values[j])
            }
            guard deltas.allSatisfy(\.isFinite), let small = deltas.min(), let large = deltas.max() else { continue }
            effects.append(["name": axes[i].name, "lowInput": axes[i].values[0], "highInput": axes[i].values[1],
                            "minimumChange": small, "maximumChange": large])
        }
        result["effects"] = effects
        return result
    }

    private func current(_ part: PartEvaluation) -> Bool {
        part.evaluationID == evaluation && part.package.manifest.revision == revision
    }

    private func parameters(_ base: PartManifest, at index: Int) throws -> PartManifest {
        if let repair {
            guard index > 0 else { return base }
            let changed = axes.indices.filter { repair.candidates[index].offsets[$0] != 0 }
            return try Self.adjusted(base, axes: changed.map { axes[$0] }, values: changed.map { grid[index][$0] })
        }
        if probes != nil {
            let i = index / 2
            return try Self.adjusted(base, axes: [axes[i]], values: [grid[index][i]])
        }
        return try Self.adjusted(base, axes: axes, values: grid[index])
    }

    fileprivate static func adjusted(_ base: PartManifest, axes: [Axis], values: [Double]) throws -> PartManifest {
        var proposed = base
        let input = Dictionary(uniqueKeysWithValues: zip(axes.map(\.name), values))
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

    private func reference(in doc: SceneDocument) async throws -> PartEvaluation {
        guard let configuration else { return doc.part }
        let part = try await PartHistory.evaluateConfiguration(configuration.id, from: doc.part, geometry: doc.geometry)
        try check(doc)
        return part
    }

    func start(in doc: SceneDocument) {
        task = Task { [weak doc] in
            defer { task = nil }
            guard let doc else { state = "canceled"; return }
            do {
                try check(doc)
                let base = try await reference(in: doc)
                if let paired {
                    let initial = try await checks.measure(base, geometry: doc.geometry)
                    baseline = initial.object
                    termination = try await paired.solve(from: initial, limit: trialLimit) { inputs in
                        try self.check(doc)
                        self.grid.append(inputs)
                        let reading = try await self.trial(self.rows.count, from: base, in: doc)
                        try self.check(doc)
                        return reading
                    }
                    try check(doc)
                    state = "completed"
                    return
                }
                if repair == nil { baseline = try await checks.measure(base, geometry: doc.geometry).object }
                let optimizer = optimizing ? try Search(axes, trials: trialLimit) : nil
                var reserved = Set(grid)
                var search = Bracket()
                while rows.count < grid.count {
                    try check(doc)
                    let index = rows.count
                    if let optimizer, index >= max(8, trialLimit / 4), index.isMultiple(of: 2),
                       let best = ranking.min(by: Score.ordered) {
                        let point = optimizer.point(index, around:grid[best.index])
                        if reserved.insert(point).inserted { grid[index] = point }
                    }
                    let measurement = try await trial(index, from: base, in: doc)?.values[objective]
                    try check(doc)
                    if let repair {
                        if index == 0 {
                            guard measurement != nil else { termination = "baselineFailed"; break }
                            baseline = rows[0]["metrics"] as? Object
                            if rows[0]["status"] as? String == "feasible" { termination = "alreadyPasses"; break }
                        } else if ranking.count >= repair.solutionLimit {
                            termination = "verifiedEdit"
                            break
                        }
                        if rows.count == trialLimit {
                            termination = trialLimit < repair.space ? "trialLimit" : "exhausted"
                        }
                    } else if let tolerance, let target {
                        guard let measurement else { termination = "invalidTrial"; break }
                        if abs(measurement - target) <= tolerance {
                            termination = ranking.isEmpty ? "constraintConflict" : "converged"
                            break
                        }
                        let step = search.record(grid[index][0], below: measurement < target)
                        if index > 0 {
                            guard let step else { termination = "unbracketed"; break }
                            guard grid.count < trialLimit else { termination = "trialLimit"; break }
                            guard !grid.contains([step]) else { termination = "precisionLimit"; break }
                            grid.append([step])
                        }
                    }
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

    /// Track the side of the target, independent of the sign of the slope.
    /// Never claim a root from an interval width or interpolate across a failure.
    private struct Bracket {
        var under: Double?
        var over: Double?

        mutating func record(_ input: Double, below: Bool) -> Double? {
            if below { under = input } else { over = input }
            guard let under, let over else { return nil }
            return under + (over - under) / 2
        }
    }

    // Cache immutable display buffers only. Retaining native history candidates
    // here would keep their B-reps alive and risk bypassing preview validation.
    private struct Sample {
        let bodies: [ViewportPNG.Body]
        let reading: DesignChecks.Reading

        init(_ part: PartEvaluation, _ reading: DesignChecks.Reading) {
            let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
            bodies = ViewportPNG.comparisonBodies(part.visibleAssembledBodies, records)
            self.reading = reading
        }
    }

    private var samples = [Int: Sample]()
    private var budget = ConfigurationMeshBudget()

    /// The constraints describe a change from the live revision, not a
    /// property of a manufactured tolerance corner. Check nominal rows only.
    private func checkEdits(from base: PartEvaluation, to source: MacCadMCP.InspectionSource,
                            geometry: GeometryService, requirePass: Bool) async throws -> (Object, [String]) {
        var report = Object(), issues = [String]()
        if let allowedBodyIDs {
            let comparison = try await DesignComparison.build(base, source.part, false)
            try source.validate()
            let extra = try MacCadMCP.unexpected(comparison, allowed: allowedBodyIDs, before: base, after: source.part)
            report["withinBodyScope"] = extra.isEmpty
            report["unexpectedBodyIDs"] = extra.map { $0.id.description }
            if !extra.isEmpty {
                let names = extra.prefix(3).map { String($0.name.prefix(64)) }.joined(separator: ", ")
                let problem = "Body changes outside allowedBodyIDs (\(names))."
                if requirePass { throw MCPFailure(problem) }
                issues.append(problem)
            }
        }
        if let materialLimits {
            let material = try await materialLimits.verify(from: base, to: source, geometry: geometry, requirePass: requirePass)
            report["materialChecks"] = material.rows
            report["withinMaterialLimits"] = material.problems.isEmpty
            issues += material.problems
        }
        return (report, issues)
    }

    private func trial(_ index: Int, from base: PartEvaluation, in doc: SceneDocument) async throws -> DesignChecks.Reading? {
        var row: Object = ["index": index, "values": grid[index]]
        if let repair {
            row["edits"] = repair.edits(at: index)
            row["editSteps"] = repair.candidates[index].steps
        }
        do {
            let m = try parameters(base.package.manifest, at: index)
            let part = m == base.package.manifest ? base : try await doc.prepareParameterCandidate(m).result
            try check(doc)
            let outcome = try await checks.assess(in: part, geometry: doc.geometry, requirePass: false) { manifest in
                try self.check(doc)
                return try await doc.prepareParameterCandidate(manifest).result
            }
            try check(doc)
            var reading = outcome.nominal
            let source = MacCadMCP.InspectionSource(part: part, details: [:]) { try self.check(doc) }
            let (scope, issues) = try await checkEdits(from: base, to: source, geometry: doc.geometry, requirePass: false)
            row.merge(scope) { old, _ in old }
            reading.problems += issues
            if let requirements {
                let verification = try await requirements.evaluate(source, geometry: doc.geometry, requirePass: false, detail: .study)
                row["requirements"] = verification.rows
                reading.problems += verification.failed.map { "Failed requirement — " + $0 }
            }
            guard let value = reading.values[objective] else { throw MCPFailure("Objective unavailable.") }
            let score = try repair.map { Double($0.candidates[index].steps) } ?? Self.cost(value, direction: direction, target: target)
            let second = try tradeoff.map { goal in
                guard let raw = reading.values[goal.metric] else { throw MCPFailure("Tradeoff unavailable.") }
                return try Self.cost(raw, direction: goal.direction, target: goal.target)
            } ?? 0
            var meetsTarget = score <= (tolerance ?? .infinity)
            if let paired {
                let residual = try paired.residual(reading)
                row["normalizedErrors"] = [residual.x, residual.y]
                meetsTarget = abs(residual.x) <= 1 && abs(residual.y) <= 1
            }
            if meetsTarget && !optimizing {
                let sample = Sample(part, reading)
                if (try? budget.retain(sample.bodies.map(\.mesh))) != nil {
                    samples[index] = sample
                }
            }
            var metrics = reading.object
            metrics["editSteps"] = row["editSteps"]
            row["metrics"] = metrics
            if target != nil { row["absoluteError"] = score }
            if checks.cornerCount > 0 { row["corners"] = outcome.corners }
            if !outcome.passed || !reading.problems.isEmpty { row["status"] = "rejected" }
            else if !meetsTarget { row["status"] = "outsideTolerance" }
            else {
                if !isCornerStudy, probes == nil, repair == nil || index > 0 { ranking.append(Score(index: index, score: score, secondary: second)) }
                row["status"] = "feasible"
            }
            rows.append(row)
            return reading
        } catch is CancellationError { throw CancellationError() }
        catch {
            try check(doc)
            row["status"] = "failed"
            row["error"] = String(error.localizedDescription.prefix(512))
            rows.append(row)
            return nil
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
        samples.removeAll()
        budget = ConfigurationMeshBudget()
    }

    func receipt(in part: PartEvaluation) -> Object {
        var result: Object = ["studyID": id.uuidString, "revision": revision, "state": state,
                              "current": current(part), "axes": axes.map(\.name), "total": grid.count,
                              "completed": rows.count, "objective": objectiveName, "direction": direction.rawValue]
        if optimizing {
            result["mode"] = "optimize"
            result["feasibleCount"] = ranking.count
            result["bounds"] = axes.map(\.values)
            if let winner = ranking.min(by: Score.ordered) { result["best"] = rows[winner.index] }
        }
        if isCornerStudy {
            result.removeValue(forKey: "direction")
            result["mode"] = "tolerance"
        }
        if probes != nil {
            result.removeValue(forKey: "direction")
            result["mode"] = "drivers"
        }
        if let repair {
            result["mode"] = "repair"
            result["configurationID"] = configuration?.id.description
            result["configurationName"] = configuration?.name
            result["maxSolutions"] = repair.solutionLimit
            result["searchSpace"] = repair.space
            result["maxTrials"] = trialLimit
            result["termination"] = termination
            result["total"] = task == nil ? rows.count : nil
            result["failedIndices"] = rows.indices.filter { rows[$0]["status"] as? String == "failed" }
            if state == "completed" {
                result["solutions"] = ranking.map { score -> Object in
                    ["index": score.index, "edits": repair.edits(at: score.index)]
                }
                if let index = ranking.first?.index { result["edits"] = repair.edits(at: index) }
            }
        }
        result["error"] = failure
        result["target"] = target
        if let paired {
            result["mode"] = "paired"
            result["targets"] = [paired.primary, paired.secondary].map { goal -> Object in
                ["metric": goal.metric.rawValue, "target": goal.target, "tolerance": goal.tolerance]
            }
        }
        if let tradeoff {
            var other: Object = ["metric": tradeoff.metric.rawValue, "direction": tradeoff.direction.rawValue]
            other["target"] = tradeoff.target
            result["tradeoff"] = other
        }
        if let tolerance {
            result["tolerance"] = tolerance
            result["maxTrials"] = trialLimit
            result["termination"] = termination
            if task != nil { result.removeValue(forKey: "total") }
        }
        result["baseline"] = baseline
        result["requirementNames"] = requirements?.names
        result["allowedBodyIDs"] = allowedBodyIDs?.map(\.description)
        result["materialBodyIDs"] = materialLimits?.rules.map { $0.body.description }
        if checks.cornerCount > 0 {
            result["cornerAxes"] = checks.cornerNames
            result["cornersPerRow"] = checks.cornerCount
        }
        if task == nil {
            result["rows"] = rows
            if state == "completed", let probes {
                result["effects"] = probes.effects(objective.rawValue, baseline: baseline, rows: rows)
            } else if state == "completed", isCornerStudy {
                result["corners"] = cornerReport()
            } else if state == "completed" {
                result["rankedIndices"] = ranking.sorted(by: Score.ordered).map(\.index)
                if tradeoff != nil {
                    let leaders = frontier
                    result["frontierIndices"] = leaders.map(\.index)
                    // Keep large search responses linear in row count.
                    if optimizing { return result }
                    var annotated = rows
                    for row in ranking {
                        annotated[row.index]["dominatedBy"] = leaders.filter { $0.dominates(row) }.map(\.index)
                    }
                    result["rows"] = annotated
                }
            }
        }
        return result
    }

    private func comparison(indices: [Int], includeBaseline: Bool, limit: Int, in doc: SceneDocument)
        async throws -> (panels: [StudySheet.Panel], metadata: [Object]) {
        if repair != nil, includeBaseline, indices.contains(0) {
            throw MCPFailure("Repair row 0 is the baseline. Choose another row or disable includeBaseline.")
        }
        let count = indices.count + (includeBaseline ? 1 : 0)
        guard state == "completed", (2...limit).contains(count), Set(indices).count == indices.count,
              indices.allSatisfy({ rows.indices.contains($0) && rows[$0]["metrics"] != nil }) else {
            throw MCPFailure("Choose distinct measured rows for 2–\(limit) panels including the baseline if shown.")
        }
        try check(doc)
        let base = try await reference(in: doc)
        let manifest = base.package.manifest
        let best = ranking.min(by: Score.ordered)?.index
        let leaders = tradeoff == nil ? [] : frontier.map(\.index)
        let order: [Int?] = (includeBaseline ? [nil] : []) + indices.map(Optional.some)
        var panels = [StudySheet.Panel](), metadata = [Object]()
        var vertices = 0
        for index in order {
            try check(doc)
            let m = try index.map { try parameters(manifest, at: $0) } ?? manifest
            let sample: Sample
            if let index, let saved = samples[index] {
                sample = saved
            } else {
                let part = m == manifest ? base : try await doc.prepareParameterCandidate(m).result
                sample = try await Sample(part, checks.measure(part, geometry: doc.geometry))
                try check(doc)
            }
            let bodies = sample.bodies
            var reading = sample.reading
            // A sheet may rebuild a row after the display mesh budget was
            // exhausted. Keep the verdict from its actual verification.
            let verifiedIndex = index ?? (repair == nil ? nil : 0)
            if let index = verifiedIndex, let saved = rows[index]["metrics"] as? Object, let problems = saved["problems"] as? [String] {
                reading.problems = problems
            }
            vertices += bodies.reduce(0) { $0 + $1.mesh.vertices.count }
            guard vertices <= 6_000_000, !bodies.isEmpty, let measured = reading.values[objective] else {
                throw MCPFailure("The sheet needs visible geometry and at most six million displayed vertices. Try fewer panels or hide parts.")
            }
            let values = try m.parameterValues()
            var inputs = [Double]()
            var dimensions = try axes.map { axis -> String in
                guard let input = values[axis.name] else { throw MCPFailure("Missing study input.") }
                inputs.append(input.studyValue)
                return "\(axis.name)  \(input.studyLabel)"
            }
            if probes != nil { dimensions = [index.map { dimensions[$0 / 2] } ?? "Current dimensions"] }
            var label = configuration?.name ?? "BASELINE"
            var info: Object = ["values": inputs, "metrics": reading.object, "status": "baseline",
                                "inputs": dimensions.joined(separator: "  ·  ")]
            var missed = tolerance.map { abs(measured - (target ?? measured)) > $0 } ?? false
            var measurement = "\(objective.caption)    \(StudySheet.display(measured, metric: objective))"
            if let paired, let value = reading.values[paired.secondary.metric] {
                let secondary = paired.secondary
                missed = missed || abs(value - secondary.target) > secondary.tolerance
                measurement += "    /    \(secondary.metric.caption)    \(StudySheet.display(value, metric: secondary.metric))"
            }
            var flagged = !reading.problems.isEmpty || missed
            if let repair {
                let steps = repair.candidates[index ?? 0].steps
                measurement = steps == 0 ? "Current dimensions" : "\(steps) edit \(steps == 1 ? "step" : "steps")"
                info["metrics"] = rows[index ?? 0]["metrics"] ?? reading.object
            }
            if let index {
                info["index"] = index
                label = "ROW \(index)"
            }
            if let index = verifiedIndex {
                let status = rows[index]["status"] as? String ?? "failed"
                flagged = flagged || status != "feasible"
                info["status"] = status
                if let corners = rows[index]["corners"] as? [Object] {
                    let passes = corners.filter { $0["passed"] as? Bool == true }.count
                    info["cornersPassed"] = passes
                    info["cornersTested"] = corners.count
                    dimensions.append("\(passes)/\(corners.count) corners pass")
                }
                info["materialChecks"] = rows[index]["materialChecks"]
                info["withinBodyScope"] = rows[index]["withinBodyScope"]
                if rows[index]["withinBodyScope"] as? Bool == false { dimensions.append("Other parts change") }
                if rows[index]["withinMaterialLimits"] as? Bool == false { dimensions.append("Outside material limits") }
                if let tests = rows[index]["requirements"] as? [Object] {
                    let passed = tests.filter { $0["passed"] as? Bool == true }.count
                    info["requirements"] = tests
                    if tests.count == 1, let travel = tests[0]["travelStatus"] as? String {
                        if let corners = tests[0]["corners"] as? [Object] {
                            let failures = corners.filter { $0["passed"] as? Bool != true }.count
                            dimensions.append(travel != "clear" ? "Nominal travel fails" :
                                failures == 0 ? "All travel checks pass" : "Travel fails at \(failures) of \(corners.count) corners")
                        } else {
                            switch travel {
                            case "clear": dimensions.append("Travel clear")
                            case "belowMinimum": dimensions.append("Gap below minimum")
                            case "observedOverlap": dimensions.append("Overlap during travel")
                            default: dimensions.append("Travel unresolved")
                        }
                        }
                    } else {
                        dimensions.append("\(passed)/\(tests.count) checks pass")
                    }
                }
                if flagged { label += status == "outsideTolerance" ? "   /   OUTSIDE TOLERANCE" : "   /   REJECTED" }
                else if tradeoff != nil {
                    info["onFrontier"] = leaders.contains(index)
                    label += leaders.contains(index) ? "   /   FRONTIER" : "   /   DOMINATED"
                } else if index == best { label += repair == nil ? "   /   FIRST RANKED" : "   /   VERIFIED EDIT" }
            } else if requirements != nil {
                label += "   /   REFERENCE ONLY"
            } else if checks.cornerCount > 0 {
                label += "   /   NOMINAL ONLY"
            }
            metadata.append(info)
            panels.append(.init(bodies: bodies,
                                label: label, dimensions: dimensions.joined(separator: "    ·    "),
                                measurement: measurement, flagged: flagged))
        }
        return (panels, metadata)
    }

    func render(indices: [Int], includeBaseline: Bool, preset: StudioSettings.Preset,
                in doc: SceneDocument) async throws -> (Object, Data) {
        let view = doc.camera
        let (panels, metadata) = try await comparison(indices: indices, includeBaseline: includeBaseline, limit: 4, in: doc)
        let leaders = tradeoff == nil ? [] : frontier.map(\.index)
        let plot = tradeoff.map { other in
            func title(_ metric: DesignChecks.Metric, _ goal: Direction, _ target: Double?) -> String {
                if let target { return metric.caption + "   /   Distance from " + StudySheet.number(target) }
                return metric.caption + (goal == .maximize ? "   /   Higher is better" : "   /   Lower is better")
            }
            let points = ranking.map { row in
                StudySheet.Plot.Point(index: row.index, x: direction == .maximize ? -row.score : row.score,
                                      y: other.direction == .maximize ? -row.secondary : row.secondary,
                                      frontier: leaders.contains(row.index))
            }
            return StudySheet.Plot(xLabel: title(objective, direction, target),
                                   yLabel: title(other.metric, other.direction, other.target),
                                   xMetric: objective, yMetric: other.metric, points: points, selected: indices)
        }
        let png = try await StudySheet.render(panels, view: view, preset: preset, plot: plot)
        try check(doc)
        return (["studyID": id.uuidString, "revision": revision, "axes": axes.map(\.name), "objective": objectiveName,
                 "preset": preset.rawValue, "panels": metadata], png)
    }

    func explorer(indices: [Int], title: String, preset: StudioSettings.Preset, in doc: SceneDocument) async throws -> Data {
        let view = doc.camera
        let (panels, metadata) = try await comparison(indices: indices, includeBaseline: true, limit: 13, in: doc)
        let leaders = frontier
        var entries = metadata
        for (i, index) in indices.enumerated() {
            entries[i + 1]["corners"] = rows[index]["corners"]
            if tradeoff != nil, let score = ranking.first(where: { $0.index == index }) {
                entries[i + 1]["dominatedBy"] = leaders.filter { $0.dominates(score) }.map(\.index)
            }
        }
        func goal(_ metric: DesignChecks.Metric, _ direction: Direction, _ target: Double?) -> String {
            let label = metric.label
            if let target { return "Target \(label.name) at \(StudySheet.number(target)) \(label.unit)." }
            return "\(direction.rawValue.capitalized) \(label.name)."
        }
        var goals = [isCornerStudy ? "Measure \(objective.caption) at the input limits." : goal(objective, direction, target)]
        if probes != nil { goals = ["Measure \(objective.caption) with one input changed at a time."] }
        if let other = tradeoff { goals.append(goal(other.metric, other.direction, other.target)) }
        if let tolerance { goals.append("Target tolerance ±\(StudySheet.number(tolerance)).") }
        if let other = paired?.secondary {
            goals.append(goal(other.metric, .target, other.target) + " Target tolerance ±\(StudySheet.number(other.tolerance)).")
        }
        if repair != nil { goals = ["Find passing designs in order of total permitted steps. Check the baseline and each edit."] }
        else if requirements != nil { goals.append("Required checks apply to the alternatives. The baseline is for comparison only.") }
        if allowedBodyIDs != nil { goals.append("Keep changes within the permitted bodies.") }
        if materialLimits != nil { goals.append("Check material limits against the original design.") }
        if let configuration { goals.insert("Repair only the saved configuration \(configuration.name).", at: 0) }
        goals += checks.limitLabels
        var data: Object = ["title": title, "revision": revision, "objective": objectiveName,
                            "goals": goals.joined(separator: " "), "scope": checks.scope(in: doc.part),
                            "constraints": [paired?.secondary.metric.rawValue].compactMap { $0 } + checks.constraintKeys]
        data["best"] = ranking.min(by: Score.ordered)?.index
        data["tradeoff"] = tradeoff?.metric.rawValue
        data["target"] = target
        data["secondaryTarget"] = tradeoff?.target
        if checks.cornerCount > 0 { data["cornerAxes"] = checks.cornerNames }
        let html = try await StudySheet.explorer(panels, entries: entries, summary: data, view: view, preset: preset)
        try check(doc)
        guard doc.designStudy === self else { throw MCPFailure("Study changed during export.") }
        return html
    }

    /// Inspection may include rejected rows. Rebuild privately without creating
    /// a pending edit or weakening the separate eligibility check for preview.
    func inspectedPart(_ index: Int, corner: Int?, in doc: SceneDocument) async throws -> PartEvaluation {
        try check(doc)
        guard state == "completed", rows.indices.contains(index), rows[index]["metrics"] != nil else {
            throw MCPFailure("Choose a measured row in the completed study.")
        }
        let original = try await reference(in: doc)
        let base = original.package.manifest
        var candidate = try parameters(base, at: index)
        if let corner {
            guard let cases = rows[index]["corners"] as? [Object], cases.indices.contains(corner),
                  cases[corner]["metrics"] != nil, let values = cases[corner]["values"] as? [Double] else {
                throw MCPFailure("Choose a measured cornerIndex from this row’s corners in study_status.")
            }
            candidate = try checks.cornerManifest(candidate, values: values)
        }
        let part = candidate == base ? original : try await doc.prepareParameterCandidate(candidate).result
        try check(doc)
        return part
    }

    /// The study measures a saved size. Its preview edits the configuration
    /// record only. Rebuild that record and recheck the same geometry before
    /// presenting the change, leaving the current parameter table untouched.
    private func previewRepair(_ index: Int, for size: ModelConfiguration, in doc: SceneDocument) throws {
        guard let repair, let requirements, index != 0 else { throw MCPFailure("This size already passes.") }
        var base = doc.part.package.manifest
        try base.applyConfiguration(size.id)
        let selected = try parameters(base, at: index)
        var edits = [CADID: ParameterFormula](), overrides = [Object]()
        for i in axes.indices where repair.candidates[index].offsets[i] != 0 {
            let name = axes[i].name
            guard let id = base.parameterIdentity(named: name),
                  let formula = selected.parameters?.first(where: { $0.name == name })?.formula else {
                throw MCPFailure("A selected parameter is missing from this size.")
            }
            edits[id] = formula
            overrides.append(["parameterID": id.description,
                              "formula": ["text": formula.text, "lengthUnit": formula.lengthUnit.rawValue]])
        }
        var package = doc.part.package
        try package.manifest.editConfiguration(size.id, name: size.name, overriding: edits)
        let step: Object = ["command": "maccad_edit_configuration",
                            "arguments": ["configurationID": size.id.description, "overrides": overrides] as Object]
        let plan = try MacCadModelingPlan(label: "Repair Configuration", objects: [step])
        let geometry = doc.geometry
        try doc.beginModelingPlan(plan, revision: revision, repairConfigurationID: size.id) { history, progress in
            let original = try await PartHistory.evaluateConfiguration(size.id, from: history.current, geometry: geometry)
            let change = try await history.prepareParameterEdit(package)
            try history.acceptModelingPlanStep(change)
            let rebuilt = try await PartHistory.evaluateConfiguration(size.id, from: history.current, geometry: geometry)
            let source = MacCadMCP.InspectionSource(part: rebuilt, details: [:]) { try Task.checkCancellation() }
            let result = try await self.checks.assess(source, geometry: geometry, requirePass: true)
            let (scope, _) = try await self.checkEdits(from: original, to: source, geometry: geometry, requirePass: true)
            let checked = try await requirements.evaluate(source, geometry: geometry, requirePass: true, detail: .study)
            guard checked.failed.isEmpty else { throw MCPFailure("The saved configuration no longer passes its design checks.") }
            var report = result.object.merging(scope) { old, _ in old }
            report["configurationID"] = size.id.description
            report["configurationName"] = size.name
            report["edits"] = repair.edits(at: index)
            report["requirements"] = checked.rows
            progress(1)
            return [report]
        }
    }

    func preview(_ index: Int, in doc: SceneDocument) throws {
        guard probes == nil else { throw MCPFailure("Driver probes are diagnostic. Choose a driver for a design study or goal seek.") }
        guard !isCornerStudy else { throw MCPFailure("Tolerance cases are diagnostic. Use a design study to propose a nominal change.") }
        guard current(doc.part), state == "completed", ranking.contains(where: { $0.index == index }) else {
            throw MCPFailure("Choose a feasible index from a completed study of this revision.")
        }
        if let configuration { return try previewRepair(index, for: configuration, in: doc) }
        let m = try parameters(doc.part.package.manifest, at: index)
        guard m != doc.part.package.manifest else { throw MCPFailure("This row is the current design.") }
        let step: Object = ["command": "maccad_set_parameters", "arguments": ["parameters": try JSONSerialization.jsonObject(with: JSONEncoder().encode(m.parameters))]]
        let label = repair == nil ? "Design Study · \(index + 1)" : "Repair Design"
        let plan = try MacCadModelingPlan(label: label, objects: [step])
        let geometry = doc.geometry
        try doc.beginModelingPlan(plan, revision: revision) { history, progress in
            let original = history.current
            var package = original.package
            package.manifest = m
            let candidate = try await history.prepareParameterEdit(package)
            try history.acceptModelingPlanStep(candidate)
            let result = try await self.checks.assess(in: history.current, geometry: geometry, requirePass: true) { manifest in
                var test = history.current.package
                test.manifest = manifest
                return try await history.prepareParameterEdit(test).result
            }
            if let tolerance = self.tolerance, let target = self.target {
                guard let value = result.nominal.values[self.objective], abs(value - target) <= tolerance else {
                    throw MCPFailure("The rebuilt candidate no longer meets the target. Run the study again.")
                }
            }
            if let second = self.paired?.secondary {
                guard let value = result.nominal.values[second.metric], abs(value - second.target) <= second.tolerance else {
                    throw MCPFailure("The rebuilt candidate no longer meets both targets. Run the study again.")
                }
            }
            var report = result.object
            let source = MacCadMCP.InspectionSource(part: history.current, details: [:]) { try Task.checkCancellation() }
            let (scope, _) = try await self.checkEdits(from: original, to: source, geometry: geometry, requirePass: true)
            report.merge(scope) { old, _ in old }
            if let requirements = self.requirements {
                let verification = try await requirements.evaluate(source, geometry: geometry, requirePass: true, detail: .study)
                report["requirements"] = verification.rows
            }
            progress(1)
            report["index"] = index
            return [report]
        }
    }
}

/// Shared acceptance criteria for committed models, private plan steps and study trials.
@MainActor struct DesignChecks {
    typealias Object = MacCadMCP.Object
    enum Metric: String, CaseIterable, Codable {
        case volumeMM3, massGrams, widthMM, depthMM, heightMM, gapMM
        case centerXMM, centerYMM, centerZMM, inertiaXXKgM2, inertiaYYKgM2, inertiaZZKgM2

        case peakDeflectionMM, equivalentMPa, runningMarginMM, retainedPreloadN, peakBearingN
        case outputTorqueNm, lostMotionDegrees, materialCost

        var transmission: Bool {
            switch self {
            case .peakDeflectionMM, .equivalentMPa, .runningMarginMM, .retainedPreloadN,
                 .peakBearingN, .outputTorqueNm, .lostMotionDegrees, .materialCost: true
            default: false
            }
        }

        var needsMoments: Bool {
            switch self {
            case .centerXMM, .centerYMM, .centerZMM, .inertiaXXKgM2, .inertiaYYKgM2, .inertiaZZKgM2: true
            default: false
            }
        }
    }
    struct Constraint: Codable {
        let metric: Metric
        let minimum: Double?
        let maximum: Double?
    }
    private let bodyIDs: [CADID]?
    private let pair: [CADID]?
    private let constraints: [Constraint]
    private let operating: TransmissionCases?
    private let requested: Set<Metric>
    private let deviations: [DesignStudy.Deviation]
    var cornerNames: [String] { deviations.map(\.name) }
    var cornerCount: Int { deviations.isEmpty ? 0 : 1 << deviations.count }
    var constraintKeys: [String] { constraints.map { $0.metric.rawValue } }
    var limitLabels: [String] {
        constraints.map { c in
            let (name, unit) = c.metric.label
            let low = c.minimum.map { " ≥ " + StudySheet.number($0) } ?? ""
            let high = c.maximum.map { " ≤ " + StudySheet.number($0) } ?? ""
            if let minimum = c.minimum, let maximum = c.maximum {
                return "\(name) between \(StudySheet.number(minimum)) and \(StudySheet.number(maximum)) \(unit)."
            }
            return name + low + high + " " + unit + "."
        }
    }

    func scope(in part: PartEvaluation) -> String {
        let names = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0.name) })
        func list(_ ids: [CADID]) -> String {
            ids.count > 4 ? "\(ids.count) selected bodies" : ids.compactMap { names[$0] }.joined(separator: " + ")
        }
        var text = bodyIDs.map { "Measured on " + list($0) } ?? "Measured on visible bodies"
        if let pair { text += "  ·  Gap between " + list(pair) }
        return text
    }

    func cornerManifest(_ nominal: PartManifest, values: [Double]) throws -> PartManifest {
        try DesignStudy.adjusted(nominal, axes: DesignStudy.cornerAxes(deviations, in: nominal), values: values)
    }

    init(_ args: MacCadMCP.Arguments, in part: PartEvaluation, objective: Metric? = nil, secondary: Metric? = nil) throws {
        if (objective == nil || args.values["axes"] != nil), args.values["deviations"] != nil {
            deviations = try args.required("deviations")
            let drivers = try DesignStudy.cornerAxes(deviations, in: part.package.manifest)
            _ = try DesignStudy.combinations(drivers, in: part.package.manifest, maxAxes: 5)
        } else {
            deviations = []
        }
        bodyIDs = try args.optional("bodyIDs")
        pair = try args.optional("clearancePair")
        constraints = try args.optional("constraints") ?? []
        requested = Set(constraints.map(\.metric) + [objective, secondary].compactMap { $0 })
        operating = try args.optional("operatingCases")
        if let operating {
            _ = try operating.evaluate(part.package.manifest)
            if requested.contains(.materialCost), operating.costPerKg == nil {
                throw MCPFailure("Supply costPerKg for a material cost study.")
            }
        } else if requested.contains(where: \.transmission) {
            throw MCPFailure("Include operatingCases for transmission metrics.")
        }
        guard !requested.isEmpty, deviations.isEmpty || !constraints.isEmpty else { throw MCPFailure("Supply at least one design limit.") }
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
        } else if requested.contains(.gapMM) {
            throw MCPFailure("Supply clearancePair to measure gapMM.")
        }
        guard part.rebuildIssues.isEmpty else { throw MCPFailure("Repair the current rebuild before checking the design.") }
    }

    struct Reading {
        var values: [Metric: Double]
        var problems: [String] = []
        var clearance: String?
        var overlap: Double?
        var loadResults: [Object]?

        var object: Object {
            var result: Object = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value as Any) })
            result["clearance"] = clearance
            result["overlapMM3"] = overlap
            result["operatingCases"] = loadResults
            result["problems"] = problems
            return result
        }
    }

    func measure(_ part: PartEvaluation, geometry: GeometryService) async throws -> Reading {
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
        if let operating {
            let cases = try operating.evaluate(part.package.manifest)
            if let cost = operating.costPerKg, let mass = totals.massGrams {
                r.values[.materialCost] = mass * cost / 1000
            }
            let metrics = Metric.allCases.filter { $0.transmission && $0 != .materialCost }
            r.loadResults = cases.map { item in
                var record: Object = ["name":item.name]
                for key in metrics { record[key.rawValue] = item.results[key.rawValue] }
                return record
            }
            for key in metrics {
                let values = cases.compactMap { $0.results[key.rawValue] }
                switch key {
                case .retainedPreloadN, .runningMarginMM, .outputTorqueNm: r.values[key] = values.min()
                default: r.values[key] = values.max()
                }
            }
        }
        if requested.contains(where: \.needsMoments) {
            let densities = try bodies.map { body -> Double in
                guard let density = records[body.id]?.densityKgM3 else {
                    throw MCPFailure("Assign a physical density to every measured body before solving for balance.")
                }
                return density
            }
            let moments = try await geometry.physicalMassProperties(of: bodies.map { $0.scene.solid }, densitiesKgM3: densities)
            r.values[.centerXMM] = moments.centroid.x
            r.values[.centerYMM] = moments.centroid.y
            r.values[.centerZMM] = moments.centroid.z
            r.values[.inertiaXXKgM2] = moments.diagonal.x
            r.values[.inertiaYYKgM2] = moments.diagonal.y
            r.values[.inertiaZZKgM2] = moments.diagonal.z
        }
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
        if requested.contains(where: { r.values[$0] == nil }) {
            throw MCPFailure("Assign physical densities to all measured bodies for a mass study.")
        }
        for rule in constraints {
            // Objectives aggregate the worst case. For intervals, each individual
            // condition must meet both limits, including the opposite extreme.
            if rule.metric.transmission, rule.metric != .materialCost, let loads = r.loadResults {
                for load in loads {
                    guard let name = load["name"] as? String, let raw = load[rule.metric.rawValue] as? Double else {
                        throw MCPFailure("An operating condition could not be evaluated.")
                    }
                    let label = "\(name) · \(rule.metric.rawValue) \(StudySheet.number(raw))"
                    if let low = rule.minimum, low - raw > 16 * raw.ulp { r.problems.append("\(label) below \(low)") }
                    if let high = rule.maximum, raw - high > 16 * raw.ulp { r.problems.append("\(label) above \(high)") }
                }
                continue
            }
            guard let value = r.values[rule.metric] else { continue }
            // A nominal 76.5 mm extent may arrive as 76.50000000000001.
            // Gap errors depend on both world points, even for tiny clearances.
            let roundoff = 16 * value.ulp
            if let low = rule.minimum, rule.metric == .gapMM
                ? clearance?.fallsBelow(low) == true : low - value > roundoff {
                if rule.metric == .gapMM && value > 0 { r.clearance = "belowMinimum" }
                r.problems.append("\(rule.metric.rawValue) \(value) below \(low)")
            }
            if let high = rule.maximum, rule.metric == .gapMM
                ? clearance?.exceeds(high) == true : value - high > roundoff {
                if rule.metric == .gapMM && value > 0 { r.clearance = "aboveMaximum" }
                r.problems.append("\(rule.metric.rawValue) \(value) above \(high)")
            }
        }
        return r
    }

    struct Assessment {
        let nominal: Reading
        let axes: [String]
        var corners: [Object] = []
        var passed: Bool { nominal.problems.isEmpty && corners.allSatisfy { $0["passed"] as? Bool == true } }
        var object: Object {
            var result: Object = ["passed": passed, "metrics": nominal.object]
            if !axes.isEmpty {
                result["axes"] = axes
                result["corners"] = corners
            }
            return result
        }
    }

    func report(in part: PartEvaluation, geometry: GeometryService, requirePass: Bool,
                rebuild: (PartManifest) async throws -> PartEvaluation) async throws -> Object {
        var result = try await assess(in: part, geometry: geometry, requirePass: requirePass, rebuild: rebuild).object
        result["revision"] = part.package.manifest.revision
        return result
    }

    /// Recenter the endpoints on each proposed nominal, even when an input is
    /// both a design axis and a toleranced dimension. Never accept a corner.
    func assess(in part: PartEvaluation, geometry: GeometryService, requirePass: Bool,
                rebuild: (PartManifest) async throws -> PartEvaluation) async throws -> Assessment {
        let nominal = try await measure(part, geometry: geometry)
        if requirePass, !nominal.problems.isEmpty {
            throw MCPFailure(nominal.problems.joined(separator: " "))
        }
        var result = Assessment(nominal: nominal, axes: cornerNames)
        guard !deviations.isEmpty else { return result }
        result.corners = try await DesignStudy.evaluateCorners(deviations, in: part, requirePass: requirePass, rebuild: rebuild) { candidate in
            let reading = try await measure(candidate, geometry: geometry)
            return (["metrics": reading.object], reading.problems)
        }
        return result
    }
}

extension DesignStudy {
    /// A failed rebuild counts as a failed corner. Do not substitute the nominal geometry.
    static func evaluateCorners(_ deviations: [Deviation], in part: PartEvaluation, requirePass: Bool,
                                rebuild: (PartManifest) async throws -> PartEvaluation,
                                evaluate: (PartEvaluation) async throws -> (Object, [String])) async throws -> [Object] {
        let base = part.package.manifest
        let drivers = try cornerAxes(deviations, in: base)
        let corners = try combinations(drivers, in: base, maxAxes: 5)
        var results = [Object]()
        for (index, values) in corners.enumerated() {
            try Task.checkCancellation()
            var row: Object = ["index": index, "values": values]
            let issues: [String]
            do {
                let m = try adjusted(base, axes: drivers, values: values)
                let candidate = m == base ? part : try await rebuild(m)
                guard candidate.rebuildIssues.isEmpty else { throw MCPFailure(candidate.rebuildIssues.joined(separator: " ")) }
                let (report, problems) = try await evaluate(candidate)
                issues = problems
                row.merge(report) { current, _ in current }
            } catch is CancellationError { throw CancellationError() }
            catch {
                issues = [String(error.localizedDescription.prefix(512))]
                row["error"] = issues[0]
            }
            try Task.checkCancellation()
            row["passed"] = issues.isEmpty
            if !issues.isEmpty, requirePass {
                let inputs = zip(drivers, values).map { "\($0.name) = \(StudySheet.number($1))" }
                throw MCPFailure("Tolerance corner \(index) (\(inputs.joined(separator: ", "))) failed. \(issues.joined(separator: " "))")
            }
            results.append(row)
        }
        return results
    }
}

extension MacCadMCP {
    static var variationSchema: Object {
        let input = modelingObject(["name": string, "value": number], requiring: ["name", "value"])
        return ["type": "array", "items": input, "minItems": 1, "maxItems": 5]
    }

    /// The live part, a proposed edit or a study row is the reference for this
    /// temporary rebuild. Never install the result in document history.
    func variedInspection(_ args: Arguments, in doc: SceneDocument) async throws -> InspectionSource {
        var source = try await inspectionSource(args, in: doc)
        if let id: CADID = try args.optional("configurationID") {
            guard let size = source.part.package.manifest.configurations.first(where: { $0.id == id }) else {
                throw MCPFailure("Choose a saved product configuration.")
            }
            source = try await Self.inspecting(size, from: source, geometry: doc.geometry)
        }
        guard args.values["variation"] != nil else { return source }
        struct Input: Decodable { let name: String; let value: Double }
        let inputs: [Input] = try args.required("variation")
        let axes = inputs.map { DesignStudy.Axis(name: $0.name, values: [$0.value]) }
        let base = source.part.package.manifest
        _ = try DesignStudy.combinations(axes, in: base, maxAxes: 5)
        let manifest = try DesignStudy.adjusted(base, axes: axes, values: inputs.map(\.value))
        let candidate = manifest == base ? source.part :
            try await PartHistory.evaluateParameters(manifest, from: source.part, geometry: doc.geometry)
        try source.validate()
        guard candidate.rebuildIssues.isEmpty else { throw MCPFailure(candidate.rebuildIssues.joined(separator: " ")) }
        let values = try candidate.package.manifest.parameterValues()
        var details = source.details
        details["variation"] = args.values["variation"]
        details["variationLabel"] = try inputs.map { input in
            guard let value = values[input.name] else { throw MCPFailure("Missing input after rebuild.") }
            return "\(input.name) \(value.studyLabel)"
        }.joined(separator: "  ·  ")
        return InspectionSource(part: candidate, details: details, validate: source.validate)
    }

    static var designStudyTools: [Tool] {
        let metric = choice(DesignChecks.Metric.allCases.filter { !$0.transmission }.map(\.rawValue))
        let operatingMetric = choice(DesignChecks.Metric.allCases.map(\.rawValue))
        let operatingInterval = modelingObject(["metric": operatingMetric, "minimum": number, "maximum": number], requiring: ["metric"])
        let axis = modelingObject(["name": string, "values": ["type": "array", "items": number,
            "minItems": 1, "maxItems": 32] as Object], requiring: ["name", "values"])
        let interval = modelingObject(["metric": metric, "minimum": number, "maximum": number], requiring: ["metric"])
        let direction = choice(["minimize", "maximize", "target"])
        let tradeoff = modelingObject(["metric": operatingMetric, "direction": direction, "target": number], requiring: ["metric", "direction"])
        let probe = modelingObject(["name": string, "step": number], requiring: ["name", "step"])
        let driver = modelingObject(["name": string, "lower": number, "upper": number], requiring: ["name", "lower", "upper"])
        let count: Object = ["type": "integer", "minimum": 0.0, "maximum": 16.0]
        let change = modelingObject(["name": string, "step": number, "decrease": count, "increase": count], requiring: ["name", "step"])
        let goal = modelingObject(["metric": metric, "target": number, "tolerance": number], requiring: ["metric", "target", "tolerance"])
        return [
            tool("repair_design", "Find up to maxSolutions verified edits (1–3, default 1) for saved or supplied requirements. Inspect solutions even when search limits stop the study early. Try the current design then 1–3 independent unlocked drivers in order of total steps, fewer changed inputs, earlier drivers and decreases first. Give positive step in mm, degrees or numbers and permitted decrease/increase counts (each 0–16, default 1). Up to maxTrials including baseline (default 16, capped by study budgets). Poll study_status for termination and edits. Optional allowedBodyIDs and materialLimits as in review_changes restrict nominal edits and preview. Supply configurationID to search one saved size and preview only its captured overrides. Active values stay unchanged. No document changes. Use preview_study before applying.",
                 ["revision": integer, "requirements": requirementSource, "configurationID": string, "allowedBodyIDs": strings, "materialLimits": materialLimitsSchema,
                  "maxSolutions": ["type": "integer", "minimum": 1, "maximum": 3] as Object,
                  "drivers": ["type": "array", "items": change, "minItems": 1, "maxItems": 3] as Object,
                  "maxTrials": ["type": "integer", "minimum": 2.0, "maximum": 32.0] as Object],
                 requiring: ["revision", "drivers", "requirements"]),
            tool("solve_pair", "Solve two measured goals together by varying two independent unlocked inputs from their current values within bounds (mm, degrees or numbers). Goals use the same bodyIDs and optional clearancePair. Positive absolute tolerances. Poll study_status for termination. Only a measured result satisfying both targets and constraints can be previewed. Local search may not converge.",
                 ["revision": integer, "bodyIDs": strings,
                  "drivers": ["type": "array", "items": driver, "minItems": 2, "maxItems": 2] as Object,
                  "targets": ["type": "array", "items": goal, "minItems": 2, "maxItems": 2] as Object,
                  "maxTrials": ["type": "integer", "minimum": 3.0, "maximum": 32.0] as Object,
                  "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                  "constraints": ["type": "array", "items": interval, "maxItems": 6] as Object],
                 requiring: ["revision", "drivers", "targets"]),
            tool("probe_drivers", "Find which dimensions affect a measured objective. Rebuild both sides of each unlocked independent length separately, using stepMM (default 0.01). Or supply explicit probes with a positive step in mm, degrees or numbers. 1–16 drivers. Poll study_status for signed local effects and slopes. Diagnostic samples only.",
                 ["revision": integer, "objective": metric, "bodyIDs": strings, "stepMM": number,
                  "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                  "probes": ["type": "array", "items": probe, "minItems": 1, "maxItems": 16] as Object],
                 requiring: ["revision", "objective"]),
            tool("check_design", "Optional operatingCases binds transmission inputs to named parameters. Supply other fields from engineering calculation transmission per case. Evaluates worst case (minimum output torque, running margin and retained preload, maxima otherwise). Check 1–6 inclusive metric intervals against assembled bodyIDs (default visible). Use saved densities for mass, center and inertia. A clearancePair must be separated. Optional signed deviations also check all endpoint combinations after edits, up to 32 corners per plan. Reports failures by default when called directly. As a plan step it blocks application on violation unless requirePass is false. Put it after the edits to verify.",
                 checkProperties.merging(["revision": integer, "requirePass": boolean, "operatingCases": transmissionSchema, "constraints": ["type":"array", "items":operatingInterval, "minItems":1, "maxItems":6] as Object]) { _, new in new },
                 requiring: ["revision", "constraints"], readOnly: true),
            tool("tolerance_study", "Rebuild nominal and all 2–32 limit combinations of 1–5 unlocked inputs. Supply signed deviations lower ≤ 0 ≤ upper relative to each current value in mm, degrees or numbers. Poll study_status for corners, measured objective range and effects. Endpoint samples do not bound nonlinear interiors. Diagnostic only.",
                 ["revision": integer, "objective": metric, "bodyIDs": strings,
                  "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 5] as Object,
                  "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                  "constraints": ["type": "array", "items": interval, "maxItems": 6] as Object],
                 requiring: ["revision", "deviations", "objective"]),
            tool("design_study", "Include operatingCases for 1–8 transmission conditions as in check_design, binding fields to parameter names and supplying remaining engineering inputs per condition. materialCost uses selected mass in kg times costPerKg. Rank 1–32 combinations of unlocked drivers in mm, degrees or numbers. Or supply searchTrials (8–512) and exactly [lower,upper] for each axis. A repeatable bounded search refines the best feasible candidate while continuing global exploration. Sampled optimum only. Explicit searchTrials raises the following workload limits by 64× (512 assembly checks, 4096 drive positions). Optional tradeoff selects a second goal for a Pareto frontier. allowedBodyIDs and materialLimits as in review_changes restrict nominal edits and preview (up to 32 material comparisons). Optional verify_design requirements (list or string saved) must pass on each ranked row and again in preview. At most 8 motion checks and 32 tolerance corners across rows. Signed deviations require constraints at every endpoint combination around each row, up to 32 corners total. Uses visible bodies unless bodyIDs supplied. Width/depth/height are X/Y/Z spans. A clearancePair requires separation. Use saved densities for mass. Poll study_status. No changes.",
                 ["revision": integer, "operatingCases": transmissionSchema, "searchTrials": ["type":"integer","minimum":8,"maximum":512] as Object,
                  "axes": ["type": "array", "items": axis, "minItems": 1, "maxItems": 3] as Object,
                  "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 5] as Object,
                  "bodyIDs": strings, "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                  "constraints": ["type": "array", "items": operatingInterval, "maxItems": 6] as Object,
                  "allowedBodyIDs": strings, "materialLimits": materialLimitsSchema,
                  "objective": operatingMetric, "direction": direction, "target": number, "tradeoff": tradeoff, "requirements": requirementSource],
                 requiring: ["revision", "axes", "objective"]),
            tool("goal_seek", "Solve for one continuous unlocked input by bracketed bisection. Specify parameter, lower and upper in mm, degrees or numbers. Supply target and positive tolerance in objective units. Center and inertia use saved densities. Poll study_status. Only a measured feasible result within tolerance may be previewed.",
                 ["revision": integer, "parameter": string, "lower": number, "upper": number, "objective": metric,
                  "target": number, "tolerance": number, "maxTrials": ["type": "integer", "minimum": 2.0, "maximum": 32.0] as Object,
                  "bodyIDs": strings, "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                  "constraints": ["type": "array", "items": interval, "maxItems": 6] as Object],
                 requiring: ["revision", "parameter", "lower", "upper", "objective", "target", "tolerance"]),
            tool("render_study", "Return one native Studio comparison PNG plus panel measurements in reading order. Choose 2–4 panels total. Baseline first by default, then distinct measured row indices, even rejected ones. Uses visible assembled bodies and current camera direction with common framing. No writes.",
                 ["revision": integer, "studyID": string, "includeBaseline": boolean,
                  "preset": choice(StudioSettings.Preset.allCases.map(\.rawValue)),
                  "indices": ["type": "array", "items": integer, "minItems": 1, "maxItems": 4] as Object],
                 requiring: ["revision", "studyID", "indices"], readOnly: true),
            tool("export_study", "Save one offline interactive .html review with the baseline, 1–12 measured study rows, native Studio images, body labels, measurements and sampled tolerance results. Uses visible assembly and current view direction. No model edits. Supply an absolute path.",
                 ["revision": integer, "studyID": string, "title": string, "path": string, "overwrite": boolean,
                  "preset": choice(StudioSettings.Preset.allCases.map(\.rawValue)),
                  "indices": ["type": "array", "items": integer, "minItems": 1, "maxItems": 12] as Object],
                 requiring: ["revision", "studyID", "indices", "path"]),
            tool("study_status", "Read progress, then rankings or diagnostic effects. Values follow axis order. Set includeRows false for just the summary. Check current before preview. Optional offset and limit page the rows, retaining original indices.",
                 ["studyID": string, "includeRows": boolean, "offset":integer, "limit":integer], requiring: ["studyID"], readOnly: true),
            tool("cancel_study", "Cancel the current study without changing the document.", ["studyID": string], requiring: ["studyID"]),
            tool("preview_study", "Rebuild one feasible row by its zero-based index in a native plan preview. Inspect plan_status, then apply_plan or cancel_plan.",
                 ["revision": integer, "studyID": string, "index": integer], requiring: ["revision", "studyID", "index"])
        ]
    }

    func studyCall(_ name: String, _ args: Arguments, in doc: SceneDocument) throws -> Object {
        if ["maccad_repair_design", "maccad_design_study", "maccad_goal_seek", "maccad_tolerance_study", "maccad_probe_drivers", "maccad_solve_pair"].contains(name) {
            try requireRevision(args, in: doc)
            guard doc.designStudy?.task == nil else { throw MCPFailure("Finish or cancel the running study first.") }
            let study = try DesignStudy(args, part: doc.part, probing: name == "maccad_probe_drivers", repairing: name == "maccad_repair_design")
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
        var summary = study.receipt(in: doc.part)
        let offset: Int = try args.optional("offset") ?? 0
        let limit: Int = try args.optional("limit") ?? 512
        guard offset >= 0, (1...512).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit of 1–512.") }
        if try args.optional("includeRows") == false { summary.removeValue(forKey: "rows") }
        else if let rows = summary["rows"] as? [Object] { summary["rows"] = Array(rows.dropFirst(min(offset,rows.count)).prefix(limit)) }
        return summary
    }
}
