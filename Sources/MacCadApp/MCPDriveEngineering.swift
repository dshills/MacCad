import Foundation
import MacCadCore

extension MacCadMCP {
    static var driveEngineeringTool: Tool {
        typealias Engine = DriveEngineering
        let stage = modelingObject(["kind": choice(Engine.Kind.self), "driverTeeth": integer, "drivenTeeth": integer, "moduleMM": range(0.05...100),
                                    "efficiency": range(0.01...1), "lashMM": range(0...100), "pressureDegrees": range(5...45),
                                    "spiralDegrees": range(-60...60), "taper": range(0...0.6), "planets": integer],
                                   requiring: ["kind", "driverTeeth", "drivenTeeth", "moduleMM"])
        func options<T>(_ fields: [Engine.Field<T>]) -> Object { Dictionary(uniqueKeysWithValues: fields.map { ($0.key, range($0.range)) }) }
        var inputs = options(Engine.inputFields); inputs["shaftMM"] = range(10...40)
        let stock = choice(CatalogBearing.all.map(\.code)), metals = choice(Engine.Alloy.self)
        let tools: Object = [
            "action": choice(["example", "analyze", "optimize", "index"]),
            "divisions": integer, "wormRatio": integer, "circles": array(integer, min: 1, max: 64),
            "changeGears": array(integer, min: 2, max: 16), "step": integer, "inputs": modelingObject(inputs, requiring: []),
            "bearing": stock, "material": metals, "stages": array(stage, min: 1, max: 8), "differential": boolean,
            "document": string, "revision": integer, "bindings": modelingObject(inputs.mapValues { _ in string }, requiring: []),
            "limits": modelingObject(options(Engine.limitFields), requiring: []), "image": boolean, "objective": choice(Engine.Objective.self), "limit": integer,
            "grid": modelingObject(["bearings": array(stock, min: 1, max: CatalogBearing.all.count), "materials": array(metals, min: 1, max: 3),
                                    "insideMM": array(number, min: 1, max: 8), "preloadN": array(number, min: 1, max: 8)], requiring: [])
        ]
        return Tool("maccad_drive_engineering", """
            Read-only drive and bearing screening. example returns the Nautilus reference and grid.
            analyze overrides inputs, bearing code, shaft metal, limits or the entire stage list.
            Distances are signed from bearing A toward B. Planetary stages use sun and fixed ring tooth counts.
            Worm driverTeeth means starts. Optional differential splits after the shaft.
            Bind named inputs with document, revision and bindings, e.g. {"insideMM":"bore"}.
            optimize ranks feasible nondominated shaft, preload and bearing options. image includes the baseline response plot.
            index calculates an exact dividing head setup for divisions (2–3600), wormRatio (default 40),
            circles in priority order and zero-based step. Hole numbers start at 1. Returns whole turns,
            spaces, sector pin count, work angles and equivalent circles. Optional changeGears lists the
            physical stock for differential indexing when simple indexing fails. image adds a sector diagram.
            Review assumptions and notes before using any predictions.
            """, tools, requiring: ["action"], readOnly: true)
    }

