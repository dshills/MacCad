import Foundation
import MacCadCore
import MacCadSketch
import simd

/// NSK open ball bearings. Dimensions in mm, single-bearing ratings in N.
/// Source and abutment conventions in docs/mechanical-design.md.
struct CatalogBearing {
    let code: String
    let bore, od, width, dynamicN, staticN, shaftMin, housingMax, filletMax: Double
    var angular: Bool { code == "7208BW" }
    static let all = [
        CatalogBearing("6200", 10, 30, 9, 5600, 2390, 14, 26, 0.6), CatalogBearing("6202", 15, 35, 11, 8400, 3750, 19, 31, 0.6),
        CatalogBearing("6203", 17, 40, 12, 10500, 4800, 21, 36, 0.6), CatalogBearing("6204", 20, 47, 14, 14100, 6600, 25, 42, 1),
        CatalogBearing("6205", 25, 52, 15, 15400, 7850, 30, 47, 1), CatalogBearing("6207", 35, 72, 17, 28200, 15300, 41.5, 65.5, 1),
        CatalogBearing("6208", 40, 80, 18, 32000, 17900, 46.5, 73.5, 1), CatalogBearing("7208BW", 40, 80, 18, 35500, 23000, 47, 73, 1)
    ]

    init(_ code: String, _ bore: Double, _ od: Double, _ width: Double, _ dynamic: Double, _ rating: Double,
         _ shaft: Double, _ housing: Double, _ fillet: Double) {
        self.code = code; self.bore = bore; self.od = od; self.width = width
        dynamicN = dynamic; staticN = rating; shaftMin = shaft; housingMax = housing; filletMax = fillet
    }

    var description: String { angular ? "Angular contact ball bearing 40°" : "Deep groove ball bearing" }
    var info: MCPServer.Object {
        ["code": code, "family": "bearing", "name": description, "boreMM": bore, "outsideMM": od, "widthMM": width,
         "dynamicN": dynamicN, "staticN": staticN, "minShaftAbutmentMM": shaftMin, "maxHousingAbutmentMM": housingMax,
         "maxFilletMM": filletMax, "source": "https://www.nsk.com/engineering/\(code.lowercased())-apn.html"]
    }
}

struct PartFrame {
    typealias V = SIMD3<Double>
    let center, axis: V

    init(_ args: MacCadMCP.Arguments) throws {
        let xyz: [Double] = try args.optional("centerMM") ?? [0, 0, 0], orientation: String = try args.optional("axis") ?? "z"
        guard xyz.count == 3, xyz.allSatisfy({ abs($0) <= 100_000 }) else { throw MCPFailure("Use three center coordinates within ±100000 mm.") }
        guard let dir: V = ["x": V(1, 0, 0), "y": V(0, 1, 0), "z": V(0, 0, 1)][orientation] else { throw MCPFailure("Choose axis x, y or z.") }
        center = V(xyz); axis = dir
    }

    init(center: V, axis: V) { self.center = center; self.axis = axis }
    var plane: String { axis.x == 1 ? "YZ" : axis.y == 1 ? "XZ" : "XY" }
    func project(_ p: V) -> [Double] { axis.x == 1 ? [p.y, p.z] : axis.y == 1 ? [p.x, p.z] : [p.x, p.y] }
}

