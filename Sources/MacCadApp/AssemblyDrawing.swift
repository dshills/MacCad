import CoreGraphics
import CoreText
import Foundation
import MacCadCore
import MacCadSketch
import simd

/// A snapshot of the assembled pose. Never use viewport meshes or temporary exploded offsets.
struct AssemblyDrawing: Sendable {
    typealias Settings = AssemblyDrawingSettings
    typealias View = ShopDrawingSheet.View
    struct Item: Sendable {
        let id: CADID
        let name: String
        let center: SIMD3<Double>
        let size: SIMD3<Double>
        let cut: DisplayMesh?
    }

    let evaluationID: UUID
    let origin: SIMD3<Double>
    let size: SIMD3<Double>
    let axis: ShopDrawingSettings.SectionAxis
    let fraction: Double
    let revision: UInt64
    let unit: LengthUnit
    let items: [Item]
    let views: [View: [[SIMD2<Double>]]]
    var section: View { .section(axis: axis, reversed: false) }
    var cutPosition: Double { simd_dot(origin + size * (fraction - 0.5), simd_abs(section.towardViewer)) }

    static func prepare(for part: PartEvaluation, geometry: GeometryService, settings: Settings,
                        reusing previous: Self? = nil) async throws -> Self {
        try settings.validate()
        let manifest = part.package.manifest
        let bodies = part.visibleAssembledBodies
        guard let first = bodies.first else { throw ShopDrawingError.message("Show at least one solid to draw the assembly.") }
        if let issue = part.featureRebuildIssue { throw ShopDrawingError.message(issue) }
        guard part.assembly.diagnostics.isEmpty, part.assembly.fittedDiagnostics.isEmpty,
              part.assembly.screwDriveDiagnostics.isEmpty, bodies.count == part.visibleBodies.count,
              !bodies.contains(where: { part.upstreamFailures[$0.version]?.isEmpty == false }) else {
            throw ShopDrawingError.message("Resolve assembly and feature errors before drawing the assembled pose.")
        }
        let names = BodyDisplayNames(manifest.bodies)
        var low = first.scene.properties.minimum, high = first.scene.properties.maximum
        for body in bodies {
            low = simd_min(low, body.scene.properties.minimum)
            high = simd_max(high, body.scene.properties.maximum)
        }
        let size = high - low, origin = low + size / 2
        let normal = View.section(axis: settings.axis, reversed: false).towardViewer
        let point = origin + simd_abs(normal) * size * (settings.fraction - 0.5)
        var items = [Item]()
        for body in bodies {
            try Task.checkCancellation()
            let properties = body.scene.properties
            let intersects = simd_dot(simd_abs(normal), properties.minimum - point) <= 0 &&
                             simd_dot(simd_abs(normal), properties.maximum - point) >= 0
            let surface = intersects ? try await geometry.section(of: body.scene.solid, origin: point, normal: normal) : nil
            items.append(Item(id: body.id, name: names.label(for: body.id),
                              center: (properties.minimum + properties.maximum) / 2 - origin,
                              size: properties.maximum - properties.minimum, cut: surface?.mesh))
        }
        guard items.contains(where: { $0.cut != nil }) else {
            throw ShopDrawingError.message("Section A–A misses the assembly. Move the cutting plane into a solid.")
        }
        var views = [View: [[SIMD2<Double>]]]()
        if let previous, previous.evaluationID == part.evaluationID, previous.revision == manifest.revision,
           previous.items.map(\.id) == items.map(\.id) {
            views = previous.views
        }
        for view in View.orthographic + [.isometric] where views[view] == nil {
            try Task.checkCancellation()
            let result = try await geometry.assemblyDrawingProjection(of: bodies.map { ($0.scene.solid, .zero) },
                                                                      origin: origin, right: view.right, towardViewer: view.towardViewer)
            guard !result.lines.isEmpty else { throw ShopDrawingError.message("Could not project the \(view.title) view.") }
            views[view] = result.lines
        }
        return Self(evaluationID: part.evaluationID, origin: origin, size: size, axis: settings.axis, fraction: settings.fraction,
                    revision: manifest.revision, unit: manifest.displayLengthUnit, items: items, views: views)
    }