    func driveEngineering(_ args: Arguments, pngs: inout [Data]) throws -> Object {
        typealias Engine = DriveEngineering
        let action: String = try args.required("action")
        let indexing = ["divisions", "wormRatio", "circles", "step", "changeGears"]
        if action == "index" {
            try args.requireKeys(Set(indexing + ["action", "image"]), "Use only indexing inputs for index.")
            let plan = try Engine.IndexPlan(divisions: args.required("divisions"), wormRatio: args.optional("wormRatio") ?? 40,
                                            circles: args.optional("circles") ?? Engine.IndexPlan.standard,
                                            step: args.optional("step") ?? 0, changeGears: args.optional("changeGears") ?? [])
            if try args.optional("image") == true {
                pngs.append(try IndexSector(plan: plan).renderPNG(width: 720, height: 398, error: "Could not render the indexing plate."))
            }
            guard let result = try json(plan) as? Object else { throw MCPFailure("Unable to encode the indexing plan.") }
            return result
        }
        guard !args.hasAny(indexing) else { throw MCPFailure("Use index for dividing head settings.") }
        var study = Engine.Study(), search = Engine.Search()
        guard ["example", "analyze", "optimize"].contains(action) else { throw MCPFailure("Choose example, analyze, index or optimize.") }
        if action == "example" { try args.requireKeys(["action", "image"], "Use analyze or optimize to change the reference case.") }
        if action != "optimize", args.hasAny(["objective", "grid", "limit"]) { throw MCPFailure("Only optimize accepts search settings.") }
        if args.has("stages") {
            study.stages = try args.array("stages").map { raw in
                guard let object = raw as? Object else { throw MCPFailure("Expected a stage object.") }
                let row = Arguments(values: object), kind: Engine.Kind = try row.required("kind")
                return try Engine.Stage(kind: kind, driverTeeth: row.required("driverTeeth"), drivenTeeth: row.required("drivenTeeth"), moduleMM: row.required("moduleMM"),
                                        efficiency: row.optional("efficiency") ?? Engine.Stage.sample(kind).efficiency, lashMM: row.optional("lashMM") ?? 0.06,
                                        pressureDegrees: row.optional("pressureDegrees") ?? 20, spiralDegrees: row.optional("spiralDegrees") ?? (kind == .worm ? 12 : 0),
                                        taper: row.optional("taper") ?? 0, planets: row.optional("planets") ?? (kind == .planetary ? 3 : 1))
            }
        }
        study.differential = try args.optional("differential") ?? false; study.material = try args.optional("material") ?? study.material
        var values: [String: Double] = try args.optional("inputs") ?? [:], reply: Object = [:]
        let bindings: [String: String] = try args.optional("bindings") ?? [:]
        if !bindings.isEmpty || args.hasAny(["document", "revision"]) {
            let handle: String = try args.required("document"), revision: UInt64 = try args.required("revision")
            guard let doc = application.mcpWindows.first(where: { $0.automationID == handle })?.sceneDocument,
                  doc.part.package.manifest.revision == revision, !bindings.isEmpty else {
                throw MCPFailure("Supply a live document, current revision and at least one input binding.")
            }
            let parameters = try doc.part.package.manifest.parameterValues()
            for (key, name) in bindings {
                let kind: ParameterKind = key.hasSuffix("MM") ? .length : .number
                guard values[key] == nil, let p = parameters[name], p.kind == kind else {
                    throw MCPFailure("Bind \(key) to one \(kind.rawValue) parameter and remove any duplicate numeric input.")
                }
                values[key] = p.value
            }
            reply.merge(["bindings": bindings, "revision": revision, "document": handle]) { _, v in v }
        }
        if let code: String = try args.optional("bearing") { study.bearing = code }
        if let size = values.removeValue(forKey: "shaftMM") {
            let matches = CatalogBearing.all.filter { abs($0.bore - size) < 1e-6 }
            if !matches.contains(where: { $0.code == study.bearing }) {
                guard !args.has("bearing"), let stock = matches.first else { throw MCPFailure("Use a shaft diameter matching an available bearing seat.") }
                study.bearing = stock.code
            }
        }
        func apply<T>(_ map: [String: Double], to target: inout T, using fields: [Engine.Field<T>]) throws {
            for (key, input) in map {
                guard let field = fields.first(where: { $0.key == key }) else { throw MCPFailure("Unknown drive field \(key).") }
                target[keyPath: field.path] = input
            }
        }
        try apply(values, to: &study.inputs, using: Engine.inputFields); try apply(args.optional("limits") ?? [:], to: &study.limits, using: Engine.limitFields)
        let report = try study.run()
        reply.merge(["inputs": try json(study.inputs), "limits": try json(study.limits), "bearing": study.bearing, "material": study.material.rawValue,
                     "stages": try json(study.stages), "differential": study.differential, "report": try json(report), "assumptions": Engine.assumptions]) { _, v in v }
        if action != "analyze" {
            if args.has("grid") {
                let g = try args.sub("grid")
                search.bearings = try g.optional("bearings") ?? search.bearings; search.materials = try g.optional("materials") ?? search.materials
                search.insideMM = try g.optional("insideMM") ?? search.insideMM; search.preloadN = try g.optional("preloadN") ?? search.preloadN
            }
            search.objective = try args.optional("objective") ?? .balanced; search.limit = try args.optional("limit") ?? search.limit
            reply["grid"] = ["bearings": search.bearings, "materials": search.materials.map(\.rawValue), "insideMM": search.insideMM, "preloadN": search.preloadN] as Object
            if action == "optimize" { reply["objective"] = search.objective.rawValue; reply["search"] = try json(Engine.optimize(study, search: search)) }
            else { reply["catalog"] = CatalogBearing.all.map(\.info) }
        }
        if try args.optional("image") == true { pngs.append(try DriveResponseChart.png(report, study: study)) }
        return reply
    }
}
