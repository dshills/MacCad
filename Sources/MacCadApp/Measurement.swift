import MacCadCore
import MacCadSketch
import SwiftUI
import simd

enum MeasurementMode: String, CaseIterable {
    case automatic = "Automatic"
    case length = "Length"
    case diameter = "Diameter"
    case area = "Area"
    case volume = "Volume"
    case massProperties = "Mass Properties"
    case distance = "Distance"
    case wallThickness = "Wall Thickness"
    case pitchCircle = "Pitch Circle"
    case angle = "Angle"
    case clearance = "Interference"

    var pickKind: SceneDocument.Pick.Kind? {
        switch self {
        case .automatic, .diameter, .angle: nil
        case .length, .pitchCircle: .edge
        case .area, .wallThickness: .face
        case .volume, .massProperties, .clearance: .body
        case .distance: .vertex
        }
    }

    var hint: String {
        switch self {
        case .automatic: "Select a body, one edge, one face, or two vertices. Shift-click to add a vertex."
        case .length: "Select one edge."
        case .diameter: "Select one circular edge or cylindrical face."
        case .area: "Select one face."
        case .volume: "Select one body in the viewport or navigator."
        case .massProperties: "Choose one body to measure its volume, surface area, and center of mass."
        case .distance: "Select a vertex, then Shift-click a second vertex."
        case .wallThickness: "Click a point on a planar, cylindrical, or conical face. MacCad measures inward until the material ends."
        case .pitchCircle: "Select a hole rim, then Shift-click two more rims on the same plane."
        case .angle: "Select two planar faces or two straight edges."
        case .clearance: "Choose two bodies or click the first body and Shift-click the second."
        }
    }
}

enum DistanceMeasurementSource: String, CaseIterable {
    case vertices = "Vertices"
    case faces = "Faces"
    case circleCenters = "Circle Centers"

    var pickKind: SceneDocument.Pick.Kind {
        switch self {
        case .vertices: .vertex
        case .faces: .face
        case .circleCenters: .edge
        }
    }

    var resultTitle: String? {
        switch self {
        case .vertices: nil
        case .faces: "Minimum Face Distance"
        case .circleCenters: "Center-to-Center Distance"
        }
    }

    var requiredSelection: String {
        switch self {
        case .vertices: "Select two vertices."
        case .faces: "Select two different faces."
        case .circleCenters: "Select two different circular edges."
        }
    }

    func hint(selectingSecond: Bool) -> String {
        let element = switch self {
        case .vertices: "vertex"
        case .faces: "face"
        case .circleCenters: "circular edge"
        }
        if selectingSecond { return "Shift-click a second \(element)." }
        if self == .circleCenters { return "Select a hole rim or circular arc, then Shift-click a second one." }
        return "Select a \(element), then Shift-click a second one."
    }
}

enum AngleMeasurementSource: String, CaseIterable {
    case faces = "Planar Faces"
    case edges = "Straight Edges"

    var pickKind: SceneDocument.Pick.Kind { self == .faces ? .face : .edge }

    var resultTitle: String { self == .faces ? "Angle between normals" : "Smaller angle between edges" }

    var requiredSelection: String { self == .faces ? "Select two planar faces." : "Select two straight edges." }

    func hint(selectingSecond: Bool) -> String {
        let element = self == .faces ? "planar face" : "straight edge"
        if selectingSecond { return "Shift-click a second \(element)." }
        return "Select a \(element), then Shift-click a second one."
    }

    func angle(between first: SIMD3<Double>, and second: SIMD3<Double>) -> Double {
        let dot = simd_dot(first, second)
        return atan2(simd_length(simd_cross(first, second)), self == .edges ? abs(dot) : dot)
    }
}

struct ClearanceBodyPair: Equatable {
    enum Role: String, CaseIterable {
        case first = "First Body"
        case second = "Second Body"
    }

    var first: CADID?
    var second: CADID?

    subscript(role: Role) -> CADID? {
        get { role == .first ? first : second }
        set {
            if role == .first { first = newValue }
            else { second = newValue }
        }
    }
}

extension GeometryService.DiameterSource {
    var pickKind: SceneDocument.Pick.Kind { self == .edge ? .edge : .face }

