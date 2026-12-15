import Foundation
import MacCadCore

/// A reusable set of checks. Keep the input independent of the window, plan
/// and revision so a client can run the same tests again after reopening.
@MainActor struct DesignRequirements {
    typealias Object = MacCadMCP.Object
    private let groups: [(name: String, args: MacCadMCP.Arguments)]

    init(_ args: MacCadMCP.Arguments) throws {
        let entries = try args.array("requirements")
        guard (1...16).contains(entries.count) else { throw MCPFailure("Use 1–16 named requirements.") }
        var names = Set<String>(), corners = 0
        groups = try entries.map { entry in
            guard let object = entry as? Object else { throw MCPFailure("Supply a named requirement.") }
            let item = MacCadMCP.Arguments(values: object)
            let rawName: String = try item.required("name")
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...100).contains(name.count), names.insert(name.lowercased()).inserted else {
                throw MCPFailure("Use distinct requirement names of 1–100 characters.")
            }
            if object["deviations"] != nil {
                let count = try item.array("deviations").count
                guard (1...5).contains(count) else { throw MCPFailure("Use 1–5 toleranced inputs per requirement.") }
                corners += 1 << count
                guard corners <= 32 else { throw MCPFailure("Check at most 32 tolerance corners across all requirements.") }
            }
            return (name, item)
        }
    }

    func verify(_ source: MacCadMCP.InspectionSource, geometry: GeometryService, requirePass: Bool) async throws -> Object {
        let part = source.part
        var report = source.details
        var results = [Object](), failed = [String]()
        for (name, input) in groups {
            try source.validate()
            var row: Object
            do {
                let checks = try DesignChecks(input, in: part)
                let result = try await checks.assess(source, geometry: geometry, requirePass: requirePass)
                row = result.object
                if !result.passed { failed.append(name) }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try source.validate()
                let message = String(error.localizedDescription.prefix(512))
                if requirePass { throw MCPFailure("\(name) — \(message)") }
                row = ["passed": false, "error": message]
                failed.append(name)
            }
            row["name"] = name
            results.append(row)
        }
        try source.validate()
        report["passed"] = failed.isEmpty
        report["failed"] = failed
        report["results"] = results
        return report
    }
}

extension DesignChecks {
    func assess(_ source: MacCadMCP.InspectionSource, geometry: GeometryService, requirePass: Bool) async throws -> Assessment {
        let result = try await assess(in: source.part, geometry: geometry, requirePass: requirePass) { manifest in
            try source.validate()
            return try await PartHistory.evaluateParameters(manifest, from: source.part, geometry: geometry)
        }
        try source.validate()
        return result
    }
}

extension MacCadMCP {
    static var deviationSchema: Object {
        modelingObject(["name": string, "lower": number, "upper": number], requiring: ["name", "lower", "upper"])
    }

    static var checkProperties: Object {
        let interval = modelingObject(["metric": choice(DesignChecks.Metric.allCases.map(\.rawValue)),
                                       "minimum": number, "maximum": number], requiring: ["metric"])
        return ["bodyIDs": strings,
                "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 5] as Object,
                "clearancePair": ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object,
                "constraints": ["type": "array", "items": interval, "minItems": 1, "maxItems": 6] as Object]
    }

    static var requirementList: Object {
        var properties = checkProperties
        properties["name"] = string
        return ["type": "array", "items": modelingObject(properties, requiring: ["name", "constraints"]),
                "minItems": 1, "maxItems": 16]
    }

    static var verifyDesignTool: Tool {
        tool("verify_design", "Run 1–16 named requirements on the current assembly, ready planId or studyID with index and optional cornerIndex. Each uses check_design limits, independent bodyIDs (default visible), clearancePair and optional deviations. Up to 32 tolerance corners total. Reports all failures. Reuse the same requirements on apply_plan to enforce them.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "requirements": requirementList], requiring: ["revision", "requirements"], readOnly: true)
    }
}
