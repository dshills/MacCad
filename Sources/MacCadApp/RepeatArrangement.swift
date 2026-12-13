import AppKit
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

enum RepeatArrangementHandle: CaseIterable {
    case spacing, center, sweep

    func isAvailable(in arrangement: FeatureRepeatParameters.Arrangement) -> Bool {
        arrangement == .circular ? self != .spacing : self == .spacing
    }

    func fields(in command: ModelCommand) -> [ModelInputError.Field] {
        switch self {
        case .spacing: [command.repeatSpacingField]
        case .center: [.patternCenterX, .patternCenterY]
        case .sweep: [.sweep]
        }
    }
}

enum RepeatArrangementEdit {
    case spacing(Double), center(Point2), sweep(Double)

    var handle: RepeatArrangementHandle {
        switch self { case .spacing: .spacing; case .center: .center; case .sweep: .sweep }
    }

    var values: [Double] {
        switch self {
        case .spacing(let value), .sweep(let value): [value]
        case .center(let point): [point.x, point.y]
        }
    }
}

struct RepeatArrangementDiagram {
    struct Values {
        var spacing = 0.0, center = Point2.zero, sweep = 0.0

        mutating func place(_ edit: RepeatArrangementEdit) {
            switch edit {
            case .spacing(let value): spacing = value
            case .center(let value): center = value
            case .sweep(let value): sweep = value
            }
        }
    }

    struct Projection {
        var midpoint: Point2
        var size: CGSize
        var scale: Double

        func screen(_ point: Point2) -> CGPoint {
            let offset = (point - midpoint) * scale
            return CGPoint(x: size.width / 2 + offset.x, y: size.height / 2 - offset.y)
        }

        func local(_ point: CGPoint) -> Point2 {
            midpoint + Point2(point.x - size.width / 2, size.height / 2 - point.y) / scale
        }
    }

    let outlines: [[Point2]]
    let arrangement: FeatureRepeatParameters.Arrangement
    let count: Int
    let values: Values
    let anchor: Point2
    private let axis: Point2
    private let minimum: Point2, maximum: Point2

    init?(layout: SketchPatternLayout, arrangement: FeatureRepeatParameters.Arrangement) {
        switch layout.pattern {
        case .rectangular(let grid):
            count = grid.rows * grid.columns
            let axes = RectangularCutPattern.axes(angle: grid.angle)
            axis = arrangement == .linearY ? axes.row : axes.column
            let spacing = arrangement == .linearY ? grid.rowSpacing : grid.columnSpacing
            values = Values(spacing: spacing)
        case .circular(let circle):
            count = circle.count
            axis = .zero
            values = Values(center: circle.center, sweep: circle.sweep)
        }

        let budget = 16_384 / count
        var segments: [[Point2]] = []
        var used = 0
        var low = Point2(repeating: .infinity), high = Point2(repeating: -.infinity)
        for entity in layout.entities {
            let points = entity.curve.points
            used += points.count
            guard used <= budget else { return nil }
            for point in points {
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            segments.append(points)
        }
        guard used > 1, low.x.isFinite, high.y.isFinite else { return nil }

        self.arrangement = arrangement
        outlines = segments
        minimum = low; maximum = high
        anchor = low + (high - low) / 2
    }

    private func radial(from center: Point2) -> Point2 {
        let radial = anchor - center
        if simd_length(radial) >= simd_length(maximum - minimum) * 0.12 { return radial }
        return (outlines.lazy.flatMap { $0 }.max {
            simd_distance_squared($0, center) < simd_distance_squared($1, center)
        } ?? maximum) - center
    }

    private func rotated(_ offset: Point2, by angle: Double) -> Point2 {
        Point2(offset.x * cos(angle) - offset.y * sin(angle), offset.x * sin(angle) + offset.y * cos(angle))
    }

    func handlePosition(_ handle: RepeatArrangementHandle, values: Values) -> Point2 {
        switch handle {
        case .spacing: anchor + axis * values.spacing
        case .center: values.center
        case .sweep: values.center + rotated(radial(from: values.center), by: values.sweep)
        }
    }

    func sweepGuide(values: Values) -> [Point2] {
        let radial = radial(from: values.center)
        return (0...48).map { sample in
            values.center + rotated(radial, by: values.sweep * Double(sample) / 48)
        }
    }

    func transform(at index: Int, values: Values) -> (Point2) -> Point2 {
        if arrangement != .circular {
            let delta = axis * (Double(index) * values.spacing)
            return { $0 + delta }
        }
        let fullTurn = abs(values.sweep) == 2 * .pi
        let angle = !fullTurn && index == count - 1
            ? values.sweep : (values.sweep / Double(fullTurn ? count : count - 1)) * Double(index)
        return { values.center + rotated($0 - values.center, by: angle) }
    }

    func projection(in size: CGSize) -> Projection {
        var low = minimum, high = maximum
        if arrangement == .circular {
            let farthest = outlines.lazy.flatMap { $0 }.map { simd_distance(values.center, $0) }.max() ?? 1
            low = simd_min(low, values.center - Point2(repeating: farthest))
            high = simd_max(high, values.center + Point2(repeating: farthest))
        } else {
            let delta = axis * (Double(count - 1) * values.spacing)
            low = simd_min(low, minimum + delta)
            high = simd_max(high, maximum + delta)
            let reverse = anchor - axis * (values.spacing < 0 ? -1 : 1) * max(10, abs(values.spacing))
            low = simd_min(low, reverse)
            high = simd_max(high, reverse)
        }
        let extent = high - low
        let scale = min(max(1, size.width - 38) / max(1, extent.x), max(1, size.height - 38) / max(1, extent.y))
        return Projection(midpoint: low + extent / 2, size: size, scale: scale)
    }

    struct Drag {
        let handle: RepeatArrangementHandle
        let down: CGPoint
        let projection: Projection
        private let original: Values
        private let axis: Point2
        private var lastPointerAngle: Double
        private var sweep: Double

        init(handle: RepeatArrangementHandle, down: CGPoint, projection: Projection, diagram: RepeatArrangementDiagram) {
            self.handle = handle; self.down = down; self.projection = projection
            original = diagram.values; axis = diagram.axis
            let direction = projection.local(down) - original.center
            lastPointerAngle = atan2(direction.y, direction.x)
            sweep = original.sweep
        }

        mutating func update(at cursor: CGPoint) -> RepeatArrangementEdit {
            let local = projection.local(cursor)
            switch handle {
            case .spacing:
                return .spacing(original.spacing + simd_dot(local - projection.local(down), axis))
            case .center:
                return .center(original.center + local - projection.local(down))
            case .sweep:
                let offset = local - original.center
                if simd_length(offset) * projection.scale > 4 {
                    let pointerAngle = atan2(offset.y, offset.x)
                    let delta = (pointerAngle - lastPointerAngle).remainder(dividingBy: 2 * .pi)
                    sweep = max(-2 * .pi, min(2 * .pi, sweep + delta))
                    lastPointerAngle = pointerAngle
                }
                return .sweep(sweep)
            }
        }
    }
}

struct RepeatArrangementView: NSViewRepresentable {
    let document: SceneDocument
    let diagram: RepeatArrangementDiagram
    let style: WorkspaceStyle