    var hint: String {
        switch self {
        case .edge: "Select a circular edge. An arc reports the diameter of its full circle."
        case .face: "Select a cylindrical face, such as the wall of a bore."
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
        if mode == .angle {
            let value = Dimensions.formatMeasurement(magnitude * 180 / .pi, fractionDigits: 6, grouped: false, locale: locale)
            return "\(value)°"
        }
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
    case pitchCircle(PitchCircleMeasurement)
    case massProperties(BodyMassProperties)
    case clearance(BodyClearance)
    case failed(String)
}

struct MassPropertiesInspector: View {
    let properties: BodyMassProperties
    let unit: LengthUnit
    let style: WorkspaceStyle
    @Binding var densityText: String

    private let axes = ["X", "Y", "Z"]
    private let diagonalLabels = ["Ixx", "Iyy", "Izz"]
    private let offDiagonalLabels = ["Ixy", "Ixz", "Iyz"]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                geometryRow("Volume", .volume, properties.volume)
                geometryRow("Surface area", .area, properties.surfaceArea)
                Divider()
                Text("Center of Mass").font(.subheadline.weight(.semibold))
                    .help("World coordinates for a body with uniform density.")
                ForEach(axes.indices, id: \.self) { index in
                    geometryRow(axes[index], .length, properties.centroid[index])
                }
            }
            .padding(10)
            .background(style.window, in: RoundedRectangle(cornerRadius: 7))

            LabeledContent("Density (kg/m³)") {
                TextField("Optional", text: $densityText)
                    .labelsHidden()
                    .font(.system(.body, design: .monospaced))
                    .frame(width: 110)
                    .accessibilityLabel("Uniform density in kilograms per cubic meter")
            }
            .help("Enter a uniform density to calculate mass and inertia.")

            if !densityText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if let values = weightedProperties {
                    valueRow("Mass", "\(format(values.mass)) kg")
                    DisclosureGroup("Centroidal Inertia (kg·m²)") {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Axes parallel to world X, Y, and Z.")
                                .font(.caption).foregroundStyle(style.secondary)
                            ForEach(axes.indices, id: \.self) { index in
                                valueRow(diagonalLabels[index], format(values.diagonal[index]))
                            }
                            ForEach(axes.indices, id: \.self) { index in
                                valueRow(offDiagonalLabels[index], format(values.offDiagonal[index]))
                            }
                        }
                        .padding(.top, 5)
                    }
                } else {
                    Label("Enter a positive density in kg/m³ that gives finite mass and inertia.",
                          systemImage: "exclamationmark.circle")
                        .font(.caption).foregroundStyle(style.invalid)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var weightedProperties: (mass: Double, diagonal: SIMD3<Double>, offDiagonal: SIMD3<Double>)? {
        let density = try? Dimensions.evaluateFormula(densityText, kind: .number, unit: .mm) { _ in
            throw SketchError.invalid("Enter a numeric density.")
        }.value
        guard let density, density.isFinite, density > 0 else { return nil }
        let mass = (properties.volume / 1e9) * density
        let diagonal = (properties.inertiaDiagonal / 1e15) * density
        let offDiagonal = (properties.inertiaOffDiagonal / 1e15) * density
        guard mass.isFinite, mass > 0, axes.indices.allSatisfy({ index in
            diagonal[index].isFinite && diagonal[index] > 0 && offDiagonal[index].isFinite
        }) else { return nil }
        return (mass, diagonal, offDiagonal)
    }

    private func geometryRow(_ label: String, _ mode: MeasurementMode, _ value: Double) -> some View {
        valueRow(label, MeasurementReading(mode: mode, magnitude: value).formatted(in: unit))
    }

    private func valueRow(_ label: String, _ value: String) -> some View {
        LabeledContent {
            Text(value).monospacedDigit().textSelection(.enabled)
        } label: {
            Text(label)
        }
        .font(.callout)
    }

    private func format(_ value: Double) -> String {
        let magnitude = abs(value)
        if magnitude >= 1e9 || (magnitude > 0 && magnitude < 0.0001) {
            return value.formatted(.number.notation(.scientific).precision(.significantDigits(1...6)))
        }
        return Dimensions.formatMeasurement(value, fractionDigits: 6, grouped: false)
    }
}

extension BodyClearance {
    var distanceReading: MeasurementReading {
        MeasurementReading(mode: .distance, magnitude: distance,
                           span: .init(first: firstPoint, second: secondPoint))
    }
}

struct MeasurementSpanOverlay: View {
    let span: MeasurementReading.Span
    let annotation: String
    let camera: Camera
    let split: Double?
    let section: ViewportSection?
    let style: WorkspaceStyle
    var marksCenters = false
    var tint: Color? = nil

