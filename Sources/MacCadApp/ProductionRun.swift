import Foundation
import MacCadCore

/// MOD-172. A lot uses one paired shop row per assembly and one standardized draw
/// per synthetic setup. Draws are independent between units, including replays.
struct ProductionRun: Sendable {
    struct Process: Codable, Equatable, Sendable {
        var column: String?
        var ppmPerC: Double?
        var weight: Double?
        var locked: Bool?
        var triangular: Bool?
        var fixed: Bool { locked == true || column != nil }
    }
    struct Settings: Codable, Equatable, Sendable {
        var processes = [Process]()
        var temperatureChangeC = 0.0
        var precisionPP = 0.0
        var targetYield = 99.0
        var shiftLimitMM = 0.0
        var optimize = false
    }
    struct Clearance: Sendable {
        let gapMM, requiredMM: Double
        let overlap: Bool
    }
    struct Adjustment: Codable, Equatable, Sendable {
        var scale: [Double]
        var shiftMM: [Double]
    }
    enum Outcome: String, Codable, CaseIterable, Sendable {
        case pass, below, above, thermal, clearance
        var label: String {
            switch self {
            case .pass: "In range"
            case .below: "Below minimum"
            case .above: "Above maximum"
            case .thermal: "Thermal excursion"
            case .clearance: "Motion clearance"
            }
        }
    }
    struct Unit: Encodable, Sendable {
        let index: Int, outcome: Outcome, row: Int?
        let coldMM, hotMM: Double
        let minimumGapMM, peakPreloadN: Double?
        let deviationsMM, hotDeviationsMM: [Double]
    }
    struct Summary: Encodable, Sendable {
        let samples, passed: Int
        let yieldPercent: Double, confidence95Percent: SIMD2<Double>
        let precisionReached: Bool?
        let counts: [String: Int]
        let meanMM, sigmaMM: Double
        let bins: [Int], binLimitsMM: SIMD2<Double>
        let examples: [Unit]
        let envelopeMM: SIMD2<Double>, worstCasePass: Bool
        func meets(_ target: Double) -> Bool { confidence95Percent.x >= target }
    }

    let study: StackAnalysis.Study
    let spans: [StackAnalysis.Span]
    let settings: Settings
    let clearance: Clearance?
    let nominal: Double
    private let rows: [[Double]]
    private let columns: [Int?], group: [Int], growth: [Double]
    var original: Adjustment {
        .init(scale: .init(repeating: 1, count: spans.count), shiftMM: .init(repeating: 0, count: spans.count))
    }

    init(study: StackAnalysis.Study, spans: [StackAnalysis.Span], settings: Settings,
         columns: [Int?] = [], rows: [[Double]] = [], clearance: Clearance? = nil) throws {
        try study.validate()
        guard spans.map(\.term) == study.terms, settings.processes.count == spans.count,
              (0...100).contains(settings.precisionPP), (0.001...100).contains(settings.targetYield),
              (-500...500).contains(settings.temperatureChangeC), (0...1000).contains(settings.shiftLimitMM)
        else { throw MCPFailure("Check the process count, yield, precision, thermal range and allowed shift.") }
        let mapping = columns.isEmpty ? [Int?](repeating: nil, count: spans.count) : columns
        guard mapping.count == spans.count, mapping.compactMap({ $0 }).isEmpty == rows.isEmpty else {
            throw MCPFailure("Assign a measured column to at least one dimension, or clear the measurements.")
        }
        var indices = [Int](), setups = [String:Int](), factors = [Double]()
        for (i, span) in spans.enumerated() {
            let process = settings.processes[i], coefficient = process.ppmPerC ?? 0
            guard (0.001...1000000).contains(process.weight ?? 1), (-1000...1000).contains(coefficient),
                  span.lengthMM + span.term.deviationsMM.x > 0 else {
                throw MCPFailure("Check dimension \(i+1) for nonpositive length, expansion or cost weight.")
            }
            guard (mapping[i] != nil) == (process.column != nil) else { throw MCPFailure("Check the measured column mapping.") }
            if let c = mapping[i] {
                guard span.term.processGroup == nil, process.triangular != true,
                      rows.allSatisfy({ $0.indices.contains(c) && $0[c].isFinite && span.lengthMM + $0[c] > 0 })
                else { throw MCPFailure("Measured term \(i+1) needs positive lengths and no synthetic process group or triangular override.") }
            }
            if let name = span.term.processGroup {
                let j = setups[name] ?? i
                guard (settings.processes[j].triangular == true) == (process.triangular == true) else {
                    throw MCPFailure("All members of a shared process must use the same variation model.")
                }
                setups[name] = j
                indices.append(j)
            } else { indices.append(i) }
            factors.append(coefficient * settings.temperatureChangeC * 1e-6)
        }
        self.study = study; self.spans = spans; self.settings = settings; self.clearance = clearance
        self.rows = rows; self.columns = mapping; group = indices; growth = factors
        nominal = spans.reduce(0) { $0 + $1.sign * $1.lengthMM }
    }

