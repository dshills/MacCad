import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var measureTool: Tool {
        tool("measure", "Measure exact assembled B-rep geometry in millimeters. Supply body for edge length, face area, vertex position or clearance to otherBody. For mass choose exactly one of body, distinct bodyIDs or visible:true. Each placed solid counts separately, including overlaps. For kg and kg·m² supply uniform densityKgM3 or useBodyDensities:true. Saved densities must exist on every selected body and give a mass-weighted centroid and physical inertia only. Supply revision to reject stale inputs.",
             ["revision": integer, "body": string, "kind": choice(["mass", "length", "area", "vertex", "clearance"]),
              "reference": string, "otherBody": string, "bodyIDs": uniqueStrings, "visible": boolean,
              "densityKgM3": densitySchema, "useBodyDensities": boolean], requiring: ["kind"], readOnly: true)
    }

    func measureMass(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let part = doc.part
        let body: CADID? = try args.optional("body"), selected: [CADID]? = try args.optional("bodyIDs")
        let visible: Bool? = try args.optional("visible"), density: Double? = try args.optional("densityKgM3")
        let useSaved: Bool = try args.optional("useBodyDensities") ?? false
        guard !args.hasAny(["reference", "otherBody"]) else { throw MCPFailure("Mass measurements do not accept reference or otherBody.") }
        guard !useSaved || density == nil else { throw MCPFailure("Choose one density source, densityKgM3 or useBodyDensities.") }
        try BodyRecord.validateDensity(density)
        let bodies: [EvaluatedBody]
        switch (body, selected, visible) {
        case (let id?, nil, nil): bodies = [try activeBody(id, in: part, authored: false)]
        case (nil, let ids?, nil):
            guard Set(ids).count == ids.count else { throw MCPFailure("Choose distinct active bodies.") }
            bodies = try ids.map { try activeBody($0, in: part, authored: false) }
        case (nil, nil, true?):
            guard !doc.editing, doc.displayPart.evaluationID == part.evaluationID else {
                throw MCPFailure("Finish the current edit before measuring visible bodies.")
            }
            bodies = doc.visibleGeometry
        default: throw MCPFailure("Choose exactly one of body, bodyIDs or visible:true.")
        }
        guard !bodies.isEmpty else { throw MCPFailure("Choose at least one active body.") }
        func base(_ vol: Double, _ area: Double, _ c: SIMD3<Double>) -> Object {
            ["volumeMM3": vol, "surfaceAreaMM2": area, "centroidMM": vector(c)]
        }
        func weighted(_ mass: Double, _ d: SIMD3<Double>, _ off: SIMD3<Double>) -> Object {
            ["massKg": mass, "inertiaDiagonalKgM2": vector(d), "inertiaOffDiagonalKgM2": vector(off)]
        }
        let solids = bodies.map(\.scene.solid)
        var result: Object
        if useSaved {
            let records = Self.bodyRecords(in: part)
            let densities = try bodies.map { b -> Double in
                guard let value = records[b.id]?.densityKgM3 else {
                    throw MCPFailure("Set densityKgM3 on \(records[b.id]?.name ?? "Unknown body") (\(b.id)) with maccad_set_body before measuring.")
                }
                return value
            }
            let p = try await doc.geometry.physicalMassProperties(of: solids, densitiesKgM3: densities)
            result = base(p.volume, p.surfaceArea, p.centroid).merging(weighted(p.mass, p.diagonal, p.offDiagonal)) { _, v in v }
            result["useBodyDensities"] = true
        } else {
            let p = try await doc.geometry.combinedMassProperties(of: solids)
            result = base(p.volume, p.surfaceArea, p.centroid).merging(
                ["inertiaDiagonalMM5": vector(p.inertiaDiagonal), "inertiaOffDiagonalMM5": vector(p.inertiaOffDiagonal)]) { _, v in v }
            if let density {
                guard let w = p.weighted(densityKgM3: density) else {
                    throw MCPFailure("The mass or inertia is outside the supported range at this density.")
                }
                result.merge(weighted(w.mass, w.diagonal, w.offDiagonal)) { _, v in v }
                result["densityKgM3"] = density
            }
        }
        guard doc.part.evaluationID == part.evaluationID, doc.part.package.manifest.revision == part.package.manifest.revision,
              visible == nil || (!doc.editing && bodies.elementsEqual(doc.visibleGeometry, by: { $0.id == $1.id && $0.scene.solid === $1.scene.solid })) else {
            throw MCPFailure("The assembly or its visibility changed. Read the current model and measure again.")
        }
        if body == nil {
            result.merge(["bodyIDs": bodies.map(\.id.description), "bodyCount": bodies.count, "revision": part.package.manifest.revision]) { _, v in v }
        }
        return result
    }

    static var sectionSelector: Object {
        modelingObject(["axis": choice(["x", "y", "z"]), "face": faceSelector, "offset": number, "keepPositive": boolean], requiring: ["offset"])
    }

    static var checkClearancesTool: Tool {
        let ids = array(string, min: 1, max: ClearanceReport.limit, unique: true)
        return tool("check_clearances", "Check assembled solids in the current pose, closest first. Compare all pairs within bodyIDs or only across two disjoint groups with againstBodyIDs. Up to 256 pairs. Overlap, contact and gaps below minimumClearanceMM (default 0) fail. Set requireClear to true to reject a plan step or direct call on any failure. Omit it to inspect all pairs.",
                    ["revision": integer, "bodyIDs": ids, "againstBodyIDs": ids, "minimumClearanceMM": number, "requireClear": boolean],
                    requiring: ["revision", "bodyIDs"], readOnly: true)
    }

    func checkClearances(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let required: Bool = try args.optional("requireClear") ?? false
        let report: ClearanceReport
        do {
            report = try await ClearanceReport.check(args.required("bodyIDs"), against: args.optional("againstBodyIDs"),
                                                     minimum: args.optional("minimumClearanceMM") ?? 0, part: part, geometry: geometry)
        } catch let error as ClearanceReport.InputError { throw MCPFailure(error.localizedDescription) }
        guard let closest = report.pairs.first else { throw MCPFailure("Choose at least one pair.") }
        let issues = report.issueCount
        if required && issues > 0 {
            func label(_ id: CADID) -> String {
                part.package.manifest.bodies.first(where: { $0.id == id }).map { "\($0.name) (\(id))" } ?? id.description
            }
            throw MCPFailure("\(issues) of \(report.pairs.count) pairs failed. \(label(closest.first)) and \(label(closest.second)) have \(closest.status.rawValue), distance \(closest.reading.distance) mm and overlap \(closest.reading.overlapVolume) mm³. Required a positive gap of at least \(report.minimum) mm. Set requireClear to false to inspect all pairs.")
        }
        let items: [Object] = report.pairs.map { pair in
            let c = pair.reading
            var item: Object = ["bodyID": pair.first.description, "otherBodyID": pair.second.description,
                                "status": pair.status.rawValue, "distanceMM": c.distance, "overlapMM3": c.overlapVolume]
            if c.overlapVolume == 0 { item["firstPointMM"] = vector(c.firstPoint); item["secondPointMM"] = vector(c.secondPoint) }
            return item
        }
        return ["revision": part.package.manifest.revision, "minimumClearanceMM": report.minimum,
                "pairCount": items.count, "issueCount": issues, "passed": issues == 0,
                "minimumDistanceMM": closest.reading.distance, "items": items]
    }

    static var measureSectionTool: Tool {
        tool("measure_section", "Measure section areas in mm², perimeters including holes in mm and world centroidMM plus centroidal secondMomentsMM4 (minimum, maximum, polar, principalAxes in world coordinates or null for equal moments, and signed in-plane tensor) per body and across the cut without moving the viewport. The area-weighted centroid and moments are null on an empty cut. Unavailable moments are null. Unavailable perimeter values and their sum are null. Supply section with offset in mm and one axis or assembled planar face. Explicit sections use all active bodies by default. Omit section only in direct calls for the visible cut. Use bodyIDs to restrict either scope. The sum counts each body independently.",
             ["revision": integer, "section": sectionSelector, "bodyIDs": uniqueStrings], requiring: ["revision"], readOnly: true)
    }

    func resolvedSection(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> ViewportSection {
        let plane = try args.sub("section"), axis: String? = try plane.optional("axis")
        let offset: Double = try plane.required("offset"), positive = try plane.optional("keepPositive") ?? true
        guard (axis != nil) != plane.has("face"), abs(offset) <= SketchCoordinateSpace.worldLimit else {
            throw MCPFailure("Choose one section axis or planar face and an offset within ±100,000 mm.")
        }
        if let axis, let i = ["x", "y", "z"].firstIndex(of: axis), let dir = ViewportSection.Axis(rawValue: i) {
            return ViewportSection(axis: dir, offset: offset, keepPositive: positive)
        }
        let sel = try planarFace(plane.sub("face"), in: part, authored: false)
        let face = try await geometry.plane(ofFace: sel.key, on: sel.body.scene.solid)
        try Task.checkCancellation()
        return .aligned(to: face, on: sel.body.scene.properties, offset: offset, keepPositive: positive)
    }

    func sectionSummary(_ section: ViewportSection) -> Object {
        var cut: Object = ["originMM": vector(section.origin), "normal": vector(section.normal),
                           "offset": section.offset, "keepPositive": section.keepPositive]
        cut["axis"] = section.axis.map { ["x", "y", "z"][$0.rawValue] }
        return cut
    }

    func measureSection(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService,
                        current: ViewportSection? = nil, visible: [CADID]? = nil) async throws -> Object {
        let plane: ViewportSection
        if let current { plane = current }
        else if args.has("section") { plane = try await resolvedSection(args, in: part, geometry: geometry) }
        else { throw MCPFailure("Specify a section plane or open Section before measuring the current view.") }
        let ids: [CADID]? = try args.optional("bodyIDs"), bodies: [EvaluatedBody]
        if let selected = ids ?? visible {
            guard Set(selected).count == selected.count else { throw MCPFailure("Choose distinct body IDs.") }
            bodies = try selected.map { try activeBody($0, in: part, authored: false) }
        } else { bodies = part.assembledBodies }
        func moments(_ m: SectionMoments?) -> Any {
            guard let m else { return NSNull() }
            let axes: Any = m.principalAxes.map { ["minimum": vector($0.minimum), "maximum": vector($0.maximum)] as Any } ?? NSNull()
            return ["minimum": m.minimum, "maximum": m.maximum, "polar": m.polar, "principalAxes": axes,
                    "u": vector(m.u), "v": vector(m.v), "uu": m.uu, "vv": m.vv, "uv": m.uv] as Object
        }
        var items: [Object] = [], totals = SectionTotals()
        for body in bodies where plane.intersects(body.scene.properties) {
            try Task.checkCancellation()
            guard let s = try await geometry.section(of: body.scene.solid, origin: plane.sampleOrigin(in: body.scene.properties), normal: plane.normal) else { continue }
            items.append(["bodyID": body.id.description, "featureID": body.version.featureId.description, "areaMM2": s.area,
                          "centroidMM": vector(s.centroid), "secondMomentsMM4": moments(s.moments),
                          "perimeterMM": s.perimeter.map { $0 as Any } ?? NSNull()])
            totals.include(s)
        }
        return ["revision": part.package.manifest.revision, "section": sectionSummary(plane), "bodyCount": bodies.count,
                "items": items, "sumAreaMM2": totals.area, "centroidMM": totals.centroid.map { vector($0) as Any } ?? NSNull(),
                "secondMomentsMM4": moments(totals.moments), "sumPerimeterMM": totals.perimeter.map { $0 as Any } ?? NSNull()]
    }

    static var wallResolution: Object { ["type": "integer", "minimum": 8, "maximum": 96] }

    static var exportWallMapTool: Tool {
        tool("export_wall_map", "Export a sampled wall map of a planar or cylindrical face to an absolute .png or .csv path. Use the face selector from get_topology. Defaults to 48 cells on the longer side and a 2 mm lower limit.",
             ["revision": integer, "selector": topologySelector, "resolution": wallResolution, "minimumWallMM": number,
              "path": string, "overwrite": boolean], requiring: ["revision", "selector", "path"])
    }

    static var measureGeometryTool: Tool {
        let selection = modelingObject(["kind": choice(["vertex", "edge", "face"]), "selector": topologySelector], requiring: ["kind", "selector"])
        return tool("measure_geometry", "Measure exact assembled topology. Supply ordered {kind, selector} picks from maccad_get_topology. Use two picks for trimmed distance, circle center distance or angle, one for diameter or wall thickness (with pointMM), or three or more circular edges for pitch circle. wallMap samples one planar or cylindrical face (resolution 8–96 across the long side, default 48, minimumWallMM default 2). Also available in plans.",
                    ["revision": integer, "mode": choice(["distance", "centerDistance", "angle", "diameter", "wallThickness", "wallMap", "pitchCircle"]),
                     "selections": array(selection, min: 1, max: 256), "pointMM": xyz, "resolution": wallResolution, "minimumWallMM": number],
                    requiring: ["revision", "mode", "selections"], readOnly: true)
    }

    private struct MeasurementPick: Decodable {
        struct Selector: Decodable { let body, featureID: CADID; let reference: String }
        let kind: String; let selector: Selector
    }

    private func measurementPick(_ item: MeasurementPick, in part: PartEvaluation) throws -> (SceneDocument.Pick, Solid) {
        let s = item.selector, body = try activeBody(s.body, in: part, authored: false)
        // A circular cap, its rim and the seam vertex can share the same persistent reference.
        guard let kind = SceneDocument.Pick.Kind.subshapes.first(where: { $0.rawValue.lowercased() == item.kind }),
              body.version.featureId == s.featureID, !s.reference.isEmpty,
              try refs(item.kind, of: body.scene.mesh).values.contains(s.reference) else {
            throw MCPFailure("Choose the current kind and selector from the assembled topology.")
        }
        return (.init(kind: kind, version: body.version, key: s.reference), body.scene.solid)
    }

    private func sampleWall(_ args: Arguments, face: SceneDocument.Pick, solid: Solid, geometry: GeometryService) async throws -> WallMap {
        let limit: Double = try args.optional("minimumWallMM") ?? 2
        guard face.kind == .face, limit.isFinite, limit > 0 else { throw MCPFailure("Choose one face and a positive minimumWallMM.") }
        let grid = try await geometry.wallGrid(of: solid, faceKey: face.key, resolution: args.optional("resolution") ?? 48)
        return try WallMap(grid, limit: limit)
    }

    private func wallSummary(_ map: WallMap) -> Object {
        let grid = map.grid, sample = grid.cells[map.worst]
        return ["sampled": true, "surface": grid.cylindrical ? "cylinder" : "plane", "columns": grid.columns, "rows": grid.rows,
                "pitchMM": [grid.width / Double(grid.columns), grid.height / Double(grid.rows)],
                "measured": map.measured, "outside": map.outside, "unresolved": map.unresolved,
                "minimumWallMM": map.limit, "belowLimit": map.thin, "sampledMinimumMM": map.minimum, "sampledMaximumMM": map.maximum,
                "firstPointMM": vector(sample.point), "secondPointMM": vector(sample.exit!)]
    }

    func exportWallMap(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, part = doc.part
        let url = try args.path(extensions: ["png", "csv"])
        let (face, solid) = try measurementPick(.init(kind: "face", selector: args.required("selector")), in: part)
        let map = try await sampleWall(args, face: face, solid: solid, geometry: doc.geometry)
        guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("The model changed. Select the current face.") }
        try await writeExport(to: url, overwrite: args.overwrite(), in: window) {
            try map.data(png: url.pathExtension.lowercased() == "png")
        }
        var result = wallSummary(map)
        result["path"] = url.path
        result["revision"] = part.package.manifest.revision
        return result
    }

    func measureGeometry(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let mode: String = try args.required("mode"), selectors: [MeasurementPick] = try args.required("selections")
        let count = mode == "diameter" || mode == "wallThickness" || mode == "wallMap" ? 1 : 2
        guard mode == "pitchCircle" ? selectors.count >= 3 : selectors.count == count else {
            throw MCPFailure(mode == "pitchCircle" ? "Select at least three circular rims." : "Choose exactly \(count) for \(mode).")
        }
        guard args.has("pointMM") == (mode == "wallThickness") else {
            throw MCPFailure("Supply pointMM only for wall thickness, on the selected face.")
        }
        guard mode == "wallMap" || (!args.has("resolution") && !args.has("minimumWallMM")) else {
            throw MCPFailure("Use resolution and minimumWallMM only with wallMap.")
        }
        let picks = try selectors.map { try measurementPick($0, in: part) }, (first, from) = picks[0]
        var result: Object = ["revision": part.package.manifest.revision, "mode": mode]
        func span(_ d: Double, _ a: SIMD3<Double>, _ b: SIMD3<Double>) {
            result.merge(["distanceMM": d, "firstPointMM": vector(a), "secondPointMM": vector(b), "deltaMM": vector(b - a)]) { _, v in v }
        }
        switch mode {
        case "diameter":
            guard first.kind == .edge || first.kind == .face else { throw MCPFailure("Choose a circular rim, cylindrical face or spherical face.") }
            result["diameterMM"] = try await geometry.diameter(of: from, key: first.key, source: first.kind == .face ? .face : .edge)
        case "wallMap":
            let map = try await sampleWall(args, face: first, solid: from, geometry: geometry)
            result.merge(wallSummary(map)) { _, v in v }
        case "wallThickness":
            guard first.kind == .face else { throw MCPFailure("Choose a face to sample.") }
            let wall = try await geometry.wallThickness(of: from, faceKey: first.key, at: args.required("pointMM"))
            span(wall.distance, wall.firstPoint, wall.secondPoint)
        case "pitchCircle":
            var samples: [PitchCircleMeasurement.Sample] = []
            for (pick, solid) in picks {
                try Task.checkCancellation()
                guard pick.kind == .edge else { throw MCPFailure("Choose circular edges for a pitch circle.") }
                samples.append(try await geometry.circularEdgePlane(solid, key: pick.key))
            }
            let c = try PitchCircleMeasurement(samples: samples)
            result.merge(["diameterMM": c.diameter, "centerMM": vector(c.center), "normal": vector(c.normal),
                          "centersMM": c.centers.map(vector), "maximumDeviationMM": c.maximumDeviation]) { _, v in v }
        case "angle", "distance", "centerDistance":
            let (second, to) = picks[1]
            guard first != second else { throw MCPFailure("Select two different items.") }
            if mode == "angle" {
                let src: AngleMeasurementSource = first.kind == .face ? .faces : .edges
                guard first.kind == src.pickKind, second.kind == src.pickKind else { throw MCPFailure("Choose two planar faces or two straight edges.") }
                let deg = Self.deg(try await SceneDocument.measuredAngle(src, first: first, from: from, second: second, to: to, geometry: geometry))
                result["angleDegrees"] = deg
                if src == .faces { result["supplementDegrees"] = 180 - deg }
            } else {
                let kinds = Set([first.kind, second.kind])
                guard let src = DistanceMeasurementSource.allCases.first(where: {
                    Set([$0.pickKind, $0.partner].compactMap { $0 }) == kinds && ($0 == .circleCenters) == (mode == "centerDistance")
                }) else { throw MCPFailure("Choose two circular rims for center distance.") }
                let reading = try await SceneDocument.measuredDistance(src, first: first, from: from, second: second, to: to, geometry: geometry)
                guard let pts = reading.span else { throw MCPFailure("No measurable span.") }
                span(reading.magnitude, pts.first, pts.second)
            }
        default: throw MCPFailure("Unknown geometry measurement.")
        }
        return result
    }
}
