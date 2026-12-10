import CoreGraphics
import MacCadCore
import MacCadSketch
import simd

struct ViewportSketchPath {
    struct Reference: Hashable {
        let profile: CADID
        let entity: CADID
        let isAxis: Bool
    }

    let reference: Reference
    let spans: [[SIMD3<Double>]]

    init(reference: Reference, points: [SIMD3<Double>]) {
        self.init(reference: reference, spans: [points])
    }

    init(reference: Reference, spans: [[SIMD3<Double>]]) {
        self.reference = reference
        self.spans = spans
    }
}

struct BodyPatternGuide {
    let frame: SketchFrame
    let center: Point2?
    let showsOrigin: Bool
    let showsAxes: Bool
}

struct SketchPatternLayout: Equatable {
    let profile: CADID
    let frame: SketchFrame
    let entities: [SketchEntity]
    let pattern: CutPattern
    var snapPoints: [Point2] = []

    func outlines(in projection: ViewportSketchProjection) -> [ViewportSketchPath] {
        let frames: [SketchFrame]
        switch pattern {
        case .rectangular(let grid):
            frames = (0..<grid.rows).flatMap { row in
                (0..<grid.columns).map { column in
                    let offset = Point2(Double(column) * grid.columnSpacing, Double(row) * grid.rowSpacing)
                    return SketchFrame(origin: frame.world(offset), xDirection: frame.xDirection, yDirection: frame.yDirection)
                }
            }
        case .circular(let pattern):
            let pivot = frame.world(pattern.center)
            frames = (0..<pattern.count).map { index in
                if index == 0 { return frame }
                let angle = pattern.angle(at: index)
                let x = cos(angle) * frame.xDirection + sin(angle) * frame.yDirection
                let y = cos(angle) * frame.yDirection - sin(angle) * frame.xDirection
                return SketchFrame(origin: pivot - pattern.center.x * x - pattern.center.y * y, xDirection: x, yDirection: y)
            }
        }
        var paths = frames.flatMap { placement in
            entities.map { entity in
                let reference = ViewportSketchPath.Reference(profile: profile, entity: entity.id, isAxis: entity.construction)
                return ViewportSketch(reference: reference, curve: entity.curve, frame: placement).tessellated(in: projection)
            }
        }
        if case .circular(let pattern) = pattern, let seed = entities.first {
            let halfWidth = Double(projection.camera.radius * projection.camera.scale) * 12
                / max(1, min(projection.size.width, projection.size.height))
            let pivot = frame.world(pattern.center)
            let x = halfWidth * frame.xDirection, y = halfWidth * frame.yDirection
            let reference = ViewportSketchPath.Reference(profile: profile, entity: seed.id, isAxis: false)
            paths.append(.init(reference: reference, spans: [[pivot - x, pivot + x], [pivot - y, pivot + y]]))
            for point in snapPoints {
                let world = frame.world(point)
                let dx = x / 2, dy = y / 2
                paths.append(.init(reference: reference, points: [world - dx, world + dy, world + dx, world - dy, world - dx]))
            }
        }
        return paths
    }
}

struct ViewportSketch: Equatable {
    let reference: ViewportSketchPath.Reference
    let curve: Curve
    let frame: SketchFrame

    private var arc: (center: Point2, radius: Double, start: Double, sweep: Double)? {
        switch curve {
        case .line, .spline: nil
        case .circle(let center, let radius): (center, radius, 0, 2 * .pi)
        case .arc(let center, let radius, let start, let sweep): (center, radius, start, sweep)
        }
    }

    var extentPoints: [SIMD3<Double>] { extentPoints(in: nil) }

    func extentPoints(in section: ViewportSection?) -> [SIMD3<Double>] {
        guard let arc else {
            let points = curve.points.map(frame.world)
            guard let section else { return points }
            let retained = points.filter { section.retains($0, relativeTo: .zero) }
                + zip(points, points.dropFirst()).compactMap { section.intersection(from: $0, to: $1) }
            return retained
        }
        func contains(_ angle: Double) -> Bool {
            Curve.positiveAngle(arc.sweep > 0 ? angle - arc.start : arc.start - angle) <= abs(arc.sweep)
        }
        func world(_ angle: Double) -> SIMD3<Double> {
            frame.world(arc.center + arc.radius * Point2(cos(angle), sin(angle)))
        }
        var angles = [arc.start, arc.start + arc.sweep]
        for axis in 0..<3 {
            let maximum = atan2(frame.yDirection[axis], frame.xDirection[axis])
            angles.append(contentsOf: [maximum, maximum + .pi].filter(contains))
        }
        let points = angles.map(world)
        guard let section else { return points }
        var retained = points.filter { section.retains($0, relativeTo: .zero) }
        let x = simd_dot(frame.xDirection, section.normal)
        let y = simd_dot(frame.yDirection, section.normal)
        let amplitude = arc.radius * hypot(x, y)
        let distance = section.offset - section.coordinate(of: frame.world(arc.center))
        if amplitude > 0, abs(distance) <= amplitude {
            let maximum = atan2(y, x)
            let delta = acos(distance / amplitude)
            for angle in [maximum - delta, maximum + delta] where contains(angle) {
                retained.append(section.project(world(angle)))
            }
        }
        return retained
    }