    private func draw(_ rng: inout StackAnalysis.Generator, into deviations: inout [Double],
                      standardized z: inout [Double]) -> Int? {
        let row = rows.isEmpty ? nil : min(Int(rng.uniform() * Double(rows.count)), rows.count - 1)
        for i in spans.indices {
            if let c = columns[i], let row { deviations[i] = rows[row][c]; continue }
            let term = spans[i].term
            if group[i] == i {
                z[i] = settings.processes[i].triangular == true ? rng.uniform() - rng.uniform() :
                    rng.draw(term.distribution ?? study.distribution)
            }
            deviations[i] = (term.deviationsMM.x + term.deviationsMM.y) * 0.5 + z[group[i]] * spans[i].halfWidth
        }
        return row
    }

    struct Reading {
        let cold, hot: Double
        let gap: Double?
        let outcome: Outcome
    }
    func reading(_ deviations: [Double], _ change: Adjustment) -> Reading {
        var offset = 0.0, expansion = 0.0
        for i in spans.indices {
            let d = deviations[i] * change.scale[i] + change.shiftMM[i]
            offset += spans[i].sign * d
            expansion += spans[i].sign * (spans[i].lengthMM + d) * growth[i]
        }
        let cold = nominal + offset, hot = cold + expansion
        let gap = clearance.map { $0.gapMM + offset + min(0, expansion) }
        let outcome: Outcome
        if cold < study.targetMM.x { outcome = .below }
        else if cold > study.targetMM.y { outcome = .above }
        else if hot < study.targetMM.x || hot > study.targetMM.y { outcome = .thermal }
        else if let clearance, let gap, clearance.overlap || gap <= 0 || gap < clearance.requiredMM { outcome = .clearance }
        else { outcome = .pass }
        return Reading(cold: cold, hot: hot, gap: gap, outcome: outcome)
    }

    func limits(_ change: Adjustment) -> (SIMD2<Double>, Bool) {
        var cold = SIMD2<Double>.zero, hot = cold
        for i in spans.indices {
            let s = spans[i], d = s.term.deviationsMM * change.scale[i] + change.shiftMM[i]
            let signed = (s.sign > 0 ? d : -SIMD2(d.y,d.x)) + s.lengthMM * s.sign
            cold += signed
            hot += signed * (1 + growth[i])
        }
        let range = SIMD2(min(cold.x, hot.x), max(cold.y, hot.y))
        let motionOK = clearance.map { !$0.overlap && $0.gapMM + (range.x - nominal) > 0 && $0.gapMM + (range.x - nominal) >= $0.requiredMM } ?? true
        return (range, motionOK && range.x >= study.targetMM.x - 1e-12 && range.y <= study.targetMM.y + 1e-12)
    }

