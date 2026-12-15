import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Axial sections become editable sketches with literal stations or named
/// dimensional formulas. Local X points along the requested world axis.
struct MechanicalRecipe {
    typealias Object = MCPServer.Object
    typealias V = SIMD3<Double>
    let prefix: String
    var steps = [Object]()
    var definitions = [DocumentParameter]()

    struct Vertex {
        var x, r: Double
        var axial, radial: String?
        init(_ x: Double, _ r: Double, _ axial: String? = nil, _ radial: String? = nil) {
            self.x = x; self.r = r; self.axial = axial; self.radial = radial
        }
    }

    mutating func length(_ suffix: String, _ value: Double, formula: String? = nil) throws -> String {
        let key = "\(prefix)_\(suffix)"
        let expression = try ParameterFormula(formula ?? "\(value) mm", unit: .mm, locale: Locale(identifier: "en_US_POSIX"))
        definitions.append(DocumentParameter(name: key, kind: .length, formula: expression))
        return key
    }

    mutating func add(_ tool: String, _ args: Object, as key: String? = nil) {
        var step: Object = ["command": "maccad_" + tool, "arguments": args]
        step["as"] = key
        steps.append(step)
    }

    @discardableResult
    mutating func turn(_ name: String, _ profile: [Vertex], origin: V, axis: V, finish: String, density: Double) -> String {
        let key = "part\(steps.count)"
        var entities = [Object](), constraints = [Object]()
        for i in profile.indices {
            let a = profile[i], b = profile[(i + 1) % profile.count]
            let vertex = ["entity": "e\(i)", "role": "start"]
            entities.append(["id": "e\(i)", "type": "line", "start": [a.x, a.r], "end": [b.x, b.r]])
            var lock: Object = ["id": "fix\(i)", "type": "fixPoint", "references": [vertex]]
            lock["xFormula"] = a.axial
            lock["yFormula"] = a.radial
            constraints.append(lock)
            constraints.append(["id": "join\(i)", "type": "coincident",
                                "references": [["entity": "e\((i + profile.count - 1) % profile.count)", "role": "end"], vertex]])
        }
        add("create_sketch_geometry", ["plane": "XZ", "name": name + " section", "entities": entities, "constraints": constraints], as: key)
        add("revolve", ["sketch": "$\(key)", "axis": ["type": "sketchX"], "angleDegrees": 360], as: key + "solid")
        let body = "$\(key)solid.bodyID"
        let tilt = -atan2(axis.z, hypot(axis.x, axis.y)) * 180 / Double.pi
        let heading = atan2(axis.y, axis.x) * 180 / Double.pi
        if simd_length(origin) > 1e-10 || abs(tilt) + abs(heading) > 1e-10 {
            add("move_body", ["body": body, "rotationDegrees": [0, tilt, heading], "pivot": "origin",
                              "translationMM": [origin.x, origin.y, origin.z]])
        }
        add("set_body", ["body": body, "name": name, "appearance": finish, "densityKgM3": density])
        return body
    }

    func plan(in manifest: PartManifest, label: String) throws -> MacCadModelingPlan {
        var operations = steps
        if !definitions.isEmpty {
            let existing = manifest.parameters ?? []
            guard Set(definitions.map(\.name)).isDisjoint(with: existing.map(\.name)) else {
                throw MCPFailure("A dimension with this prefix already exists. Choose another prefix.")
            }
            let all = existing + definitions
            _ = try DocumentParameter.values(of: all)
            let values = try JSONSerialization.jsonObject(with: JSONEncoder().encode(all))
            operations.insert(["command": "maccad_set_parameters", "arguments": ["parameters": values]], at: 0)
        }
        return try MacCadModelingPlan(label: label, objects: operations)
    }
}

struct ShaftEnd {
    typealias V = SIMD3<Double>
    let id: CADID
    let center, normal: V
    let radius: Double
    let mesh: DisplayMesh

