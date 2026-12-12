import CoreGraphics
import CoreText
import Foundation
import MacCadCore
import MacCadSketch
import simd

enum ExplodedAssemblyPresentation {
    struct ShadedView: Sendable {
        let image: CGImage
        let bounds: CGRect
        let anchors: [CADID: SIMD2<Double>]
    }

    private static let groupColors: [UInt32] = [0x729AB4, 0x9DAFBE, 0x54B7C2, 0xEE9E59, 0x8BADCA, 0xB4C7DC]

    static func color(for groupNumber: Int?) -> SIMD3<Float> {
        guard let groupNumber, groupNumber > 0 else { return rgb(0xADB8C3) }
        return rgb(groupColors[(groupNumber - 1) % groupColors.count])
    }

    static func draw(_ drawing: ExplodedAssemblyDrawing, exploded: ShadedView, assembled: ShadedView,
                     in context: CGContext, page: CGRect, featureCount: Int) throws {
        guard valid(exploded.bounds), valid(assembled.bounds) else {
            throw ShopDrawingError.message("The assembly has no drawable presentation bounds.")
        }
        try Designer(context: context, page: page).draw(drawing, exploded: exploded,
                                                       assembled: assembled, featureCount: featureCount)
    }

    private static func valid(_ bounds: CGRect) -> Bool {
        bounds.width > 0 && bounds.height > 0 && bounds.minX.isFinite && bounds.maxX.isFinite
            && bounds.minY.isFinite && bounds.maxY.isFinite
    }

    private static func rgb(_ hex: UInt32) -> SIMD3<Float> {
        SIMD3(Float((hex >> 16) & 255), Float((hex >> 8) & 255), Float(hex & 255)) / 255
    }

    private static func ink(_ rgb: SIMD3<Float>, alpha: CGFloat = 1) -> CGColor {
        CGColor(red: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: alpha)
    }

    private struct Placement {
        let source: CGRect
        let frame: CGRect

        var scale: CGFloat { min(frame.width / source.width, frame.height / source.height) }

        func point(_ point: SIMD2<Double>) -> CGPoint {
            CGPoint(x: frame.midX + (point.x - source.midX) * scale,
                    y: frame.midY + (point.y - source.midY) * scale)
        }

        func rect(_ bounds: CGRect) -> CGRect {
            CGRect(origin: point(SIMD2(bounds.minX, bounds.minY)),
                   size: CGSize(width: bounds.width * scale, height: bounds.height * scale))
        }
    }

    private struct Designer {
        let context: CGContext
        let page: CGRect

        private let paper = ink(rgb(0x101D2B))
        private let panel = ink(rgb(0x16283A))
        private let gridColor = ink(rgb(0x223C50))
        private let rule = ink(rgb(0x48667C))
        private let foreground = ink(rgb(0xEDF5F8))
        private let secondary = ink(rgb(0xADC4D5))
        private let accent = ink(rgb(0x84DEE0))
        private let guide = ink(rgb(0x8CDAE4), alpha: 0.76)
        private let edge = ink(rgb(0xD0E8F5), alpha: 0.19)

