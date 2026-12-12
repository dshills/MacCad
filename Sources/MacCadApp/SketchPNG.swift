import CoreGraphics
import CoreText
import Foundation
import ImageIO
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers

/// An isolated export of the authored sketch, independent of canvas navigation and editing overlays.
enum SketchPNG {
    static let maximumPixelDimension = 4096
    private static let maximumItems = 1024

    struct Source: Equatable, Sendable {
        let draft: SketchDraft
        let unit: LengthUnit
        let projectedEntities: Set<CADID>

        init(draft: SketchDraft, unit: LengthUnit, projectedEntities: Set<CADID> = []) {
            self.draft = draft
            self.unit = unit
            self.projectedEntities = projectedEntities
        }

        @MainActor init(session: SketchSession, unit: LengthUnit) {
            self.init(draft: session.draft, unit: unit, projectedEntities: session.projectedEntities)
        }
    }

    struct Annotation: Equatable, Sendable {
        let id: CADID
        let kind: SketchConstraint.Kind
        let label: String
    }

    struct Result: Sendable {
        let data: Data
        let width: Int
        let height: Int
        let entityCount: Int
        let annotations: [Annotation]
        let omittedAnnotations: [Annotation]
        var unplacedAnnotationCount: Int { omittedAnnotations.count }
    }

    private enum Failure: LocalizedError {
        case dimensions, empty, complexity, invalidSketch, encoding

        var errorDescription: String? {
            switch self {
            case .dimensions: "Choose a sketch image from 320 × 240 to 4096 × 4096 pixels."
            case .empty: "Add sketch curves before exporting a PNG."
            case .complexity: "Sketch PNG export supports up to 1,024 curves and 1,024 constraints."
            case .invalidSketch: "The sketch contains geometry or dimensions that cannot be drawn."
            case .encoding: "The sketch PNG could not be encoded."
            }
        }
    }

    static func render(_ source: Source, width: Int = 1800, height: Int = 1320) async throws -> Result {
        try Task.checkCancellation()
        let work = Task.detached(priority: .userInitiated) { try rasterize(source, width: width, height: height) }
        return try await withTaskCancellationHandler {
            let image = try await work.value
            try Task.checkCancellation()
            return image
        } onCancel: { work.cancel() }
    }

    private static func rasterize(_ source: Source, width: Int, height: Int) throws -> Result {
        try Task.checkCancellation()
        guard (320...maximumPixelDimension).contains(width), (240...maximumPixelDimension).contains(height) else {
            throw Failure.dimensions
        }
        let draft = source.draft
        guard !draft.entities.isEmpty else { throw Failure.empty }
        guard draft.entities.count <= maximumItems, draft.constraints.count <= maximumItems else { throw Failure.complexity }
        guard Set(draft.entities.map(\.id)).count == draft.entities.count,
              Set(draft.constraints.map(\.id)).count == draft.constraints.count,
              draft.entities.allSatisfy({ $0.curve.isValid(in: draft.coordinateSpace) }),
              draft.constraints.allSatisfy(Self.hasDrawableValue) else { throw Failure.invalidSketch }

        let size = CGSize(width: width, height: height)
        let visible = draft.constraints.filter { !$0.anchorsProjectedCurve(in: source.projectedEntities) }
        let display = SketchDraft(entities: draft.entities, constraints: visible, coordinateSpace: draft.coordinateSpace)
        let drawing = try layout(display, unit: source.unit, size: size)
        try Task.checkCancellation()

        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else {
            throw Failure.encoding
        }
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        context.setFillColor(Palette.paper)
        context.fill(CGRect(origin: .zero, size: size))
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let references = source.projectedEntities.union(draft.linkedGeneratedEntities)
        for entity in draft.entities {
            try Task.checkCancellation()
            context.setStrokeColor(references.contains(entity.id) ? Palette.reference : entity.construction ? Palette.construction : Palette.ink)
            context.setLineWidth(entity.construction ? 1.45 : 2)
            if case .point(let point) = entity.curve {
                let center = drawing.plane.screen(point), radius: CGFloat = 4
                context.setLineDash(phase: 0, lengths: [])
                context.move(to: CGPoint(x: center.x - radius, y: center.y))
                context.addLine(to: CGPoint(x: center.x, y: center.y - radius))
                context.addLine(to: CGPoint(x: center.x + radius, y: center.y))
                context.addLine(to: CGPoint(x: center.x, y: center.y + radius))
                context.closePath()
                context.strokePath()
                continue
            }
            let path = drawing.plane.path(for: entity.curve)
            guard !path.isEmpty else { throw Failure.invalidSketch }
            context.setLineDash(phase: 0, lengths: entity.construction ? [7, 5] : [])
            context.addPath(path.cgPath)
            context.strokePath()
        }

        context.setLineDash(phase: 0, lengths: [])
        context.setLineWidth(1.25)
        for mark in drawing.marks {
            context.setStrokeColor(Palette.annotation(angular: mark.angular))
            context.addPath(mark.path.cgPath)
            context.strokePath()
        }
        let font = CTFontCreateWithName("Menlo-Regular" as CFString, 13, nil)
        for mark in drawing.marks {
            try Task.checkCancellation()
            drawLabel(mark, font: font, in: context)
        }
        if let legend = drawing.legend { drawLegend(legend, font: font, in: context) }

        guard let image = context.makeImage() else { throw Failure.encoding }
        let data = try encode(image)
        try Task.checkCancellation()
        return Result(data: data, width: width, height: height, entityCount: draft.entities.count,
                      annotations: drawing.annotations, omittedAnnotations: drawing.omitted)
    }

