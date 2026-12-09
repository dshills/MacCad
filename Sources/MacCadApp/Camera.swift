import CoreGraphics
import simd

struct Camera: Equatable {
    enum Projection: String, CaseIterable {
        case orthographic = "Orthographic", perspective = "Perspective"
        var perspectiveAmount: Float { self == .perspective ? 1 : 0 }
    }
    enum Orientation: String, CaseIterable {
        case isometric = "Isometric", front = "Front", back = "Back", left = "Left", right = "Right"
        case top = "Top", bottom = "Bottom"

        var angles: SIMD2<Float> {
            switch self {
            case .isometric: return SIMD2(-.pi / 4, asin(1 / sqrt(3.0)))
            case .front: return SIMD2(-.pi / 2, 0)
            case .back: return SIMD2(.pi / 2, 0)
            case .left: return SIMD2(.pi, 0)
            case .right: return .zero
            case .top: return SIMD2(-.pi / 2, .pi / 2)
            case .bottom: return SIMD2(-.pi / 2, -.pi / 2)
            }
        }

        var faceNormal: SIMD3<Float>? {
            switch self {
            case .isometric: nil
            case .front: SIMD3(0, -1, 0)
            case .back: SIMD3(0, 1, 0)
            case .left: SIMD3(-1, 0, 0)
            case .right: SIMD3(1, 0, 0)
            case .top: SIMD3(0, 0, 1)
            case .bottom: SIMD3(0, 0, -1)
            }
        }
    }

    var projection = Projection.orthographic {
        didSet { perspectiveAmount = projection.perspectiveAmount }
    }
    private(set) var perspectiveAmount: Float = 0
    var angles = Orientation.isometric.angles
    private(set) var center = SIMD3<Double>.zero
    private(set) var radius: Float = 26
    private(set) var scale: Float = 1
    var eyeDirection: SIMD3<Float> { basis.2 }

    var standardOrientation: Orientation? {
        let eye = eyeDirection
        return Orientation.allCases.first { orientation in
            if let normal = orientation.faceNormal { return simd_distance(eye, normal) < 1e-4 }
            let delta = angles - orientation.angles
            return abs(delta.x.remainder(dividingBy: 2 * .pi)) < 1e-4 && abs(delta.y) < 1e-4
        }
    }

    func projectedOffset(_ vector: SIMD3<Float>) -> SIMD2<Float> {
        let (right, up, _) = basis
        return SIMD2(simd_dot(vector, right), simd_dot(vector, up))
    }

    static func turn(from start: SIMD2<Float>, to destination: SIMD2<Float>, progress: Float) -> SIMD2<Float> {
        if progress >= 1 { return destination }
        let yaw = (destination.x - start.x).remainder(dividingBy: 2 * .pi)
        return start + SIMD2(yaw, destination.y - start.y) * eased(progress)
    }

    static func angles(facing normal: SIMD3<Double>) -> SIMD2<Float> {
        let horizontal = hypot(normal.x, normal.y)
        if horizontal < 1e-8 { return normal.z >= 0 ? Orientation.top.angles : Orientation.bottom.angles }
        return SIMD2(Float(atan2(normal.y, normal.x)), Float(atan2(normal.z, horizontal)))
    }

    mutating func interpolateProjection(to destination: Projection, from start: Float, progress: Float) {
        projection = destination
        if progress < 1 {
            perspectiveAmount = start + (perspectiveAmount - start) * Self.eased(progress)
        }
    }

    private static func eased(_ progress: Float) -> Float {
        let t = max(0, progress)
        return t * t * (3 - 2 * t)
    }

    mutating func fit(minimum: SIMD3<Double>?, maximum: SIMD3<Double>?) {
        if let minimum, let maximum {
            center = (minimum + maximum) * 0.5
            radius = max(0.001, simd_length(SIMD3<Float>(maximum - minimum)) * 0.5)
        } else {
            center = .zero
            radius = 26
        }
        scale = 1
    }

    mutating func fit(minimum: SIMD3<Double>, maximum: SIMD3<Double>, viewport: CGSize, region: CGRect) {
        fit(minimum: minimum, maximum: maximum)
        let span = min(region.width, region.height)
        guard span > 0, viewport.width > 0, viewport.height > 0 else { return }
        scale = Float(min(viewport.width, viewport.height) / span)
        // Keep one camera for both panes and center the cut in the section pane.
        pan(horizontal: Float(region.midX - viewport.width / 2), vertical: Float(region.midY - viewport.height / 2),
            viewport: viewport)
    }

