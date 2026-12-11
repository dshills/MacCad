@preconcurrency import CoreGraphics
import CoreText
import Foundation

/// The ordered marks on one physical drawing sheet. Coordinates are PDF points, y up.
struct ShopDrawingVectorPage: Sendable {
    static let pointsPerMillimeter = 72.0 / 25.4

    enum Layer: String, CaseIterable, Sendable {
        case sheet = "SHEET"
        case visible = "VISIBLE"
        case hidden = "HIDDEN"
        case center = "CENTER"
        case section = "SECTION"
        case hatch = "HATCH"
        case dimensions = "DIMENSIONS"
        case notes = "NOTES"
        case detail = "DETAIL"
        case reference = "REFERENCE"
    }

    struct Clip: Sendable {
        let path: CGPath
        let rule: CGPathFillRule
    }

    struct Stroke: Sendable {
        let color: CGColor
        let width: CGFloat
        let dash: [CGFloat]
        let phase: CGFloat
        let join: CGLineJoin
        let cap: CGLineCap
    }

    struct Text: Sendable {
        let value: String
        let origin: CGPoint
        let rotation: CGFloat
        let fontName: String
        let fontSize: CGFloat
        let color: CGColor
    }

    enum Content: Sendable {
        case stroke(CGPath, Stroke)
        case fill(CGPath, CGColor)
        case text(Text)
    }

    struct Item: Sendable {
        let layer: Layer
        let clips: [Clip]
        let content: Content
    }

    let bounds: CGRect
    let items: [Item]
}

enum ShopDrawingExportFormat: String, CaseIterable, Sendable {
    case pdf, svg, dxf

    var title: String { rawValue.uppercased() }

    func encode(_ drawing: ShopDrawingPDF) throws -> Data {
        try Task.checkCancellation()
        guard drawing.issues.isEmpty else { throw ShopDrawingError.message(drawing.issues.joined(separator: " ")) }
        if self == .pdf { return drawing.data }
        guard let page = drawing.vectorPage else {
            throw ShopDrawingError.message("The drawing exceeds the editable vector export limit.")
        }
        switch self {
        case .pdf: return drawing.data
        case .svg: return try ShopDrawingSVG.encode(page)
        case .dxf: return try ShopDrawingDXF.encode(page)
        }
    }
}

/// Draws the PDF and, when requested, records the same paths and text before PDF encoding.
final class ShopDrawingCanvas {
    private struct State {
        var stroke = CGColor(gray: 0, alpha: 1)
        var fill = CGColor(gray: 0, alpha: 1)
        var lineWidth: CGFloat = 1
        var dashPhase: CGFloat = 0
        var dash: [CGFloat] = []
        var join: CGLineJoin = .miter
        var transform = CGAffineTransform.identity
        var clips: [ShopDrawingVectorPage.Clip] = []
    }

    private let pdf: CGContext
    private var capturing: Bool
    private var state = State()
    private var stack: [State] = []
    private var path = CGMutablePath()
    private var items: [ShopDrawingVectorPage.Item] = []
    private var layer: ShopDrawingVectorPage.Layer = .sheet

    init(pdf: CGContext, captureVectors: Bool) {
        self.pdf = pdf
        capturing = captureVectors
    }

    func page(in bounds: CGRect) -> ShopDrawingVectorPage? {
        capturing ? ShopDrawingVectorPage(bounds: bounds, items: items) : nil
    }

    func withLayer<T>(_ layer: ShopDrawingVectorPage.Layer, draw: () throws -> T) rethrows -> T {
        let prior = self.layer
        self.layer = layer
        defer { self.layer = prior }
        return try draw()
    }

    func saveGState() {
        pdf.saveGState()
        if capturing { stack.append(state) }
    }

    func restoreGState() {
        pdf.restoreGState()
        if capturing, let previous = stack.popLast() { state = previous }
    }

    func translateBy(x: CGFloat, y: CGFloat) {
        pdf.translateBy(x: x, y: y)
        if capturing { state.transform = state.transform.translatedBy(x: x, y: y) }
    }

