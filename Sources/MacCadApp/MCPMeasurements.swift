import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    static var sectionSelector: Object {
        modelingObject(["axis": choice(["x", "y", "z"]), "face": faceSelector, "offset": number, "keepPositive": boolean],
                       requiring: ["offset"])
    }

    static var measureSectionTool: Tool {
        tool("measure_section", "Measure section areas in mm², perimeters including holes in mm and world centroidMM plus centroidal secondMomentsMM4 (minimum, maximum, polar and signed in-plane tensor) per body and across the cut without moving the viewport. The area-weighted centroid and moments are null on an empty cut. Unavailable moments are null. Unavailable perimeter values and their sum are null. Supply section with offset in mm and one axis or assembled planar face. Explicit sections use all active bodies by default. Omit section only in direct calls for the visible cut. Use bodyIDs to restrict either scope. The sum counts each body independently.",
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
            return ["minimum": value.minimum, "maximum": value.maximum, "polar": value.polar,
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
            guard first.kind == .edge || first.kind == .face else { throw MCPFailure("Choose a circular rim or cylindrical face.") }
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
