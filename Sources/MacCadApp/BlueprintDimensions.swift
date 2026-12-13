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
            var vector = SIMD3<Float>.zero; vector[index] = 1; return vector
        }
    }

    struct Witness: Equatable {
        let axis: Axis
        let start: CGPoint, end: CGPoint
        let startWitness: CGPoint, endWitness: CGPoint
        let label: CGPoint
    }

    struct Layout: Equatable { let horizontal: Witness; let vertical: Witness }

    let minimum: SIMD3<Double>
    let maximum: SIMD3<Double>

    init?(bounds: [SolidProperties]) {
        guard let first = bounds.first else { return nil }
        var minimum = first.minimum, maximum = first.maximum
        for body in bounds {
            guard (0..<3).allSatisfy({ body.minimum[$0].isFinite && body.maximum[$0].isFinite && body.minimum[$0] <= body.maximum[$0] }) else {
                return nil
            }
            minimum = simd_min(minimum, body.minimum); maximum = simd_max(maximum, body.maximum)
        }
        self.minimum = minimum; self.maximum = maximum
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
        let axes = axes(for: orientation), tol: Float = 1e-6
        let h = camera.projectedOffset(axes[0].direction), v = camera.projectedOffset(axes[1].direction)
        // At the poles the viewing direction can match Top or Bottom while the sketch axes are rolled.
        guard abs(h.x) > 1 - tol, abs(h.y) < tol, abs(v.y) > 1 - tol, abs(v.x) < tol else { return nil }
        let depth = camera.projectedOffset(simd_cross(axes[0].direction, axes[1].direction))
        return abs(depth.x) < tol && abs(depth.y) < tol ? orientation : nil
    }

    /// The supplied region uses full viewport coordinates and is intersected with the Blueprint pane.
    func layout(in projection: BlueprintProjection, available: CGRect) -> Layout? {
        let region = available.intersection(projection.pane)
        guard !region.isEmpty, let orientation = Self.alignedOrientation(of: projection.camera),
              let box = projectedBounds(in: projection), region.contains(box.insetBy(dx: -3, dy: -3)),
              box.width >= 8, box.height >= 8 else { return nil }
        let axes = Self.axes(for: orientation)
        for hSide: CGFloat in [1, -1] {
            let edgeY = hSide > 0 ? box.maxY : box.minY, lineY = edgeY + hSide * 16
            let horizontal = Witness(axis: axes[0], start: CGPoint(x: box.minX, y: lineY), end: CGPoint(x: box.maxX, y: lineY),
                                     startWitness: CGPoint(x: box.minX, y: edgeY), endWitness: CGPoint(x: box.maxX, y: edgeY),
                                     label: CGPoint(x: box.midX, y: lineY + hSide * 12))
            let hLabel = Self.labelBounds(at: horizontal.label, vertical: false)
            guard region.contains(hLabel) else { continue }
            for vSide: CGFloat in [1, -1] {
                let edgeX = vSide > 0 ? box.maxX : box.minX, lineX = edgeX + vSide * 16
                let vertical = Witness(axis: axes[1], start: CGPoint(x: lineX, y: box.minY), end: CGPoint(x: lineX, y: box.maxY),
                                       startWitness: CGPoint(x: edgeX, y: box.minY), endWitness: CGPoint(x: edgeX, y: box.maxY),
                                       label: CGPoint(x: lineX + vSide * 12, y: box.midY))
                let vLabel = Self.labelBounds(at: vertical.label, vertical: true)
                if region.contains(vLabel), !vLabel.intersects(hLabel) { return Layout(horizontal: horizontal, vertical: vertical) }
            }
        }
        return nil
    }

    fileprivate static let labelSize = CGSize(width: 128, height: 18)

    private static func labelBounds(at point: CGPoint, vertical: Bool) -> CGRect {
        let w = vertical ? labelSize.height : labelSize.width, h = vertical ? labelSize.width : labelSize.height
        return CGRect(x: point.x - w / 2, y: point.y - h / 2, width: w, height: h)
    }

    private func projectedBounds(in projection: BlueprintProjection) -> CGRect? {
        var minX = CGFloat.infinity, minY = CGFloat.infinity, maxX = -CGFloat.infinity, maxY = -CGFloat.infinity
        for mask in 0..<8 {
            let corner = SIMD3(mask & 1 == 0 ? minimum.x : maximum.x,
                               mask & 2 == 0 ? minimum.y : maximum.y,
                               mask & 4 == 0 ? minimum.z : maximum.z)
            guard let point = projection.projectedPoint(corner), point.x.isFinite, point.y.isFinite else { return nil }
            minX = min(minX, point.x); minY = min(minY, point.y)
            maxX = max(maxX, point.x); maxY = max(maxY, point.y)
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

struct BlueprintDimensionsOverlay: View {
    enum Annotation: CaseIterable, Hashable { case summary, horizontal, vertical }

    let dimensions: BlueprintDimensions; let scope: String; let camera: Camera
    let split: Double; let unit: LengthUnit; let style: WorkspaceStyle; let topClearance: CGFloat
    let reportFrame: (Annotation, CGRect?) -> Void
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        GeometryReader { geometry in
            if let projection = BlueprintProjection(camera: camera, split: split, size: geometry.size, displayScale: displayScale) {
                let pane = projection.pane, margin = min(12, pane.width * 0.10)
                let region = CGRect(x: pane.minX + margin, y: topClearance, width: pane.width - 2 * margin,
                                    height: max(0, pane.maxY - topClearance - 60))
                let axes = BlueprintDimensions.axes(for: BlueprintDimensions.alignedOrientation(of: camera))
                let summary = axes.map { "\($0.rawValue) \(value(for: $0))" }.joined(separator: ", ")
                if let layout = dimensions.layout(in: projection, available: region) {
                    ZStack(alignment: .topLeading) {
                        Canvas { context, _ in
                            var ink = context; ink.clip(to: Path(region))
                            draw(layout.horizontal, vertical: false, in: ink)
                            draw(layout.vertical, vertical: true, in: ink)
                        }
                        guideLabel(layout.horizontal, annotation: .horizontal)
                        guideLabel(layout.vertical, annotation: .vertical)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text("Overall dimensions, \(scope)")).accessibilityValue(Text(summary))
                } else if !region.isEmpty {
                    reporting(.summary, readout(axes, width: min(160, region.width), summary: summary))
                        .frame(width: region.width, height: region.height, alignment: .topTrailing)
                        .clipped().position(x: region.midX, y: region.midY)
                }
            }
        }
        .allowsHitTesting(false)
    }

    private func reporting(_ annotation: Annotation, _ content: some View) -> some View {
        content
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .named("Solid viewport"))
            } action: {
                reportFrame(annotation, $0)
            }
            .onDisappear { reportFrame(annotation, nil) }
    }

    private func guideLabel(_ witness: BlueprintDimensions.Witness, annotation: Annotation) -> some View {
        reporting(annotation, Text("\(witness.axis.rawValue) \(value(for: witness.axis))")
            .font(.system(size: 11, weight: .medium, design: .monospaced)).foregroundStyle(style.linear)
            .fixedSize().padding(.horizontal, 3).padding(.vertical, 1)
            .background(style.paper.opacity(0.94), in: RoundedRectangle(cornerRadius: 3)))
            .rotationEffect(.degrees(annotation == .vertical ? -90 : 0))
            .position(witness.label)
            .accessibilityHidden(true)
    }

    private func value(for axis: BlueprintDimensions.Axis) -> String {
        let length = dimensions.extent(axis)
        let formatted = length > 0 && length / unit.multiplier < 0.000001
            ? Dimensions.formatMeasurement(length / unit.multiplier, fractionDigits: 6, grouped: false)
            : Dimensions.format(length, unit: unit)
        return "\(formatted) \(unit.rawValue)"
    }

    private func readout(_ axes: [BlueprintDimensions.Axis], width: CGFloat, summary: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Overall · \(scope)").font(.caption2.weight(.semibold)).foregroundStyle(style.secondary).lineLimit(1)
            ForEach(axes, id: \.self) { axis in
                HStack(spacing: 3) {
                    Text(axis.rawValue).foregroundStyle(style.linear)
                    Spacer(minLength: 0)
                    Text(value(for: axis)).foregroundStyle(style.ink).lineLimit(1).minimumScaleFactor(0.5)
                }
                .font(.system(.caption, design: .monospaced))
            }
        }
        .padding(.horizontal, width < 80 ? 4 : 9).padding(.vertical, 6)
        .frame(width: width, alignment: .leading)
        .background(style.paper.opacity(0.96), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(style.linear.opacity(0.25), lineWidth: 1))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Overall dimensions, \(scope)")).accessibilityValue(Text(summary))
    }

    private func draw(_ witness: BlueprintDimensions.Witness, vertical: Bool, in context: GraphicsContext) {
        let tint = style.linear
        var lines = Path(), measure = Path()
        for (anchor, endpoint) in [(witness.startWitness, witness.start), (witness.endWitness, witness.end)] {
            let dir = vertical ? CGPoint(x: endpoint.x > anchor.x ? 1 : -1, y: 0)
                               : CGPoint(x: 0, y: endpoint.y > anchor.y ? 1 : -1)
            lines.move(to: CGPoint(x: anchor.x + dir.x * 2, y: anchor.y + dir.y * 2))
            lines.addLine(to: CGPoint(x: endpoint.x + dir.x * 3, y: endpoint.y + dir.y * 3))
        }
        context.stroke(lines, with: .color(tint.opacity(0.67)), lineWidth: 0.75)
        measure.move(to: witness.start); measure.addLine(to: witness.end)
        for point in [witness.start, witness.end] {
            measure.move(to: CGPoint(x: point.x - 2.5, y: point.y + 2.5))
            measure.addLine(to: CGPoint(x: point.x + 2.5, y: point.y - 2.5))
        }
        context.stroke(measure, with: .color(tint), lineWidth: 1)
    }
}