    private static func hasDrawableValue(_ constraint: SketchConstraint) -> Bool {
        switch constraint.value {
        case .scalar(let amount):
            switch constraint.kind {
            case .angle: return amount > 0 && amount < 2 * .pi
            case .radius: return Curve.supportedRadiusRange.contains(amount)
            case .length, .distance: return SketchConstraint.linearDimensionRange.contains(amount)
            case .horizontalDistance, .verticalDistance: return SketchConstraint.axisDistanceRange.contains(amount)
            default: return false
            }
        case .point(let point): return point.x.isFinite && point.y.isFinite
        case nil: return true
        }
    }

    private struct Drawing {
        let plane: Paper
        let marks: [SketchDimensionMark]
        let legend: Legend?
        let omitted: [Annotation]

        var annotations: [Annotation] {
            marks.map { Annotation(id: $0.id, kind: $0.kind, label: $0.label) } + (legend?.dimensions ?? [])
        }
    }

    private struct Legend {
        static let headerHeight: CGFloat = 31
        static let rowHeight: CGFloat = 19
        static let sideInset: CGFloat = 24
        let top: CGFloat
        let columnWidth: CGFloat
        let columns: Int
        let dimensions: [Annotation]
    }

    private static func layout(_ sketch: SketchDraft, unit: LengthUnit, size: CGSize) throws -> Drawing {
        let requested = sketch.constraints.compactMap { fallbackLabel(for: $0, unit: unit) }
        let plane = try fittedPlane(for: sketch, size: size)
        let marks = SketchDimensionMark.layout(for: sketch, in: plane, unit: unit, active: nil)
        let placed = Set(marks.map(\.id))
        let omitted = requested.filter { !placed.contains($0.id) }
        let base = Drawing(plane: plane, marks: marks, legend: nil, omitted: omitted)
        let missingDimensions = omitted.count { $0.kind.hasScalar }
        guard missingDimensions > 0 else { return base }
        try Task.checkCancellation()

        let columns = max(1, Int((size.width - 2 * Legend.sideInset) / 220))
        let maximumRows = min(8, max(1, Int(size.height / 5 / Legend.rowHeight)))
        let rows = min(maximumRows, (missingDimensions + columns - 1) / columns)
        let footerHeight = Legend.headerHeight + CGFloat(rows) * Legend.rowHeight + 8
        let reduced = try fittedPlane(for: sketch, size: CGSize(width: size.width, height: size.height - footerHeight))
        let compactMarks = SketchDimensionMark.layout(for: sketch, in: reduced, unit: unit, active: nil)
        let compactPlaced = Set(compactMarks.map(\.id))
        let remaining = requested.filter { !compactPlaced.contains($0.id) }
        let supplement = Array(remaining.lazy.filter { $0.kind.hasScalar }.prefix(rows * columns))
        let supplemented = Set(supplement.map(\.id))
        let compactOmitted = remaining.filter { !supplemented.contains($0.id) }
        guard !supplement.isEmpty, compactOmitted.count(where: { $0.kind.hasScalar }) < missingDimensions else { return base }
        let legend = Legend(top: reduced.size.height, columnWidth: (size.width - 2 * Legend.sideInset) / CGFloat(columns),
                            columns: columns, dimensions: supplement)
        return Drawing(plane: reduced, marks: compactMarks, legend: legend, omitted: compactOmitted)
    }

    private static func fallbackLabel(for constraint: SketchConstraint, unit: LengthUnit) -> Annotation? {
        let label: String
        if case .scalar(let amount) = constraint.value {
            func length() -> String { "\(Dimensions.format(amount, unit: unit)) \(unit.rawValue)" }
            switch constraint.kind {
            case .horizontalDistance: label = "X \(length())"
            case .verticalDistance: label = "Y \(length())"
            case .radius: label = "R\(length())"
            case .angle: label = "\(ModelCommand.angleText(amount))°"
            default: label = length()
            }
        } else {
            guard constraint.kind != .lockCurve else { return nil }
            label = constraint.kind.title
        }
        return Annotation(id: constraint.id, kind: constraint.kind, label: label)
    }

