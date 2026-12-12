import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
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
