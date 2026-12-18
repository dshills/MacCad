import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let inspectionFields: Object = [
        "revision": integer, "planId": string, "studyID": string, "index": integer,
        "cornerIndex": integer, "configurationID": string, "variation": variationSchema
    ]

    nonisolated static func compact(_ pairs: [String: Any?]) -> Object { pairs.compactMapValues { $0 } }

    static func inspectTool(_ name: String, _ description: String, _ properties: Object, requiring: [String]) -> Tool {
        tool(name, description, inspectionFields.merging(properties) { _, v in v }, requiring: requiring, readOnly: true)
    }

    func withInspectionImage(_ base: Object, source: InspectionSource, _ build: () async throws -> (Object, [Data])) async throws -> (Object, [Data]) {
        do {
            let (extra, frames) = try await build(); try source.validate()
            return (base.merging(extra) { _, v in v }, frames)
        } catch is CancellationError { throw CancellationError() }
        catch { try source.validate(); return (base.merging(["imageUnavailable": error.localizedDescription]) { _, v in v }, []) }
    }

    static var assemblyProperties: Object { ["bodyIDs": uniqueStrings, "motorFraction": range(0...1)] }

    static var checkAssemblyTool: Tool {
        inspectTool("check_assembly", "Find positive overlap volumes in one assembled pose, including hidden bodies. Omit bodyIDs to check all pairs. Supply bodyIDs to check every pair involving any selected body, including against unselected parts. Optional motorFraction poses the saved drive. Accepts a ready planId, studyID with index, or temporary variation. Reports the largest overlaps first (limit 12 by default), with inspection fields for inspect_clearance. Touching is allowed. Only passed verifies the selected scope. A kernel issue or more than 4096 solid probes leaves the check incomplete.",
                    assemblyProperties.merging(["limit": intRange(1...100)]) { a, _ in a }, requiring: ["revision"])
    }

    static func assemblyReport(_ args: Arguments, source: InspectionSource, geometry: GeometryService, limit: Int) async throws -> Object {
        let fraction: Double? = try args.optional("motorFraction"), requested: [CADID]? = try args.optional("bodyIDs")
        let part = source.part, ids = requested.map(Set.init) ?? Set(part.active.keys)
        guard (1...100).contains(limit), requested == nil || ids.count == requested?.count else {
            throw MCPFailure("Use distinct body IDs and a result limit of 1–100.")
        }
        try source.validate()
        let scan = try await AssemblyInterference.survey(in: part, involving: ids, motorFraction: fraction, using: geometry)
        try source.validate()
        let report = scan.report, records = bodyRecords(in: part), count = part.active.count
        let ranked = report.overlaps.sorted { $0.volume != $1.volume ? $0.volume > $1.volume : ($0.firstBodyID, $0.secondBodyID) < ($1.firstBodyID, $1.secondBodyID) }
        let hits: [Object] = ranked.prefix(limit).map { hit in
            let pair = [hit.firstBodyID, hit.secondBodyID]
            return ["inspection": compact(["bodyIDs": pair.map(\.description), "motorFraction": fraction, "variation": source.details["variation"]]),
                    "volumeMM3": hit.volume, "names": pair.map { records[$0]?.name ?? $0.description }, "hidden": pair.map { records[$0]?.visible == false }]
        }
        let issues: [Object] = report.issues.prefix(limit).map(assemblyIssue)
        return compact([
            "passed": report.isComplete && !report.hasViolation, "complete": report.isComplete, "bodyCount": count,
            "scopePairCount": ids.count * (2 * count - ids.count - 1) / 2, "solidProbes": scan.probes,
            "overlapCount": ranked.count, "overlaps": hits, "issueCount": report.issues.count, "issues": issues,
            "truncated": hits.count < ranked.count || issues.count < report.issues.count,
            "motorFraction": fraction, "bodyIDs": requested?.map(\.description)
        ])
    }

    nonisolated static func assemblyIssue(_ issue: AssemblyInterference.Issue) -> Object {
        switch issue {
        case .unavailableBody(let id): ["kind": "unavailableBody", "body": id.description]
        case .pairUnverified(let a, let b, let reason): ["kind": "pairUnverified", "firstBody": a.description, "secondBody": b.description, "reason": reason]
        case .probeLimit: ["kind": "probeLimit"]
        case .poseUnavailable(let reason): ["kind": "poseUnavailable", "reason": reason]
        }
    }
}
