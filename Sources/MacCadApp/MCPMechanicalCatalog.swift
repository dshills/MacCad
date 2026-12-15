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
        CatalogBearing("6200", 10, 30, 9, 5600, 2390, 14, 26, 0.6),
        CatalogBearing("6202", 15, 35, 11, 8400, 3750, 19, 31, 0.6),
        CatalogBearing("6203", 17, 40, 12, 10500, 4800, 21, 36, 0.6),
        CatalogBearing("6204", 20, 47, 14, 14100, 6600, 25, 42, 1),
        CatalogBearing("6205", 25, 52, 15, 15400, 7850, 30, 47, 1),
        CatalogBearing("6207", 35, 72, 17, 28200, 15300, 41.5, 65.5, 1),
        CatalogBearing("6208", 40, 80, 18, 32000, 17900, 46.5, 73.5, 1),
        CatalogBearing("7208BW", 40, 80, 18, 35500, 23000, 47, 73, 1)
    ]

    init(_ code: String, _ bore: Double, _ od: Double, _ width: Double, _ dynamic: Double, _ rating: Double,
         _ shaft: Double, _ housing: Double, _ fillet: Double) {
        self.code = code; self.bore = bore; self.od = od; self.width = width
        dynamicN = dynamic; staticN = rating; shaftMin = shaft; housingMax = housing; filletMax = fillet
    }

    var description: String { angular ? "Angular contact ball bearing 40°" : "Deep groove ball bearing" }

    var info: MCPServer.Object {
        ["code": code, "family": "bearing", "name": description, "boreMM": bore, "outsideMM": od, "widthMM": width,
         "dynamicN": dynamicN, "staticN": staticN, "minShaftAbutmentMM": shaftMin,
         "maxHousingAbutmentMM": housingMax, "maxFilletMM": filletMax,
         "source": "https://www.nsk.com/engineering/\(code.lowercased())-apn.html"]
    }
}

struct PartFrame {
    typealias V = SIMD3<Double>
    let center: V
    let axis: V

    init(_ args: MacCadMCP.Arguments) throws {
        let xyz: [Double] = try args.optional("centerMM") ?? [0,0,0]
        let orientation: String = try args.optional("axis") ?? "z"
        guard xyz.count == 3, xyz.allSatisfy({ abs($0) <= 100_000 }) else {
            throw MCPFailure("Use three center coordinates within ±100000 mm.")
        }
        center = V(xyz)
        switch orientation {
        case "x": axis = V(1,0,0)
        case "y": axis = V(0,1,0)
        case "z": axis = V(0,0,1)
        default: throw MCPFailure("Choose axis x, y or z.")
        }
    }

    init(center: V, axis: V) {
        self.center = center
        self.axis = axis
    }

    var plane: String { axis.x == 1 ? "YZ" : axis.y == 1 ? "XZ" : "XY" }
    func project(_ p: V) -> [Double] { axis.x == 1 ? [p.y,p.z] : axis.y == 1 ? [p.x,p.z] : [p.x,p.y] }
}