    func tessellated(in projection: ViewportSketchProjection) -> ViewportSketchPath {
        if case .spline(let start, let control1, let control2, let end) = curve {
            return tessellatedSpline(from: frame.world(start), control1: frame.world(control1),
                                     control2: frame.world(control2), to: frame.world(end), in: projection)
        }
        guard let arc else { return .init(reference: reference, points: extentPoints) }
        let center = frame.world(arc.center)
        func world(_ angle: Double, radius: Double) -> SIMD3<Double> {
            center + radius * (cos(angle) * frame.xDirection + sin(angle) * frame.yDirection)
        }
        var spans: [[SIMD3<Double>]] = []
        func appendArc(_ start: Double, _ end: Double, from a: SIMD3<Double>, to b: SIMD3<Double>, depth: Int) {
            let middle = (start + end) / 2
            // The homogeneous conic lies inside this control triangle after
            // projection whenever the three clip weights are positive.
            let control = world(middle, radius: arc.radius / cos((end - start) / 2))
            let error = projection.chordError(from: a, to: b, controls: [control])
            guard let error else { return }
            if error <= 0.25 || depth >= 18 || middle == start || middle == end {
                if let index = spans.indices.last, spans[index].last == a {
                    spans[index].append(b)
                } else {
                    spans.append([a, b])
                }
                return
            }
            let m = world(middle, radius: arc.radius)
            appendArc(start, middle, from: a, to: m, depth: depth + 1)
            appendArc(middle, end, from: m, to: b, depth: depth + 1)
        }

        let intervals = max(1, Int(ceil(abs(arc.sweep) / (.pi / 2))))
        let angles = (0...intervals).map { arc.start + arc.sweep * Double($0) / Double(intervals) }
        for (a, b) in zip(angles, angles.dropFirst()) {
            appendArc(a, b, from: world(a, radius: arc.radius), to: world(b, radius: arc.radius), depth: 0)
        }
        return .init(reference: reference, spans: spans)
    }

    private func tessellatedSpline(from start: SIMD3<Double>, control1: SIMD3<Double>, control2: SIMD3<Double>,
                                  to end: SIMD3<Double>, in projection: ViewportSketchProjection) -> ViewportSketchPath {
        var spans: [[SIMD3<Double>]] = []
        func subdivide(_ a: SIMD3<Double>, _ b: SIMD3<Double>, _ c: SIMD3<Double>, _ d: SIMD3<Double>, depth: Int) {
            guard let error = projection.chordError(from: a, to: d, controls: [b, c]) else { return }
            if error <= 0.25 || depth >= 18 {
                if let last = spans.indices.last, spans[last].last == a {
                    spans[last].append(d)
                } else {
                    spans.append([a, d])
                }
                return
            }
            let ab = (a + b) / 2, bc = (b + c) / 2, cd = (c + d) / 2
            let abc = (ab + bc) / 2, bcd = (bc + cd) / 2
            let middle = (abc + bcd) / 2
            subdivide(a, ab, abc, middle, depth: depth + 1)
            subdivide(middle, bcd, cd, d, depth: depth + 1)
        }
        subdivide(start, control1, control2, end, depth: 0)
        return .init(reference: reference, spans: spans)
    }
}

struct ViewportSketchProjection: Equatable {
    let camera: Camera
    let size: CGSize
    let aspect: Float
    let comparesBlueprint: Bool
    private let lenses: [simd_double4x4]
    private let halfSize: SIMD2<Double>

    init(camera: Camera, size: CGSize, aspect: Float, comparesBlueprint: Bool) {
        self.camera = camera
        self.size = size
        self.aspect = aspect
        self.comparesBlueprint = comparesBlueprint
        halfSize = SIMD2(Double(size.width), Double(size.height)) / 2
        var matrices = [camera.matrix(aspect: aspect, relativeTo: camera.center)]
        if comparesBlueprint && camera.perspectiveAmount != 0 {
            matrices.append(camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center))
        }
        lenses = matrices.map(ViewportClip.preciseTransform)
    }

    static func ==(lhs: Self, rhs: Self) -> Bool {
        lhs.camera == rhs.camera && lhs.size == rhs.size &&
            lhs.aspect == rhs.aspect && lhs.comparesBlueprint == rhs.comparesBlueprint
    }

    /// Returns nil when no lens can display the control polygon.
    func chordError(from a: SIMD3<Double>, to b: SIMD3<Double>, controls: [SIMD3<Double>]) -> Double? {
        let margin = 1 + SIMD2(repeating: 8.25) / halfSize
        var maximum: Double?
        for lens in lenses {
            let first = lens * SIMD4(a - camera.center, 1)
            let last = lens * SIMD4(b - camera.center, 1)
            let inner = controls.map { lens * SIMD4($0 - camera.center, 1) }
            let hull = [first, last] + inner
            guard !hull.allSatisfy({ $0.z < 0 }),
                  !hull.allSatisfy({ $0.z > $0.w }),
                  !hull.allSatisfy({ $0.x < -margin.x * $0.w }),
                  !hull.allSatisfy({ $0.x > margin.x * $0.w }),
                  !hull.allSatisfy({ $0.y < -margin.y * $0.w }),
                  !hull.allSatisfy({ $0.y > margin.y * $0.w }) else { continue }
            guard hull.allSatisfy({ $0.w > 0 }) else { return .infinity }
            func screen(_ point: SIMD4<Double>) -> SIMD2<Double> {
                SIMD2(point.x, point.y) / point.w * halfSize
            }
            let origin = screen(first)
            let direction = screen(last) - origin
            let lengthSquared = simd_length_squared(direction)
            for control in inner {
                let offset = screen(control) - origin
                let location = lengthSquared > 0 ? min(1, max(0, simd_dot(offset, direction) / lengthSquared)) : 0
                let error = simd_length(offset - location * direction)
                maximum = max(maximum ?? 0, error)
            }
        }
        return maximum
    }
}