    @MainActor init(_ selection: MacCadMCP.Arguments, in part: PartEvaluation, client: MacCadMCP) throws {
        let body = try client.activeBody(selection.required("body"), in: part, authored: false)
        let mesh = body.scene.mesh
        let reference = try mesh.preferredEdgeReference(selection.required("reference"))
        let expected: CADID? = try selection.optional("featureID")
        guard expected == nil || expected == body.version.featureId,
              let edge = mesh.circularEdges.first(where: { mesh.edgeReferences[$0.key] == reference }),
              let path = mesh.edges.first(where: { $0.key == edge.key }),
              let start = mesh.edgePoints[path.points].first, let end = mesh.edgePoints[path.points].last,
              simd_distance(start, end) < 1e-5 else {
            throw MCPFailure("Choose a full circular edge on a current shaft end.")
        }
        self.mesh = mesh
        id = body.id
        radius = edge.radius
        center = mesh.worldPoint(edge.center)
        normal = simd_normalize(edge.normal)
    }

    func checkEngagement(along direction: V, length: Double) throws {
        guard abs(simd_dot(normal, direction)) > 1 - 1e-10,
              mesh.vertices.allSatisfy({ simd_dot(mesh.worldPoint($0.position) - center, direction) > -1e-4 }) else {
            throw MCPFailure("Choose opposing end rims on coaxial shafts, not an internal shoulder.")
        }
        let run = mesh.circularEdges.compactMap { rim -> Double? in
            let p = mesh.worldPoint(rim.center) - center
            let d = simd_dot(p, direction)
            guard d > 1e-6, simd_length(p - d * direction) < 1e-5, abs(rim.radius - radius) < 1e-6,
                  abs(simd_dot(rim.normal, direction)) > 1 - 1e-10 else { return nil }
            return d
        }.min()
        guard let run, length <= run + 1e-6 else {
            throw MCPFailure("The shaft needs a matching circular rim at least \(length) mm behind the end.")
        }
    }
}

extension MacCadMCP {
    static var couplingTool: Tool {
        let end = modelingObject(["body": string, "featureID": string, "reference": string, "diameterParameter": string],
                                 requiring: ["body", "reference"])
        return tool("design_coupling", "Design an editable stepped coupling blank between two coaxial shaft ends. Select complete outside end circles from get_topology in assembled space. Optional diameterParameter on each end keeps the bore driven by its shaft dimension. length of engagement on each shaft and positive radial clearance are in mm. Report only by default. Preview validates clearance to each shaft and checks interference including hidden parts. Use apply_plan when ready. Blank only, with no torque or retention rating.",
                    ["revision": integer, "first": end, "second": end, "engagementMM": number, "radialClearanceMM": number,
                     "wallMM": number, "prefix": string, "preview": boolean],
                    requiring: ["revision", "first", "second", "engagementMM", "radialClearanceMM", "wallMM"])
    }

