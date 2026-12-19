import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private enum TopologyKind: String, CaseIterable, Decodable {
        case face, edge, vertex
        var measurement: GeometryService.Measurement {
            switch self { case .face: .area; case .edge: .length; case .vertex: .vertex }
        }
    }
    private enum TopologySpace: String, CaseIterable, Decodable { case assembled, authored }

    private struct TopologyFilter {
        var curve, surface, extrusionCap: String?; var radius: Double?; var proximity: (point: SIMD3<Double>, tolerance: Double)?

        init(_ args: Arguments, for kind: TopologyKind) throws {
            curve = try args.optional("curve"); radius = try args.optional("radiusMM")
            surface = try args.optional("surface"); extrusionCap = try args.optional("extrusionCap")
            guard curve == nil || kind == .edge else { throw MCPFailure("Curve filters require kind edge.") }
            if let radius {
                guard kind == .edge, curve == nil || curve == "circle", radius.isFinite, radius > 0 else {
                    throw MCPFailure("Use a positive radiusMM for circular edges only.")
                }
                curve = "circle"
            }
            guard (surface == nil && extrusionCap == nil) || kind == .face else { throw MCPFailure("Surface and extrusionCap filters require kind face.") }
            let point: [Double]? = try args.optional("nearPointMM"), tolerance: Double? = try args.optional("withinMM")
            if point == nil, tolerance == nil { return }
            guard let point, point.count == 3, point.allSatisfy(\.isFinite), let tolerance, tolerance.isFinite, tolerance > 0 else {
                throw MCPFailure("Enter three finite nearPointMM coordinates and a positive withinMM tolerance together.")
            }
            proximity = (SIMD3(point[0], point[1], point[2]), tolerance)
        }
    }

    static var topologyTool: Tool {
        let filter = modelingObject([
            "curve": choice(["line", "circle", "spline", "other"]), "radiusMM": number,
            "surface": choice(["plane", "cylinder", "cone", "torus", "sphere", "freeform", "other"]),
            "extrusionCap": choice(["start", "end"]), "nearPointMM": xyz, "withinMM": number
        ], requiring: [])
        return tool("get_topology", "Read persistent B-rep face, edge, or vertex references from an active body. Use beforeFeatureID for historical stock in authored space. Filter by geometry type, circular edge radiusMM (±0.000001 mm), extrusion cap, or proximity to the exact edge or face centroid or vertex position in the selected coordinate space. Use expectedCount to require the full filtered count before pagination.",
                    ["body": string, "featureID": string, "beforeFeatureID": string, "kind": choice(TopologyKind.self),
                     "space": choice(TopologySpace.self), "filter": filter, "expectedCount": integer,
                     "offset": integer, "limit": intRange(1...500)], requiring: ["body", "kind"], readOnly: true)
    }

    func topology(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let id: CADID = try args.required("body"), anchor: CADID? = try args.optional("beforeFeatureID")
        let space: TopologySpace = try args.optional("space") ?? (anchor == nil ? .assembled : .authored)
        let body: EvaluatedBody
        if let anchor {
            guard space == .authored, part.package.manifest.features.contains(where: { $0.id == anchor }),
                  let stock = part.bodies(before: anchor).first(where: { $0.id == id }) else {
                throw MCPFailure("Choose authored stock available immediately before the requested feature.")
            }
            body = stock
        } else { body = try activeBody(id, in: part, authored: space == .authored) }
        let producer: CADID? = try args.optional("featureID")
        guard producer == nil || producer == body.version.featureId else {
            throw MCPFailure("The requested feature version does not match this body at the chosen point in history.")
        }
        let kind: TopologyKind = try args.required("kind")
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 100
        guard offset >= 0, (1...500).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit from 1 to 500.") }
        let expected: Int? = try args.optional("expectedCount")
        let filter = try TopologyFilter(args.has("filter") ? args.sub("filter") : .init(values: [:]), for: kind)
        let mesh = body.scene.mesh, references = try refs(kind.rawValue, of: mesh)
        let edges = kind == .edge ? Dictionary(mesh.edges.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }) : [:]
        let circles = kind == .edge ? Dictionary(mesh.circularEdges.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }) : [:]
        // Shell openings use authored keys. A placed solid publishes its own keys for the same faces.
        let authoredCaps = kind == .face ? part.shellOpenings(for: body.version) : (start: nil, end: nil)
        let caps = (start: authoredCaps.start.map(mesh.preferredFaceReference), end: authoredCaps.end.map(mesh.preferredFaceReference))
        let bodyID = body.id.description, featureID = body.version.featureId.description
        let surfaces = [(mesh.planarFaceKeys, "plane"), (mesh.cylindricalFaceKeys, "cylinder"), (mesh.conicalFaceKeys, "cone"),
                        (mesh.toroidalFaceKeys, "torus"), (mesh.sphericalFaceKeys, "sphere"), (mesh.freeformFaceKeys, "freeform")]
        var count = 0, pageReferences: [String] = [], items: [Object] = []
        for (ordinal, reference) in references.sorted(by: { $0.key < $1.key }) {
            let curve = edges[ordinal].map { $0.isStraight ? "line" : $0.isCircular ? "circle" : $0.isSpline ? "spline" : "other" }
            let surface: String? = kind == .face ? (surfaces.first { $0.0.contains(ordinal) }?.1 ?? "other") : nil
            let cap = reference == caps.end ? "end" : reference == caps.start ? "start" : nil
            guard filter.curve == nil || filter.curve == curve, filter.surface == nil || filter.surface == surface,
                  filter.extrusionCap == nil || filter.extrusionCap == cap else { continue }
            if let radius = filter.radius { guard let circle = circles[ordinal], abs(circle.radius - radius) <= 1e-6 else { continue } }
            var proximityMatch: (point: SIMD3<Double>, distance: Double)?
            if let proximity = filter.proximity {
                try Task.checkCancellation()
                let (_, point) = try await geometry.measure(body.scene.solid, key: reference, kind: kind.measurement)
                let d = point - proximity.point, distance = hypot(hypot(d.x, d.y), d.z)
                guard distance <= proximity.tolerance else { continue }
                proximityMatch = (point, distance)
            }
            defer { count += 1 }
            guard count >= offset, items.count < limit else { continue }
            var entry: Object = ["ordinal": ordinal, "reference": reference,
                                 "selector": ["body": bodyID, "featureID": featureID, "reference": reference]]
            entry["surface"] = surface; entry["extrusionCap"] = cap; entry["curve"] = curve
            if let circle = circles[ordinal] {
                entry["normal"] = vector(circle.normal); entry["radiusMM"] = circle.radius; entry["centerMM"] = vector(mesh.worldPoint(circle.center))
            }
            if let match = proximityMatch { entry["pointMM"] = vector(match.point); entry["distanceToPointMM"] = match.distance }
            pageReferences.append(reference); items.append(entry)
        }
        if let expected, count != expected {
            throw MCPFailure("Expected \(expected) matching topology references, but found \(count). Refine the filter.")
        }
        return ["body": bodyID, "featureID": featureID, "kind": kind.rawValue, "space": space.rawValue,
                "total": count, "offset": offset, "references": pageReferences, "items": items]
    }
}

