import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Small, bounded inverse design problem. Every derivative and proposed step
/// is measured by the same native rebuild path as a design grid.
@MainActor struct PairedGoal {
    struct Driver: Decodable {
        let name: String
        let lower, upper: Double
    }
    struct Target: Decodable {
        let metric: DesignChecks.Metric
        let target, tolerance: Double
    }
    let drivers: [Driver]
    let primary, secondary: Target
    private let start, lower, upper: SIMD2<Double>

    init(_ args: MacCadMCP.Arguments, in manifest: PartManifest) throws {
        let targets: [Target] = try args.required("targets")
        let inputs: [Driver] = try args.required("drivers")
        guard targets.count == 2, targets[0].metric != targets[1].metric,
              targets.allSatisfy({ $0.target.isFinite && $0.tolerance.isFinite && $0.tolerance > 0 }),
              inputs.count == 2, inputs[0].name != inputs[1].name else {
            throw MCPFailure("Choose two distinct drivers and two distinct metrics with positive tolerances.")
        }
        let values = try manifest.parameterValues()
        let positions = try inputs.map { d -> Double in
            guard let p = manifest.parameters?.first(where: { $0.name == d.name }),
                  !manifest.isParameterLocked(d.name), try p.formula.references().isEmpty, let v = values[d.name] else {
                throw MCPFailure("Choose an unlocked independent input instead of “\(d.name)”.")
            }
            let center = p.kind == .angle ? v.value * 180 / .pi : v.value
            guard d.lower < d.upper, (d.upper - d.lower).isFinite, (d.lower...d.upper).contains(center) else {
                throw MCPFailure("Supply increasing finite bounds including the current \(d.name) value of \(center).")
            }
            return center
        }
        drivers = inputs
        primary = targets[0]
        secondary = targets[1]
        start = SIMD2(positions[0], positions[1])
        lower = SIMD2(inputs[0].lower, inputs[1].lower)
        upper = SIMD2(inputs[0].upper, inputs[1].upper)
    }

    func residual(_ reading: DesignChecks.Reading) throws -> SIMD2<Double> {
        func error(_ t: Target) throws -> Double {
            guard let value = reading.values[t.metric] else { throw MCPFailure("Missing paired goal measurement.") }
            let residual = (value - t.target) / t.tolerance
            guard residual.isFinite else { throw MCPFailure("Paired goal error is outside the numeric range.") }
            return residual
        }
        return try SIMD2(error(primary), error(secondary))
    }

    func solve(from base: DesignChecks.Reading, limit: Int,
               evaluate: ([Double]) async throws -> DesignChecks.Reading?) async throws -> String {
        var x = start, r = try residual(base)
        func norm(_ v: SIMD2<Double>) -> Double { max(abs(v.x), abs(v.y)) }
        if norm(r) <= 1 { return base.problems.isEmpty ? "alreadySatisfied" : "constraintConflict" }
        let span = upper - lower
        var remaining = limit
        var stop = "trialLimit"
        func sample(_ input: SIMD2<Double>) async throws -> SIMD2<Double>? {
            try Task.checkCancellation()
            guard remaining > 0 else { return nil }
            remaining -= 1
            guard let result = try await evaluate([input.x, input.y]) else {
                stop = "invalidTrial"
                return nil
            }
            let delta = try residual(result)
            if norm(delta) <= 1 {
                stop = result.problems.isEmpty ? "converged" : "constraintConflict"
                return nil
            }
            return delta
        }
        while remaining > 0 {
            var columns = [SIMD2<Double>]()
            for i in 0..<2 {
                // Probe toward the roomier bound. Express the derivative per
                // fraction of the available travel so different units can mix.
                var probe = x
                let sign = upper[i] - x[i] >= x[i] - lower[i] ? 1.0 : -1.0
                probe[i] += sign * span[i] * 0.001
                guard probe[i] != x[i], probe[i] >= lower[i], probe[i] <= upper[i] else { return "precisionLimit" }
                guard let value = try await sample(probe) else { return stop }
                columns.append((value - r) / ((probe[i] - x[i]) / span[i]))
            }
            let a = columns[0], b = columns[1]
            let det = a.x * b.y - b.x * a.y
            guard det.isFinite, abs(det) > 1e-10 * norm(a) * norm(b) else { return "singular" }
            let step = SIMD2(r.y * b.x - r.x * b.y, r.x * a.y - r.y * a.x) / det
            guard step.x.isFinite, step.y.isFinite else { return "precisionLimit" }
            // Backtrack a poor Newton step. Stop on an invalid rebuild rather
            // than fitting a curve through unmeasured geometry.
            var scale = 1.0 / max(1, norm(step))
            var improved = false
            for _ in 0..<8 {
                let proposal = simd_clamp(x + step * scale * span, lower, upper)
                guard proposal != x else { return "stalled" }
                guard let value = try await sample(proposal) else { return stop }
                if norm(value) < norm(r) {
                    x = proposal
                    r = value
                    improved = true
                    break
                }
                scale /= 2
            }
            if !improved { return "stalled" }
        }
        return stop
    }
}
