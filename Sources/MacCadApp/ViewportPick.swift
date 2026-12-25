import CoreGraphics
import MacCadCore
import MacCadSketch
import simd

struct ViewportSketchPath {
    struct Reference: Hashable { let profile: CADID; let entity: CADID; let isAxis: Bool }
    let reference: Reference, spans: [[SIMD3<Double>]], hasCulledSpans: Bool, pointCenter: SIMD3<Double>?
    var isPoint: Bool { pointCenter != nil }
    init(reference: Reference, points: [SIMD3<Double>]) { self.init(reference: reference, spans: [points]) }
    init(reference: Reference, spans: [[SIMD3<Double>]], hasCulledSpans: Bool = false, pointCenter: SIMD3<Double>? = nil) {
        self.reference = reference; self.spans = spans; self.hasCulledSpans = hasCulledSpans; self.pointCenter = pointCenter
    }
}

struct BodyPatternGuide {
    let frame: SketchFrame; let center: Point2?; let showsOrigin: Bool; let showsAxes: Bool
    var rise: Double?
}

struct PathPatternGuide: Equatable, Sendable {
    let parameters: BodyPathPatternParameters, sketch: SketchDraft, frame: SketchFrame
    func points() throws -> [SIMD3<Double>] { try parameters.stationPoints(in: sketch).map { frame.world($0) } }
}

struct SketchPatternLayout: Equatable {
    let profile: CADID; let frame: SketchFrame; let entities: [SketchEntity]; let pattern: CutPattern
    var snapPoints: [Point2] = [], maximumVertices: Int? = nil

    func outlines(in projection: ViewportSketchProjection) -> [ViewportSketchPath] {
        let frames: [SketchFrame] = switch pattern {
        case .rectangular(let grid):
            (0..<grid.rows).flatMap { row in (0..<grid.columns).map { column in
                SketchFrame(origin: frame.world(grid.offset(row: row, column: column)),
                            xDirection: frame.xDirection, yDirection: frame.yDirection)
            } }
        case .circular(let pattern):
            (0..<pattern.count).map { index in
                if index == 0 { return frame }
                let angle = pattern.angle(at: index), pivot = frame.world(pattern.center)
                let x = cos(angle) * frame.xDirection + sin(angle) * frame.yDirection
                let y = cos(angle) * frame.yDirection - sin(angle) * frame.xDirection
                return SketchFrame(origin: pivot - pattern.center.x * x - pattern.center.y * y, xDirection: x, yDirection: y)
            }
        }
        var paths: [ViewportSketchPath] = [], vertexCount = 0
        for placement in frames {
            for entity in entities {
                let path = ViewportSketch(reference: .init(profile: profile, entity: entity.id, isAxis: entity.construction),
                                          curve: entity.curve, frame: placement).tessellated(in: projection)
                if let limit = maximumVertices {
                    vertexCount += path.spans.reduce(0) { $0 + $1.count }
                    if vertexCount > limit { return [] }
                }
                paths.append(path)
            }
        }
        if case .circular(let pattern) = pattern, let seed = entities.first {
            let halfWidth = Double(projection.camera.radius * projection.camera.scale) * 12 / max(1, min(projection.size.width, projection.size.height))
            let pivot = frame.world(pattern.center), x = halfWidth * frame.xDirection, y = halfWidth * frame.yDirection
            let ref = ViewportSketchPath.Reference(profile: profile, entity: seed.id, isAxis: false)
            paths.append(.init(reference: ref, spans: [[pivot - x, pivot + x], [pivot - y, pivot + y]]))
            for point in snapPoints {
                let w = frame.world(point), dx = x / 2, dy = y / 2
                paths.append(.init(reference: ref, points: [w - dx, w + dy, w + dx, w - dy, w - dx]))
            }
        }
        return paths
    }
}

struct ViewportSketch: Equatable {
    private struct SpanBuilder {
        var spans: [[SIMD3<Double>]] = [], hasCulledSpans = false
        mutating func append(from a: SIMD3<Double>, to b: SIMD3<Double>) {
            if let index = spans.indices.last, spans[index].last == a { spans[index].append(b) } else { spans.append([a, b]) }
        }
    }

    let reference: ViewportSketchPath.Reference; let curve: Curve; let frame: SketchFrame

    private var arc: (center: Point2, radius: Double, start: Double, sweep: Double)? {
        switch curve {
        case .point, .line, .spline: nil
        case .circle(let center, let radius): (center, radius, 0, 2 * .pi)
        case .arc(let center, let radius, let start, let sweep): (center, radius, start, sweep)
        }
    }

    var extentPoints: [SIMD3<Double>] { extentPoints(in: nil) }

    func extentPoints(in section: ViewportSection?) -> [SIMD3<Double>] {
        if case .spline = curve {
            let directions = (0..<3).map { Point2(frame.xDirection[$0], frame.yDirection[$0]) }
            let halfPlane = section.map { section -> (normal: Point2, offset: Double) in
                let eq = section.equation(relativeTo: frame.origin), n = SIMD3(eq.x, eq.y, eq.z)
                return (Point2(simd_dot(n, frame.xDirection), simd_dot(n, frame.yDirection)), -eq.w)
            }
            return curve.splineExtrema(along: directions, retainedBy: halfPlane)?.map(frame.world) ?? []
        }
        guard let arc else {
            let points = curve.points.map(frame.world)
            guard let section else { return points }
            return points.filter { section.retains($0, relativeTo: .zero) }
                + zip(points, points.dropFirst()).compactMap { section.intersection(from: $0, to: $1) }
        }
        func contains(_ angle: Double) -> Bool {
            Curve.positiveAngle(arc.sweep > 0 ? angle - arc.start : arc.start - angle) <= abs(arc.sweep)
        }
        func world(_ angle: Double) -> SIMD3<Double> { frame.world(arc.center + arc.radius * Point2(cos(angle), sin(angle))) }
        var angles = [arc.start, arc.start + arc.sweep]
        for axis in 0..<3 {
            let maxAngle = atan2(frame.yDirection[axis], frame.xDirection[axis])
            angles.append(contentsOf: [maxAngle, maxAngle + .pi].filter(contains))
        }
        let points = angles.map(world)
        guard let section else { return points }
        var retained = points.filter { section.retains($0, relativeTo: .zero) }
        let x = simd_dot(frame.xDirection, section.normal), y = simd_dot(frame.yDirection, section.normal)
        let amplitude = arc.radius * hypot(x, y), distance = section.offset - section.coordinate(of: frame.world(arc.center))
        if amplitude > 0, abs(distance) <= amplitude {
            let maxAngle = atan2(y, x), delta = acos(distance / amplitude)
            for angle in [maxAngle - delta, maxAngle + delta] where contains(angle) { retained.append(section.project(world(angle))) }
        }
        return retained
    }