    func rotate(by angle: CGFloat) {
        pdf.rotate(by: angle)
        if capturing { state.transform = state.transform.rotated(by: angle) }
    }

    func setLineWidth(_ width: CGFloat) {
        pdf.setLineWidth(width)
        state.lineWidth = width
    }

    func setLineDash(phase: CGFloat, lengths: [CGFloat]) {
        pdf.setLineDash(phase: phase, lengths: lengths)
        state.dashPhase = phase
        state.dash = lengths
    }

    func setLineJoin(_ join: CGLineJoin) {
        pdf.setLineJoin(join)
        state.join = join
    }

    func setStrokeColor(_ color: CGColor) {
        pdf.setStrokeColor(color)
        state.stroke = color
    }

    func setFillColor(_ color: CGColor) {
        pdf.setFillColor(color)
        state.fill = color
    }

    func addLines(between points: [CGPoint]) {
        pdf.addLines(between: points)
        if capturing { path.addLines(between: points) }
    }

    func addPath(_ newPath: CGPath) {
        pdf.addPath(newPath)
        if capturing { path.addPath(newPath) }
    }

    func addRect(_ rect: CGRect) {
        pdf.addRect(rect)
        if capturing { path.addRect(rect) }
    }

    func strokePath() {
        pdf.strokePath()
        if capturing {
            recordStroke(path)
            path = CGMutablePath()
        }
    }

    func stroke(_ rect: CGRect) {
        pdf.stroke(rect)
        if capturing { recordStroke(CGPath(rect: rect, transform: nil)) }
    }

    func strokeEllipse(in rect: CGRect) {
        pdf.strokeEllipse(in: rect)
        if capturing { recordStroke(CGPath(ellipseIn: rect, transform: nil)) }
    }

    func fill(_ rect: CGRect) {
        pdf.fill(rect)
        if capturing { recordFill(CGPath(rect: rect, transform: nil)) }
    }

    func fillEllipse(in rect: CGRect) {
        pdf.fillEllipse(in: rect)
        if capturing { recordFill(CGPath(ellipseIn: rect, transform: nil)) }
    }

    func clip(using rule: CGPathFillRule = .winding) {
        pdf.clip(using: rule)
        if capturing {
            if let transformed = transform(path) { state.clips.append(.init(path: transformed, rule: rule)) }
            path = CGMutablePath()
        }
    }

    func clip(to rect: CGRect) {
        pdf.clip(to: rect)
        if capturing, let transformed = transform(CGPath(rect: rect, transform: nil)) {
            state.clips.append(.init(path: transformed, rule: .winding))
        }
    }

    func drawText(_ line: CTLine, value: String, at position: CGPoint, fontName: String, size: CGFloat, color: CGColor) {
        pdf.textMatrix = .identity
        pdf.textPosition = position
        CTLineDraw(line, pdf)
        if capturing {
            record(.text(.init(value: value, origin: position.applying(state.transform),
                               rotation: atan2(state.transform.b, state.transform.a),
                               fontName: fontName, fontSize: size, color: color)))
        }
    }

    private func transform(_ path: CGPath) -> CGPath? {
        var matrix = state.transform
        return path.copy(using: &matrix)
    }

    private func recordStroke(_ path: CGPath) {
        guard capturing, !path.isEmpty, let transformed = transform(path) else { return }
        let stroke = ShopDrawingVectorPage.Stroke(color: state.stroke, width: state.lineWidth, dash: state.dash,
                                                 phase: state.dashPhase, join: state.join, cap: .butt)
        record(.stroke(transformed, stroke))
    }

    private func recordFill(_ path: CGPath) {
        if let transformed = transform(path) { record(.fill(transformed, state.fill)) }
    }

    private func record(_ content: ShopDrawingVectorPage.Content) {
        // A large sheet can still complete its PDF without retaining unbounded alternate-format data.
        guard items.count < 200_000 else {
            capturing = false
            items.removeAll()
            stack.removeAll()
            state.clips.removeAll()
            return
        }
        items.append(.init(layer: layer, clips: state.clips, content: content))
    }
}