        func draw(_ drawing: ExplodedAssemblyDrawing, exploded: ShadedView, assembled: ShadedView,
                  featureCount: Int) throws {
            let left = page.minX + 44, right = page.maxX - 44
            let top = page.maxY - 37, bottom = page.minY + 47
            let leftWidth = 302.0
            let field = CGRect(x: left + leftWidth + 26, y: bottom + 33,
                               width: right - left - leftWidth - 26, height: top - bottom - 76)
            let legend = CGRect(x: right - 228, y: field.minY + 10, width: 228, height: field.height - 17)
            let modelFrame = CGRect(x: field.minX + 16, y: field.minY + 13,
                                    width: legend.minX - field.minX - 65, height: field.height - 26)
            let inset = CGRect(x: left, y: bottom + 53, width: leftWidth, height: 255)
            let groups = Array(drawing.groups.prefix(ExplodedAssemblyDrawing.maximumLabelCount))

            fill(page, with: paper)
            fill(CGRect(x: page.minX, y: page.minY, width: 7, height: page.height), with: accent)
            caption("EXPLODED ASSEMBLY", left, top, color: accent)
            caption("MODEL REVISION \(drawing.revision)", legend.minX, top, color: secondary, width: legend.width)
            line([CGPoint(x: left, y: top - 15), CGPoint(x: right, y: top - 15)], color: rule, width: 0.8)
            drawTitle(drawing.title, x: left, top: field.maxY, width: leftWidth)
            drawCounts(bodies: drawing.bodies.count, featureCount: featureCount, x: left,
                       y: field.maxY - 184, width: leftWidth)
            drawAssembled(assembled, in: inset)

            let source = groups.reduce(exploded.bounds) { bounds, group in
                let lowX = min(bounds.minX, group.from.x, group.to.x)
                let lowY = min(bounds.minY, group.from.y, group.to.y)
                return CGRect(x: lowX, y: lowY, width: max(bounds.maxX, group.from.x, group.to.x) - lowX,
                              height: max(bounds.maxY, group.from.y, group.to.y) - lowY)
            }
            let placement = Placement(source: source, frame: modelFrame)
            drawGrid(in: field)
            for group in groups { drawMotion(from: placement.point(group.from), to: placement.point(group.to)) }
            drawImage(exploded.image, in: placement.rect(exploded.bounds))
            try drawOutlines(drawing.outlines, at: placement)
            try drawLegend(groups, anchors: exploded.anchors, placement: placement, frame: legend, unit: drawing.unit)

            line([CGPoint(x: left, y: bottom + 13), CGPoint(x: right, y: bottom + 13)], color: rule, width: 0.8)
            let hidden = drawing.hiddenBodyCount
            let omission = hidden == 0 ? "" : " · \(hidden) hidden group \(hidden == 1 ? "body" : "bodies") omitted"
            text("Isometric (NTS) · Dimensions in \(drawing.unit.rawValue)\(omission)", x: left, y: bottom - 4,
                 size: 11, color: secondary, width: field.width)
            let footer = drawing.issues.isEmpty ? "A3 landscape · Sheet 1 of 1" : "Preview · Resolve drawing issues to export"
            text(footer, x: legend.minX, y: bottom - 4, size: 11, color: drawing.issues.isEmpty ? secondary : accent,
                 width: legend.width)
        }

        private func drawTitle(_ title: String, x: CGFloat, top: CGFloat, width: CGFloat) {
            let font = "AvenirNextCondensed-DemiBold"
            func measure(_ line: String) -> CGFloat {
                extent(makeText(line, font: font, size: 38, color: foreground))
            }
            let lines = measure(title) <= width ? [title] : split(title)
            let widest = lines.map(measure).max() ?? 0
            let size = min(54, max(34, 38 * width / max(1, widest)))
            for (index, titleLine) in lines.enumerated() {
                text(titleLine, x: x - 2, y: top - 53 - CGFloat(index) * 51,
                     font: font, size: size, color: foreground, width: width)
            }
        }

        private func drawCounts(bodies: Int, featureCount: Int, x: CGFloat, y: CGFloat, width: CGFloat) {
            line([CGPoint(x: x, y: y + 49), CGPoint(x: x + width, y: y + 49)], color: rule, width: 0.7)
            let divider = x + width / 2
            line([CGPoint(x: divider, y: y - 9), CGPoint(x: divider, y: y + 35)], color: rule, width: 0.6)
            let columns = [(x, bodies, "VISIBLE BODIES"), (divider + 16, featureCount, "MODEL FEATURES")]
            for (left, value, label) in columns {
                text(String(value), x: left, y: y + 7, font: "AvenirNextCondensed-DemiBold", size: 40, color: accent)
                caption(label, left, y - 11, color: secondary, width: width / 2 - 14)
            }
        }

        private func drawAssembled(_ assembled: ShadedView, in frame: CGRect) {
            fill(frame, with: panel)
            context.setStrokeColor(rule)
            context.setLineWidth(0.65)
            context.stroke(frame)
            caption("ASSEMBLED", frame.minX + 16, frame.maxY - 22, color: accent)
            line([CGPoint(x: frame.minX + 16, y: frame.maxY - 33), CGPoint(x: frame.maxX - 16, y: frame.maxY - 33)],
                 color: rule, width: 0.55)
            let interior = CGRect(x: frame.minX + 14, y: frame.minY + 13, width: frame.width - 28, height: frame.height - 58)
            let placement = Placement(source: assembled.bounds, frame: interior)
            drawImage(assembled.image, in: placement.rect(assembled.bounds))
        }