    func tessellated(in projection: ViewportSketchProjection) -> ViewportSketchPath {
        if case .point(let point) = curve {
            let center = frame.world(point)
            return .init(reference: reference, spans: projection.pointMarker(at: center).map { [$0] } ?? [], pointCenter: center)
        }
        var builder = SpanBuilder()
        if case .spline(let start, let control1, let control2, let end) = curve {
            func subdivide(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>, depth: Int) {
                guard let error = projection.chordError(from: a, to: d, control1: b, control2: c) else { builder.hasCulledSpans = true; return }
                if error <= 0.25 || depth >= 18 { builder.append(from: a, to: d); return }
                let ab = (a + b) / 2, bc = (b + c) / 2, cd = (c + d) / 2
                let abc = (ab + bc) / 2, bcd = (bc + cd) / 2, mid = (abc + bcd) / 2
                subdivide(a, ab, abc, mid, depth: depth + 1); subdivide(mid, bcd, cd, d, depth: depth + 1)
            }
            subdivide(frame.world(start), frame.world(control1), frame.world(control2), frame.world(end), depth: 0)
            return .init(reference: reference, spans: builder.spans, hasCulledSpans: builder.hasCulledSpans)
        }
        guard let arc else { return .init(reference: reference, points: extentPoints) }
        let center = frame.world(arc.center)
        func world(_ angle: Double, radius: Double) -> SIMD3<Double> {
            center + radius * (cos(angle) * frame.xDirection + sin(angle) * frame.yDirection)
        }
        func appendArc(_ start: Double, _ end: Double, from a: SIMD3<Double>, to b: SIMD3<Double>, depth: Int) {
            let middle = (start + end) / 2
            guard let error = projection.chordError(from: a, to: b, control1: world(middle, radius: arc.radius / cos((end - start) / 2))) else {
                builder.hasCulledSpans = true; return
            }
            if error <= 0.25 || depth >= 18 || middle == start || middle == end { builder.append(from: a, to: b); return }
            let m = world(middle, radius: arc.radius)
            appendArc(start, middle, from: a, to: m, depth: depth + 1); appendArc(middle, end, from: m, to: b, depth: depth + 1)
        }
        let intervals = max(1, Int(ceil(abs(arc.sweep) / (.pi / 2))))
        let angles = (0...intervals).map { arc.start + arc.sweep * Double($0) / Double(intervals) }
        for (a, b) in zip(angles, angles.dropFirst()) { appendArc(a, b, from: world(a, radius: arc.radius), to: world(b, radius: arc.radius), depth: 0) }
        return .init(reference: reference, spans: builder.spans, hasCulledSpans: builder.hasCulledSpans)
    }
}

struct ViewportSketchProjection {
    let camera: Camera; let size: CGSize; let aspect: Float; let comparesBlueprint: Bool
    private let lenses: [simd_double4x4], markerTransform: simd_double4x4, halfSize: SIMD2<Double>, orthographicScale: Double?

    init(camera: Camera, size: CGSize, aspect: Float, comparesBlueprint: Bool, reusingOrthographicPaths: Bool = false) {
        self.camera = camera; self.size = size; self.aspect = aspect; self.comparesBlueprint = comparesBlueprint
        halfSize = SIMD2(Double(size.width), Double(size.height)) / 2
        orthographicScale = reusingOrthographicPaths && camera.perspectiveAmount == 0
            ? camera.orthographicPointsPerMillimeter(in: size, aspect: aspect) : nil
        var matrices = [camera.matrix(aspect: aspect, relativeTo: camera.center)]
        if comparesBlueprint && camera.perspectiveAmount != 0 {
            matrices.append(camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center))
        }
        let lenses = matrices.map(ViewportClip.preciseTransform)
        self.lenses = lenses; markerTransform = lenses[0].inverse
    }

    func pointMarker(at point: SIMD3<Double>) -> [SIMD3<Double>]? {
        let clip = lenses[0] * SIMD4(point - camera.center, 1)
        guard halfSize.x > 0, halfSize.y > 0, clip.w > 0, clip.z >= 0, clip.z <= clip.w else { return nil }
        let center = SIMD3(clip.x, clip.y, clip.z) / clip.w, r = 4.0
        var marker = [SIMD2(-r, 0), SIMD2(0, r), SIMD2(r, 0), SIMD2(0, -r)].map { d -> SIMD3<Double> in
            let delta = d / halfSize
            let world = markerTransform * SIMD4(center.x + delta.x, center.y + delta.y, center.z, 1)
            return camera.center + SIMD3(world.x, world.y, world.z) / world.w
        }
        marker.append(marker[0])
        return marker
    }

    /// Returns nil when no lens can display the control polygon.
    func chordError(from a: SIMD3<Double>, to b: SIMD3<Double>,
                    control1: SIMD3<Double>, control2: SIMD3<Double>? = nil) -> Double? {
        let margin = 1 + SIMD2(repeating: 8.25) / halfSize
        var maximum: Double?
        for lens in lenses {
            let p0 = lens * SIMD4(a - camera.center, 1), p1 = lens * SIMD4(b - camera.center, 1)
            let c1 = lens * SIMD4(control1 - camera.center, 1), c2 = control2.map { lens * SIMD4($0 - camera.center, 1) } ?? c1
            func all(_ p: (SIMD4<Double>) -> Bool) -> Bool { p(p0) && p(p1) && p(c1) && p(c2) }
            guard !all({ $0.z < 0 }), !all({ $0.z > $0.w }),
                  !all({ $0.x < -margin.x * $0.w }), !all({ $0.x > margin.x * $0.w }),
                  !all({ $0.y < -margin.y * $0.w }), !all({ $0.y > margin.y * $0.w }) else { continue }
            guard all({ $0.w > 0 }) else { return .infinity }
            if let orthographicScale {
                // The projected control hull is never farther from its chord than this world-space bound.
                let chord = b - a, len2 = simd_length_squared(chord)
                func dist(_ c: SIMD3<Double>) -> Double {
                    let o = c - a; return simd_length(o - (len2 > 0 ? min(1, max(0, simd_dot(o, chord) / len2)) : 0) * chord)
                }
                return orthographicScale * max(dist(control1), control2.map(dist) ?? 0)
            }
            func screen(_ p: SIMD4<Double>) -> SIMD2<Double> { SIMD2(p.x, p.y) / p.w * halfSize }
            let origin = screen(p0), dir = screen(p1) - origin, len2 = simd_length_squared(dir)
            func err(_ c: SIMD4<Double>) -> Double {
                let o = screen(c) - origin; return simd_length(o - (len2 > 0 ? min(1, max(0, simd_dot(o, dir) / len2)) : 0) * dir)
            }
            maximum = max(maximum ?? 0, control2 == nil ? err(c1) : max(err(c1), err(c2)))
        }
        return maximum
    }
}

