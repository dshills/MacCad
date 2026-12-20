import CoreGraphics
import CryptoKit
import CoreText
import Foundation
import MacCadCore
import MacCadSketch
import simd

/// A snapshot of the assembled pose. Never use viewport meshes or temporary exploded offsets.
struct AssemblyDrawing: Sendable {
    typealias Settings = AssemblyDrawingSettings
    typealias View = ShopDrawingSheet.View
    struct Item: Sendable {
        let id: CADID
        let name: String
        let center: SIMD3<Double>
        let size: SIMD3<Double>
        let cut: DisplayMesh?
        var second: DisplayMesh?
        var intersects: Bool { cut != nil || second != nil }
    }

    // Drawing presets intentionally omit identities, title, number, stations and revision history.
    struct Template: Codable, Equatable, Sendable {
        var organization, drawnBy, checkedBy: String
        var quality: Settings.Quality
        var projection: Settings.Projection
        var hiddenEdges: Bool
        var offsets: [String: Double]
        init(_ layout: Settings) {
            organization = layout.organization
            drawnBy = layout.drawnBy
            checkedBy = layout.checkedBy
            quality = layout.quality ?? .sampled
            projection = layout.projection ?? .thirdAngle
            hiddenEdges = layout.hiddenEdges ?? false
            offsets = layout.offsets
        }
        func applied(to layout: Settings) throws -> Settings {
            var result = layout
            result.organization = organization; result.drawnBy = drawnBy; result.checkedBy = checkedBy
            result.quality = quality; result.projection = projection; result.hiddenEdges = hiddenEdges
            result.offsets = offsets
            try result.validate()
            return result
        }
    }