    var body: some View {
        ViewportGuideCanvas(camera: camera, split: split, section: section) { context, size, matrix, pane, section in
            draw(context, size: size, matrix: matrix, in: pane, section: section)
        }
    }

    private func draw(_ canvas: GraphicsContext, size: CGSize, matrix: simd_float4x4, in pane: CGRect,
                      section: ViewportSection?) {
        guard let projection = span.projected(camera: camera, matrix: matrix, size: size, section: section) else { return }
        let first = projection.start, second = projection.end
        let accent = tint ?? style.count
        var context = canvas
        context.clip(to: Path(pane))
        var line = Path()
        line.move(to: first)
        line.addLine(to: second)
        context.stroke(line, with: .color(style.paper.opacity(0.9)), lineWidth: 3)
        context.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))
        for point in projection.visibleVertices {
            let path = Path(ellipseIn: CGRect(x: point.x - 4, y: point.y - 4, width: 8, height: 8))
            context.fill(path, with: .color(style.paper))
            context.stroke(path, with: .color(accent), lineWidth: 1.5)
            if marksCenters {
                var cross = Path()
                cross.move(to: CGPoint(x: point.x - 6, y: point.y))
                cross.addLine(to: CGPoint(x: point.x + 6, y: point.y))
                cross.move(to: CGPoint(x: point.x, y: point.y - 6))
                cross.addLine(to: CGPoint(x: point.x, y: point.y + 6))
                context.stroke(cross, with: .color(accent), lineWidth: 1)
            }
        }
        let center = CGPoint(x: (first.x + second.x) / 2, y: (first.y + second.y) / 2)
        // The numeric annotation describes the full reading, which remains in the inspector.
        guard !projection.isSectionClipped, pane.contains(center),
              CGRect(origin: .zero, size: size).insetBy(dx: 48, dy: 32).contains(center) else { return }
        let text = context.resolve(Text(annotation).font(.system(.caption, design: .monospaced).weight(.semibold))
            .foregroundStyle(accent))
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

struct PitchCircleOverlay: View {
    let measurement: PitchCircleMeasurement
    let unit: LengthUnit
    let camera: Camera
    let split: Double?
    let section: ViewportSection?
    let style: WorkspaceStyle

    var body: some View {
        let offset = measurement.centers[0] - measurement.center
        let radial = simd_normalize(offset - simd_dot(offset, measurement.normal) * measurement.normal)
        let tangent = simd_cross(measurement.normal, radial)
        let segmentCount = 96
        let rim = (0..<segmentCount).map { index in
            let angle = 2 * Double.pi * Double(index) / Double(segmentCount)
            return measurement.center + measurement.radius * (cos(angle) * radial + sin(angle) * tangent)
        }
        return ViewportGuideCanvas(camera: camera, split: split, section: section) { context, size, matrix, pane, section in
            draw(rim, in: context, size: size, matrix: matrix, pane: pane, section: section)
        }
    }

