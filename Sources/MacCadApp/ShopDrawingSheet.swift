import CoreGraphics
import CoreText
import Foundation
import MacCadCore
import simd

struct ShopDrawingSheet: Sendable {
    enum View: CaseIterable, Sendable {
        case top, front, right, section

        var title: String {
            switch self {
            case .top: "Top"
            case .front: "Front"
            case .right: "Right"
            case .section: "Section A–A"
            }
        }

        var towardViewer: SIMD3<Double> {
            switch self {
            case .top, .section: SIMD3(0, 0, 1)
            case .front: SIMD3(0, -1, 0)
            case .right: SIMD3(1, 0, 0)
            }
        }

        var right: SIMD3<Double> { self == .right ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0) }
        var up: SIMD3<Double> { simd_cross(towardViewer, right) }

        func project(_ vector: SIMD3<Double>) -> SIMD2<Double> {
            SIMD2(simd_dot(vector, right), simd_dot(vector, up))
        }
    }

    let bodyName: String
    let unit: LengthUnit
    let revision: UInt64
    let origin: SIMD3<Double>
    let size: SIMD3<Double>
    let sectionHeight: Double
    let outlines: [View: [[SIMD2<Double>]]]
    let sectionMesh: DisplayMesh?
    let holes: [ShopDrawingHole]
    let sourceIssues: [String]

    @MainActor
    static func prepare(for body: EvaluatedBody, named name: String, sectionFraction: Double,
                        in part: PartEvaluation, geometry: GeometryService) async throws -> Self {
        let properties = body.scene.properties
        let size = properties.maximum - properties.minimum
        let origin = properties.minimum + size / 2
        let height = properties.minimum.z + size.z * sectionFraction
        var outlines: [View: [[SIMD2<Double>]]] = [:]
        for view: View in [.top, .front, .right] {
            try Task.checkCancellation()
            outlines[view] = try await geometry.drawingLines(of: body.scene.solid, origin: origin,
                                                            right: view.right, towardViewer: view.towardViewer)
            guard outlines[view]?.isEmpty == false else {
                throw ShopDrawingError.message("The \(view.title.lowercased()) view has no drawable outline.")
            }
        }
        try Task.checkCancellation()
        let section = try await geometry.section(of: body.scene.solid,
                                                 origin: SIMD3(origin.x, origin.y, height), normal: View.top.towardViewer)
        let holes = try await ShopDrawingHoles.resolve(for: body, in: part, using: geometry)
        let holeIDs = Set(holes.map(\.id))
        let sourceIssues = (part.upstreamFailures[body.version] ?? []).compactMap { feature -> String? in
            guard !holeIDs.contains(feature.id) else { return nil }
            return "\(feature.name) — \(part.states[feature.id]?.message ?? "The result is unavailable.")"
        }
        return Self(bodyName: name, unit: part.package.manifest.displayLengthUnit,
                    revision: part.package.manifest.revision, origin: origin, size: size,
                    sectionHeight: height, outlines: outlines, sectionMesh: section?.mesh, holes: holes,
                    sourceIssues: sourceIssues)
    }

    func length(_ value: Double) -> String {
        "\(Dimensions.format(value, unit: unit)) \(unit.rawValue)"
    }
}

enum ShopDrawingError: LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self { case .message(let message): message }
    }
}

struct ShopDrawingPDF {
    let data: Data
    let issues: [String]

    static func render(_ sheet: ShopDrawingSheet) throws -> Self {
        let pointsPerMillimeter = 72.0 / 25.4
        var page = CGRect(x: 0, y: 0, width: 420 * pointsPerMillimeter, height: 297 * pointsPerMillimeter)
        let bytes = NSMutableData()
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &page,
                                      [kCGPDFContextTitle: sheet.bodyName + " — Shop Drawing"] as CFDictionary) else {
            throw ShopDrawingError.message("MacCad couldn’t create the PDF sheet.")
        }