    // Cheap review cues, never used for modeling or release checks. Sample posed
    // edge vertices to catch edits such as a hole moving without a volume change.
    let snapshot: Settings.Baseline
    static func snapshot(_ part: PartEvaluation) -> Settings.Baseline {
        var hashes = [String: String]()
        for body in part.visibleAssembledBodies {
            let p = body.scene.properties, mesh = body.scene.mesh
            var samples = [p.volume, Double(mesh.edges.count), Double(mesh.edgePoints.count)]
            func append(_ point: SIMD3<Double>) {
                samples.append(point.x); samples.append(point.y); samples.append(point.z)
            }
            append(p.minimum); append(p.maximum)
            for i in stride(from: 0, to: mesh.edgePoints.count, by: max(1, mesh.edgePoints.count / 64)) {
                append(mesh.worldPoint(mesh.edgePoints[i]))
            }
            let bytes: [Double] = samples.map { ($0 * 1_000_000).rounded() + 0.0 }
            let digest = bytes.withUnsafeBytes { SHA256.hash(data: Data($0)) }
            let alphabet = Array("0123456789abcdef".utf8)
            hashes[body.id.description] = String(decoding: digest.flatMap { [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]] }, as: UTF8.self)
        }
        return .init(revision: part.package.manifest.revision, signatures: hashes)
    }

    func changes(from baseline: Settings.Baseline) -> (changed: [CADID], removed: [String]) {
        let changed = items.map(\.id).filter { id in
            snapshot.signatures[id.description] != baseline.signatures[id.description]
        }
        let removed = baseline.signatures.keys.filter { snapshot.signatures[$0] == nil }.sorted()
        return (changed, removed)
    }

    let evaluationID: UUID
    let origin: SIMD3<Double>
    let size: SIMD3<Double>
    struct Plane: Equatable, Sendable {
        let axis: ShopDrawingSettings.SectionAxis
        let fraction: Double
        let stationMM: Double?
        let jog: Settings.Jog?
        let alignment: Settings.Alignment?
        var radial: SIMD3<Double> {
            let radians = (alignment?.angleDegrees ?? 0) * Double.pi / 180
            return SIMD3(cos(radians), sin(radians), 0)
        }
        var splitAxis: Int { axis == .y ? 0 : 1 }
        var straight: Plane { Plane(.init(id: "A", axis: axis, fraction: fraction, stationMM: stationMM)) }
        var offset: Plane? { jog.map { Plane(.init(id: "A", axis: axis, stationMM: $0.stationMM)) } }

        func resolvedFraction(origin: SIMD3<Double>, size: SIMD3<Double>) -> Double {
            guard let stationMM else { return fraction }
            return (stationMM - origin[axis.index]) / size[axis.index] + 0.5
        }

        init(_ section: Settings.Section) {
            axis = section.axis
            fraction = section.fraction
            stationMM = section.stationMM
            jog = section.jog
            alignment = section.alignment
        }

        var view: View { .section(axis: axis, reversed: false) }
    }

    struct Cut: Sendable {
        let plane: Plane
        let position: Double
        let items: [Item]
        var cutBodyIDs: [CADID] { items.compactMap { $0.intersects ? $0.id : nil } }

        static func aligned(_ plane: Plane, pivotX: Double, first: Cut, second: Cut) throws -> Cut {
            let pivot = SIMD3(pivotX, first.position, 0)
            let radial = plane.radial
            func trim(_ mesh: DisplayMesh?, direction: SIMD3<Double>) -> DisplayMesh? {
                guard let mesh else { return nil }
                return mesh.vertices.contains {
                    simd_dot(mesh.worldPoint($0.position) - pivot, direction) > 1e-7
                } ? mesh : nil
            }
            let items = zip(first.items, second.items).map { a, b in
                Item(id: a.id, name: a.name, center: a.center, size: a.size,
                     cut: trim(a.cut, direction: SIMD3(-1, 0, 0)), second: trim(b.cut, direction: radial))
            }
            guard items.contains(where: { $0.cut != nil }), items.contains(where: { $0.second != nil }) else {
                throw ShopDrawingError.message("Both legs of the aligned section must cut material.")
            }
            return Cut(plane: plane, position: first.position, items: items)
        }

        static func offset(_ plane: Plane, _ first: Cut, _ second: Cut) throws -> Cut {
            guard let jog = plane.jog, abs(first.position - second.position) > 1e-7 else {
                throw ShopDrawingError.message("Give the two halves of an offset section different stations.")
            }
            func trimmed(_ mesh: DisplayMesh?, lower: Bool) -> DisplayMesh? {
                guard let mesh else { return nil }
                let keep = mesh.vertices.contains {
                    let d = mesh.worldPoint($0.position)[plane.splitAxis] - jog.splitMM
                    return lower ? d < -1e-7 : d > 1e-7
                }
                return keep ? mesh : nil
            }
            let items = zip(first.items, second.items).map { a, b in
                Item(id: a.id, name: a.name, center: a.center, size: a.size,
                     cut: trimmed(a.cut, lower: true), second: trimmed(b.cut, lower: false))
            }
            return Cut(plane: plane, position: first.position, items: items)
        }
    }

    /// Store authored keys so a new assembled placement cannot detach the view.
    /// Only accept placed keys when the mesh proves a unique correspondence.
    static func authoredPlane(_ input: Settings.Auxiliary, in part: PartEvaluation) -> Settings.Auxiliary? {
        guard let version = part.active[input.bodyID], let mesh = part.versions[version]?.scene.mesh else { return nil }
        let key = mesh.preferredFaceReference(input.face)
        if mesh.hasPersistentPlanarFace(for: key) { return .init(bodyID: input.bodyID, face: key) }
        guard let placed = part.assembledBody(version)?.scene.mesh, placed.hasPersistentPlanarFace(for: input.face) else { return nil }
        let matches = mesh.persistentPlanarFaceOrdinals.compactMap { mesh.faceReferences[$0] }
            .filter { placed.preferredFaceReference($0) == input.face }
        guard matches.count == 1, let match = matches.first else { return nil }
        return .init(bodyID: input.bodyID, face: match)
    }

    struct Auxiliary: Sendable {
        let name: String
        let normal: SIMD3<Double>
        let centroid: SIMD3<Double>
        let outline: [Curve]
        let bounds: CGRect
        let context: [[SIMD2<Double>]]
        let locator: [[SIMD2<Double>]]
        static let roll = Double.pi / 7
        static let tilt = Double.pi / 3

        var span: SIMD2<Double> { .init(bounds.width, bounds.height) }

        // Keep edges independent. A trimmed face can include openings and its
        // edge list is not guaranteed to be in wire order.
        static func path(_ edges: [Curve]) -> CGPath {
            let path = CGMutablePath()
            func point(_ p: Point2) -> CGPoint { CGPoint(x: p.x, y: p.y) }
            for edge in edges {
                switch edge {
                case .point: continue
                case .line(let a, let b):
                    path.move(to: point(a))
                    path.addLine(to: point(b))
                case .circle(let p, let radius):
                    path.addEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
                case .arc(let p, let r, let start, let sweep):
                    path.move(to: point(p + Point2(cos(start), sin(start)) * r))
                    path.addRelativeArc(center: point(p), radius: r, startAngle: start, delta: sweep)
                case .spline(let a, let first, let second, let b):
                    path.move(to: point(a))
                    path.addCurve(to: point(b), control1: point(first), control2: point(second))
                }
            }
            return path
        }

        // CGPath converts arcs to cubics. Measure their extrema analytically so
        // the approximation used for drawing cannot change a printed dimension.
        static func extent(_ curves: [Curve]) -> CGRect {
            var result = CGRect.null
            for curve in curves {
                guard case .arc(let center, let radius, let start, let sweep) = curve else {
                    result = result.union(path([curve]).boundingBoxOfPath)
                    continue
                }
                let quarters = (0..<4).map { Double($0) * .pi / 2 }.filter {
                    Curve.positiveAngle(sweep > 0 ? $0 - start : start - $0) <= abs(sweep)
                }
                for angle in [start, start + sweep] + quarters {
                    let p = center + radius * Point2(cos(angle), sin(angle))
                    result = result.union(CGRect(x: p.x, y: p.y, width: 0, height: 0))
                }
            }
            return result
        }

        static func prepare(_ input: Settings.Auxiliary, part: PartEvaluation, geometry: GeometryService) async throws -> Self {
            guard let body = part.visibleBodies.first(where: { $0.id == input.bodyID }) else {
                throw ShopDrawingError.message("Show the referenced component or choose another face.")
            }
            let solid = body.scene.solid, mesh = body.scene.mesh
            let key = mesh.preferredFaceReference(input.face)
            guard mesh.hasPersistentPlanarFace(for: key) else {
                throw ShopDrawingError.message("The saved planar face is unavailable. Select a new face.")
            }
            // Resolve the key in the author's local topology. A joint can move
            // the assembly without changing that topology or its face IDs.
            let plane = try await geometry.planarFaceCentroid(of: key, on: solid)
            let axes = try SketchFrame.planar(origin: plane.centroid, normal: plane.normal, preserving: nil)
            // Keep the same origin as both 3D projections. A standard sketch
            // frame would anchor the boundary at the projected world origin.
            let frame = SketchFrame(origin: plane.centroid, xDirection: axes.xDirection, yDirection: axes.yDirection)
            let placement = part.placementFromComponentLocal(for: body.version)
            let normal = placement.rotation.act(frame.normal)
            let right = placement.rotation.act(frame.xDirection)
            let centroid = placement.point(plane.centroid)
            let edgeOrdinals = try await geometry.projectionBoundaryEdges(ofFace: key, on: solid)
            let edgeRefs: [(Int, UInt32, String)] = try edgeOrdinals.enumerated().map { idx, ordinal in
                guard let reference = mesh.edgeReferences[ordinal] else {
                    throw ShopDrawingError.message("Choose a face with identifiable boundary edges.")
                }
                return (idx, ordinal, reference)
            }
            let curves: [Curve] = try await withThrowingTaskGroup(of: (Int, Curve).self) { group in
                for (idx, ordinal, reference) in edgeRefs {
                    group.addTask {
                        try Task.checkCancellation()
                        let edge = try await geometry.projectionGeometry(ofEdge: reference, on: solid, meshOrdinal: ordinal)
                        return (idx, try SketchProjection.curve(edge, in: frame, coordinateSpace: .planarFace))
                    }
                }
                var ordered = Array<Curve?>(repeating: nil, count: edgeRefs.count)
                for try await (idx, curve) in group { ordered[idx] = curve }
                return ordered.compactMap { $0 }
            }
            let bounds = extent(curves)
            guard !bounds.isEmpty, bounds.width.isFinite, bounds.height.isFinite else {
                throw ShopDrawingError.message("Choose a face with a measurable boundary.")
            }
            guard let placed = part.assembledBody(body.version) else {
                throw ShopDrawingError.message("Restore the assembled component.")
            }
            let up = simd_cross(normal, right)
            let rolled = cos(roll) * right + sin(roll) * up
            let tilted = cos(tilt) * normal + sin(tilt) * simd_cross(normal, rolled)
            let assemblySolids = part.visibleAssembledBodies.map { ($0.scene.solid, SIMD3<Double>.zero) }
            async let contextTask = geometry.assemblyDrawingProjection(of: assemblySolids, origin: centroid, right: right, towardViewer: normal)
            async let locatorTask = geometry.assemblyDrawingProjection(of: [(placed.scene.solid, .zero)], origin: centroid, right: rolled, towardViewer: tilted)
            let context = try await contextTask
            guard !context.lines.isEmpty else { throw ShopDrawingError.message("Could not project the assembly.") }
            let locator = try await locatorTask
            guard !locator.lines.isEmpty else { throw ShopDrawingError.message("Could not project the component.") }
            let name = BodyDisplayNames(part.package.manifest.bodies).label(for: body.id)
            return Self(name: name, normal: normal, centroid: centroid, outline: curves, bounds: bounds, context: context.lines, locator: locator.lines)
        }
    }

    struct FaceDimension: Sendable {
        let names: [String]
        let distance: Double
        let outlines: [[SIMD2<Double>]]
        let witnesses: [SIMD2<Double>]

        static func prepare(_ pair: Settings.FacePair, part: PartEvaluation, geometry: GeometryService,
                            quality: Settings.Quality) async throws -> FaceDimension {
            var points = [SIMD3<Double>](), normals = [SIMD3<Double>]()
            var names = [String](), solids = [Solid]()
            let labels = BodyDisplayNames(part.package.manifest.bodies)
            for endpoint in [pair.first, pair.second] {
                guard let body = part.visibleBodies.first(where: { $0.id == endpoint.bodyID }),
                      let placed = part.assembledBody(body.version) else {
                    throw ShopDrawingError.message("Show both components or remove the face dimension.")
                }
                let mesh = body.scene.mesh, key = mesh.preferredFaceReference(endpoint.face)
                guard mesh.hasPersistentPlanarFace(for: key) else {
                    throw ShopDrawingError.message("A referenced plane has disappeared. Choose the faces again.")
                }
                let face = try await geometry.planarFaceCentroid(of: key, on: body.scene.solid)
                let placement = part.placementFromComponentLocal(for: body.version)
                normals.append(simd_normalize(placement.rotation.act(face.normal)))
                points.append(placement.point(face.centroid))
                solids.append(placed.scene.solid)
                names.append(labels.label(for: endpoint.bodyID))
            }
            guard simd_length(simd_cross(normals[0], normals[1])) < 1e-8 else {
                throw ShopDrawingError.message("Select two parallel planar faces in the assembled pose.")
            }
            let delta = points[1] - points[0]
            let right = simd_dot(delta, normals[0]) < 0 ? -normals[0] : normals[0]
            let distance = simd_dot(right, delta)
            let upHint = abs(right.z) < 0.9 ? SIMD3(0.0, 0, 1) : SIMD3(0.0, 1, 0)
            let toward = simd_normalize(simd_cross(right, upHint))
            let up = simd_cross(toward, right)
            let origin = (points[0] + points[1]) / 2
            let witnesses = points.map { point in SIMD2(simd_dot(point - origin, right), simd_dot(point - origin, up)) }
            let lines: [[SIMD2<Double>]]
            if quality == .exact {
                lines = try await geometry.exactAssemblyLines(of: solids, origin: origin, right: right, towardViewer: toward).lines
            } else {
                lines = try await geometry.assemblyDrawingProjection(of: solids.map { ($0, .zero) }, origin: origin,
                                                                      right: right, towardViewer: toward).lines
            }
            guard !lines.isEmpty else { throw ShopDrawingError.message("The two components could not be projected.") }
            return FaceDimension(names: names, distance: distance, outlines: lines, witnesses: witnesses)
        }
    }

    let dimensionInputs: [Settings.FacePair]
    let spacings: [FaceDimension?]
    let spacingIssues: [Int: String]
    let auxiliaryInput: Settings.Auxiliary?
    let auxiliary: Auxiliary?
    let auxiliaryIssue: String?

    let revision: UInt64
    let unit: LengthUnit
    let cuts: [Cut]
    let views: [View: [[SIMD2<Double>]]]
    let hidden: [View: [[SIMD2<Double>]]]
    let quality: Settings.Quality
    var items: [Item] { cuts[0].items }

    // Keep nearby section labels in station order. Each end of a jog has a
    // different station, so resolve the two margins independently.
    static func labelLanes(_ stations: [Double], limit: Double) -> [Double] {
        guard stations.count > 1 else { return stations }
        let order = stations.indices.sorted { stations[$0] == stations[$1] ? $0 < $1 : stations[$0] < stations[$1] }
        let pitch = min(14, 2 * limit / Double(order.count - 1))
        var result = stations, next = -limit
        for i in order {
            result[i] = max(next, stations[i])
            next = result[i] + pitch
        }
        next = limit
        for i in order.reversed() {
            result[i] = min(next, result[i])
            next = result[i] - pitch
        }
        return result
    }

    private struct CacheKey: Hashable, Sendable {
        let evaluationID: UUID
        let visibleIDs: [CADID]
        let quality: Settings.Quality
    }
    private struct CacheEntry: Sendable {
        var views: [View: [[SIMD2<Double>]]] = [:]
        var hidden: [View: [[SIMD2<Double>]]] = [:]
        var cuts: [PlaneKey: Cut] = [:]
        var spacings: [Settings.FacePair: FaceDimension] = [:]
        var auxiliaries: [Settings.Auxiliary: Auxiliary] = [:]
    }
    private struct PlaneKey: Hashable, Sendable {
        let axis: ShopDrawingSettings.SectionAxis
        let fraction: Double
        let stationMM: Double?
        let alignment: Settings.Alignment?
        init(_ p: Plane) {
            axis = p.axis; fraction = p.fraction; stationMM = p.stationMM; alignment = p.alignment
        }
    }
    private static let cache = BoundedCache<CacheKey, CacheEntry>(capacity: 6)

    static func prepare(for part: PartEvaluation, geometry: GeometryService, settings: Settings,
                        reusing previous: Self? = nil) async throws -> Self {
        try settings.validate()
        let manifest = part.package.manifest
        let bodies = part.visibleAssembledBodies
        guard let first = bodies.first else { throw ShopDrawingError.message("Show at least one solid to draw the assembly.") }
        if let issue = part.featureRebuildIssue { throw ShopDrawingError.message(issue) }
        guard part.assembly.diagnostics.isEmpty, part.assembly.fittedDiagnostics.isEmpty,
              part.assembly.screwDriveDiagnostics.isEmpty, bodies.count == part.visibleBodies.count,
              !bodies.contains(where: { part.upstreamFailures[$0.version]?.isEmpty == false }) else {
            throw ShopDrawingError.message("Resolve assembly and feature errors before drawing the assembled pose.")
        }
        let names = BodyDisplayNames(manifest.bodies)
        var low = first.scene.properties.minimum, high = first.scene.properties.maximum
        for body in bodies {
            low = simd_min(low, body.scene.properties.minimum)
            high = simd_max(high, body.scene.properties.maximum)
        }
        let size = high - low, origin = low + size / 2
        let visibleIDs = bodies.map(\.id)
        let quality = settings.quality ?? .sampled
        let cacheKey = CacheKey(evaluationID: part.evaluationID, visibleIDs: visibleIDs, quality: quality)
        var entry = cache.get(cacheKey) ?? CacheEntry()
        if let prior = previous, prior.evaluationID == part.evaluationID, prior.revision == manifest.revision,
           prior.items.map(\.id) == visibleIDs {
            if prior.quality == quality {
                for (v, lines) in prior.views where entry.views[v] == nil {
                    entry.views[v] = lines
                    entry.hidden[v] = prior.hidden[v]
                }
            }
            for cut in prior.cuts where cut.plane.jog == nil && cut.plane.alignment == nil && entry.cuts[PlaneKey(cut.plane)] == nil { entry.cuts[PlaneKey(cut.plane)] = cut }
            if let auxInput = prior.auxiliaryInput, let aux = prior.auxiliary { entry.auxiliaries[auxInput] = aux }
        }

        let requestedPlanes = settings.sections.map(Plane.init)
        var uncachedPlanes: [(Plane, SIMD3<Double>)] = []
        var seenMissing = Set<PlaneKey>()
        let planes = requestedPlanes.flatMap { [$0.straight, $0.alignment == nil ? $0.offset : $0].compactMap { $0 } }
        for plane in planes {
            let key = PlaneKey(plane)
            guard entry.cuts[key] == nil, seenMissing.insert(key).inserted else { continue }
            let normal = plane.view.towardViewer
            let index = plane.axis.index
            var point = origin + simd_abs(normal) * size * (plane.fraction - 0.5)
            if let station = plane.stationMM {
                guard (low[index]...high[index]).contains(station) else {
                    throw ShopDrawingError.message("The fixed section at \(station) mm is outside the assembly. Edit the station or switch to a percentage.")
                }
                point[index] = station
            }
            if let alignment = plane.alignment {
                guard alignment.pivotXMM > low.x, alignment.pivotXMM < high.x else {
                    throw ShopDrawingError.message("Place the aligned section pivot inside the assembly width.")
                }
                point.x = alignment.pivotXMM
            }
            uncachedPlanes.append((plane, point))
        }

        let missingViews = (View.orthographic + [.isometric]).filter { entry.views[$0] == nil }
        let solids = bodies.map { ($0.scene.solid, SIMD3<Double>.zero) }
        let cachedAux = settings.auxiliary.flatMap { entry.auxiliaries[$0] }
        let bodyInfos = bodies.map { (id: $0.id, name: names.label(for: $0.id), props: $0.scene.properties, solid: $0.scene.solid) }

        struct Projection: Sendable {
            let lines: [[SIMD2<Double>]]
            let hidden: [[SIMD2<Double>]]
        }
        async let viewsTask: [Projection] = {
            if quality == .exact {
                var views = [Projection]()
                for view in missingViews {
                    try Task.checkCancellation()
                    let result = try await geometry.exactAssemblyLines(of: solids.map(\.0), origin: origin,
                                                                       right: view.right, towardViewer: view.towardViewer)
                    views.append(Projection(lines: result.lines, hidden: result.hiddenLines))
                }
                return views
            }
            return try await geometry.assemblyDrawingProjections(of: solids, origin: origin, views: missingViews.map {
                ($0.right, $0.towardViewer)
            }).map { Projection(lines: $0.lines, hidden: []) }
        }()

        async let cutsTask: [PlaneKey: Cut] = withThrowingTaskGroup(of: (Int, Int, DisplayMesh?).self) { group in
            for (pIdx, (plane, point)) in uncachedPlanes.enumerated() {
                let normal = plane.alignment == nil ? plane.view.towardViewer : SIMD3(plane.radial.y, -plane.radial.x, 0)
                for (bIdx, info) in bodyInfos.enumerated() {
                    let center = (info.props.maximum + info.props.minimum) / 2
                    let half = (info.props.maximum - info.props.minimum) / 2
                    let intersects = abs(simd_dot(normal, center - point)) <= simd_dot(simd_abs(normal), half) + 1e-7
                    if intersects {
                        group.addTask {
                            try Task.checkCancellation()
                            let surface = try await geometry.section(of: info.solid, origin: point, normal: normal)
                            return (pIdx, bIdx, surface?.mesh)
                        }
                    }
                }
            }
            var meshes = Array(repeating: Array<DisplayMesh?>(repeating: nil, count: bodyInfos.count), count: uncachedPlanes.count)
            for try await (pIdx, bIdx, mesh) in group { meshes[pIdx][bIdx] = mesh }
            var built: [PlaneKey: Cut] = [:]
            for (pIdx, (plane, point)) in uncachedPlanes.enumerated() {
                let items = bodyInfos.enumerated().map { bIdx, info in
                    Item(id: info.id, name: info.name,
                         center: (info.props.minimum + info.props.maximum) / 2 - origin,
                         size: info.props.maximum - info.props.minimum, cut: meshes[pIdx][bIdx])
                }
                built[PlaneKey(plane)] = Cut(plane: plane, position: point[plane.axis.index], items: items)
            }
            return built
        }

        async let auxTask: (Auxiliary?, String?) = {
            guard let input = settings.auxiliary else { return (nil, nil) }
            if let cachedAux { return (cachedAux, nil) }
            do {
                return (try await Auxiliary.prepare(input, part: part, geometry: geometry), nil)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                return (nil, "Auxiliary view needs attention. \(error.localizedDescription)")
            }
        }()

        let newCuts = try await cutsTask
        for (k, v) in newCuts { entry.cuts[k] = v }
        let projections = try await viewsTask
        for (view, result) in zip(missingViews, projections) {
            guard !result.lines.isEmpty else { throw ShopDrawingError.message("Could not project the \(view.title) view.") }
            entry.views[view] = result.lines
            entry.hidden[view] = result.hidden
        }
        let (auxiliary, issue) = try await auxTask
        if let input = settings.auxiliary, let auxiliary { entry.auxiliaries[input] = auxiliary }
        let dimensionInputs = settings.faceDimensions ?? []
        var spacingIssues: [Int: String] = [:]
        let selected = Set(dimensionInputs)
        entry.spacings = entry.spacings.filter { selected.contains($0.key) }
        for (idx, pair) in dimensionInputs.enumerated() where entry.spacings[pair] == nil {
            try Task.checkCancellation()
            do {
                entry.spacings[pair] = try await FaceDimension.prepare(pair, part: part, geometry: geometry, quality: quality)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                try Task.checkCancellation()
                spacingIssues[idx] = "D\(idx + 1) needs attention. \(error.localizedDescription)"
            }
        }
        cache.set(cacheKey, value: entry)
        let cuts = try requestedPlanes.map { plane -> Cut in
            guard let first = entry.cuts[PlaneKey(plane.straight)] else { throw ShopDrawingError.message("Missing section.") }
            if let alignment = plane.alignment {
                guard let radial = entry.cuts[PlaneKey(plane)] else { throw ShopDrawingError.message("Missing angled plane.") }
                return try Cut.aligned(plane, pivotX: alignment.pivotXMM, first: first, second: radial)
            }
            guard let jog = plane.jog, let offset = plane.offset else { return first }
            let dim = plane.splitAxis
            guard jog.splitMM > low[dim], jog.splitMM < high[dim], let second = entry.cuts[PlaneKey(offset)] else {
                throw ShopDrawingError.message("Choose a section split inside the visible assembly.")
            }
            return try Cut.offset(plane, first, second)
        }
        return Self(snapshot: snapshot(part), evaluationID: part.evaluationID, origin: origin, size: size,
                    dimensionInputs: dimensionInputs, spacings: dimensionInputs.map { entry.spacings[$0] }, spacingIssues: spacingIssues,
                    auxiliaryInput: settings.auxiliary, auxiliary: auxiliary, auxiliaryIssue: issue,
                    revision: manifest.revision, unit: manifest.displayLengthUnit, cuts: cuts, views: entry.views, hidden: entry.hidden, quality: quality)
    }

    func render(_ layout: Settings, title: String, preview: Bool = false) throws -> ShopDrawingPDF {
        try layout.validate()
        guard (layout.quality ?? .sampled) == quality else {
            throw ShopDrawingError.message("Regenerate the drawing after changing visibility quality.")
        }
        guard (layout.faceDimensions ?? []) == dimensionInputs else {
            throw ShopDrawingError.message("Regenerate the drawing after changing face dimensions.")
        }
        guard layout.auxiliary == auxiliaryInput else {
            throw ShopDrawingError.message("Regenerate the drawing after changing the auxiliary face.")
        }
        guard layout.sections.map(Plane.init) == cuts.map(\.plane) else {
            throw ShopDrawingError.message("Regenerate the sections after moving a plane.")
        }
        let drawingTitle = layout.title.isEmpty ? title : layout.title
        let (data, issues) = try DrawingPDFPainter.makePDF(
            size: DrawingPDFPainter.a3Size, title: drawingTitle, errorMessage: "Unable to create the assembly PDF."
        ) { context, _ in
            try Paper(c: context, model: self, layout: layout, title: drawingTitle).draw()
        }
        if !preview, let first = issues.first { throw ShopDrawingError.message(first) }
        return ShopDrawingPDF(data: data, issues: issues)
    }
}