struct HoleCutPositions {
    enum Outcome: String {
        case cut = "Cuts", omitted = "Omitted", missed = "Misses stock", coincident = "Coincides with seed"
    }

    let count: Int
    let omitted: Set<Int>
    let missed: Set<Int>
    let coincident: Set<Int>

    init(hole: HoleParameters, diagnostics: CutPatternDiagnostics?) {
        let positions = hole.pattern?.holePositions ?? []
        let count = hole.pattern == nil ? (hole.sketchCenters?.count ?? 1) : positions.count
        func active(_ indices: [Int]?) -> Set<Int> { Set((indices ?? []).filter { (1...count).contains($0) }) }
        let modeledOmissions = positions.enumerated().compactMap { hole.omittedPositions.contains($1) ? $0 + 1 : nil }
        self.count = count
        // Each excluded position gets one reason, with explicit omissions taking priority.
        omitted = active(diagnostics?.omittedPositions).union(modeledOmissions)
        missed = active(diagnostics?.positionsWithoutMaterial).subtracting(omitted)
        coincident = active(diagnostics?.coincidentPositions).subtracting(omitted).subtracting(missed)
    }

    var excluded: Set<Int> { omitted.union(missed).union(coincident) }
    var cutCount: Int { count - omitted.count - missed.count - coincident.count }