    mutating func orbit(horizontal: Float, vertical: Float) {
        angles.x -= horizontal * 0.009
        angles.y = min(.pi / 2, max(-.pi / 2, angles.y + vertical * 0.009))
    }

    mutating func zoom(_ amount: Float, anchoredAt anchor: CGPoint, in viewport: CGSize,
                       aspect renderAspect: Float? = nil, projection: Projection? = nil,
                       surface: SIMD3<Double>? = nil) {
        guard amount.isFinite else { return }
        let nextScale = min(25, max(0.08, scale * exp(-amount)))
        guard nextScale != scale else { return }
        let aspect = renderAspect ?? Float(viewport.width / viewport.height)
        if viewport.width > 0, viewport.height > 0, aspect.isFinite, aspect > 0 {
            let initialHeight = halfHeight(aspect)
            let finalHeight = halfHeight(aspect, at: nextScale)
            let slope = lensSlope(projection)
            let (right, up, direction) = basis
            let towardEye = SIMD3<Double>(direction)
            var depthShift = 0.0
            if let surface, slope > 0 {
                let depth = simd_dot(surface - center, towardEye)
                let range = clipDepthRange(inverseDistance: slope / finalHeight)
                let padding = Double(radius) * 1e-5
                let scaled = depth * Double(nextScale) / Double(scale)
                let finalDepth = min(Double(range.upperBound) - padding, max(Double(range.lowerBound) + padding, scaled))
                depthShift = depth - finalDepth
            }
            // In perspective the apparent scale is proportional to the inverse
            // of height minus depth times slope. Move along the cursor ray so
            // the near plane does not cut through the surface during zoom.
            let lateral = Double(initialHeight) - Double(finalHeight) - depthShift * Double(slope)
            let x = (2 * Double(anchor.x / viewport.width) - 1) * Double(aspect)
            let y = 2 * Double(anchor.y / viewport.height) - 1
            center += (x * SIMD3<Double>(right) + y * SIMD3<Double>(up)) * lateral + towardEye * depthShift
        }
        scale = nextScale
    }

    mutating func pan(horizontal: Float, vertical: Float, viewport: CGSize) {
        guard viewport.width > 0, viewport.height > 0 else { return }
        let (right, up, _) = basis
        let aspect = Float(viewport.width / viewport.height)
        let unitsPerPoint = 2 * halfHeight(aspect) / Float(viewport.height)
        center += SIMD3<Double>((-horizontal * right + vertical * up) * unitsPerPoint)
    }

    private var basis: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let yaw = angles.x
        let pitch = angles.y
        let direction = SIMD3(cos(yaw) * cos(pitch), sin(yaw) * cos(pitch), sin(pitch))
        let right = SIMD3(-sin(yaw), cos(yaw), 0)
        return (right, simd_cross(direction, right), direction)
    }

    private func halfHeight(_ aspect: Float, at scale: Float? = nil) -> Float {
        radius * 1.14 * (scale ?? self.scale) / min(1, aspect)
    }

    private func lensSlope(_ projection: Projection?) -> Float {
        (projection?.perspectiveAmount ?? perspectiveAmount) * tan(Float.pi / 10)
    }

    private func clipDepthRange(inverseDistance: Float) -> ClosedRange<Float> {
        let minimumEyeClearance = radius * 0.001
        let preferredNear = radius * 2
        let near = inverseDistance * (preferredNear + minimumEyeClearance) <= 1
            ? preferredNear : 1 / inverseDistance - minimumEyeClearance
        return -(radius * 3)...near
    }

    func matrix(aspect: Float, projection: Projection? = nil,
                relativeTo origin: SIMD3<Double> = .zero) -> simd_float4x4 {
        let (right, up, direction) = basis
        let halfHeight = halfHeight(aspect)
        let relativeCenter = SIMD3<Float>(center - origin)
        let view = simd_float4x4(columns: (
            SIMD4(right.x, up.x, direction.x, 0),
            SIMD4(right.y, up.y, direction.y, 0),
            SIMD4(right.z, up.z, direction.z, 0),
            SIMD4(-simd_dot(right, relativeCenter), -simd_dot(up, relativeCenter), -simd_dot(direction, relativeCenter), 1)
        ))
        // At the focus plane, w stays at one for every lens. Changing its slope
        // keeps the framing at that plane while moving the perspective eye.
        let inverseDistance = lensSlope(projection) / halfHeight
        let range = clipDepthRange(inverseDistance: inverseDistance)
        let near = range.upperBound, far = -range.lowerBound
        let depth = (1 + far * inverseDistance) / (near + far)
        let lens = simd_float4x4(columns: (
            SIMD4(1 / (halfHeight * aspect), 0, 0, 0),
            SIMD4(0, 1 / halfHeight, 0, 0),
            SIMD4(0, 0, -depth, -inverseDistance),
            SIMD4(0, 0, near * depth, 1)
        ))
        return lens * view
    }

    func screenPoint(_ world: SIMD3<Double>, matrix: simd_float4x4, size: CGSize) -> CGPoint? {
        let clip = matrix * SIMD4(SIMD3<Float>(world - center), 1)
        guard clip.w > 0, clip.z >= 0, clip.z <= clip.w else { return nil }
        let ndc = clip / clip.w
        return CGPoint(x: CGFloat((ndc.x + 1) / 2) * size.width, y: CGFloat((1 - ndc.y) / 2) * size.height)
    }

    func point(onPlaneAt origin: SIMD3<Double>, normal: SIMD3<Double>, under screen: CGPoint,
               size: CGSize, matrix: simd_float4x4) -> SIMD3<Double>? {
        guard CGRect(origin: .zero, size: size).contains(screen) else { return nil }
        let inverse = ViewportClip.preciseTransform(matrix).inverse
        let x = 2 * Double(screen.x / size.width) - 1
        let y = 1 - 2 * Double(screen.y / size.height)
        func worldOffset(at depth: Double) -> SIMD3<Double> {
            let h = inverse * SIMD4(x, y, depth, 1)
            return SIMD3(h.x, h.y, h.z) / h.w
        }
        let near = worldOffset(at: 0), ray = worldOffset(at: 1) - near
        let facing = simd_dot(ray, normal)
        guard abs(facing) > simd_length(ray) * 1e-6 else { return nil }
        let distance = simd_dot((origin - center) - near, normal) / facing
        guard (0...1).contains(distance) else { return nil }
        return center + (near + distance * ray)
    }
}