private extension AssemblyDrawing {
    struct Paper {
        static let mm = DrawingPDFPainter.mm
        let c: CGContext
        let model: AssemblyDrawing
        let layout: Settings
        let title: String
        let ink = CGColor(red: 0.065, green: 0.125, blue: 0.19, alpha: 1)
        let blue = CGColor(red: 0.01, green: 0.34, blue: 0.48, alpha: 1)
        let light = CGColor(gray: 0.78, alpha: 1)
        let pale = CGColor(red: 0.93, green: 0.96, blue: 0.97, alpha: 1)
        let white = DrawingPDFPainter.white

        func text(_ value: String, _ x: Double, _ y: Double, _ size: Double = 11, _ width: Double = 1050,
                  bold: Bool = false, color: CGColor? = nil, centered: Bool = false, dimensionSpan: Double? = nil) {
            DrawingPDFPainter.drawText(value, x: x, y: y, in: c, size: size, bold: bold, color: color ?? ink,
                                       maxWidth: width, centered: centered, uniformScale: true, dimensionSpan: dimensionSpan)
        }

        func line(_ x: Double, _ y: Double, _ u: Double, _ v: Double, _ color: CGColor, _ weight: Double = 0.7) {
            DrawingPDFPainter.strokeLines([CGPoint(x: x, y: y), CGPoint(x: u, y: v)], in: c, color: color, width: weight)
        }

