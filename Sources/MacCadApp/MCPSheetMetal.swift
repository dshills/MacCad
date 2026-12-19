import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    private static var flangeFields: Object {
        [
            "edge": choice(SheetMetalParameters.Edge.self), "height": modelDimension, "relief": modelDimension,
            "endRelief": modelDimension, "degrees": modelDimension, "insideRadius": modelDimension, "kFactor": modelDimension,
            "windows": array(uniformObject(["along", "width", "baseDepth", "rise"]), max: SheetMetalParameters.maxPunches),
            "holes": array(uniformObject(["along", "rise", "diameter"]), max: SheetMetalParameters.maxPunches)
        ]
    }

    static var flangeArray: Object {
        array(modelingObject(flangeFields, requiring: ["edge", "height", "relief"]), max: 4)
    }

    static var editSheetMetalTool: Tool {
        let index = intMin(1)
        func rows(_ fields: Object, requiring required: [String], limit: Int) -> Object {
            array(modelingObject(fields, requiring: required), min: 1, max: limit)
        }
        var edgeFields = flangeFields
        for key in ["useStartRelief", "useDefaultRadius", "useDefaultKFactor"] { edgeFields[key] = boolean }
        let edges = rows(edgeFields, requiring: ["edge"], limit: 4)
        let runs = rows(["run": index, "length": modelDimension], requiring: ["run", "length"], limit: SheetMetalParameters.maxBends + 1)
        let bends = rows(["bend": index, "degrees": modelDimension, "insideRadius": modelDimension, "useDefaultRadius": boolean,
                          "kFactor": modelDimension, "allowance": modelDimension, "deduction": modelDimension, "useDefaultKFactor": boolean],
                         requiring: ["bend"], limit: SheetMetalParameters.maxBends)
        let punches = rows(["action": choice(["add", "update", "remove"]), "id": string, "run": index,
                            "along": modelDimension, "across": modelDimension, "diameter": modelDimension,
                            "kind": punchKind, "centerDistance": modelDimension, "rotationDegrees": modelDimension,
                            "neckWidth": modelDimension, "windowLength": modelDimension, "windowWidth": modelDimension,
                            "grid": punchGrid, "ring": punchRing, "skip": punchSkip,
                            "alongFrom": punchAlongFrom, "acrossFrom": punchAcrossFrom],
                           requiring: ["action"], limit: SheetMetalParameters.maxPunches)
        return tool("edit_sheet_metal", "Preview changes to a saved sheet by featureID. Use unfoldedBends (one-based strip indices) or unfoldedEdges (tray side names) with flat:false to open just those bends. Clear with []. Omit to preserve. Use flangeEdits by edge to edit existing walls without losing other bindings. Set useStartRelief, useDefaultRadius or useDefaultKFactor true to clear an override. Wall dimensions accept formulas. Holes and cross-bend windows use numeric mm. Each windows item has along (center), width parallel to edge, baseDepth and rise measured from the tangencies. Pass [] to clear. Alternatively replace flanges as a set with edge, height, relief, optional endRelief, signed degrees (1–179 up or negative down), insideRadius, kFactor and holes (along, rise along the straight leg, diameter) in mm. Omit to preserve or send [] to remove. Set flat, runBasis (tangent or outside), stock dimensions, one-based runEdits or bendEdits, or punchEdits by ID. Use numbers or formulas. Omitted dimensions retain their bindings. Changing runBasis reinterprets the entered lengths and formulas. Set alongFrom (start, end, outsideStart, outsideEnd) and acrossFrom (near, far) to reinterpret the seed and ring center without changing grid and rotation signs. Set degrees, insideRadius and one of kFactor, allowance or deduction per bend. Setting one clears the other overrides. Set useDefaultRadius or useDefaultKFactor true to restore a sheet default. Choose slotAlong or slotAcross with centerDistance, window with overall windowLength, windowWidth and corner diameter (zero for square corners), or round for a hole. For keyhole use along and across at the head center, diameter for the head, neckWidth and centerDistance to the round end. Zero rotation points along the run. For hexagon, diameter is across flats. For notch set across to zero, windowLength along the edge, windowWidth for depth and diameter for corner arcs (zero for square, equal to length for a U-slot). For vNotch use the same length and depth with diameter and across both zero. Select acrossFrom near or far. Use ±180 degrees for an open hem with openHemGap twice the inside radius. Turn farther up to ±359 degrees for a curl. Keep the legs apart. Outside lengths for hems and curls reach the nose. Read curlOpeningDegrees for the remaining arc. For cornerClip use zero along, across and diameter, no pattern, and the first start or last end with near or far. windowLength sets the across setback and windowWidth the along setback. For endNotch or endVNotch set along to zero and alongFrom to start on the first run or end on the last. Place across the edge with across. Window length spans the mouth and width sets depth. Use one column with no row offset. Set rotationDegrees for hexagons, slots, keyholes or windows. Edit a pattern by seedID. Set skip to a list of positions from 2 onward or [] to restore all. Replacing a pattern clears skip unless included. Omit grid and ring to retain it. Supply a replacement grid or ring with optional signed sweepDegrees and rotateCopies. Set grid columns and rows to 1 to keep only the seed. Review the native plan before applying.",
                    ["featureID": string, "revision": integer, "flat": boolean, "width": modelDimension,
                     "thickness": modelDimension, "insideRadius": modelDimension, "kFactor": modelDimension,
                     "unfoldedBends": array(index, max: SheetMetalParameters.maxBends, unique: true),
                     "unfoldedEdges": array(choice(SheetMetalParameters.Edge.self), max: 4, unique: true),
                     "flanges": flangeArray, "flangeEdits": edges, "runBasis": choice(["tangent", "outside"]), "runEdits": runs,
                     "bendEdits": bends, "punchEdits": punches], requiring: ["featureID", "revision"])
    }

    static func sheetNestTool(export: Bool) -> Tool {
        var fields: Object = ["featureID": string, "revision": integer, "stockWidthMM": number, "stockHeightMM": number,
                              "gapMM": number, "marginMM": number, "allowRotation": boolean, "quantity": intRange(1...SheetNest.limit)]
        var required = ["featureID", "revision", "stockWidthMM", "stockHeightMM", "gapMM", "marginMM"]
        if export { fields["path"] = string; fields["overwrite"] = boolean; fields["includeBends"] = boolean; required.append("path") }
        let action = export ? "Export the nested CUT layer to an absolute .dxf path with optional bend layers."
                            : "Preview a sheet layout without editing the document."
        return tool(export ? "export_nested_dxf" : "nest_sheet",
                    action + " Repeat one developed feature before downstream cuts. Use rectangular spacing on one sheet. Omit quantity to fill up to 64. Rotation defaults off. Origins are lower-left envelope corners in mm. Rotate the blank first, then apply translationMM.",
                    fields, requiring: required, readOnly: !export)
    }

    func sheetNest(_ args: Arguments, in window: DocumentWindow, export: Bool) async throws -> Object {
        let part = window.sceneDocument.part, sheet = try savedSheet(args, in: part)
        let plan = try SheetNest(sheet: sheet, stock: Point2(args.required("stockWidthMM"), args.required("stockHeightMM")),
                                 margin: args.required("marginMM"), gap: args.required("gapMM"),
                                 allowRotation: args.optional("allowRotation") ?? false, quantity: args.optional("quantity"))
        let rows: [Object] = plan.placements.enumerated().map {
            ["number": $0 + 1, "originMM": [$1.origin.x, $1.origin.y], "sizeMM": [$1.size.x, $1.size.y],
             "rotationDegrees": $1.quarterTurn ? 90 : 0, "translationMM": [$1.offset.x, $1.offset.y]]
        }
        var result: Object = ["revision": part.package.manifest.revision, "featureID": try args.required("featureID") as String,
                              "stockWidthMM": plan.stock.x, "stockHeightMM": plan.stock.y, "gapMM": plan.gap,
                              "marginMM": plan.margin, "allowRotation": plan.allowRotation, "quantity": rows.count,
                              "blankAreaMM2": plan.blankArea, "utilizationPercent": 100 * plan.utilization,
                              "placements": rows, "limit": SheetNest.limit]
        if export {
            let url = try args.path(extensions: ["dxf"]), bends: Bool = try args.optional("includeBends") ?? false
            try await writeExport(to: url, overwrite: args.overwrite(), in: window) { try plan.dxf(includeBends: bends) }
            result["path"] = url.path; result["includeBends"] = bends
        }
        return result
    }

    func savedSheet(_ args: Arguments, in part: PartEvaluation) throws -> SheetMetalParameters {
        let id: CADID = try args.required("featureID")
        guard part.states[id] == .valid, let row = part.package.manifest.features.first(where: { $0.id == id }),
              case .sheetMetal(let sheet) = row.parameters else { throw MCPFailure("Choose a valid Sheet Metal feature.") }
        return sheet
    }

    func sheetDimensions(_ sheet: SheetMetalParameters) -> Object {
        var dimensions: Object = ["flatLength": sheet.flatLength, "width": sheet.width, "blankWidth": sheet.blankWidth,
                                  "bendCount": sheet.bendCount, "punchCount": sheet.punchCount,
                                  "bendCenters": sheet.bendCenters, "allowances": sheet.allowances]
        dimensions["unfoldedBends"] = sheet.unfoldedBends
        dimensions["unfoldedEdges"] = sheet.unfoldedEdges.map(\.rawValue)
        if let flanges = sheet.flanges {
            dimensions["flanges"] = flanges.map { f -> Object in
                var row: Object = ["edge": f.edge.rawValue, "height": f.height, "relief": f.relief, "degrees": f.degrees,
                                   "holes": (f.holes ?? []).map { ["along": $0.along, "rise": $0.rise, "diameter": $0.diameter] as Object }]
                if let windows = f.windows {
                    row["windows"] = windows.map { ["along": $0.along, "width": $0.width, "baseDepth": $0.baseDepth, "rise": $0.rise] }
                }
                if let value = f.endRelief { row["endRelief"] = value }
                if let value = f.insideRadius { row["insideRadius"] = value }
                if let value = f.kFactor { row["kFactor"] = value }
                return row
            }
            dimensions["flangeLayout"] = sheet.flangeLayout.map { item -> Object in
                let locations: [Object] = item.windows.map {
                    ["center": [$0.center.x, $0.center.y], "size": [$0.half.x * 2, $0.half.y * 2]]
                }
                return ["flatWindows": locations, "id": item.flange.edge.rawValue, "degrees": item.flange.degrees, "direction": item.flange.up ? "up" : "down",
                 "insideRadius": item.flange.insideRadius ?? sheet.insideRadius, "kFactor": item.flange.kFactor ?? sheet.kFactor,
                 "endRelief": item.flange.trailingRelief, "allowance": sheet.flangeAllowance(item.flange),
                 "start": [item.start.x, item.start.y], "end": [item.end.x, item.end.y], "flatCenters": item.holes.map { [$0.x, $0.y] }] as Object
            }
        }
        return dimensions
    }

    func sheetTable(_ sheet: SheetMetalParameters, revision: UInt64) -> Object {
        let rows: [Object] = sheet.bendStations.map { bend in
            let i = bend.number - 1
            var row: Object = ["number": bend.number, "direction": bend.direction, "degrees": bend.degrees,
             "insideRadius": bend.insideRadius, "usesDefaultRadius": sheet.bendRadii[i] == nil, "kFactor": bend.kFactor,
             "usesDefaultKFactor": sheet.bendKFactors[i] == nil && sheet.bendAllowances[i] == nil && sheet.bendDeductions[i] == nil,
             "usesDeduction": sheet.bendDeductions[i] != nil, "deduction": bend.deduction, "outsideSetback": bend.outsideSetback,
             "usesAllowance": sheet.bendAllowances[i] != nil, "start": bend.start, "center": bend.center, "end": bend.end, "allowance": bend.allowance]
            row["openHemGap"] = bend.openHemGap; row["curlOpeningDegrees"] = bend.curlOpeningDegrees
            return row
        }
        let seeds = Dictionary(sheet.punchSeeds.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var skipped: Set<Int> = [], seedID: CADID?, grid: SheetMetalParameters.Punch.Grid?, ring: SheetMetalParameters.Punch.Ring?, index = 0
        func advance(limit: Int) -> Bool { repeat { index += 1 } while skipped.contains(index + 1); return index == limit }
        let holes: [Object] = zip(sheet.cutouts, sheet.flatPunchCenters).map { punch, center in
            if punch.grid != nil || punch.ring != nil {
                seedID = punch.id; skipped = Set(punch.skippedPositions); grid = punch.grid; ring = punch.ring; index = 0
            }
            var row: Object = ["id": punch.id.description, "run": punch.run, "along": punch.along, "across": punch.across,
                               "diameter": punch.diameter, "kind": punch.kind.rawValue, "flatCenter": [center.x, center.y]]
            if let seed = seeds[punch.id], seed.alongReference != .start || seed.acrossReference != .near {
                var input: Object = ["alongFrom": seed.alongReference.rawValue, "acrossFrom": seed.acrossReference.rawValue,
                                     "along": seed.along, "across": seed.across]
                if let c = seed.ring { input["centerAlong"] = c.centerAlong; input["centerAcross"] = c.centerAcross }
                row["input"] = input
            }
            if punch.kind == .keyhole { row["neckWidth"] = punch.windowWidth }
            else if let l = punch.windowLength, let w = punch.windowWidth { row["windowLength"] = l; row["windowWidth"] = w }
            if !punch.skippedPositions.isEmpty { row["skip"] = punch.skippedPositions }
            if punch.degrees != 0 { row["rotationDegrees"] = punch.degrees }
            row["centerDistance"] = punch.centerDistance
            if let seedID, ring != nil || grid != nil {
                row["seedID"] = seedID.description
                if let p = ring {
                    row["instance"] = index + 1
                    if index == 0 {
                        var d: Object = ["count": p.count, "centerAlong": p.centerAlong, "centerAcross": p.centerAcross]
                        d["sweepDegrees"] = p.sweepDegrees; d["rotateCopies"] = p.rotateCopies; row["ring"] = d
                    }
                    if advance(limit: p.count) { ring = nil }
                } else if let p = grid {
                    row["column"] = index % p.columns + 1; row["row"] = index / p.columns + 1
                    if index == 0 {
                        var d: Object = ["columns": p.columns, "rows": p.rows]
                        d["alongPitch"] = p.alongPitch; d["acrossPitch"] = p.acrossPitch
                        d["angleDegrees"] = p.angleDegrees; d["rowOffset"] = p.rowOffset; row["grid"] = d
                    }
                    if advance(limit: p.columns * p.rows) { grid = nil }
                }
            }
            return row
        }
        return sheetDimensions(sheet).merging([
            "revision": revision, "width": sheet.width, "thickness": sheet.thickness, "insideRadius": sheet.insideRadius,
            "punches": holes, "kFactor": sheet.kFactor, "runs": sheet.runDimensions, "runBasis": sheet.runBasis.rawValue,
            "tangentRuns": sheet.runs, "outsideLengths": sheet.outsideLengths, "flat": sheet.flat, "flatLength": sheet.flatLength, "bends": rows
        ]) { $1 }
    }

    private func punchPattern(_ row: Arguments, id: CADID, dimension: (Any, ModelInputError.Field, ParameterKind) throws -> Double) throws
        -> (grid: SheetMetalParameters.Punch.Grid?, ring: SheetMetalParameters.Punch.Ring?) {
        guard !row.has("grid") || !row.has("ring") else { throw MCPFailure("Choose a grid or a ring.") }
        let grid = try row.values["grid"].flatMap { raw -> SheetMetalParameters.Punch.Grid? in
            guard let item = raw as? Object, Set(item.keys).isSubset(of: ["rows", "columns", "alongPitch", "acrossPitch", "rowOffset", "angleDegrees"]) else {
                throw MCPFailure("Supply grid counts and pitches for the repeated axes.")
            }
            let a = Arguments(values: item), cols: Int = try a.required("columns"), rows: Int = try a.required("rows")
            if cols == 1, rows == 1, item.count == 2 { return nil }
            return try .init(columns: cols, rows: rows,
                             alongPitch: item["alongPitch"].map { try dimension($0, .punchAlongPitch(id), .length) },
                             acrossPitch: item["acrossPitch"].map { try dimension($0, .punchAcrossPitch(id), .length) },
                             rowOffset: item["rowOffset"].map { try dimension($0, .punchRowOffset(id), .length) },
                             angleDegrees: item["angleDegrees"].map { try dimension($0, .punchGridAngle(id), .angle) } ?? 0)
        }
        let ring = try row.values["ring"].map { raw -> SheetMetalParameters.Punch.Ring in
            guard let item = raw as? Object, Set(item.keys).isSubset(of: ["centerAlong", "centerAcross", "count", "sweepDegrees", "rotateCopies"]),
                  let x = item["centerAlong"], let y = item["centerAcross"] else {
                throw MCPFailure("Supply count, centerAlong and centerAcross for a punch ring.")
            }
            let a = Arguments(values: item)
            return try .init(count: a.required("count"), centerAlong: dimension(x, .punchCenterAlong(id), .length),
                             centerAcross: dimension(y, .punchCenterAcross(id), .length),
                             sweepDegrees: item["sweepDegrees"].map { try dimension($0, .punchSweep(id), .angle) } ?? 360,
                             rotateCopies: a.optional("rotateCopies") ?? false)
        }
        return (grid, ring)
    }

    private static func punchPatternFields(_ id: CADID) -> Set<ModelInputError.Field> {
        [.punchAlongPitch(id), .punchAcrossPitch(id), .punchRowOffset(id), .punchGridAngle(id),
         .punchCenterAlong(id), .punchCenterAcross(id), .punchSweep(id)]
    }

    private func sheetFlanges(_ args: Arguments, saved: [SheetMetalParameters.Flange]? = nil,
                              dimension: (Any, ModelInputError.Field, ParameterKind) throws -> Double,
                              remove: (ModelInputError.Field) -> Void = { _ in }) throws -> [SheetMetalParameters.Flange]? {
        typealias Flange = SheetMetalParameters.Flange
        let edits = args.has("flangeEdits")
        guard !edits || !args.has("flanges") else { throw MCPFailure("Use either flanges or flangeEdits.") }
        guard edits || args.has("flanges") else { return saved }
        var sides = edits ? saved ?? [] : []
        var seen = Set<SheetMetalParameters.Edge>()
        for raw in try args.array(edits ? "flangeEdits" : "flanges") {
            guard let item = raw as? Object else { throw MCPFailure("Expected an edge flange.") }
            let row = Arguments(values: item)
            let edge: SheetMetalParameters.Edge = try row.required("edge")
            guard seen.insert(edge).inserted else { throw MCPFailure("Specify each flange only once.") }
            let index = sides.firstIndex { $0.edge == edge }
            if edits && index == nil { throw MCPFailure("There is no \(edge.rawValue) flange to edit.") }
            if !edits && (!row.has("height") || !row.has("relief")) {
                throw MCPFailure("Supply a height and start relief for each flange.")
            }
            var side = index.map { sides[$0] } ?? Flange(edge: edge, height: 0, relief: 0)
            if row.has("windows") {
                let windows: [Flange.Window] = try row.required("windows")
                side.windows = windows.isEmpty ? nil : windows
            }
            if row.has("holes") { side.holes = try row.required("holes") as [Flange.Hole] }
            for key in Flange.Dimension.allCases {
                let field = ModelInputError.Field.flange(edge, key)
                if let value = item[key.rawValue] { side.set(key, to: try dimension(value, field, key.kind)) }
            }
            for (name, key) in [("useStartRelief", Flange.Dimension.endRelief),
                                ("useDefaultRadius", .insideRadius), ("useDefaultKFactor", .kFactor)] {
                guard try row.optional(name) == true else { continue }
                guard !row.has(key.rawValue) else { throw MCPFailure("Choose either \(name) or \(key.rawValue).") }
                remove(.flange(edge, key))
                switch key {
                case .endRelief: side.endRelief = nil
                case .insideRadius: side.insideRadius = nil
                case .kFactor: side.kFactor = nil
                default: break
                }
            }
            if let index { sides[index] = side } else { sides.append(side) }
        }
        return sides
    }

    func sheetMetal(_ args: Arguments, in part: PartEvaluation) throws -> (feature: Feature, sheet: SheetMetalParameters) {
        let manifest = part.package.manifest, values = try manifest.parameterResolution().values, names = manifest.parameterNamesByID
        var expressions: [FeatureExpression] = []
        func dimension(_ raw: Any?, _ field: ModelInputError.Field, _ kind: ParameterKind = .length) throws -> Double {
            try modelDimensionValue(raw, field, kind, values: values, names: names, expressions: &expressions)
        }
        let runs = try args.array("runs"), angles = try args.array("bendDegrees")
        guard angles.count <= SheetMetalParameters.maxBends, runs.count == angles.count + 1 else {
            throw MCPFailure("Use one more straight run than bends, with up to 16 bends.")
        }
        func bendOverrides(_ key: String, _ valueKey: String, kind: ParameterKind = .length,
                           _ article: String, _ label: String, _ field: (Int) -> ModelInputError.Field) throws -> [Double?] {
            var list = [Double?](repeating: nil, count: angles.count)
            guard args.has(key) else { return list }
            for raw in try args.array(key) {
                guard let item = raw as? Object else { throw MCPFailure("Expected a bend \(label).") }
                let n: Int = try Arguments(values: item).required("bend")
                guard n > 0, n <= angles.count, list[n - 1] == nil else { throw MCPFailure("Set \(article) once per existing bend, numbered from 1.") }
                list[n - 1] = try dimension(item[valueKey], field(n - 1), kind)
            }
            return list
        }
        let radii = try bendOverrides("bendRadii", "insideRadius", "a radius", "radius", ModelInputError.Field.sheetBendRadius)
        let factors = try bendOverrides("bendKFactors", "kFactor", kind: .number, "a K-factor", "K-factor", ModelInputError.Field.sheetBendKFactor)
        let allowances = try bendOverrides("bendAllowances", "allowance", "an allowance", "allowance", ModelInputError.Field.sheetBendAllowance)
        let deductions = try bendOverrides("bendDeductions", "deduction", "a deduction", "deduction", ModelInputError.Field.sheetBendDeduction)
        let rawPunches = try args.has("punches") ? args.array("punches") : []
        guard rawPunches.count <= SheetMetalParameters.maxPunches else { throw MCPFailure("Use up to 64 punches.") }
        let punches = try rawPunches.map { raw -> SheetMetalParameters.Punch in
            guard let item = raw as? Object, Set(item.keys).subtracting(["kind", "centerDistance", "rotationDegrees", "neckWidth", "windowLength", "windowWidth", "grid", "ring", "skip", "alongFrom", "acrossFrom"]) == ["run", "along", "across", "diameter"] else {
                throw MCPFailure("Each punch needs run, along, across and diameter.")
            }
            let id = CADID(), row = Arguments(values: item)
            let (grid, ring) = try punchPattern(row, id: id) { try dimension($0, $1, $2) }
            let kind: SheetMetalParameters.Punch.Kind = try row.optional("kind") ?? .round
            guard !(kind == .round || kind.isNotch) || !row.has("rotationDegrees") else { throw MCPFailure("Round punches and edge notches have no rotation.") }
            return try .init(id: id, run: row.required("run"),
                             along: dimension(item["along"], .punchAlong(id)), across: dimension(item["across"], .punchAcross(id)),
                             diameter: dimension(item["diameter"], .punchDiameter(id)), kind: kind,
                             centerDistance: item["centerDistance"].map { try dimension($0, .punchSpan(id)) },
                             windowLength: item["windowLength"].map { try dimension($0, .punchLength(id)) },
                             windowWidth: punchWidthInput(item, kind: kind).map { try dimension($0, .punchWidth(id)) }, grid: grid, ring: ring,
                             rotationDegrees: item["rotationDegrees"].map { try dimension($0, .punchRotation(id), .angle) } ?? 0,
                             skippedPositions: row.optional("skip") ?? [], alongFrom: row.optional("alongFrom") ?? .start,
                             acrossFrom: row.optional("acrossFrom") ?? .near)
        }
        let sheet = try SheetMetalParameters(
            width: dimension(args.values["width"], .sheetWidth), thickness: dimension(args.values["thickness"], .amount),
            insideRadius: dimension(args.values["insideRadius"], .sheetRadius), kFactor: dimension(args.values["kFactor"], .sheetKFactor, .number),
            runs: runs.enumerated().map { try dimension($1, .sheetRun($0)) },
            bendDegrees: angles.enumerated().map { try dimension($1, .sheetBend($0), .angle) },
            flat: args.optional("flat") ?? false, punches: punches, bendRadii: radii, bendKFactors: factors,
            bendAllowances: allowances, bendDeductions: deductions, runBasis: args.optional("runBasis") ?? .tangent,
            flanges: sheetFlanges(args, dimension: { try dimension($0, $1, $2) }),
            unfoldedBends: args.optional("unfoldedBends") ?? [], unfoldedEdges: args.optional("unfoldedEdges") ?? [])
        return (try Feature(.sheetMetal(sheet), inputs: [], name: args.optional("name"), expressions: expressions), sheet)
    }

    // A keyhole and a window share the native width field but drive different dimensions.
    private func punchWidthInput(_ row: Object, kind: SheetMetalParameters.Punch.Kind) throws -> Any? {
        if kind == .keyhole {
            guard row["windowWidth"] == nil, row["windowLength"] == nil else { throw MCPFailure("Use neckWidth and centerDistance for a keyhole.") }
            return row["neckWidth"]
        }
        guard row["neckWidth"] == nil else { throw MCPFailure("Only keyholes take neckWidth.") }
        return row["windowWidth"]
    }

    func editSheetMetal(_ args: Arguments, package: inout PartPackage, in part: PartEvaluation) throws -> CADID {
        let id: CADID = try args.required("featureID"), original = try savedSheet(args, in: part)
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id }) else { throw MCPFailure("Unknown sheet feature.") }
        var feature = package.manifest.features[index], expressions = feature.expressions
        let values = try package.manifest.parameterResolution().values, names = package.manifest.parameterNamesByID
        func clear(_ fields: Set<ModelInputError.Field>) { expressions.removeAll { fields.contains($0.field) } }
        func dimension(_ raw: Any?, _ field: ModelInputError.Field, _ prior: Double?, _ kind: ParameterKind = .length) throws -> Double {
            if raw == nil, let prior { return prior }
            clear([field])
            return try modelDimensionValue(raw, field, kind, values: values, names: names, expressions: &expressions)
        }
        func changes(_ name: String) throws -> [Arguments] {
            guard args.has(name) else { return [] }
            let rows = try args.array(name)
            guard !rows.isEmpty else { throw MCPFailure("Supply at least one edit in \(name).") }
            return try rows.map { guard let row = $0 as? Object else { throw MCPFailure("Expected a sheet edit.") }; return Arguments(values: row) }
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
            let n: Int = try row.required("bend"), i = n - 1
            guard n > 0, n <= angles.count, seenBends.insert(n).inserted else {
                throw MCPFailure("Choose each existing bend at most once, numbered from 1.")
            }
            let reset: Bool = try row.optional("useDefaultRadius") ?? false, resetK: Bool = try row.optional("useDefaultKFactor") ?? false
            let overrides = [resetK, row.has("kFactor"), row.has("allowance"), row.has("deduction")].filter { $0 }
            guard row.hasAny(["degrees", "insideRadius"]) || reset || !overrides.isEmpty else {
                throw MCPFailure("Change the bend angle, radius, K-factor, allowance or deduction, or restore a sheet default.")
            }
            if !overrides.isEmpty {
                guard overrides.count == 1 else { throw MCPFailure("Choose a bend allowance, deduction, K-factor or the sheet default.") }
                clear([.sheetBendKFactor(i), .sheetBendAllowance(i), .sheetBendDeduction(i)])
                deductions[i] = try row.values["deduction"].map { try dimension($0, .sheetBendDeduction(i), nil) }
                factors[i] = try row.values["kFactor"].map { try dimension($0, .sheetBendKFactor(i), nil, .number) }
                allowances[i] = try row.values["allowance"].map { try dimension($0, .sheetBendAllowance(i), nil) }
            }
            if let degrees = row.values["degrees"] { angles[i] = try dimension(degrees, .sheetBend(i), nil, .angle) }
            if reset {
                guard !row.has("insideRadius") else { throw MCPFailure("Choose an override or the default radius.") }
                clear([.sheetBendRadius(i)]); radii[i] = nil
            } else if let radius = row.values["insideRadius"] { radii[i] = try dimension(radius, .sheetBendRadius(i), nil) }
        }
        for row in try changes("punchEdits") {
            let action: String = try row.required("action"), punchID: CADID, prior: SheetMetalParameters.Punch?
            if action == "add" {
                guard !row.has("id") else { throw MCPFailure("New punch IDs are assigned by MacCad.") }
                punchID = CADID(); prior = nil
            } else {
                punchID = try row.required("id")
                guard let i = punches.firstIndex(where: { $0.id == punchID }), seenPunches.insert(punchID).inserted else {
                    throw MCPFailure("Use a punch ID or pattern seedID once per sheet edit.")
                }
                if action == "remove" {
                    guard row.values.count == 2 else { throw MCPFailure("Remove a punch with just action and id.") }
                    punches.remove(at: i)
                    clear(Self.punchPatternFields(punchID).union([.punchAlong(punchID), .punchAcross(punchID), .punchDiameter(punchID),
                        .punchSpan(punchID), .punchLength(punchID), .punchWidth(punchID), .punchRotation(punchID)]))
                    continue
                }
                guard action == "update", row.values.count > 2 else { throw MCPFailure("Supply a punch dimension or run to update.") }
                prior = punches[i]
            }
            guard let run = try row.optional("run") ?? prior?.run else { throw MCPFailure("Choose a run for the new punch.") }
            let kind: SheetMetalParameters.Punch.Kind = try row.optional("kind") ?? prior?.kind ?? .round
            let widthInput = try punchWidthInput(row.values, kind: kind), length: Double?, width: Double?
            if kind == .keyhole {
                clear([.punchLength(punchID)]); length = nil
                width = try dimension(widthInput, .punchWidth(punchID), prior?.kind == .keyhole ? prior?.windowWidth : nil)
            } else if kind == .window || kind.isNotch {
                length = try dimension(row.values["windowLength"], .punchLength(punchID), prior?.windowLength)
                width = try dimension(widthInput, .punchWidth(punchID), prior?.kind == .keyhole ? nil : prior?.windowWidth)
            } else {
                guard !row.hasAny(["windowLength", "windowWidth"]) else { throw MCPFailure("Only windows and edge notches take windowLength and windowWidth.") }
                clear([.punchLength(punchID), .punchWidth(punchID)]); length = nil; width = nil
            }
            let span: Double?
            if kind != .slotAlong && kind != .slotAcross && kind != .keyhole {
                guard !row.has("centerDistance") else { throw MCPFailure("Only slots and keyholes take a centerDistance.") }
                clear([.punchSpan(punchID)]); span = nil
            } else { span = try dimension(row.values["centerDistance"], .punchSpan(punchID), prior?.centerDistance) }
            let rotation: Double
            if kind == .round || kind.isNotch {
                guard !row.has("rotationDegrees") else { throw MCPFailure("Round punches and edge notches have no rotation.") }
                clear([.punchRotation(punchID)]); rotation = 0
            } else { rotation = try dimension(row.values["rotationDegrees"], .punchRotation(punchID), prior?.degrees ?? 0, .angle) }
            var skipped = prior?.skippedPositions ?? [], grid = prior?.grid, ring = prior?.ring
            if row.hasAny(["grid", "ring"]) {
                skipped = []; clear(Self.punchPatternFields(punchID))
                (grid, ring) = try punchPattern(row, id: punchID) { try dimension($0, $1, nil, $2) }
            }
            let punch = try SheetMetalParameters.Punch(id: punchID, run: run,
                along: dimension(row.values["along"], .punchAlong(punchID), prior?.along),
                across: dimension(row.values["across"], .punchAcross(punchID), prior?.across),
                diameter: dimension(row.values["diameter"], .punchDiameter(punchID), prior?.diameter), kind: kind,
                centerDistance: span, windowLength: length, windowWidth: width, grid: grid, ring: ring, rotationDegrees: rotation,
                skippedPositions: row.optional("skip") ?? skipped,
                alongFrom: row.optional("alongFrom") ?? prior?.alongReference ?? .start,
                acrossFrom: row.optional("acrossFrom") ?? prior?.acrossReference ?? .near)
            if let i = punches.firstIndex(where: { $0.id == punchID }) { punches[i] = punch } else { punches.append(punch) }
        }
        if args.has("flanges") {
            expressions.removeAll { if case .flange = $0.field { return true }; return false }
        }
        let flanges = try sheetFlanges(args, saved: original.flanges, dimension: { try dimension($0, $1, nil, $2) },
                                       remove: { clear([$0]) })
        let edges = Set((flanges ?? []).map(\.edge))
        let edited = try SheetMetalParameters(
            width: dimension(args.values["width"], .sheetWidth, original.width),
            thickness: dimension(args.values["thickness"], .amount, original.thickness),
            insideRadius: dimension(args.values["insideRadius"], .sheetRadius, original.insideRadius),
            kFactor: dimension(args.values["kFactor"], .sheetKFactor, original.kFactor, .number),
            runs: runs, bendDegrees: angles, flat: args.optional("flat") ?? original.flat, punches: punches,
            bendRadii: radii, bendKFactors: factors, bendAllowances: allowances, bendDeductions: deductions,
            runBasis: args.optional("runBasis") ?? original.runBasis, flanges: flanges == [] ? nil : flanges,
            unfoldedBends: args.optional("unfoldedBends") ?? original.unfoldedBends,
            unfoldedEdges: args.optional("unfoldedEdges") ?? original.unfoldedEdges.filter(edges.contains))
        guard edited != original || expressions != feature.expressions else { throw MCPFailure("Choose a change to the sheet.") }
        feature.parameters = .sheetMetal(edited); feature.expressions = expressions
        package.manifest.features[index] = feature
        return id
    }
}
