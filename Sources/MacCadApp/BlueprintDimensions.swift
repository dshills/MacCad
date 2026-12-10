import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct BlueprintDimensions {
    enum Axis: String {
        case x = "X", y = "Y", z = "Z"

        fileprivate var index: Int {
            switch self {
            case .x: 0
            case .y: 1
            case .z: 2
            }
        }

        fileprivate var direction: SIMD3<Float> {
            var vector = SIMD3<Float>.zero
            vector[index] = 1
            return vector
        }
    }

    struct Witness: Equatable {
        let axis: Axis
        let start: CGPoint
        let end: CGPoint
        let startWitness: CGPoint
        let endWitness: CGPoint
        let label: CGPoint
    }

    struct Layout: Equatable {
        let horizontal: Witness
        let vertical: Witness
    }

    let minimum: SIMD3<Double>
    let maximum: SIMD3<Double>

    init?(bounds: [SolidProperties]) {
        guard let first = bounds.first else { return nil }
        var minimum = first.minimum, maximum = first.maximum
        for body in bounds {
            guard (0..<3).allSatisfy({ axis in
                body.minimum[axis].isFinite && body.maximum[axis].isFinite && body.minimum[axis] <= body.maximum[axis]
            }) else { return nil }
            minimum = simd_min(minimum, body.minimum)
            maximum = simd_max(maximum, body.maximum)
        }
        self.minimum = minimum
        self.maximum = maximum
    }

    func extent(_ axis: Axis) -> Double { maximum[axis.index] - minimum[axis.index] }

    static func axes(for orientation: Camera.Orientation?) -> [Axis] {
        switch orientation {
        case .front, .back: [.x, .z]
        case .left, .right: [.y, .z]
        case .top, .bottom: [.x, .y]
        case .isometric, nil: [.x, .y, .z]
        }
    }

    fileprivate static func alignedOrientation(of camera: Camera) -> Camera.Orientation? {
        guard let orientation = camera.standardOrientation, orientation != .isometric else { return nil }
        let axes = axes(for: orientation)
        let horizontal = camera.projectedOffset(axes[0].direction)
        let vertical = camera.projectedOffset(axes[1].direction)
        // At the poles the viewing direction can match Top or Bottom while the sketch axes are rolled.
        let tolerance: Float = 1e-6
        guard abs(horizontal.x) > 1 - tolerance, abs(horizontal.y) < tolerance,
              abs(vertical.y) > 1 - tolerance, abs(vertical.x) < tolerance else { return nil }
        let projectedDepth = camera.projectedOffset(simd_cross(axes[0].direction, axes[1].direction))
        guard abs(projectedDepth.x) < tolerance, abs(projectedDepth.y) < tolerance else { return nil }
        return orientation
    }

    /// The supplied region uses full viewport coordinates and is intersected with the Blueprint pane.
    func layout(in projection: BlueprintProjection, available: CGRect) -> Layout? {
        let region = available.intersection(projection.pane)
        guard !region.isEmpty, let orientation = Self.alignedOrientation(of: projection.camera),
              let box = projectedBounds(in: projection), region.contains(box.insetBy(dx: -3, dy: -3)),
              box.width >= 8, box.height >= 8 else {
            return nil
        }
        let axes = Self.axes(for: orientation)
        for horizontalSide: CGFloat in [1, -1] {
            let edgeY = horizontalSide > 0 ? box.maxY : box.minY
            let lineY = edgeY + horizontalSide * 16
            let horizontal = Witness(axis: axes[0], start: CGPoint(x: box.minX, y: lineY), end: CGPoint(x: box.maxX, y: lineY),
                                     startWitness: CGPoint(x: box.minX, y: edgeY), endWitness: CGPoint(x: box.maxX, y: edgeY),
                                     label: CGPoint(x: box.midX, y: lineY + horizontalSide * 12))
            let horizontalLabel = Self.labelBounds(at: horizontal.label, vertical: false)
            guard region.contains(horizontalLabel) else { continue }
            for verticalSide: CGFloat in [1, -1] {
                let edgeX = verticalSide > 0 ? box.maxX : box.minX
                let lineX = edgeX + verticalSide * 16
                let vertical = Witness(axis: axes[1], start: CGPoint(x: lineX, y: box.minY), end: CGPoint(x: lineX, y: box.maxY),
                                       startWitness: CGPoint(x: edgeX, y: box.minY), endWitness: CGPoint(x: edgeX, y: box.maxY),
                                       label: CGPoint(x: lineX + verticalSide * 12, y: box.midY))
                let verticalLabel = Self.labelBounds(at: vertical.label, vertical: true)
                if region.contains(verticalLabel), !verticalLabel.intersects(horizontalLabel) {
                    return Layout(horizontal: horizontal, vertical: vertical)
                }
            }
        }
        return nil
    }

    fileprivate static let labelSize = CGSize(width: 128, height: 18)

    private static func labelBounds(at point: CGPoint, vertical: Bool) -> CGRect {
        let width = vertical ? labelSize.height : labelSize.width
        let height = vertical ? labelSize.width : labelSize.height
        return CGRect(x: point.x - width / 2, y: point.y - height / 2, width: width, height: height)
    }

    private func projectedBounds(in projection: BlueprintProjection) -> CGRect? {
        var minX = CGFloat.infinity, minY = CGFloat.infinity
        var maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for x in [minimum.x, maximum.x] {
            for y in [minimum.y, maximum.y] {
                for z in [minimum.z, maximum.z] {
                    guard let point = projection.projectedPoint(SIMD3(x, y, z)), point.x.isFinite, point.y.isFinite else {
                        return nil
                    }
                    minX = min(minX, point.x)
                    minY = min(minY, point.y)
                    maxX = max(maxX, point.x)
                    maxY = max(maxY, point.y)
                }
            }
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

struct BlueprintDimensionsOverlay: View {
    let dimensions: BlueprintDimensions
    let scope: String
    let camera: Camera
    let split: Double
    let unit: LengthUnit
    let style: WorkspaceStyle
    let topClearance: CGFloat
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            if let projection = BlueprintProjection(camera: camera, split: split, size: geometry.size, displayScale: displayScale) {
                let pane = projection.pane
                let margin = min(12, pane.width * 0.10)
                let region = CGRect(x: pane.minX + margin, y: topClearance, width: pane.width - 2 * margin,
                                    height: max(0, pane.maxY - topClearance - 60))
                let axes = BlueprintDimensions.axes(for: BlueprintDimensions.alignedOrientation(of: camera))
                if let layout = dimensions.layout(in: projection, available: region) {
                    Canvas { context, _ in
                        var ink = context
                        ink.clip(to: Path(region))
                        draw(layout.horizontal, vertical: false, in: ink)
                        draw(layout.vertical, vertical: true, in: ink)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Overall dimensions, \(scope)"))
                    .accessibilityValue(Text(axes.map { "\($0.rawValue) \(value(for: $0))" }.joined(separator: ", ")))
                } else if !region.isEmpty {
                    readout(axes, width: min(160, region.width))
                        .frame(width: region.width, height: region.height, alignment: .topTrailing)
                        .clipped()
                        .position(x: region.midX, y: region.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func value(for axis: BlueprintDimensions.Axis) -> String {
        let length = dimensions.extent(axis)
        let value = if length > 0, length / unit.multiplier < 0.000001 {
            Dimensions.formatMeasurement(length / unit.multiplier, fractionDigits: 6, grouped: false)
        } else {
            Dimensions.format(length, unit: unit)
        }
        return "\(value) \(unit.rawValue)"
    }

    private func readout(_ axes: [BlueprintDimensions.Axis], width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Overall · \(scope)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(style.secondary)
                .lineLimit(1)
            ForEach(axes, id: \.self) { axis in
                HStack(spacing: 3) {
                    Text(axis.rawValue).foregroundStyle(style.linear)
                    Spacer(minLength: 0)
                    Text(value(for: axis)).foregroundStyle(style.ink).lineLimit(1).minimumScaleFactor(0.5)
                }
                .font(.system(.caption, design: .monospaced))
            }
        }
        .padding(.horizontal, width < 80 ? 4 : 9)
        .padding(.vertical, 6)
        .frame(width: width, alignment: .leading)
        .background(style.paper.opacity(0.96), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(style.linear.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Overall dimensions, \(scope)"))
        .accessibilityValue(Text(axes.map { "\($0.rawValue) \(value(for: $0))" }.joined(separator: ", ")))
    }

    private func draw(_ witness: BlueprintDimensions.Witness, vertical: Bool, in context: GraphicsContext) {
        let tint = style.linear
        var lines = Path()
        for (anchor, endpoint) in [(witness.startWitness, witness.start), (witness.endWitness, witness.end)] {
            if vertical {
                let direction: CGFloat = endpoint.x > anchor.x ? 1 : -1
                lines.move(to: CGPoint(x: anchor.x + direction * 2, y: anchor.y))
                lines.addLine(to: CGPoint(x: endpoint.x + direction * 3, y: endpoint.y))
            } else {
                let direction: CGFloat = endpoint.y > anchor.y ? 1 : -1
                lines.move(to: CGPoint(x: anchor.x, y: anchor.y + direction * 2))
                lines.addLine(to: CGPoint(x: endpoint.x, y: endpoint.y + direction * 3))
            }
        }
        context.stroke(lines, with: .color(tint.opacity(0.67)), lineWidth: 0.75)
        var measure = Path()
        measure.move(to: witness.start)
        measure.addLine(to: witness.end)
        for point in [witness.start, witness.end] {
            measure.move(to: CGPoint(x: point.x - 2.5, y: point.y + 2.5))
            measure.addLine(to: CGPoint(x: point.x + 2.5, y: point.y - 2.5))
        }
        context.stroke(measure, with: .color(tint), lineWidth: 1)

        var label = context
        label.translateBy(x: witness.label.x, y: witness.label.y)
        if vertical { label.rotate(by: .degrees(-90)) }
        let text = label.resolve(Text("\(witness.axis.rawValue) \(value(for: witness.axis))")
            .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(tint))
        let measured = text.measure(in: BlueprintDimensions.labelSize)
        let box = CGRect(x: -measured.width / 2 - 3, y: -measured.height / 2 - 1,
                         width: measured.width + 6, height: measured.height + 2)
        label.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(style.paper.opacity(0.94)))
        label.draw(text, at: .zero)
    }
}

struct BlueprintHolePositions {
    let count: Int
    let omitted: Set<Int>
    let missed: Set<Int>
    let coincident: Set<Int>

    init(hole: HoleParameters, diagnostics: CutPatternDiagnostics?) {
        let positions = hole.pattern?.holePositions ?? []
        let count = hole.pattern == nil ? (hole.sketchCenters?.count ?? 1) : positions.count
        func activePositions(_ indices: [Int]?) -> Set<Int> {
            Set((indices ?? []).filter { (1...count).contains($0) })
        }
        let modeledOmissions = positions.enumerated().compactMap { index, position in
            hole.omittedPositions.contains(position) ? index + 1 : nil
        }
        self.count = count
        // Each excluded position gets one reason, with explicit omissions taking priority.
        omitted = activePositions(diagnostics?.omittedPositions).union(modeledOmissions)
        missed = activePositions(diagnostics?.positionsWithoutMaterial).subtracting(omitted)
        coincident = activePositions(diagnostics?.coincidentPositions).subtracting(omitted).subtracting(missed)
    }

    var excluded: Set<Int> { omitted.union(missed).union(coincident) }
    var cutCount: Int { count - omitted.count - missed.count - coincident.count }

    func centers(in guide: HolePlacementGuide) -> [Point2] {
        let excluded = excluded
        return guide.centers.enumerated().compactMap { index, center in
            excluded.contains(index + 1) ? nil : center
        }
    }
}

struct BlueprintHoleAnnotation {
    let hole: HoleParameters
    let unit: LengthUnit
    let diagnostics: CutPatternDiagnostics?

    var lines: [String] {
        let depth = switch hole.depth {
        case .blind(let amount): hole.drillPointAngle == nil ? "\(length(amount)) deep" : "\(length(amount)) cylindrical"
        case .throughAll: "Through All"
        case .toFace: "To Face"
        }
        let positions = BlueprintHolePositions(hole: hole, diagnostics: diagnostics)
        let quantity = hole.pattern != nil || hole.sketchCenters != nil ? "\(positions.cutCount)× " : ""
        var result = ["\(quantity)Ø\(length(hole.diameter)) · \(depth)"]
        switch hole.entrance {
        case .standard: break
        case .counterbore(let diameter, let depth):
            result.append("Counterbore Ø\(length(diameter)) · \(length(depth)) deep")
        case .countersink(let diameter, let angle):
            result.append("Countersink Ø\(length(diameter)) · \(Dimensions.formatAngle(angle))°")
        }
        if let angle = hole.drillPointAngle, let total = hole.totalBlindDepth {
            result.append("Drill point \(Dimensions.formatAngle(angle))° · \(length(total)) to tip")
        }
        switch hole.pattern {
        case .rectangular(let grid):
            result.append("Grid \(grid.columns)×\(grid.rows)")
            var steps: [String] = []
            if grid.columns > 1 { steps.append("X \(signedLength(grid.columnSpacing))") }
            if grid.rows > 1 { steps.append("Y \(signedLength(grid.rowSpacing))") }
            result.append(steps.joined(separator: " · "))
        case .circular(let pattern):
            let diameter = hole.pitchCircle?.diameter ?? 2 * simd_distance(pattern.center, hole.center)
            result.append("PCD Ø\(length(diameter)) · \(signedAngle(pattern.angularStep))° step")
            if abs(pattern.sweep) < 2 * .pi {
                result.append("\(signedAngle(pattern.sweep))° sweep")
            }
        case nil: break
        }
        if (hole.pattern != nil || hole.sketchCenters != nil), positions.cutCount < positions.count {
            let reasons = [(positions.omitted.count, "omitted"), (positions.missed.count, "off stock"),
                           (positions.coincident.count, "coincident")]
                .compactMap { count, label in count > 0 ? "\(count) \(label)" : nil }
            result.append((["\(positions.count) planned"] + reasons).joined(separator: " · "))
        }
        return result
    }

    private func length(_ value: Double) -> String { "\(Dimensions.format(value, unit: unit)) \(unit.rawValue)" }

    private func signedLength(_ value: Double) -> String { (value > 0 ? "+" : "") + length(value) }

    private func signedAngle(_ value: Double) -> String { (value > 0 ? "+" : "") + Dimensions.formatAngle(value) }
}