struct ViewportDatum: Equatable {
    let plane: DatumPlane; let halfWidth: Float
    var corners: [SIMD3<Float>] {
        let f = SketchFrame(plane), x = SIMD3<Float>(f.xDirection) * halfWidth, y = SIMD3<Float>(f.yDirection) * halfWidth
        return [-x - y, x - y, x + y, -x + y]
    }
    var tint: SIMD3<Float> {
        switch plane { case .xy: SIMD3(0.22, 0.65, 1); case .xz: SIMD3(0.27, 0.75, 0.48); case .yz: SIMD3(0.98, 0.60, 0.28) }
    }
}

struct ViewportPlaneGuide: Equatable {
    let frame: SketchFrame; let halfWidth: Double
    var showsThroughBodies = false, marksPositiveX = false
    var cornerOffsets: [SIMD3<Double>] {
        let x = frame.xDirection * halfWidth, y = frame.yDirection * halfWidth
        return [-x - y, x - y, x + y, -x + y]
    }
}

struct ViewportReferenceRepairOverlay: Equatable, Sendable {
    var original: [[SIMD3<Double>]] = [], replacement: [[SIMD3<Double>]] = []
    static func originalColor(light: Bool) -> SIMD3<Float> { light ? SIMD3(0.67, 0.10, 0.53) : SIMD3(0.99, 0.40, 0.83) }
    static func replacementColor(light: Bool) -> SIMD3<Float> { light ? SIMD3(0.00, 0.43, 0.57) : SIMD3(0.20, 0.89, 0.99) }
}

enum ViewportPick {
    enum AnalyticFilter: Equatable {
        case straightEdge, circularEdge, planarFace, diameterFace, wallThicknessFace

        func accepts(_ edge: DisplayMesh.Edge) -> Bool {
            switch self { case .straightEdge: edge.isStraight; case .circularEdge: edge.isCircular; default: true }
        }

        func accepts(face ordinal: UInt32, in mesh: DisplayMesh) -> Bool {
            switch self {
            case .planarFace: mesh.planarFaceKeys.contains(ordinal)
            case .diameterFace: mesh.cylindricalFaceKeys.contains(ordinal) || mesh.sphericalFaceKeys.contains(ordinal)
            case .wallThicknessFace: mesh.planarFaceKeys.contains(ordinal) || mesh.isRoundWall(ordinal) || mesh.sphericalFaceKeys.contains(ordinal)
            default: true
            }
        }
    }
    enum Selection: Equatable { case solid(SceneDocument.Pick), sketch(ViewportSketchPath.Reference), datum(DatumPlane) }
    private enum Entity: Hashable { case solid(BodyVersion, SceneDocument.Pick.Kind, Int), sketch(ViewportSketchPath.Reference), datum(DatumPlane) }

    private struct Hit {
        let selection: Selection; let ordinal: Int; let distance: Double; let depth: Double; let location: SIMD2<Double>
        var entity: Entity {
            switch selection { case .solid(let p): .solid(p.version, p.kind, ordinal); case .sketch(let i): .sketch(i); case .datum(let d): .datum(d) }
        }
        var priority: Int {
            switch selection {
            case .solid(let p): switch p.kind { case .vertex: 0; case .edge: 2; case .face: 3; case .body: 5 }
            case .sketch: 1; case .datum: 4
            }
        }
        var isSurface: Bool {
            switch selection { case .solid(let p): p.kind == .face || p.kind == .body; case .datum: true; case .sketch: false }
        }
    }

    private struct Triangle {
        let a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>

        private func barycentric(at point: SIMD2<Double>) -> SIMD2<Double>? {
            let v = SIMD2(b.x - a.x, b.y - a.y), w = SIMD2(c.x - a.x, c.y - a.y), d = point - SIMD2(a.x, a.y)
            let det = v.x * w.y - v.y * w.x
            guard abs(det) > 1e-6 else { return nil }
            return SIMD2((d.x * w.y - d.y * w.x) / det, (v.x * d.y - v.y * d.x) / det)
        }

        private func depth(with w: SIMD2<Double>) -> Double { a.z + (b.z - a.z) * w.x + (c.z - a.z) * w.y }

        func depth(at point: SIMD2<Double>) -> Double? {
            guard point.x >= min(a.x, b.x, c.x), point.x <= max(a.x, b.x, c.x),
                  point.y >= min(a.y, b.y, c.y), point.y <= max(a.y, b.y, c.y),
                  let w = barycentric(at: point), w.x >= 0, w.y >= 0, w.x + w.y <= 1 else { return nil }
            return depth(with: w)
        }

        func hiddenRange(from start: SIMD3<Double>, to end: SIMD3<Double>, tolerance: Double) -> ClosedRange<Double>? {
            guard max(a.x, b.x, c.x) >= min(start.x, end.x), min(a.x, b.x, c.x) <= max(start.x, end.x),
                  max(a.y, b.y, c.y) >= min(start.y, end.y), min(a.y, b.y, c.y) <= max(start.y, end.y),
                  let first = barycentric(at: SIMD2(start.x, start.y)),
                  let last = barycentric(at: SIMD2(end.x, end.y)) else { return nil }
            let fBehind = start.z - (depth(with: first) + tolerance), lBehind = end.z - (depth(with: last) + tolerance)
            guard max(fBehind, lBehind) > 0 else { return nil }
            let from = SIMD4(first.x, first.y, 1 - first.x - first.y, fBehind)
            let to = SIMD4(last.x, last.y, 1 - last.x - last.y, lBehind)
            var lower = 0.0, upper = 1.0
            for i in 0..<4 {
                let fa = from[i], fb = to[i]
                if fa < 0 && fb < 0 { return nil }
                if fa < 0 { lower = max(lower, fa / (fa - fb)) }
                if fb < 0 { upper = min(upper, fa / (fa - fb)) }
            }
            return lower <= upper ? lower...upper : nil
        }

        func coveringPlanes(tolerance: Double) -> [SIMD4<Double>]? {
            let v = b - a, w = c - a, det = v.x * w.y - v.y * w.x
            guard abs(det) > 1e-6 else { return nil }
            let u = SIMD4(w.y, -w.x, 0, w.x * a.y - w.y * a.x) / det
            let t = SIMD4(-v.y, v.x, 0, v.y * a.x - v.x * a.y) / det
            return [u, t, SIMD4(0, 0, 0, 1) - u - t, SIMD4(0, 0, 1, -a.z - tolerance) - v.z * u - w.z * t]
        }

