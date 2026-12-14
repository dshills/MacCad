import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static var flangeArray: Object {
        let hole = modelingObject(["along": number, "rise": number, "diameter": number],
                                  requiring: ["along", "rise", "diameter"])
        let fields: Object = ["edge": choice(SheetMetalParameters.Edge.allCases.map(\.rawValue)),
                              "height": number, "relief": number,
                              "holes": ["type": "array", "items": hole, "maxItems": SheetMetalParameters.maxPunches]]
        return ["type": "array", "maxItems": 4,
                "items": modelingObject(fields, requiring: ["edge", "height", "relief"])]
    }

    static var editSheetMetalTool: Tool {
        let index: Object = ["type": "integer", "minimum": 1]
        func rows(_ fields: Object, requiring required: [String], limit: Int) -> Object {
            ["type": "array", "items": modelingObject(fields, requiring: required), "minItems": 1, "maxItems": limit]
        }
        let runs = rows(["run": index, "length": modelDimension], requiring: ["run", "length"],
                        limit: SheetMetalParameters.maxBends + 1)
        let bends = rows(["bend": index, "degrees": modelDimension, "insideRadius": modelDimension, "useDefaultRadius": boolean,
                          "kFactor": modelDimension, "allowance": modelDimension, "deduction": modelDimension, "useDefaultKFactor": boolean],
                         requiring: ["bend"],
                         limit: SheetMetalParameters.maxBends)
        let punches = rows(["action": choice(["add", "update", "remove"]), "id": string, "run": index,
                            "along": modelDimension, "across": modelDimension, "diameter": modelDimension,
                            "kind": punchKind, "centerDistance": modelDimension, "rotationDegrees": modelDimension,
                            "neckWidth": modelDimension, "windowLength": modelDimension, "windowWidth": modelDimension,
                            "grid": punchGrid, "ring": punchRing, "skip": punchSkip,
                            "alongFrom": punchAlongFrom, "acrossFrom": punchAcrossFrom],
                           requiring: ["action"], limit: SheetMetalParameters.maxPunches)
        return tool("edit_sheet_metal", "Preview changes to a saved sheet by featureID. Replace flanges as a set with edge, height, relief and optional holes (along, rise, diameter) in mm. Omit to preserve or send [] to remove. Set flat, runBasis (tangent or outside), stock dimensions, one-based runEdits or bendEdits, or punchEdits by ID. Use numbers or formulas. Omitted dimensions retain their bindings. Changing runBasis reinterprets the entered lengths and formulas. Set alongFrom (start, end, outsideStart, outsideEnd) and acrossFrom (near, far) to reinterpret the seed and ring center without changing grid and rotation signs. Set degrees, insideRadius and one of kFactor, allowance or deduction per bend. Setting one clears the other overrides. Set useDefaultRadius or useDefaultKFactor true to restore a sheet default. Choose slotAlong or slotAcross with centerDistance, window with overall windowLength, windowWidth and corner diameter (zero for square corners), or round for a hole. For keyhole use along and across at the head center, diameter for the head, neckWidth and centerDistance to the round end. Zero rotation points along the run. For hexagon, diameter is across flats. For notch set across to zero, windowLength along the edge, windowWidth for depth and diameter for corner arcs (zero for square, equal to length for a U-slot). For vNotch use the same length and depth with diameter and across both zero. Select acrossFrom near or far. Use ±180 degrees for an open hem with openHemGap twice the inside radius. Turn farther up to ±359 degrees for a curl. Keep the legs apart. Outside lengths for hems and curls reach the nose. Read curlOpeningDegrees for the remaining arc. For cornerClip use zero along, across and diameter, no pattern, and the first start or last end with near or far. windowLength sets the across setback and windowWidth the along setback. For endNotch or endVNotch set along to zero and alongFrom to start on the first run or end on the last. Place across the edge with across. Window length spans the mouth and width sets depth. Use one column with no row offset. Set rotationDegrees for hexagons, slots, keyholes or windows. Edit a pattern by seedID. Set skip to a list of positions from 2 onward or [] to restore all. Replacing a pattern clears skip unless included. Omit grid and ring to retain it. Supply a replacement grid or ring with optional signed sweepDegrees and rotateCopies. Set grid columns and rows to 1 to keep only the seed. Review the native plan before applying.",
                    ["featureID": string, "revision": integer, "flat": boolean, "width": modelDimension,
                     "thickness": modelDimension, "insideRadius": modelDimension, "kFactor": modelDimension,
                     "flanges": flangeArray, "runBasis": choice(["tangent", "outside"]), "runEdits": runs, "bendEdits": bends, "punchEdits": punches], requiring: ["featureID", "revision"])
    }

    static func sheetNestTool(export: Bool) -> Tool {
        var fields: Object = ["featureID": string, "revision": integer, "stockWidthMM": number, "stockHeightMM": number,
                              "gapMM": number, "marginMM": number, "allowRotation": boolean,
                              "quantity": ["type": "integer", "minimum": 1, "maximum": SheetNest.limit]]
        var required = ["featureID", "revision", "stockWidthMM", "stockHeightMM", "gapMM", "marginMM"]
        if export {
            fields["path"] = string
            fields["overwrite"] = boolean
            fields["includeBends"] = boolean
            required.append("path")
        }
        let action = export ? "Export the nested CUT layer to an absolute .dxf path with optional bend layers."
                            : "Preview a sheet layout without editing the document."
        return tool(export ? "export_nested_dxf" : "nest_sheet",
                    action + " Repeat one developed feature before downstream cuts. Use rectangular spacing on one sheet. Omit quantity to fill up to 64. Rotation defaults off. Origins are lower-left envelope corners in mm. Rotate the blank first, then apply translationMM.",
                    fields, requiring: required, readOnly: !export)
    }

    func sheetNest(_ args: Arguments, in window: DocumentWindow, export: Bool) async throws -> Object {
        let part = window.sceneDocument.part
        let sheet = try savedSheet(args, in: part)
        let plan = try SheetNest(sheet: sheet, stock: Point2(args.required("stockWidthMM"), args.required("stockHeightMM")),
                                 margin: args.required("marginMM"), gap: args.required("gapMM"),
                                 allowRotation: args.optional("allowRotation") ?? false, quantity: args.optional("quantity"))
        let rows: [Object] = plan.placements.enumerated().map { index, item in
            ["number": index + 1, "originMM": [item.origin.x, item.origin.y], "sizeMM": [item.size.x, item.size.y],
             "rotationDegrees": item.quarterTurn ? 90 : 0, "translationMM": [item.offset.x, item.offset.y]]
        }
        var result: Object = ["revision": part.package.manifest.revision, "featureID": try args.required("featureID") as String,
                              "stockWidthMM": plan.stock.x, "stockHeightMM": plan.stock.y, "gapMM": plan.gap,
                              "marginMM": plan.margin, "allowRotation": plan.allowRotation, "quantity": rows.count,
                              "blankAreaMM2": plan.blankArea, "utilizationPercent": 100 * plan.utilization,
                              "placements": rows, "limit": SheetNest.limit]
        if export {
            let url = try args.path(extensions: ["dxf"])
            let overwrite: Bool = try args.optional("overwrite") ?? false
            let bends: Bool = try args.optional("includeBends") ?? false
            try await withModelExportTicket(in: window) { ticket in
                try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                    try plan.dxf(includeBends: bends).write(to: staged)
                }
            }
            result["path"] = url.path
            result["includeBends"] = bends
        }
        return result
    }

    func savedSheet(_ args: Arguments, in part: PartEvaluation) throws -> SheetMetalParameters {
        let id: CADID = try args.required("featureID")
        guard part.states[id] == .valid,
              let row = part.package.manifest.features.first(where: { $0.id == id }),
              case .sheetMetal(let sheet) = row.parameters else { throw MCPFailure("Choose a valid Sheet Metal feature.") }
        return sheet
    }

    func sheetDimensions(_ sheet: SheetMetalParameters) -> Object {
        var dimensions: Object = ["flatLength": sheet.flatLength, "width": sheet.width, "blankWidth": sheet.blankWidth,
                                  "bendCount": sheet.bendCount, "punchCount": sheet.punchCount,
                                  "bendCenters": sheet.bendCenters, "allowances": sheet.allowances]
        if let flanges = sheet.flanges {
            dimensions["flanges"] = flanges.map { flange -> Object in
                let holes: [Object] = (flange.holes ?? []).map { ["along": $0.along, "rise": $0.rise, "diameter": $0.diameter] }
                return ["edge": flange.edge.rawValue, "height": flange.height, "relief": flange.relief, "holes": holes]
            }
            dimensions["flangeLayout"] = sheet.flangeLayout.map { row -> Object in
                ["id": row.flange.edge.rawValue, "degrees": 90, "direction": "up", "allowance": sheet.flangeAllowance,
                 "start": [row.start.x, row.start.y], "end": [row.end.x, row.end.y],
                 "flatCenters": row.holes.map { [$0.x, $0.y] }]
            }
        }
        return dimensions
    }

    func sheetTable(_ sheet: SheetMetalParameters, revision: UInt64) -> Object {
        let rows: [Object] = sheet.bendStations.map { bend in
            var row: Object = ["number": bend.number, "direction": bend.direction, "degrees": bend.degrees,
             "insideRadius": bend.insideRadius, "usesDefaultRadius": sheet.bendRadii[bend.number - 1] == nil,
             "kFactor": bend.kFactor, "usesDefaultKFactor": sheet.bendKFactors[bend.number - 1] == nil
                 && sheet.bendAllowances[bend.number - 1] == nil && sheet.bendDeductions[bend.number - 1] == nil,
             "usesDeduction": sheet.bendDeductions[bend.number - 1] != nil,
             "deduction": bend.deduction, "outsideSetback": bend.outsideSetback,
             "usesAllowance": sheet.bendAllowances[bend.number - 1] != nil,
             "start": bend.start, "center": bend.center, "end": bend.end, "allowance": bend.allowance]
            if let gap = bend.openHemGap { row["openHemGap"] = gap }
            if let opening = bend.curlOpeningDegrees { row["curlOpeningDegrees"] = opening }
            return row
        }
        let seeds = Dictionary(sheet.punchSeeds.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var skipped: Set<Int> = []
        var seedID: CADID?, grid: SheetMetalParameters.Punch.Grid?, ring: SheetMetalParameters.Punch.Ring?, index = 0
        let holes: [Object] = zip(sheet.cutouts, sheet.flatPunchCenters).map { punch, center in
            if punch.grid != nil || punch.ring != nil {
                seedID = punch.id
                skipped = Set(punch.skippedPositions)
                grid = punch.grid
                ring = punch.ring
                index = 0
            }
            var row: Object = ["id": punch.id.description, "run": punch.run, "along": punch.along, "across": punch.across,
                               "diameter": punch.diameter, "kind": punch.kind.rawValue, "flatCenter": [center.x, center.y]]
            if let seed = seeds[punch.id],
               seed.alongReference != .start || seed.acrossReference != .near {
                var input: Object = ["alongFrom": seed.alongReference.rawValue, "acrossFrom": seed.acrossReference.rawValue,
                                     "along": seed.along, "across": seed.across]
                if let circle = seed.ring {
                    input["centerAlong"] = circle.centerAlong
                    input["centerAcross"] = circle.centerAcross
                }
                row["input"] = input
            }
            if punch.kind == .keyhole {
                row["neckWidth"] = punch.windowWidth
            } else if let length = punch.windowLength, let width = punch.windowWidth {
                row["windowLength"] = length
                row["windowWidth"] = width
            }
            if !punch.skippedPositions.isEmpty { row["skip"] = punch.skippedPositions }
            if punch.degrees != 0 { row["rotationDegrees"] = punch.degrees }
            if let span = punch.centerDistance { row["centerDistance"] = span }
            if let pattern = ring, let seedID {
                row["seedID"] = seedID.description
                row["instance"] = index + 1
                if index == 0 {
                    var definition: Object = ["count": pattern.count, "centerAlong": pattern.centerAlong, "centerAcross": pattern.centerAcross]
                    definition["sweepDegrees"] = pattern.sweepDegrees
                    definition["rotateCopies"] = pattern.rotateCopies
                    row["ring"] = definition
                }
                repeat { index += 1 } while skipped.contains(index + 1)
                if index == pattern.count { ring = nil }
            } else if let pattern = grid, let seedID {
                row["seedID"] = seedID.description
                row["column"] = index % pattern.columns + 1
                row["row"] = index / pattern.columns + 1
                if index == 0 {
                    var definition: Object = ["columns": pattern.columns, "rows": pattern.rows]
                    if let pitch = pattern.alongPitch { definition["alongPitch"] = pitch }
                    if let pitch = pattern.acrossPitch { definition["acrossPitch"] = pitch }
                    if let angle = pattern.angleDegrees { definition["angleDegrees"] = angle }
                    if let offset = pattern.rowOffset { definition["rowOffset"] = offset }
                    row["grid"] = definition
                }
                repeat { index += 1 } while skipped.contains(index + 1)
                if index == pattern.columns * pattern.rows { grid = nil }
            }
            return row
        }
        let table: Object = ["revision": revision, "width": sheet.width, "thickness": sheet.thickness, "insideRadius": sheet.insideRadius, "punches": holes,
                "kFactor": sheet.kFactor, "runs": sheet.runDimensions, "runBasis": sheet.runBasis.rawValue,
                "tangentRuns": sheet.runs, "outsideLengths": sheet.outsideLengths, "flat": sheet.flat, "flatLength": sheet.flatLength, "bends": rows]
        return sheetDimensions(sheet).merging(table) { _, new in new }
    }

    private func punchRing(_ raw: Any, id: CADID, dimension: (Any, ModelInputError.Field, ParameterKind) throws -> Double) throws
        -> SheetMetalParameters.Punch.Ring {
        guard let item = raw as? Object, Set(item.keys).isSubset(of: ["centerAlong", "centerAcross", "count", "sweepDegrees", "rotateCopies"]),
              let x = item["centerAlong"], let y = item["centerAcross"] else {
            throw MCPFailure("Supply count, centerAlong and centerAcross for a punch ring.")
        }
        return try .init(count: Arguments(values: item).required("count"),
                         centerAlong: dimension(x, .punchCenterAlong(id), .length),
                         centerAcross: dimension(y, .punchCenterAcross(id), .length),
                         sweepDegrees: item["sweepDegrees"].map { try dimension($0, .punchSweep(id), .angle) } ?? 360,
                         rotateCopies: Arguments(values: item).optional("rotateCopies") ?? false)
    }

    private func punchGrid(_ raw: Any, id: CADID, dimension: (Any, ModelInputError.Field, ParameterKind) throws -> Double) throws
        -> SheetMetalParameters.Punch.Grid? {
        guard let item = raw as? Object, Set(item.keys).isSubset(of: ["rows", "columns", "alongPitch", "acrossPitch", "rowOffset", "angleDegrees"]) else {
            throw MCPFailure("Supply grid counts and pitches for the repeated axes.")
        }
        let args = Arguments(values: item)
        let columns: Int = try args.required("columns"), rows: Int = try args.required("rows")
        if columns == 1, rows == 1, item.count == 2 { return nil }
        return try .init(columns: columns, rows: rows,
                         alongPitch: item["alongPitch"].map { try dimension($0, .punchAlongPitch(id), .length) },
                         acrossPitch: item["acrossPitch"].map { try dimension($0, .punchAcrossPitch(id), .length) },
                         rowOffset: item["rowOffset"].map { try dimension($0, .punchRowOffset(id), .length) },
                         angleDegrees: item["angleDegrees"].map { try dimension($0, .punchGridAngle(id), .angle) } ?? 0)
    }

    func sheetMetal(_ args: Arguments, in part: PartEvaluation) throws -> (feature: Feature, sheet: SheetMetalParameters) {
        let manifest = part.package.manifest
        let values = try manifest.parameterResolution().values
        var expressions: [FeatureExpression] = []
        let names = manifest.parameterNamesByID
        func dimension(_ raw: Any?, _ field: ModelInputError.Field, _ kind: ParameterKind = .length) throws -> Double {
            try modelDimensionValue(raw, field, kind, values: values, names: names, expressions: &expressions)
        }
        let runs = try args.array("runs"), angles = try args.array("bendDegrees")
        guard angles.count <= SheetMetalParameters.maxBends, runs.count == angles.count + 1 else {
            throw MCPFailure("Use one more straight run than bends, with up to 16 bends.")
        }
        var radii = Array<Double?>(repeating: nil, count: angles.count)
        if args.values["bendRadii"] != nil {
            for raw in try args.array("bendRadii") {
                guard let item = raw as? Object else { throw MCPFailure("Expected a bend radius.") }
                let n: Int = try Arguments(values: item).required("bend")
                guard n > 0, n <= angles.count, radii[n - 1] == nil else {
                    throw MCPFailure("Set a radius once per existing bend, numbered from 1.")
                }
                radii[n - 1] = try dimension(item["insideRadius"], .sheetBendRadius(n - 1))
            }
        }
        var factors = Array<Double?>(repeating: nil, count: angles.count)
        if args.values["bendKFactors"] != nil {
            for raw in try args.array("bendKFactors") {
                guard let item = raw as? Object else { throw MCPFailure("Expected a bend K-factor.") }
                let n: Int = try Arguments(values: item).required("bend")
                guard n > 0, n <= angles.count, factors[n - 1] == nil else {
                    throw MCPFailure("Set a K-factor once per existing bend, numbered from 1.")
                }
                factors[n - 1] = try dimension(item["kFactor"], .sheetBendKFactor(n - 1), .number)
            }
        }
        var allowances = [Double?](repeating: nil, count: angles.count)
        if args.values["bendAllowances"] != nil {
            for raw in try args.array("bendAllowances") {
                guard let item = raw as? Object else { throw MCPFailure("Expected a bend allowance.") }
                let n: Int = try Arguments(values: item).required("bend")
                guard n > 0, n <= angles.count, allowances[n - 1] == nil else {
                    throw MCPFailure("Set an allowance once per existing bend, numbered from 1.")
                }
                allowances[n - 1] = try dimension(item["allowance"], .sheetBendAllowance(n - 1))
            }
        }
        var deductions = [Double?](repeating: nil, count: angles.count)
        if args.values["bendDeductions"] != nil {
            for raw in try args.array("bendDeductions") {
                guard let item = raw as? Object else { throw MCPFailure("Expected a bend deduction.") }
                let n: Int = try Arguments(values: item).required("bend")
                guard n > 0, n <= angles.count, deductions[n - 1] == nil else {
                    throw MCPFailure("Set a deduction once per existing bend, numbered from 1.")
                }
                deductions[n - 1] = try dimension(item["deduction"], .sheetBendDeduction(n - 1))
            }
        }
        let rawPunches = try args.values["punches"] == nil ? [] : args.array("punches")
        guard rawPunches.count <= SheetMetalParameters.maxPunches else { throw MCPFailure("Use up to 64 punches.") }
        let punches = try rawPunches.map { raw -> SheetMetalParameters.Punch in
            guard let item = raw as? Object, Set(item.keys).subtracting(["kind", "centerDistance", "rotationDegrees", "neckWidth", "windowLength", "windowWidth", "grid", "ring", "skip", "alongFrom", "acrossFrom"]) == ["run", "along", "across", "diameter"] else {
                throw MCPFailure("Each punch needs run, along, across and diameter.")
            }
            let id = CADID()
            guard item["grid"] == nil || item["ring"] == nil else { throw MCPFailure("Choose a grid or a ring.") }
            let ring = try item["ring"].map { raw in
                try punchRing(raw, id: id) { try dimension($0, $1, $2) }
            }
            let grid = try item["grid"].flatMap { raw in
                try punchGrid(raw, id: id) { try dimension($0, $1, $2) }
            }
            let kind: SheetMetalParameters.Punch.Kind = try Arguments(values: item).optional("kind") ?? .round
            if (kind == .round || kind.isNotch) && item["rotationDegrees"] != nil {
                throw MCPFailure("Round punches and edge notches have no rotation.")
            }
            return try .init(id: id, run: Arguments(values: item).required("run"),
                             along: dimension(item["along"], .punchAlong(id)), across: dimension(item["across"], .punchAcross(id)),
                             diameter: dimension(item["diameter"], .punchDiameter(id)),
                             kind: kind,
                             centerDistance: item["centerDistance"].map { try dimension($0, .punchSpan(id)) },
                             windowLength: item["windowLength"].map { try dimension($0, .punchLength(id)) },
                             windowWidth: punchWidthInput(item, kind: kind).map { try dimension($0, .punchWidth(id)) }, grid: grid, ring: ring,
                             rotationDegrees: item["rotationDegrees"].map { try dimension($0, .punchRotation(id), .angle) } ?? 0,
                             skippedPositions: Arguments(values: item).optional("skip") ?? [],
                             alongFrom: Arguments(values: item).optional("alongFrom") ?? .start,
                             acrossFrom: Arguments(values: item).optional("acrossFrom") ?? .near)
        }
        let sheet = try SheetMetalParameters(
            width: dimension(args.values["width"], .sheetWidth), thickness: dimension(args.values["thickness"], .amount),
            insideRadius: dimension(args.values["insideRadius"], .sheetRadius), kFactor: dimension(args.values["kFactor"], .sheetKFactor, .number),
            runs: runs.enumerated().map { try dimension($1, .sheetRun($0)) },
            bendDegrees: angles.enumerated().map { try dimension($1, .sheetBend($0), .angle) },
            flat: args.optional("flat") ?? false, punches: punches, bendRadii: radii, bendKFactors: factors,
            bendAllowances: allowances, bendDeductions: deductions, runBasis: args.optional("runBasis") ?? .tangent,
            flanges: args.optional("flanges"))
        return (try Feature(.sheetMetal(sheet), inputs: [], name: args.optional("name"), expressions: expressions), sheet)
    }

    // A keyhole and a window share the native width field but drive different dimensions.
    private func punchWidthInput(_ row: Object, kind: SheetMetalParameters.Punch.Kind) throws -> Any? {
        if kind == .keyhole {
            guard row["windowWidth"] == nil, row["windowLength"] == nil else {
                throw MCPFailure("Use neckWidth and centerDistance for a keyhole.")
            }
            return row["neckWidth"]
        }
        guard row["neckWidth"] == nil else { throw MCPFailure("Only keyholes take neckWidth.") }
        return row["windowWidth"]
    }

    func editSheetMetal(_ args: Arguments, package: inout PartPackage, in part: PartEvaluation) throws -> CADID {
        let id: CADID = try args.required("featureID")
        let original = try savedSheet(args, in: part)
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id }) else {
            throw MCPFailure("Unknown sheet feature.")
        }
        var feature = package.manifest.features[index]
        var expressions = feature.expressions
        let values = try package.manifest.parameterResolution().values
        let names = package.manifest.parameterNamesByID
        func dimension(_ raw: Any?, _ field: ModelInputError.Field, _ prior: Double?, _ kind: ParameterKind = .length) throws -> Double {
            if raw == nil, let prior { return prior }
            expressions.removeAll { $0.field == field }
            return try modelDimensionValue(raw, field, kind, values: values, names: names, expressions: &expressions)
        }
        func changes(_ name: String) throws -> [Arguments] {
            guard args.values[name] != nil else { return [] }
            let rows = try args.array(name)
            guard !rows.isEmpty else { throw MCPFailure("Supply at least one edit in \(name).") }
            return try rows.map { item in
                guard let row = item as? Object else { throw MCPFailure("Expected a sheet edit.") }
                return Arguments(values: row)
            }
        }

        var runs = original.runDimensions, angles = original.bendDegrees, punches = original.punchSeeds, radii = original.bendRadii
        var factors = original.bendKFactors, allowances = original.bendAllowances, deductions = original.bendDeductions
        var seenRuns = Set<Int>(), seenBends = Set<Int>(), seenPunches = Set<CADID>()
        for row in try changes("runEdits") {
            let n: Int = try row.required("run")
            guard (1...runs.count).contains(n), seenRuns.insert(n).inserted else {
                throw MCPFailure("Choose each existing straight run at most once, numbered from 1.")
            }
            runs[n - 1] = try dimension(row.values["length"], .sheetRun(n - 1), nil)
        }
        for row in try changes("bendEdits") {
            let n: Int = try row.required("bend")
            guard n > 0, n <= angles.count, seenBends.insert(n).inserted else {
                throw MCPFailure("Choose each existing bend at most once, numbered from 1.")
            }
            let reset: Bool = try row.optional("useDefaultRadius") ?? false
            let resetK: Bool = try row.optional("useDefaultKFactor") ?? false
            let changesK = row.values["kFactor"] != nil, changesAllowance = row.values["allowance"] != nil
            let overrides = [resetK, changesK, changesAllowance, row.values["deduction"] != nil].filter { $0 }
            guard row.values["degrees"] != nil || row.values["insideRadius"] != nil || reset || !overrides.isEmpty else {
                throw MCPFailure("Change the bend angle, radius, K-factor, allowance or deduction, or restore a sheet default.")
            }
            if !overrides.isEmpty {
                guard overrides.count == 1 else {
                    throw MCPFailure("Choose a bend allowance, deduction, K-factor or the sheet default.")
                }
                expressions.removeAll {
                    $0.field == .sheetBendKFactor(n - 1) || $0.field == .sheetBendAllowance(n - 1) || $0.field == .sheetBendDeduction(n - 1)
                }
                deductions[n - 1] = try row.values["deduction"].map { try dimension($0, .sheetBendDeduction(n - 1), nil) }
                factors[n - 1] = try row.values["kFactor"].map { try dimension($0, .sheetBendKFactor(n - 1), nil, .number) }
                allowances[n - 1] = try row.values["allowance"].map { try dimension($0, .sheetBendAllowance(n - 1), nil) }
            }
            if let degrees = row.values["degrees"] {
                angles[n - 1] = try dimension(degrees, .sheetBend(n - 1), nil, .angle)
            }
            if reset {
                guard row.values["insideRadius"] == nil else { throw MCPFailure("Choose an override or the default radius.") }
                expressions.removeAll { $0.field == .sheetBendRadius(n - 1) }
                radii[n - 1] = nil
            } else if let radius = row.values["insideRadius"] {
                radii[n - 1] = try dimension(radius, .sheetBendRadius(n - 1), nil)
            }
        }
        for row in try changes("punchEdits") {
            let action: String = try row.required("action")
            let punchID: CADID
            let prior: SheetMetalParameters.Punch?
            if action == "add" {
                guard row.values["id"] == nil else { throw MCPFailure("New punch IDs are assigned by MacCad.") }
                punchID = CADID()
                prior = nil
            } else {
                punchID = try row.required("id")
                guard let i = punches.firstIndex(where: { $0.id == punchID }), seenPunches.insert(punchID).inserted else {
                    throw MCPFailure("Use a punch ID or pattern seedID once per sheet edit.")
                }
                if action == "remove" {
                    guard row.values.count == 2 else { throw MCPFailure("Remove a punch with just action and id.") }
                    punches.remove(at: i)
                    let fields: Set<ModelInputError.Field> = [.punchAlong(punchID), .punchAcross(punchID), .punchDiameter(punchID),
                                                                .punchSpan(punchID), .punchLength(punchID), .punchWidth(punchID), .punchRotation(punchID),
                                                                .punchAlongPitch(punchID), .punchAcrossPitch(punchID), .punchRowOffset(punchID), .punchGridAngle(punchID),
                                                                .punchCenterAlong(punchID), .punchCenterAcross(punchID), .punchSweep(punchID)]
                    expressions.removeAll { fields.contains($0.field) }
                    continue
                }
                guard action == "update", row.values.count > 2 else { throw MCPFailure("Supply a punch dimension or run to update.") }
                prior = punches[i]
            }
            guard let run = try row.optional("run") ?? prior?.run else { throw MCPFailure("Choose a run for the new punch.") }
            let kind: SheetMetalParameters.Punch.Kind = try row.optional("kind") ?? prior?.kind ?? .round
            let widthInput = try punchWidthInput(row.values, kind: kind)
            let length: Double?, width: Double?
            if kind == .keyhole {
                expressions.removeAll { $0.field == .punchLength(punchID) }
                length = nil
                width = try dimension(widthInput, .punchWidth(punchID), prior?.kind == .keyhole ? prior?.windowWidth : nil)
            } else if kind == .window || kind.isNotch {
                length = try dimension(row.values["windowLength"], .punchLength(punchID), prior?.windowLength)
                width = try dimension(widthInput, .punchWidth(punchID), prior?.kind == .keyhole ? nil : prior?.windowWidth)
            } else {
                guard row.values["windowLength"] == nil && row.values["windowWidth"] == nil else {
                    throw MCPFailure("Only windows and edge notches take windowLength and windowWidth.")
                }
                expressions.removeAll { $0.field == .punchLength(punchID) || $0.field == .punchWidth(punchID) }
                length = nil
                width = nil
            }
            let span: Double?
            if kind != .slotAlong && kind != .slotAcross && kind != .keyhole {
                guard row.values["centerDistance"] == nil else { throw MCPFailure("Only slots and keyholes take a centerDistance.") }
                expressions.removeAll { $0.field == .punchSpan(punchID) }
                span = nil
            } else {
                span = try dimension(row.values["centerDistance"], .punchSpan(punchID), prior?.centerDistance)
            }
            let rotation: Double
            if kind == .round || kind.isNotch {
                guard row.values["rotationDegrees"] == nil else { throw MCPFailure("Round punches and edge notches have no rotation.") }
                expressions.removeAll { $0.field == .punchRotation(punchID) }
                rotation = 0
            } else {
                rotation = try dimension(row.values["rotationDegrees"], .punchRotation(punchID), prior?.degrees ?? 0, .angle)
            }
            var skipped = prior?.skippedPositions ?? []
            var grid = prior?.grid, ring = prior?.ring
            if row.values["grid"] != nil || row.values["ring"] != nil {
                guard row.values["grid"] == nil || row.values["ring"] == nil else { throw MCPFailure("Choose a grid or a ring.") }
                skipped = []
                let patternFields: Set<ModelInputError.Field> = [
                    .punchAlongPitch(punchID), .punchAcrossPitch(punchID), .punchRowOffset(punchID), .punchGridAngle(punchID),
                    .punchCenterAlong(punchID), .punchCenterAcross(punchID), .punchSweep(punchID)
                ]
                expressions.removeAll { patternFields.contains($0.field) }
                grid = try row.values["grid"].flatMap { raw in
                    try punchGrid(raw, id: punchID) { try dimension($0, $1, nil, $2) }
                }
                ring = try row.values["ring"].map { raw in
                    try punchRing(raw, id: punchID) { try dimension($0, $1, nil, $2) }
                }
            }
            let punch = try SheetMetalParameters.Punch(id: punchID, run: run,
                along: dimension(row.values["along"], .punchAlong(punchID), prior?.along),
                across: dimension(row.values["across"], .punchAcross(punchID), prior?.across),
                diameter: dimension(row.values["diameter"], .punchDiameter(punchID), prior?.diameter), kind: kind,
                centerDistance: span, windowLength: length, windowWidth: width, grid: grid, ring: ring, rotationDegrees: rotation,
                skippedPositions: row.optional("skip") ?? skipped,
                alongFrom: row.optional("alongFrom") ?? prior?.alongReference ?? .start,
                acrossFrom: row.optional("acrossFrom") ?? prior?.acrossReference ?? .near)
            if let i = punches.firstIndex(where: { $0.id == punchID }) { punches[i] = punch }
            else { punches.append(punch) }
        }
        let flanges: [SheetMetalParameters.Flange]? = try args.optional("flanges") ?? original.flanges
        let edited = try SheetMetalParameters(
            width: dimension(args.values["width"], .sheetWidth, original.width),
            thickness: dimension(args.values["thickness"], .amount, original.thickness),
            insideRadius: dimension(args.values["insideRadius"], .sheetRadius, original.insideRadius),
            kFactor: dimension(args.values["kFactor"], .sheetKFactor, original.kFactor, .number),
            runs: runs, bendDegrees: angles, flat: args.optional("flat") ?? original.flat, punches: punches,
            bendRadii: radii, bendKFactors: factors, bendAllowances: allowances, bendDeductions: deductions,
            runBasis: args.optional("runBasis") ?? original.runBasis, flanges: flanges == [] ? nil : flanges)
        guard edited != original || expressions != feature.expressions else { throw MCPFailure("Choose a change to the sheet.") }
        feature.parameters = .sheetMetal(edited)
        feature.expressions = expressions
        package.manifest.features[index] = feature
        return id
    }
}
