import MacCadCore
import SwiftUI
import simd

struct ExtrusionDepthGuide: Equatable, Identifiable {
    let field: ModelInputError.Field
    let end: SIMD3<Double>
    let direction: SIMD3<Double>
    let value: Double
    let depthScale: Double
    let isLinked: Bool

    var id: ModelInputError.Field { field }
}

/// Top-left viewport coordinates shared by the Extrude overlay and native drag routing.
struct ExtrusionDepthHandles {
    struct Handle {
        let guide: ExtrusionDepthGuide
        let start: CGPoint
        let tip: CGPoint
        fileprivate let projection: BodyPlacementHandles.ProjectedAxis
    }

    struct Drag {
        let field: ModelInputError.Field
        fileprivate let depthScale: Double
        fileprivate let initialDepth: Double
        fileprivate let startCoordinate: Double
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
        let aspect = aspect ?? Float(size.width / size.height)
        let viewport = CGRect(origin: .zero, size: size)
        guard size.width.isFinite, size.height.isFinite, size.width >= 56, size.height >= 56,
              aspect.isFinite, aspect > 0 else { handles = []; return }
        let matrix = ViewportClip.preciseTransform(camera.matrix(aspect: aspect, relativeTo: camera.center))
        let tipRegion = viewport.insetBy(dx: 14, dy: 14)
        var result: [Handle] = []
        for guide in guides {
            let length = simd_length(guide.direction)
            let anchor = matrix * SIMD4(guide.end - camera.center, 1)
            guard length.isFinite, length > 0, guide.value.isFinite, guide.depthScale.isFinite, guide.depthScale > 0,
                  let start = ViewportClip.screenPoint(anchor, size: size, clipDepth: true), viewport.contains(start) else { continue }
            let step = matrix * SIMD4(guide.direction / length, 0)
            guard let projection = BodyPlacementHandles.ProjectedAxis(start: start, anchor: anchor, step: step, size: size) else { continue }
            let maximumDerivative = BodyPlacementHandles.Axis.allCases.compactMap { axis in
                BodyPlacementHandles.ProjectedAxis(start: start, anchor: anchor, step: matrix * SIMD4(axis.vector, 0), size: size)?.pixelDerivative
            }.max() ?? 0
            // Looking down the sweep axis makes the screen displacement too small to control reliably.
            guard projection.pixelDerivative >= 0.05 * maximumDerivative else { continue }
            for length in [42.0, 32.0, 52.0, 24.0] {
                let tip = projection.screenPoint(at: length)
                guard tipRegion.contains(tip), projection.coordinate(at: tip) != nil,
                      result.allSatisfy({ Self.distance($0.tip, tip) >= 28 }) else { continue }
                result.append(.init(guide: guide, start: start, tip: tip, projection: projection))
                break
            }
        }
        handles = result
    }

    func hitTest(_ point: CGPoint) -> Handle? {
        handles.min { Self.distance($0.tip, point) < Self.distance($1.tip, point) }
            .flatMap { Self.distance($0.tip, point) <= 13 ? $0 : nil }
    }

    func beginDrag(on field: ModelInputError.Field, at point: CGPoint) -> Drag? {
        guard let handle = hitTest(point), handle.guide.field == field, !handle.guide.isLinked,
              let coordinate = handle.projection.coordinate(at: point) else { return nil }
        return Drag(field: field, depthScale: handle.guide.depthScale, initialDepth: handle.guide.value,
                    startCoordinate: coordinate, projection: handle.projection)
    }

    private static func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
        hypot(first.x - second.x, first.y - second.y)
    }
}

struct ExtrusionDepthHandleOverlay: View {
    let handles: ExtrusionDepthHandles
    let activeField: ModelInputError.Field?
    let unit: LengthUnit
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let style = WorkspaceStyle(light: colorScheme == .light)
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
            var obstructions = handles.handles.map { handle in
                CGRect(x: handle.tip.x - 9, y: handle.tip.y - 9, width: 18, height: 18)
            }
            for handle in handles.handles {
                let guide = handle.guide
                let tint = guide.isLinked ? style.secondary : style.linear
                let width: CGFloat = activeField == guide.field ? 3 : 2
                let delta = SIMD2(Double(handle.tip.x - handle.start.x), Double(handle.tip.y - handle.start.y))
                let direction = delta / simd_length(delta)
                let normal = SIMD2(-direction.y, direction.x)
                let tip = SIMD2(Double(handle.tip.x), Double(handle.tip.y))
                func point(_ value: SIMD2<Double>) -> CGPoint { CGPoint(x: value.x, y: value.y) }
                let arrow = Path { path in
                    path.move(to: handle.start)
                    path.addLine(to: handle.tip)
                    let shoulders = tip - 9 * direction
                    path.move(to: point(shoulders + 5 * normal))
                    path.addLine(to: handle.tip)
                    path.addLine(to: point(shoulders - 5 * normal))
                }
                context.stroke(arrow, with: .color(style.paper), style: .init(lineWidth: width + 2, lineCap: .round, lineJoin: .round))
                context.stroke(arrow, with: .color(tint), style: .init(lineWidth: width, lineCap: .round, lineJoin: .round))

                let title = guide.field == .reverseDistance ? "Reverse" : handles.hasReverse ? "Forward" : guide.depthScale == 2 ? "Total" : "Depth"
                let value = unit.formatEditableLength(guide.value)
                let label = context.resolve(Text(guide.isLinked ? "\(title) \(value) · Linked" : "\(title) \(value)")
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(tint))
                let textSize = label.measure(in: bounds.size)
                let badge = CGSize(width: textSize.width + 14, height: textSize.height + 6)
                let gap = abs(normal.x) * Double(badge.width) / 2 + abs(normal.y) * Double(badge.height) / 2 + 12
                let labelBounds = [tip + normal * gap, tip - normal * gap].map { center -> CGRect in
                    let x = max(bounds.minX, min(CGFloat(center.x) - badge.width / 2, bounds.maxX - badge.width))
                    let y = max(bounds.minY, min(CGFloat(center.y) - badge.height / 2, bounds.maxY - badge.height))
                    return CGRect(x: x, y: y, width: badge.width, height: badge.height)
                }
                if let rect = labelBounds.first(where: { rect in
                    bounds.contains(rect) && !obstructions.contains(where: { $0.intersects(rect) })
                }) {
                    let badgePath = Path(roundedRect: rect, cornerRadius: 5)
                    context.fill(badgePath, with: .color(style.paper.opacity(0.94)))
                    context.stroke(badgePath, with: .color(tint.opacity(0.5)), lineWidth: 1)
                    context.draw(label, at: CGPoint(x: rect.midX, y: rect.midY))
                    obstructions.append(rect.insetBy(dx: -4, dy: -4))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
