import SwiftUI
import simd

/// Rotation rings in the same top-left viewport coordinates used by pointer routing.
struct BodyRotationHandles {
    typealias Axis = BodyPlacementHandles.Axis

    struct Segment {
        let start: CGPoint, end: CGPoint

        fileprivate func distance(from point: CGPoint) -> Double {
            let offset = SIMD2(Double(point.x - start.x), Double(point.y - start.y))
            let extent = SIMD2(Double(end.x - start.x), Double(end.y - start.y))
            let fraction = min(1, max(0, simd_dot(offset, extent) / simd_length_squared(extent)))
            return simd_length(offset - fraction * extent)
        }
    }

    struct Ring {
        let axis: Axis, labelPoint: CGPoint, segments: [Segment]
        fileprivate let plane: Plane
    }

    struct Drag {
        fileprivate let plane: Plane, projection: Projection
        fileprivate var lastAngle: Double, accumulated = 0.0

        /// Cumulative right-handed radians since pointer down, unwrapped across ±π.
        mutating func angle(to point: CGPoint) -> Double? {
            guard let angle = plane.angle(at: point, using: projection) else { return nil }
            accumulated += (angle - lastAngle).remainder(dividingBy: 2 * .pi)
            lastAngle = angle
            return accumulated
        }
    }

    let rings: [Ring]
    private let projection: Projection?

    init(camera: Camera, viewportSize: CGSize, pivot: SIMD3<Double>, axes: [SIMD3<Double>], aspect: Float? = nil,
         avoiding labelsToAvoid: [CGPoint] = []) {
        let size = viewportSize, viewport = CGRect(origin: .zero, size: size)
        guard axes.count == Axis.allCases.count,
              let matrix = BodyPlacementHandles.handleMatrix(camera: camera, size: size, aspect: aspect, minSize: 64) else {
            rings = []; projection = nil; return
        }
        let pivot = pivot - camera.center
        let projectedPivot = matrix * SIMD4(pivot, 1)
        guard let center = ViewportClip.screenPoint(projectedPivot, size: size, clipDepth: true),
              viewport.contains(center) else { rings = []; projection = nil; return }
        let projection = Projection(inverse: matrix.inverse, size: size)
        self.projection = projection
        guard let sightLine = projection.ray(at: center) else { rings = []; return }

        var result: [Ring] = []
        for axis in Axis.allCases {
            let direction = axes[axis.rawValue], length = simd_length(direction)
            guard length.isFinite, length > 0 else { continue }
            let normal = direction / length
            guard abs(simd_dot(sightLine.span, normal)) >= Plane.minimumFacing * sightLine.length else { continue }
            let u = simd_normalize(simd_cross(abs(normal.z) < 0.9 ? Axis.z.vector : Axis.y.vector, normal))
            let v = simd_cross(normal, u)
            let pixelsPerUnit = Self.screenScale(of: u, and: v, at: projectedPivot, matrix: matrix, size: size)
            guard pixelsPerUnit.isFinite, pixelsPerUnit > 0 else { continue }
            // Distinct radii leave both fields usable when their Euler axes coincide.
            let radius = (52.0 + 12 * Double(axis.rawValue)) / pixelsPerUnit
            let plane = Plane(pivot: pivot, normal: normal, u: u, v: v, radius: radius, screenCenter: center)
            let segments = Self.segments(for: plane, matrix: matrix, size: size)
            let labels = labelsToAvoid + result.map(\.labelPoint)
            let candidates = segments.map(\.start).filter { point in
                viewport.insetBy(dx: 12, dy: 12).contains(point)
                    && labels.allSatisfy { BodyPlacementHandles.distance($0, point) >= 23 }
                    && plane.angle(at: point, using: projection) != nil
            }
            guard let label = candidates.max(by: { BodyPlacementHandles.distance($0, center) < BodyPlacementHandles.distance($1, center) })
            else { continue }
            result.append(Ring(axis: axis, labelPoint: label, segments: segments, plane: plane))
        }
        rings = result
    }

    func hitTest(_ cursor: CGPoint) -> Axis? {
        guard cursor.x.isFinite, cursor.y.isFinite, let projection else { return nil }
        let available = rings.filter { $0.plane.angle(at: cursor, using: projection) != nil }
        if let label = available.first(where: { BodyPlacementHandles.distance($0.labelPoint, cursor) <= 10 }) { return label.axis }
        let nearby = available.compactMap { ring -> (Axis, Double)? in
            guard let distance = ring.segments.map({ $0.distance(from: cursor) }).min(), distance <= 7 else { return nil }
            return (ring.axis, distance)
        }.sorted { $0.1 < $1.1 }
        guard let nearest = nearby.first, nearby.count == 1 || nearby[1].1 - nearest.1 > 1.5 else { return nil }
        return nearest.0
    }

    func beginDrag(on axis: Axis, at cursor: CGPoint) -> Drag? {
        guard let projection, let ring = rings.first(where: { $0.axis == axis }),
              let angle = ring.plane.angle(at: cursor, using: projection) else { return nil }
        return Drag(plane: ring.plane, projection: projection, lastAngle: angle)
    }

