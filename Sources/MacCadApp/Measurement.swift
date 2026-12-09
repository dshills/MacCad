import MacCadCore
import SwiftUI
import simd

enum MeasurementMode: String, CaseIterable {
    case automatic = "Automatic"
    case length = "Length"
    case area = "Area"
    case volume = "Volume"
    case distance = "Distance"

    var pickKind: SceneDocument.Pick.Kind? {
        switch self {
        case .automatic: nil
        case .length: .edge
        case .area: .face
        case .volume: .body
        case .distance: .vertex
        }
    }

    var hint: String {
        switch self {
        case .automatic: "Select a body, one edge, one face, or two vertices. Shift-click to add a vertex."
        case .length: "Select one edge."
        case .area: "Select one face."
        case .volume: "Select one body in the viewport or navigator."
        case .distance: "Select a vertex, then Shift-click a second vertex."
        }
    }
}

struct MeasurementReading: Equatable {
    struct Span: Equatable {
        let first: SIMD3<Double>
        let second: SIMD3<Double>
        var delta: SIMD3<Double> { second - first }

        struct Projection {
            let start: CGPoint
            let end: CGPoint
            let visibleVertices: [CGPoint]
            let isSectionClipped: Bool
        }

        func projected(camera: Camera, matrix: simd_float4x4, size: CGSize,
                       section: ViewportSection? = nil) -> Projection? {
            let retainsFirst = section?.retains(first, relativeTo: .zero) ?? true
            let retainsSecond = section?.retains(second, relativeTo: .zero) ?? true
            guard retainsFirst || retainsSecond else { return nil }
            var startPoint = first
            var endPoint = second
            if retainsFirst != retainsSecond {
                let crossing = section?.intersection(from: first, to: second)
                if !retainsFirst { startPoint = crossing ?? second }
                if !retainsSecond { endPoint = crossing ?? first }
            }
            let transform = ViewportClip.preciseTransform(matrix)
            let a = transform * SIMD4(startPoint - camera.center, 1)
            let b = transform * SIMD4(endPoint - camera.center, 1)
            // Clip before perspective division so a vertex beyond the near
            // plane cannot hide the visible part of the measurement line.
            guard let (start, end) = ViewportClip.segment(a, b, against: ViewportClip.frustum),
                  start.w > 0, end.w > 0 else { return nil }
            func screen(_ clip: SIMD4<Double>) -> CGPoint {
                CGPoint(x: (clip.x / clip.w + 1) * size.width / 2, y: (1 - clip.y / clip.w) * size.height / 2)
            }
            let screenStart = screen(start)
            let screenEnd = screen(end)
            var vertices: [CGPoint] = []
            if retainsFirst, start == a { vertices.append(screenStart) }
            if retainsSecond, end == b { vertices.append(screenEnd) }
            return Projection(start: screenStart, end: screenEnd, visibleVertices: vertices,
                              isSectionClipped: retainsFirst != retainsSecond)
        }
    }

    let mode: MeasurementMode
    let magnitude: Double
    var span: Span? = nil

    func formatted(in unit: LengthUnit, locale: Locale = .current) -> String {
        let power: Int
        let superscript: String
        switch mode {
        case .area: (power, superscript) = (2, "²")
        case .volume: (power, superscript) = (3, "³")
        default: (power, superscript) = (1, "")
        }
        let converted = magnitude / pow(unit.multiplier, Double(power))
        let value = Dimensions.formatMeasurement(converted, fractionDigits: 6, grouped: false, locale: locale)
        return "\(value) \(unit.rawValue)\(superscript)"
    }
}

enum MeasurementState: Equatable {
    case ready
    case working
    case reading(MeasurementReading)
    case failed(String)
}

struct MeasurementSpanOverlay: View {
    let span: MeasurementReading.Span
    let annotation: String
    let camera: Camera
    let split: Double?
    let section: ViewportSection?
    let style: WorkspaceStyle
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            let pixelWidth = Int((size.width * displayScale).rounded())
            let pixelHeight = Int((size.height * displayScale).rounded())
            guard pixelWidth > 0, pixelHeight > 0 else { return }
            let aspect = Float(pixelWidth) / Float(pixelHeight)
            let viewport = CGRect(origin: .zero, size: size)
            if let divider = ViewportDivider(split, drawableWidth: pixelWidth) {
                let (shaded, blueprint) = viewport.divided(atDistance: CGFloat(divider.fraction) * size.width, from: .minXEdge)
                draw(context, size: size, matrix: camera.matrix(aspect: aspect, relativeTo: camera.center), in: shaded,
                     section: nil)
                draw(context, size: size,
                     matrix: camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center),
                     in: blueprint, section: section)
            } else {
                draw(context, size: size, matrix: camera.matrix(aspect: aspect, relativeTo: camera.center), in: viewport,
                     section: section)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func draw(_ canvas: GraphicsContext, size: CGSize, matrix: simd_float4x4, in pane: CGRect,
                      section: ViewportSection?) {
        guard let projection = span.projected(camera: camera, matrix: matrix, size: size, section: section) else { return }
        let first = projection.start, second = projection.end
        var context = canvas
        context.clip(to: Path(pane))
        var line = Path()
        line.move(to: first)
        line.addLine(to: second)
        context.stroke(line, with: .color(style.paper.opacity(0.9)), lineWidth: 3)
        context.stroke(line, with: .color(style.count), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        for point in projection.visibleVertices {
            let path = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
            context.fill(path, with: .color(style.paper))
            context.stroke(path, with: .color(style.count), lineWidth: 1.5)
        }
        let center = CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
        // The numeric annotation describes the full reading, which remains in the inspector.
        guard !projection.isSectionClipped, pane.contains(center),
              CGRect(origin: .zero, size: size).insetBy(dx: 48, dy: 32).contains(center) else { return }
        let text = context.resolve(Text(annotation).font(.system(.caption, design: .monospaced).weight(.semibold))
            .foregroundStyle(style.count))
        let labelSize = text.measure(in: size)
        let labelWidth = labelSize.width + 10
        let margin: CGFloat = 4
        guard pane.width >= labelWidth + 2 * margin else { return }
        let labelX = min(pane.maxX - labelWidth - margin, max(pane.minX + margin, center.x - labelWidth / 2))
        let label = CGRect(x: labelX, y: center.y - labelSize.height - 17,
                           width: labelWidth, height: labelSize.height + 6)
        context.fill(Path(roundedRect: label, cornerRadius: 4), with: .color(style.paper.opacity(0.96)))
        context.draw(text, at: CGPoint(x: label.midX, y: label.midY))
    }
}
