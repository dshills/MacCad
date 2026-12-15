import Foundation
import MacCadCore

/// A discrete edit costs one per allowed increment, regardless of its units.
/// Only the best prefixes need to be retained. Every later extension has
/// nonnegative cost and a prefix can always be extended with zero changes.
@MainActor struct RepairSearch {
    struct Driver: Decodable {
        let name: String
        let step: Double
        let decrease: Int?
        let increase: Int?
    }

    struct Candidate {
        var offsets = [Int]()
        var values = [Double]()
        var steps = 0
        var changes = 0

        static func precedes(_ lhs: Self, _ rhs: Self) -> Bool {
            if lhs.steps != rhs.steps { return lhs.steps < rhs.steps }
            if lhs.changes != rhs.changes { return lhs.changes < rhs.changes }
            for (a, b) in zip(lhs.offsets, rhs.offsets) where a != b {
                return abs(a) == abs(b) ? a < b : abs(a) > abs(b)
            }
            return false
        }
    }

    let candidates: [Candidate]
    let solutionLimit: Int
    let space: Int
    let drivers: [Driver]

    init(_ args: MacCadMCP.Arguments, in manifest: PartManifest, checks: DesignRequirements, materialBodies: Int = 0) throws {
        drivers = try args.required("drivers")
        let requested: Int = try args.optional("maxTrials") ?? 16
        guard (2...32).contains(requested), (1...3).contains(drivers.count),
              Set(drivers.map(\.name)).count == drivers.count else {
            throw MCPFailure("Use 1–3 distinct repair drivers and 2–32 trials including the current design.")
        }
        solutionLimit = try args.optional("maxSolutions") ?? 1
        guard (1...3).contains(solutionLimit) else { throw MCPFailure("Request one to three repair options.") }
        var limit = requested
        for (cost, budget) in [(materialBodies, 32), (checks.probeCount, 32), (checks.pinCount, 128), (checks.assemblyCount, 8 * solutionLimit), (checks.driveSamples, 64),
                               (checks.travelCount, 8), (checks.cornerCount, 32)] where cost > 0 {
            limit = min(limit, budget / cost)
        }
        guard limit >= 2 else {
            throw MCPFailure("The checks exceed the study budget for a baseline and one edit. Reduce the number of samples or checks.")
        }
        let current = try manifest.parameterValues()
        var rows = [Candidate()], count = 1
        for driver in drivers {
            let down = driver.decrease ?? 1, up = driver.increase ?? 1
            guard (0...16).contains(down), (0...16).contains(up), down + up > 0,
                  driver.step.isFinite, driver.step > 0, let start = current[driver.name]?.studyValue else {
                throw MCPFailure("Use an existing parameter, positive step and 0–16 steps per direction with at least one permitted change.")
            }
            let offsets = Array(-down...up)
            // Arithmetic on the authored decimal literals keeps a 40.06 mm
            // bore plus one 0.02 mm step editable as “40.08 mm”.
            let locale = Locale(identifier: "en_US_POSIX")
            let values = offsets.map { offset -> Double in
                guard offset != 0 else { return start }
                if let initial = Decimal(string: String(start), locale: locale),
                   let step = Decimal(string: String(driver.step), locale: locale) {
                    let result = initial + Decimal(offset) * step
                    if !result.isNaN, let value = Double(NSDecimalNumber(decimal: result).stringValue) { return value }
                }
                return start + Double(offset) * driver.step
            }
            guard values.allSatisfy(\.isFinite), Set(values).count == values.count else {
                throw MCPFailure("Choose a step that gives distinct finite values for \(driver.name).")
            }
            count *= offsets.count
            var next = [Candidate]()
            for prefix in rows {
                for (offset, value) in zip(offsets, values) {
                    next.append(Candidate(offsets: prefix.offsets + [offset], values: prefix.values + [value],
                                          steps: prefix.steps + abs(offset), changes: prefix.changes + (offset == 0 ? 0 : 1)))
                }
            }
            rows = Array(next.sorted(by: Candidate.precedes).prefix(limit))
        }
        candidates = rows
        space = count
    }

    func edits(at index: Int) -> [MacCadMCP.Object] {
        let row = candidates[index]
        return drivers.indices.compactMap { i in
            guard row.offsets[i] != 0 else { return nil }
            return ["name": drivers[i].name, "from": candidates[0].values[i], "to": row.values[i], "steps": row.offsets[i]]
        }
    }
}
