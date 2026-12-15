import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var assemblyProperties: Object {
        ["bodyIDs": ["type": "array", "items": string, "minItems": 1, "uniqueItems": true] as Object,
         "motorFraction": range(0...1)]
    }

    static var checkAssemblyTool: Tool {
        var fields = assemblyProperties
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
                      "configurationID": string, "variation": variationSchema, "limit": ["type": "integer", "minimum": 1, "maximum": 100] as Object]) { a, _ in a }
        return tool("check_assembly", "Find positive overlap volumes in one assembled pose, including hidden bodies. Omit bodyIDs to check all pairs. Supply bodyIDs to check every pair involving any selected body, including against unselected parts. Optional motorFraction poses the saved drive. Accepts a ready planId, studyID with index, or temporary variation. Reports the largest overlaps first (limit 12 by default), with inspection fields for inspect_clearance. Touching is allowed. Only passed verifies the selected scope. A kernel issue or more than 4096 solid probes leaves the check incomplete.",
                    fields, requiring: ["revision"], readOnly: true)
    }

    static func assemblyReport(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                               limit: Int) async throws -> Object {
        let fraction: Double? = try args.optional("motorFraction")
        let requested: [CADID]? = try args.optional("bodyIDs")
        let part = source.part
        let ids = requested.map(Set.init) ?? Set(part.active.keys)
        guard (1...100).contains(limit), requested == nil || ids.count == requested?.count else {
            throw MCPFailure("Use distinct body IDs and a result limit of 1–100.")
        }
        try source.validate()
        let scan = try await AssemblyInterference.survey(in: part, involving: ids, motorFraction: fraction, using: geometry)
        try source.validate()
        let report = scan.report
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let ranked = report.overlaps.sorted { a, b in
            if a.volume != b.volume { return a.volume > b.volume }
            return (a.firstBodyID, a.secondBodyID) < (b.firstBodyID, b.secondBodyID)
        }
        let hits: [Object] = ranked.prefix(limit).map { hit in
            let pair = [hit.firstBodyID, hit.secondBodyID]
            var inspection: Object = ["bodyIDs": pair.map(\.description)]
            inspection["motorFraction"] = fraction
            inspection["variation"] = source.details["variation"]
            return ["inspection": inspection, "volumeMM3": hit.volume,
                    "names": pair.map { records[$0]?.name ?? $0.description },
                    "hidden": pair.map { records[$0]?.visible == false }]
        }
        let issues: [Object] = report.issues.prefix(limit).map(assemblyIssue)
        let count = part.active.count
        let scope = ids.count * (2 * count - ids.count - 1) / 2
        var result: Object = ["passed": report.isComplete && !report.hasViolation, "complete": report.isComplete,
                              "bodyCount": count, "scopePairCount": scope, "solidProbes": scan.probes,
                              "overlapCount": ranked.count, "overlaps": hits,
                              "issueCount": report.issues.count, "issues": issues,
                              "truncated": hits.count < ranked.count || issues.count < report.issues.count]
        result["motorFraction"] = fraction
        result["bodyIDs"] = requested?.map(\.description)
        return result
    }

    nonisolated static func assemblyIssue(_ issue: AssemblyInterference.Issue) -> Object {
        switch issue {
        case .unavailableBody(let id): ["kind": "unavailableBody", "body": id.description]
        case .pairUnverified(let a, let b, let reason):
            ["kind": "pairUnverified", "firstBody": a.description, "secondBody": b.description, "reason": reason]
        case .probeLimit: ["kind": "probeLimit"]
        case .poseUnavailable(let reason): ["kind": "poseUnavailable", "reason": reason]
        }
    }
}
