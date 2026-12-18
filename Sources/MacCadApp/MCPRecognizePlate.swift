import Foundation
import MacCadCore
import MacCadSketch
import simd

func mcpRecipeStep(_ command: String, _ arguments: MacCadMCP.Object, as alias: String? = nil) -> MacCadMCP.Object {
    var step: MacCadMCP.Object = ["command": "maccad_" + command, "arguments": arguments]; step["as"] = alias; return step
}

func mcpRecipeParam(_ name: String, _ value: Double, angle: Bool = false, formula: String? = nil) -> MacCadMCP.Object {
    ["name": name, "kind": angle ? "angle" : "length",
     "formula": ["text": formula ?? "\(value) \(angle ? "deg" : "mm")", "lengthUnit": "mm"]]
}

func mcpClosedLoopSketch(edgePrefix: String, vertices: [([Double], String?, String?)]) -> (entities: [MacCadMCP.Object], constraints: [MacCadMCP.Object]) {
    var entities: [MacCadMCP.Object] = [], constraints: [MacCadMCP.Object] = []
    let n = vertices.count
    for (i, (p, xf, yf)) in vertices.enumerated() {
        let cur = "\(edgePrefix)\(i)", prev = "\(edgePrefix)\((i + n - 1) % n)", v = ["entity": cur, "role": "start"]
        entities.append(["id": cur, "type": "line", "start": p, "end": vertices[(i + 1) % n].0])
        var fix: MacCadMCP.Object = ["id": "anchor\(i)", "type": "fixPoint", "references": [v]]
        fix["xFormula"] = xf; fix["yFormula"] = yf
        constraints += [fix, ["id": "join\(i)", "type": "coincident", "references": [["entity": prev, "role": "end"], v]]]
    }
    return (entities, constraints)
}

func mcpPointLayoutSketch(name: String, alias: String, offset: (Double, String)?, fixPrefix: String,
                          items: [(SIMD2<Double>, String, String)]) -> (step: MacCadMCP.Object, refs: [String]) {
    var points: [MacCadMCP.Object] = [], fixes: [MacCadMCP.Object] = [], refs: [String] = []
    for (i, (p, xf, yf)) in items.enumerated() {
        let id = "p\(i)"
        points.append(["id": id, "type": "point", "position": [p.x, p.y]])
        fixes.append(["id": "\(fixPrefix)\(i)", "type": "fixPoint",
                      "references": [["entity": id, "role": "point"]], "xFormula": xf, "yFormula": yf])
        refs.append("$\(alias).entityIDs.\(id)")
    }
    var layout: MacCadMCP.Object = ["plane": "XY", "name": name, "entities": points, "constraints": fixes]
    if let (z, formula) = offset { layout["offset"] = z; layout["offsetFormula"] = formula }
    return (mcpRecipeStep("create_sketch_geometry", layout, as: alias), refs)
}

extension MacCadMCP {
    func solidDifferencePair(_ candidate: EvaluatedBody, against reference: EvaluatedBody,
                             geometry: GeometryService) async throws -> (added: MaterialDifference, missing: MaterialDifference, matched: Bool) {
        let added = try await geometry.materialDifference(candidate.scene.solid, minus: reference.scene.solid, includeMesh: false)
        let missing = try await geometry.materialDifference(reference.scene.solid, minus: candidate.scene.solid, includeMesh: false)
        let vol = reference.scene.properties.volume
        return (added, missing, added.properties == nil && missing.properties == nil && abs(vol - candidate.scene.properties.volume) <= max(1e-6, vol * 1e-8))
    }

    static var recognizePlateTool: Tool {
        tool("recognize_plate", "Identify rectangular stock, grouped normal holes, counterbores and countersinks on either face of a solid, including STEP. Reports normalized XY coordinates, source frame, driver formulas and optionally preview_plan steps for an empty document. Rebuilds and checks both solid differences before returning. linkMargins (default true) ties mirrored stations to the opposite edge and centers middle rows. inferCircles (default true) fits centered bolt circles of 5 or more evenly spaced holes per drill group. Pass readings:[] for a sample mill setup with a tooling and batch estimate. Supply costing to override all illustrative rates in a single currency. Pass machine and readings to check XY and Z travel, tool access and inspection against signed offsets in mm. Read only.",
             ["revision": integer, "body": string, "costing": costingInput, "machine": millMachine, "readings": readingInput,
              "includeSteps": boolean, "linkMargins": boolean, "inferCircles": boolean],
             requiring: ["revision", "body"], readOnly: true)
    }