struct ViewportDatum: Equatable {
    let plane: DatumPlane
    let halfWidth: Float

    var corners: [SIMD3<Float>] {
        let frame = SketchFrame(plane)
        let x = SIMD3<Float>(frame.xDirection) * halfWidth
        let y = SIMD3<Float>(frame.yDirection) * halfWidth
        return [-x - y, x - y, x + y, -x + y]
    }

    var tint: SIMD3<Float> {
        switch plane {
        case .xy: SIMD3(0.22, 0.65, 1)
        case .xz: SIMD3(0.27, 0.75, 0.48)
        case .yz: SIMD3(0.98, 0.60, 0.28)
        }
    }
}

struct ViewportPlaneGuide: Equatable {
    let frame: SketchFrame
    let halfWidth: Double
    var showsThroughBodies = false
    var marksPositiveX = false

    var cornerOffsets: [SIMD3<Double>] {
        let x = frame.xDirection * halfWidth
        let y = frame.yDirection * halfWidth
        return [-x - y, x - y, x + y, -x + y]
    }
}

enum ViewportPick {
    enum Selection: Equatable {
        case solid(SceneDocument.Pick)
        case sketch(ViewportSketchPath.Reference)
        case datum(DatumPlane)
    }

    private enum Entity: Hashable {
        case solid(BodyVersion, SceneDocument.Pick.Kind, Int)
        case sketch(ViewportSketchPath.Reference)
        case datum(DatumPlane)
    }

    private struct Hit {
        let selection: Selection
        let ordinal: Int
        let distance: Double
        let depth: Double
        let location: SIMD2<Double>

        var entity: Entity {
            switch selection {
            case .solid(let pick): .solid(pick.version, pick.kind, ordinal)
            case .sketch(let item): .sketch(item)
            case .datum(let plane): .datum(plane)
            }
        }

        var priority: Int {
            switch selection {
            case .solid(let pick):
                switch pick.kind {
                case .vertex: 0
                case .edge: 2
                case .face: 3
                case .body: 5
                }
            case .sketch: 1
            case .datum: 4
            }
        }

        var isSurface: Bool {
            switch selection {
            case .solid(let pick): pick.kind == .face || pick.kind == .body
            case .datum: true
            case .sketch: false
            }
        }
    }

    private struct Triangle: Hashable {
        let a: SIMD3<Double>, b: SIMD3<Double>, c: SIMD3<Double>

        private func barycentric(at point: SIMD2<Double>) -> SIMD2<Double>? {
            let v = SIMD2(b.x - a.x, b.y - a.y), w = SIMD2(c.x - a.x, c.y - a.y)
            let d = point - SIMD2(a.x, a.y)
            let determinant = v.x * w.y - v.y * w.x
            guard abs(determinant) > 1e-6 else { return nil }
            return SIMD2((d.x * w.y - d.y * w.x) / determinant, (v.x * d.y - v.y * d.x) / determinant)
        }

        private func depth(with weights: SIMD2<Double>) -> Double {
            a.z + (b.z - a.z) * weights.x + (c.z - a.z) * weights.y
        }

        func depth(at point: SIMD2<Double>) -> Double? {
            guard let weights = barycentric(at: point), weights.x >= 0, weights.y >= 0,
                  weights.x + weights.y <= 1 else { return nil }
            return depth(with: weights)
        }

        func hiddenRange(from start: SIMD3<Double>, to end: SIMD3<Double>, tolerance: Double) -> ClosedRange<Double>? {
            guard let first = barycentric(at: SIMD2(start.x, start.y)),
                  let last = barycentric(at: SIMD2(end.x, end.y)) else { return nil }
            let firstBehind = start.z - (depth(with: first) + tolerance)
            let lastBehind = end.z - (depth(with: last) + tolerance)
            guard max(firstBehind, lastBehind) > 0 else { return nil }
            // Barycentric weights and projected depth vary linearly along the
            // screen segment. Intersect the footprint and the depth half-plane.
            let from = SIMD4(first.x, first.y, 1 - first.x - first.y, firstBehind)
            let to = SIMD4(last.x, last.y, 1 - last.x - last.y, lastBehind)
            var lower = 0.0, upper = 1.0
            for index in 0..<4 {
                let a = from[index], b = to[index]
                if a < 0 && b < 0 { return nil }
                if a < 0 { lower = max(lower, a / (a - b)) }
                if b < 0 { upper = min(upper, a / (a - b)) }
            }
            return lower <= upper ? lower...upper : nil
        }

