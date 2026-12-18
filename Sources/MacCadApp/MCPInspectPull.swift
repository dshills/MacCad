import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var inspectPullTool: Tool {
        inspectTool("inspect_pull", "Locate the first obstruction along one straight world-axis pull of a single body. Hidden parts remain obstacles. setAsideBodyIDs assumes up to eight other parts already removed, without proving their removal. Checks swept prefixes to resolutionMM (default 0.01). clearThroughMM is a proven bound, hitByMM indicates a collision somewhere by that distance. Only localized narrows the first hit to the requested resolution. Optional includeImage inspects one blocking pair just before the stop. No edits.",
                    ["bodyID": string, "direction": choice(RemovalPlanner.Direction.self), "setAsideBodyIDs": array(string, max: 8, unique: true),
                     "resolutionMM": range(0.0001...1), "includeImage": boolean], requiring: ["revision", "bodyID", "direction"])
    }

    func inspectPull(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let source = try await variedInspection(args, in: doc)
        let id: CADID = try args.required("bodyID"), direction: RemovalPlanner.Direction = try args.required("direction")
        let resolution: Double = try args.optional("resolutionMM") ?? 0.01, aside: [CADID] = try args.optional("setAsideBodyIDs") ?? []
        let trace = try await RemovalPlanner.trace(in: source.part, bodyID: id, direction: direction, setAside: aside, resolution: resolution, using: doc.geometry)
        try source.validate()
        let records = Self.bodyRecords(in: source.part), blockers = trace.lastProbe.blocked.sorted()
        let localized = trace.hitBy.map { upper in upper == 0 || trace.clearThrough.map { upper - $0 <= resolution } == true } ?? false
        var result = Self.compact([
            "status": trace.status.rawValue, "bodyID": id.description, "name": records[id]?.name ?? id.description,
            "direction": direction.rawValue, "exitDistanceMM": trace.exitDistance, "resolutionMM": resolution,
            "setAsideBodyIDs": aside.map(\.description), "localized": localized, "solidProbes": trace.probes,
            "probeLimitReached": trace.exhausted, "blockedBy": blockers.map(\.description),
            "blockerNames": blockers.map { records[$0]?.name ?? $0.description },
            "unverified": trace.lastProbe.unknown.sorted().map(\.description), "clearThroughMM": trace.clearThrough, "hitByMM": trace.hitBy
        ]).merging(source.details) { _, v in v }
        guard let obstacle = blockers.first, localized else { return (result, []) }
        // Step back slightly so the clearance section has two separate boundaries (illustrative, never the hit bound).
        let approach = max(0, (trace.clearThrough ?? 0) - 0.2), delta = trace.lastProbe.translation * (approach / max(trace.lastProbe.distance, 1e-12))
        let inspection = Self.compact(["bodyIDs": [id.description, obstacle.description], "translationMM": vector(delta), "variation": source.details["variation"]])
        result["inspection"] = inspection; result["illustratedTravelMM"] = approach
        guard try args.optional("includeImage") == true else { return (result, []) }
        return try await withInspectionImage(result, source: source) {
            let stop = ClearanceInspection.Stop(direction: direction.rawValue, clearThrough: trace.clearThrough ?? 0, hitBy: trace.hitBy ?? 0)
            let (detail, frames) = try await inspectClearance(.init(values: source.details.merging(inspection) { _, v in v }), in: doc, pull: stop)
            return (Self.compact(["imageUnavailable": detail["imageUnavailable"], "illustratedGapMM": detail["distanceMM"]]), frames)
        }
    }
}