    static var recoverPlateTool: Tool {
        tool("recover_plate", "Verify and preview an editable copy of one rectangular drilled plate in a NEW unsaved document. Layouts on XY, stock extruded along +Z. Same options as recognize_plate for mirrored margins and bolt circles. Use returned id as document for plan_status, apply_plan or cancel_plan. Never edits the source.",
             ["revision": integer, "body": string, "linkMargins": boolean, "inferCircles": boolean], requiring: ["revision", "body"])
    }

    struct VerifiedPlate { let source: InspectionSource, id: CADID, plate: PlateRecipe, plan: MacCadModelingPlan, volume: Double }

    func verifiedPlate(_ args: Arguments, in doc: SceneDocument) async throws -> VerifiedPlate {
        let source = try await inspectionSource(args, in: doc), id: CADID = try args.required("body")
        guard let body = source.part.assembledBodies.first(where: { $0.id == id }) else {
            throw MCPFailure("Choose one current solid from design_brief.")
        }
        let plate = try PlateRecipe(body.scene.mesh, linkMargins: args.optional("linkMargins") ?? true,
                                    inferCircles: args.optional("inferCircles") ?? true)
        let plan = try MacCadModelingPlan(label: "Recover Plate", objects: plate.steps)
        let rebuilt = try await evaluateRecipe(plan, geometry: doc.geometry)
        guard rebuilt.assembledBodies.count == 1, let blank = rebuilt.assembledBodies.first else {
            throw MCPFailure("The recovered plate must yield a single solid.")
        }
        let placed = try await plate.pose.placed(blank, using: doc.geometry)
        guard try await solidDifferencePair(placed, against: body, geometry: doc.geometry).matched else {
            throw MCPFailure("The rebuilt plate differs from the source. Check for pockets, slots, edge treatments or other unsupported cuts.")
        }
        try source.validate()
        return VerifiedPlate(source: source, id: id, plate: plate, plan: plan, volume: body.scene.properties.volume)
    }

    func inspectPlate(_ args: Arguments, in doc: SceneDocument, recover: Bool) async throws -> Object {
        let verified = try await verifiedPlate(args, in: doc), plate = verified.plate, id = verified.id
        var result: Object
        if recover {
            result = try openRecipePreview(verified.plan, from: doc).merging([
                "sourceBody": id.description, "sourceRevision": verified.source.part.package.manifest.revision,
                "parameters": plate.parameters.count]) { _, v in v }
        } else {
            result = verified.source.details.merging([
                "body": id.description, "originMM": vector(plate.pose.translation), "xAxis": vector(plate.x),
                "yAxis": vector(plate.y), "normal": vector(plate.z), "dimensionsMM": vector(plate.size),
                "groups": plate.groups, "parameters": plate.parameters]) { _, v in v }
            if try args.optional("includeSteps") == true { result["destination"] = "newEmptyDocument"; result["steps"] = plate.steps }
            if args.hasAny(["costing", "machine", "readings"]) { result["shop"] = try json(millReport(args, verified)) }
        }
        let link: Bool = try args.optional("linkMargins") ?? true
        return result.merging(["verified": true, "volumeMM3": verified.volume, "linkMargins": link,
                               "boltCircles": plate.circles, "holes": plate.holeCount, "holeGroups": plate.groups.count]) { _, v in v }
    }
}

/// The analytic rims and B-rep vertices suggest a recipe. They cannot establish
/// that the part is a plate. The caller must compare the rebuilt solid both ways.
struct PlateRecipe {
    typealias Object = MacCadMCP.Object; typealias V = SIMD3<Double>; typealias Center = SIMD2<Double>
    let pose: AssemblyRigidPose; let size, x, y, z: V; let holeCount: Int
    struct Ring {
        let count: Int, diameter: Double, phase: Double, cutRadius: Double
        let pitchName: String, phaseName: String, holeDiameter: Double
    }
    struct Cut { let center: Center, radius: Double, ring: Int? }
    struct HoleGroup { let drill: Drill, cuts: [Cut] }
    struct Drill: Hashable { let top: Bool; let diameter: Double; let blind, recess, depth, angle: Double? }
    private struct Rim: Hashable { var height, diameter: Double }

    private(set) var rings: [Ring] = [], holeGroups: [HoleGroup] = []
    var cuts: [Cut] { holeGroups.flatMap(\.cuts) }
    private(set) var circles: [Object] = [], groups: [Object] = [], parameters: [Object] = [], steps: [Object] = []
    private(set) var driverValues: [String: (value: Double, kind: ParameterKind)] = [:]

