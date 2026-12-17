import Foundation
import MacCadCore

extension MacCadMCP {
    static var driveEngineeringTool: Tool {
        typealias Engine = DriveEngineering
        let stage = modelingObject([
            "kind": choice(Engine.Kind.allCases.map(\.rawValue)), "driverTeeth": integer, "drivenTeeth": integer,
            "moduleMM": range(0.05...100), "efficiency": range(0.01...1), "lashMM": range(0...100),
            "pressureDegrees": range(5...45), "spiralDegrees": range(-60...60), "taper": range(0...0.6), "planets": integer
        ], requiring: ["kind", "driverTeeth", "drivenTeeth", "moduleMM"])
        func options<T>(_ fields: [Engine.Field<T>]) -> Object {
            Dictionary(uniqueKeysWithValues: fields.map { ($0.key, range($0.range)) })
        }
        var inputs = options(Engine.inputFields)
        inputs["shaftMM"] = range(10...40)
        let bindings = inputs.mapValues { _ in string }
        func list(_ item: Object, _ max: Int) -> Object {
            ["type": "array", "items": item, "minItems": 1, "maxItems": max]
        }
        let stock = choice(CatalogBearing.all.map(\.code)), metals = choice(Engine.Alloy.allCases.map(\.rawValue))
        let tools: Object = [
            "action": choice(["example", "analyze", "optimize"]), "inputs": modelingObject(inputs, requiring: []),
            "bearing": stock, "material": metals, "stages": list(stage, 8), "differential": boolean,
            "document": string, "revision": integer, "bindings": modelingObject(bindings, requiring: []),
            "limits": modelingObject(options(Engine.limitFields), requiring: []), "image": boolean,
            "objective": choice(Engine.Objective.allCases.map(\.rawValue)), "limit": integer,
            "grid": modelingObject(["bearings": list(stock, CatalogBearing.all.count), "materials": list(metals, 3),
                                    "insideMM": list(number, 8), "preloadN": list(number, 8)], requiring: [])
        ]
        return Tool("maccad_drive_engineering", """
            Read-only drive and bearing screening. example returns the Nautilus reference and grid.
            analyze overrides inputs, bearing code, shaft metal, limits or the entire stage list.
            Distances are signed from bearing A toward B. Planetary stages use sun and fixed ring tooth counts.
            Worm driverTeeth means starts. Optional differential splits after the shaft.
            Bind named inputs with document, revision and bindings, e.g. {"insideMM":"bore"}.
            optimize ranks feasible nondominated shaft, preload and bearing options. image includes the baseline response plot.
            Review assumptions and notes before using any predictions.
            """, tools, requiring: ["action"], readOnly: true)
    }

    func driveEngineering(_ args: Arguments, pngs: inout [Data]) throws -> Object {
        typealias Engine = DriveEngineering
        let action: String = try args.required("action")
        var study = Engine.Study(), search = Engine.Search()
        guard ["example", "analyze", "optimize"].contains(action) else { throw MCPFailure("Choose example, analyze or optimize.") }
        if action == "example", !Set(args.values.keys).isSubset(of: ["action", "image"]) {
            throw MCPFailure("Use analyze or optimize to change the reference case.")
        }
        if action != "optimize", !Set(args.values.keys).isDisjoint(with: ["objective", "grid", "limit"]) {
            throw MCPFailure("Only optimize accepts search settings.")
        }
        if args.values["stages"] != nil {
            study.stages = try args.array("stages").map { raw in
                guard let object = raw as? Object else { throw MCPFailure("Expected a stage object.") }
                let row = Arguments(values: object)
                let kind: Engine.Kind = try row.required("kind")
                return try Engine.Stage(kind: kind, driverTeeth: row.required("driverTeeth"),
                                        drivenTeeth: row.required("drivenTeeth"), moduleMM: row.required("moduleMM"),
                                        efficiency: row.optional("efficiency") ?? Engine.Stage.sample(kind).efficiency,
                                        lashMM: row.optional("lashMM") ?? 0.06, pressureDegrees: row.optional("pressureDegrees") ?? 20,
                                        spiralDegrees: row.optional("spiralDegrees") ?? (kind == .worm ? 12 : 0),
                                        taper: row.optional("taper") ?? 0, planets: row.optional("planets") ?? (kind == .planetary ? 3 : 1))
            }
        }
        study.differential = try args.optional("differential") ?? false
        study.material = try args.optional("material") ?? study.material
        var values: [String: Double] = try args.optional("inputs") ?? [:]
        let bindings: [String: String] = try args.optional("bindings") ?? [:]
        var reply: Object = [:]
        if !bindings.isEmpty || args.values["document"] != nil || args.values["revision"] != nil {
            let handle: String = try args.required("document")
            let revision: UInt64 = try args.required("revision")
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
            reply["bindings"] = bindings
            reply["revision"] = revision
            reply["document"] = handle
        }
        if let code: String = try args.optional("bearing") { study.bearing = code }
        if let size = values.removeValue(forKey: "shaftMM") {
            let matches = CatalogBearing.all.filter { abs($0.bore - size) < 1e-6 }
            if !matches.contains(where: { $0.code == study.bearing }) {
                guard args.values["bearing"] == nil, let stock = matches.first else {
                    throw MCPFailure("Use a shaft diameter matching an available bearing seat.")
                }
                study.bearing = stock.code
            }
        }
        func apply<T>(_ values: [String: Double], to value: inout T, using fields: [Engine.Field<T>]) throws {
            for (key, input) in values {
                guard let field = fields.first(where: { $0.key == key }) else { throw MCPFailure("Unknown drive field \(key).") }
                value[keyPath: field.path] = input
            }
        }
        try apply(values, to: &study.inputs, using: Engine.inputFields)
        try apply(args.optional("limits") ?? [:], to: &study.limits, using: Engine.limitFields)

        let report = try study.run()
        reply["inputs"] = try json(study.inputs)
        reply["limits"] = try json(study.limits)
        reply["bearing"] = study.bearing
        reply["material"] = study.material.rawValue
        reply["stages"] = try json(study.stages)
        reply["differential"] = study.differential
        reply["report"] = try json(report)
        reply["assumptions"] = Engine.assumptions
        if action != "analyze" {
            if args.values["grid"] != nil {
                let grid = Arguments(values: try args.object("grid"))
                search.bearings = try grid.optional("bearings") ?? search.bearings
                search.materials = try grid.optional("materials") ?? search.materials
                search.insideMM = try grid.optional("insideMM") ?? search.insideMM
                search.preloadN = try grid.optional("preloadN") ?? search.preloadN
            }
            search.objective = try args.optional("objective") ?? .balanced
            search.limit = try args.optional("limit") ?? search.limit
            reply["grid"] = ["bearings": search.bearings, "materials": search.materials.map(\.rawValue),
                             "insideMM": search.insideMM, "preloadN": search.preloadN] as Object
            if action == "optimize" {
                reply["objective"] = search.objective.rawValue
                reply["search"] = try json(Engine.optimize(study, search: search))
            } else {
                reply["catalog"] = CatalogBearing.all.map(\.info)
            }
        }
        if try args.optional("image") == true { pngs.append(try DriveResponseChart.png(report, study: study)) }
        return reply
    }
}