extension MechanicalRecipe {
    mutating func bearing(_ b: CatalogBearing, at frame: PartFrame, detailed: Bool, reverse: Bool) {
        let half = b.width / 2, r = b.bore / 2, outer = b.od / 2
        let mid = (outer + r) / 2, bevel = b.filletMax * 0.8
        let ball = (outer - r) * 0.235
        let shoulder = b.angular ? ball * (reverse ? -0.32 : 0.32) : 0
        let title = "\(prefix) · \(b.code)"
        func ring(_ a: Double, _ z: Double, _ left: Double, _ right: Double) -> [Vertex] {
            [Vertex(-half, a+bevel), Vertex(-half+bevel,a), Vertex(half-bevel,a), Vertex(half,a+bevel),
             Vertex(half,z+right-bevel), Vertex(half-bevel,z+right), Vertex(-half+bevel,z+left), Vertex(-half,z+left-bevel)]
        }
        if !detailed {
            turn(title, ring(r, outer, 0, 0), origin: frame.center, axis: frame.axis, finish: "turnedSteel", density: 7850)
            return
        }
        // Schematic interiors keep a positive space around each rolling element.
        let gap = ball * 1.10
        turn(title+" · inner", ring(r,mid-gap,shoulder,-shoulder), origin: frame.center, axis: frame.axis, finish: "turnedSteel", density: 7850)
        let outside = ring(-outer,-mid-gap,shoulder,-shoulder).map { Vertex($0.x, -$0.r) }
        turn(title+" · outer", outside, origin: frame.center, axis: frame.axis, finish: "brushedTitanium", density: 7850)
        let offset = frame.axis.x == 1 ? V(0,mid,0) : V(mid,0,0)
        let position = frame.center + offset
        let count = Int((Double.pi * mid / (ball * 1.18)).rounded(.down))
        let arc: Object = ["id": "arc", "type": "arc", "center": [0,0], "radius": ball,
                           "startAngleDegrees": 0, "sweepDegrees": 180]
        let line: Object = ["id": "axis", "type": "line", "start": [-ball,0], "end": [ball,0]]
        add("create_sketch_geometry", ["name": title+" · ball", "plane": "XZ", "entities": [arc,line]], as: "ball")
        add("revolve", ["sketch": "$ball", "axis": ["type": "sketchX"], "angleDegrees": 360], as: "rolling")
        let body = "$rolling.bodyID"
        add("move_body", ["body": body, "translationMM": [position.x,position.y,position.z]])
        add("set_body", ["body": body, "name": title+" · ball", "appearance": "polishedSteel", "densityKgM3": 7850])
        let pattern: Object = ["type": "circular", "count": count, "center": frame.project(frame.center), "sweepDegrees": 360]
        add("body_pattern", ["target": body, "plane": frame.plane, "pattern": pattern])
    }

    mutating func housing(_ b: CatalogBearing, at frame: PartFrame, wall: Double, clearance: Double, reverse: Bool) throws {
        let skin = try length("wall", wall), gap = try length("radial_gap", clearance)
        let bearing = try length("bearing_od", b.od), depth = try length("depth", b.width)
        let seat = "\(bearing) / 2 + \(gap)", outside = seat + " + " + skin
        let front = "\(depth) / 2", back = "0 mm - " + front
        let end = back + " - " + skin + " / 2"
        let r = b.od / 2 + clearance, d = b.width / 2, lip = b.housingMax / 2, t = -d-wall/2
        turn("\(prefix) · \(b.code) carrier", [
            Vertex(t,lip,end), Vertex(-d,lip,back), Vertex(-d,r,back,seat), Vertex(d,r,front,seat),
            Vertex(d,r+wall*0.8,front,outside+" - "+skin+" / 5"),
            Vertex(d-wall/5,r+wall,front+" - "+skin+" / 5",outside), Vertex(t,r+wall,end,outside)
        ], origin: frame.center, axis: reverse ? -frame.axis : frame.axis, finish: "cobaltMetallic", density: 2700)
    }
}

extension MacCadMCP {
    static var mechanicalCatalogTool: Tool {
        Tool("maccad_mechanical_catalog", "Find mechanical components by name, code or nominal bore in mm. No document required. Bearing ratings are for one bearing.",
             ["query": string, "boreMM": number], readOnly: true)
    }

    func mechanicalCatalog(_ args: Arguments) throws -> Object {
        let query: String = try args.optional("query") ?? ""
        let size: Double? = try args.optional("boreMM")
        let rows = CatalogBearing.all.filter {
            (size == nil || $0.bore == size) && (query.isEmpty || "\($0.code) \($0.description)".localizedCaseInsensitiveContains(query))
        }.map(\.info) + DriveStock.allCases.filter {
            (size == nil || $0.entry.bore == size) && (query.isEmpty || "\($0.rawValue) \($0.entry.name)".localizedCaseInsensitiveContains(query))
        }.map(\.info)
        let mechanisms = MechanismPart.allCases.filter {
            (size == nil || $0.defaults["boreMM"] == size)
                && (query.isEmpty || "\($0.rawValue) \($0.name)".localizedCaseInsensitiveContains(query))
        }.map(\.info)
        return ["items": rows + mechanisms, "total": rows.count + mechanisms.count]
    }