        func nearest(to point: SIMD2<Double>) -> SIMD3<Double>? {
            if let depth = depth(at: point) { return SIMD3(point, depth) }
            let ab = SIMD2(b.x - a.x, b.y - a.y), ac = SIMD2(c.x - a.x, c.y - a.y)
            guard abs(ab.x * ac.y - ab.y * ac.x) > 1e-6 else { return nil }
            return [(a, b), (b, c), (c, a)].map { closestPoint(on: $0.0, $0.1, to: point) }
                .min { simd_distance_squared(SIMD2($0.x, $0.y), point) < simd_distance_squared(SIMD2($1.x, $1.y), point) }
        }
    }

    // All stored triangles already overlap the pick square, so a flat list avoids tile hashing.
    // Only a dense part seen from far away puts enough of them there to need tiles.
    private struct OcclusionIndex {
        private static let tilesPerSide = 8
        private(set) var triangles: [Triangle] = []
        private var tiles: [[Int32]] = [], corner = SIMD2<Double>.zero, tileSize = 1.0
        mutating func add(_ triangle: Triangle) { triangles.append(triangle) }

        mutating func buildTiles(around cursor: SIMD2<Double>, radius: Double) {
            guard triangles.count >= 1_000, radius > 0 else { return }
            corner = cursor - SIMD2(repeating: radius); tileSize = 2 * radius / Double(Self.tilesPerSide)
            var filled = [[Int32]](repeating: [], count: Self.tilesPerSide * Self.tilesPerSide)
            for (index, t) in triangles.enumerated() {
                let left = tile(min(t.a.x, t.b.x, t.c.x) - corner.x), right = tile(max(t.a.x, t.b.x, t.c.x) - corner.x)
                let bottom = tile(min(t.a.y, t.b.y, t.c.y) - corner.y), top = tile(max(t.a.y, t.b.y, t.c.y) - corner.y)
                for row in stride(from: bottom, through: top, by: 1) {
                    for column in stride(from: left, through: right, by: 1) {
                        filled[row * Self.tilesPerSide + column].append(Int32(index))
                    }
                }
            }
            tiles = filled
        }

        // Points outside the square use its border tiles, as do the triangles that reach past it.
        private func tile(_ offset: Double) -> Int {
            Int(max(0, min(Double(Self.tilesPerSide - 1), (offset / tileSize).rounded(.down))))
        }

        func depth(at point: SIMD2<Double>) -> Double {
            var nearest = 1.0
            if !tiles.isEmpty {
                for index in tiles[tile(point.y - corner.y) * Self.tilesPerSide + tile(point.x - corner.x)] {
                    if let z = triangles[Int(index)].depth(at: point), z < nearest { nearest = z }
                }
                return nearest
            }
            for triangle in triangles { if let z = triangle.depth(at: point), z < nearest { nearest = z } }
            return nearest
        }

        private func consider(_ sample: SIMD3<Double>, cursor: SIMD2<Double>,
                              best: inout SIMD3<Double>?, bestDistance: inout Double) {
            let d = simd_distance_squared(cursor, SIMD2(sample.x, sample.y))
            if d < bestDistance || d == bestDistance && sample.z < (best?.z ?? .infinity) { best = sample; bestDistance = d }
        }

        func nearestVisiblePoint(from a: SIMD3<Double>, to b: SIMD3<Double>, cursor: SIMD2<Double>, radius: Double,
                                 tolerance: Double) -> SIMD3<Double>? {
            let span = b - a, screenSpan = SIMD2(span.x, span.y), len2 = simd_length_squared(screenSpan)
            guard len2 > 0 else { return nil }
            let closest = simd_dot(cursor - SIMD2(a.x, a.y), screenSpan) / len2
            let hidden = triangles.compactMap { $0.hiddenRange(from: a, to: b, tolerance: tolerance) }
            guard !hidden.isEmpty else { return nil }
            var best: SIMD3<Double>?, bestDistance = radius * radius
            let inwardStep = 1e-8 / sqrt(len2)
            func testGap(_ lower: Double, _ upper: Double) {
                guard lower < upper else { return }
                let t = min(upper, max(lower, closest))
                var sample = a + t * span
                if sample.z > depth(at: SIMD2(sample.x, sample.y)) + tolerance {
                    let inset = min(inwardStep, (upper - lower) / 2)
                    sample = a + (t == lower ? lower + inset : upper - inset) * span
                    guard sample.z <= depth(at: SIMD2(sample.x, sample.y)) + tolerance else { return }
                }
                consider(sample, cursor: cursor, best: &best, bestDistance: &bestDistance)
            }
            var end = 0.0
            for range in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) { testGap(end, range.lowerBound); end = max(end, range.upperBound) }
            testGap(end, 1)
            return best
        }

        func nearestVisiblePoint(on triangle: Triangle, cursor: SIMD2<Double>, radius: Double,
                                 tolerance: Double) -> SIMD3<Double>? {
            let low = cursor - SIMD2(repeating: radius), high = cursor + SIMD2(repeating: radius)
            let pickSquare = [SIMD4(1, 0, 0, -low.x), SIMD4(-1, 0, 0, high.x), SIMD4(0, 1, 0, -low.y), SIMD4(0, -1, 0, high.y)]
            let initial = ViewportClip.polygon([triangle.a, triangle.b, triangle.c].map { SIMD4($0, 1) }, against: pickSquare)
            guard Self.hasArea(initial) else { return nil }
            var visible = [initial]
            for cover in triangles {
                guard let planes = cover.coveringPlanes(tolerance: tolerance), let front = planes.last,
                      initial.contains(where: { simd_dot(front, $0) > 0 }) else { continue }
                visible = visible.flatMap { Self.subtractCover(planes, from: $0) }
                if visible.isEmpty { return nil }
            }
            var best: SIMD3<Double>?, bestDistance = radius * radius
            for polygon in visible {
                let points = polygon.map { SIMD3($0.x, $0.y, $0.z) }
                let center = points.reduce(.zero, +) / Double(points.count)
                for i in points.indices {
                    var candidate = closestPoint(on: points[i], points[(i + 1) % points.count], to: cursor)
                    if candidate.z > depth(at: SIMD2(candidate.x, candidate.y)) + tolerance {
                        let inward = center - candidate, length = simd_length(SIMD2(inward.x, inward.y))
                        guard length > 0 else { continue }
                        candidate += min(0.5, 1e-8 / length) * inward
                        guard candidate.z <= depth(at: SIMD2(candidate.x, candidate.y)) + tolerance else { continue }
                    }
                    consider(candidate, cursor: cursor, best: &best, bestDistance: &bestDistance)
                }
            }
            return best
        }

