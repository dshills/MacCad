import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Inexpensive advisory checks on a frozen evaluation. Saved requirements remain
/// authoritative. No OCCT rebuild, file access or document edits are needed.
struct DesignDiagnostics: Encodable, Sendable {
    struct Finding: Encodable, Sendable {
        let kind: String
        let message: String
        let bodyIDs: [CADID]
        var measuredMM: Double?
        var nominalMM: Double?
        var alternatives: [String] = []
    }

    /// A suggestion describes an edit, never a fit specification. Restrict
    /// automatic journal editing to one unambiguous, directly dimensioned circle.
    struct JournalEdit: Encodable, Sendable {
        let shaft, sketch, constraint: CADID
        let name: String
        let boreMM, diameterMM: Double
        let revision: UInt64

        @MainActor var steps: [MacCadMCP.Object] {
            let change: MacCadMCP.Object = ["type":"setDimension","constraint":constraint.description,
                                           "field":"scalar","value":diameterMM/2]
            let args: MacCadMCP.Object = ["sketch":sketch.description,"edits":[change]]
            return [["command":"maccad_edit_sketch_geometry","arguments":args]]
        }

        @MainActor func preview(in document: SceneDocument, using client: MacCadMCP,
                                tolerance: Double, minimumWall: Double) throws {
            let plan = try MacCadModelingPlan(label:"Review \(name) · Ø\(diameterMM.formatted()) mm",objects:steps)
            let original = document.part
            try client.beginPlan(plan,in:document,revision:revision) { history, geometry in
                let candidate = history.current
                let result = try await DesignDiagnostics.evaluate(candidate,previous:nil,minimumWall:minimumWall,tolerance:tolerance)
                guard result.interfacesChecked >= 1, candidate.rebuildIssues.isEmpty,
                      !result.warnings.contains(where:{ $0.bodyIDs.contains(shaft) }),
                      result.journals.contains(where: { $0.shaft == shaft && abs($0.diameter - diameterMM) < 1e-5 }) else {
                    throw MCPFailure("This preview did not resolve the measured journal. Inspect the edited profile and seats.")
                }
                if original.package.manifest.designRequirements != nil {
                    let checks = try MacCadMCP.requirements(.init(values:["requirements":"saved"]),in:original.package.manifest)
                    let report = try await MacCadMCP.regression(checks,on:candidate,geometry:geometry)
                    guard report["passed"] as? Bool == true else { throw MCPFailure("The changed journal fails saved checks.") }
                }
            }
        }
    }

    struct Interface: Encodable, Sendable {
        let shaft, component: CADID
        let diameter, bore: Double
    }

    var journals: [Interface] = []
    var journalEdits: [JournalEdit] = []
    var findings: [Finding] = []
    var stock: [Finding] { findings.filter { $0.kind == "extrusionThickness" } }
    var warnings: [Finding] { findings.filter { $0.kind != "extrusionThickness" } }
    var drawingReview: [String] = []
    var referenceRevision: UInt64?
    var interfacesChecked = 0
    let minimumWallMM: Double
    let nominalToleranceMM: Double
    let scope = "Authored stock, shell and fitted walls. Recognized catalog interfaces on coaxial cylindrical journals. Drawing review compares the previous undo state or the proposed plan. Verify tolerances and load ratings separately."