    private static func clean(_ v: Double) -> Double { (v * 1e8).rounded() / 1e8 }

    /// Keep the strongest world component positive even if STEP reverses the edges.
    private static func positive(_ v: V) -> V {
        let a = simd_abs(v), i = a.x >= a.max() - 1e-9 ? 0 : a.y >= a.max() - 1e-9 ? 1 : 2
        return v[i] < 0 ? -v : v
    }

    init(_ mesh: DisplayMesh, linkMargins: Bool, inferCircles: Bool) throws {
        guard mesh.corners.count >= 8, mesh.circularEdges.count <= 1024, mesh.edges.count <= 4096 else {
            throw MCPFailure("Choose a rectangular plate with up to 64 drilled holes.")
        }
        let lines = mesh.edges.compactMap { e -> V? in
            guard e.isStraight, e.role != .seam, let a = mesh.edgePoints[e.points].first,
                  let b = mesh.edgePoints[e.points].last, simd_length(b - a) > 1e-7 else { return nil }
            return b - a
        }.sorted { Self.clean(simd_length($0)) > Self.clean(simd_length($1)) }
        guard let longest = lines.first else { throw MCPFailure("The stock needs straight sides.") }
        let axis: V
        if let rim = mesh.circularEdges.first { axis = Self.positive(simd_normalize(rim.normal)) }
        else {
            let u = simd_normalize(longest)
            guard let side = lines.first(where: { abs(simd_dot(u, simd_normalize($0))) < 1e-8 }) else {
                throw MCPFailure("The stock needs perpendicular sides.")
            }
            axis = Self.positive(simd_normalize(simd_cross(u, side)))
        }
        guard let side = lines.first(where: { abs(simd_dot(axis, simd_normalize($0))) < 1e-8 }) else {
            throw MCPFailure("Choose a plate with holes perpendicular to the stock.")
        }
        let across = Self.positive(simd_normalize(simd_cross(simd_cross(axis, side), axis))), up = simd_cross(axis, across)
        x = across; y = up; z = axis
        let basis = simd_double3x3(columns: (across, up, axis)), local = basis.transpose
        var low = V(repeating: .infinity), high = -low
        for vertex in mesh.corners { let p = local * vertex; low = simd_min(low, p); high = simd_max(high, p) }
        pose = AssemblyRigidPose(rotation: simd_quatd(basis), translation: mesh.worldPoint(basis * low))
        let b = high - low; size = V(Self.clean(b.x), Self.clean(b.y), Self.clean(b.z))
        guard size.min() > 0, size.max().isFinite else { throw MCPFailure("The plate needs finite stock dimensions.") }
        var rims: [Center: Set<Rim>] = [:]
        for edge in mesh.circularEdges {
            guard abs(simd_dot(axis, edge.normal)) > 1 - 1e-9 else {
                throw MCPFailure("All holes must be parallel and normal to the same pair of faces.")
            }
            let p = local * edge.center - low
            rims[Center(Self.clean(p.x), Self.clean(p.y)), default: []]
                .insert(Rim(height: Self.clean(p.z), diameter: Self.clean(2 * edge.radius)))
        }
        guard rims.count <= 64 else { throw MCPFailure("Recover up to 64 holes at a time.") }
        holeCount = rims.count
        let centers = rims.keys.sorted { $0.y == $1.y ? $0.x < $1.x : $0.y < $1.y }
        var drills: [Drill] = [], jobs: [Drill: [Center]] = [:]
        for center in centers {
            let drill = try Self.identify(rims[center] ?? [], thickness: size.z)
            if jobs[drill] == nil { drills.append(drill) }
            jobs[drill, default: []].append(center)
        }
        guard 3 + Set(drills.map(\.top)).count + drills.count <= MacCadModelingPlan.maximumModeledEdits else {
            throw MCPFailure("Too many distinct hole groups for a single modeling plan.")
        }
        try build(centers: centers, drills: drills, jobs: jobs, link: linkMargins, infer: inferCircles)
        guard parameters.count <= 128 else { throw MCPFailure("The recovered layout needs more than 128 parameters. Try linking margins and bolt circles.") }
    }