        func coveringPlanes(tolerance: Double) -> [SIMD4<Double>]? {
            let v = b - a, w = c - a
            let determinant = v.x * w.y - v.y * w.x
            guard abs(determinant) > 1e-6 else { return nil }
            let u = SIMD4(w.y, -w.x, 0, w.x * a.y - w.y * a.x) / determinant
            let t = SIMD4(-v.y, v.x, 0, v.y * a.x - v.x * a.y) / determinant
            let footprint = SIMD4(0, 0, 0, 1) - u - t
            let inFront = SIMD4(0, 0, 1, -a.z - tolerance) - v.z * u - w.z * t
            return [u, t, footprint, inFront]
        }

        func nearest(to point: SIMD2<Double>) -> SIMD3<Double>? {
            if let depth = depth(at: point) { return SIMD3(point, depth) }
            let ab = SIMD2(b.x - a.x, b.y - a.y), ac = SIMD2(c.x - a.x, c.y - a.y)
            guard abs(ab.x * ac.y - ab.y * ac.x) > 1e-6 else { return nil }
            return [closestPoint(on: a, b, to: point), closestPoint(on: b, c, to: point), closestPoint(on: c, a, to: point)].min {
                simd_distance_squared(SIMD2($0.x, $0.y), point) < simd_distance_squared(SIMD2($1.x, $1.y), point)
            }
        }
    }

    // Large triangles are stored once rather than repeated across many tiles.
    private struct OcclusionIndex {
        private struct Tile: Hashable { let x: Int; let y: Int }
        private let tileSize: Double = 48
        private var tiles: [Tile: [Triangle]] = [:]
        private var broad: [Triangle] = []

        mutating func add(_ triangle: Triangle) {
            let minX = Int(floor(min(triangle.a.x, triangle.b.x, triangle.c.x) / tileSize))
            let maxX = Int(floor(max(triangle.a.x, triangle.b.x, triangle.c.x) / tileSize))
            let minY = Int(floor(min(triangle.a.y, triangle.b.y, triangle.c.y) / tileSize))
            let maxY = Int(floor(max(triangle.a.y, triangle.b.y, triangle.c.y) / tileSize))
            if (maxX - minX + 1) * (maxY - minY + 1) > 48 {
                broad.append(triangle)
                return
            }
            for x in minX...maxX {
                for y in minY...maxY { tiles[Tile(x: x, y: y), default: []].append(triangle) }
            }
        }

        func depth(at point: SIMD2<Double>) -> Double {
            let tile = Tile(x: Int(floor(point.x / tileSize)), y: Int(floor(point.y / tileSize)))
            let small = tiles[tile]?.lazy.compactMap { $0.depth(at: point) }.min() ?? 1
            let large = broad.lazy.compactMap { $0.depth(at: point) }.min() ?? 1
            return min(small, large)
        }

        func nearestVisiblePoint(from a: SIMD3<Double>, to b: SIMD3<Double>, cursor: SIMD2<Double>, radius: Double,
                                 tolerance: Double) -> SIMD3<Double>? {
            let span = b - a
            let screenSpan = SIMD2(span.x, span.y)
            let lengthSquared = simd_length_squared(screenSpan)
            guard lengthSquared > 0 else { return nil }
            let closest = simd_dot(cursor - SIMD2(a.x, a.y), screenSpan) / lengthSquared
            var hidden = broad.compactMap { $0.hiddenRange(from: a, to: b, tolerance: tolerance) }
            let low = (cursor - SIMD2(repeating: radius)) / tileSize
            let high = (cursor + SIMD2(repeating: radius)) / tileSize
            for x in Int(floor(low.x))...Int(floor(high.x)) {
                for y in Int(floor(low.y))...Int(floor(high.y)) {
                    guard let triangles = tiles[Tile(x: x, y: y)] else { continue }
                    hidden.append(contentsOf: triangles.lazy.compactMap { $0.hiddenRange(from: a, to: b, tolerance: tolerance) })
                }
            }
            guard !hidden.isEmpty else { return nil }

            var best: SIMD3<Double>?
            var bestDistance = radius * radius
            let inwardStep = 1e-8 / sqrt(lengthSquared)
            func visible(_ sample: SIMD3<Double>) -> Bool {
                sample.z <= depth(at: SIMD2(sample.x, sample.y)) + tolerance
            }
            func testGap(_ lower: Double, _ upper: Double) {
                guard lower < upper else { return }
                let t = min(upper, max(lower, closest))
                var sample = a + t * span
                // An endpoint on the occluder's silhouette can itself be
                // hidden. Move a fraction of a screen point into the gap.
                if !visible(sample) {
                    let inset = min(inwardStep, (upper - lower) / 2)
                    sample = a + (t == lower ? lower + inset : upper - inset) * span
                    guard visible(sample) else { return }
                }
                let distance = simd_distance_squared(cursor, SIMD2(sample.x, sample.y))
                if distance < bestDistance || distance == bestDistance && sample.z < (best?.z ?? .infinity) {
                    best = sample
                    bestDistance = distance
                }
            }

            var end = 0.0
            for range in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                testGap(end, range.lowerBound)
                end = max(end, range.upperBound)
            }
            testGap(end, 1)
            return best
        }