    /// Invert binomial Chernoff bounds. Allocate error across both tails and
    /// every scheduled look so optional stopping cannot inflate confidence.
    static func interval(passed: Int, total: Int, looks: Int) -> SIMD2<Double> {
        let p = Double(passed) / Double(total), cutoff = log(2 * Double(looks) / 0.05) / Double(total)
        func edge(_ end: Double) -> Double {
            var inside = p, outside = end
            for _ in 0..<50 {
                let q = (inside + outside) / 2
                if q == 0 || q == 1 { break }
                var divergence = p > 0 ? p * log(p / q) : 0
                if p < 1 { divergence += (1-p) * log((1-p) / (1-q)) }
                if divergence > cutoff { outside = q } else { inside = q }
            }
            return outside * 100
        }
        return SIMD2(edge(0), edge(1))
    }

    func simulate(_ change: Adjustment, seed: UInt64, replay: Int? = nil, comparisons: Int = 1) throws -> Summary {
        let adaptive = settings.precisionPP > 0
        var checkpoints = [Int]()
        if adaptive {
            var k = 1000
            while k < study.samples { checkpoints.append(k); k *= 2 }
        }
        checkpoints.append(study.samples)
        var rng = StackAnalysis.Generator(state: seed)
        var values = [Double](), counts = [String:Int](), examples = [Unit]()
        var mean = 0.0, m2 = 0.0, interval = SIMD2<Double>.zero, reached = false
        var d = change.shiftMM, z = d
        values.reserveCapacity(study.samples)
        for end in checkpoints {
            for i in values.count..<end {
                if i % 256 == 0 { try Task.checkCancellation() }
                let row = draw(&rng, into: &d, standardized: &z)
                let r = reading(d, change), key = r.outcome.rawValue
                if counts[key] == nil || replay == i + 1 {
                    let cold = d.indices.map { d[$0] * change.scale[$0] + change.shiftMM[$0] }
                    let hot = cold.indices.map { cold[$0] + (spans[$0].lengthMM + cold[$0]) * growth[$0] }
                    examples.append(Unit(index: i+1, outcome: r.outcome, row: row.map { $0+1 }, coldMM: r.cold, hotMM: r.hot,
                                         minimumGapMM: r.gap, peakPreloadN: study.stiffnessNPerMM.map { max(0,-min(r.cold,r.hot)) * $0 },
                                         deviationsMM: cold, hotDeviationsMM: hot))
                }
                counts[key, default: 0] += 1
                let delta = r.cold - mean
                values.append(r.cold)
                mean += delta / Double(i+1)
                m2 += delta * (r.cold - mean)
            }
            interval = Self.interval(passed: counts["pass",default:0], total: end, looks: checkpoints.count * comparisons)
            if adaptive && (interval.y - interval.x) / 2 <= settings.precisionPP { reached = true; break }
        }
        if let replay, !(1...values.count).contains(replay) { throw MCPFailure("Choose a unit between 1 and \(values.count).") }
        let low = values.min()!, high = values.max()!
        var bins = [Int](repeating: 0, count: 52)
        for value in values { bins[high == low ? 26 : min(51,Int(52 * ((value-low)/(high-low))))] += 1 }
        let bounds = limits(change), passed = counts["pass",default:0]
        return Summary(samples: values.count, passed: passed, yieldPercent: Double(passed) * 100 / Double(values.count),
                       confidence95Percent: interval, precisionReached: adaptive ? reached : nil, counts: counts,
                       meanMM: mean, sigmaMM: sqrt(max(0,m2 / Double(values.count))), bins: bins,
                       binLimitsMM: SIMD2(low, high), examples: examples, envelopeMM: bounds.0, worstCasePass: bounds.1)
    }
}

extension ProductionRun {
    struct Option: Encodable, Sendable {
        let change: Adjustment
        let proposedTerms: [StackAnalysis.Term]
        let relativeCost: Double
        let validationSeed: Int
        let validation: Summary
        let meetsTarget: Bool
    }