        private func drawGrid(in rect: CGRect) {
            context.setStrokeColor(gridColor)
            context.setLineWidth(0.36)
            for x in stride(from: rect.minX, to: rect.maxX, by: 26.0) {
                context.move(to: CGPoint(x: x, y: rect.minY))
                context.addLine(to: CGPoint(x: x, y: rect.maxY))
            }
            for y in stride(from: rect.minY, to: rect.maxY, by: 26.0) {
                context.move(to: CGPoint(x: rect.minX, y: y))
                context.addLine(to: CGPoint(x: rect.maxX, y: y))
            }
            context.strokePath()
        }

        private func drawMotion(from start: CGPoint, to end: CGPoint) {
            let delta = SIMD2(end.x - start.x, end.y - start.y)
            let length = simd_length(delta)
            guard length >= 8 else { return }
            let direction = delta / length
            let normal = SIMD2(-direction.y, direction.x)
            let tail = SIMD2(end.x, end.y) - direction * 7
            let first = tail + normal * 3, last = tail - normal * 3
            context.saveGState()
            context.setLineDash(phase: 0, lengths: [5, 5])
            line([start, end], color: guide, width: 0.7)
            context.restoreGState()
            line([CGPoint(x: first.x, y: first.y), end, CGPoint(x: last.x, y: last.y)], color: guide, width: 0.7)
        }

        private func drawOutlines(_ outlines: [[SIMD2<Double>]], at placement: Placement) throws {
            context.saveGState()
            defer { context.restoreGState() }
            context.setStrokeColor(edge)
            context.setLineWidth(0.45)
            context.setLineJoin(.round)
            context.setLineCap(.round)
            for (index, span) in outlines.enumerated() where span.count > 1 {
                if index.isMultiple(of: 512) {
                    try Task.checkCancellation()
                    context.strokePath()
                }
                context.addLines(between: span.map(placement.point))
            }
            context.strokePath()
        }

        private func drawLegend(_ groups: [ExplodedAssemblyDrawing.Group], anchors: [CADID: SIMD2<Double>],
                                placement: Placement, frame: CGRect, unit: LengthUnit) throws {
            caption("ASSEMBLY GROUPS", frame.minX, frame.maxY - 4, color: accent, width: frame.width)
            line([CGPoint(x: frame.minX, y: frame.maxY - 15), CGPoint(x: frame.maxX, y: frame.maxY - 15)], color: rule, width: 0.7)
            var rows: [(group: ExplodedAssemblyDrawing.Group, anchor: CGPoint?, idealY: CGFloat)] = []
            for group in groups {
                let points = group.bodyIDs.compactMap { anchors[$0] }
                let rightmost = points.max { first, second in
                    if first.x == second.x { return first.y < second.y }
                    return first.x < second.x
                }
                let anchor = rightmost.map(placement.point)
                let idealY = anchor?.y ?? placement.point(group.to).y
                rows.append((group, anchor, idealY))
            }
            rows.sort { first, second in
                if first.idealY == second.idealY { return first.group.number < second.group.number }
                return first.idealY > second.idealY
            }
            let bottom = frame.minY + 14, top = frame.maxY - 36
            let step = min(53, (top - bottom) / CGFloat(max(rows.count - 1, 1)))
            var previous = top + step
            for (index, row) in rows.enumerated() {
                try Task.checkCancellation()
                let floor = bottom + CGFloat(rows.count - 1 - index) * step
                let y = max(floor, min(row.idealY, previous - step))
                drawGroup(row.group, anchor: row.anchor, x: frame.minX, y: y, width: frame.width, step: step, unit: unit)
                previous = y
            }
        }