        func coveringTriangles(near cursor: SIMD2<Double>, radius: Double) -> [Triangle] {
            let low = (cursor - SIMD2(repeating: radius)) / tileSize
            let high = (cursor + SIMD2(repeating: radius)) / tileSize
            var result = broad
            var seen = Set(broad)
            for x in Int(floor(low.x))...Int(floor(high.x)) {
                for y in Int(floor(low.y))...Int(floor(high.y)) {
                    guard let triangles = tiles[Tile(x: x, y: y)] else { continue }
                    result.append(contentsOf: triangles.filter { seen.insert($0).inserted })
                }
            }
            return result
        }

        func nearestVisiblePoint(on triangle: Triangle, cursor: SIMD2<Double>, radius: Double,
                                 covers: [Triangle], tolerance: Double) -> SIMD3<Double>? {
            let low = cursor - SIMD2(repeating: radius), high = cursor + SIMD2(repeating: radius)
            let pickSquare = [SIMD4(1, 0, 0, -low.x), SIMD4(-1, 0, 0, high.x),
                              SIMD4(0, 1, 0, -low.y), SIMD4(0, -1, 0, high.y)]
            let initial = ViewportClip.polygon([triangle.a, triangle.b, triangle.c].map { SIMD4($0, 1) }, against: pickSquare)
            guard Self.hasArea(initial) else { return nil }
            var visible = [initial]
            for cover in covers {
                guard let planes = cover.coveringPlanes(tolerance: tolerance), let front = planes.last,
                      initial.contains(where: { simd_dot(front, $0) > 0 }) else { continue }
                visible = visible.flatMap { Self.subtractCover(planes, from: $0) }
                if visible.isEmpty { return nil }
            }

            // The unconstrained nearest point was hidden. On each remaining
            // convex piece the nearest visible point lies on its boundary.
            var best: SIMD3<Double>?
            var bestDistance = radius * radius
            for polygon in visible {
                let points = polygon.map { SIMD3($0.x, $0.y, $0.z) }
                let center = points.reduce(.zero, +) / Double(points.count)
                for i in points.indices {
                    var candidate = closestPoint(on: points[i], points[(i + 1) % points.count], to: cursor)
                    var position = SIMD2(candidate.x, candidate.y)
                    if candidate.z > depth(at: position) + tolerance {
                        // The projected silhouette may itself belong to the
                        // foreground. Step into the visible piece before testing.
                        let inward = center - candidate
                        let length = simd_length(SIMD2(inward.x, inward.y))
                        guard length > 0 else { continue }
                        candidate += min(0.5, 1e-8 / length) * inward
                        position = SIMD2(candidate.x, candidate.y)
                        guard candidate.z <= depth(at: position) + tolerance else { continue }
                    }
                    let distance = simd_distance_squared(cursor, position)
                    if distance < bestDistance || distance == bestDistance && candidate.z < (best?.z ?? .infinity) {
                        best = candidate
                        bestDistance = distance
                    }
                }
            }
            return best
        }