        let designer = Designer(context: context)
        context.beginPDFPage(nil)
        let issues = designer.draw(sheet, page: page, pointsPerMillimeter: pointsPerMillimeter)
        context.endPDFPage()
        context.closePDF()
        return Self(data: bytes as Data, issues: issues)
    }

    private struct Designer {
        private struct Panel {
            let frame: CGRect
            var drawingCenter: CGPoint { CGPoint(x: frame.midX, y: frame.midY - 10) }

            func point(_ p: SIMD2<Double>, scale: Double) -> CGPoint {
                CGPoint(x: drawingCenter.x + p.x * scale, y: drawingCenter.y + p.y * scale)
            }
        }

        let context: CGContext
        private let ink = CGColor(red: 0.09, green: 0.14, blue: 0.20, alpha: 1)
        private let secondary = CGColor(red: 0.30, green: 0.38, blue: 0.46, alpha: 1)
        private let rule = CGColor(red: 0.77, green: 0.81, blue: 0.85, alpha: 1)
        private let accent = CGColor(red: 0.07, green: 0.30, blue: 0.50, alpha: 1)
        private let hatch = CGColor(red: 0.53, green: 0.64, blue: 0.74, alpha: 1)

        func draw(_ sheet: ShopDrawingSheet, page: CGRect, pointsPerMillimeter: Double) -> [String] {
            let margin = 34.0
            let width = page.width - 2 * margin
            let notesWidth = 305.0
            let columnsWidth = width - notesWidth - 16
            let panelWidth = (columnsWidth - 14) / 2
            let panelHeight = 282.0
            let bottom = 114.0
            let top = bottom + panelHeight + 14
            let right = margin + panelWidth + 14
            let noteX = margin + columnsWidth + 16
            let panels: [ShopDrawingSheet.View: Panel] = [
                .top: Panel(frame: CGRect(x: margin, y: top, width: panelWidth, height: panelHeight)),
                .front: Panel(frame: CGRect(x: margin, y: bottom, width: panelWidth, height: panelHeight)),
                .right: Panel(frame: CGRect(x: right, y: bottom, width: panelWidth, height: panelHeight)),
                .section: Panel(frame: CGRect(x: right, y: top, width: panelWidth, height: panelHeight))
            ]
            let scaleLimit = min((panelWidth - 88) / max(sheet.size.x, sheet.size.y),
                                 (panelHeight - 72) / max(sheet.size.y, sheet.size.z))
            let ratios: [Double] = [100, 50, 20, 10, 5, 2, 1, 0.5, 0.2, 0.1, 0.05, 0.02, 0.01,
                                    0.005, 0.002, 0.001, 0.0005, 0.0002, 0.0001]
            let ratio = ratios.first { $0 * pointsPerMillimeter <= scaleLimit } ?? scaleLimit / pointsPerMillimeter
            let scale = ratio * pointsPerMillimeter

            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(page)
            text("SHOP DRAWING", x: margin, y: page.height - 50, size: 13, bold: true, color: accent)
            text(sheet.bodyName, x: margin, y: page.height - 83, size: 27, bold: true, maxWidth: width - 185)
            text("MODEL REVISION \(sheet.revision)", x: noteX, y: page.height - 50, size: 12, bold: true, color: secondary)
            text("A3 landscape · Sheet 1 of 1", x: noteX, y: page.height - 76, size: 12, color: secondary)
            line([CGPoint(x: margin, y: page.height - 101), CGPoint(x: page.width - margin, y: page.height - 101)], color: rule)

            for view in ShopDrawingSheet.View.allCases {
                guard let panel = panels[view] else { continue }
                context.setStrokeColor(rule); context.setLineWidth(0.6); context.stroke(panel.frame)
                text(view.title, x: panel.frame.minX + 12, y: panel.frame.maxY - 22, size: 13, bold: true)
                if view == .section {
                    drawSection(sheet.sectionMesh, in: panel, origin: sheet.origin, scale: scale)
                    if sheet.sectionMesh == nil {
                        text("No material at this height", x: panel.frame.minX + 12, y: panel.frame.minY + 12,
                             size: 12, color: secondary)
                    }
                } else {
                    for span in sheet.outlines[view] ?? [] { line(span.map { panel.point($0, scale: scale) }, color: ink, width: 0.9) }
                    if view == .front { drawCut(sheet, in: panel, scale: scale) }
                }
            }

            var issues = sheet.sourceIssues + sheet.holes.compactMap { hole in hole.issue.map { "\(hole.title) — \($0)" } }
            if sheet.sectionMesh == nil { issues.append("The section plane misses the body. Change the section height.") }
            let shown = drawNotes(sheet, x: noteX, top: top + panelHeight, width: notesWidth, bottom: bottom)
            if shown < sheet.holes.count { issues.append("The verified hole callouts exceed the space on one sheet.") }
            drawLeaders(sheet, count: shown, panels: panels, scale: scale)

            line([CGPoint(x: margin, y: 91), CGPoint(x: page.width - margin, y: 91)], color: rule)
            let scaleLabel = ratio >= 1 ? "\(formatScale(ratio)):1" : "1:\(formatScale(1 / ratio))"
            text("Third-angle projection · Scale \(scaleLabel) at full size", x: margin, y: 67, size: 12, color: secondary)
            text("Dimensions in \(sheet.unit.rawValue)", x: margin, y: 47, size: 11, color: secondary)
            text(issues.isEmpty ? "MacCad" : "PREVIEW · Export unavailable",
                 x: noteX, y: 64, size: 12, bold: true, color: issues.isEmpty ? secondary : accent)
            return issues
        }

        private func drawCut(_ sheet: ShopDrawingSheet, in panel: Panel, scale: Double) {
            let height = sheet.sectionHeight - sheet.origin.z
            let left = panel.point(SIMD2(-sheet.size.x / 2, height), scale: scale)
            let right = panel.point(SIMD2(sheet.size.x / 2, height), scale: scale)
            let a = CGPoint(x: left.x - 18, y: left.y), b = CGPoint(x: right.x + 18, y: right.y)
            context.saveGState()
            context.setLineDash(phase: 0, lengths: [12, 4, 2, 4])
            line([a, b], color: accent, width: 0.85)
            context.restoreGState()
            for point in [a, b] {
                line([CGPoint(x: point.x, y: point.y + 11), CGPoint(x: point.x, y: point.y - 10)], color: accent)
                line([CGPoint(x: point.x - 3, y: point.y - 5), CGPoint(x: point.x, y: point.y - 10),
                      CGPoint(x: point.x + 3, y: point.y - 5)], color: accent)
                text("A", x: point.x - 4, y: point.y + 15, size: 10, bold: true, color: accent)
            }
        }

        private func drawSection(_ mesh: DisplayMesh?, in panel: Panel, origin: SIMD3<Double>, scale: Double) {
            guard let mesh else { return }
            func point(_ p: SIMD3<Double>) -> CGPoint {
                panel.point(ShopDrawingSheet.View.section.project(mesh.worldPoint(p) - origin), scale: scale)
            }
            let vertices = mesh.vertices.map { point($0.position) }
            let material = CGMutablePath()
            for index in stride(from: 0, to: mesh.indices.count - mesh.indices.count % 3, by: 3) {
                let a = vertices[Int(mesh.indices[index])]
                let b = vertices[Int(mesh.indices[index + 1])]
                let c = vertices[Int(mesh.indices[index + 2])]
                material.move(to: a)
                if (b.x - a.x) * (c.y - a.y) >= (b.y - a.y) * (c.x - a.x) {
                    material.addLines(between: [a, b, c])
                } else {
                    material.addLines(between: [a, c, b])
                }
                material.closeSubpath()
            }
            context.saveGState()
            context.addPath(material)
            context.clip()
            for x in stride(from: panel.frame.minX - panel.frame.height, through: panel.frame.maxX, by: 7.0) {
                line([CGPoint(x: x, y: panel.frame.minY),
                      CGPoint(x: x + panel.frame.height, y: panel.frame.maxY)], color: hatch, width: 0.45)
            }
            context.restoreGState()
            for edge in mesh.edges {
                mesh.forEachDisplaySegment(of: edge) { a, b in line([point(a), point(b)], color: ink, width: 0.9) }
            }
        }

        private func drawNotes(_ sheet: ShopDrawingSheet, x: Double, top: Double, width: Double, bottom: Double) -> Int {
            text("Overall dimensions", x: x, y: top - 25, size: 15, bold: true)
            let dimensions = [("X", sheet.size.x), ("Y", sheet.size.y), ("Z", sheet.size.z)]
            for (index, dimension) in dimensions.enumerated() {
                let left = x + Double(index) * width / 3
                text(dimension.0, x: left, y: top - 47, size: 11, bold: true, color: secondary)
                text(sheet.length(dimension.1), x: left, y: top - 66, size: 13, maxWidth: width / 3 - 6)
            }
            text("Section plane · Z \(sheet.length(sheet.sectionHeight))", x: x, y: top - 93, size: 12, color: secondary)
            line([CGPoint(x: x, y: top - 108), CGPoint(x: x + width, y: top - 108)], color: rule)
            text("Hole callouts", x: x, y: top - 134, size: 15, bold: true)
            if sheet.holes.isEmpty {
                text("No authored Hole features", x: x, y: top - 156, size: 12, color: secondary)
            }

            var y = top - 160
            var shown = 0
            for (index, hole) in sheet.holes.enumerated() {
                let details = hole.issue == nil ? hole.lines : ["Unavailable · review this Hole in MacCad"]
                let lines = details.flatMap { wrap($0, width: width - 24, size: 11) }
                guard y - 21 - Double(lines.count) * 15 > bottom else { break }
                text(String(index + 1), x: x, y: y, size: 11, bold: true, color: accent)
                text(hole.title, x: x + 22, y: y, size: 12, bold: true, maxWidth: width - 24)
                y -= 18
                for detail in lines {
                    text(detail, x: x + 22, y: y, size: 11, maxWidth: width - 24)
                    y -= 15
                }
                line([CGPoint(x: x, y: y + 5), CGPoint(x: x + width, y: y + 5)], color: rule, width: 0.45)
                y -= 14
                shown += 1
            }
            return shown
        }

        private func drawLeaders(_ sheet: ShopDrawingSheet, count: Int, panels: [ShopDrawingSheet.View: Panel], scale: Double) {
            let views: [ShopDrawingSheet.View] = [.top, .front, .right]
            var placed: [CGRect] = []
            for (index, hole) in sheet.holes.prefix(count).enumerated() where hole.issue == nil {
                guard let view = views.max(by: {
                    simd_dot($0.towardViewer, hole.outward) < simd_dot($1.towardViewer, hole.outward)
                }), simd_dot(view.towardViewer, hole.outward) >= 0.65, let panel = panels[view] else { continue }
                let span = view.project(sheet.size)
                let radius = max(abs(span.x), abs(span.y)) * scale / 2
                let candidates: [CGPoint] = [CGPoint(x: 0.9, y: 0.42), CGPoint(x: -0.9, y: 0.42),
                                             CGPoint(x: 0.9, y: -0.42), CGPoint(x: -0.9, y: -0.42),
                                             CGPoint(x: 0, y: 0.92), CGPoint(x: 0, y: -0.92)]
                for offset in candidates {
                    let label = CGPoint(x: panel.drawingCenter.x + offset.x * (radius + 25),
                                        y: panel.drawingCenter.y + offset.y * (radius + 25))
                    let width = index < 9 ? 16.0 : 21.0
                    let box = CGRect(x: label.x - width / 2, y: label.y - 8, width: width, height: 16)
                    guard panel.frame.insetBy(dx: 6, dy: 32).contains(box),
                          !placed.contains(where: { $0.insetBy(dx: -4, dy: -4).intersects(box) }) else { continue }
                    let anchors = hole.anchors.map { panel.point(view.project($0 - sheet.origin), scale: scale) }
                    guard let anchor = anchors.min(by: { distance($0, label) < distance($1, label) }) else { break }
                    line([anchor, label], color: accent, width: 0.65)
                    context.setFillColor(accent)
                    context.fillEllipse(in: CGRect(x: anchor.x - 1.5, y: anchor.y - 1.5, width: 3, height: 3))
                    context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fillEllipse(in: box)
                    context.setStrokeColor(accent); context.setLineWidth(0.7); context.strokeEllipse(in: box)
                    text(String(index + 1), x: box.minX + 5, y: box.minY + 4, size: 9, bold: true, color: accent)
                    placed.append(box)
                    break
                }
            }
        }

        private func distance(_ a: CGPoint, _ b: CGPoint) -> Double { hypot(a.x - b.x, a.y - b.y) }

        private func formatScale(_ value: Double) -> String {
            Dimensions.formatMeasurement(value, fractionDigits: 2, grouped: false)
        }

        private func wrap(_ value: String, width: Double, size: Double) -> [String] {
            let font = CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
            let string = NSAttributedString(string: value,
                                            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            let typesetter = CTTypesetterCreateWithAttributedString(string)
            var lines: [String] = []
            var start = 0
            while start < string.length {
                let length = max(1, CTTypesetterSuggestLineBreak(typesetter, start, width))
                lines.append((value as NSString).substring(with: NSRange(location: start, length: length))
                    .trimmingCharacters(in: .whitespaces))
                start += length
            }
            return lines
        }

        private func line(_ points: [CGPoint], color: CGColor, width: Double = 0.7) {
            guard points.count >= 2 else { return }
            context.setLineJoin(.round)
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.addLines(between: points)
            context.strokePath()
        }

        private func text(_ value: String, x: Double, y: Double, size: Double, bold: Bool = false,
                          color: CGColor? = nil, maxWidth: Double? = nil) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color ?? ink
            ]
            let original = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
            let line: CTLine
            if let maxWidth, CTLineGetTypographicBounds(original, nil, nil, nil) > maxWidth {
                let end = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
                guard let clipped = CTLineCreateTruncatedLine(original, maxWidth, .end, end) else { return }
                line = clipped
            } else {
                line = original
            }
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, context)
        }
    }
}