    private static func identify(_ rims: Set<Rim>, thickness: Double) throws -> Drill {
        let unsupported = MCPFailure("Each position needs a straight through or flat-bottom blind hole with at most one counterbore or countersink.")
        let sizes = Set(rims.map(\.diameter)).sorted()
        guard let small = sizes.first, sizes.count <= 2 else { throw unsupported }
        let bore = rims.filter { $0.diameter == small }.map(\.height).sorted()
        guard bore.count == 2 else { throw unsupported }
        let larger = rims.filter { $0.diameter > small }.map(\.height).sorted(), entry = larger.isEmpty ? bore : larger
        let top = entry.last == thickness
        guard top || entry.first == 0 else { throw unsupported }
        let floor = top ? bore[0] : bore[1], shoulder = top ? bore[1] : bore[0]
        let depth = clean(top ? thickness - floor : floor), recess = clean(top ? thickness - shoulder : shoulder)
        guard depth > recess, depth <= thickness, recess >= 0 else { throw unsupported }
        var angle: Double?, counterbore: Double?
        switch larger.count {
        case 0: break
        case 1: guard recess > 0 else { throw unsupported }; angle = clean(atan((sizes[1] - small) / (2 * recess)) * 360 / .pi)
        case 2: guard recess > 0, larger.contains(shoulder) else { throw unsupported }; counterbore = recess
        default: throw unsupported
        }
        return Drill(top: top, diameter: small, blind: depth == thickness ? nil : depth,
                     recess: larger.isEmpty ? nil : sizes.last, depth: counterbore, angle: angle)
    }

    private mutating func driver(_ name: String, _ value: Double, angle: Bool = false) -> String {
        driverValues[name] = (value, angle ? .angle : .length)
        parameters.append(mcpRecipeParam(name, value, angle: angle)); return name
    }

    private mutating func stations(_ values: Set<Double>, span: Double, dimension: String, prefix: String, link: Bool) -> [Double: String] {
        var result: [Double: String] = [:], count = 0
        for v in values.sorted() {
            let other = Self.clean(span - v)
            if link, v == other { result[v] = "\(dimension) / 2" }
            else if link, let near = result[other] { result[v] = "\(dimension) - \(near)" }
            else { count += 1; result[v] = driver("\(prefix)_\(count)", v) }
        }
        return result
    }

    // Require the entire group to match one regular polygon. In particular, a
    // square corner pattern should keep edge margins when the blank stretches.
    static func boltCircle(_ points: [Center], about center: Center) -> (diameter: Double, phase: Double, ordered: [Center])? {
        guard points.count >= 5 else { return nil }
        let n = Double(points.count), pitch = 2 * Double.pi / n
        let measured = 2 * points.reduce(0.0) { $0 + simd_length($1 - center) } / n, nominal = (measured * 1e6).rounded() / 1e6
        let diameter = abs(nominal - measured) <= 2e-8 ? nominal : clean(measured)
        guard diameter > 0 else { return nil }
        let angles = points.map { atan2($0.y - center.y, $0.x - center.x) }, first = angles[0]
        let mean = angles.reduce(0.0) { $0 + $1 - (($1 - first) / pitch).rounded() * pitch } / n
        let offset = mean - floor(mean / pitch) * pitch
        let degrees = clean(min(offset, pitch - offset) < 1e-10 ? 0 : offset * 180 / .pi)
        var ordered: [Center] = []
        for i in points.indices {
            let a = degrees * .pi / 180 + Double(i) * pitch, target = center + Center(cos(a), sin(a)) * (diameter / 2)
            guard let point = points.first(where: { simd_distance($0, target) < 4e-8 }) else { return nil }
            ordered.append(point)
        }
        return Set(ordered).count == points.count ? (diameter, degrees, ordered) : nil
    }

