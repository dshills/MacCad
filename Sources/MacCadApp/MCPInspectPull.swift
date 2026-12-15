import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var inspectPullTool: Tool {
        tool("inspect_pull", "Locate the first obstruction along one straight world-axis pull of a single body. Hidden parts remain obstacles. setAsideBodyIDs assumes up to eight other parts already removed, without proving their removal. Checks swept prefixes to resolutionMM (default 0.01). clearThroughMM is a proven bound, hitByMM indicates a collision somewhere by that distance. Only localized narrows the first hit to the requested resolution. Optional includeImage inspects one blocking pair just before the stop. No edits.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "configurationID": string, "variation": variationSchema, "bodyID": string, "direction": choice(RemovalPlanner.Direction.allCases.map(\.rawValue)),
              "setAsideBodyIDs": ["type": "array", "items": string, "maxItems": 8, "uniqueItems": true] as Object,
              "resolutionMM": range(0.0001...1), "includeImage": boolean],
             requiring: ["revision", "bodyID", "direction"], readOnly: true)
    }

    func inspectPull(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let source = try await variedInspection(args, in: doc)
        let id: CADID = try args.required("bodyID")
        let direction: RemovalPlanner.Direction = try args.required("direction")
        let resolution: Double = try args.optional("resolutionMM") ?? 0.01
        let aside: [CADID] = try args.optional("setAsideBodyIDs") ?? []
        let trace = try await RemovalPlanner.trace(in: source.part, bodyID: id, direction: direction, setAside: aside,
                                                   resolution: resolution, using: doc.geometry)
        try source.validate()
        let names = Dictionary(uniqueKeysWithValues: source.part.package.manifest.bodies.map { ($0.id, $0.name) })
        let blockers = trace.lastProbe.blocked.sorted()
        let localized = trace.hitBy.map { upper in
            upper == 0 || trace.clearThrough.map { upper - $0 <= resolution } == true
        } ?? false
        var result: Object = ["status": trace.status.rawValue, "bodyID": id.description, "name": names[id] ?? id.description,
                              "direction": direction.rawValue, "exitDistanceMM": trace.exitDistance, "resolutionMM": resolution,
                              "setAsideBodyIDs": aside.map(\.description), "localized": localized,
                              "solidProbes": trace.probes, "probeLimitReached": trace.exhausted,
                              "blockedBy": blockers.map(\.description), "blockerNames": blockers.map { names[$0] ?? $0.description },
                              "unverified": trace.lastProbe.unknown.sorted().map(\.description)]
        result["clearThroughMM"] = trace.clearThrough
        result["hitByMM"] = trace.hitBy
        result.merge(source.details) { _, value in value }
        guard let obstacle = blockers.first, localized else { return (result, []) }

        // Step back a little so the clearance section has two separate
        // boundaries. This distance is illustrative, never the hit bound.
        let approach = max(0, (trace.clearThrough ?? 0) - 0.2)
        let delta = trace.lastProbe.translation * (approach / max(trace.lastProbe.distance, 1e-12))
        var inspection: Object = ["bodyIDs": [id.description, obstacle.description], "translationMM": vector(delta)]
        inspection["variation"] = source.details["variation"]
        result["inspection"] = inspection
        result["illustratedTravelMM"] = approach
        guard try args.optional("includeImage") == true else { return (result, []) }
        do {
            let inputs = source.details.merging(inspection) { _, value in value }
            let stop = ClearanceInspection.Stop(direction: direction.rawValue, clearThrough: trace.clearThrough ?? 0,
                                                hitBy: trace.hitBy ?? 0)
            let (detail, frames) = try await inspectClearance(.init(values: inputs), in: doc, pull: stop)
            try source.validate()
            result["imageUnavailable"] = detail["imageUnavailable"]
            result["illustratedGapMM"] = detail["distanceMM"]
            return (result, frames)
        } catch is CancellationError { throw CancellationError() }
        catch {
            try source.validate()
            result["imageUnavailable"] = error.localizedDescription
            return (result, [])
        }
    }
}
