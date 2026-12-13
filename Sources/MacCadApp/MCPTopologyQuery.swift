import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private enum TopologyKind: String, CaseIterable, Decodable {
        case face, edge, vertex

        var measurement: GeometryService.Measurement {
            switch self {
            case .face: .area
            case .edge: .length
            case .vertex: .vertex
            }
        }
    }

    private enum TopologySpace: String, CaseIterable, Decodable {
        case assembled, authored
    }

    private struct TopologyFilter {
        var curve: String?
        var radius: Double?
        var surface: String?
        var extrusionCap: String?
        var proximity: (point: SIMD3<Double>, tolerance: Double)?

        init(_ args: Arguments, for kind: TopologyKind) throws {
            curve = try args.optional("curve")
            radius = try args.optional("radiusMM")
            surface = try args.optional("surface")
            extrusionCap = try args.optional("extrusionCap")
            guard curve == nil || kind == .edge else { throw MCPFailure("Curve filters require kind edge.") }
            if let radius {
                guard kind == .edge, curve == nil || curve == "circle", radius.isFinite, radius > 0 else {
                    throw MCPFailure("Use a positive radiusMM for circular edges only.")
                }
                curve = "circle"
            }
            guard (surface == nil && extrusionCap == nil) || kind == .face else {
                throw MCPFailure("Surface and extrusionCap filters require kind face.")
            }
            let point: [Double]? = try args.optional("nearPointMM")
            let tolerance: Double? = try args.optional("withinMM")
            if point == nil, tolerance == nil { return }
            guard let point, point.count == 3, point.allSatisfy(\.isFinite),
                  let tolerance, tolerance.isFinite, tolerance > 0 else {
                throw MCPFailure("Enter three finite nearPointMM coordinates and a positive withinMM tolerance together.")
            }
            proximity = (SIMD3(point[0], point[1], point[2]), tolerance)
        }
    }

    static var topologyTool: Tool {
        let filter = modelingObject([
            "curve": choice(["line", "circle", "spline", "other"]), "radiusMM": number,
            "surface": choice(["plane", "cylinder", "cone", "torus", "sphere", "freeform", "other"]), "extrusionCap": choice(["start", "end"]),
            "nearPointMM": ["type": "array", "items": number, "minItems": 3, "maxItems": 3], "withinMM": number
        ], requiring: [])
        return tool("get_topology", "Read persistent B-rep face, edge, or vertex references from an active body. Use beforeFeatureID for historical stock in authored space. Filter by geometry type, circular edge radiusMM (±0.000001 mm), extrusion cap, or proximity to the exact edge or face centroid or vertex position in the selected coordinate space. Use expectedCount to require the full filtered count before pagination.",
                    ["body": string, "featureID": string, "beforeFeatureID": string, "kind": choice(TopologyKind.allCases.map(\.rawValue)),
                     "space": choice(TopologySpace.allCases.map(\.rawValue)), "filter": filter, "expectedCount": integer,
                     "offset": integer, "limit": ["type": "integer", "minimum": 1, "maximum": 500]],
                    requiring: ["body", "kind"], readOnly: true)
    }

    func topology(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let id: CADID = try args.required("body")
        let anchor: CADID? = try args.optional("beforeFeatureID")
        let space: TopologySpace = try args.optional("space") ?? (anchor == nil ? .assembled : .authored)
        let body: EvaluatedBody
        if let anchor {
            guard space == .authored, part.package.manifest.features.contains(where: { $0.id == anchor }),
                  let stock = part.bodies(before: anchor).first(where: { $0.id == id }) else {
                throw MCPFailure("Choose authored stock available immediately before the requested feature.")
            }
            body = stock
        } else {
            body = try activeBody(id, in: part, authored: space == .authored)
        }
        let producer: CADID? = try args.optional("featureID")
        guard producer == nil || producer == body.version.featureId else {
            throw MCPFailure("The requested feature version does not match this body at the chosen point in history.")
        }
        let kind: TopologyKind = try args.required("kind")
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 100
        guard offset >= 0, (1...500).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit from 1 to 500.") }
        let expected: Int? = try args.optional("expectedCount")
        let filterArgs = args.values["filter"] == nil ? [:] : try args.object("filter")
        let filter = try TopologyFilter(Arguments(values: filterArgs), for: kind)

        let mesh = body.scene.mesh
        let references = try refs(kind.rawValue, of: mesh)
        let edges = kind == .edge ? Dictionary(mesh.edges.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        let circles = kind == .edge ? Dictionary(mesh.circularEdges.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first }) : [:]
        // Shell openings use authored keys. A placed solid publishes its own keys for the same faces.
        let authoredCaps = kind == .face ? part.shellOpenings(for: body.version) : (start: nil, end: nil)
        let caps = (start: authoredCaps.start.map(mesh.preferredFaceReference),
                    end: authoredCaps.end.map(mesh.preferredFaceReference))
        let bodyID = body.id.description, featureID = body.version.featureId.description
        var count = 0
        var pageReferences: [String] = [], items: [Object] = []
        for (ordinal, reference) in references.sorted(by: { $0.key < $1.key }) {
            let curve = edges[ordinal].map { edge in
                edge.isStraight ? "line" : edge.isCircular ? "circle" : edge.isSpline ? "spline" : "other"
            }
            let surface: String? = kind == .face ? topologySurface(ordinal, on: mesh) : nil
            let cap = reference == caps.end ? "end" : reference == caps.start ? "start" : nil
            guard filter.curve == nil || filter.curve == curve,
                  filter.surface == nil || filter.surface == surface,
                  filter.extrusionCap == nil || filter.extrusionCap == cap else { continue }
            if let radius = filter.radius {
                guard let circle = circles[ordinal], abs(circle.radius - radius) <= 1e-6 else { continue }
            }

            var proximityMatch: (point: SIMD3<Double>, distance: Double)?
            if let proximity = filter.proximity {
                try Task.checkCancellation()
                let (_, point) = try await geometry.measure(body.scene.solid, key: reference, kind: kind.measurement)
                let delta = point - proximity.point
                let distance = hypot(hypot(delta.x, delta.y), delta.z)
                guard distance <= proximity.tolerance else { continue }
                proximityMatch = (point, distance)
            }
            defer { count += 1 }
            guard count >= offset, items.count < limit else { continue }
            var entry: Object = ["ordinal": ordinal, "reference": reference,
                                 "selector": ["body": bodyID, "featureID": featureID, "reference": reference]]
            if let surface { entry["surface"] = surface }
            if let cap { entry["extrusionCap"] = cap }
            if let curve { entry["curve"] = curve }
            if let circle = circles[ordinal] {
                let center = mesh.worldPoint(circle.center)
                entry["normal"] = vector(circle.normal)
                entry["radiusMM"] = circle.radius
                entry["centerMM"] = [center.x, center.y, center.z]
            }
            if let match = proximityMatch {
                entry["pointMM"] = [match.point.x, match.point.y, match.point.z]
                entry["distanceToPointMM"] = match.distance
            }
            pageReferences.append(reference)
            items.append(entry)
        }
        if let expected, count != expected {
            throw MCPFailure("Expected \(expected) matching topology references, but found \(count). Refine the filter.")
        }
        return ["body": bodyID, "featureID": featureID, "kind": kind.rawValue, "space": space.rawValue,
                "total": count, "offset": offset, "references": pageReferences, "items": items]
    }

    private func topologySurface(_ ordinal: UInt32, on mesh: DisplayMesh) -> String {
        if mesh.planarFaceKeys.contains(ordinal) { return "plane" }
        if mesh.cylindricalFaceKeys.contains(ordinal) { return "cylinder" }
        if mesh.conicalFaceKeys.contains(ordinal) { return "cone" }
        if mesh.toroidalFaceKeys.contains(ordinal) { return "torus" }
        if mesh.sphericalFaceKeys.contains(ordinal) { return "sphere" }
        if mesh.freeformFaceKeys.contains(ordinal) { return "freeform" }
        return "other"
    }
}