        private func drawGroup(_ group: ExplodedAssemblyDrawing.Group, anchor: CGPoint?, x: CGFloat, y: CGFloat,
                               width: CGFloat, step: CGFloat, unit: LengthUnit) {
            let color = ink(Self.groupTint(group.number))
            if let anchor {
                let shelf = CGPoint(x: x - 45, y: anchor.y), bend = CGPoint(x: x - 12, y: y)
                line([anchor, shelf, bend, CGPoint(x: x + 2, y: y)], color: secondary, width: 0.65)
                let dot = CGRect(x: anchor.x - 2, y: anchor.y - 2, width: 4, height: 4)
                context.setFillColor(color)
                context.fillEllipse(in: dot)
                context.setStrokeColor(paper)
                context.setLineWidth(0.65)
                context.strokeEllipse(in: dot)
            }
            let badge = CGRect(x: x, y: y - 8.5, width: 17, height: 17)
            context.setFillColor(color)
            context.fillEllipse(in: badge)
            let number = String(format: "%02d", group.number)
            let numberLine = makeText(number, font: "HelveticaNeue-Bold", size: 8.5, color: paper)
            drawText(numberLine, x: badge.midX - extent(numberLine) / 2, y: y - 3, width: nil)

            let dense = step < 32
            let nameSize: CGFloat = dense ? 10.5 : 13
            let nameX = x + 25, nameWidth = width - 25
            let nameFont = "HelveticaNeue-Bold"
            let nameExtent = extent(makeText(group.name, font: nameFont, size: nameSize, color: foreground))
            let lines = nameExtent <= nameWidth ? [group.name] : split(group.name)
            let lineHeight: CGFloat = dense ? 9.1 : 12
            let textSize = lines.count == 1 ? nameSize : (dense ? 8.8 : 11.5)
            for (index, name) in lines.enumerated() {
                let baseline = y + (lines.count == 1 ? 1 : lineHeight - 1) - CGFloat(index) * lineHeight
                text(name, x: nameX, y: baseline, font: nameFont, size: textSize, color: foreground,
                     width: nameWidth, minimumSize: dense ? 8.0 : 10.0)
            }
            let count = group.bodyIDs.count
            let countText = "\(count) \(count == 1 ? "body" : "bodies")"
            let distance = Dimensions.format(group.distance, unit: unit)
            text("\(countText) · \(distance) \(unit.rawValue)", x: nameX, y: y - (dense ? 10 : 13),
                 size: dense ? 8 : 10.5, color: secondary, width: nameWidth)
        }

        private static func groupTint(_ number: Int) -> SIMD3<Float> {
            simd_mix(ExplodedAssemblyPresentation.color(for: number), SIMD3(repeating: 1), SIMD3(repeating: 0.27))
        }

        private func split(_ value: String) -> [String] {
            guard value.count > 1 else { return [value] }
            let half = value.count / 2
            let middle = value.index(value.startIndex, offsetBy: half)
            let near = value.indices.dropFirst().filter { value[$0].isWhitespace }
                .min { abs(value.distance(from: middle, to: $0)) < abs(value.distance(from: middle, to: $1)) }
            let cut = near ?? middle
            return [String(value[..<cut]), String(value[cut...]).trimmingCharacters(in: .whitespaces)]
        }

        private func caption(_ value: String, _ x: CGFloat, _ y: CGFloat, color: CGColor, width: CGFloat? = nil) {
            let label = makeText(value, font: "HelveticaNeue-Bold", size: 10, color: color, tracking: 1.35)
            drawText(label, x: x, y: y, width: width)
        }

        private func text(_ value: String, x: CGFloat, y: CGFloat, font: String = "HelveticaNeue", size: CGFloat,
                          color: CGColor, width: CGFloat? = nil, minimumSize: CGFloat? = nil) {
            var label = makeText(value, font: font, size: size, color: color)
            if let width, let minimumSize, extent(label) > width {
                label = makeText(value, font: font, size: max(minimumSize, size * width / extent(label)), color: color)
            }
            drawText(label, x: x, y: y, width: width)
        }

        private func makeText(_ value: String, font: String, size: CGFloat, color: CGColor, tracking: CGFloat = 0) -> CTLine {
            let type = CTFontCreateWithName(font as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): type,
                .init(kCTForegroundColorAttributeName as String): color,
                .init(kCTKernAttributeName as String): tracking
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
        }

        private func extent(_ line: CTLine) -> CGFloat {
            CTLineGetTypographicBounds(line, nil, nil, nil)
        }

        private func drawText(_ line: CTLine, x: CGFloat, y: CGFloat, width: CGFloat?) {
            let ratio = width.map { min(1, $0 / max(1, extent(line))) } ?? 1
            context.textMatrix = CGAffineTransform(scaleX: ratio, y: 1)
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }

        private func drawImage(_ image: CGImage, in rect: CGRect) {
            context.interpolationQuality = .high
            context.draw(image, in: rect)
        }

        private func fill(_ rect: CGRect, with color: CGColor) {
            context.setFillColor(color)
            context.fill(rect)
        }

        private func line(_ points: [CGPoint], color: CGColor, width: CGFloat) {
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.addLines(between: points)
            context.strokePath()
        }
    }
}