enum ViewportClip {
    static let frustum: [SIMD4<Double>] = [
        SIMD4(1, 0, 0, 1), SIMD4(-1, 0, 0, 1), SIMD4(0, 1, 0, 1),
        SIMD4(0, -1, 0, 1), SIMD4(0, 0, 1, 0), SIMD4(0, 0, -1, 1)
    ]

    static func preciseTransform(_ matrix: simd_float4x4) -> simd_double4x4 {
        let columns = matrix.columns
        return simd_double4x4(columns: (SIMD4<Double>(columns.0), SIMD4<Double>(columns.1),
                                       SIMD4<Double>(columns.2), SIMD4<Double>(columns.3)))
    }

    static func segment(_ start: SIMD4<Double>, _ end: SIMD4<Double>,
                        against planes: [SIMD4<Double>]) -> (SIMD4<Double>, SIMD4<Double>)? {
        var a = start, b = end
        for plane in planes {
            let da = simd_dot(a, plane), db = simd_dot(b, plane)
            if da < 0 && db < 0 { return nil }
            if da < 0 { a = intersection(a, b, da, db) }
            else if db < 0 { b = intersection(a, b, da, db) }
        }
        return (a, b)
    }

    static func polygon(_ input: [SIMD4<Double>], against planes: [SIMD4<Double>]) -> [SIMD4<Double>] {
        var polygon = input
        for plane in planes {
            guard var previous = polygon.last else { break }
            let vertices = polygon
            polygon.removeAll(keepingCapacity: true)
            var priorDistance = simd_dot(previous, plane)
            for vertex in vertices {
                let distance = simd_dot(vertex, plane)
                if (priorDistance >= 0) != (distance >= 0) {
                    polygon.append(intersection(previous, vertex, priorDistance, distance))
                }
                if distance >= 0 { polygon.append(vertex) }
                previous = vertex
                priorDistance = distance
            }
        }
        return polygon
    }

    static func intersection(_ a: SIMD4<Double>, _ b: SIMD4<Double>, _ da: Double, _ db: Double) -> SIMD4<Double> {
        a + (b - a) * (da / (da - db))
    }
}

struct ViewportDivider {
    let column: Int
    let fraction: Double

    init?(_ split: Double?, drawableWidth: Int) {
        guard let split, split.isFinite, drawableWidth > 1 else { return nil }
        let width = Double(drawableWidth)
        column = min(drawableWidth - 1, max(1, Int(min(1, max(0, split)) * width)))
        fraction = Double(column) / width
    }

    func isBlueprint(atX x: Double, width: Double) -> Bool { x >= fraction * width }
}
