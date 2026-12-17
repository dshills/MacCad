import Foundation
import MacCadCore

// Score comparable ride, heave and steering samples from the same neutral study.
// Every target has an explicit scale so that force in N cannot swamp an angle in degrees.
private struct AxleComparison: Sendable {
    enum Metric: String, CaseIterable, Codable, Sendable {
        case wheelRateNPerMM, camberGainDegreesPerMM
        case toeChangeDegrees, camberDegrees, casterDegrees, compressionMM, motionRatio, wheelForceN, tireGapMM
        func measure(_ corner: SuspensionStudy.Corner, neutral: SuspensionStudy.Corner) -> Double {
            switch self {
            case .wheelRateNPerMM: corner.wheelRateNPerMM
            case .camberGainDegreesPerMM: corner.camberGainDegreesPerMM
            case .toeChangeDegrees: abs(corner.toeDegrees - neutral.toeDegrees)
            case .camberDegrees: corner.camberDegrees
            case .casterDegrees: corner.casterDegrees
            case .compressionMM: corner.compressionMM
            case .motionRatio: corner.motionRatio
            case .wheelForceN: corner.wheelForceN
            case .tireGapMM: corner.tireGapMM
            }
        }
    }
    struct Goal: Decodable, Sendable {
        let metric: Metric
        let minimum, maximum, target, scale: Double?
    }
    struct Trial: Sendable {
        let name: String
        let study: SuspensionStudy
    }
    struct Range: Encodable, Sendable {
        var minimum = Double.infinity, maximum = -Double.infinity
        mutating func record(_ x: Double) {
            minimum = min(minimum, x)
            maximum = max(maximum, x)
        }
    }
    struct Result: Encodable, Sendable {
        let name: String
        var limits: [String: Range] = [:]
        var violations: [String] = []
        var score: Double?
    }
    let trials: [Trial]
    let goals: [Goal]
    let racks: [Double]
    let travel, speed: Double
    let count: Int

    func run() throws -> [Result] {
        var rows = [Result]()
        for trial in trials {
            try Task.checkCancellation()
            var row = Result(name: trial.name)
            do {
                var spans = Dictionary(uniqueKeysWithValues: Metric.allCases.map { ($0, Range()) })
                for rack in racks {
                    let neutral = try trial.study.pose(rack: rack, speed: speed)
                    let samples = try trial.study.sweep(travel: travel, rack: rack, count: count, speed: speed)
                    for sample in samples {
                        for metric in Metric.allCases {
                            spans[metric]?.record(metric.measure(sample.positive, neutral: neutral.positive))
                            spans[metric]?.record(metric.measure(sample.negative, neutral: neutral.negative))
                        }
                    }
                }
                row.limits = Dictionary(uniqueKeysWithValues: spans.map { ($0.key.rawValue, $0.value) })
                if let gap = spans[.tireGapMM], gap.minimum < trial.study.setup.minimumGap {
                    row.violations.append("Below the study minimum tire gap.")
                }
                var score = 0.0
                for goal in goals {
                    guard let span = spans[goal.metric] else { continue }
                    if let low = goal.minimum, span.minimum < low {
                        row.violations.append("\(goal.metric.rawValue) below \(low)")
                    }
                    if let high = goal.maximum, span.maximum > high {
                        row.violations.append("\(goal.metric.rawValue) above \(high)")
                    }
                    if let target = goal.target, let scale = goal.scale {
                        score += max(abs(span.minimum-target), abs(span.maximum-target)) / scale
                    }
                }
                if row.violations.isEmpty { row.score = score }
            } catch is CancellationError { throw CancellationError() }
            catch { row.violations.append(error.localizedDescription) }
            rows.append(row)
        }
        return rows.sorted {
            let a = $0.score ?? .infinity, b = $1.score ?? .infinity
            return a == b ? $0.name < $1.name : a < b
        }
    }
}

extension MacCadMCP {
    static func comparisonSchema(_ points: Object) -> Object {
        let candidate = modelingObject(["name": string, "points": points, "springNPerMM": number,
                                        "preloadN": number, "dampingNsPerMM": number], requiring: ["name"])
        let goal = modelingObject(["metric": choice(AxleComparison.Metric.allCases.map(\.rawValue)),
                                   "minimum": number, "maximum": number, "target": number, "scale": number],
                                  requiring: ["metric"])
        return modelingObject([
            "candidates": ["type":"array","items":candidate,"minItems":1,"maxItems":32] as Object,
            "goals": ["type":"array","items":goal,"minItems":1,"maxItems":7] as Object,
            "racks": ["type":"array","items":number,"minItems":1,"maxItems":7] as Object
        ], requiring: ["candidates", "goals"])
    }

    func compareAxle(_ args: Arguments, study: SuspensionStudy) async throws -> Any {
        let config = Arguments(values: try args.object("comparison"))
        let goals: [AxleComparison.Goal] = try config.required("goals")
        let racks: [Double] = try config.optional("racks") ?? [0]
        let travel: Double = try args.optional("travel") ?? 25
        let count: Int = try args.optional("count") ?? 21
        let speed: Double = try args.optional("speed") ?? 0
        let candidates = try config.array("candidates")
        guard (1...32).contains(candidates.count), (1...7).contains(racks.count),
              racks.allSatisfy({ abs($0) <= 500 }), (3...101).contains(count), !count.isMultiple(of: 2),
              (0.01...500).contains(travel), abs(speed) <= 100_000 else {
            throw MCPFailure("Compare 1–32 candidates at 1–7 rack positions within ±500 mm and 3–101 odd travel samples.")
        }
        guard !goals.isEmpty, Set(goals.map(\.metric)).count == goals.count,
              goals.contains(where: { $0.target != nil }),
              goals.allSatisfy({ goal in
                  (goal.minimum ?? -.infinity) <= (goal.maximum ?? .infinity)
                  && ((goal.target != nil && (goal.scale ?? 0) >= 1e-9)
                      || (goal.target == nil && goal.scale == nil && (goal.minimum != nil || goal.maximum != nil)))
              }) else {
            throw MCPFailure("Use one goal per metric. Supply ordered limits or a target with scale ≥ 1e-9. Include at least one target.")
        }
        var baseline = study
        baseline.bindings = []
        var trials = [AxleComparison.Trial(name: "Baseline", study: baseline)]
        for candidate in candidates {
            guard let fields = candidate as? Object else { throw MCPFailure("Use named candidate objects.") }
            let patch = Arguments(values: fields)
            let name: String = try patch.required("name")
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, name.count <= 80,
                  !trials.contains(where: { $0.name == name }) else {
                throw MCPFailure("Use distinct names of 1–80 characters. Baseline is reserved.")
            }
            var trial = study
            if fields["points"] != nil {
                let points = Arguments(values: try patch.object("points"))
                for (key, path) in SuspensionStudy.Hardpoints.controls where points.values[key] != nil {
                    trial.points[keyPath: path] = try points.required(key)
                }
            }
            trial.setup.springNPerMM = try patch.optional("springNPerMM") ?? study.setup.springNPerMM
            trial.setup.preloadN = try patch.optional("preloadN") ?? study.setup.preloadN
            trial.setup.dampingNsPerMM = try patch.optional("dampingNsPerMM") ?? study.setup.dampingNsPerMM
            trial.bindings = []
            trials.append(.init(name: name, study: trial))
        }
        let comparison = AxleComparison(trials: trials, goals: goals, racks: racks,
                                        travel: travel, speed: speed, count: count)
        let task = Task.detached(priority: .userInitiated) { try comparison.run() }
        let ranked = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        return try json(ranked)
    }
}
