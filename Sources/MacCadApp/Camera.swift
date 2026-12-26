import CoreGraphics
import Foundation
import MacCadCore
import MacCadSketch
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
            case .isometric: SIMD2(-.pi / 4, asin(1 / sqrt(3.0))); case .front: SIMD2(-.pi / 2, 0); case .back: SIMD2(.pi / 2, 0)
            case .left: SIMD2(.pi, 0); case .right: .zero; case .top: SIMD2(-.pi / 2, .pi / 2); case .bottom: SIMD2(-.pi / 2, -.pi / 2)
            }
        }

        var faceNormal: SIMD3<Float>? {
            switch self {
            case .isometric: nil; case .front: SIMD3(0, -1, 0); case .back: SIMD3(0, 1, 0)
            case .left: SIMD3(-1, 0, 0); case .right: SIMD3(1, 0, 0); case .top: SIMD3(0, 0, 1); case .bottom: SIMD3(0, 0, -1)
            }
        }
    }

    var projection = Projection.orthographic { didSet { perspectiveAmount = projection.perspectiveAmount } }
    private(set) var perspectiveAmount: Float = 0
    // Mounted playback transports the screen axes as well as the line of sight.
    // Ordinary view commands always return to the horizon-up CAD convention.
    private var mountedRight: SIMD3<Float>?
    var angles = Orientation.isometric.angles { didSet { mountedRight = nil } }
    private(set) var center = SIMD3<Double>.zero
    private(set) var radius: Float = 26
    private(set) var scale: Float = 1
    var eyeDirection: SIMD3<Float> { basis.2 }

    /// Degrees from +X towards +Y and above the XY plane. Retain the
    /// azimuth at the poles because it still controls the screen's up axis.
    var orbitDegrees: SIMD2<Double> {
        let turn = angles.x.truncatingRemainder(dividingBy: 2 * .pi)
        let wrapped = turn > .pi ? turn - 2 * .pi : turn < -.pi ? turn + 2 * .pi : turn
        return SIMD2(Double(wrapped / .pi) * 180, Double(angles.y / .pi) * 180)
    }

    static func orbitAngles(azimuth: Double, elevation: Double) -> SIMD2<Float>? {
        guard (-180...180).contains(azimuth), (-90...90).contains(elevation) else { return nil }
        return SIMD2(Float(azimuth / 180), Float(elevation / 180)) * .pi
    }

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

    mutating func rebase(by transform: AssemblyRigidPose, preservingRoll: Bool = false) {
        let right = basis.0
        let facing = transform.rotation.act(SIMD3<Double>(eyeDirection))
        center = transform.point(center)
        angles = Self.angles(facing: facing)
        if preservingRoll {
            mountedRight = SIMD3<Float>(transform.rotation.act(SIMD3<Double>(right)))
        }
    }

    mutating func interpolateProjection(to destination: Projection, from start: Float, progress: Float) {
        projection = destination
        if progress < 1 { perspectiveAmount = start + (perspectiveAmount - start) * Self.eased(progress) }
    }

    private static func eased(_ progress: Float) -> Float { let t = max(0, progress); return t * t * (3 - 2 * t) }

    mutating func fit(minimum: SIMD3<Double>?, maximum: SIMD3<Double>?) {
        if let minimum, let maximum {
            center = (minimum + maximum) * 0.5
            radius = max(0.001, simd_length(SIMD3<Float>(maximum - minimum)) * 0.5)
        } else {
            center = .zero; radius = 26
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

    /// Fit the displayed mesh, including section crossings, into a 16:9 image.
    func framedForHD(_ bodies: [EvaluatedBody], offsets: [CADID: SIMD3<Double>],
                     section: ViewportSection?, fill: Double) -> Camera? {
        framed(bodies, offsets: offsets, section: section, fill: fill, aspect: 16.0 / 9, includeTravel: false)
    }

    private func orbitScale(radius r: Double, halfZ z: Double, aspect: Double, fill: Double, slope: Double) -> Float {
        let s = abs(sin(Double(angles.y))), c = abs(cos(Double(angles.y)))
        let height = max(r / aspect, r * s + z * c) / fill + slope * (r * c + z * s)
        return max(0.08, Float(height) / halfHeight(Float(aspect), at: 1))
    }

    /// Fit the whole swept cylinder once so a turntable never changes zoom mid-shot.
    func framedForTurntable(_ bodies: [EvaluatedBody], offsets: [CADID: SIMD3<Double>]) -> Camera {
        guard !bodies.isEmpty else { return self }
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        for body in bodies {
            let offset = offsets[body.id] ?? .zero
            low = simd_min(low, body.scene.properties.minimum + offset)
            high = simd_max(high, body.scene.properties.maximum + offset)
        }
        var result = self
        result.fit(minimum: low, maximum: high)
        var radiusXY = 0.0
        for body in bodies {
            let origin = body.scene.mesh.origin + (offsets[body.id] ?? .zero) - result.center
            for vertex in body.scene.mesh.vertices {
                let p = origin + vertex.position
                radiusXY = max(radiusXY, p.x * p.x + p.y * p.y)
            }
        }
        result.scale = result.orbitScale(radius: sqrt(radiusXY), halfZ: (high.z - low.z) * 0.5,
                                         aspect: 16.0 / 9, fill: 0.92, slope: Double(lensSlope(nil)))
        return result
    }

    /// Every translated corner travels on a segment. Fitting both endpoints
    /// keeps the camera fixed while scrubbing, even if groups cross paths.
    func framedForExplosion(_ bodies: [EvaluatedBody], offsets: [CADID: SIMD3<Double>], viewport: CGSize?) -> Camera? {
        // Before the first layout, fit inside the shorter viewport dimension.
        let aspect = viewport.flatMap { $0.width > 0 && $0.height > 0 ? $0.width / $0.height : nil } ?? 1
        return framed(bodies, offsets: offsets, section: nil, fill: 0.9, aspect: aspect, includeTravel: true)
    }

    func framedForMotor(_ bodies: [EvaluatedBody], travel: [CADID: MotorDrive.Motion], aspect: Double,
                        trackExtrema: [CADID: [MotorDrive.Motion]] = [:], orbit: Bool = false) -> Camera? {
        framed(bodies, offsets: travel.mapValues(\.translation), section: nil, fill: 0.9,
               aspect: aspect, includeTravel: true, rotations: travel, trackExtrema: trackExtrema, orbit: orbit)
    }

    /// Studio studies keep only display meshes between measuring and rendering.
    func framedForHD(meshes: [(DisplayMesh, SIMD3<Double>)], fill: Double) -> Camera? {
        framed([], offsets: [:], section: nil, fill: fill, aspect: 16.0 / 9, includeTravel: false, meshes: meshes)
    }

    func framedForPreview(_ bodies: [EvaluatedBody], offsets: [CADID: SIMD3<Double>], section: ViewportSection?,
                          aspect: Double, fill: Double) -> Camera? {
        framed(bodies, offsets: offsets, section: section, fill: fill, aspect: aspect, includeTravel: false)
    }

    private func framed(_ bodies: [EvaluatedBody], offsets: [CADID: SIMD3<Double>],
                        section: ViewportSection?, fill: Double, aspect: Double, includeTravel: Bool,
                        rotations: [CADID: MotorDrive.Motion] = [:], trackExtrema: [CADID: [MotorDrive.Motion]] = [:],
                        meshes: [(DisplayMesh, SIMD3<Double>)] = [], orbit: Bool = false) -> Camera? {
        guard (0.5...0.96).contains(fill) else { return nil }
        // Subtract the displayed origin before projecting onto the camera's Float basis.
        guard let origin = bodies.first.map({ $0.scene.mesh.origin + (offsets[$0.id] ?? .zero) }) ?? meshes.first.map({ $0.0.origin + $0.1 }) else {
            return nil
        }
        // With a moving camera take the swept extrema in world axes first.
        // The initial view alone can clip long parts halfway around the orbit.
        let axes = orbit ? (SIMD3<Float>(1,0,0), SIMD3<Float>(0,1,0), SIMD3<Float>(0,0,1)) : basis
        let right = SIMD3<Double>(axes.0), up = SIMD3<Double>(axes.1), eye = SIMD3<Double>(axes.2)
        let slope = Double(lensSlope(projection))
        let limits = SIMD2(aspect * fill, fill)
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        var lower = SIMD2<Double>(repeating: .infinity), upper = -lower
        func include(_ point: SIMD3<Double>) {
            let p = point - origin
            let xyz = SIMD3(simd_dot(p, right), simd_dot(p, up), simd_dot(p, eye))
            low = simd_min(low, xyz)
            high = simd_max(high, xyz)
            // In perspective each point must satisfy |x - cx| <= limit * (halfHeight - slope * depth).
            let xy = SIMD2(xyz.x, xyz.y), shift = limits * (slope * xyz.z)
            lower = simd_min(lower, xy - shift)
            upper = simd_max(upper, xy + shift)
        }
        // Fit each swept arc against the same linear bounds as include(), including
        // the slanted planes of a perspective camera. A full turn ends at its start.
        var directions = [right, up, eye]
        if slope != 0 {
            let dx = eye * (limits.x * slope), dy = eye * (limits.y * slope)
            directions += [right + dx, right - dx, up + dy, up - dy]
        }
        func includeArc(_ point: SIMD3<Double>, _ motion: MotorDrive.Motion) {
            let axis = motion.axis
            let center = motion.pivot + axis * simd_dot(point - motion.pivot, axis)
            let radial = point - center
            let tangent = simd_cross(axis, radial) * (motion.angle < 0 ? -1.0 : 1.0)
            let sweep = min(abs(motion.angle), 2 * .pi)
            func at(_ angle: Double) -> SIMD3<Double> {
                center + radial * cos(angle) + tangent * sin(angle)
            }
            include(at(sweep))
            for direction in directions {
                // Projection onto each direction is A cos(t) + B sin(t) plus a constant.
                let a = simd_dot(radial, direction), b = simd_dot(tangent, direction)
                guard a != 0 || b != 0 else { continue }
                var first = atan2(b, a)
                if first < 0 { first += .pi }
                if first <= sweep { include(at(first)) }
                if first + .pi <= sweep { include(at(first + .pi)) }
            }
        }
        func includeMesh(_ mesh: DisplayMesh, at base: SIMD3<Double>) {
            for vertex in mesh.vertices { include(base + vertex.position) }
            for point in mesh.edgePoints { include(base + point) }
        }
        // Material studies reuse vertex buffers across panels. Bound each distinct
        // placement once, retaining first-seen order and the original projection.
        struct Placement: Hashable { let buffer: UUID; let origin: SIMD3<Double> }
        var covered = Set<Placement>()
        for (mesh, offset) in meshes {
            let base = mesh.origin + offset
            if covered.insert(Placement(buffer: mesh.bufferID, origin: base)).inserted {
                includeMesh(mesh, at: base)
            }
        }
        for body in bodies {
            let mesh = body.scene.mesh
            if includeTravel {
                let offset = offsets[body.id] ?? .zero, rotation = rotations[body.id], bounds = body.scene.properties
                for mask in 0..<8 {
                    let point = SIMD3(mask & 1 == 0 ? bounds.minimum.x : bounds.maximum.x,
                                      mask & 2 == 0 ? bounds.minimum.y : bounds.maximum.y,
                                      mask & 4 == 0 ? bounds.minimum.z : bounds.maximum.z)
                    if let rotation, let carrier = rotation.carrierPivot {
                        // The two rotations can peak at different times. Bound both
                        // circles even when the final pose coincides with the start.
                        let axis = rotation.axis, center = carrier + axis * simd_dot(point - carrier, axis)
                        let radius = simd_length(simd_cross(rotation.pivot - carrier, axis)) + simd_length(simd_cross(point - rotation.pivot, axis))
                        for direction in directions {
                            let radial = direction - axis * simd_dot(direction, axis)
                            if simd_length_squared(radial) > 0 {
                                let extent = radius * simd_normalize(radial)
                                include(center + extent); include(center - extent)
                            }
                        }
                        continue
                    }
                    include(point)
                    if offset != .zero { include(point + offset) }
                    if let rotation, rotation.angle != 0 { includeArc(point, rotation) }
                    for extreme in trackExtrema[body.id] ?? [] {
                        if extreme.angle != 0 { includeArc(point, extreme) } else { include(point + extreme.translation) }
                    }
                }
            } else if let section { section.includeVisibleExtrema(of: mesh, in: include) }
            else { includeMesh(mesh, at: mesh.origin + (offsets[body.id] ?? .zero)) }
        }
        guard low.x.isFinite else { return nil }
        if orbit {
            var result = self
            result.fit(minimum: origin + low, maximum: origin + high)
            let half = (high - low) / 2
            result.scale = result.orbitScale(radius: hypot(half.x, half.y), halfZ: half.z, aspect: aspect, fill: fill, slope: slope)
            return result
        }
        let mid = (upper + lower) / 2, depth = (low.z + high.z) / 2
        let heights = (upper - lower) / (2 * limits)
        var result = self
        result.center = origin + mid.x * right + mid.y * up + depth * eye
        result.radius = max(0.001, Float(simd_length(high - low) / 2))
        let height = max(heights.x, heights.y) - slope * depth
        let nearLimit = slope * (high.z - depth + 0.002 * Double(result.radius))
        result.scale = max(0.08, Float(max(height, nearLimit)) / result.halfHeight(Float(aspect), at: 1))
        return result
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
            let initialHeight = halfHeight(aspect), finalHeight = halfHeight(aspect, at: nextScale)
            let slope = lensSlope(projection)
            let (right, up, direction) = basis
            let towardEye = SIMD3<Double>(direction)
            var depthShift = 0.0
            if let surface, slope > 0 {
                let depth = simd_dot(surface - center, towardEye)
                let range = clipDepthRange(inverseDistance: slope / finalHeight)
                let padding = Double(radius) * 1e-5
                let finalDepth = min(Double(range.upperBound) - padding,
                                     max(Double(range.lowerBound) + padding, depth * Double(nextScale) / Double(scale)))
                depthShift = depth - finalDepth
            }
            // Move along the cursor ray in perspective so the near plane never cuts the surface.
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
        let unitsPerPoint = 2 * halfHeight(Float(viewport.width / viewport.height)) / Float(viewport.height)
        center += SIMD3<Double>((-horizontal * right + vertical * up) * unitsPerPoint)
    }

    private var basis: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>) {
        let yaw = angles.x, pitch = angles.y
        let direction = SIMD3(cos(yaw) * cos(pitch), sin(yaw) * cos(pitch), sin(pitch))
        let right = mountedRight ?? SIMD3(-sin(yaw), cos(yaw), 0)
        return (right, simd_cross(direction, right), direction)
    }

    private func halfHeight(_ aspect: Float, at scale: Float? = nil) -> Float {
        radius * 1.14 * (scale ?? self.scale) / min(1, aspect)
    }

    func orthographicPointsPerMillimeter(in size: CGSize, aspect: Float) -> Double {
        let height = Double(halfHeight(aspect))
        return max(Double(size.width) / Double(aspect), Double(size.height)) / (2 * height)
    }

    // The CAD camera uses a 36° vertical field of view, about 37 mm on a 24 mm gate.
    // Use a transient scale so the saved modeling camera never changes its lens.
    private var lensScale: Float = 1
    func studioLens(_ settings: StudioSettings?) -> Self {
        var result = self
        result.lensScale = Float(37 / (settings?.focalLengthMM ?? 37))
        return result
    }

    private func lensSlope(_ projection: Projection?) -> Float {
        (projection?.perspectiveAmount ?? perspectiveAmount) * tan(Float.pi / 10) * lensScale
    }

    private func clipDepthRange(inverseDistance: Float) -> ClosedRange<Float> {
        let clearance = radius * 0.001, preferredNear = radius * 2
        let near = inverseDistance * (preferredNear + clearance) <= 1 ? preferredNear : 1 / inverseDistance - clearance
        return -(radius * 3)...near
    }

    func matrix(aspect: Float, projection: Projection? = nil, relativeTo origin: SIMD3<Double> = .zero) -> simd_float4x4 {
        let (right, up, direction) = basis
        let halfHeight = halfHeight(aspect), relativeCenter = SIMD3<Float>(center - origin)
        let view = simd_float4x4(columns: (
            SIMD4(right.x, up.x, direction.x, 0), SIMD4(right.y, up.y, direction.y, 0),
            SIMD4(right.z, up.z, direction.z, 0),
            SIMD4(-simd_dot(right, relativeCenter), -simd_dot(up, relativeCenter), -simd_dot(direction, relativeCenter), 1)
        ))
        // At the focus plane w stays 1 for every lens, keeping framing stable while moving the eye.
        let inverseDistance = lensSlope(projection) / halfHeight
        let range = clipDepthRange(inverseDistance: inverseDistance)
        let near = range.upperBound, far = -range.lowerBound
        let depth = (1 + far * inverseDistance) / (near + far)
        let lens = simd_float4x4(columns: (
            SIMD4(1 / (halfHeight * aspect), 0, 0, 0), SIMD4(0, 1 / halfHeight, 0, 0),
            SIMD4(0, 0, -depth, -inverseDistance), SIMD4(0, 0, near * depth, 1)
        ))
        return lens * view
    }

    func screenPoint(_ world: SIMD3<Double>, matrix: simd_float4x4, size: CGSize) -> CGPoint? {
        ViewportClip.screenPoint(SIMD4<Double>(matrix * SIMD4(SIMD3<Float>(world - center), 1)), size: size, clipDepth: true)
    }

    func mayShow(minimum: SIMD3<Double>, maximum: SIMD3<Double>, aspect: Float, projection: Projection? = nil) -> Bool {
        let transform = ViewportClip.preciseTransform(matrix(aspect: aspect, projection: projection, relativeTo: center))
        let lower = minimum - center, upper = maximum - center
        // Reframe only when one frustum plane excludes the entire box.
        return ViewportClip.frustum.allSatisfy { plane in
            let local = transform.transpose * plane
            let farthest = SIMD4(local.x >= 0 ? upper.x : lower.x,
                                 local.y >= 0 ? upper.y : lower.y,
                                 local.z >= 0 ? upper.z : lower.z, 1)
            return simd_dot(farthest, local) >= 0
        }
    }

    func point(onPlaneAt origin: SIMD3<Double>, normal: SIMD3<Double>, under screen: CGPoint,
               size: CGSize, matrix: simd_float4x4) -> SIMD3<Double>? {
        guard CGRect(origin: .zero, size: size).contains(screen) else { return nil }
        let inverse = ViewportClip.preciseTransform(matrix).inverse
        let x = 2 * Double(screen.x / size.width) - 1, y = 1 - 2 * Double(screen.y / size.height)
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

extension Camera {
    // Match the hand-authored endpoints. Travel the short way across yaw
    // zero, ease in log-space for zoom, and glide between projections.
    static func move(from start: Self, to end: Self, progress: Float) -> Self {
        if progress <= 0 { return start }
        if progress >= 1 { return end }
        let t = eased(progress)
        var result = start
        result.angles = turn(from: start.angles, to: end.angles, progress: progress)
        result.center += (end.center - start.center) * Double(t)
        result.radius = exp(log(start.radius) + (log(end.radius) - log(start.radius)) * t)
        result.scale = exp(log(start.scale) + (log(end.scale) - log(start.scale)) * t)
        result.interpolateProjection(to: end.projection, from: start.perspectiveAmount, progress: progress)
        return result
    }

    init(savedPose: SavedCameraView.Pose) {
        self.init()
        angles = SIMD2(savedPose.yaw, savedPose.pitch); center = savedPose.center
        radius = savedPose.radius; scale = savedPose.scale
        projection = savedPose.projection == .perspective ? .perspective : .orthographic
        perspectiveAmount = projection.perspectiveAmount
    }

    func savedPose(studio: StudioSettings? = nil) throws -> SavedCameraView.Pose {
        try .init(yaw: angles.x, pitch: angles.y, center: center, radius: radius, scale: scale,
                  projection: projection == .perspective ? .perspective : .orthographic, studio: studio?.snapshot())
    }
}

enum ViewportClip {
    static let frustum: [SIMD4<Double>] = [
        SIMD4(1, 0, 0, 1), SIMD4(-1, 0, 0, 1), SIMD4(0, 1, 0, 1),
        SIMD4(0, -1, 0, 1), SIMD4(0, 0, 1, 0), SIMD4(0, 0, -1, 1)
    ]

    static func preciseTransform(_ matrix: simd_float4x4) -> simd_double4x4 {
        let c = matrix.columns
        return simd_double4x4(columns: (SIMD4<Double>(c.0), SIMD4<Double>(c.1), SIMD4<Double>(c.2), SIMD4<Double>(c.3)))
    }

    static func screenPoint(_ clip: SIMD4<Double>, size: CGSize, clipDepth: Bool = false) -> CGPoint? {
        guard clip.w > 0, !clipDepth || (clip.z >= 0 && clip.z <= clip.w) else { return nil }
        return CGPoint(x: (clip.x / clip.w + 1) * size.width / 2, y: (1 - clip.y / clip.w) * size.height / 2)
    }

    static func segment(_ start: SIMD4<Double>, _ end: SIMD4<Double>,
                        against planes: [SIMD4<Double>]) -> (SIMD4<Double>, SIMD4<Double>)? {
        var a = start, b = end
        for plane in planes {
            let da = simd_dot(a, plane), db = simd_dot(b, plane)
            if da < 0 && db < 0 { return nil }
            if da < 0 { a = intersection(a, b, da, db) } else if db < 0 { b = intersection(a, b, da, db) }
        }
        return (a, b)
    }

    static func forEachClippedTriangle(_ a: SIMD4<Double>, _ b: SIMD4<Double>, _ c: SIMD4<Double>,
                                       against planes: [SIMD4<Double>],
                                       _ visit: (SIMD4<Double>, SIMD4<Double>, SIMD4<Double>) -> Void) {
        var allInside = true
        for plane in planes {
            let da = simd_dot(a, plane), db = simd_dot(b, plane), dc = simd_dot(c, plane)
            if da < 0 && db < 0 && dc < 0 { return }
            if da < 0 || db < 0 || dc < 0 { allInside = false }
        }
        if allInside { visit(a, b, c); return }
        let clipped = polygon([a, b, c], against: planes)
        guard clipped.count >= 3 else { return }
        for index in 1..<(clipped.count - 1) { visit(clipped[0], clipped[index], clipped[index + 1]) }
    }

    static func polygon(_ input: [SIMD4<Double>], against planes: [SIMD4<Double>]) -> [SIMD4<Double>] {
        guard !input.isEmpty else { return [] }
        var polygon = input, next: [SIMD4<Double>] = []
        for plane in planes {
            var allInside = true, anyInside = false
            for vertex in polygon { if simd_dot(vertex, plane) >= 0 { anyInside = true } else { allInside = false } }
            if !anyInside { return [] }
            if allInside { continue }
            guard var previous = polygon.last else { break }
            next.removeAll(keepingCapacity: true)
            var priorDistance = simd_dot(previous, plane)
            for vertex in polygon {
                let distance = simd_dot(vertex, plane)
                if (priorDistance >= 0) != (distance >= 0) { next.append(intersection(previous, vertex, priorDistance, distance)) }
                if distance >= 0 { next.append(vertex) }
                previous = vertex; priorDistance = distance
            }
            swap(&polygon, &next)
        }
        return polygon
    }

    static func intersection(_ a: SIMD4<Double>, _ b: SIMD4<Double>, _ da: Double, _ db: Double) -> SIMD4<Double> {
        a + (b - a) * (da / (da - db))
    }
}

struct BlueprintWireStyle {
    static let featureHalfWidth: Float = 0.48
    static let tangentHalfWidth: Float = 0.35

    let backingScale: Float
    private let depthPerPoint: Float

    init(camera: Camera, drawableSize: CGSize, aspect: Float, backingScale: CGFloat) {
        let scale = min(4, max(1, backingScale.rounded()))
        self.backingScale = Float(scale)
        let size = CGSize(width: drawableSize.width / scale, height: drawableSize.height / scale)
        let density = camera.orthographicPointsPerMillimeter(in: size, aspect: aspect)
        depthPerPoint = 1 / (5 * camera.radius * Float(density))
    }

    func depthLift(halfWidth: Float) -> Float {
        // Give the stroke clearance over adjacent triangles on a slope.
        // Keep that clearance tied to the size of the stroke on screen.
        max(1e-6, halfWidth * depthPerPoint)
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

    func pane(in rect: CGRect, blueprint: Bool) -> CGRect {
        let panes = rect.divided(atDistance: rect.width * fraction, from: .minXEdge)
        return blueprint ? panes.remainder : panes.slice
    }
}