extension MacCadMCP {
    static var recognitionTool: Tool {
        tool("recognize_features", "Find analytic machining candidates in one active body in authored coordinates. Family groups equal radius, extent, angle and axis direction. Depth is axial span or adjacent wall rise. Use selector as edit_face support where available. These are geometric hypotheses, not recovered design history.",
             ["body": string, "kind": choice(GeometryService.RecognizedFace.Kind.allCases.map(\.rawValue)),
              "offset": integer, "limit": intRange(1...500)], requiring: ["body"], readOnly: true)
    }

    func recognizeFeatures(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let body = try activeBody(args.required("body"), in: part, authored: true)
        let kind: String? = try args.optional("kind")
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 100
        guard offset >= 0, (1...500).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a limit from 1 to 500.") }
        let faces = try await geometry.recognizeFeatures(in: body.scene).filter { kind == nil || $0.kind.rawValue == kind }
        let counts = Dictionary(grouping: faces, by: \.family).mapValues(\.count)
        let items = faces.dropFirst(offset).prefix(limit).map { f -> Object in
            var item: Object = ["kind": f.kind.rawValue, "ordinal": f.id, "family": f.family, "familyCount": counts[f.family] ?? 1,
                                "centerMM": [f.center.x,f.center.y,f.center.z], "axis": [f.axis.x,f.axis.y,f.axis.z]]
            if f.depth > 0 { item["depthMM"] = f.depth }
            if f.radius > 0 { item["radiusMM"] = f.radius }
            if f.angle > 0 { item["halfAngleDegrees"] = f.angle }
            if let ref = f.reference {
                item["selector"] = ["body": body.id.description, "featureID": body.version.featureId.description, "reference": ref]
            }
            return item
        }
        return ["revision": part.package.manifest.revision, "count": faces.count, "offset": offset, "items": items]
    }
}