    func outcome(at position: Int) -> Outcome? {
        guard (1...count).contains(position) else { return nil }
        if omitted.contains(position) { return .omitted }
        if missed.contains(position) { return .missed }
        if coincident.contains(position) { return .coincident }
        return .cut
    }

    func centers(in guide: HolePlacementGuide) -> [Point2] {
        let excluded = excluded
        return guide.centers.enumerated().compactMap { excluded.contains($0 + 1) ? nil : $1 }
    }
}

struct BlueprintHoleAnnotation {
    let hole: HoleParameters; let unit: LengthUnit; let diagnostics: CutPatternDiagnostics?
    let lengthScale: Double; let angularSense: Double
    let retainedCount: Int?
    let verifiedPreset: HolePreset?
    let includesExistingSeed: Bool

    init(hole: HoleParameters, unit: LengthUnit, diagnostics: CutPatternDiagnostics?, lengthScale: Double = 1, angularSense: Double = 1,
         retainedCount: Int? = nil, verifiedPreset: HolePreset? = nil, includesExistingSeed: Bool = false) {
        self.hole = hole; self.unit = unit; self.diagnostics = diagnostics
        self.lengthScale = lengthScale; self.angularSense = angularSense
        self.retainedCount = retainedCount; self.verifiedPreset = verifiedPreset
        self.includesExistingSeed = includesExistingSeed
    }

