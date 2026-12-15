import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var removalProperties: Object {
        ["bodyIDs": ["type": "array", "items": string, "minItems": 1, "maxItems": GeometryService.maximumAssemblyBodyCount, "uniqueItems": true] as Object,
         "removableBodyIDs": ["type": "array", "items": string, "maxItems": 8, "uniqueItems": true] as Object,
         "discoverUpTo": ["type": "integer", "minimum": 1, "maximum": 8] as Object,
         "fixedBodyIDs": ["type": "array", "items": string, "uniqueItems": true] as Object,
         "directions": ["type": "array", "items": choice(RemovalPlanner.Direction.allCases.map(\.rawValue)),
                        "minItems": 1, "maxItems": 6, "uniqueItems": true] as Object,
         "offsetMM": range(0.001...1000)]
    }

    static var removalTool: Tool {
        var fields = removalProperties
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer,
                      "cornerIndex": integer, "configurationID": string, "variation": variationSchema, "includeImage": boolean,
                      "cameraAngles": cameraAngles, "page": ["type": "integer", "minimum": 1, "maximum": 3] as Object]) { a, _ in a }
        return tool("plan_removal", "Find the fewest verified straight pulls to extract bodyIDs together. Optional directions restrict the final pull only. Each removableBodyID may be set aside individually along any world axis first. Alternatively set discoverUpTo (1–8) to find prerequisites automatically, optionally reserving fixedBodyIDs. Check searchLimited before comparing routes. Each pull clears the original bounds by offsetMM (default 2). Checks continuous solid sweeps including hidden obstacles. Contact is allowed. No joint, thread or tool simulation. Only clear gives a verified sequence. Supports pending plans, studies and variation. Use includeImage for a native illustrated sequence, three pulls per page, starting at page 1. Optional cameraAngles.",
                    fields, requiring: ["revision", "bodyIDs"], readOnly: true)
    }

    static func removalPlan(_ args: Arguments, source: InspectionSource, geometry: GeometryService) async throws -> RemovalPlanner.Plan {
        try source.validate()
        let plan = try await RemovalPlanner.plan(in: source.part, target: args.required("bodyIDs"),
                                                 removable: args.optional("removableBodyIDs") ?? [],
                                                 discoverUpTo: args.optional("discoverUpTo"), fixed: args.optional("fixedBodyIDs") ?? [],
                                                 directions: args.optional("directions") ?? RemovalPlanner.Direction.allCases,
                                                 offset: args.optional("offsetMM") ?? 2, using: geometry)
        try source.validate()
        return plan
    }

    static func removalReport(_ plan: RemovalPlanner.Plan, in part: PartEvaluation, detailed: Bool) -> Object {
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        func name(_ id: CADID) -> String { records[id]?.name ?? id.description }
        func step(_ pull: RemovalPlanner.Pull) -> Object {
            let t = pull.translation
            return ["bodyIDs": pull.bodies.map(\.description), "names": pull.bodies.map(name),
                    "direction": pull.direction.rawValue, "distanceMM": pull.distance, "translationMM": [t.x, t.y, t.z]]
        }
        var report: Object = ["passed": plan.status == .clear, "status": plan.status.rawValue, "steps": plan.steps.map(step),
                              "travelMM": plan.steps.reduce(0) { $0 + $1.distance },
                              "solidProbes": plan.probes, "probeLimitReached": plan.exhausted,
                              "searchLimited": plan.searchLimited, "candidatesTested": plan.candidatesTested]
        guard detailed else { return report }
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
        report["initialPaths"] = choices
        report["obstacles"] = obstacles
        return report
    }

    func planRemoval(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let page: Int = try args.optional("page") ?? 1
        let image: Bool = try args.optional("includeImage") ?? false
        var camera = doc.camera
        if let angles = try orbitAngles(args) { camera.angles = angles }
        let source = try await variedInspection(args, in: doc)
        let plan = try await Self.removalPlan(args, source: source, geometry: doc.geometry)
        let pages = (plan.steps.count + 2) / 3
        guard (1...max(1, pages)).contains(page), image || (args.values["page"] == nil && args.values["cameraAngles"] == nil) else {
            throw MCPFailure("Request includeImage and choose an available page of verified removal steps.")
        }
        var result = source.details.merging(Self.removalReport(plan, in: source.part, detailed: true)) { _, value in value }
        result["pageCount"] = pages
        guard image, !plan.steps.isEmpty else { return (result, []) }
        do {
            let png = try await Self.removalSheet(plan, in: source.part, page: page, camera: camera, context: source.inspectionLabel)
            try source.validate()
            result["page"] = page
            return (result, [png])
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            try source.validate()
            result["imageUnavailable"] = error.localizedDescription
            return (result, [])
        }
    }

    static func removalSheet(_ plan: RemovalPlanner.Plan, in part: PartEvaluation,
                                     page: Int, camera: Camera, context: String? = nil) async throws -> Data {
        let start = (page - 1) * 3
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        var gone = Set(plan.steps.prefix(start).flatMap(\.bodies))
        let visible = part.assembledBodies.filter { !gone.contains($0.id) }
        guard visible.reduce(0, { $0 + $1.scene.mesh.indices.count }) <= 12_000_000 else {
            throw MCPFailure("The assembly is too detailed to illustrate.")
        }
        let bodies = ViewportPNG.comparisonBodies(visible, records)
        var panels = [StudySheet.Panel(bodies: bodies, label: context ?? "Removal sequence", dimensions: start == 0 ? "Assembled" : "Before step \(start + 1)",
                                       measurement: "\(visible.count) bodies", flagged: false)]
        for (index, pull) in plan.steps.enumerated().dropFirst(start).prefix(3) {
            let moving = Set(pull.bodies)
            let frame: [ViewportPNG.Body] = bodies.compactMap { body in
                guard let id = body.id, !gone.contains(id) else { return nil }
                guard moving.contains(id) else { return body }
                return .init(mesh: body.mesh, color: body.color, preset: body.preset, offset: pull.translation, id: id)
            }
            let names = pull.bodies.map { records[$0]?.name ?? $0.description }
            let direction = pull.direction.rawValue.uppercased()
            panels.append(.init(bodies: frame, label: "Step \(index + 1) of \(plan.steps.count)",
                                dimensions: names.joined(separator: " + "),
                                measurement: "\(direction)   \(StudySheet.number(pull.distance)) mm", flagged: false))
            gone.formUnion(moving)
        }
        return try await StudySheet.render(panels, view: camera, preset: .gallery)
    }
}