    static var mechanicalPartTool: Tool {
        let xyz: Object = ["type":"array", "items":number, "minItems":3, "maxItems":3]
        let end = modelingObject(["body":string, "featureID":string, "reference":string], requiring:["body","reference"])
        return tool("insert_mechanical_part", "Size an editable part from mechanical_catalog. Choose XYZ centerMM and axis (default Z at origin), or shaftEnd from get_topology with optional insetMM measured from end to near face on a matching journal. For bearings, part is envelope (default), detailed (illustrative internals only, cardinal axes), or housing (separate shouldered carrier, wallMM and radialClearanceMM). reverse swaps axial orientation. House stock supports envelope and detailed, optional lengthMM if listed. Rail runs along local Y. For mechanism codes use axis and centerMM with optional dimensions (numeric overrides from catalog fields) and a unique parameter prefix. Read metrics, trace and live parameters. Report only unless preview is true. Wait for a checked plan, then apply_plan.",
                    ["revision": integer, "code": string, "part": choice(["envelope","detailed","housing"]),
                     "axis": choice(["x","y","z"]), "centerMM":xyz, "shaftEnd":end, "insetMM":number, "reverse":boolean,
                     "dimensions":["type":"object","additionalProperties":number] as Object,
                     "lengthMM":number, "wallMM":number, "radialClearanceMM":number, "prefix":string, "preview":boolean],
                    requiring:["revision","code"])
    }

    func insertMechanicalPart(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let code: String = try args.required("code")
        if let item = MechanismPart(rawValue: code.uppercased()) {
            let mode: String = try args.optional("part") ?? "detailed"
            guard mode == "detailed",
                  ["shaftEnd","insetMM","reverse","radialClearanceMM","wallMM","lengthMM"].allSatisfy({ args.values[$0] == nil }) else {
                throw MCPFailure("For mechanisms use detailed, axis, centerMM and dimensions from mechanical_catalog.")
            }
            let frame = try PartFrame(args)
            let prefix: String = try args.optional("prefix") ?? "m\(doc.part.package.manifest.revision)"
            let design = try item.design(frame:frame, prefix:prefix, inputs:args.optional("dimensions") ?? [:])
            var report = item.info
            report["dimensions"] = design.dimensions
            report["boreMM"] = design.dimensions["boreMM"]
            report["bodyCount"] = item.bodyCount(design.dimensions)
            report["metrics"] = design.metrics
            report["trace"] = design.trace
            report["summary"] = design.summary
            report["part"] = mode
            report["axis"] = vector(frame.axis)
            report["centerMM"] = vector(frame.center)
            report["parameters"] = design.recipe.definitions.map(\.name)
            report["limitations"] = item.detail + " Concept geometry. Confirm actual component interfaces and ratings separately."
            return try checkedInsertion(args, in:doc, recipe:design.recipe, label:"Insert \(item.name)", report:report)
        }
        guard args.values["dimensions"] == nil else { throw MCPFailure("Use dimensions only with mechanism codes.") }
        if let stock = DriveStock(rawValue:code.uppercased()) {
            let mode: String = try args.optional("part") ?? "envelope"
            guard ["detailed","envelope"].contains(mode),
                  ["shaftEnd","insetMM","reverse","radialClearanceMM","wallMM","prefix"].allSatisfy({ args.values[$0] == nil }) else {
                throw MCPFailure("For stock components, use centerMM and axis with envelope or detailed.")
            }
            let frame = try PartFrame(args)
            let length: Double? = try args.optional("lengthMM")
            let recipe = try stock.recipe(frame:frame, detailed:mode == "detailed", length:length, prefix:stock.rawValue)
            var report = stock.info
            report["lengthMM"] = length ?? stock.entry.length
            report["part"] = mode
            report["axis"] = vector(frame.axis)
            report["centerMM"] = vector(frame.center)
            report["limitations"] = "Layout geometry only. Check actual vendor dimensions before fabrication. Teeth, loops and travel envelopes do not model contact."
            return try checkedInsertion(args, in:doc, recipe:recipe, label:"Insert \(stock.entry.name)", report:report)
        }
        guard args.values["lengthMM"] == nil else { throw MCPFailure("Bearing widths are fixed.") }
        guard let b = CatalogBearing.all.first(where: { $0.code == code.uppercased() }) else {
            throw MCPFailure("Choose a bearing code from mechanical_catalog.")
        }
        let mode: String = try args.optional("part") ?? "envelope"
        let reverse: Bool = try args.optional("reverse") ?? false
        var frame = try PartFrame(args)
        let prefix = try args.optional("prefix") ?? "bearing_\(b.code)"
        var recipe = MechanicalRecipe(prefix: prefix)
        if args.values["shaftEnd"] != nil {
            let end = try ShaftEnd(Arguments(values: args.object("shaftEnd")), in: doc.part, client: self)
            let inset: Double = try args.optional("insetMM") ?? 0
            guard args.values["axis"] == nil, args.values["centerMM"] == nil,
                  abs(end.radius*2 - b.bore) < 1e-5, (0...100_000).contains(inset) else {
                throw MCPFailure("Use a matching \(b.bore) mm shaft and nonnegative inset without centerMM or axis.")
            }
            let direction = end.mesh.vertices.contains { simd_dot(end.mesh.worldPoint($0.position) - end.center, end.normal) > 1e-4 } ? end.normal : -end.normal
            try end.checkEngagement(along: direction, length: inset + b.width)
            let cardinal = [SIMD3<Double>(1,0,0), .init(0,1,0), .init(0,0,1)].first { abs(simd_dot(direction, $0)) > 1-1e-14 }
            guard cardinal != nil || mode != "detailed" else {
                throw MCPFailure("Use envelope or housing on a tilted journal.")
            }
            frame = PartFrame(center: end.center + direction * (inset + b.width/2), axis: cardinal ?? direction)
        } else if args.values["insetMM"] != nil {
            throw MCPFailure("An inset needs a shaft end.")
        }
        var report = b.info
        if mode == "housing" {
            let wall: Double = try args.optional("wallMM") ?? 5
            let clearance: Double = try args.optional("radialClearanceMM") ?? 0.02
            guard (1...b.width).contains(wall), (0...2).contains(clearance) else {
                throw MCPFailure("Choose a wall of 1–\(b.width) mm and radial clearance of 0–2 mm.")
            }
            try recipe.housing(b, at: frame, wall: wall, clearance: clearance, reverse: reverse)
            report["seatDiameterMM"] = b.od + 2 * clearance
            report["carrierOutsideMM"] = b.od + 2 * (clearance + wall)
        } else {
            guard args.values["wallMM"] == nil, args.values["radialClearanceMM"] == nil else {
                throw MCPFailure("Carrier dimensions only apply to a housing.")
            }
            recipe.bearing(b, at: frame, detailed: mode == "detailed", reverse: reverse)
        }
        report["part"] = mode
        report["centerMM"] = vector(frame.center)
        report["axis"] = vector(frame.axis)
        report["parameters"] = recipe.definitions.map(\.name)
        report["limitations"] = "Nominal interfaces only. Internal geometry, mass and contact are illustrative. Verify fits, preload and lubrication independently."
        return try checkedInsertion(args, in: doc, recipe: recipe, label: "Insert \(b.code) \(mode)", report: report)
    }