extension MechanicalRecipe {
    mutating func bearing(_ b: CatalogBearing, at frame: PartFrame, detailed: Bool, reverse: Bool) {
        let half = b.width / 2, r = b.bore / 2, outer = b.od / 2, mid = (outer + r) / 2, bevel = b.filletMax * 0.8
        let ball = (outer - r) * 0.235, shoulder = b.angular ? ball * (reverse ? -0.32 : 0.32) : 0, title = "\(prefix) · \(b.code)"
        func ring(_ a: Double, _ z: Double, _ left: Double, _ right: Double) -> [Vertex] {
            [Vertex(-half, a + bevel), Vertex(-half + bevel, a), Vertex(half - bevel, a), Vertex(half, a + bevel),
             Vertex(half, z + right - bevel), Vertex(half - bevel, z + right), Vertex(-half + bevel, z + left), Vertex(-half, z + left - bevel)]
        }
        guard detailed else { turn(title, ring(r, outer, 0, 0), origin: frame.center, axis: frame.axis, finish: "turnedSteel", density: 7850); return }
        // Schematic interiors keep a positive space around each rolling element.
        let gap = ball * 1.10, position = frame.center + (frame.axis.x == 1 ? V(0, mid, 0) : V(mid, 0, 0))
        turn(title + " · inner", ring(r, mid - gap, shoulder, -shoulder), origin: frame.center, axis: frame.axis, finish: "turnedSteel", density: 7850)
        turn(title + " · outer", ring(-outer, -mid - gap, shoulder, -shoulder).map { Vertex($0.x, -$0.r) }, origin: frame.center, axis: frame.axis, finish: "brushedTitanium", density: 7850)
        let entities: [Object] = [["id": "arc", "type": "arc", "center": [0, 0], "radius": ball, "startAngleDegrees": 0, "sweepDegrees": 180],
                                  ["id": "axis", "type": "line", "start": [-ball, 0], "end": [ball, 0]]]
        add("create_sketch_geometry", ["name": title + " · ball", "plane": "XZ", "entities": entities], as: "ball")
        add("revolve", ["sketch": "$ball", "axis": ["type": "sketchX"], "angleDegrees": 360], as: "rolling")
        let body = "$rolling.bodyID", count = Int((Double.pi * mid / (ball * 1.18)).rounded(.down))
        add("move_body", ["body": body, "translationMM": [position.x, position.y, position.z]])
        add("set_body", ["body": body, "name": title + " · ball", "appearance": "polishedSteel", "densityKgM3": 7850])
        add("body_pattern", ["target": body, "plane": frame.plane,
                             "pattern": ["type": "circular", "count": count, "center": frame.project(frame.center), "sweepDegrees": 360] as Object])
    }

    mutating func housing(_ b: CatalogBearing, at frame: PartFrame, wall: Double, clearance: Double, reverse: Bool) throws {
        let skin = try length("wall", wall), gap = try length("radial_gap", clearance)
        let bearing = try length("bearing_od", b.od), depth = try length("depth", b.width)
        let seat = "\(bearing) / 2 + \(gap)", outside = "\(seat) + \(skin)", front = "\(depth) / 2", back = "0 mm - \(front)", end = "\(back) - \(skin) / 2"
        let r = b.od / 2 + clearance, d = b.width / 2, lip = b.housingMax / 2, t = -d - wall / 2
        turn("\(prefix) · \(b.code) carrier", [
            Vertex(t, lip, end), Vertex(-d, lip, back), Vertex(-d, r, back, seat), Vertex(d, r, front, seat),
            Vertex(d, r + wall * 0.8, front, "\(outside) - \(skin) / 5"),
            Vertex(d - wall / 5, r + wall, "\(front) - \(skin) / 5", outside), Vertex(t, r + wall, end, outside)
        ], origin: frame.center, axis: reverse ? -frame.axis : frame.axis, finish: "cobaltMetallic", density: 2700)
    }
}

extension MacCadMCP {
    static var mechanicalCatalogTool: Tool {
        Tool("maccad_mechanical_catalog", "Find mechanical components by name, code or nominal bore in mm. No document required. Bearing ratings are for one bearing.",
             ["query": string, "boreMM": number], readOnly: true)
    }

    func mechanicalCatalog(_ args: Arguments) throws -> Object {
        let query: String = try args.optional("query") ?? "", size: Double? = try args.optional("boreMM")
        func match(_ bore: Double?, _ text: String) -> Bool { (size == nil || bore == size) && (query.isEmpty || text.localizedCaseInsensitiveContains(query)) }
        let items = CatalogBearing.all.filter { match($0.bore, "\($0.code) \($0.description)") }.map(\.info)
            + DriveStock.allCases.filter { match($0.entry.bore, "\($0.rawValue) \($0.entry.name)") }.map(\.info)
            + MechanismPart.allCases.filter { match($0.defaults["boreMM"], "\($0.rawValue) \($0.name)") }.map(\.info)
        return ["items": items, "total": items.count]
    }