        private static func subtractCover(_ planes: [SIMD4<Double>], from polygon: [SIMD4<Double>]) -> [[SIMD4<Double>]] {
            // Keep the pieces outside successive half-planes. The final
            // intersection lies under the foreground triangle and is discarded.
            var remaining = polygon
            var uncovered: [[SIMD4<Double>]] = []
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
            let twiceArea = zip(polygon.dropFirst(), polygon.dropFirst(2)).reduce(0.0) { area, pair in
                let a = pair.0 - first, b = pair.1 - first
                return area + a.x * b.y - a.y * b.x
            }
            return abs(twiceArea) > 1e-12
        }
    }

    static func find(point: SIMD2<Float>, size: CGSize, camera: Camera, bodies: [EvaluatedBody],
                     kind: SceneDocument.Pick.Kind?, target: BodyVersion?, split: Double? = nil,
                     section: ViewportSection? = nil, sectionSurfaces: [ViewportSectionGeometry.Slice] = [],
                     planarFacesOnly: Bool = false, persistentEdgesOnly: Bool = false) -> SceneDocument.Pick? {
        guard case .solid(let pick)? = findSelection(point: point, size: size, camera: camera, bodies: bodies,
                                                     kind: kind, target: target, split: split, section: section,
                                                     sectionSurfaces: sectionSurfaces, planarFacesOnly: planarFacesOnly,
                                                     persistentEdgesOnly: persistentEdgesOnly)
        else { return nil }
        return pick
    }

    static func findSelection(point cursor: SIMD2<Float>, size: CGSize, camera: Camera, bodies: [EvaluatedBody],
                              sketches: [ViewportSketchPath] = [], sketchesOnly: Bool = false,
                              datums: [ViewportDatum] = [],
                              kind: SceneDocument.Pick.Kind? = nil, target: BodyVersion? = nil, split: Double? = nil,
                              section: ViewportSection? = nil, sectionSurfaces: [ViewportSectionGeometry.Slice] = [],
                              planarFacesOnly: Bool = false, persistentEdgesOnly: Bool = false, projectableEdgesOnly: Bool = false,
                              circularEdgesOnly: Bool = false,
                              persistentVerticesOnly: Bool = false,
                              persistentFacesOnly: Bool = false,
                              allowedFaceKeys: Set<String>? = nil,
                              allowedEdgeKeys: Set<String>? = nil,
                              excludingBody: BodyVersion? = nil,
                              showsTangentEdges: Bool = false,
                              drawableSize: CGSize? = nil, radius: Double = 8) -> Selection? {
        let projectionSize = drawableSize ?? size
        guard size.width > 0, size.height > 0, projectionSize.width > 0, projectionSize.height > 0 else { return nil }
        let divider = ViewportDivider(split, drawableWidth: Int(projectionSize.width))
        let point = SIMD2<Double>(cursor)
        let viewportSize = SIMD2(Double(size.width), Double(size.height))
        let isBlueprint = divider?.isBlueprint(atX: point.x, width: viewportSize.x) ?? false
        let aspect = Float(projectionSize.width / projectionSize.height)
        // Keep translations out of the renderer's Float matrix when picking a wide mesh.
        let lens = camera.matrix(aspect: aspect, projection: isBlueprint ? .orthographic : nil, relativeTo: camera.center)
        let centered = ViewportClip.preciseTransform(lens)
        func clipTransform(relativeTo origin: SIMD3<Double>) -> simd_double4x4 {
            let offset = origin - camera.center
            return simd_double4x4(columns: (centered.columns.0, centered.columns.1, centered.columns.2,
                                           centered * SIMD4(offset, 1)))
        }
        let low = 2 * (point - SIMD2(repeating: radius)) / viewportSize - 1
        let high = 2 * (point + SIMD2(repeating: radius)) / viewportSize - 1
        // A triangle outside the pick square cannot contain a hit or occlude one.
        let pickPlanes = [SIMD4(1, 0, 0, -low.x), SIMD4(-1, 0, 0, high.x),
                          SIMD4(0, 1, 0, -low.y), SIMD4(0, -1, 0, high.y)]
        let broadPhasePlanes = pickPlanes + ViewportClip.frustum.suffix(2)
        func localBoundsPlanes(_ transform: simd_double4x4) -> [SIMD4<Double>] {
            let transpose = transform.transpose
            return broadPhasePlanes.map { transpose * $0 }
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
        if let activeSection {
            let equation = activeSection.equation(relativeTo: camera.center)
            modelPlanes.append(centered.inverse.transpose * equation)
        }
        var surfaces: [(hit: Hit, triangle: Triangle)] = []
        var occlusion = OcclusionIndex()
        var nearestByEntity: [Entity: Hit] = [:]
        let surfaceTolerance: Double = 0.000001
        // Curves and face triangles use separate tessellations.
        let lineTolerance: Double = 0.00008
        let surfaceKind: SceneDocument.Pick.Kind = kind == .body ? .body : .face
        let acceptsSurfaces = !sketchesOnly && (kind == nil || kind == surfaceKind)
        func projectFaces(_ mesh: DisplayMesh, transform: simd_double4x4, boundsPlanes: [SIMD4<Double>],
                          planes: [SIMD4<Double>], selectableIn body: BodyVersion? = nil) {
            mesh.pickIndex.triangles.forEach(overlapping: boundsPlanes) { index in
                let offset = index * 3
                let a = transform * SIMD4(mesh.vertices[Int(mesh.indices[offset])].position, 1)
                let b = transform * SIMD4(mesh.vertices[Int(mesh.indices[offset + 1])].position, 1)
                let c = transform * SIMD4(mesh.vertices[Int(mesh.indices[offset + 2])].position, 1)
                guard !pickPlanes.contains(where: { plane in
                    simd_dot(plane, a) < 0 && simd_dot(plane, b) < 0 && simd_dot(plane, c) < 0
                }) else { return }
                let polygon = ViewportClip.polygon([a, b, c], against: planes).compactMap(screen)
                guard let first = polygon.first, polygon.count >= 3 else { return }
                for (a, b) in zip(polygon.dropFirst(), polygon.dropFirst(2)) {
                    let triangle = Triangle(a: first, b: a, c: b)
                    occlusion.add(triangle)
                    if let body, acceptsSurfaces, let closest = triangle.nearest(to: point) {
                        let position = SIMD2(closest.x, closest.y)
                        let distance = simd_distance(point, position)
                        guard distance <= radius else { continue }
                        let ordinal = surfaceKind == .body ? 0 : mesh.faceKeys[index]
                        let key = surfaceKind == .body ? "" : mesh.faceReferences[ordinal] ?? ""
                        if persistentFacesOnly, surfaceKind == .face, key.isEmpty { continue }
                        if planarFacesOnly && (key.isEmpty || !mesh.planarFaceKeys.contains(ordinal)) { continue }
                        if let allowedFaceKeys, surfaceKind == .face, !allowedFaceKeys.contains(key) { continue }
                        surfaces.append((Hit(selection: .solid(.init(kind: surfaceKind, version: body, key: key)),
                                             ordinal: Int(ordinal), distance: distance, depth: closest.z, location: position), triangle))
                    }
                }
            }
        }
        func record(_ candidate: Hit, visibilityChecked: Bool = false) {
            if !visibilityChecked {
                let tolerance = candidate.isSurface ? surfaceTolerance : lineTolerance
                guard candidate.depth <= occlusion.depth(at: candidate.location) + tolerance else { return }
            }
            if let previous = nearestByEntity[candidate.entity],
               previous.distance < candidate.distance || previous.distance == candidate.distance && previous.depth <= candidate.depth {
                return
            }
            nearestByEntity[candidate.entity] = candidate
        }
        func appendLineHits<Points: Sequence>(_ points: Points, selection: Selection, ordinal: Int,
                                              transform: simd_double4x4, planes: [SIMD4<Double>])
            where Points.Element == SIMD3<Double> {
            let clip = points.map { transform * SIMD4($0, 1) }
            let tolerance = if case .datum = selection { surfaceTolerance } else { lineTolerance }
            for (first, last) in zip(clip, clip.dropFirst()) {
                guard !pickPlanes.contains(where: { simd_dot($0, first) < 0 && simd_dot($0, last) < 0 }),
                      let (clipA, clipB) = ViewportClip.segment(first, last, against: planes),
                      let a = screen(clipA), let b = screen(clipB) else { continue }
                var closest = closestPoint(on: a, b, to: point)
                var position = SIMD2(closest.x, closest.y)
                var distance = simd_distance(point, position)
                guard distance <= radius else { continue }
                if closest.z > occlusion.depth(at: position) + tolerance {
                    guard let visible = occlusion.nearestVisiblePoint(from: a, to: b, cursor: point, radius: radius,
                                                                      tolerance: tolerance) else { continue }
                    closest = visible
                    position = SIMD2(visible.x, visible.y)
                    distance = simd_distance(point, position)
                }
                record(Hit(selection: selection, ordinal: ordinal, distance: distance,
                           depth: closest.z, location: position), visibilityChecked: true)
            }
        }
        if activeSection != nil {
            let visibleBodies = Set(bodies.map(\.version))
            for slice in sectionSurfaces where visibleBodies.contains(slice.body) {
                let transform = clipTransform(relativeTo: slice.mesh.origin)
                let boundsPlanes = localBoundsPlanes(transform)
                guard slice.mesh.pickIndex.bounds.intersects(boundsPlanes) else { continue }
                let canPickBody = kind == .body && (target == nil || target == slice.body)
                projectFaces(slice.mesh, transform: transform, boundsPlanes: boundsPlanes,
                             planes: viewPlanes, selectableIn: canPickBody ? slice.body : nil)
            }
        }
        var selectableMeshes: [(body: EvaluatedBody, transform: simd_double4x4, boundsPlanes: [SIMD4<Double>])] = []
        for body in bodies {
            let eligible = (target == nil || body.version == target) && body.version != excludingBody
            let mesh = body.scene.mesh
            let transform = clipTransform(relativeTo: mesh.origin)
            let boundsPlanes = localBoundsPlanes(transform)
            guard mesh.pickIndex.bounds.intersects(boundsPlanes) else { continue }
            projectFaces(mesh, transform: transform, boundsPlanes: boundsPlanes,
                         planes: modelPlanes, selectableIn: eligible ? body.version : nil)
            guard !sketchesOnly, kind != .face, kind != .body, eligible else { continue }
            selectableMeshes.append((body, transform, boundsPlanes))
        }
        // Build occlusion for every body and section cap before choosing points
        // on a line. A later body can cover only part of an earlier edge.
        for (body, transform, boundsPlanes) in selectableMeshes {
            let mesh = body.scene.mesh
            if kind != .edge {
                mesh.pickIndex.vertices.forEach(overlapping: boundsPlanes) { index in
                    let role = mesh.cornerRoles[index]
                    guard kind == .vertex || role == .feature || (role == .tangent && showsTangentEdges) else { return }
                    let clip = transform * SIMD4(mesh.corners[index], 1)
                    guard modelPlanes.allSatisfy({ simd_dot($0, clip) >= 0 }), let projected = screen(clip) else { return }
                    let position = SIMD2(projected.x, projected.y)
                    let distance = simd_distance(point, position)
                    if distance <= radius {
                        let ordinal = UInt32(index + 1)
                        let key = mesh.vertexReferences[ordinal] ?? ""
                        guard !persistentVerticesOnly || !key.isEmpty else { return }
                        record(Hit(selection: .solid(.init(kind: .vertex, version: body.version, key: key)),
                                   ordinal: Int(ordinal), distance: distance, depth: projected.z, location: position))
                    }
                }
            }
            guard kind != .vertex else { continue }
            mesh.pickIndex.edges.forEach(overlapping: boundsPlanes) { index in
                let edge = mesh.edges[index]
                let key = mesh.edgeReferences[edge.key] ?? ""
                guard !persistentEdgesOnly || !key.isEmpty else { return }
                guard !projectableEdgesOnly || edge.isProjectable else { return }
                guard !circularEdgesOnly || edge.isCircular else { return }
                if let allowedEdgeKeys, !allowedEdgeKeys.contains(key) { return }
                guard edge.role != .seam,
                      edge.role == .feature || kind == .edge || showsTangentEdges else { return }
                let selection = Selection.solid(.init(kind: .edge, version: body.version, key: key))
                appendLineHits(mesh.edgePoints[edge.points], selection: selection, ordinal: Int(edge.key),
                               transform: transform, planes: modelPlanes)
            }
        }
        if kind == nil {
            for (order, path) in sketches.enumerated() {
                for span in path.spans {
                    guard let origin = span.first else { continue }
                    let transform = clipTransform(relativeTo: origin)
                    let local = span.lazy.map { $0 - origin }
                    appendLineHits(local, selection: .sketch(path.reference), ordinal: order,
                                   transform: transform, planes: modelPlanes)
                }
            }
        }
        if acceptsSurfaces, !datums.isEmpty {
            let transform = clipTransform(relativeTo: .zero)
            for (order, datum) in datums.enumerated() {
                let corners = datum.corners.map { SIMD3<Double>($0) }
                let selection = Selection.datum(datum.plane)
                appendLineHits(corners + corners.prefix(1), selection: selection, ordinal: order,
                               transform: transform, planes: viewPlanes)
                let polygon = ViewportClip.polygon(corners.map { transform * SIMD4($0, 1) }, against: viewPlanes).compactMap(screen)
                guard let first = polygon.first else { continue }
                for (a, b) in zip(polygon.dropFirst(), polygon.dropFirst(2)) {
                    let triangle = Triangle(a: first, b: a, c: b)
                    guard let closest = triangle.nearest(to: point) else { continue }
                    let position = SIMD2(closest.x, closest.y)
                    let distance = simd_distance(point, position)
                    guard distance <= radius else { continue }
                    surfaces.append((Hit(selection: selection, ordinal: order, distance: distance,
                                         depth: closest.z, location: position), triangle))
                }
            }
        }
        var covered: [(Hit, Triangle)] = []
        for (hit, triangle) in surfaces {
            if hit.depth <= occlusion.depth(at: hit.location) + surfaceTolerance {
                record(hit, visibilityChecked: true)
            } else if radius > 0 {
                covered.append((hit, triangle))
            }
        }
        if !covered.isEmpty {
            let covers = occlusion.coveringTriangles(near: point, radius: radius)
            var nearestKnown = nearestByEntity.values.map(\.distance).min() ?? radius
            // Hits at the cursor always stay in the tie group and can only
            // be replaced by hits at equal distance and equal or nearer depth.
            let frontmostCertain = nearestByEntity.values.lazy.filter { $0.distance == 0 }.map(\.depth).min() ?? .infinity
            for (hit, triangle) in covered {
                guard hit.distance <= nearestKnown + 1,
                      min(triangle.a.z, triangle.b.z, triangle.c.z) <= frontmostCertain + surfaceTolerance,
                      hit.distance <= (nearestByEntity[hit.entity]?.distance ?? radius),
                      let visible = occlusion.nearestVisiblePoint(on: triangle, cursor: point, radius: radius,
                                                                  covers: covers, tolerance: surfaceTolerance) else { continue }
                let position = SIMD2(visible.x, visible.y)
                let distance = simd_distance(point, position)
                nearestKnown = min(nearestKnown, distance)
                record(Hit(selection: hit.selection, ordinal: hit.ordinal, distance: distance,
                           depth: visible.z, location: position), visibilityChecked: true)
            }
        }
        let visible = nearestByEntity.values
        guard let nearest = visible.map(\.distance).min() else { return nil }
        let tied = visible.filter { $0.distance <= nearest + 1 }
        guard let frontmost = tied.map(\.depth).min() else { return nil }
        let drawOrder = Dictionary(uniqueKeysWithValues: bodies.enumerated().map { ($0.element.version, $0.offset) })
        let chosen = tied.filter { $0.depth <= frontmost + surfaceTolerance }.min { left, right in
            if left.priority != right.priority { return left.priority < right.priority }
            if case .solid(let a) = left.selection, case .solid(let b) = right.selection, a.version != b.version {
                // Metal accepts equal depth, so the last body drawn covers an
                // earlier body where their surfaces coincide.
                return (drawOrder[a.version] ?? -1) > (drawOrder[b.version] ?? -1)
            }
            return left.ordinal < right.ordinal
        }
        guard let chosen else { return nil }
        guard case .solid(var hit) = chosen.selection else { return chosen.selection }
        if hit.kind != .body { hit.meshOrdinal = UInt32(chosen.ordinal) }
        if hit.kind == .face || hit.kind == .body {
            let clip = SIMD4(2 * chosen.location.x / viewportSize.x - 1,
                             2 * chosen.location.y / viewportSize.y - 1, chosen.depth, 1)
            let local = centered.inverse * clip
            if abs(local.w) > 1e-8 {
                hit.location = camera.center + SIMD3(local.x, local.y, local.z) / local.w
            }
        }
        return .solid(hit)
    }

    private static func closestPoint(on a: SIMD3<Double>, _ b: SIMD3<Double>, to point: SIMD2<Double>) -> SIMD3<Double> {
        let v = SIMD2(b.x - a.x, b.y - a.y), origin = SIMD2(a.x, a.y)
        let lengthSquared = simd_length_squared(v)
        guard lengthSquared > 0 else { return a.z <= b.z ? a : b }
        let t = min(1, max(0, simd_dot(point - origin, v) / lengthSquared))
        return a + t * (b - a)
    }
}
