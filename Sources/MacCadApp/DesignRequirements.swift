import Foundation
import MacCadCore

/// A reusable set of checks. Keep the input independent of the window, plan
/// and revision so a client can run the same tests again after reopening.
@MainActor struct DesignRequirements {
    typealias Object = MacCadMCP.Object
    private let groups: [(name: String, args: MacCadMCP.Arguments)]

    let cornerCount: Int
    let travelCount: Int
    var names: [String] { groups.map(\.name) }

    init(_ args: MacCadMCP.Arguments) throws {
        let entries = try args.array("requirements")
        guard (1...16).contains(entries.count) else { throw MCPFailure("Use 1–16 named requirements.") }
        var names = Set<String>(), corners = 0, travels = 0
        groups = try entries.map { entry in
            guard let object = entry as? Object else { throw MCPFailure("Supply a named requirement.") }
            let item = MacCadMCP.Arguments(values: object)
            let rawName: String = try item.required("name")
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...100).contains(name.count), names.insert(name.lowercased()).inserted else {
                throw MCPFailure("Use distinct requirement names of 1–100 characters.")
            }
            if object["travel"] != nil {
                travels += 1
                guard travels <= 4 else { throw MCPFailure("Check up to four travel ranges in one request.") }
            }
            if object["deviations"] != nil {
                let count = try item.array("deviations").count
                guard (1...5).contains(count) else { throw MCPFailure("Use 1–5 toleranced inputs per requirement.") }
                corners += 1 << count
                guard corners <= 32 else { throw MCPFailure("Check at most 32 tolerance corners across all requirements.") }
            }
            return (name, item)
        }
        cornerCount = corners
        travelCount = travels
    }

    func verify(_ source: MacCadMCP.InspectionSource, geometry: GeometryService, requirePass: Bool) async throws -> Object {
        let checks = try await evaluate(source, geometry: geometry, requirePass: requirePass)
        var report = source.details
        report["passed"] = checks.failed.isEmpty
        report["failed"] = checks.failed
        report["results"] = checks.rows
        return report
    }

    func evaluate(_ source: MacCadMCP.InspectionSource, geometry: GeometryService, requirePass: Bool,
                  compact: Bool = false) async throws -> (rows: [Object], failed: [String]) {
        let part = source.part
        var results = [Object](), failed = [String]()
        for (name, input) in groups {
            try source.validate()
            var row: Object
            do {
                if input.values["travel"] != nil {
                    let args = MacCadMCP.Arguments(values: try input.object("travel"))
                    let travel = try await MacCadMCP.travelReport(args, source: source, geometry: geometry)
                    let status = travel["travelStatus"] as? String ?? "unresolved"
                    let passed = status == "clear" && travel["samplesComplete"] as? Bool == true
                    if requirePass && !passed {
                        let at = (travel["firstSampledViolation"] as? Double).map { " at " + StudySheet.number($0) } ?? ""
                        throw MCPFailure("Travel " + status + at + ". Inspect the path with check_travel.")
                    }
                    if compact {
                        row = ["passed": passed, "travelStatus": status]
                        row["firstSampledViolation"] = travel["firstSampledViolation"]
                        row["smallestSampledShortfall"] = travel["smallestSampledShortfall"]
                    } else {
                        row = ["passed": passed, "travel": travel]
                    }
                    if !passed { failed.append(name) }
                } else {
                    let checks = try DesignChecks(input, in: part)
                    let result = try await checks.assess(source, geometry: geometry, requirePass: requirePass)
                    if compact {
                        row = ["passed": result.passed, "problems": result.nominal.problems]
                        if !result.corners.isEmpty {
                            row["failedCorners"] = result.corners.indices.filter { result.corners[$0]["passed"] as? Bool != true }
                        }
                    } else {
                        row = result.object
                    }
                    if !result.passed { failed.append(name) }
                }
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
        return (results, failed)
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
        let travel = modelingObject(travelProperties, requiring: ["motionID", "start", "target", "unit"])
        let item: Object = ["anyOf": [
            modelingObject(properties, requiring: ["name", "constraints"]),
            modelingObject(["name": string, "travel": travel], requiring: ["name", "travel"])
        ]]
        return ["type": "array", "items": item, "minItems": 1, "maxItems": 16]
    }

    static var verifyDesignTool: Tool {
        tool("verify_design", "Run 1–16 named requirements on the current assembly, ready planId or studyID with index and optional cornerIndex. Use check_design limits with optional deviations, or travel with explicit start, target and unit. Only fully clear adaptive travel passes. Up to 32 tolerance corners and 4 travel ranges total. Reports all failures. Reuse the same requirements on apply_plan to enforce them.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "requirements": requirementList], requiring: ["revision", "requirements"], readOnly: true)
    }
}
