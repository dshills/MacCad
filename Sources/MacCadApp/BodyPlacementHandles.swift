import SwiftUI
import simd

/// Top-left viewport coordinates shared by the overlay and AppKit pointer routing.
struct BodyPlacementHandles {
    enum Axis: Int, CaseIterable {
        case x, y, z

        var vector: SIMD3<Double> { var d = SIMD3<Double>.zero; d[rawValue] = 1; return d }
        var label: String { switch self { case .x: "X"; case .y: "Y"; case .z: "Z" } }
        func tint(in style: WorkspaceStyle) -> Color {
            switch self { case .x: style.invalid; case .y: style.valid; case .z: style.linear }
        }
    }

    struct Handle {
        let axis: Axis, start: CGPoint, tip: CGPoint
        fileprivate let projection: ProjectedAxis
    }

    struct Drag {
        fileprivate let projection: ProjectedAxis
        fileprivate let startCoordinate: Double

        /// Signed millimeters relative to the pointer-down sample in the frozen camera.
        func distance(to point: CGPoint) -> Double? { projection.coordinate(at: point).map { $0 - startCoordinate } }
    }

    let handles: [Handle]

    init(camera: Camera, center: SIMD3<Double>, size: CGSize, aspect: Float? = nil) {
        let viewport = CGRect(origin: .zero, size: size)
        guard let matrix = Self.handleMatrix(camera: camera, size: size, aspect: aspect) else { handles = []; return }
        let anchor = matrix * SIMD4(center - camera.center, 1)
        guard anchor.w.isFinite, let start = ViewportClip.screenPoint(anchor, size: size, clipDepth: true),
              viewport.contains(start) else { handles = []; return }

        let projections = Axis.allCases.compactMap { axis in
            ProjectedAxis(start: start, anchor: anchor, step: matrix * SIMD4(axis.vector, 0), size: size).map { (axis, $0) }
        }
        let maximumDerivative = projections.map(\.1.pixelDerivative).max() ?? 0
        let tipRegion = viewport.insetBy(dx: 14, dy: 14)
        // A nearly end-on axis cannot supply a stable displacement. Numeric
        // input remains available for any axis the camera cannot show.
        var result: [Handle] = []
        for (axis, projection) in projections where projection.pixelDerivative >= 0.05 * maximumDerivative {
            // Separate labels when a camera angle projects two axes along the same line.
            for length in [62.0, 38.0, 26.0] {
                let tip = projection.screenPoint(at: length)
                guard tipRegion.contains(tip), projection.coordinate(at: tip) != nil,
                      result.allSatisfy({ Self.distance($0.tip, tip) >= 23 }) else { continue }
                result.append(Handle(axis: axis, start: start, tip: tip, projection: projection))
                break
            }
        }
        handles = result
    }

    func axis(at point: CGPoint) -> Axis? {
        handles.min { Self.distance($0.tip, point) < Self.distance($1.tip, point) }
            .flatMap { Self.distance($0.tip, point) <= 13 ? $0.axis : nil }
    }

    func beginDrag(on axis: Axis, at point: CGPoint) -> Drag? {
        guard let handle = handles.first(where: { $0.axis == axis }),
              let start = handle.projection.coordinate(at: point) else { return nil }
        return Drag(projection: handle.projection, startCoordinate: start)
    }

    static func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat { hypot(first.x - second.x, first.y - second.y) }

    static func handleMatrix(camera: Camera, size: CGSize, aspect: Float?, minSize: CGFloat = 56) -> simd_double4x4? {
        let aspect = aspect ?? Float(size.width / size.height)
        guard size.width.isFinite, size.height.isFinite, size.width >= minSize, size.height >= minSize,
              aspect.isFinite, aspect > 0 else { return nil }
        return ViewportClip.preciseTransform(camera.matrix(aspect: aspect, relativeTo: camera.center))
    }