    static var mechanicalPartTool: Tool {
        let end = modelingObject(["body": string, "featureID": string, "reference": string], requiring: ["body", "reference"])
        return tool("insert_mechanical_part", "Size an editable part from mechanical_catalog. Choose XYZ centerMM and axis (default Z at origin), or shaftEnd from get_topology with optional insetMM measured from end to near face on a matching journal. For bearings, part is envelope (default), detailed (illustrative internals only, cardinal axes), or housing (separate shouldered carrier, wallMM and radialClearanceMM). reverse swaps axial orientation. House stock supports envelope and detailed, optional lengthMM if listed. Rail runs along local Y. For mechanism codes use axis and centerMM with optional dimensions (numeric overrides from catalog fields) and a unique parameter prefix. Read metrics, trace and live parameters. Report only unless preview is true. Wait for a checked plan, then apply_plan.",
                    ["revision": integer, "code": string, "part": choice(["envelope", "detailed", "housing"]),
                     "axis": choice(["x", "y", "z"]), "centerMM": xyz, "shaftEnd": end, "insetMM": number, "reverse": boolean,
                     "dimensions": ["type": "object", "additionalProperties": number] as Object,
                     "lengthMM": number, "wallMM": number, "radialClearanceMM": number, "prefix": string, "preview": boolean],
                    requiring: ["revision", "code"])
    }

    func insertMechanicalPart(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let code = (try args.required("code") as String).uppercased()
        func finish(_ base: Object, mode: String, frame: PartFrame, limitations: String, recipe: MechanicalRecipe, label: String) throws -> Object {
            let report = base.merging(["part": mode, "axis": vector(frame.axis), "centerMM": vector(frame.center), "limitations": limitations]) { _, v in v }
            return try checkedInsertion(args, in: doc, recipe: recipe, label: label, report: report)
        }
        if let item = MechanismPart(rawValue: code) {
            let mode: String = try args.optional("part") ?? "detailed"
            guard mode == "detailed", !args.hasAny(["shaftEnd", "insetMM", "reverse", "radialClearanceMM", "wallMM", "lengthMM"]) else {
                throw MCPFailure("For mechanisms use detailed, axis, centerMM and dimensions from mechanical_catalog.")
            }
            let frame = try PartFrame(args), design = try item.design(frame: frame, prefix: args.optional("prefix") ?? "m\(doc.part.package.manifest.revision)", inputs: args.optional("dimensions") ?? [:])
            var report = item.info.merging(["dimensions": design.dimensions, "bodyCount": item.bodyCount(design.dimensions), "metrics": design.metrics,
                                            "trace": design.trace, "summary": design.summary, "parameters": design.recipe.definitions.map(\.name)]) { _, v in v }
            report["boreMM"] = design.dimensions["boreMM"]
            return try finish(report, mode: mode, frame: frame, limitations: item.detail + " Concept geometry. Confirm actual component interfaces and ratings separately.",
                              recipe: design.recipe, label: "Insert \(item.name)")
        }
        guard !args.has("dimensions") else { throw MCPFailure("Use dimensions only with mechanism codes.") }
        if let stock = DriveStock(rawValue: code) {
            let mode: String = try args.optional("part") ?? "envelope"
            guard ["detailed", "envelope"].contains(mode), !args.hasAny(["shaftEnd", "insetMM", "reverse", "radialClearanceMM", "wallMM", "prefix"]) else {
                throw MCPFailure("For stock components, use centerMM and axis with envelope or detailed.")
            }
            let frame = try PartFrame(args), length: Double? = try args.optional("lengthMM")
            var report = stock.info; report["lengthMM"] = length ?? stock.entry.length
            return try finish(report, mode: mode, frame: frame,
                              limitations: "Layout geometry only. Check actual vendor dimensions before fabrication. Teeth, loops and travel envelopes do not model contact.",
                              recipe: try stock.recipe(frame: frame, detailed: mode == "detailed", length: length, prefix: stock.rawValue), label: "Insert \(stock.entry.name)")
        }
        guard !args.has("lengthMM") else { throw MCPFailure("Bearing widths are fixed.") }
        guard let b = CatalogBearing.all.first(where: { $0.code == code }) else { throw MCPFailure("Choose a bearing code from mechanical_catalog.") }
        let mode: String = try args.optional("part") ?? "envelope", reverse: Bool = try args.optional("reverse") ?? false
        var frame = try PartFrame(args), recipe = MechanicalRecipe(prefix: try args.optional("prefix") ?? "bearing_\(b.code)")
        if args.has("shaftEnd") {
            let end = try ShaftEnd(args.sub("shaftEnd"), in: doc.part, client: self), inset: Double = try args.optional("insetMM") ?? 0
            guard !args.hasAny(["axis", "centerMM"]), abs(end.radius * 2 - b.bore) < 1e-5, (0...100_000).contains(inset) else {
                throw MCPFailure("Use a matching \(b.bore) mm shaft and nonnegative inset without centerMM or axis.")
            }
            let direction = end.mesh.vertices.contains { simd_dot(end.mesh.worldPoint($0.position) - end.center, end.normal) > 1e-4 } ? end.normal : -end.normal
            try end.checkEngagement(along: direction, length: inset + b.width)
            let cardinal = [SIMD3<Double>(1, 0, 0), .init(0, 1, 0), .init(0, 0, 1)].first { abs(simd_dot(direction, $0)) > 1 - 1e-14 }
            guard cardinal != nil || mode != "detailed" else { throw MCPFailure("Use envelope or housing on a tilted journal.") }
            frame = PartFrame(center: end.center + direction * (inset + b.width / 2), axis: cardinal ?? direction)
        } else if args.has("insetMM") { throw MCPFailure("An inset needs a shaft end.") }
        var report = b.info
        if mode == "housing" {
            let wall: Double = try args.optional("wallMM") ?? 5, clearance: Double = try args.optional("radialClearanceMM") ?? 0.02
            guard (1...b.width).contains(wall), (0...2).contains(clearance) else { throw MCPFailure("Choose a wall of 1–\(b.width) mm and radial clearance of 0–2 mm.") }
            try recipe.housing(b, at: frame, wall: wall, clearance: clearance, reverse: reverse)
            report["seatDiameterMM"] = b.od + 2 * clearance; report["carrierOutsideMM"] = b.od + 2 * (clearance + wall)
        } else {
            guard !args.hasAny(["wallMM", "radialClearanceMM"]) else { throw MCPFailure("Carrier dimensions only apply to a housing.") }
            recipe.bearing(b, at: frame, detailed: mode == "detailed", reverse: reverse)
        }
        report["parameters"] = recipe.definitions.map(\.name)
        return try finish(report, mode: mode, frame: frame,
                          limitations: "Nominal interfaces only. Internal geometry, mass and contact are illustrative. Verify fits, preload and lubrication independently.",
                          recipe: recipe, label: "Insert \(b.code) \(mode)")
    }

