import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var measureTool: Tool {
        let ids: Object = ["type": "array", "items": string, "minItems": 1, "uniqueItems": true]
        return tool("measure", "Measure exact assembled B-rep geometry in millimeters. Supply body for edge length, face area, vertex position or clearance to otherBody. For mass choose exactly one of body, distinct bodyIDs or visible:true. Each placed solid counts separately, including overlaps. For kg and kg·m² supply uniform densityKgM3 or useBodyDensities:true. Saved densities must exist on every selected body and give a mass-weighted centroid and physical inertia only. Supply revision to reject stale inputs.",
                    ["revision": integer, "body": string, "kind": choice(["mass", "length", "area", "vertex", "clearance"]),
                     "reference": string, "otherBody": string, "bodyIDs": ids, "visible": boolean,
                     "densityKgM3": densitySchema, "useBodyDensities": boolean], requiring: ["kind"], readOnly: true)
    }

    func measureMass(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let part = doc.part
        let body: CADID? = try args.optional("body")
        let selected: [CADID]? = try args.optional("bodyIDs")
        let visible: Bool? = try args.optional("visible")
        let density: Double? = try args.optional("densityKgM3")
        let useSaved: Bool = try args.optional("useBodyDensities") ?? false
        guard args.values["reference"] == nil, args.values["otherBody"] == nil else {
            throw MCPFailure("Mass measurements do not accept reference or otherBody.")
        }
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
        let solids = bodies.map(\.scene.solid)
        var result: Object
        if useSaved {
            let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
            let densities = try bodies.map { body -> Double in
                guard let record = records[body.id], let value = record.densityKgM3 else {
                    let name = records[body.id]?.name ?? "Unknown body"
                    throw MCPFailure("Set densityKgM3 on \(name) (\(body.id)) with maccad_set_body before measuring.")
                }
                return value
            }
            let p = try await doc.geometry.physicalMassProperties(of: solids, densitiesKgM3: densities)
            result = ["volumeMM3": p.volume, "surfaceAreaMM2": p.surfaceArea, "centroidMM": vector(p.centroid),
                      "useBodyDensities": true, "massKg": p.mass, "inertiaDiagonalKgM2": vector(p.diagonal),
                      "inertiaOffDiagonalKgM2": vector(p.offDiagonal)]
        } else {
            let p = try await doc.geometry.combinedMassProperties(of: solids)
            result = ["volumeMM3": p.volume, "surfaceAreaMM2": p.surfaceArea, "centroidMM": vector(p.centroid),
                      "inertiaDiagonalMM5": vector(p.inertiaDiagonal), "inertiaOffDiagonalMM5": vector(p.inertiaOffDiagonal)]
            if let density {
                guard let weighted = p.weighted(densityKgM3: density) else {
                    throw MCPFailure("The mass or inertia is outside the supported range at this density.")
                }
                result["densityKgM3"] = density
                result["massKg"] = weighted.mass
                result["inertiaDiagonalKgM2"] = vector(weighted.diagonal)
                result["inertiaOffDiagonalKgM2"] = vector(weighted.offDiagonal)
            }
        }
        guard doc.part.evaluationID == part.evaluationID, doc.part.package.manifest.revision == part.package.manifest.revision,
              visible == nil || (!doc.editing && bodies.elementsEqual(doc.visibleGeometry, by: {
                  $0.id == $1.id && $0.scene.solid === $1.scene.solid
              })) else {
            throw MCPFailure("The assembly or its visibility changed. Read the current model and measure again.")
        }
        if body == nil {
            result["bodyIDs"] = bodies.map(\.id.description)
            result["bodyCount"] = bodies.count
            result["revision"] = part.package.manifest.revision
        }
        return result
    }

    static var sectionSelector: Object {
        modelingObject(["axis": choice(["x", "y", "z"]), "face": faceSelector, "offset": number, "keepPositive": boolean],
                       requiring: ["offset"])
    }

    static var checkClearancesTool: Tool {
        let ids: Object = ["type": "array", "items": string, "minItems": 1, "maxItems": ClearanceReport.limit, "uniqueItems": true]
        return tool("check_clearances", "Check assembled solids in the current pose, closest first. Compare all pairs within bodyIDs or only across two disjoint groups with againstBodyIDs. Up to 256 pairs. Overlap, contact and gaps below minimumClearanceMM (default 0) fail. Set requireClear to true to reject a plan step or direct call on any failure. Omit it to inspect all pairs.",
                    ["revision": integer, "bodyIDs": ids, "againstBodyIDs": ids, "minimumClearanceMM": number, "requireClear": boolean],
                    requiring: ["revision", "bodyIDs"], readOnly: true)
    }

    func checkClearances(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let required: Bool = try args.optional("requireClear") ?? false
        let report: ClearanceReport
        do {
            report = try await ClearanceReport.check(args.required("bodyIDs"), against: args.optional("againstBodyIDs"),
                                                     minimum: args.optional("minimumClearanceMM") ?? 0,
                                                     part: part, geometry: geometry)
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
            if c.overlapVolume == 0 {
                item["firstPointMM"] = vector(c.firstPoint)
                item["secondPointMM"] = vector(c.secondPoint)
            }
            return item
        }
        return ["revision": part.package.manifest.revision, "minimumClearanceMM": report.minimum,
                "pairCount": items.count, "issueCount": issues, "passed": issues == 0,
                "minimumDistanceMM": closest.reading.distance, "items": items]
    }

    static var measureSectionTool: Tool {
        tool("measure_section", "Measure section areas in mm², perimeters including holes in mm and world centroidMM plus centroidal secondMomentsMM4 (minimum, maximum, polar, principalAxes in world coordinates or null for equal moments, and signed in-plane tensor) per body and across the cut without moving the viewport. The area-weighted centroid and moments are null on an empty cut. Unavailable moments are null. Unavailable perimeter values and their sum are null. Supply section with offset in mm and one axis or assembled planar face. Explicit sections use all active bodies by default. Omit section only in direct calls for the visible cut. Use bodyIDs to restrict either scope. The sum counts each body independently.",
             ["revision": integer, "section": sectionSelector,
              "bodyIDs": ["type": "array", "items": string, "minItems": 1, "uniqueItems": true] as Object],
             requiring: ["revision"], readOnly: true)
    }

    func resolvedSection(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> ViewportSection {
        let plane = Arguments(values: try args.object("section"))
        let axis: String? = try plane.optional("axis")
        let offset: Double = try plane.required("offset")
        let positive = try plane.optional("keepPositive") ?? true
        guard (axis == nil) != (plane.values["face"] == nil), abs(offset) <= SketchCoordinateSpace.worldLimit else {
            throw MCPFailure("Choose one section axis or planar face and an offset within ±100,000 mm.")
        }
        if let axis, let index = ["x", "y", "z"].firstIndex(of: axis), let direction = ViewportSection.Axis(rawValue: index) {
            return ViewportSection(axis: direction, offset: offset, keepPositive: positive)
        }
        let selector = try planarFace(Arguments(values: plane.object("face")), in: part, authored: false)
        let body = selector.body
        let face = try await geometry.plane(ofFace: selector.key, on: body.scene.solid)
        try Task.checkCancellation()
        return .aligned(to: face, on: body.scene.properties, offset: offset, keepPositive: positive)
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
        else if args.values["section"] != nil { plane = try await resolvedSection(args, in: part, geometry: geometry) }
        else { throw MCPFailure("Specify a section plane or open Section before measuring the current view.") }
        let ids: [CADID]? = try args.optional("bodyIDs")
        let bodies: [EvaluatedBody]
        if let selected = ids ?? visible {
            guard Set(selected).count == selected.count else { throw MCPFailure("Choose distinct body IDs.") }
            bodies = try selected.map { try activeBody($0, in: part, authored: false) }
        } else { bodies = part.assembledBodies }
        func moments(_ value: SectionMoments?) -> Any {
            guard let value else { return NSNull() }
            let axes: Any = value.principalAxes.map { ["minimum": vector($0.minimum), "maximum": vector($0.maximum)] as Any } ?? NSNull()
            return ["minimum": value.minimum, "maximum": value.maximum, "polar": value.polar, "principalAxes": axes,
                    "u": vector(value.u), "v": vector(value.v),
                    "uu": value.uu, "vv": value.vv, "uv": value.uv] as Object
        }
        var items: [Object] = [], totals = SectionTotals()
        for body in bodies where plane.intersects(body.scene.properties) {
            try Task.checkCancellation()
            guard let surface = try await geometry.section(of: body.scene.solid, origin: plane.sampleOrigin(in: body.scene.properties),
                                                           normal: plane.normal) else { continue }
            items.append(["bodyID": body.id.description, "featureID": body.version.featureId.description, "areaMM2": surface.area,
                          "centroidMM": vector(surface.centroid), "secondMomentsMM4": moments(surface.moments),
                          "perimeterMM": surface.perimeter.map { $0 as Any } ?? NSNull()])
            totals.include(surface)
        }
        return ["revision": part.package.manifest.revision, "section": sectionSummary(plane),
                "bodyCount": bodies.count, "items": items, "sumAreaMM2": totals.area,
                "centroidMM": totals.centroid.map { vector($0) as Any } ?? NSNull(),
                "secondMomentsMM4": moments(totals.moments),
                "sumPerimeterMM": totals.perimeter.map { $0 as Any } ?? NSNull()]
    }

    static var measureGeometryTool: Tool {
        let selector = modelingObject(["body": string, "featureID": string, "reference": string],
                                      requiring: ["body", "featureID", "reference"])
        let selection = modelingObject(["kind": choice(["vertex", "edge", "face"]), "selector": selector],
                                       requiring: ["kind", "selector"])
        return tool("measure_geometry", "Measure exact assembled topology. Supply ordered {kind, selector} picks from maccad_get_topology. Use two picks for trimmed distance, circle center distance or angle, one for diameter or wall thickness (with pointMM), or three or more circular edges for pitch circle. Also available in plans.",
                    ["revision": integer, "mode": choice(["distance", "centerDistance", "angle", "diameter", "wallThickness", "pitchCircle"]),
                     "selections": ["type": "array", "items": selection, "minItems": 1, "maxItems": 256],
                     "pointMM": ["type": "array", "items": number, "minItems": 3, "maxItems": 3]],
                    requiring: ["revision", "mode", "selections"], readOnly: true)
    }

    private struct MeasurementPick: Decodable {
        struct Selector: Decodable {
            let body: CADID
            let featureID: CADID
            let reference: String
        }
        let kind: String
        let selector: Selector
    }

    private func measurementPick(_ item: MeasurementPick, in part: PartEvaluation) throws -> (SceneDocument.Pick, Solid) {
        let selector = item.selector
        let body = try activeBody(selector.body, in: part, authored: false)
        // A circular cap, its rim and the seam vertex can share the same persistent reference.
        guard let kind = SceneDocument.Pick.Kind.subshapes.first(where: { $0.rawValue.lowercased() == item.kind }),
              body.version.featureId == selector.featureID, !selector.reference.isEmpty,
              try refs(item.kind, of: body.scene.mesh).values.contains(selector.reference) else {
            throw MCPFailure("Choose the current kind and selector from the assembled topology.")
        }
        return (.init(kind: kind, version: body.version, key: selector.reference), body.scene.solid)
    }

    func measureGeometry(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let mode: String = try args.required("mode")
        let selectors: [MeasurementPick] = try args.required("selections")
        let count = mode == "diameter" || mode == "wallThickness" ? 1 : 2
        guard mode == "pitchCircle" ? selectors.count >= 3 : selectors.count == count else {
            throw MCPFailure(mode == "pitchCircle" ? "Select at least three circular rims." : "Choose exactly \(count) for \(mode).")
        }
        guard (args.values["pointMM"] != nil) == (mode == "wallThickness") else {
            throw MCPFailure("Supply pointMM only for wall thickness, on the selected face.")
        }
        let picks = try selectors.map { try measurementPick($0, in: part) }
        let (first, from) = picks[0]
        var result: Object = ["revision": part.package.manifest.revision, "mode": mode]
        func span(_ distance: Double, _ a: SIMD3<Double>, _ b: SIMD3<Double>) {
            result["distanceMM"] = distance
            result["firstPointMM"] = vector(a)
            result["secondPointMM"] = vector(b)
            result["deltaMM"] = vector(b - a)
        }
        switch mode {
        case "diameter":
            guard first.kind == .edge || first.kind == .face else { throw MCPFailure("Choose a circular rim, cylindrical face or spherical face.") }
            result["diameterMM"] = try await geometry.diameter(of: from, key: first.key, source: first.kind == .face ? .face : .edge)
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
            let circle = try PitchCircleMeasurement(samples: samples)
            result["diameterMM"] = circle.diameter
            result["centerMM"] = vector(circle.center)
            result["normal"] = vector(circle.normal)
            result["centersMM"] = circle.centers.map(vector)
            result["maximumDeviationMM"] = circle.maximumDeviation
        case "angle", "distance", "centerDistance":
            let (second, to) = picks[1]
            guard first != second else { throw MCPFailure("Select two different items.") }
            if mode == "angle" {
                let source: AngleMeasurementSource = first.kind == .face ? .faces : .edges
                guard first.kind == source.pickKind, second.kind == source.pickKind else {
                    throw MCPFailure("Choose two planar faces or two straight edges.")
                }
                let radians = try await SceneDocument.measuredAngle(source, first: first, from: from, second: second,
                                                                  to: to, geometry: geometry)
                let degrees = radians * 180 / .pi
                result["angleDegrees"] = degrees
                if source == .faces { result["supplementDegrees"] = 180 - degrees }
            } else {
                let kinds = Set([first.kind, second.kind])
                guard let source = DistanceMeasurementSource.allCases.first(where: { source in
                    let required = Set([source.pickKind, source.partner].compactMap { $0 })
                    return required == kinds && (source == .circleCenters) == (mode == "centerDistance")
                }) else { throw MCPFailure("Choose two circular rims for center distance.") }
                let reading = try await SceneDocument.measuredDistance(source, first: first, from: from, second: second,
                                                                      to: to, geometry: geometry)
                guard let points = reading.span else { throw MCPFailure("No measurable span.") }
                span(reading.magnitude, points.first, points.second)
            }
        default: throw MCPFailure("Unknown geometry measurement.")
        }
        return result
    }
}