        private static func subtractCover(_ planes: [SIMD4<Double>], from polygon: [SIMD4<Double>]) -> [[SIMD4<Double>]] {
            var remaining = polygon, uncovered: [[SIMD4<Double>]] = []
            for plane in planes {
                guard remaining.contains(where: { simd_dot(plane, $0) < 0 }) else { continue }
                let inside = ViewportClip.polygon(remaining, against: [plane])
                if !hasArea(inside) { return [polygon] }
                let outside = ViewportClip.polygon(remaining, against: [-plane])
                if hasArea(outside) { uncovered.append(outside) }
                remaining = inside
            }
            return uncovered
        }

        private static func hasArea(_ polygon: [SIMD4<Double>]) -> Bool {
            guard polygon.count >= 3, let first = polygon.first else { return false }
            let twice = zip(polygon.dropFirst(), polygon.dropFirst(2)).reduce(0.0) { area, pair in
                let a = pair.0 - first, b = pair.1 - first; return area + a.x * b.y - a.y * b.x
            }
            return abs(twice) > 1e-12
        }
    }

    static func find(point: SIMD2<Float>, size: CGSize, camera: Camera, bodies: [EvaluatedBody],
                     kind: SceneDocument.Pick.Kind?, target: BodyVersion?, split: Double? = nil,
                     section: ViewportSection? = nil, sectionSurfaces: [ViewportSectionGeometry.Slice] = [],
                     planarFacesOnly: Bool = false, persistentEdgesOnly: Bool = false) -> SceneDocument.Pick? {
        if case .solid(let pick)? = findSelection(point: point, size: size, camera: camera, bodies: bodies,
                                                  kind: kind, target: target, split: split, section: section,
                                                  sectionSurfaces: sectionSurfaces, planarFacesOnly: planarFacesOnly,
                                                  persistentEdgesOnly: persistentEdgesOnly) { return pick }
        return nil
    }

    static func findComponentAlignmentReference(point: SIMD2<Float>, size: CGSize, camera: Camera, bodies: [EvaluatedBody],
                                                kind: ComponentAlignmentReference.Kind, selectableBodies: Set<BodyVersion>,
                                                showsTangentEdges: Bool, drawableSize: CGSize) -> SceneDocument.Pick? {
        guard !selectableBodies.isEmpty else { return nil }
        let pickKind: SceneDocument.Pick.Kind = switch kind { case .face: .face; case .edge: .edge; case .point: .vertex }
        if case .solid(let pick)? = findSelection(
            point: point, size: size, camera: camera, bodies: bodies, kind: pickKind, selectableBodies: selectableBodies,
            planarFacesOnly: kind == .face, persistentEdgesOnly: kind == .edge, persistentVerticesOnly: kind == .point,
            persistentFacesOnly: kind == .face, provenanceOnly: true, analyticFilter: kind == .edge ? .straightEdge : nil,
            showsTangentEdges: showsTangentEdges, drawableSize: drawableSize, radius: kind == .face ? 0 : 8,
            featureEdgesOnly: kind == .edge && !showsTangentEdges) { return pick }
        return nil
    }

    static func findSelection(point cursor: SIMD2<Float>, size: CGSize, camera: Camera, bodies: [EvaluatedBody],
                              sketches: [ViewportSketchPath] = [], sketchesOnly: Bool = false,
                              datums: [ViewportDatum] = [],
                              kind: SceneDocument.Pick.Kind? = nil, additionalKind: SceneDocument.Pick.Kind? = nil,
                              target: BodyVersion? = nil, selectableBodies: Set<BodyVersion>? = nil, split: Double? = nil,
                              section: ViewportSection? = nil, sectionSurfaces: [ViewportSectionGeometry.Slice] = [],
                              planarFacesOnly: Bool = false, persistentEdgesOnly: Bool = false, projectableEdgesOnly: Bool = false,
                              circularEdgesOnly: Bool = false, persistentVerticesOnly: Bool = false,
                              persistentFacesOnly: Bool = false, provenanceOnly: Bool = false,
                              analyticFilter: AnalyticFilter? = nil,
                              allowedFaceKeys: Set<String>? = nil, allowedEdgeKeys: Set<String>? = nil,
                              allowedEdges: Set<ModelCommand.EdgeSlot>? = nil,
                              excludingBody: BodyVersion? = nil,
                              showsTangentEdges: Bool = false, drawableSize: CGSize? = nil, radius requestedRadius: Double = 8,
                              featureEdgesOnly: Bool = false, motions: [CADID: MotorDrive.Motion] = [:],
                              displayedOffsets: [CADID: SIMD3<Double>] = [:]) -> Selection? {
        // Thickness is measured at the clicked point, even beside an edge at a different depth.
        let radius = analyticFilter == .wallThicknessFace ? 0 : requestedRadius
        let projectionSize = drawableSize ?? size
        guard size.width > 0, size.height > 0, projectionSize.width > 0, projectionSize.height > 0 else { return nil }
        let divider = ViewportDivider(split, drawableWidth: Int(projectionSize.width))
        let point = SIMD2<Double>(cursor), viewportSize = SIMD2(Double(size.width), Double(size.height))
        let isBlueprint = divider?.isBlueprint(atX: point.x, width: viewportSize.x) ?? false
        let aspect = Float(projectionSize.width / projectionSize.height)
        // Keep translations out of the renderer's Float matrix when picking a wide mesh.
        let centered = ViewportClip.preciseTransform(camera.matrix(aspect: aspect, projection: isBlueprint ? .orthographic : nil,
                                                                   relativeTo: camera.center))
        func clipTransform(relativeTo origin: SIMD3<Double>) -> simd_double4x4 {
            simd_double4x4(columns: (centered.columns.0, centered.columns.1, centered.columns.2, centered * SIMD4(origin - camera.center, 1)))
        }
        let low = 2 * (point - SIMD2(repeating: radius)) / viewportSize - 1
        let high = 2 * (point + SIMD2(repeating: radius)) / viewportSize - 1
        let pickPlanes = [SIMD4(1, 0, 0, -low.x), SIMD4(-1, 0, 0, high.x), SIMD4(0, 1, 0, -low.y), SIMD4(0, -1, 0, high.y)]
        let broadPhasePlanes = pickPlanes + ViewportClip.frustum.suffix(2)
        func localBoundsPlanes(_ transform: simd_double4x4) -> [SIMD4<Double>] {
            let t = transform.transpose; return broadPhasePlanes.map { t * $0 }
        }
        func screen(_ clip: SIMD4<Double>) -> SIMD3<Double>? {
            guard clip.w > 0 else { return nil }
            let ndc = clip / clip.w
            return SIMD3((ndc.x + 1) * viewportSize.x / 2, (ndc.y + 1) * viewportSize.y / 2, ndc.z)
        }
        var viewPlanes = ViewportClip.frustum
        if let divider {
            let ndc = 2 * divider.fraction - 1
            viewPlanes.append(isBlueprint ? SIMD4(1, 0, 0, -ndc) : SIMD4(-1, 0, 0, ndc))
        }
        let activeSection = divider == nil || isBlueprint ? section : nil
        var modelPlanes = viewPlanes
        if let activeSection { modelPlanes.append(centered.inverse.transpose * activeSection.equation(relativeTo: camera.center)) }
        let surfaceTolerance = 0.000001, lineTolerance = 0.00008
        let surfaceKind: SceneDocument.Pick.Kind = kind == .body ? .body : .face
        func accepts(_ candidate: SceneDocument.Pick.Kind) -> Bool {
            kind == nil || kind == candidate || additionalKind == candidate
        }
        let acceptsSurfaces = !sketchesOnly && accepts(surfaceKind)
        let acceptsEdges = !sketchesOnly && accepts(.edge), acceptsVertices = !sketchesOnly && accepts(.vertex)
        let pointQuery = radius == 0 && acceptsSurfaces && !acceptsEdges && !acceptsVertices && datums.isEmpty
        func isSelectable(_ version: BodyVersion) -> Bool {
            (target == nil || version == target) && version != excludingBody && selectableBodies?.contains(version) != false
        }

        func unproject(_ location: SIMD2<Double>, depth: Double) -> SIMD3<Double>? {
            let local = centered.inverse * SIMD4(2 * location.x / viewportSize.x - 1, 2 * location.y / viewportSize.y - 1, depth, 1)
            return abs(local.w) > 1e-8 ? camera.center + SIMD3(local.x, local.y, local.z) / local.w : nil
        }
        func faceSelection(in mesh: DisplayMesh, triangle index: Int) -> (ordinal: UInt32, key: String)? {
            let ordinal = surfaceKind == .body ? 0 : mesh.faceKeys[index]
            let key = surfaceKind == .body ? "" : mesh.faceReferences[ordinal] ?? ""
            if provenanceOnly, !key.isProvenanceKey { return nil }
            if persistentFacesOnly, surfaceKind == .face, key.isEmpty { return nil }
            if planarFacesOnly && (key.isEmpty || !mesh.planarFaceKeys.contains(ordinal)) { return nil }
            if analyticFilter?.accepts(face: ordinal, in: mesh) == false { return nil }
            if let allowedFaceKeys, surfaceKind == .face, !allowedFaceKeys.contains(key) { return nil }
            return (ordinal, key)
        }

        // Point-only fast path tracks only closest depth and surviving hits, skipping OcclusionIndex.
        var occluderDepth = 1.0, minSelectableDepth = Double.infinity
        var pointHits: [(bodyIndex: Int, version: BodyVersion, ordinal: UInt32, key: String, depth: Double)] = []
        var surfaces: [(hit: Hit, triangle: Triangle)] = []
        var occlusion = OcclusionIndex()
        var nearestByEntity: [Entity: Hit] = [:]

        func projectFaces(_ mesh: DisplayMesh, transform: simd_double4x4, boundsPlanes: [SIMD4<Double>],
                          planes: [SIMD4<Double>], selectable: (index: Int, version: BodyVersion)?) {
            mesh.pickIndex.triangles.forEach(overlapping: boundsPlanes) { index in
                let offset = index * 3
                let a = transform * SIMD4(mesh.vertices[Int(mesh.indices[offset])].position, 1)
                let b = transform * SIMD4(mesh.vertices[Int(mesh.indices[offset + 1])].position, 1)
                let c = transform * SIMD4(mesh.vertices[Int(mesh.indices[offset + 2])].position, 1)
                for plane in pickPlanes where simd_dot(plane, a) < 0 && simd_dot(plane, b) < 0 && simd_dot(plane, c) < 0 { return }
                ViewportClip.forEachClippedTriangle(a, b, c, against: planes) { ca, cb, cc in
                    guard let sa = screen(ca), let sb = screen(cb), let sc = screen(cc) else { return }
                    let triangle = Triangle(a: sa, b: sb, c: sc)
                    if pointQuery {
                        guard let z = triangle.depth(at: point) else { return }
                        if z < occluderDepth { occluderDepth = z }
                        guard let selectable, z <= min(occluderDepth, minSelectableDepth) + surfaceTolerance,
                              let face = faceSelection(in: mesh, triangle: index) else { return }
                        if z < minSelectableDepth - surfaceTolerance { pointHits.removeAll(keepingCapacity: true) }
                        if z < minSelectableDepth { minSelectableDepth = z }
                        pointHits.append((selectable.index, selectable.version, face.ordinal, face.key, z))
                    } else {
                        occlusion.add(triangle)
                        guard let selectable, acceptsSurfaces, let closest = triangle.nearest(to: point) else { return }
                        let position = SIMD2(closest.x, closest.y), distance = simd_distance(point, position)
                        guard distance <= radius, let face = faceSelection(in: mesh, triangle: index) else { return }
                        surfaces.append((Hit(selection: .solid(.init(kind: surfaceKind, version: selectable.version, key: face.key)),
                                             ordinal: Int(face.ordinal), distance: distance, depth: closest.z, location: position),
                                         triangle))
                    }
                }
            }
        }
        if activeSection != nil {
            let bodyIndices = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.element.version, $0.offset) })
            for slice in sectionSurfaces {
                guard let bodyIndex = bodyIndices[slice.body] else { continue }
                let transform = clipTransform(relativeTo: slice.mesh.origin), boundsPlanes = localBoundsPlanes(transform)
                guard slice.mesh.pickBounds.intersects(boundsPlanes) else { continue }
                let selectable = kind == .body && isSelectable(slice.body) ? (bodyIndex, slice.body) : nil
                projectFaces(slice.mesh, transform: transform, boundsPlanes: boundsPlanes, planes: viewPlanes, selectable: selectable)
            }
        }
        var selectableMeshes: [(body: EvaluatedBody, transform: simd_double4x4, boundsPlanes: [SIMD4<Double>])] = []
        for (bodyIndex, body) in bodies.enumerated() {
            let eligible = isSelectable(body.version), mesh = body.scene.mesh
            let transform: simd_double4x4
            if let motion = motions[body.id] {
                let rotation = simd_quatd(angle: motion.angle, axis: motion.axis)
                let offset = displayedOffsets[body.id] ?? motion.translation
                let origin = motion.pivot + offset + rotation.act(mesh.origin - motion.pivot)
                transform = clipTransform(relativeTo: origin) * simd_double4x4(rotation)
            } else if let offset = displayedOffsets[body.id] {
                transform = clipTransform(relativeTo: mesh.origin + offset)
            } else {
                transform = clipTransform(relativeTo: mesh.origin)
            }
            let boundsPlanes = localBoundsPlanes(transform)
            guard mesh.pickBounds.intersects(boundsPlanes) else { continue }
            projectFaces(mesh, transform: transform, boundsPlanes: boundsPlanes, planes: modelPlanes,
                         selectable: eligible ? (bodyIndex, body.version) : nil)
            if acceptsEdges || acceptsVertices, eligible {
                selectableMeshes.append((body, transform, boundsPlanes))
            }
        }
        if pointQuery {
            let limit = min(occluderDepth, minSelectableDepth) + surfaceTolerance
            guard let chosen = pointHits.filter({ $0.depth <= limit }).min(by: {
                $0.bodyIndex != $1.bodyIndex ? $0.bodyIndex > $1.bodyIndex : $0.ordinal < $1.ordinal
            }) else { return nil }
            var pick = SceneDocument.Pick(kind: surfaceKind, version: chosen.version, key: chosen.key)
            if pick.kind != .body { pick.meshOrdinal = chosen.ordinal }
            pick.location = unproject(point, depth: chosen.depth)
            return .solid(pick)
        }
        occlusion.buildTiles(around: point, radius: radius)

        func record(_ candidate: Hit, visibilityChecked: Bool = false) {
            if !visibilityChecked {
                let tolerance = candidate.isSurface ? surfaceTolerance : lineTolerance
                guard candidate.depth <= occlusion.depth(at: candidate.location) + tolerance else { return }
            }
            if let prev = nearestByEntity[candidate.entity],
               prev.distance < candidate.distance || prev.distance == candidate.distance && prev.depth <= candidate.depth { return }
            nearestByEntity[candidate.entity] = candidate
        }
        let minScreen = point - SIMD2(repeating: radius), maxScreen = point + SIMD2(repeating: radius)
        func appendLineHit(from first: SIMD4<Double>, to last: SIMD4<Double>, selection: Selection, ordinal: Int,
                           planes: [SIMD4<Double>], tolerance: Double) {
            for plane in pickPlanes where simd_dot(plane, first) < 0 && simd_dot(plane, last) < 0 { return }
            guard let (clipA, clipB) = ViewportClip.segment(first, last, against: planes),
                  let a = screen(clipA), let b = screen(clipB),
                  max(a.x, b.x) >= minScreen.x, min(a.x, b.x) <= maxScreen.x,
                  max(a.y, b.y) >= minScreen.y, min(a.y, b.y) <= maxScreen.y else { return }
            var closest = closestPoint(on: a, b, to: point), pos = SIMD2(closest.x, closest.y)
            var dist = simd_distance(point, pos)
            guard dist <= radius else { return }
            if closest.z > occlusion.depth(at: pos) + tolerance {
                guard let visible = occlusion.nearestVisiblePoint(from: a, to: b, cursor: point, radius: radius,
                                                                  tolerance: tolerance) else { return }
                closest = visible; pos = SIMD2(visible.x, visible.y); dist = simd_distance(point, pos)
            }
            record(Hit(selection: selection, ordinal: ordinal, distance: dist, depth: closest.z, location: pos), visibilityChecked: true)
        }
        func appendLineHits<Points: Sequence>(_ points: Points, selection: Selection, ordinal: Int,
                                              transform: simd_double4x4, planes: [SIMD4<Double>])
            where Points.Element == SIMD3<Double> {
            let tolerance = if case .datum = selection { surfaceTolerance } else { lineTolerance }
            var previous: SIMD4<Double>?
            for nextPoint in points {
                let last = transform * SIMD4(nextPoint, 1)
                defer { previous = last }
                guard let first = previous else { continue }
                appendLineHit(from: first, to: last, selection: selection, ordinal: ordinal, planes: planes, tolerance: tolerance)
            }
        }
        let blueprintWire = isBlueprint ? BlueprintWireStyle(camera: camera, drawableSize: projectionSize,
                                                             aspect: aspect, backingScale: projectionSize.width / size.width) : nil
        for (body, transform, boundsPlanes) in selectableMeshes {
            let mesh = body.scene.mesh
            if acceptsVertices {
                mesh.pickIndex.vertices.forEach(overlapping: boundsPlanes) { index in
                    let role = mesh.cornerRoles[index]
                    guard (kind != nil && accepts(.vertex)) || role == .feature || (role == .tangent && showsTangentEdges) else { return }
                    let clip = transform * SIMD4(mesh.corners[index], 1)
                    guard modelPlanes.allSatisfy({ simd_dot($0, clip) >= 0 }), let projected = screen(clip) else { return }
                    let pos = SIMD2(projected.x, projected.y), dist = simd_distance(point, pos)
                    if dist <= radius {
                        let ordinal = UInt32(index + 1), key = mesh.vertexReferences[ordinal] ?? ""
                        guard !persistentVerticesOnly || !key.isEmpty, !provenanceOnly || key.isProvenanceKey else { return }
                        record(Hit(selection: .solid(.init(kind: .vertex, version: body.version, key: key)),
                                   ordinal: Int(ordinal), distance: dist, depth: projected.z, location: pos))
                    }
                }
            }
            guard acceptsEdges else { continue }
            mesh.pickIndex.edges.forEach(overlapping: boundsPlanes) { index in
                let edge = mesh.edges[index], key = mesh.edgeReferences[edge.key] ?? ""
                guard !persistentEdgesOnly || !key.isEmpty, !provenanceOnly || key.isProvenanceKey,
                      !projectableEdgesOnly || edge.isProjectable,
                      !featureEdgesOnly || edge.role == .feature,
                      !circularEdgesOnly || edge.isCircular,
                      analyticFilter?.accepts(edge) ?? true,
                      allowedEdgeKeys?.contains(key) ?? true, edge.role != .seam,
                      allowedEdges?.contains(.init(body: body.version, key: key)) ?? true,
                      edge.role == .feature || kind != nil || showsTangentEdges else { return }
                let selection = Selection.solid(.init(kind: .edge, version: body.version, key: key))
                let ordinal = Int(edge.key)
                if let blueprintWire {
                    let halfWidth = edge.role == .tangent ? BlueprintWireStyle.tangentHalfWidth : BlueprintWireStyle.featureHalfWidth
                    let tolerance = Double(blueprintWire.depthLift(halfWidth: halfWidth)) + surfaceTolerance
                    mesh.forEachDisplaySegment(of: edge) { start, end in
                        appendLineHit(from: transform * SIMD4(start, 1), to: transform * SIMD4(end, 1),
                                      selection: selection, ordinal: ordinal, planes: modelPlanes, tolerance: tolerance)
                    }
                } else {
                    let edgePoints = mesh.edgePoints[edge.points]
                    guard Self.pointsOverlap(edgePoints, planes: boundsPlanes) else { return }
                    appendLineHits(edgePoints, selection: selection, ordinal: ordinal, transform: transform, planes: modelPlanes)
                }
            }
        }
        if kind == nil {
            for (order, path) in sketches.enumerated() {
                let selection = Selection.sketch(path.reference)
                if let center = path.pointCenter {
                    let clip = centered * SIMD4(center - camera.center, 1)
                    if modelPlanes.allSatisfy({ simd_dot($0, clip) >= 0 }), let projected = screen(clip) {
                        let location = SIMD2(projected.x, projected.y)
                        // A click inside the diamond must compete with the surface under its center.
                        if simd_distance(point, location) <= 2.8 {
                            record(Hit(selection: selection, ordinal: order, distance: 0, depth: projected.z, location: point))
                        }
                    }
                }
                for span in path.spans {
                    guard let origin = span.first else { continue }
                    appendLineHits(span.lazy.map { $0 - origin }, selection: selection, ordinal: order,
                                   transform: clipTransform(relativeTo: origin), planes: modelPlanes)
                }
            }
        }
        if acceptsSurfaces, !datums.isEmpty {
            let transform = clipTransform(relativeTo: .zero)
            for (order, datum) in datums.enumerated() {
                let corners = datum.corners.map { SIMD3<Double>($0) }, selection = Selection.datum(datum.plane)
                appendLineHits(corners + corners.prefix(1), selection: selection, ordinal: order, transform: transform, planes: viewPlanes)
                let polygon = ViewportClip.polygon(corners.map { transform * SIMD4($0, 1) }, against: viewPlanes).compactMap(screen)
                guard let first = polygon.first else { continue }
                for (a, b) in zip(polygon.dropFirst(), polygon.dropFirst(2)) {
                    let triangle = Triangle(a: first, b: a, c: b)
                    guard let closest = triangle.nearest(to: point) else { continue }
                    let pos = SIMD2(closest.x, closest.y), dist = simd_distance(point, pos)
                    if dist <= radius { surfaces.append((Hit(selection: selection, ordinal: order, distance: dist, depth: closest.z, location: pos), triangle)) }
                }
            }
        }
        var covered: [(Hit, Triangle)] = []
        for (hit, triangle) in surfaces {
            if hit.depth <= occlusion.depth(at: hit.location) + surfaceTolerance { record(hit, visibilityChecked: true) }
            else if radius > 0 { covered.append((hit, triangle)) }
        }
        if !covered.isEmpty {
            var nearestKnown = nearestByEntity.values.map(\.distance).min() ?? radius
            let frontmostCertain = nearestByEntity.values.lazy.filter { $0.distance == 0 }.map(\.depth).min() ?? .infinity
            for (hit, triangle) in covered {
                guard hit.distance <= nearestKnown + 1,
                      min(triangle.a.z, triangle.b.z, triangle.c.z) <= frontmostCertain + surfaceTolerance,
                      hit.distance <= (nearestByEntity[hit.entity]?.distance ?? radius),
                      let visible = occlusion.nearestVisiblePoint(on: triangle, cursor: point, radius: radius,
                                                                  tolerance: surfaceTolerance) else { continue }
                let pos = SIMD2(visible.x, visible.y), dist = simd_distance(point, pos)
                nearestKnown = min(nearestKnown, dist)
                record(Hit(selection: hit.selection, ordinal: hit.ordinal, distance: dist, depth: visible.z, location: pos), visibilityChecked: true)
            }
        }
        let visible = nearestByEntity.values
        guard let nearest = visible.map(\.distance).min() else { return nil }
        let tied = visible.filter { $0.distance <= nearest + 1 }
        guard let frontmost = tied.map(\.depth).min() else { return nil }
        let frontHits = tied.filter { $0.depth <= frontmost + surfaceTolerance }
        if featureEdgesOnly, frontHits.count > 1 { return nil }
        let drawOrder = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.element.version, $0.offset) })
        guard let chosen = frontHits.min(by: { left, right in
            if left.priority != right.priority { return left.priority < right.priority }
            if case .solid(let a) = left.selection, case .solid(let b) = right.selection, a.version != b.version {
                return (drawOrder[a.version] ?? -1) > (drawOrder[b.version] ?? -1)
            }
            return left.ordinal < right.ordinal
        }) else { return nil }
        guard case .solid(var hit) = chosen.selection else { return chosen.selection }
        if hit.kind != .body { hit.meshOrdinal = UInt32(chosen.ordinal) }
        if hit.kind == .face || hit.kind == .body || featureEdgesOnly {
            hit.location = unproject(chosen.location, depth: chosen.depth)
        }
        return .solid(hit)
    }

    private static func pointsOverlap(_ points: ArraySlice<SIMD3<Double>>, planes: [SIMD4<Double>]) -> Bool {
        guard let first = points.first else { return false }
        var low = first, high = first
        for point in points.dropFirst() { low = simd_min(low, point); high = simd_max(high, point) }
        for plane in planes {
            let extreme = SIMD4(plane.x >= 0 ? high.x : low.x, plane.y >= 0 ? high.y : low.y, plane.z >= 0 ? high.z : low.z, 1)
            let terms = plane * extreme
            if simd_reduce_add(terms) < -16 * Double.ulpOfOne * simd_reduce_add(simd_abs(terms)) { return false }
        }
        return true
    }

    private static func closestPoint(on a: SIMD3<Double>, _ b: SIMD3<Double>, to point: SIMD2<Double>) -> SIMD3<Double> {
        let v = SIMD2(b.x - a.x, b.y - a.y), len2 = simd_length_squared(v)
        guard len2 > 0 else { return a.z <= b.z ? a : b }
        return a + min(1, max(0, simd_dot(point - SIMD2(a.x, a.y), v) / len2)) * (b - a)
    }
}