    func render(_ layout: Settings, title: String) throws -> ShopDrawingPDF {
        try layout.validate()
        guard layout.axis == axis, layout.fraction == fraction else {
            throw ShopDrawingError.message("Regenerate the section after moving its plane.")
        }
        let detail = items.first { $0.id == layout.detailBodyID }
        if layout.detailBodyID != nil && detail?.cut == nil {
            throw ShopDrawingError.message("Detail B needs a visible component intersected by A–A. Change the plane or detail component.")
        }
        var page = CGRect(x: 0, y: 0, width: 420 * Paper.mm, height: 297 * Paper.mm)
        let drawingTitle = layout.title.isEmpty ? title : layout.title
        let data = NSMutableData()
        guard let consumer = CGDataConsumer(data: data),
              let context = CGContext(consumer: consumer, mediaBox: &page, [kCGPDFContextTitle: drawingTitle] as CFDictionary) else {
            throw ShopDrawingError.message("Unable to create the assembly PDF.")
        }
        do {
            defer { context.closePDF() }
            let paper = Paper(c: context, model: self, layout: layout, title: drawingTitle)
            try paper.draw(detail)
        }
        return ShopDrawingPDF(data: data as Data, issues: [])
    }
}

private extension AssemblyDrawing {
    struct Paper {
        static let mm = 72.0 / 25.4
        let c: CGContext
        let model: AssemblyDrawing
        let layout: Settings
        let title: String
        let ink = CGColor(red: 0.065, green: 0.125, blue: 0.19, alpha: 1)
        let blue = CGColor(red: 0.01, green: 0.34, blue: 0.48, alpha: 1)
        let light = CGColor(gray: 0.78, alpha: 1)
        let pale = CGColor(red: 0.93, green: 0.96, blue: 0.97, alpha: 1)
        let white = CGColor(gray: 1, alpha: 1)