    func designCoupling(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let part = doc.part, manifest = part.package.manifest
        let first = try Arguments(values: args.object("first")), second = try Arguments(values: args.object("second"))
        let a = try ShaftEnd(first, in: part, client: self), b = try ShaftEnd(second, in: part, client: self)
        let distance = simd_distance(a.center, b.center)
        let length: Double = try args.required("engagementMM"), wall: Double = try args.required("wallMM")
        let clearance: Double = try args.required("radialClearanceMM")
        guard a.id != b.id, (0.1...1000).contains(distance), (1...1000).contains(length), (0.5...500).contains(wall),
              (0.001...10).contains(clearance), a.radius > 0.1, b.radius > 0.1 else {
            throw MCPFailure("Use distinct shafts separated by 0.1–1000 mm, engagement 1–1000 mm, wall 0.5–500 mm and clearance 0.001–10 mm.")
        }
        let axis = (b.center - a.center) / distance
        try a.checkEngagement(along: -axis, length: length)
        try b.checkEngagement(along: axis, length: length)
        let prefix = try args.optional("prefix") ?? "coupling"
        var recipe = MechanicalRecipe(prefix: prefix)
        let values = try manifest.parameterValues()
        func diameter(_ args: Arguments, _ suffix: String, _ radius: Double) throws -> String {
            if let key: String = try args.optional("diameterParameter") {
                guard let input = values[key], input.kind == .length, abs(input.value - 2 * radius) < 1e-6 else {
                    throw MCPFailure("The named shaft dimension must match the selected diameter.")
                }
                return key
            }
            return try recipe.length(suffix, 2 * radius)
        }
        let shaftA = try diameter(first, "shaft_a", a.radius)
        let shaftB = try diameter(second, "shaft_b", b.radius)
        let gap = try recipe.length("clearance", clearance)
        let skin = try recipe.length("wall", wall)
        let reach = try recipe.length("engagement", length)
        let throat = try recipe.length("span", distance)
        let boreA = "\(shaftA) / 2 + \(gap)", boreB = "\(shaftB) / 2 + \(gap)"
        let large = "(\(shaftA) + \(shaftB) + abs(\(shaftA) - \(shaftB))) / 4 + \(gap)"
        let outside = "\(large) + \(skin)"
        let r = a.radius + clearance, s = b.radius + clearance, outer = max(r,s) + wall
        let relief = min(0.6, wall / 4, length / 4)
        let chamfer = try recipe.length("chamfer", relief)
        let end = distance + length, total = "\(throat) + \(reach)"
        // A center recess keeps even equal-size shafts independent when one changes.
        let pocket = large + " + " + skin + " / 4"
        let mid = max(r, s) + wall / 4
        let section: [MechanicalRecipe.Vertex] = [
            .init(-length,r,"0 mm - " + reach,boreA), .init(distance/4,r,throat+" / 4",boreA),
            .init(distance/4,mid,throat+" / 4",pocket), .init(3*distance/4,mid,throat+" * 3 / 4",pocket),
            .init(3*distance/4,s,throat+" * 3 / 4",boreB), .init(end,s,total,boreB),
            .init(end,outer-relief,total,outside+" - "+chamfer), .init(end-relief,outer,total+" - "+chamfer,outside),
            .init(-length+relief,outer,chamfer+" - "+reach,outside), .init(-length,outer-relief,"0 mm - "+reach,outside+" - "+chamfer)]
        recipe.turn("Stepped coupling", section, origin: a.center, axis: axis, finish: "turnedSteel", density: 7850)
        let plan = try recipe.plan(in: manifest, label: "Design Shaft Coupling")
        var report: Object = ["shaftGapMM": distance, "boreDiametersMM": [2*r, 2*s], "outsideDiameterMM": 2*outer,
                              "lengthMM": 2*length + distance, "axis": vector(axis), "originMM": vector(a.center),
                              "parameters": recipe.definitions.map(\.name), "verification": "Dimensions only. A ready preview verifies both clearances and all sleeve intersections."]
        if try args.optional("preview") ?? false {
            let old = Set(part.active.keys)
            try beginPlan(plan, in: doc, revision: manifest.revision) { history, geometry in
                let all = history.current.assembledBodies
                let created = all.filter { !old.contains($0.id) }
                guard created.count == 1, let sleeve = created.first, sleeve.scene.properties.solidCount == 1 else {
                    throw MCPFailure("The coupling must be one new solid.")
                }
                for id in [a.id, b.id] {
                    guard let shaft = all.first(where: { $0.id == id }) else { throw MCPFailure("Shaft missing after rebuild.") }
                    let gap = try await geometry.clearance(between: shaft.scene.solid, and: sleeve.scene.solid, includeOverlapMesh: false)
                    guard gap.overlapVolume == 0, abs(gap.distance - clearance) <= 1e-5 else {
                        throw MCPFailure("The built sleeve has \(gap.distance) mm clearance. Check the shaft land and engagement.")
                    }
                }
                let check = try await AssemblyInterference.check(bodies: all, moving: [sleeve.id], using: geometry)
                guard check.isComplete, !check.hasViolation else { throw MCPFailure("The coupling overlaps another part or could not be checked. Reduce the wall or engagement.") }
            }
            report.merge(planStatus(in: doc, compact: true)) { _, new in new }
        }
        return report
    }
}
