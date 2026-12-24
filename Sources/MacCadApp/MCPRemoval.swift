import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var removalProperties: Object {
        ["bodyIDs": array(string, min: 1, max: GeometryService.maximumAssemblyBodyCount, unique: true),
         "removableBodyIDs": array(string, max: 8, unique: true), "discoverUpTo": intRange(1...8), "fixedBodyIDs": array(string, unique: true),
         "directions": array(choice(RemovalPlanner.Direction.self), min: 1, max: 6, unique: true), "offsetMM": range(0.001...1000)]
    }

    static var removalTool: Tool {
        inspectTool("plan_removal", "Find the fewest verified straight pulls to extract bodyIDs together. Optional directions restrict the final pull only. Each removableBodyID may be set aside individually along any world axis first. Alternatively set discoverUpTo (1–8) to find prerequisites automatically, optionally reserving fixedBodyIDs. Check searchLimited before comparing routes. For a custom service route supply serviceSteps instead of search options. Each step moves its bodyIDs (default target group) in direction by distanceMM, or omit distanceMM to exit and set aside. Continue the same group until exit. Finish with the target exit. Returns reverse installation only on success. On a blocked leg firstHit bounds travel from its start. Only localized narrows the bracket to 0.01 mm. Exits clear original bounds by offsetMM (default 2). Continuous solid sweeps include hidden obstacles. Contact is allowed. No joint, thread or tool simulation. Supports pending plans, studies and variation. Use includeImage for a native illustrated sequence, three moves per page, starting at page 1. Optional cameraAngles.",
                    serviceProperties.merging(["includeImage": boolean, "cameraAngles": cameraAngles, "page": intRange(1...3)]) { a, _ in a },
                    requiring: ["revision", "bodyIDs"])
    }

    static var serviceProperties: Object {
        let step = modelingObject([
            "bodyIDs": array(string, min: 1, max: GeometryService.maximumAssemblyBodyCount, unique: true),
            "direction": choice(RemovalPlanner.Direction.self), "distanceMM": range(0.001...10_000)
        ], requiring: ["direction"])
        return removalProperties.merging(["serviceSteps": array(step, min: 1, max: 9)]) { a, _ in a }
    }

    static func removalPlan(_ args: Arguments, source: InspectionSource, geometry: GeometryService) async throws -> RemovalPlanner.Plan {
        try source.validate()
        if let steps: [RemovalPlanner.ServiceStep] = try args.optional("serviceSteps") {
            guard !args.hasAny(["directions", "removableBodyIDs", "discoverUpTo", "fixedBodyIDs"]) else {
                throw MCPFailure("Use serviceSteps by itself, without automatic removal search options.")
            }
            let plan = try await RemovalPlanner.service(in: source.part, target: args.required("bodyIDs"), steps: steps,
                                                        offset: args.optional("offsetMM") ?? 2, using: geometry)
            try source.validate()
            return plan
        }
        let plan = try await RemovalPlanner.plan(in: source.part, target: args.required("bodyIDs"),
            removable: args.optional("removableBodyIDs") ?? [], discoverUpTo: args.optional("discoverUpTo"),
            fixed: args.optional("fixedBodyIDs") ?? [], directions: args.optional("directions") ?? RemovalPlanner.Direction.allCases,
            offset: args.optional("offsetMM") ?? 2, using: geometry)
        try source.validate(); return plan
    }

    static func removalReport(_ plan: RemovalPlanner.Plan, in part: PartEvaluation, detailed: Bool) -> Object {
        let records = bodyRecords(in: part)
        func name(_ id: CADID) -> String { records[id]?.name ?? id.description }
        func detail(_ pull: RemovalPlanner.Pull, installing: Bool = false) -> Object {
            let start = installing ? pull.endOffset : pull.startOffset
            let end = installing ? pull.startOffset : pull.endOffset
            let delta = installing ? -pull.translation : pull.translation
            let axis = pull.direction.rawValue
            let sign = axis.hasPrefix("+") ? "-" : "+"
            var step: Object = ["bodyIDs": pull.bodies.map(\.description), "names": pull.bodies.map(name),
                                "direction": installing ? sign + axis.suffix(1) : axis, "distanceMM": pull.distance,
                                "translationMM": [delta.x, delta.y, delta.z]]
            if plan.serviceSteps != nil {
                step["fromMM"] = [start.x, start.y, start.z]
                step["toMM"] = [end.x, end.y, end.z]
                step["exitBoundary"] = pull.exits
            }
            return step
        }
        var report: Object = [
            "passed": plan.status == .clear, "status": plan.status.rawValue,
            "steps": plan.steps.map { detail($0) },
            "travelMM": plan.steps.reduce(0) { $0 + $1.distance }, "solidProbes": plan.probes,
            "probeLimitReached": plan.exhausted, "searchLimited": plan.searchLimited, "candidatesTested": plan.candidatesTested
        ]
        if let checked = plan.serviceSteps {
            report["checkedSteps"] = checked.map { detail($0) }
            if plan.status != .clear, let stop = checked.last {
                report["stoppedAtStep"] = checked.count
                if let trace = plan.serviceStop {
                    let resolution = RemovalPlanner.serviceResolutionMM
                    report["firstHit"] = compact([
                        "resolutionMM": resolution, "localized": trace.localized(within: resolution),
                        "clearThroughMM": trace.clearThrough, "hitByMM": trace.hitBy,
                        "blockedBy": trace.lastProbe.blocked.sorted().map(\.description),
                        "unverified": trace.lastProbe.unknown.sorted().map(\.description)
                    ])
                }
                report["obstacles"] = stop.blocked.union(stop.unknown).sorted().map { id in
                    ["bodyID": id.description, "name": name(id), "hidden": records[id]?.visible == false,
                     "status": stop.blocked.contains(id) ? "blocked" : "unverified"] as Object
                }
                report["suggestion"] = stop.blocked.isEmpty ? "Check the unverified sweep before installation."
                    : "Remove the obstruction first or add a move before this leg to clear it."
            }
        }
        if detailed, plan.status == .clear {
            report["installation"] = plan.steps.reversed().map { detail($0, installing: true) }
        }
        guard detailed, plan.serviceSteps == nil else { return report }
        var referenced = Set<CADID>()
        report["initialPaths"] = plan.paths.map { group -> Object in
            let options: [Object] = group.map { pull in
                let blocked = pull.blocked.sorted().prefix(12), unknown = pull.unknown.sorted().prefix(12)
                referenced.formUnion(blocked); referenced.formUnion(unknown)
                return ["direction": pull.direction.rawValue, "distanceMM": pull.distance, "blockedBy": blocked.map(\.description),
                        "blockedCount": pull.blocked.count, "unverified": unknown.map(\.description), "unverifiedCount": pull.unknown.count]
            }
            return ["bodyIDs": group[0].bodies.map(\.description), "names": group[0].bodies.map(name), "directions": options]
        }
        report["obstacles"] = referenced.sorted().map { ["bodyID": $0.description, "name": name($0), "hidden": records[$0]?.visible == false] as Object }
        return report
    }

    func planRemoval(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        let page: Int = try args.optional("page") ?? 1, image: Bool = try args.optional("includeImage") ?? false
        var camera = doc.camera; if let angles = try orbitAngles(args) { camera.angles = angles }
        let source = try await variedInspection(args, in: doc)
        let plan = try await Self.removalPlan(args, source: source, geometry: doc.geometry)
        let pages = ((plan.serviceSteps ?? plan.steps).count + 2) / 3
        guard (1...max(1, pages)).contains(page), image || !args.hasAny(["page", "cameraAngles"]) else {
            throw MCPFailure("Request includeImage and choose an available page of verified removal steps.")
        }
        var result = source.details.merging(Self.removalReport(plan, in: source.part, detailed: true)) { _, v in v }
        result["pageCount"] = pages
        guard image, pages > 0 else { return (result, []) }
        return try await withInspectionImage(result, source: source) {
            (["page": page], [try await Self.removalSheet(plan, in: source.part, page: page, camera: camera, context: source.inspectionLabel)])
        }
    }

    static func removalSheet(_ plan: RemovalPlanner.Plan, in part: PartEvaluation, page: Int, camera: Camera, context: String? = nil) async throws -> Data {
        let steps = plan.serviceSteps ?? plan.steps
        guard page >= 1, page <= (steps.count + 2) / 3 else { throw MCPFailure("Choose an available route page.") }
        let start = (page - 1) * 3, records = bodyRecords(in: part)
        var gone = Set(steps.prefix(start).filter(\.exits).flatMap(\.bodies))
        let visible = part.assembledBodies.filter { !gone.contains($0.id) }
        guard visible.reduce(0, { $0 + $1.scene.mesh.indices.count }) <= 12_000_000 else { throw MCPFailure("The assembly is too detailed to illustrate.") }
        let bodies = ViewportPNG.comparisonBodies(visible, records)
        func pose(_ pull: RemovalPlanner.Pull, start: Bool) -> [ViewportPNG.Body] {
            let moving = Set(pull.bodies)
            return bodies.compactMap { b in
                guard let id = b.id, !gone.contains(id) else { return nil }
                if pull.blocked.contains(id) || pull.unknown.contains(id) {
                    let color: SIMD3<Float> = pull.blocked.contains(id) ? [1, 0.12, 0.08] : [1, 0.65, 0.07]
                    return .init(mesh: b.mesh, color: color, id: id)
                }
                guard moving.contains(id) else { return b }
                let offset = start ? pull.startOffset : pull.endOffset
                if plan.serviceSteps != nil { return .init(mesh: b.mesh, color: [0.08, 0.78, 0.86], offset: offset, id: id) }
                return .init(mesh: b.mesh, color: b.color, preset: b.preset, offset: offset, id: id)
            }
        }
        var panels = [StudySheet.Panel(bodies: pose(steps[start], start: true), label: context ?? "Removal sequence",
                                       dimensions: start == 0 ? "Assembled" : "Before step \(start + 1)", measurement: "\(visible.count) bodies", flagged: false)]
        for (index, pull) in steps.enumerated().dropFirst(start).prefix(3) {
            let failed = plan.status != .clear && index == steps.count - 1
            let label = failed ? "Step \(index + 1) · \(plan.status.rawValue.capitalized)" : "Step \(index + 1) of \(steps.count)"
            let group = part.package.manifest.explodedView?.groups.first { $0.bodyIDs == pull.bodies }
            let names = group?.name ?? RemovalMovie.label(for: pull, records: records)
            panels.append(.init(bodies: pose(pull, start: failed), label: label, dimensions: names,
                                measurement: "\(pull.direction.rawValue.uppercased())   \(StudySheet.number(pull.distance)) mm", flagged: failed))
            if pull.exits { gone.formUnion(pull.bodies) }
        }
        return try await StudySheet.render(panels, view: camera, preset: .gallery)
    }
}