    static func strokeOutlined(_ path: Path, in context: GraphicsContext, tint: Color, width: CGFloat,
                               style: WorkspaceStyle, lineJoin: CGLineJoin = .round) {
        context.stroke(path, with: .color(style.paper), style: .init(lineWidth: width + 2, lineCap: .round, lineJoin: lineJoin))
        context.stroke(path, with: .color(tint), style: .init(lineWidth: width, lineCap: .round, lineJoin: lineJoin))
    }

    static func drawAxisBadge(in context: GraphicsContext, at point: CGPoint, label: String,
                              tint: Color, active: Bool, style: WorkspaceStyle) {
        let badge = Path(ellipseIn: CGRect(x: point.x - 9, y: point.y - 9, width: 18, height: 18))
        context.fill(badge, with: .color(style.paper))
        context.stroke(badge, with: .color(tint), lineWidth: active ? 2 : 1)
        context.draw(Text(label).font(.system(size: 11, weight: .semibold, design: .monospaced)).foregroundStyle(tint), at: point)
    }

    struct ProjectedAxis {
        let start: CGPoint, direction: SIMD2<Double>
        let pixelDerivative: Double, anchorW: Double, stepW: Double

        init?(start: CGPoint, anchor: SIMD4<Double>, step: SIMD4<Double>, size: CGSize) {
            // On the line C + tD, screen displacement is t * tangent / (C.w + tD.w).
            // Derive the tangent while positions are still relative to the Double camera center.
            let tangent = SIMD2(Double(size.width) * 0.5 * (step.x - anchor.x / anchor.w * step.w),
                               -Double(size.height) * 0.5 * (step.y - anchor.y / anchor.w * step.w))
            let magnitude = simd_length(tangent)
            guard magnitude.isFinite, magnitude > 0 else { return nil }
            self.start = start; direction = tangent / magnitude
            pixelDerivative = magnitude; anchorW = anchor.w; stepW = step.w
        }

        static func maxAxisDerivative(start: CGPoint, anchor: SIMD4<Double>, matrix: simd_double4x4, size: CGSize) -> Double {
            Axis.allCases.compactMap { ProjectedAxis(start: start, anchor: anchor, step: matrix * SIMD4($0.vector, 0), size: size)?.pixelDerivative }.max() ?? 0
        }

        func screenPoint(at pixels: Double) -> CGPoint {
            CGPoint(x: Double(start.x) + direction.x * pixels, y: Double(start.y) + direction.y * pixels)
        }

        func coordinate(at point: CGPoint) -> Double? {
            let pixels = simd_dot(SIMD2(Double(point.x - start.x), Double(point.y - start.y)), direction)
            let denominator = pixelDerivative - pixels * stepW
            // Reject the projective vanishing point and its opposite branch behind the eye.
            guard denominator > pixelDerivative * 1e-5 else { return nil }
            let coordinate = pixels * anchorW / denominator
            return coordinate.isFinite ? coordinate : nil
        }
    }
}

struct BodyPlacementHandleOverlay: View {
    let handles: BodyPlacementHandles
    var activeAxis: BodyPlacementHandles.Axis? = nil
    @CurrentWorkspaceStyle private var style

    var body: some View {
        Canvas { context, _ in
            for handle in handles.handles {
                let active = handle.axis == activeAxis, tint = handle.axis.tint(in: style)
                let dx = handle.tip.x - handle.start.x, dy = handle.tip.y - handle.start.y
                let length = hypot(dx, dy), x = dx / length, y = dy / length
                let head = CGPoint(x: handle.tip.x - 9 * x, y: handle.tip.y - 9 * y)
                let arrow = Path {
                    $0.addLines([handle.start, head])
                    $0.move(to: CGPoint(x: head.x - 6 * x + 3 * y, y: head.y - 6 * y - 3 * x))
                    $0.addLines([head, CGPoint(x: head.x - 6 * x - 3 * y, y: head.y - 6 * y + 3 * x)])
                }
                BodyPlacementHandles.strokeOutlined(arrow, in: context, tint: tint, width: active ? 3 : 2, style: style)
                BodyPlacementHandles.drawAxisBadge(in: context, at: handle.tip, label: handle.axis.label, tint: tint, active: active, style: style)
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
