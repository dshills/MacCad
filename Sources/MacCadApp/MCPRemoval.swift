import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var removalProperties: Object {
        ["bodyIDs": ["type": "array", "items": string, "minItems": 1, "maxItems": 16, "uniqueItems": true] as Object,
         "removableBodyIDs": ["type": "array", "items": string, "maxItems": 8, "uniqueItems": true] as Object,
         "directions": ["type": "array", "items": choice(RemovalPlanner.Direction.allCases.map(\.rawValue)),
                        "minItems": 1, "maxItems": 6, "uniqueItems": true] as Object,
         "offsetMM": range(0.001...1000)]
    }

    static var removalTool: Tool {
        var fields = removalProperties
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer,
                      "cornerIndex": integer, "variation": variationSchema]) { a, _ in a }
        return tool("plan_removal", "Find the fewest verified straight pulls to extract bodyIDs together. Optional directions restrict the final pull only. Each removableBodyID may be set aside individually along any world axis first. Each pull clears the original bounds by offsetMM (default 2). Checks continuous solid sweeps including hidden obstacles. Contact is allowed. No joint, thread or tool simulation. Only clear gives a verified sequence. Supports pending plans, studies and variation.",
                    fields, requiring: ["revision", "bodyIDs"], readOnly: true)
    }

    static func removalReport(_ args: Arguments, source: InspectionSource, geometry: GeometryService) async throws -> Object {
        try source.validate()
        let plan = try await RemovalPlanner.plan(in: source.part, target: args.required("bodyIDs"),
                                                 removable: args.optional("removableBodyIDs") ?? [],
                                                 directions: args.optional("directions") ?? RemovalPlanner.Direction.allCases,
                                                 offset: args.optional("offsetMM") ?? 2, using: geometry)
        try source.validate()
        let records = Dictionary(uniqueKeysWithValues: source.part.package.manifest.bodies.map { ($0.id, $0) })
        func name(_ id: CADID) -> String { records[id]?.name ?? id.description }
        func step(_ pull: RemovalPlanner.Pull) -> Object {
            let t = pull.translation
            return ["bodyIDs": pull.bodies.map(\.description), "names": pull.bodies.map(name),
                    "direction": pull.direction.rawValue, "distanceMM": pull.distance, "translationMM": [t.x, t.y, t.z]]
        }
        var referenced = Set<CADID>()
        let choices: [Object] = plan.paths.map { group in
            let options: [Object] = group.map { pull in
                let blocked = pull.blocked.sorted().prefix(12)
                let unknown = pull.unknown.sorted().prefix(12)
                referenced.formUnion(blocked)
                referenced.formUnion(unknown)
                return ["direction": pull.direction.rawValue, "distanceMM": pull.distance,
                        "blockedBy": blocked.map(\.description), "blockedCount": pull.blocked.count,
                        "unverified": unknown.map(\.description), "unverifiedCount": pull.unknown.count]
            }
            let ids = group[0].bodies
            return ["bodyIDs": ids.map(\.description), "names": ids.map(name), "directions": options]
        }
        let obstacles: [Object] = referenced.sorted().map { id in
            ["bodyID": id.description, "name": name(id), "hidden": records[id]?.visible == false]
        }
        return ["passed": plan.status == .clear, "status": plan.status.rawValue, "steps": plan.steps.map(step),
                "travelMM": plan.steps.reduce(0) { $0 + $1.distance }, "initialPaths": choices, "obstacles": obstacles,
                "solidProbes": plan.probes, "probeLimitReached": plan.exhausted]
    }
}