    /// Shortlist with common random numbers. Never report that training yield as
    /// validation. Compare finalists with fresh draws and simultaneous intervals.
    func optimize() throws -> [Option] {
        let adjustable = spans.indices.filter { !settings.processes[$0].fixed }
        guard !adjustable.isEmpty else { return [] }
        let weights = settings.processes.map { $0.weight ?? 1 }
        let costBase = weights.reduce(0,+)
        let pilotCount = min(2048,study.samples)
        var rng = StackAnalysis.Generator(state: UInt64(study.seed) ^ 0x9b0367d87ba03217)
        var d = original.shiftMM, z = d, pilots = [[Double]]()
        for _ in 0..<pilotCount {
            _ = draw(&rng, into: &d, standardized: &z)
            pilots.append(d)
        }
        struct Candidate {
            let change: Adjustment, cost: Double, hits: Int
        }
        var candidates = [Candidate]()
        let targetHits = Int(ceil(settings.targetYield * Double(pilotCount) / 100))
        func rank(_ a: Candidate, _ b: Candidate) -> Bool {
            if min(targetHits, a.hits) != min(targetHits, b.hits) { return a.hits > b.hits }
            if a.cost != b.cost { return a.cost < b.cost }
            return a.hits > b.hits
        }
        // One change at a time plus a second pass around the most promising recipe.
        func evaluate(_ change: Adjustment) throws {
            try Task.checkCancellation()
            if change == original || candidates.contains(where: { $0.change == change }) { return }
            var cost = 0.0
            for i in spans.indices {
                let limits = spans[i].term.deviationsMM * change.scale[i]
                guard spans[i].lengthMM + change.shiftMM[i] + limits.x > 0,
                      limits.x >= -1e6, limits.y <= 1e6 else { return }
                cost += weights[i] / change.scale[i]
            }
            var hits = 0
            for sample in pilots where reading(sample,change).outcome == .pass { hits += 1 }
            candidates.append(Candidate(change: change, cost: cost / costBase, hits: hits))
        }
        let active = adjustable.filter { spans[$0].halfWidth > 0 }
        let target = (study.targetMM.x + study.targetMM.y) / 2
        let average = pilots.reduce(0.0) { sum, sample in
            let r = reading(sample, original)
            return sum + (r.cold + r.hot) / 2
        } / Double(pilotCount)
        let correction = min(settings.shiftLimitMM, max(-settings.shiftLimitMM, target - average))
        for scale in [0.25,0.5,0.75,1.25,1.5,2.0] {
            var change = original
            for i in active { change.scale[i] = scale }
            try evaluate(change)
        }
        for pass in 0...1 {
            let base = pass == 0 ? original : candidates.sorted(by: rank).first?.change ?? original
            for i in adjustable {
                if spans[i].halfWidth > 0 {
                    for scale in [0.25,0.5,0.75,1.0,1.25,1.5,2.0] {
                        var change = base
                        change.scale[i] = scale
                        try evaluate(change)
                    }
                }
                if settings.shiftLimitMM > 0 && !base.shiftMM.contains(where: { $0 != 0 }) {
                    for offset in [correction, -settings.shiftLimitMM, settings.shiftLimitMM] {
                        var change = base
                        change.shiftMM[i] = offset * spans[i].sign
                        try evaluate(change)
                    }
                }
            }
        }
        let seed = study.seed ^ 0x4259f6b1
        let finalists = candidates.sorted(by: rank).prefix(3)
        return try finalists.map { candidate in
            let summary = try simulate(candidate.change, seed: UInt64(seed), comparisons: finalists.count)
            var terms = study.terms
            for i in terms.indices { terms[i].deviationsMM *= candidate.change.scale[i] }
            return Option(change: candidate.change, proposedTerms: terms, relativeCost: candidate.cost,
                          validationSeed: seed, validation: summary, meetsTarget: summary.meets(settings.targetYield))
        }.sorted {
            if $0.meetsTarget != $1.meetsTarget { return $0.meetsTarget }
            if $0.meetsTarget && $0.relativeCost != $1.relativeCost { return $0.relativeCost < $1.relativeCost }
            return $0.validation.confidence95Percent.x > $1.validation.confidence95Percent.x
        }
    }
}