    private func draw(_ rim: [SIMD3<Double>], in canvas: GraphicsContext, size: CGSize, matrix: simd_float4x4,
                      pane: CGRect, section: ViewportSection?) {
        let transform = ViewportClip.preciseTransform(matrix)
        func project(_ clip: SIMD4<Double>) -> CGPoint {
            CGPoint(x: (clip.x / clip.w + 1) * size.width / 2, y: (1 - clip.y / clip.w) * size.height / 2)
        }
        func projectSegment(from first: SIMD3<Double>, to second: SIMD3<Double>) -> (CGPoint, CGPoint)? {
            var a = first, b = second
            if let section {
                let retainsFirst = section.retains(first, relativeTo: .zero)
                let retainsSecond = section.retains(second, relativeTo: .zero)
                guard retainsFirst || retainsSecond else { return nil }
                if retainsFirst != retainsSecond {
                    guard let crossing = section.intersection(from: first, to: second) else { return nil }
                    if retainsFirst { b = crossing } else { a = crossing }
                }
            }
            guard let (start, end) = ViewportClip.segment(transform * SIMD4(a - camera.center, 1),
                                                         transform * SIMD4(b - camera.center, 1),
                                                         against: ViewportClip.frustum),
                  start.w > 0, end.w > 0 else { return nil }
            return (project(start), project(end))
        }

        var context = canvas
        context.clip(to: Path(pane))
        var ring = Path()
        var tail: CGPoint?
        for index in rim.indices {
            guard let (first, last) = projectSegment(from: rim[index], to: rim[(index + 1) % rim.count]) else {
                tail = nil
                continue
            }
            if tail != first { ring.move(to: first) }
            ring.addLine(to: last)
            tail = last
        }
        context.stroke(ring, with: .color(style.paper), lineWidth: 3)
        context.stroke(ring, with: .color(style.count), style: StrokeStyle(lineWidth: 1.5, dash: [5, 3]))

        func marker(at world: SIMD3<Double>, radius: CGFloat) -> CGPoint? {
            guard section?.retains(world, relativeTo: .zero) != false,
                  let point = camera.screenPoint(world, matrix: matrix, size: size), pane.contains(point) else { return nil }
            let symbol = Path(ellipseIn: CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius))
            context.fill(symbol, with: .color(style.paper))
            context.stroke(symbol, with: .color(style.count), lineWidth: 1.5)
            return point
        }
        for world in measurement.centers { _ = marker(at: world, radius: 3) }
        guard let center = marker(at: measurement.center, radius: 6) else { return }
        var cross = Path()
        cross.move(to: CGPoint(x: center.x - 9, y: center.y))
        cross.addLine(to: CGPoint(x: center.x + 9, y: center.y))
        cross.move(to: CGPoint(x: center.x, y: center.y - 9))
        cross.addLine(to: CGPoint(x: center.x, y: center.y + 9))
        context.stroke(cross, with: .color(style.count), lineWidth: 1)

        let diameter = MeasurementReading(mode: .diameter, magnitude: measurement.diameter).formatted(in: unit)
        let label = context.resolve(Text("PCD \(diameter)").font(.caption.monospaced().bold()).foregroundStyle(style.count))
        let labelSize = label.measure(in: size)
        let width = labelSize.width + 12, height = labelSize.height + 6
        let x = center.x + 14 + width < pane.maxX ? center.x + 14 : center.x - 14 - width
        let box = CGRect(x: x, y: center.y - height / 2, width: width, height: height)
        guard pane.contains(box) else { return }
        context.fill(Path(roundedRect: box, cornerRadius: 4), with: .color(style.paper))
        context.draw(label, at: CGPoint(x: box.midX, y: box.midY))
    }
}

/// Projects guides through the same shaded and Blueprint lenses as the viewport.
struct ViewportGuideCanvas: View {
    let camera: Camera
    let split: Double?
    let section: ViewportSection?
    let draw: (GraphicsContext, CGSize, simd_float4x4, CGRect, ViewportSection?) -> Void
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        Canvas { context, size in
            let pixelWidth = Int((size.width * displayScale).rounded())
            let pixelHeight = Int((size.height * displayScale).rounded())
            guard pixelWidth > 0, pixelHeight > 0 else { return }
            let aspect = Float(pixelWidth) / Float(pixelHeight)
            let matrix = camera.matrix(aspect: aspect, relativeTo: camera.center)
            let viewport = CGRect(origin: .zero, size: size)
            if let divider = ViewportDivider(split, drawableWidth: pixelWidth) {
                let (shaded, blueprint) = viewport.divided(atDistance: divider.fraction * size.width, from: .minXEdge)
                draw(context, size, matrix, shaded, nil)
                let orthographic = camera.matrix(aspect: aspect, projection: .orthographic, relativeTo: camera.center)
                draw(context, size, orthographic, blueprint, section)
            } else {
                draw(context, size, matrix, viewport, section)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