    private mutating func build(centers: [Center], drills: [Drill], jobs: [Drill: [Center]], link: Bool, infer: Bool) throws {
        let width = driver("blank_width", size.x), height = driver("blank_height", size.y), thickness = driver("blank_thickness", size.z)
        let loop = mcpClosedLoopSketch(edgePrefix: "e", vertices: [
            ([0, 0], nil, nil), ([size.x, 0], width, nil), ([size.x, size.y], width, height), ([0, size.y], nil, height)
        ])
        steps += [mcpRecipeStep("create_sketch_geometry", ["plane": "XY", "name": "Blank", "entities": loop.entities, "constraints": loop.constraints], as: "base"),
                  mcpRecipeStep("extrude", ["sketch": "$base", "distance": size.z, "distanceFormula": thickness], as: "plate")]
        var ringIDs: [Center: Int] = [:], polar: [Center: (String, String)] = [:]
        if infer {
            for drill in drills {
                guard let ring = Self.boltCircle(jobs[drill] ?? [], about: Center(size.x, size.y) / 2) else { continue }
                let i = circles.count + 1, n = ring.ordered.count
                let diameter = driver("pitch_diameter_\(i)", ring.diameter), clock = driver("phase_\(i)", ring.phase, angle: true)
                rings.append(Ring(count: n, diameter: ring.diameter, phase: ring.phase, cutRadius: (drill.recess ?? drill.diameter) / 2,
                                  pitchName: diameter, phaseName: clock, holeDiameter: drill.diameter))
                circles.append(["circle": i, "count": n, "diameterMM": ring.diameter, "phaseDegrees": ring.phase,
                                "diameterParameter": diameter, "phaseParameter": clock, "holeDiameterMM": drill.diameter])
                for (j, p) in ring.ordered.enumerated() {
                    ringIDs[p] = i
                    let angle = j == 0 ? clock : "\(clock) + 360 deg * \(j) / \(n)"
                    polar[p] = ("\(width) / 2 + \(diameter) / 2 * cos(\(angle))", "\(height) / 2 + \(diameter) / 2 * sin(\(angle))")
                }
            }
        }
        let linear = centers.filter { polar[$0] == nil }
        let xs = stations(Set(linear.map(\.x)), span: size.x, dimension: width, prefix: "column", link: link)
        let ys = stations(Set(linear.map(\.y)), span: size.y, dimension: height, prefix: "row", link: link)
        for top in [true, false] {
            let tools = drills.filter { $0.top == top }
            guard !tools.isEmpty else { continue }
            let side = top ? "top" : "bottom", alias = side + "Layout"
            var items: [(Center, String, String)] = [], locs: [Center: Object] = [:]
            for drill in tools {
                let cuts = (jobs[drill] ?? []).map { Cut(center: $0, radius: (drill.recess ?? drill.diameter) / 2, ring: ringIDs[$0]) }
                holeGroups.append(HoleGroup(drill: drill, cuts: cuts))
                for p in cuts.map(\.center) {
                    guard let x = polar[p]?.0 ?? xs[p.x], let y = polar[p]?.1 ?? ys[p.y] else { throw MCPFailure("A hole has no layout dimension.") }
                    items.append((p, x, y)); locs[p] = ["xFormula": x, "yFormula": y, "centerMM": [p.x, p.y]]
                }
            }
            let layout = mcpPointLayoutSketch(name: top ? "Top layout" : "Bottom layout", alias: alias,
                                              offset: top ? (size.z, thickness) : nil, fixPrefix: "locp", items: items)
            let refs = Dictionary(uniqueKeysWithValues: zip(items.map(\.0), layout.refs))
            steps.append(layout.step)
            for drill in tools {
                let prefix = "hole_\(groups.count + 1)_"
                var formulas = ["diameter": driver(prefix + "diameter", drill.diameter)]
                var depth: Object = ["type": "throughAll"], entrance: Object = ["type": "standard"]
                if let blind = drill.blind { depth = ["type": "blind", "distance": blind]; formulas["blindDepth"] = driver(prefix + "depth", blind) }
                if let recess = drill.recess {
                    formulas["entranceDiameter"] = driver(prefix + "recess", recess)
                    if let d = drill.depth { entrance = ["type": "counterbore", "diameter": recess, "depth": d]; formulas["entranceDepth"] = driver(prefix + "recess_depth", d) }
                    else if let angle = drill.angle { entrance = ["type": "countersink", "diameter": recess, "angleDegrees": angle]; formulas["entranceAngle"] = driver(prefix + "angle", angle, angle: true) }
                }
                let positions = jobs[drill] ?? []
                var args: Object = ["diameter": drill.diameter, "depth": depth, "entrance": entrance, "formulas": formulas]
                groups.append(args.merging(["group": groups.count + 1, "side": side, "positions": positions.compactMap { locs[$0] }]) { _, v in v })
                args["targets"] = ["$plate.bodyID"]
                args["placement"] = ["type": "sketchPlane", "sketch": "$\(alias)", "direction": top ? "reverse" : "normal", "centers": positions.compactMap { refs[$0] }]
                steps.append(mcpRecipeStep("hole", args))
            }
        }
        steps.insert(mcpRecipeStep("set_parameters", ["parameters": parameters]), at: 0)
    }
}
