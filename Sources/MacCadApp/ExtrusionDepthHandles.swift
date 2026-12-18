import MacCadCore
import SwiftUI
import simd

struct ExtrusionDepthGuide: Equatable, Identifiable {
    let field: ModelInputError.Field
    let end: SIMD3<Double>, direction: SIMD3<Double>
    let value: Double, depthScale: Double, isLinked: Bool
    var id: ModelInputError.Field { field }
}

/// Top-left viewport coordinates shared by the Extrude overlay and native drag routing.
struct ExtrusionDepthHandles {
    struct Handle {
        let guide: ExtrusionDepthGuide, start: CGPoint, tip: CGPoint
        fileprivate let projection: BodyPlacementHandles.ProjectedAxis
    }

    struct Drag {
        let field: ModelInputError.Field
        fileprivate let depthScale: Double, initialDepth: Double, startCoordinate: Double
        fileprivate let projection: BodyPlacementHandles.ProjectedAxis

        func depth(at point: CGPoint) -> Double? {
            guard let coordinate = projection.coordinate(at: point) else { return nil }
            let depth = initialDepth + (coordinate - startCoordinate) * depthScale
            return depth.isFinite ? depth : nil
        }
    }

    let handles: [Handle]
    let hasReverse: Bool

    init(camera: Camera, guides: [ExtrusionDepthGuide], size: CGSize, aspect: Float? = nil) {
        hasReverse = guides.contains { $0.field == .reverseDistance }
        let viewport = CGRect(origin: .zero, size: size)
        guard let matrix = BodyPlacementHandles.handleMatrix(camera: camera, size: size, aspect: aspect) else { handles = []; return }
        let tipRegion = viewport.insetBy(dx: 14, dy: 14)
        var result: [Handle] = []
        for guide in guides {
            let length = simd_length(guide.direction), anchor = matrix * SIMD4(guide.end - camera.center, 1)
            guard length.isFinite, length > 0, guide.value.isFinite, guide.depthScale.isFinite, guide.depthScale > 0,
                  let start = ViewportClip.screenPoint(anchor, size: size, clipDepth: true), viewport.contains(start),
                  let projection = BodyPlacementHandles.ProjectedAxis(start: start, anchor: anchor,
                                                                      step: matrix * SIMD4(guide.direction / length, 0), size: size),
                  // Looking down the sweep axis makes the screen displacement too small to control reliably.
                  projection.pixelDerivative >= 0.05 * BodyPlacementHandles.ProjectedAxis.maxAxisDerivative(
                    start: start, anchor: anchor, matrix: matrix, size: size) else { continue }
            for length in [42.0, 32.0, 52.0, 24.0] {
                let tip = projection.screenPoint(at: length)
                guard tipRegion.contains(tip), projection.coordinate(at: tip) != nil,
                      result.allSatisfy({ BodyPlacementHandles.distance($0.tip, tip) >= 28 }) else { continue }
                result.append(.init(guide: guide, start: start, tip: tip, projection: projection))
                break
            }
        }
        handles = result
    }

    func hitTest(_ point: CGPoint) -> Handle? {
        handles.min { BodyPlacementHandles.distance($0.tip, point) < BodyPlacementHandles.distance($1.tip, point) }
            .flatMap { BodyPlacementHandles.distance($0.tip, point) <= 13 ? $0 : nil }
    }

    func beginDrag(on field: ModelInputError.Field, at point: CGPoint) -> Drag? {
        guard let handle = hitTest(point), handle.guide.field == field, !handle.guide.isLinked,
              let coordinate = handle.projection.coordinate(at: point) else { return nil }
        return Drag(field: field, depthScale: handle.guide.depthScale, initialDepth: handle.guide.value,
                    startCoordinate: coordinate, projection: handle.projection)
    }
}

struct ExtrusionDepthHandleOverlay: View {
    let handles: ExtrusionDepthHandles
    let activeField: ModelInputError.Field?
    let unit: LengthUnit
    @CurrentWorkspaceStyle private var style

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
            var obstructions = handles.handles.map { CGRect(x: $0.tip.x - 9, y: $0.tip.y - 9, width: 18, height: 18) }
            for handle in handles.handles {
                let guide = handle.guide, tint = guide.isLinked ? style.secondary : style.linear
                let delta = SIMD2(Double(handle.tip.x - handle.start.x), Double(handle.tip.y - handle.start.y))
                let direction = delta / simd_length(delta), normal = SIMD2(-direction.y, direction.x)
                let tip = SIMD2(Double(handle.tip.x), Double(handle.tip.y)), shoulders = tip - 9 * direction
                func point(_ v: SIMD2<Double>) -> CGPoint { CGPoint(x: v.x, y: v.y) }
                let arrow = Path {
                    $0.addLines([handle.start, handle.tip])
                    $0.addLines([point(shoulders + 5 * normal), handle.tip, point(shoulders - 5 * normal)])
                }
                BodyPlacementHandles.strokeOutlined(arrow, in: context, tint: tint, width: activeField == guide.field ? 3 : 2, style: style)
                let title = guide.field == .reverseDistance ? "Reverse" : handles.hasReverse ? "Forward" : guide.depthScale == 2 ? "Total" : "Depth"
                let value = unit.formatEditableLength(guide.value)
                let label = context.resolve(Text(guide.isLinked ? "\(title) \(value) · Linked" : "\(title) \(value)")
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(tint))
                let textSize = label.measure(in: bounds.size), badge = CGSize(width: textSize.width + 14, height: textSize.height + 6)
                let gap = abs(normal.x) * Double(badge.width) / 2 + abs(normal.y) * Double(badge.height) / 2 + 12
                let labelBounds = [tip + normal * gap, tip - normal * gap].map { center in
                    CGRect(x: max(bounds.minX, min(CGFloat(center.x) - badge.width / 2, bounds.maxX - badge.width)),
                           y: max(bounds.minY, min(CGFloat(center.y) - badge.height / 2, bounds.maxY - badge.height)),
                           width: badge.width, height: badge.height)
                }
                if let rect = labelBounds.first(where: { r in bounds.contains(r) && !obstructions.contains { $0.intersects(r) } }) {
                    let badgePath = Path(roundedRect: rect, cornerRadius: 5)
                    context.fill(badgePath, with: .color(style.paper.opacity(0.94)))
                    context.stroke(badgePath, with: .color(tint.opacity(0.5)), lineWidth: 1)
                    context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
                    obstructions.append(rect.insetBy(dx: -4, dy: -4))
                }
            }
        }
        .allowsHitTesting(false).accessibilityHidden(true)
    }
}