        func box(_ rect: CGRect, _ color: CGColor) { DrawingPDFPainter.fill(rect, in: c, color: color) }

        func number(_ mm: Double) -> String {
            let value = mm / model.unit.multiplier
            // Carry micrometre resolution in metric units and tenths of a thou in inches.
            // Avoid turning a small nonzero dimension into a printed zero.
            let places: Int = switch model.unit {
            case .mm: 3
            case .cm, .inch: 4
            case .m: 6
            }
            let digits = abs(value) < pow(10.0, -Double(places)) && abs(mm) >= 0.000001 ? 9 : places
            let rounded = abs(mm) < 0.000001 ? 0 : value
            return rounded.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...digits)))
        }

        func fit(_ extent: SIMD2<Double>, _ width: Double, _ height: Double) -> Double {
            let limit = min(width / extent.x, height / extent.y) / Self.mm
            let power = pow(10.0, floor(log10(limit)))
            return ([8.0, 7.5, 6.0, 5.0, 4.0, 3.0, 2.5, 2.0, 1.5, 1.25, 1.0].first { $0 * power <= limit } ?? 1) * power * Self.mm
        }

        func ratio(_ scale: Double) -> String {
            let n = scale / Self.mm
            let value = (n < 1 ? 1 / n : n).formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
            return n < 1 ? "1:\(value)" : "\(value):1"
        }

        func draw() throws -> [String] {
            var issues = [String]()
            let sections = layout.sections
            let rows = 20
            let partsPages = (model.items.count + rows - 1) / rows
            let logPages = (layout.revisions.count + rows - 1) / rows
            let total = 1 + model.spacings.count + sections.count + sections.compactMap(\.detailBodyID).count + partsPages + logPages + (layout.auxiliary == nil ? 0 : 1)
            var index = 0
            func sheet(_ name: String, _ subtitle: String, _ scale: String, draw: () throws -> Void) throws {
                try DrawingPDFPainter.page(c) {
                    index += 1
                    frame(name, subtitle, scale, index, total)
                    try draw()
                }
            }
            var extent = SIMD2(max(model.size.x, model.size.y), max(model.size.y, model.size.z))
            for (section, cut) in zip(sections, model.cuts) where section.revolved == true {
                let station = abs(cut.position - model.origin[section.axis.index])
                switch section.axis {
                case .x: extent.x = max(extent.x, 2 * station + model.size.z)
                case .y: extent.y = max(extent.y, 2 * station + model.size.z)
                case .z: extent.y = max(extent.y, 2 * station + model.size.x)
                }
            }
            let scale = fit(extent, 416, 240)
            let angle = layout.projection == .firstAngle ? "FIRST ANGLE" : "THIRD ANGLE"
            let visibility = model.quality == .exact ? "EXACT HLR" : "SAMPLED"
            try sheet("General arrangement", "\(angle)    /    \(visibility)    /    \(model.items.count) VISIBLE COMPONENTS", ratio(scale)) {
                try overview(scale)
            }
            // Preserve numbering in a damaged preview and keep all unrelated sheets readable.
            func unavailable(_ name: String, _ reason: String) throws {
                try sheet(name, "PREVIEW ONLY    /    NEEDS ATTENTION", "—") {
                    text(reason, 595, 436, 17, 975, bold: true, color: blue, centered: true)
                }
            }
            for (section, cut) in zip(sections, model.cuts) {
                let plane = cut.plane.view
                let name = "Section \(section.label)"
                let detailName = "Detail \(section.detailID)"
                let count = cut.cutBodyIDs.count
                if count == 0 {
                    let reason = "\(name) misses the assembly. Move the cutting plane into a solid."
                    issues.append(reason)
                    try unavailable(name, reason)
                    if section.detailBodyID != nil { try unavailable(detailName, reason) }
                    continue
                }
                var note = "\(section.axis.planeLabel)    /    \(section.axis.rawValue.uppercased()) = \(number(cut.position)) \(model.unit.rawValue)"
                if let jog = section.jog {
                    let split = cut.plane.splitAxis == 0 ? "X" : "Y"
                    note += " → \(number(jog.stationMM))    /    SPLIT \(split) = \(number(jog.splitMM))"
                }
                if let turn = section.alignment {
                    let left = turn.pivotXMM - model.origin.x + model.size.x / 2
                    let pivot = SIMD3(turn.pivotXMM, cut.position, 0)
                    let radial = cut.plane.radial
                    var reach = 0.0
                    for mesh in cut.items.compactMap(\.second) {
                        for vertex in mesh.vertices {
                            reach = max(reach, simd_dot(mesh.worldPoint(vertex.position) - pivot, radial))
                        }
                    }
                    let scale = fit(SIMD2(left + reach, model.size.z), 956, 460)
                    let shift = (left - reach) / 2 - (turn.pivotXMM - model.origin.x)
                    let angle = turn.angleDegrees.formatted(.number.precision(.fractionLength(0...6)))
                    try sheet("\(name)   /   Aligned", "\(note)    /    PIVOT X = \(number(turn.pivotXMM))    /    \(angle)°", ratio(scale)) {
                        try drawCut(cut, section, scale, detail: nil, offset: shift * scale)
                        text("RIGHT LEG ROTATED INTO THE XZ PLANE    /    RADIAL DISTANCES PRESERVED",
                             46, 126, 11, 1090, bold: true, color: blue)
                    }
                    continue
                }
                if let span = section.breakRange {
                    let i = section.axis == .x ? 1 : 0
                    let axis = i == 0 ? "X" : "Y"
                    let keepWidth = model.size[i] - (span.upperMM - span.lowerMM)
                    let vertices = cut.items.compactMap(\.cut)
                    let left = vertices.contains { mesh in mesh.vertices.contains {
                        mesh.worldPoint($0.position)[i] < span.lowerMM - 1e-7
                    }}
                    let right = vertices.contains { mesh in mesh.vertices.contains {
                        mesh.worldPoint($0.position)[i] > span.upperMM + 1e-7
                    }}
                    guard left && right, keepWidth > 1e-6 else {
                        let reason = "\(name) needs visible cut material on both sides of the break."
                        issues.append(reason)
                        try unavailable(name, reason)
                        continue
                    }
                    // A tall boss wholly inside the omitted span must not force
                    // both retained ends down into a corner of the sheet.
                    let fullHeight = plane.extents(of: model.size).y
                    let baseScale = fit(SIMD2(keepWidth, fullHeight), 900, 460)
                    var low = Double.infinity, high = -Double.infinity
                    for item in cut.items where item.cut != nil {
                        let p = plane.project(item.center), half = plane.extents(of: item.size) / 2
                        let world = p.x + model.origin[i]
                        if world - half.x > span.lowerMM + 5 / baseScale,
                           world + half.x < span.upperMM - 5 / baseScale { continue }
                        low = min(low, p.y - half.y)
                        high = max(high, p.y + half.y)
                    }
                    guard low.isFinite, high > low else { throw ShopDrawingError.message("No measurable broken section.") }
                    let height = high - low
                    let scale = fit(SIMD2(keepWidth, height), 900, 460)
                    let delta = span.upperMM - span.lowerMM
                    guard delta * scale > 28 else {
                        let reason = "\(name) needs a wider omitted interval for the break symbols."
                        issues.append(reason)
                        try unavailable(name, reason)
                        continue
                    }
                    let description = "\(name)   /   Broken view"
                    try sheet(description, note, ratio(scale)) {
                        try drawBreak(cut, section, scale: scale, middle: (span.upperMM + span.lowerMM) / 2 - model.origin[i],
                                      removed: delta, height: height, centerY: (low + high) / 2)
                        text("OMITTED INTERVAL    /    \(axis) = \(number(span.lowerMM)) TO \(number(span.upperMM)) \(model.unit.rawValue.uppercased())    /    FULL COMPONENTS IN REGISTER",
                             46, 126, 11, 1090, bold: true, color: blue)
                    }
                    continue
                }
                let full = fit(plane.extents(of: model.size), 956, 460)
                let detail = cut.items.first { $0.id == section.detailBodyID && $0.intersects }
                let zoom = detail.map { fit(plane.extents(of: $0.size), 840, 426) } ?? 0
                try sheet(name, "\(note)    /    \(count) COMPONENTS CUT", ratio(full)) {
                    try drawCut(cut, section, full, detail: zoom > full ? detail : nil, detailSheet: index + 1)
                }
                guard section.detailBodyID != nil else { continue }
                guard let detail, zoom > full else {
                    let reason = detail == nil
                        ? "\(detailName) needs a visible component cut by \(section.label). Show it, change the cut or select another component."
                        : "Choose a smaller cut component to enlarge in \(detailName), or select None."
                    issues.append(reason)
                    try unavailable(detailName, reason)
                    continue
                }
                try sheet("\(detailName)   /   \(detail.name)", "FROM SECTION \(section.label)    /    \(note)", ratio(zoom)) {
                    try drawCut(cut, section, zoom, detail: detail)
                }
            }
            if let view = model.auxiliary {
                let scale = fit(view.span, 438, 365)
                try sheet("Auxiliary view   /   \(view.name)", "NORMAL TO FACE    /    \(model.unit.rawValue.uppercased())", "AS SHOWN") {
                    try drawAuxiliary(view, scale: scale)
                }
            } else if let reason = model.auxiliaryIssue {
                issues.append(reason)
                try unavailable("Auxiliary view", reason)
            }
            for (i, spacing) in model.spacings.enumerated() {
                let name = "Face spacing D\(i + 1)"
                if let spacing {
                    let bounds = DrawingPDFPainter.spanBounds(spacing.outlines)
                    let scale = fit(SIMD2(bounds.width, bounds.height), 892, 432)
                    try sheet(name, "PARALLEL PLANES    /    TWO COMPONENTS    /    \(visibility)", ratio(scale)) {
                        try drawSpacing(spacing, scale)
                    }
                } else {
                    let issue = model.spacingIssues[i] ?? "Choose the two faces again."
                    issues.append(issue)
                    try unavailable(name, issue)
                }
            }
            for start in stride(from: 0, to: model.items.count, by: rows) {
                try sheet("Component register", "ASSEMBLED ENVELOPES    /    \(model.unit.rawValue.uppercased())", "—") {
                    table(["ITEM", "COMPONENT", "SIZE X", "SIZE Y", "SIZE Z", "CENTER X", "CENTER Y", "CENTER Z", "SECTIONS"],
                          [45, 113, 408, 511, 614, 717, 830, 944, 1060],
                          model.items.indices.dropFirst(start).prefix(rows).map { i in
                        let item = model.items[i]
                        let center = item.center + model.origin
                        let letters = zip(sections, model.cuts).compactMap { $1.items[i].intersects ? $0.id : nil }
                        return [String(i + 1), item.name, number(item.size.x), number(item.size.y), number(item.size.z),
                                number(center.x), number(center.y), number(center.z),
                                letters.isEmpty ? "—" : letters.joined(separator: " ")]
                    })
                }
            }
            for start in stride(from: 0, to: layout.revisions.count, by: rows) {
                try sheet("Revision history", "DRAWING RECORD    /    OLDEST FIRST", "—") {
                    table(["REV", "DATE", "AUTHOR", "CHANGE"], [45, 145, 300, 530],
                          layout.revisions.dropFirst(start).prefix(rows).map { [$0.code, $0.date, $0.author, $0.change] })
                }
            }
            return issues
        }

        func frame(_ name: String, _ subtitle: String, _ scale: String, _ index: Int, _ total: Int) {
            c.setStrokeColor(ink)
            c.stroke(CGRect(x: 24, y: 24, width: 1142, height: 794), width: 1.1)
            box(CGRect(x: 24, y: 766, width: 9, height: 52), blue)
            text(name, 46, 784, 23, 590, bold: true)
            text(subtitle, 659, 787, 11, 488, bold: true, color: blue)
            line(24, 766, 1166, 766, ink)
            line(24, 102, 1166, 102, ink, 1.2)
            for x in [448.0, 665, 858, 1020] { line(x, 24, x, 102, ink) }
            line(448, 63, 1020, 63, light)
            text(layout.organization.isEmpty ? "ASSEMBLY DRAWING" : layout.organization, 40, 80, 11, 390, bold: true, color: blue)
            text(title, 40, 45, 20, 390, bold: true)
            func field(_ label: String, _ value: String, _ x: Double, _ y: Double, _ width: Double) {
                text(label, x, y + 16, 8, width, bold: true, color: blue)
                text(value.isEmpty ? "—" : value, x, y, 12, width, bold: true)
            }
            field("DRAWING NO.", layout.number, 460, 70, 192)
            field("REVISION", layout.revisions.last?.code ?? "—", 460, 31, 192)
            field("DRAWN BY", layout.drawnBy, 677, 70, 168)
            field("CHECKED BY", layout.checkedBy, 677, 31, 168)
            field("SCALE   /   A3", scale, 870, 70, 138)
            field("UNITS   /   MODEL REV.", "\(model.unit.rawValue)   /   \(model.revision)", 870, 31, 138)
            text("SHEET", 1036, 80, 10, bold: true, color: blue)
            text("\(index)  /  \(total)", 1036, 43, 22, 112, bold: true)
            text("DO NOT SCALE DRAWING     •     DIMENSIONS IN \(model.unit.rawValue.uppercased())", 25, 10, 8, bold: true)
            text("MACCAD     /     ASSEMBLY", 1035, 10, 8, bold: true)
        }

        func table(_ headers: [String], _ positions: [Double], _ rows: [[String]]) {
            box(CGRect(x: 40, y: 710, width: 1110, height: 33), ink)
            for (i, name) in headers.enumerated() { text(name, positions[i], 722, 11, bold: true, color: white) }
            for (row, values) in rows.enumerated() {
                let y = 681 - Double(row) * 29
                if row.isMultiple(of: 2) { box(CGRect(x: 40, y: y - 8, width: 1110, height: 29), pale) }
                for (i, value) in values.enumerated() {
                    let end = i + 1 == positions.count ? 1150 : positions[i + 1]
                    text(value, positions[i], y, 12, end - positions[i] - 12, bold: i == 1)
                }
            }
        }

        /// Draw in a local frame. Rotating the frame keeps vertical labels readable from the right.
        func dimension(_ id: Settings.Dimension, length: Double, scale: Double, x: Double, y: Double, vertical: Bool = false,
                       section: Settings.Section? = nil, paperOffset: Double? = nil) {
            c.saveGState()
            defer { c.restoreGState() }
            c.translateBy(x: x, y: y)
            if vertical { c.rotate(by: .pi / 2) }
            let d = -(34 + (paperOffset ?? (section?.offsets ?? layout.offsets)[id.rawValue] ?? 0) * Self.mm)
            let half = length * scale / 2
            let outside = half < 10
            for sign in [-1.0, 1] {
                let edge = half * sign
                line(edge, -3, edge, d - 5, blue)
                let tail = edge - sign * (outside ? -7 : 7)
                c.setFillColor(blue)
                c.addLines(between: [CGPoint(x: edge, y: d), CGPoint(x: tail, y: d - 1.6), CGPoint(x: tail, y: d + 1.6)])
                c.fillPath()
            }
            line(-half - (outside ? 14 : 0), d, half + (outside ? 14 : 0), d, blue)
            text(number(length), 0, d + 4, 12, 104, bold: true, color: blue, centered: true, dimensionSpan: 2 * half)
        }

        func drawSpacing(_ spacing: FaceDimension, _ scale: Double) throws {
            let bounds = DrawingPDFPainter.spanBounds(spacing.outlines)
            let x = 595.0 - bounds.midX * scale, y = 465.0 - bounds.midY * scale
            func point(_ p: SIMD2<Double>) -> CGPoint { .init(x: x + p.x * scale, y: y + p.y * scale) }
            try DrawingPDFPainter.strokeOutlines(spacing.outlines, in: c, color: ink, width: 1.0, transform: point)
            let base = 465.0 - bounds.height * scale / 2
            for w in spacing.witnesses {
                let p = point(w)
                line(p.x, p.y, p.x, base - 3, blue)
                c.setFillColor(blue)
                c.fillEllipse(in: CGRect(x: p.x - 2.3, y: p.y - 2.3, width: 4.6, height: 4.6))
            }
            if spacing.distance * scale > 0.5 {
                dimension(.width, length: spacing.distance, scale: scale, x: x, y: base, paperOffset: 0)
            }
            box(CGRect(x: 45, y: 119, width: 1100, height: 53), pale)
            text("PLANE SPACING", 60, 150, 10, 200, bold: true, color: blue)
            text("\(number(spacing.distance)) \(model.unit.rawValue)", 60, 129, 15, 203, bold: true)
            text("FROM", 283, 150, 10, 398, bold: true, color: blue)
            text(spacing.names[0], 283, 129, 13, 398, bold: true)
            text("TO", 713, 150, 10, 408, bold: true, color: blue)
            text(spacing.names[1], 713, 129, 13, 408, bold: true)
        }

        func drawAuxiliary(_ view: Auxiliary, scale: Double) throws {
            let path = Auxiliary.path(view.outline)
            func trace(x: Double, y: Double, factor: Double, color: CGColor, weight: Double, oblique: Bool = false) {
                c.saveGState()
                c.translateBy(x: x, y: y)
                c.scaleBy(x: factor, y: factor)
                if oblique {
                    c.scaleBy(x: 1, y: cos(Auxiliary.tilt))
                    c.rotate(by: -Auxiliary.roll)
                }
                c.setLineWidth(weight / factor)
                c.setStrokeColor(color)
                c.addPath(path)
                c.strokePath()
                c.restoreGState()
            }
            func position(_ lines: [[SIMD2<Double>]], label: String, top: Double, oblique: Bool) throws {
                let box = DrawingPDFPainter.spanBounds(lines)
                let fitted = fit(SIMD2(box.width, box.height), 440, 182)
                let s = oblique ? fitted : min(Self.mm, fitted)
                let center = SIMD2(294.0, top - 124) - SIMD2(box.midX, box.midY) * s
                text("\(label)    /    \(ratio(s))", 52, top, 11, 436, bold: true, color: blue)
                try DrawingPDFPainter.strokeOutlines(lines, in: c, color: ink, width: 0.85) {
                    CGPoint(x: center.x + s * $0.x, y: center.y + s * $0.y)
                }
                trace(x: center.x, y: center.y, factor: s, color: blue, weight: 2.1, oblique: oblique)
            }
            c.setLineCap(.round)
            c.setLineJoin(.round)
            line(554, 153, 554, 723, light)
            line(52, 492, 527, 492, light)
            try position(view.context, label: "ASSEMBLED POSITION", top: 723, oblique: false)
            try position(view.locator, label: "COMPONENT ORIENTATION", top: 466, oblique: true)
            text("TRUE SHAPE    /    \(ratio(scale))", 582, 723, 11, 490, bold: true, color: blue)
            let x = 836.0, y = 463.0
            trace(x: x - view.bounds.midX * scale, y: y - view.bounds.midY * scale, factor: scale, color: ink, weight: 1.4)
            dimension(.width, length: view.span.x, scale: scale, x: x, y: y - view.span.y * scale / 2)
            dimension(.height, length: view.span.y, scale: scale, x: x + view.span.x * scale / 2, y: y, vertical: true)
            box(CGRect(x: 48, y: 133, width: 482, height: 88), pale)
            text("FACE CENTER    /    \(model.unit.rawValue.uppercased())", 63, 197, 10, 450, bold: true, color: blue)
            let p = view.centroid
            text("X   \(number(p.x))        Y   \(number(p.y))        Z   \(number(p.z))", 63, 173, 13, 448, bold: true)
            text("Blue outline marks the selected face, including obscured edges.", 63, 149, 11, 448)
            text("VIEW NORMAL    /    X   Y   Z", 582, 178, 10, 470, bold: true, color: blue)
            let n = view.normal
            let components = [n.x, n.y, n.z].map { value in
                String(format: "%+.5f", locale: Locale(identifier: "en_US_POSIX"), abs(value) < 0.000005 ? 0 : value)
            }
            text(components.joined(separator: "       "), 582, 152, 13, 450, bold: true)
        }

        func cloud(_ rect: CGRect, color: CGColor) {
            let path = CGMutablePath()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            func edge(_ dx: Double, _ dy: Double) {
                let n = max(1, Int(ceil(hypot(dx, dy) / 13)))
                let x = dx / Double(n), y = dy / Double(n)
                for _ in 0..<n {
                    let p = path.currentPoint
                    path.addQuadCurve(to: CGPoint(x: p.x + x, y: p.y + y),
                                      control: CGPoint(x: p.x + x / 2 + y * 0.67, y: p.y + y / 2 - x * 0.67))
                }
            }
            edge(rect.width, 0); edge(0, rect.height)
            edge(-rect.width, 0); edge(0, -rect.height)
            c.setStrokeColor(color)
            c.setLineWidth(1.15)
            c.addPath(path)
            c.strokePath()
        }

        func overview(_ scale: Double) throws {
            var changed = Set<CADID>()
            let revisionInk = CGColor(red: 0.73, green: 0.18, blue: 0.09, alpha: 1)
            if let baseline = layout.cloudBaseline {
                let delta = model.changes(from: baseline)
                changed = Set(delta.changed)
                let caption = "SINCE MODEL \(baseline.revision)   /   \(changed.count) NEW OR CHANGED   /   \(delta.removed.count) HIDDEN OR REMOVED"
                text(caption, 595, 109, 9, 800, bold: true, color: revisionInk, centered: true)
            }
            line(45, 434, 1145, 434, light)
            line(595, 120, 595, 750, light)
            for view in View.orthographic + [.isometric] {
                try Task.checkCancellation()
                let first = layout.projection == .firstAngle
                let left = (view == .front || view == .top) != first
                let upper = (view == .top || view == .isometric) != first
                let x = left ? 294.0 : 856.0, y = upper ? 582.0 : 283.0
                let bounds = view.extents(of: model.size)
                var s = scale
                var center = SIMD2<Double>.zero
                if view == .isometric {
                    let b = DrawingPDFPainter.spanBounds(model.views[view] ?? [])
                    center = SIMD2(b.midX, b.midY)
                    s = min(450 / b.width, 269 / b.height)
                }
                let w = bounds.x * s / 2, h = bounds.y * s / 2
                let revolved = layout.sections.first { $0.revolved == true && view == ($0.axis == .z ? View.right : .top) }
                let caption = view.title.uppercased() + (revolved.map { "    /    REVOLVED " + $0.label } ?? "")
                text(caption, left ? 46 : 615, upper ? 740 : 410, 11, bold: true, color: blue)
                if layout.hiddenEdges == true, view != .isometric {
                    c.saveGState()
                    defer { c.restoreGState() }
                    c.setLineDash(phase: 0, lengths: [4, 2])
                    try DrawingPDFPainter.strokeOutlines(model.hidden[view] ?? [], in: c, color: ink, width: 0.47) {
                        CGPoint(x: x + s * $0.x, y: y + s * $0.y)
                    }
                }
                try DrawingPDFPainter.strokeOutlines(model.views[view] ?? [], in: c, color: ink, width: 0.95) {
                    CGPoint(x: x + s * ($0.x - center.x), y: y + s * ($0.y - center.y))
                }
                if view == .front {
                    dimension(.width, length: bounds.x, scale: s, x: x, y: y - h)
                    dimension(.height, length: bounds.y, scale: s, x: x + w, y: y, vertical: true)
                }
                if view == .right { dimension(.depth, length: bounds.x, scale: s, x: x, y: y - h) }
                if view != .isometric, !changed.isEmpty {
                    // Collapse overlapping envelopes so a moved subassembly remains legible.
                    var regions = [CGRect]()
                    for item in model.items where changed.contains(item.id) {
                        let p = view.project(item.center) * s, half = view.extents(of: item.size) * s / 2
                        var box = CGRect(x: x + p.x - half.x, y: y + p.y - half.y,
                                         width: 2 * half.x, height: 2 * half.y).insetBy(dx: -5, dy: -5)
                        while let i = regions.firstIndex(where: { $0.intersects(box) }) {
                            box = box.union(regions.remove(at: i))
                        }
                        regions.append(box)
                    }
                    for region in regions { cloud(region, color: revisionInk) }
                }
                // Rotate the true cross section through 90° around its cutting
                // line. Use the common scale, preserving the full cut on its sheet.
                for (section, cut) in zip(layout.sections, model.cuts)
                where section.revolved == true && view == (section.axis == .z ? View.right : .top) {
                    let delta = (cut.position - model.origin[section.axis.index]) * s
                    c.saveGState()
                    defer { c.restoreGState() }
                    switch section.axis {
                    case .x:
                        c.translateBy(x: x + delta, y: y)
                        c.rotate(by: .pi / 2)
                    case .y:
                        c.translateBy(x: x, y: y + delta)
                    case .z:
                        c.translateBy(x: x, y: y + delta)
                        c.rotate(by: -.pi / 2)
                    }
                    c.translateBy(x: -595, y: -436)
                    try drawCut(cut, section, s, detail: nil)
                }
                var labeled = [Plane]()
                for section in layout.sections where view == (section.axis == .z ? View.right : .top) {
                    let plane = Plane(section)
                    let fraction = plane.resolvedFraction(origin: model.origin, size: model.size)
                    guard !labeled.contains(plane) else { continue }
                    labeled.append(plane)
                    let letters = layout.sections.filter { Plane($0) == plane }.map(\.id).joined(separator: "/")
                    var planes = [Plane]()
                    for other in layout.sections where other.axis == section.axis {
                        let p = Plane(other)
                        if !planes.contains(p) { planes.append(p) }
                    }
                    let planeIndex = planes.firstIndex(of: plane) ?? 0
                    func labelShift(_ positive: Bool) -> Double {
                        let i = section.axis.index
                        let stations = planes.map { p -> Double in
                            let station = positive ? p.jog?.stationMM ?? p.stationMM : p.stationMM
                            let dist = station.map { $0 - model.origin[i] } ?? ((p.fraction - 0.5) * model.size[i])
                            return (section.axis == .x ? -dist : dist) * s
                        }
                        let lanes = AssemblyDrawing.labelLanes(stations, limit: section.axis == .x ? 214 : 125)
                        return lanes[planeIndex] - stations[planeIndex]
                    }
                    // The arrows point into the assembly in the section's viewing direction.
                    c.saveGState()
                    if section.axis == .x {
                        c.translateBy(x: x + (fraction - 0.5) * 2 * w, y: y)
                        c.rotate(by: .pi / 2)
                    } else {
                        c.translateBy(x: x, y: y + (fraction - 0.5) * 2 * h)
                    }
                    let radius = (section.axis == .x ? h : w) + 19
                    let dir = section.axis == .z ? -1.0 : 1.0
                    c.setLineDash(phase: 0, lengths: [12, 3, 2, 3])
                    var offset = 0.0
                    if let turn = plane.alignment {
                        let pivot = (turn.pivotXMM - model.origin.x) * s
                        let r = plane.radial, localY = (fraction - 0.5) * 2 * h
                        let dx = r.x >= 0 ? w - pivot : w + pivot
                        let dy = r.y >= 0 ? h - localY : h + localY
                        let run = min(dx / max(abs(r.x), 1e-9), dy / max(abs(r.y), 1e-9)) + 13
                        line(-radius, 0, pivot, 0, blue, 1.2)
                        line(pivot, 0, pivot + r.x * run, r.y * run, blue, 1.2)
                        c.setLineDash(phase: 0, lengths: [])
                        func arrow(_ end: Double) {
                            line(end, -15, end, 0, blue, 1.4)
                            for side in [-1.0, 1] { line(end + side * 3, -7, end, 0, blue, 1.4) }
                            text(letters, end, -27, 11, 41, bold: true, color: blue, centered: true)
                        }
                        arrow(-radius)
                        c.translateBy(x: pivot, y: 0)
                        c.rotate(by: turn.angleDegrees * .pi / 180)
                        arrow(run)
                        c.restoreGState()
                        continue
                    }
                    if let jog = plane.jog {
                        let split = (jog.splitMM - model.origin[plane.splitAxis]) * s
                        let axis = section.axis.index
                        offset = (jog.stationMM - model.origin[axis] - (fraction - 0.5) * model.size[axis]) * s
                        if section.axis == .x { offset = -offset }
                        line(-radius, 0, split, 0, blue, 1.2)
                        line(split, 0, split, offset, blue, 1.2)
                        line(split, offset, radius, offset, blue, 1.2)
                    } else {
                        line(-radius, 0, radius, 0, blue, 1.2)
                    }
                    c.setLineDash(phase: 0, lengths: [])
                    for sign in [-1.0, 1] {
                        if sign > 0 { c.translateBy(x: 0, y: offset) }
                        let a = sign * radius
                        line(a, -dir * 21, a, 0, blue, 1.4)
                        for side in [-1.0, 1] { line(a + side * 3, -dir * 7, a, 0, blue, 1.4) }
                        if planes.count > 1 {
                            let shift = labelShift(sign > 0)
                            if abs(shift) > 0.5 { line(a, 0, a + sign * 6, shift, blue) }
                            text(letters, a + sign * 11, shift - 3.5, 10, 13, bold: true, color: blue, centered: true)
                        } else {
                            text(letters, a, dir > 0 ? -34 : 25, 11, 48, bold: true, color: blue, centered: true)
                        }
                    }
                    c.restoreGState()
                }
            }
        }

        /// Clip the full cross section twice. Translation happens before
        /// projection, so break widths never compress the retained geometry.
        func drawBreak(_ cut: Cut, _ section: Settings.Section, scale: Double, middle: Double,
                       removed: Double, height: Double, centerY: Double) throws {
            let x = 595 + middle * scale
            let h = height * scale / 2 + 18
            for sign in [-1.0, 1.0] {
                let u = x + sign * 14, outside = sign < 0 ? 35.0 : 1155.0
                let path = CGMutablePath()
                path.move(to: CGPoint(x: u, y: 436 - h))
                path.addLine(to: CGPoint(x: u, y: 426))
                path.addLine(to: CGPoint(x: u - 5, y: 433))
                path.addLine(to: CGPoint(x: u + 5, y: 439))
                path.addLine(to: CGPoint(x: u, y: 446))
                path.addLine(to: CGPoint(x: u, y: 436 + h))
                let mask = CGMutablePath()
                mask.addPath(path)
                mask.addLine(to: CGPoint(x: outside, y: 436 + h))
                mask.addLine(to: CGPoint(x: outside, y: 436 - h))
                mask.closeSubpath()
                c.saveGState()
                c.addPath(mask)
                c.clip()
                do {
                    defer { c.restoreGState() }
                    try drawCut(cut, section, scale, detail: nil, offset: sign * (14 - removed * scale / 2), centerY: centerY)
                }
                c.setStrokeColor(blue)
                c.setLineWidth(1.1)
                c.addPath(path)
                c.strokePath()
            }
        }

        func drawCut(_ cut: Cut, _ section: Settings.Section, _ s: Double, detail: Item?, detailSheet: Int? = nil,
                     offset: Double = 0, centerY: Double = 0) throws {
            let enlarged = detailSheet == nil
            let plane = cut.plane.view
            let focus = enlarged ? plane.project(detail?.center ?? .zero) : .zero
            func point(_ uv: SIMD2<Double>) -> CGPoint {
                CGPoint(x: 595 + (uv.x - focus.x) * s + offset, y: 436 + (uv.y - focus.y - centerY) * s)
            }
            func boundary(_ item: Item) -> CGRect {
                let r = plane.extents(of: item.size) * s
                let p = point(plane.project(item.center))
                return CGRect(x: p.x - r.x / 2, y: p.y - r.y / 2, width: r.x, height: r.y)
            }
            // Use the same crop in model units on the section and its enlarged sheet.
            let margin = detail.map { plane.extents(of: $0.size).max() * 0.04 * s } ?? 0
            let clip = detail.map { boundary($0).insetBy(dx: -margin, dy: -margin) }
            c.saveGState()
            if enlarged, let clip { c.clip(to: clip) }
            for (i, item) in cut.items.enumerated() {
                try Task.checkCancellation()
                if enlarged, let clip, !clip.intersects(boundary(item)) { continue }
                let highlighted = item.id == detail?.id
                func drawMesh(_ mesh: DisplayMesh, lower: Bool) throws {
                    c.saveGState()
                    defer { c.restoreGState() }
                    if let splitMM = cut.plane.jog?.splitMM ?? cut.plane.alignment?.pivotXMM {
                        let axis = cut.plane.splitAxis
                        let split = (splitMM - model.origin[axis])
                        let vertical = section.axis != .z
                        let p = point(vertical ? SIMD2(split, 0) : SIMD2(0, split))
                        let canvas = CGRect(x: 24, y: 104, width: 1142, height: 660)
                        let d = vertical ? p.x - canvas.minX : p.y - canvas.minY
                        let maxD = vertical ? canvas.width : canvas.height
                        let parts = canvas.divided(atDistance: max(0, min(maxD, d)), from: vertical ? .minXEdge : .minYEdge)
                        c.clip(to: lower ? parts.slice : parts.remainder)
                    }
                    let path = CGMutablePath()
                    let radial = cut.plane.radial
                    func vertex(_ p: SIMD3<Double>) -> CGPoint {
                        let world = mesh.worldPoint(p)
                        if let turn = cut.plane.alignment, !lower {
                            let relative = world - SIMD3(turn.pivotXMM, cut.position, model.origin.z)
                            return point(SIMD2(turn.pivotXMM - model.origin.x + simd_dot(relative, radial), relative.z))
                        }
                        return point(plane.project(world - model.origin))
                    }
                    let vertices = mesh.vertices.map { vertex($0.position) }
                    for k in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                        if k % 3072 == 0 { try Task.checkCancellation() }
                        let a = vertices[Int(mesh.indices[k])], b = vertices[Int(mesh.indices[k + 1])], d = vertices[Int(mesh.indices[k + 2])]
                        path.move(to: a)
                        let ccw = (b.x - a.x) * (d.y - a.y) >= (b.y - a.y) * (d.x - a.x)
                        path.addLine(to: ccw ? b : d)
                        path.addLine(to: ccw ? d : b)
                        path.closeSubpath()
                    }
                    c.saveGState()
                    c.addPath(path)
                    c.clip()
                    let rect = c.boundingBoxOfClipPath.intersection(CGRect(x: 24, y: 104, width: 1142, height: 660))
                    if !rect.isNull {
                        box(rect, highlighted ? CGColor(red: 0.79, green: 0.91, blue: 0.94, alpha: 1) : pale)
                        let slope = i.isMultiple(of: 2) ? 1.0 : -1.0
                        let pitch = 6.0 + Double(i % 3) * 1.7
                        for t in stride(from: rect.minX - rect.height, through: rect.maxX + rect.height, by: pitch) {
                            line(t, rect.minY, t + slope * rect.height, rect.maxY, highlighted ? blue : ink, 0.46)
                        }
                    }
                    c.restoreGState()
                    c.setStrokeColor(highlighted ? blue : ink)
                    c.setLineWidth(1.05)
                    c.setLineJoin(.round)
                    for edge in mesh.edges {
                        mesh.forEachDisplaySegment(of: edge) { a, b in
                            c.move(to: vertex(a))
                            c.addLine(to: vertex(b))
                        }
                    }
                    c.strokePath()
                }
                if let mesh = item.cut { try drawMesh(mesh, lower: true) }
                if let mesh = item.second { try drawMesh(mesh, lower: false) }
            }
            c.restoreGState()
            if let detail, let clip {
                let rect = enlarged ? boundary(detail) : clip
                c.setLineDash(phase: 0, lengths: [6, 3])
                c.setStrokeColor(blue)
                c.stroke(rect, width: 1.2)
                c.setLineDash(phase: 0, lengths: [])
                if enlarged {
                    let bounds = plane.extents(of: detail.size)
                    dimension(.detailWidth, length: bounds.x, scale: s, x: rect.midX, y: clip.minY, section: section)
                    dimension(.detailHeight, length: bounds.y, scale: s, x: clip.maxX, y: rect.midY, vertical: true, section: section)
                    text("\(section.detailID)    /    DIMENSIONS REFER TO THE FULL COMPONENT ENVELOPE", 46, 128, 11, bold: true, color: blue)
                } else {
                    // Locate the selected envelope's center from the projected assembly minima.
                    let overall = plane.extents(of: model.size)
                    let fromMinimum = plane.project(detail.center) + overall / 2
                    let left = 595 - overall.x * s / 2, right = 595 + overall.x * s / 2
                    let bottom = 436 - overall.y * s / 2
                    c.setLineDash(phase: 0, lengths: [10, 3, 2, 3])
                    line(rect.midX, bottom, rect.midX, rect.maxY, blue)
                    line(rect.minX, rect.midY, right, rect.midY, blue)
                    c.setLineDash(phase: 0, lengths: [])
                    dimension(.positionX, length: fromMinimum.x, scale: s, x: (left + rect.midX) / 2, y: bottom, section: section)
                    dimension(.positionY, length: fromMinimum.y, scale: s, x: right, y: (bottom + rect.midY) / 2, vertical: true, section: section)
                    line(rect.midX, rect.maxY, rect.midX, 713, blue)
                    box(CGRect(x: rect.midX - 12, y: 713, width: 24, height: 24), blue)
                    text(section.detailID, rect.midX, 720, 13, bold: true, color: white, centered: true)
                    text("\(section.detailID)    /    \(detail.name)    •    ENVELOPE CENTER FROM ASSEMBLY MINIMA    /    SEE SHEET \(detailSheet ?? 0)", 46, 128, 11, 1060, bold: true, color: blue)
                }
            }
        }
    }
}