    private static func fittedPlane(for draft: SketchDraft, size: CGSize) throws -> Paper {
        guard let bounds = Paper.Bounds(draft: draft) else { throw Failure.empty }
        let span = bounds.maximum - bounds.minimum
        guard max(span.x, span.y).isFinite, max(span.x, span.y) > 0 else { throw Failure.invalidSketch }
        let marginX = min(120, size.width * 0.24), marginY = min(108, size.height * 0.32)
        let xScale = span.x > 0 ? (size.width - 2 * marginX) / span.x : .infinity
        let yScale = span.y > 0 ? (size.height - 2 * marginY) / span.y : .infinity
        let scale = min(xScale, yScale)
        guard scale.isFinite, scale > 0 else { throw Failure.invalidSketch }
        // Unlike interactive zoom, the export fit can frame very small valid geometry directly.
        let baseScale = min(size.width, size.height) / 90
        return Paper(size: size, center: bounds.minimum + span / 2, zoom: scale / baseScale)
    }

    private static func drawLabel(_ mark: SketchDimensionMark, font: CTFont, in context: CGContext) {
        let frame = mark.labelFrame, center = mark.labelPosition, ink = Palette.annotation(angular: mark.angular)
        context.setFillColor(Palette.paper)
        context.addPath(CGPath(roundedRect: frame, cornerWidth: 3, cornerHeight: 3, transform: nil))
        context.fillPath()
        if mark.fixedPoint {
            context.setStrokeColor(ink)
            context.strokeEllipse(in: CGRect(x: center.x - 2.6, y: center.y - 5, width: 5.2, height: 6))
            context.setFillColor(ink)
            context.fill(CGRect(x: center.x - 4.5, y: center.y - 1, width: 9, height: 6.5))
            return
        }
        drawText(mark.label, at: center, width: frame.width - 4, centered: true, ink: ink, font: font, in: context)
    }

    private static func drawLegend(_ legend: Legend, font: CTFont, in context: CGContext) {
        let x = Legend.sideInset
        context.setStrokeColor(Palette.construction)
        context.setLineWidth(0.75)
        context.move(to: CGPoint(x: x, y: legend.top + 3))
        context.addLine(to: CGPoint(x: x + legend.columnWidth * CGFloat(legend.columns), y: legend.top + 3))
        context.strokePath()
        let heading = CTFontCreateWithName("Menlo-Bold" as CFString, 13, nil)
        drawText("Additional dimensions", at: CGPoint(x: x, y: legend.top + 16), width: 250,
                 centered: false, ink: Palette.ink, font: heading, in: context)
        for (index, dimension) in legend.dimensions.enumerated() {
            let column = index % legend.columns, row = index / legend.columns
            let position = CGPoint(x: x + CGFloat(column) * legend.columnWidth,
                                   y: legend.top + Legend.headerHeight + CGFloat(row) * Legend.rowHeight)
            drawText("\(dimension.kind.title) · \(dimension.label)", at: position, width: legend.columnWidth - 10,
                     centered: false, ink: Palette.annotation(angular: dimension.kind == .angle), font: font, in: context)
        }
    }

    private static func drawText(_ text: String, at center: CGPoint, width: CGFloat, centered: Bool,
                                 ink: CGColor, font: CTFont, in context: CGContext) {
        let attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): ink
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let measured = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        let compression = measured > 0 ? min(1, width / measured) : 1
        context.saveGState()
        context.translateBy(x: center.x, y: center.y)
        context.scaleBy(x: compression, y: -1)
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: centered ? -measured / 2 : 0, y: (descent - ascent) / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    private static func encode(_ image: CGImage) throws -> Data {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw Failure.encoding
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw Failure.encoding }
        return data as Data
    }

    private enum Palette {
        static var paper: CGColor { CGColor(gray: 1, alpha: 1) }
        static var ink: CGColor { CGColor(red: 0.08, green: 0.14, blue: 0.19, alpha: 1) }
        static var construction: CGColor { CGColor(red: 0.31, green: 0.38, blue: 0.47, alpha: 1) }
        static var reference: CGColor { CGColor(red: 0.23, green: 0.37, blue: 0.56, alpha: 1) }
        static func annotation(angular: Bool) -> CGColor {
            angular ? CGColor(red: 0.43, green: 0.27, blue: 0.06, alpha: 1) : CGColor(red: 0.03, green: 0.29, blue: 0.44, alpha: 1)
        }
    }
}