    private static func screenScale(of u: SIMD3<Double>, and v: SIMD3<Double>, at point: SIMD4<Double>,
                                    matrix: simd_double4x4, size: CGSize) -> Double {
        func tangent(_ direction: SIMD3<Double>) -> SIMD2<Double> {
            let step = matrix * SIMD4(direction, 0)
            return SIMD2(Double(size.width) * 0.5 * (step.x - point.x / point.w * step.w),
                         Double(size.height) * 0.5 * (step.y - point.y / point.w * step.w)) / point.w
        }
        let a = tangent(u), b = tangent(v)
        // Largest screen stretch of the ring plane at its pivot, independent of basis choice.
        let aa = simd_length_squared(a), bb = simd_length_squared(b), ab = simd_dot(a, b)
        return sqrt((aa + bb + hypot(aa - bb, 2 * ab)) / 2)
    }

    private static func segments(for plane: Plane, matrix: simd_double4x4, size: CGSize) -> [Segment] {
        let samples = 64
        let perimeter = (0..<samples).map { index in
            let angle = Double(index) * (2 * .pi / Double(samples))
            return matrix * SIMD4(plane.pivot + plane.radius * (cos(angle) * plane.u + sin(angle) * plane.v), 1)
        }
        return perimeter.indices.compactMap { index in
            guard let (a, b) = ViewportClip.segment(perimeter[index], perimeter[(index + 1) % samples], against: ViewportClip.frustum),
                  let start = ViewportClip.screenPoint(a, size: size), let end = ViewportClip.screenPoint(b, size: size),
                  start != end else { return nil }
            return Segment(start: start, end: end)
        }
    }

    fileprivate struct Projection {
        let inverse: simd_double4x4, size: CGSize

        func ray(at point: CGPoint) -> (near: SIMD3<Double>, span: SIMD3<Double>, length: Double)? {
            let x = 2 * Double(point.x / size.width) - 1, y = 1 - 2 * Double(point.y / size.height)
            let near = inverse * SIMD4(x, y, 0, 1), far = inverse * SIMD4(x, y, 1, 1)
            guard near.w > 0, far.w > 0 else { return nil }
            let start = SIMD3(near.x, near.y, near.z) / near.w
            let span = SIMD3(far.x, far.y, far.z) / far.w - start, length = simd_length(span)
            return length.isFinite && length > 0 ? (start, span, length) : nil
        }
    }

    fileprivate struct Plane {
        static let minimumFacing = 0.07
        let pivot: SIMD3<Double>, normal: SIMD3<Double>, u: SIMD3<Double>, v: SIMD3<Double>
        let radius: Double, screenCenter: CGPoint

        func angle(at point: CGPoint, using projection: Projection) -> Double? {
            guard BodyPlacementHandles.distance(point, screenCenter) >= 4,
                  let ray = projection.ray(at: point) else { return nil }
            let facing = simd_dot(ray.span, normal)
            guard abs(facing) >= Self.minimumFacing * ray.length else { return nil }
            let fraction = simd_dot(pivot - ray.near, normal) / facing
            guard (0...1).contains(fraction) else { return nil }
            let radial = (ray.near - pivot) + fraction * ray.span
            let x = simd_dot(radial, u), y = simd_dot(radial, v)
            return hypot(x, y) >= 0.12 * radius ? atan2(y, x) : nil
        }
    }
}

struct BodyRotationHandleOverlay: View {
    let handles: BodyRotationHandles
    var activeAxis: BodyRotationHandles.Axis? = nil
    var activeAngle: Double? = nil
    @CurrentWorkspaceStyle private var style

    var body: some View {
        Canvas { context, size in
            for ring in handles.rings {
                let active = ring.axis == activeAxis
                let tint = ring.axis.tint(in: style).opacity(activeAxis == nil || active ? 1 : 0.6)
                let path = Path { p in for s in ring.segments { p.move(to: s.start); p.addLine(to: s.end) } }
                BodyPlacementHandles.strokeOutlined(path, in: context, tint: tint, width: active ? 3 : 2, style: style, lineJoin: .miter)
                BodyPlacementHandles.drawAxisBadge(in: context, at: ring.labelPoint, label: ring.axis.label, tint: tint, active: active, style: style)
            }
            if let activeAngle, let ring = handles.rings.first(where: { $0.axis == activeAxis }) {
                let degrees = (activeAngle * 180 / .pi).formatted(.number.precision(.fractionLength(0...1)))
                let value = context.resolve(Text(degrees + "°").font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(style.ink))
                let label = value.measure(in: size)
                let width = label.width + 12, height = label.height + 6, point = ring.labelPoint
                let x = point.x + width + 14 < size.width ? point.x + 12 : max(2, point.x - width - 12)
                let y = min(max(2, point.y - height / 2), size.height - height - 2)
                let box = CGRect(x: x, y: y, width: width, height: height)
                context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(style.paper))
                context.draw(value, at: CGPoint(x: box.midX, y: box.midY))
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