    func makeNSView(context: Context) -> RepeatArrangementCanvas { RepeatArrangementCanvas() }

    func updateNSView(_ view: RepeatArrangementCanvas, context: Context) {
        view.update(document: document, diagram: diagram, style: style)
    }
}

final class RepeatArrangementCanvas: NSView {
    private struct Interaction {
        let token: UUID
        let diagram: RepeatArrangementDiagram
        var drag: RepeatArrangementDiagram.Drag
        var edit: RepeatArrangementEdit?
    }

    private weak var document: SceneDocument?
    private var diagram: RepeatArrangementDiagram?
    private var style = WorkspaceStyle(light: false)
    private var interaction: Interaction?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    func update(document: SceneDocument, diagram: RepeatArrangementDiagram, style: WorkspaceStyle) {
        self.document = document; self.diagram = diagram; self.style = style
        if let interaction, document.repeatArrangementDrag != interaction.token { self.interaction = nil }
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    func location(of handle: RepeatArrangementHandle) -> CGPoint? {
        guard let diagram, handle.isAvailable(in: diagram.arrangement) else { return nil }
        return diagram.projection(in: bounds.size).screen(diagram.handlePosition(handle, values: diagram.values))
    }

    override func resetCursorRects() {
        guard let document else { return }
        for handle in RepeatArrangementHandle.allCases where document.canDragRepeatArrangement(handle) {
            if let position = location(of: handle) {
                addCursorRect(CGRect(x: position.x - 10, y: position.y - 10, width: 20, height: 20), cursor: .openHand)
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard let diagram, let document, let command = document.command else { return }
        let cursor = convert(event.locationInWindow, from: nil)
        let handle = RepeatArrangementHandle.allCases.compactMap { handle -> (RepeatArrangementHandle, Double)? in
            guard document.canDragRepeatArrangement(handle), let position = location(of: handle) else { return nil }
            let distance = hypot(cursor.x - position.x, cursor.y - position.y)
            return distance <= 12 ? (handle, distance) : nil
        }.min { $0.1 < $1.1 }?.0
        guard let handle else { return }

        window?.makeFirstResponder(self)
        guard document.command == command, let token = document.beginRepeatArrangementDrag(handle) else { return }
        let projection = diagram.projection(in: bounds.size)
        interaction = Interaction(token: token, diagram: diagram, drag: .init(handle: handle, down: cursor,
                                                                                projection: projection, diagram: diagram))
    }

    override func mouseDragged(with event: NSEvent) {
        guard var gesture = interaction, document?.repeatArrangementDrag == gesture.token else { return }
        let cursor = convert(event.locationInWindow, from: nil)
        if gesture.edit != nil || hypot(cursor.x - gesture.drag.down.x, cursor.y - gesture.drag.down.y) >= 2 {
            gesture.edit = gesture.drag.update(at: cursor)
            interaction = gesture
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        mouseDragged(with: event)
        guard let interaction else { return }
        self.interaction = nil
        needsDisplay = true
        document?.finishRepeatArrangementDrag(interaction.token, edit: interaction.edit)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, discardDrag() { return }
        super.keyDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        _ = discardDrag()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if window !== newWindow { _ = discardDrag() }
        super.viewWillMove(toWindow: newWindow)
    }

    private func discardDrag() -> Bool {
        guard let interaction else { return false }
        self.interaction = nil
        needsDisplay = true
        return document?.cancelRepeatArrangementDrag(interaction.token) == true
    }

    override func draw(_ dirtyRect: NSRect) {
        let paper = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)
        NSColor(style.paper).setFill()
        paper.fill()
        NSColor(style.secondary).withAlphaComponent(0.24).setStroke()
        paper.stroke()
        guard bounds.width >= 20, bounds.height >= 20, let diagram = interaction?.diagram ?? diagram else { return }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        paper.addClip()
        let projection = interaction?.drag.projection ?? diagram.projection(in: bounds.size)
        var values = diagram.values
        if let edit = interaction?.edit { values.place(edit) }

        let axisColor = NSColor(style.secondary).withAlphaComponent(0.34)
        let origin = projection.screen(.zero)
        if bounds.minY + 14..<bounds.maxY ~= origin.y {
            stroke([CGPoint(x: 0, y: origin.y), CGPoint(x: bounds.maxX, y: origin.y)], color: axisColor)
            label("X", at: CGPoint(x: bounds.maxX - 10, y: origin.y - 14), color: NSColor(style.secondary))
        }
        if bounds.minX..<bounds.maxX - 10 ~= origin.x {
            stroke([CGPoint(x: origin.x, y: 0), CGPoint(x: origin.x, y: bounds.maxY)], color: axisColor)
            label("Y", at: CGPoint(x: origin.x + 4, y: 2), color: NSColor(style.secondary))
        }
        if diagram.arrangement == .circular {
            stroke(diagram.sweepGuide(values: values).map(projection.screen), color: axisColor, dashed: true)
        } else {
            let last = diagram.transform(at: diagram.count - 1, values: values)(diagram.anchor)
            stroke([projection.screen(diagram.anchor), projection.screen(last)], color: axisColor, dashed: true)
        }

        var labels: [CGRect] = []
        let sourceColor = NSColor(style.ink), copyColor = NSColor(style.linear)
        for index in 0..<diagram.count {
            let placement = diagram.transform(at: index, values: values)
            let color = index == 0 ? sourceColor : copyColor
            for outline in diagram.outlines {
                stroke(outline.map { projection.screen(placement($0)) }, color: color)
            }
            let anchor = projection.screen(placement(diagram.anchor))
            let title = index == 0 ? "Source" : "\(index + 1)"
            let position = CGPoint(x: anchor.x + 8, y: anchor.y + 6)
            let area = CGRect(x: position.x, y: position.y, width: CGFloat(title.count * 6 + 4), height: 12)
            if bounds.contains(area), !labels.contains(where: { $0.intersects(area) }) {
                label(title, at: position, color: color)
                labels.append(area)
            }
        }
        for handle in RepeatArrangementHandle.allCases where handle.isAvailable(in: diagram.arrangement) {
            let position = projection.screen(diagram.handlePosition(handle, values: values))
            let active = interaction?.drag.handle == handle
            let enabled = active || document?.canDragRepeatArrangement(handle) == true
            drawHandle(handle, at: position, enabled: enabled)
        }
    }

    private func drawHandle(_ handle: RepeatArrangementHandle, at point: CGPoint, enabled: Bool) {
        let extent = CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10)
        let color = NSColor(enabled ? style.count : style.secondary)
        let marker = handle == .center ? NSBezierPath(ovalIn: extent) : NSBezierPath(roundedRect: extent, xRadius: 2, yRadius: 2)
        NSColor(style.paper).setFill()
        marker.fill()
        color.setStroke()
        marker.lineWidth = 1.6
        marker.stroke()
        if handle == .center {
            stroke([CGPoint(x: point.x - 2, y: point.y), CGPoint(x: point.x + 2, y: point.y)], color: color)
            stroke([CGPoint(x: point.x, y: point.y - 2), CGPoint(x: point.x, y: point.y + 2)], color: color)
        }
    }

    private func stroke(_ points: [CGPoint], color: NSColor, dashed: Bool = false) {
        guard let first = points.first else { return }
        let path = NSBezierPath()
        path.move(to: first)
        for point in points.dropFirst() { path.line(to: point) }
        if dashed { path.setLineDash([3, 3], count: 2, phase: 0) }
        color.setStroke()
        path.lineWidth = 1.1
        path.stroke()
    }

    private func label(_ title: String, at point: CGPoint, color: NSColor) {
        (title as NSString).draw(at: point, withAttributes: [
            .font: NSFont.monospacedSystemFont(ofSize: 9, weight: .medium), .foregroundColor: color,
        ])
    }
}