    func checkedInsertion(_ args: Arguments, in doc: SceneDocument, recipe: MechanicalRecipe, label: String, report: Object) throws -> Object {
        let manifest = doc.part.package.manifest
        let plan = try recipe.plan(in: manifest, label: label)
        guard try args.optional("preview") ?? false else { return report }
        try beginInsertion(plan, in: doc)
        return report.merging(planStatus(in: doc, compact: true)) { _, new in new }
    }

    func beginInsertion(_ plan: MacCadModelingPlan, in doc: SceneDocument,
                        validate: (@MainActor (PartHistory, GeometryService, [EvaluatedBody]) async throws -> Void)? = nil) throws {
        let old = Set(doc.part.active.keys)
        try beginPlan(plan, in: doc, revision: doc.part.package.manifest.revision) { history, geometry in
            let all = history.current.assembledBodies
            let created = all.filter { !old.contains($0.id) }
            guard !created.isEmpty, created.allSatisfy({ $0.scene.properties.solidCount == 1 }) else {
                throw MCPFailure("Every generated part must be a single solid.")
            }
            let check = try await AssemblyInterference.check(bodies: all, moving: Set(created.map(\.id)), using: geometry)
            guard check.isComplete, !check.hasViolation else {
                throw MCPFailure("The inserted part overlaps a body or could not be checked. Check placement and hidden parts.")
            }
            try await validate?(history, geometry, created)
        }
    }
}