    static func evaluate(_ part: PartEvaluation, previous: PartEvaluation?,
                         minimumWall: Double = 1, tolerance: Double = 0.05) async throws -> Self {
        let manifest = part.package.manifest
        var result = Self(minimumWallMM: minimumWall, nominalToleranceMM: tolerance)
        for problem in part.rebuildIssues {
            result.findings.append(.init(kind: "rebuild", message: problem, bodyIDs: []))
        }
        let names = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0.name) })
        for finding in try ManufacturingChecks.authoredScreen(part, minimumWall: minimumWall) {
            let label = finding.bodyIDs.compactMap { names[$0] }.joined(separator: ", ")
            result.findings.append(.init(kind: finding.kind.rawValue, message: label + " · " + finding.message,
                bodyIDs: finding.bodyIDs, measuredMM: finding.measuredValue, nominalMM: finding.threshold))
        }
        for feature in manifest.features where feature.enabled && part.states[feature.id] == .valid {
            guard case .shell(let shell) = feature.parameters else { continue }
            let wall = shell.thickness + (shell.outwardThickness ?? 0)
            let thinnest = min(wall, shell.floorThickness ?? wall)
            let ids = feature.outputs.map(\.bodyId).filter { part.active[$0] != nil }
            if thinnest < minimumWall && !ids.isEmpty {
                result.findings.append(.init(kind: "shell", message:
                    "\(feature.name) has a \(mm(thinnest)) wall or floor. Review against \(mm(minimumWall)).",
                    bodyIDs: ids, measuredMM: thinnest, nominalMM: minimumWall))
            }
        }
        try result.reviewInterfaces(in: part, names: names)
        try result.suggestJournalEdits(in:part,names:names)
        if let previous, previous.package.manifest.documentId == manifest.documentId {
            let old = previous.package.manifest
            result.referenceRevision = old.revision
            if !manifest.shopDrawings.isEmpty || manifest.assemblyDrawing != nil {
                let changes = try await DesignComparison.build(previous, part, false).report.changes
                let changed = Set(changes.map(\.id))
                let oldValues = try? old.parameterValues()
                let newValues = try? manifest.parameterValues()
                let linked = (try? manifest.parameterUsage()) ?? [:]
                let movedSections = Set(linked.flatMap { name, usage -> [CADID] in
                    oldValues?[name] != newValues?[name] ? usage.drawings.map(\.id) : []
                })
                for drawing in manifest.shopDrawings where changed.contains(drawing.bodyID) ||
                    movedSections.contains(drawing.bodyID) || !old.shopDrawings.contains(drawing) {
                    result.drawingReview.append("Part · " + (names[drawing.bodyID] ?? drawing.bodyID.description))
                }
                if let layout = manifest.assemblyDrawing, !changes.isEmpty || layout != old.assemblyDrawing {
                    result.drawingReview.append("Assembly · " + (layout.title.isEmpty ? "Overview" : layout.title))
                    result.drawingReview += layout.sections.map { "Section " + $0.label }
                    if layout.auxiliary != nil { result.drawingReview.append("Auxiliary view") }
                }
            }
        }
        return result
    }

    private static func mm(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...4))) + " mm"
    }

    private typealias Vector = SIMD3<Double>

    /// Native meshes mark analytic cylinder faces. Their surface normals give
    /// radius and axis independently of camera tessellation or assembly pose.
    private struct Cylinder {
        let center, axis: Vector
        let radius, half: Double
        var diameter: Double { abs(radius) * 2 }

        init?(_ samples: [DisplayMesh.Vertex], mesh: DisplayMesh) {
            guard let first = samples.first else { return nil }
            let n = Vector(first.normal)
            guard let adjacent = samples.first(where: { abs(simd_dot(n, Vector($0.normal))) < 0.8 }),
                  let far = samples.first(where: { simd_dot(n, Vector($0.normal)) < -0.9 }) else { return nil }
            let direction = simd_normalize(simd_cross(n, Vector(adjacent.normal)))
            let delta = n - Vector(far.normal)
            let r = simd_dot(first.position - far.position, delta) / simd_length_squared(delta)
            guard r.isFinite && abs(r) > 1e-6 else { return nil }
            let origin = first.position - n * r
            var low = 0.0, high = 0.0
            for point in samples {
                let offset = point.position - origin
                let d = simd_dot(direction, offset)
                guard simd_length(offset - direction * d - Vector(point.normal) * r) < max(0.0001, abs(r) * 1e-5)
                else { return nil }
                low = min(low, d)
                high = max(high, d)
            }
            axis = direction
            radius = r
            center = mesh.worldPoint(origin + direction * ((high + low) / 2))
            half = (high - low) / 2
        }

        func spans(_ bore: Cylinder) -> Bool {
            let delta = bore.center - center
            let d = simd_dot(axis, delta)
            return abs(simd_dot(axis, bore.axis)) > 0.999999 && abs(d) < half - 1e-5 &&
                simd_length(delta - d * axis) < 0.001
        }
    }

    private static func cylinders(_ mesh: DisplayMesh) throws -> [Cylinder] {
        var samples = [UInt32: [DisplayMesh.Vertex]]()
        for (i, key) in mesh.faceKeys.enumerated() {
            if i.isMultiple(of: 4096) { try Task.checkCancellation() }
            guard mesh.cylindricalFaceKeys.contains(key) else { continue }
            for j in 0..<3 { samples[key, default: []].append(mesh.vertices[Int(mesh.indices[3*i+j])]) }
        }
        return samples.keys.sorted().compactMap { Cylinder(samples[$0] ?? [], mesh: mesh) }
    }

    private static func nominalBore(_ name: String) -> (Double, Bool)? {
        let segments = name.components(separatedBy: " · ")
        if let bearing = CatalogBearing.all.first(where: { segments.contains($0.code) }),
           segments.last == "inner" || segments.last == bearing.code { return (bearing.bore, true) }
        for item in [DriveStock.clip, .seal, .hub, .sleeve, .pulley, .sprocket] {
            if name == item.entry.name, let bore = item.entry.bore { return (bore, false) }
        }
        return nil
    }

    private mutating func suggestJournalEdits(in part: PartEvaluation, names: [CADID:String]) throws {
        let manifest = part.package.manifest
        let shafts = Set(findings.filter { $0.kind == "journal" }.compactMap { $0.bodyIDs.last })
        for shaft in shafts.sorted() {
            try Task.checkCancellation()
            let seats = journals.filter { $0.shaft == shaft }
            guard let seat = seats.first, seats.allSatisfy({ abs($0.diameter-seat.diameter) < 1e-5 && abs($0.bore-seat.bore) < 1e-5 }),
                  let feature = manifest.features.first(where:{ $0.outputs.contains(where:{ $0.bodyId == shaft }) }),
                  case .extrude(let ext) = feature.parameters, ext.thinWallThickness == nil, ext.pattern == nil,
                  case .profile(let id)? = feature.inputs.first, let source = manifest.features.first(where:{ $0.id == id }),
                  case .sketch(let sketch) = source.parameters,
                  !source.inputs.contains(where:{ if case .projectedEdge = $0 { return true }; return false }),
                  let resolved = part.sketches[id] else { continue }
            let circles = resolved.solution.sketch.entities.filter { entity in
                guard entity.contributesToProfile, case .circle(_,let radius) = entity.curve else { return false }
                return abs(radius*2-seat.diameter) < 1e-5
            }
            guard circles.count == 1, let circle = circles.first else { continue }
            let constraints = sketch.constraints.filter { $0.refs.contains(where:{ $0.entityId == circle.id }) }
            guard !constraints.contains(where:{ $0.kind == .lockCurve || $0.kind == .equalRadius }),
                  let radius = constraints.first(where:{ $0.kind == .radius }),
                  !source.expressions.contains(where:{ $0.field == .sketchDimension(.scalar(radius.id)) }) else { continue }
            // Show nominal and two nearby diametral gaps within the screen.
            // Never infer a press fit or override a driven radius.
            let step = min(nominalToleranceMM/2,0.02,seat.bore/100)
            for index in 0..<(step >= 1e-5 ? 3 : 1) {
                let value = ((seat.bore - Double(index)*step) * 1e6).rounded() / 1e6
                journalEdits.append(.init(shaft:shaft,sketch:id,constraint:radius.id,name:names[shaft] ?? "Journal",
                                          boreMM:seat.bore,diameterMM:value,revision:manifest.revision))
            }
        }
    }

    private mutating func reviewInterfaces(in part: PartEvaluation, names: [CADID: String]) throws {
        let parts = part.assembledBodies
        var cache = [CADID: [Cylinder]]()
        func faces(_ body: EvaluatedBody) throws -> [Cylinder] {
            if let values = cache[body.id] { return values }
            let values = try Self.cylinders(body.scene.mesh)
            cache[body.id] = values
            return values
        }
        for part in parts {
            try Task.checkCancellation()
            guard let name = names[part.id], let (expected, bearing) = Self.nominalBore(name) else { continue }
            guard let bore = try faces(part).filter({ $0.radius < 0 }).min(by: {
                abs($0.diameter - expected) < abs($1.diameter - expected)
            }) else {
                findings.append(.init(kind: "unresolved", message: "Inspect the bore on \(name). No round seat was resolved.", bodyIDs: [part.id]))
                continue
            }
            if abs(bore.diameter - expected) > nominalToleranceMM + 1e-6 {
                findings.append(.init(kind: "catalog", message: "\(name) has a \(Self.mm(bore.diameter)) bore. Catalog nominal is \(Self.mm(expected)).",
                    bodyIDs: [part.id], measuredMM: bore.diameter, nominalMM: expected))
            }
            var closest: (CADID, Double)?
            for shaft in parts where shaft.id != part.id {
                let bounds = shaft.scene.properties
                guard simd_reduce_min(bore.center - bounds.minimum) >= -0.001,
                      simd_reduce_min(bounds.maximum - bore.center) >= -0.001 else { continue }
                for face in try faces(shaft) where face.radius > 0 && face.spans(bore) {
                    let d = face.diameter
                    guard d < 1.5 * expected, d > expected * 0.5 else { continue }
                    if closest == nil || abs(d - expected) < abs((closest?.1 ?? 0) - expected) {
                        closest = (shaft.id, d)
                    }
                }
            }
            guard let (id, diameter) = closest else { continue }
            interfacesChecked += 1
            journals.append(.init(shaft:id,component:part.id,diameter:diameter,bore:bore.diameter))
            guard abs(diameter - bore.diameter) > nominalToleranceMM + 1e-6 else { continue }
            let alternatives = bearing ? CatalogBearing.all.filter { abs($0.bore - diameter) <= nominalToleranceMM + 1e-6 }.map(\.code) : []
            let hint = alternatives.isEmpty ? "Review the seat or resize the component." :
                "Compare " + alternatives.joined(separator: ", ") + " and recheck housing and load."
            let message = "\(name) · \(Self.mm(bore.diameter)) bore on \(names[id] ?? "shaft") · \(Self.mm(diameter)). \(hint)"
            findings.append(.init(kind: "journal", message: message, bodyIDs: [part.id, id],
                                  measuredMM: diameter, nominalMM: bore.diameter, alternatives: alternatives))
        }
    }
}