        func text(_ value: String, _ x: Double, _ y: Double, _ size: Double = 11, _ width: Double = 1050,
                  bold: Bool = false, color: CGColor? = nil, centered: Bool = false) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font,
                                                             .init(kCTForegroundColorAttributeName as String): color ?? ink]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
            let length = CTLineGetTypographicBounds(line, nil, nil, nil)
            let scale = min(1, width / max(length, 1))
            c.saveGState()
            c.translateBy(x: centered ? x - length * scale / 2 : x, y: y)
            c.scaleBy(x: scale, y: scale)
            c.textMatrix = .identity
            c.textPosition = .zero
            CTLineDraw(line, c)
            c.restoreGState()
        }

        func line(_ x: Double, _ y: Double, _ u: Double, _ v: Double, _ color: CGColor, _ weight: Double = 0.7) {
            c.setStrokeColor(color)
            c.setLineWidth(weight)
            c.move(to: CGPoint(x: x, y: y))
            c.addLine(to: CGPoint(x: u, y: v))
            c.strokePath()
        }

        func box(_ rect: CGRect, _ color: CGColor) {
            c.setFillColor(color)
            c.fill(rect)
        }

        func number(_ mm: Double) -> String {
            let value = mm / model.unit.multiplier
            // Carry micrometre resolution in metric units and tenths of a thou in inches.
            // Avoid turning a small nonzero dimension into a printed zero.
            let places: Int = switch model.unit {
            case .mm: 3
            case .cm, .inch: 4
            case .m: 6
            }
            let digits = abs(value) < pow(10.0, -Double(places)) && abs(mm) >= 0.000001 ? 9 : places
            let rounded = abs(mm) < 0.000001 ? 0 : value
            return rounded.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...digits)))
        }

        func fit(_ extent: SIMD2<Double>, _ width: Double, _ height: Double) -> Double {
            let limit = min(width / extent.x, height / extent.y) / Self.mm
            let power = pow(10.0, floor(log10(limit)))
            return ([8.0, 7.5, 6.0, 5.0, 4.0, 3.0, 2.5, 2.0, 1.5, 1.25, 1.0].first { $0 * power <= limit } ?? 1) * power * Self.mm
        }

        func ratio(_ scale: Double) -> String {
            let n = scale / Self.mm
            let value = (n < 1 ? 1 / n : n).formatted(.number.grouping(.never).precision(.fractionLength(0...6)))
            return n < 1 ? "1:\(value)" : "\(value):1"
        }

        func draw(_ detail: Item?) throws {
            let rows = 20
            let partsPages = (model.items.count + rows - 1) / rows
            let logPages = (layout.revisions.count + rows - 1) / rows
            let total = 2 + (detail == nil ? 0 : 1) + partsPages + logPages
            var index = 0
            func sheet(_ name: String, _ subtitle: String, _ scale: String, draw: () throws -> Void) throws {
                try Task.checkCancellation()
                index += 1
                c.beginPDFPage(nil)
                defer { c.endPDFPage() }
                frame(name, subtitle, scale, index, total)
                try draw()
            }
            let scale = fit(SIMD2(max(model.size.x, model.size.y), max(model.size.y, model.size.z)), 416, 240)
            try sheet("General arrangement", "THIRD ANGLE    /    \(model.items.count) VISIBLE COMPONENTS", ratio(scale)) {
                try overview(scale)
            }
            let plane = model.section
            let note = "\(model.axis.planeLabel)    /    \(model.axis.rawValue.uppercased()) = \(number(model.cutPosition)) \(model.unit.rawValue)"
            let full = fit(plane.extents(of: model.size), 956, 460)
            try sheet("Section A–A", "\(note)    /    \(model.items.filter { $0.cut != nil }.count) COMPONENTS CUT", ratio(full)) {
                try section(full, detail: detail, enlarged: false)
            }
            if let detail {
                let zoom = fit(plane.extents(of: detail.size), 840, 426)
                guard zoom > full else {
                    throw ShopDrawingError.message("Choose a smaller cut component to enlarge in Detail B, or select None.")
                }
                try sheet("Detail B   /   \(detail.name)", "FROM SECTION A–A    /    \(note)", ratio(zoom)) {
                    try section(zoom, detail: detail, enlarged: true)
                }
            }
            for start in stride(from: 0, to: model.items.count, by: rows) {
                try sheet("Component register", "ASSEMBLED ENVELOPES    /    \(model.unit.rawValue.uppercased())", "—") {
                    table(["ITEM", "COMPONENT", "SIZE X", "SIZE Y", "SIZE Z", "CENTER X", "CENTER Y", "CENTER Z", "A–A"],
                          [45, 113, 408, 511, 614, 717, 830, 944, 1060],
                          model.items.indices.dropFirst(start).prefix(rows).map { i in
                        let item = model.items[i]
                        let center = item.center + model.origin
                        return [String(i + 1), item.name, number(item.size.x), number(item.size.y), number(item.size.z),
                                number(center.x), number(center.y), number(center.z),
                                item.cut == nil ? "—" : "CUT"]
                    })
                }
            }
            for start in stride(from: 0, to: layout.revisions.count, by: rows) {
                try sheet("Revision history", "DRAWING RECORD    /    OLDEST FIRST", "—") {
                    table(["REV", "DATE", "AUTHOR", "CHANGE"], [45, 145, 300, 530],
                          layout.revisions.dropFirst(start).prefix(rows).map { [$0.code, $0.date, $0.author, $0.change] })
                }
            }
        }

        func frame(_ name: String, _ subtitle: String, _ scale: String, _ index: Int, _ total: Int) {
            c.setStrokeColor(ink)
            c.stroke(CGRect(x: 24, y: 24, width: 1142, height: 794), width: 1.1)
            box(CGRect(x: 24, y: 766, width: 9, height: 52), blue)
            text(name, 46, 784, 23, 590, bold: true)
            text(subtitle, 659, 787, 11, 488, bold: true, color: blue)
            line(24, 766, 1166, 766, ink)
            line(24, 102, 1166, 102, ink, 1.2)
            for x in [448.0, 665, 858, 1020] { line(x, 24, x, 102, ink) }
            line(448, 63, 1020, 63, light)
            text(layout.organization.isEmpty ? "ASSEMBLY DRAWING" : layout.organization, 40, 80, 11, 390, bold: true, color: blue)
            text(title, 40, 45, 20, 390, bold: true)
            func field(_ label: String, _ value: String, _ x: Double, _ y: Double, _ width: Double) {
                text(label, x, y + 16, 8, width, bold: true, color: blue)
                text(value.isEmpty ? "—" : value, x, y, 12, width, bold: true)
            }
            field("DRAWING NO.", layout.number, 460, 70, 192)
            field("REVISION", layout.revisions.last?.code ?? "—", 460, 31, 192)
            field("DRAWN BY", layout.drawnBy, 677, 70, 168)
            field("CHECKED BY", layout.checkedBy, 677, 31, 168)
            field("SCALE   /   A3", scale, 870, 70, 138)
            field("UNITS   /   MODEL REV.", "\(model.unit.rawValue)   /   \(model.revision)", 870, 31, 138)
            text("SHEET", 1036, 80, 10, bold: true, color: blue)
            text("\(index)  /  \(total)", 1036, 43, 22, 112, bold: true)
            text("DO NOT SCALE DRAWING     •     DIMENSIONS IN \(model.unit.rawValue.uppercased())", 25, 10, 8, bold: true)
            text("MACCAD     /     ASSEMBLY", 1035, 10, 8, bold: true)
        }

        func table(_ headers: [String], _ positions: [Double], _ rows: [[String]]) {
            box(CGRect(x: 40, y: 710, width: 1110, height: 33), ink)
            for (i, name) in headers.enumerated() { text(name, positions[i], 722, 11, bold: true, color: white) }
            for (row, values) in rows.enumerated() {
                let y = 681 - Double(row) * 29
                if row.isMultiple(of: 2) { box(CGRect(x: 40, y: y - 8, width: 1110, height: 29), pale) }
                for (i, value) in values.enumerated() {
                    let end = i + 1 == positions.count ? 1150 : positions[i + 1]
                    text(value, positions[i], y, 12, end - positions[i] - 12, bold: i == 1)
                }
            }
        }

        /// Draw in a local frame. Rotating the frame keeps vertical labels readable from the right.
        func dimension(_ id: Settings.Dimension, length: Double, scale: Double, x: Double, y: Double, vertical: Bool = false) {
            c.saveGState()
            defer { c.restoreGState() }
            c.translateBy(x: x, y: y)
            if vertical { c.rotate(by: .pi / 2) }
            let d = -(34 + (layout.offsets[id.rawValue] ?? 0) * Self.mm)
            let half = length * scale / 2
            let outside = half < 10
            for sign in [-1.0, 1] {
                let edge = half * sign
                line(edge, -3, edge, d - 5, blue)
                let tail = edge - sign * (outside ? -7 : 7)
                c.setFillColor(blue)
                c.addLines(between: [CGPoint(x: edge, y: d), CGPoint(x: tail, y: d - 1.6), CGPoint(x: tail, y: d + 1.6)])
                c.fillPath()
            }
            line(-half - (outside ? 14 : 0), d, half + (outside ? 14 : 0), d, blue)
            text(number(length), 0, d + 4, 12, 104, bold: true, color: blue, centered: true)
        }

        func overview(_ scale: Double) throws {
            line(45, 434, 1145, 434, light)
            line(595, 120, 595, 750, light)
            for view in View.orthographic + [.isometric] {
                try Task.checkCancellation()
                let left = view == .front || view == .top
                let upper = view == .top || view == .isometric
                let x = left ? 294.0 : 856.0, y = upper ? 582.0 : 283.0
                let bounds = view.extents(of: model.size)
                var s = scale
                var center = SIMD2<Double>.zero
                if view == .isometric {
                    var low = SIMD2<Double>(repeating: .infinity), high = -low
                    for path in model.views[view] ?? [] {
                        for p in path {
                            low = simd_min(low, p)
                            high = simd_max(high, p)
                        }
                    }
                    let span = high - low
                    center = (high + low) / 2
                    s = min(450 / span.x, 269 / span.y)
                }
                let w = bounds.x * s / 2, h = bounds.y * s / 2
                text(view.title.uppercased(), left ? 46 : 615, upper ? 740 : 410, 11, bold: true, color: blue)
                c.setLineJoin(.round)
                c.setLineCap(.round)
                c.setLineWidth(0.95)
                c.setStrokeColor(ink)
                for (index, path) in (model.views[view] ?? []).enumerated() {
                    if index % 512 == 0 { try Task.checkCancellation(); c.strokePath() }
                    c.addLines(between: path.map { CGPoint(x: x + s * ($0.x - center.x), y: y + s * ($0.y - center.y)) })
                }
                c.strokePath()
                if view == .front {
                    dimension(.width, length: bounds.x, scale: s, x: x, y: y - h)
                    dimension(.height, length: bounds.y, scale: s, x: x + w, y: y, vertical: true)
                }
                if view == .right { dimension(.depth, length: bounds.x, scale: s, x: x, y: y - h) }
                if view == (model.axis == .z ? View.right : .top) {
                    // The arrows point into the assembly in the section's viewing direction.
                    c.saveGState()
                    if model.axis == .x {
                        c.translateBy(x: x + (model.fraction - 0.5) * 2 * w, y: y)
                        c.rotate(by: .pi / 2)
                    } else {
                        c.translateBy(x: x, y: y + (model.fraction - 0.5) * 2 * h)
                    }
                    let radius = (model.axis == .x ? h : w) + 19
                    let dir = model.axis == .z ? -1.0 : 1.0
                    c.setLineDash(phase: 0, lengths: [12, 3, 2, 3])
                    line(-radius, 0, radius, 0, blue, 1.2)
                    c.setLineDash(phase: 0, lengths: [])
                    for sign in [-1.0, 1] {
                        let a = sign * radius
                        line(a, -dir * 21, a, 0, blue, 1.4)
                        for side in [-1.0, 1] { line(a + side * 3, -dir * 7, a, 0, blue, 1.4) }
                        text("A", a, dir > 0 ? -34 : 25, 11, bold: true, color: blue, centered: true)
                    }
                    c.restoreGState()
                }
            }
        }

        func section(_ s: Double, detail: Item?, enlarged: Bool) throws {
            let plane = model.section
            let focus = enlarged ? plane.project(detail?.center ?? .zero) : .zero
            func point(_ uv: SIMD2<Double>) -> CGPoint {
                CGPoint(x: 595 + (uv.x - focus.x) * s, y: 436 + (uv.y - focus.y) * s)
            }
            func boundary(_ item: Item) -> CGRect {
                let r = plane.extents(of: item.size) * s
                let p = point(plane.project(item.center))
                return CGRect(x: p.x - r.x / 2, y: p.y - r.y / 2, width: r.x, height: r.y)
            }
            // Use the same crop in model units on the section and its enlarged sheet.
            let margin = detail.map { plane.extents(of: $0.size).max() * 0.04 * s } ?? 0
            let clip = detail.map { boundary($0).insetBy(dx: -margin, dy: -margin) }
            c.saveGState()
            if enlarged, let clip { c.clip(to: clip) }
            for (i, item) in model.items.enumerated() {
                try Task.checkCancellation()
                guard let mesh = item.cut else { continue }
                if enlarged, let clip, !clip.intersects(boundary(item)) { continue }
                let highlighted = item.id == detail?.id
                let path = CGMutablePath()
                func vertex(_ p: SIMD3<Double>) -> CGPoint { point(plane.project(mesh.worldPoint(p) - model.origin)) }
                let vertices = mesh.vertices.map { vertex($0.position) }
                for k in stride(from: 0, to: mesh.indices.count - 2, by: 3) {
                    if k % 3072 == 0 { try Task.checkCancellation() }
                    let a = vertices[Int(mesh.indices[k])], b = vertices[Int(mesh.indices[k + 1])], d = vertices[Int(mesh.indices[k + 2])]
                    path.move(to: a)
                    let ccw = (b.x - a.x) * (d.y - a.y) >= (b.y - a.y) * (d.x - a.x)
                    path.addLine(to: ccw ? b : d)
                    path.addLine(to: ccw ? d : b)
                    path.closeSubpath()
                }
                c.saveGState()
                c.addPath(path)
                c.clip()
                let rect = c.boundingBoxOfClipPath.intersection(CGRect(x: 24, y: 104, width: 1142, height: 660))
                if !rect.isNull {
                    box(rect, highlighted ? CGColor(red: 0.79, green: 0.91, blue: 0.94, alpha: 1) : pale)
                    let slope = i.isMultiple(of: 2) ? 1.0 : -1.0
                    let pitch = 6.0 + Double(i % 3) * 1.7
                    for t in stride(from: rect.minX - rect.height, through: rect.maxX + rect.height, by: pitch) {
                        line(t, rect.minY, t + slope * rect.height, rect.maxY, highlighted ? blue : ink, 0.46)
                    }
                }
                c.restoreGState()
                c.setStrokeColor(highlighted ? blue : ink)
                c.setLineWidth(1.05)
                c.setLineJoin(.round)
                for edge in mesh.edges {
                    mesh.forEachDisplaySegment(of: edge) { a, b in
                        c.move(to: vertex(a))
                        c.addLine(to: vertex(b))
                    }
                }
                c.strokePath()
            }
            c.restoreGState()
            if let detail, let clip {
                let rect = enlarged ? boundary(detail) : clip
                c.setLineDash(phase: 0, lengths: [6, 3])
                c.setStrokeColor(blue)
                c.stroke(rect, width: 1.2)
                c.setLineDash(phase: 0, lengths: [])
                if enlarged {
                    let bounds = plane.extents(of: detail.size)
                    dimension(.detailWidth, length: bounds.x, scale: s, x: rect.midX, y: clip.minY)
                    dimension(.detailHeight, length: bounds.y, scale: s, x: clip.maxX, y: rect.midY, vertical: true)
                    text("B    /    DIMENSIONS REFER TO THE FULL COMPONENT ENVELOPE", 46, 128, 11, bold: true, color: blue)
                } else {
                    // Locate the selected envelope's center from the projected assembly minima.
                    let overall = plane.extents(of: model.size)
                    let fromMinimum = plane.project(detail.center) + overall / 2
                    let left = 595 - overall.x * s / 2, right = 595 + overall.x * s / 2
                    let bottom = 436 - overall.y * s / 2
                    c.setLineDash(phase: 0, lengths: [10, 3, 2, 3])
                    line(rect.midX, bottom, rect.midX, rect.maxY, blue)
                    line(rect.minX, rect.midY, right, rect.midY, blue)
                    c.setLineDash(phase: 0, lengths: [])
                    dimension(.positionX, length: fromMinimum.x, scale: s, x: (left + rect.midX) / 2, y: bottom)
                    dimension(.positionY, length: fromMinimum.y, scale: s, x: right, y: (bottom + rect.midY) / 2, vertical: true)
                    line(rect.midX, rect.maxY, rect.midX, 713, blue)
                    box(CGRect(x: rect.midX - 12, y: 713, width: 24, height: 24), blue)
                    text("B", rect.midX, 720, 13, bold: true, color: white, centered: true)
                    text("B    /    \(detail.name)    •    ENVELOPE CENTER FROM ASSEMBLY MINIMA    /    SEE SHEET 3", 46, 128, 11, 1060, bold: true, color: blue)
                }
            }
        }
    }
}