    var lines: [String] {
        let depth = switch hole.depth {
        case .blind(let amount): hole.drillPointAngle == nil ? "\(length(amount)) deep" : "\(length(amount)) cylindrical"
        case .throughAll: "Through All"
        case .toFace: "To Face"
        }
        let positions = HoleCutPositions(hole: hole, diagnostics: diagnostics)
        let isMultiple = hole.pattern != nil || hole.sketchCenters != nil
        let cutCount = retainedCount ?? positions.cutCount
        let isSubset = cutCount < positions.cutCount
        var result = ["\(isMultiple ? "\(cutCount)× " : "")Ø\(length(hole.diameter)) · \(depth)"]
        if let verifiedPreset { result.append(verifiedPreset.label) }
        if let offset = hole.endOffset, offset != 0 { result.append("End offset \(signedLength(offset))") }
        switch hole.entrance {
        case .standard: break
        case .counterbore(let d, let depth): result.append("Counterbore Ø\(length(d)) · \(length(depth)) deep")
        case .countersink(let d, let angle): result.append("Countersink Ø\(length(d)) · \(Dimensions.formatAngle(angle))°")
        }
        if let angle = hole.drillPointAngle, let total = hole.totalBlindDepth {
            result.append("Drill point \(Dimensions.formatAngle(angle))° · \(length(total)) to tip")
        }
        switch hole.pattern {
        case .rectangular(let grid):
            let label = isSubset ? "Source grid" : "Grid"
            let rotated = grid.angle != 0
            let heading = rotated ? " · \(signedAngle(grid.angle * angularSense))°" : ""
            result.append("\(label) \(grid.columns)×\(grid.rows)\(heading)")
            let steps = [(grid.columns > 1, rotated ? "Col" : "X", grid.columnSpacing),
                         (grid.rows > 1, rotated ? "Row" : "Y", grid.rowSpacing)]
                .compactMap { $0.0 ? "\($0.1) \(signedLength($0.2))" : nil }
            result.append(steps.joined(separator: " · "))
        case .circular(let pattern):
            let diameter = hole.pitchCircle?.diameter ?? 2 * simd_distance(pattern.center, hole.center)
            let label = isSubset ? "Source PCD" : "PCD"
            result.append("\(label) Ø\(length(diameter)) · \(signedAngle(pattern.angularStep * angularSense))° step")
            if abs(pattern.sweep) < 2 * .pi { result.append("\(signedAngle(pattern.sweep * angularSense))° sweep") }
        case nil: break
        }
        if isSubset { result.append("\(cutCount) of \(positions.cutCount) cut positions verified on this body") }
        if isMultiple, positions.cutCount < positions.count {
            let existing = includesExistingSeed ? 1 : 0
            let reasons = [(existing, "existing source"), (positions.omitted.count - existing, "omitted"), (positions.missed.count, "off stock"),
                           (positions.coincident.count, "coincident")].compactMap { $0 > 0 ? "\($0) \($1)" : nil }
            result.append((["\(positions.count) planned"] + reasons).joined(separator: " · "))
        }
        return result
    }

    private func length(_ value: Double) -> String { "\(Dimensions.format(value * lengthScale, unit: unit)) \(unit.rawValue)" }
    private func signedLength(_ value: Double) -> String { (value > 0 ? "+" : "") + length(value) }
    private func signedAngle(_ value: Double) -> String { (value > 0 ? "+" : "") + Dimensions.formatAngle(value) }
}
