import Foundation
import MacCadCore

/// Search discrete shop increments. For two inputs, eight assessments cover
/// up to 255 choices without exceeding the 32-corner rebuild budget.
@MainActor struct ToleranceBudget {
    typealias Object = MacCadMCP.Object
    let maximum: Int
    let increments: [DesignStudy.Deviation]
    private let requirement: Object

    init(_ args: MacCadMCP.Arguments) throws {
        maximum = try args.required("maxMultiple")
        increments = try args.required("increments")
        let bound = try Self.limit(for: increments.count)
        guard (1...bound).contains(maximum) else {
            throw MCPFailure("For \(increments.count) inputs, use maxMultiple between 1 and \(bound) to stay within 32 corners.")
        }
        requirement = args.values.filter { ["name", "bodyIDs", "clearancePair", "constraints"].contains($0.key) }
        _ = try DesignRequirements(.init(values: ["requirements": [requirement]]))
    }

    static func limit(for count: Int) throws -> Int {
        guard (1...4).contains(count) else { throw MCPFailure("Choose 1–4 tolerance increments.") }
        return (1 << min(8, 32 / (1 << count))) - 1
    }

    func run(_ source: MacCadMCP.InspectionSource, geometry: GeometryService) async throws -> Object {
        func group(_ multiplier: Int) -> Object {
            var item = requirement
            item["deviations"] = increments.map { step -> Object in
                ["name": step.name, "lower": step.lower * Double(multiplier), "upper": step.upper * Double(multiplier)]
            }
            return item
        }

        let part = source.part
        let largest = try DesignChecks(.init(values: group(maximum)), in: part)
        let nominal = try await largest.measure(part, geometry: geometry)
        try source.validate()
        var report = source.details
        report["nominal"] = nominal.object
        report["maxMultiple"] = maximum
        report["cornersPerTrial"] = largest.cornerCount
        guard nominal.problems.isEmpty else {
            report["status"] = "nominalFailed"
            return report
        }

        // A passing lower bound and a failing upper bound converge to
        // adjacent multiples. Neither sentinel is a recommended tolerance.
        var lower = 0, upper = maximum + 1
        var trials = [Object]()
        while upper - lower > 1 {
            let multiple = (lower + upper) / 2
            let checks = try DesignChecks(.init(values: group(multiple)), in: part)
            let result = try await checks.assess(source, geometry: geometry, requirePass: false)
            let failed = result.corners.indices.filter { result.corners[$0]["passed"] as? Bool != true }
            trials.append(["multiple": multiple, "passed": result.passed, "failedCorners": failed])
            if result.corners.contains(where: { $0["error"] != nil }) {
                // An unresolved rebuild or measurement is not evidence of
                // a limit violation. Do not infer a budget from missing data.
                report["status"] = "inconclusive"
                report["unresolved"] = result.object
                report["trials"] = trials
                return report
            }
            if result.passed {
                lower = multiple
                report["passing"] = result.object
            } else {
                upper = multiple
                report["failing"] = result.object
            }
        }
        report["trials"] = trials
        report["status"] = lower == 0 ? "firstStepFailed" : lower == maximum ? "atLimit" : "bracketed"
        if upper <= maximum { report["failingMultiple"] = upper }
        if lower > 0 {
            report["passingMultiple"] = lower
            report["requirements"] = [group(lower)]
        }
        return report
    }
}

extension MacCadMCP {
    static var toleranceBudgetTool: Tool {
        var properties = checkProperties
        properties["deviations"] = nil
        properties["increments"] = ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 4] as Object
        properties["maxMultiple"] = ["type": "integer", "minimum": 1.0, "maximum": 255.0] as Object
        properties["name"] = string
        properties["revision"] = integer
        properties["planId"] = string
        properties["studyID"] = string
        properties["index"] = integer
        return tool("tolerance_budget", "Find a passing common multiple of signed machining increments for one named check. Bisect integer multiples on the current design, ready planId or studyID and index. Test nominal and all corners. Assumes widening eventually fails monotonically, does not bound interiors. maxMultiple up to 255 for 1–2 drivers, 15 for 3, 3 for 4. Reuse returned requirements with verify_design or apply_plan.",
                    properties, requiring: ["revision", "name", "increments", "maxMultiple", "constraints"], readOnly: true)
    }
}
