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
        var names = Set<String>(), corners = 0, travels = 0, paths = 0
        groups = try entries.map { entry in
            guard let object = entry as? Object else { throw MCPFailure("Supply a named requirement.") }
            let item = MacCadMCP.Arguments(values: object)
            let rawName: String = try item.required("name")
            let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard (1...100).contains(name.count), names.insert(name.lowercased()).inserted else {
                throw MCPFailure("Use distinct requirement names of 1–100 characters.")
            }
            var endpoints = 0
            if object["deviations"] != nil {
                let count = try item.array("deviations").count
                guard (1...5).contains(count) else { throw MCPFailure("Use 1–5 toleranced inputs per requirement.") }
                endpoints = 1 << count
                corners += endpoints
                guard corners <= 32 else { throw MCPFailure("Check at most 32 tolerance corners across all requirements.") }
            }
            if object["travel"] != nil {
                paths += 1
                travels += 1 + endpoints
                guard paths <= 4, travels <= 8 else {
                    throw MCPFailure("Use at most four travel ranges and eight travel checks including tolerance corners.")
                }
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
                    row = try await checkTravel(input, source: source, geometry: geometry, requirePass: requirePass, compact: compact)
                    if row["passed"] as? Bool != true { failed.append(name) }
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

    private func checkTravel(_ input: MacCadMCP.Arguments, source: MacCadMCP.InspectionSource, geometry: GeometryService,
                             requirePass: Bool, compact: Bool) async throws -> Object {
        let args = MacCadMCP.Arguments(values: try input.object("travel"))
        func run(_ part: PartEvaluation) async throws -> (Object, [String]) {
            try source.validate()
            guard part.rebuildIssues.isEmpty else { throw MCPFailure("Repair the rebuild before checking motion.") }
            let posed = MacCadMCP.InspectionSource(part: part, details: source.details, validate: source.validate)
            let travel = try await MacCadMCP.travelReport(args, source: posed, geometry: geometry)
            let status = travel["travelStatus"] as? String ?? "unresolved"
            let passed = status == "clear" && travel["samplesComplete"] as? Bool == true
            let at = (travel["firstSampledViolation"] as? Double).map { " at " + StudySheet.number($0) } ?? ""
            let problems = passed ? [] : ["Travel " + status + at + ". Inspect the path with check_travel."]
            if !compact { return (["travel": travel], problems) }
            var summary: Object = ["travelStatus": status]
            summary["minimumClearanceMM"] = travel["minimumClearanceMM"]
            summary["firstSampledViolation"] = travel["firstSampledViolation"]
            summary["smallestSampledShortfall"] = travel["smallestSampledShortfall"]
            return (summary, problems)
        }
        let (nominal, problems) = try await run(source.part)
        var result = nominal
        if requirePass, let problem = problems.first { throw MCPFailure(problem) }
        result["passed"] = problems.isEmpty
        if let bands: [DesignStudy.Deviation] = try input.optional("deviations") {
            var corners = try await DesignStudy.evaluateCorners(bands, in: source.part, requirePass: requirePass, rebuild: { manifest in
                try source.validate()
                return try await PartHistory.evaluateParameters(manifest, from: source.part, geometry: geometry)
            }, evaluate: run)
            try source.validate()
            // The same fields can be replayed against the source document,
            // plan or row. Keep the request independent of the current window.
            for i in corners.indices {
                let details = corners[i]["travel"] as? Object ?? corners[i]
                guard let gap = details["smallestSampledShortfall"] as? Object,
                      let values = corners[i]["values"] as? [Double] else { continue }
                var inspection = gap.filter { ["pose", "bodyIDs"].contains($0.key) }
                inspection["minimumClearanceMM"] = details["minimumClearanceMM"]
                inspection["variation"] = zip(bands, values).map { ["name": $0.name, "value": $1] as Object }
                corners[i]["inspection"] = inspection
            }
            result["nominalPassed"] = problems.isEmpty
            result["axes"] = bands.map(\.name)
            result["corners"] = corners
            result["passed"] = problems.isEmpty && corners.allSatisfy { $0["passed"] as? Bool == true }
        }
        return result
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
            modelingObject(["name": string, "travel": travel,
                            "deviations": ["type": "array", "items": deviationSchema, "minItems": 1, "maxItems": 2] as Object], requiring: ["name", "travel"])
        ]]
        return ["type": "array", "items": item, "minItems": 1, "maxItems": 16]
    }

    static var verifyDesignTool: Tool {
        tool("verify_design", "Run 1–16 named requirements on the current assembly, ready planId or studyID with index and optional cornerIndex. Use check_design limits with optional deviations, or travel with explicit start, target and unit. Travel also accepts deviations beside travel for 1–2 parameters. All adaptive intervals must clear at nominal and every corner. Up to 32 corners, 4 ranges and 8 total travel checks. Reports all failures. Reuse the same requirements on apply_plan to enforce them.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "requirements": requirementList], requiring: ["revision", "requirements"], readOnly: true)
    }
}