    func checkedInsertion(_ args: Arguments, in doc: SceneDocument, recipe: MechanicalRecipe, label: String, report: Object) throws -> Object {
        let plan = try recipe.plan(in: doc.part.package.manifest, label: label)
        guard try args.optional("preview") ?? false else { return report }
        try beginInsertion(plan, in: doc)
        return report.merging(planStatus(in: doc, compact: true)) { _, v in v }
    }

    func beginInsertion(_ plan: MacCadModelingPlan, in doc: SceneDocument,
                        validate: (@MainActor (PartHistory, GeometryService, [EvaluatedBody]) async throws -> Void)? = nil) throws {
        let old = Set(doc.part.active.keys)
        try beginPlan(plan, in: doc, revision: doc.part.package.manifest.revision) { history, geometry in
            let all = history.current.assembledBodies, created = all.filter { !old.contains($0.id) }
            guard !created.isEmpty, created.allSatisfy({ $0.scene.properties.solidCount == 1 }) else { throw MCPFailure("Every generated part must be a single solid.") }
            let check = try await AssemblyInterference.check(bodies: all, moving: Set(created.map(\.id)), using: geometry)
            guard check.isComplete, !check.hasViolation else {
                throw MCPFailure("The inserted part overlaps a body or could not be checked. Check placement and hidden parts.")
            }
            try await validate?(history, geometry, created)
        }
    }
}
