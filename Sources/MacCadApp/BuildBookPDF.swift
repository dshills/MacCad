import CoreGraphics
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import simd

extension BuildBook {
    var preparationLines: [String] {
        (guide.tools + guide.review).flatMap { DrawingPDFPainter.wrap($0, width: 480, size: 11) }
    }

    var preparationPage: Int { 2 + (order.rows.count + 11) / 12 }
    var firstAssemblyPage: Int { preparationPage + (preparationLines.count + 18) / 19 }

    struct Plate: Sendable {
        let stage, detail: CGImage
    }

    struct Template: Sendable {
        let item: Int
        let view: String
        let lines: [[SIMD2<Double>]]
        let bounds: CGRect
    }

    /// Use the shop drawing axes and the native presentation renderer, not
    /// viewport state. Fitting the solid bounds avoids a vertex scan per step.
    @MainActor private func illustrate(_ ids: [CADID], renderer: ViewportRenderer,
                                      highlight: Set<CADID> = [], offset: SIMD3<Double> = .zero,
                                      pixels: Double) async throws -> CGImage {
        // Look toward the arriving parts, including from below when an
        // insertion is on the underside of a mounting plate.
        let eye = SIMD3<Double>(offset.x < 0 ? -1 : 1, offset.y > 0 ? 1 : -1, offset.z < 0 ? -1 : 1) / sqrt(3)
        let right = simd_normalize(simd_cross(SIMD3<Double>(0, 0, 1), eye))
        let up = simd_cross(eye, right)
        var low = SIMD3<Double>(repeating: .infinity), high = -low
        var input: [ViewportRenderer.PresentationBody] = []
        for id in ids {
            guard let body = bodies[id] else { throw PartsListCSV.Failure.incomplete }
            let actual = body.scene.properties, added = highlight.contains(id)
            let move = added ? offset : .zero
            let half = (actual.maximum - actual.minimum) / 2, center = actual.minimum + half + move
            let p = SIMD3(simd_dot(right, center), simd_dot(up, center), simd_dot(eye, center))
            let extent = SIMD3(simd_dot(simd_abs(right), half), simd_dot(simd_abs(up), half), simd_dot(simd_abs(eye), half))
            low = simd_min(low, p - extent)
            high = simd_max(high, p + extent)
            let base = colors[id] ?? SIMD3<Float>(repeating: 0.64)
            let color = highlight.isEmpty ? base : added ? SIMD3<Float>(1, 0.49, 0.13) : SIMD3<Float>(0.53, 0.65, 0.74)
            input.append(.init(mesh: body.scene.mesh, offset: move, color: color))
        }
        let span = high - low, middle = low + span / 2
        guard span.x.isFinite, span.y.isFinite, span.z.isFinite, span.x > 0, span.y > 0, span.z >= 0 else {
            throw ShopDrawingError.message("Check the bounds of the illustrated parts.")
        }
        let origin = middle.x * right + middle.y * up + middle.z * eye
        let bounds = CGRect(x: -span.x / 2, y: -span.y / 2, width: span.x, height: span.y)
        let scale = pixels / max(span.x, span.y)
        let frame = ViewportRenderer.PresentationView(origin: origin, right: right, towardViewer: eye,
            bounds: bounds, depth: (-span.z / 2)...(span.z / 2), width: max(32, Int(scale * span.x)),
            height: max(32, Int(scale * span.y)))
        return try await renderer.capturePresentation(input, view: frame, includesAnchors: false).image
    }

    func template(item: Int, geometry: GeometryService) async throws -> Template {
        guard item > 0, list.rows.indices.contains(item - 1), let id = list.rows[item - 1].memberIDs.first,
              let body = bodies[id] else { throw ShopDrawingError.message("Choose a current Parts List item.") }
        let solid = body.scene, properties = solid.properties
        let size = properties.maximum - properties.minimum
        func area(_ v: ShopDrawingSheet.View) -> Double { let e = v.extents(of: size); return e.x * e.y }
        let view = ShopDrawingSheet.View.orthographic.max { area($0) < area($1) } ?? .top
        let linework = try await geometry.drawingProjection(of: solid.solid, origin: properties.minimum + size / 2,
                                                             right: view.right, towardViewer: view.towardViewer)
        let bounds = DrawingPDFPainter.spanBounds(linework.lines)
        let mm = DrawingPDFPainter.mm
        guard !linework.lines.isEmpty, bounds.width > 0, bounds.height > 0,
              min(bounds.width, bounds.height) * mm <= 506, max(bounds.width, bounds.height) * mm <= 610 else {
            throw ShopDrawingError.message("Item \(item) needs a larger sheet for its \(view.title) template. Remove it from the A4 templates and export a shop drawing.")
        }
        return Template(item: item, view: view.title, lines: linework.lines, bounds: bounds)
    }

    @MainActor func pdf(geometry: GeometryService, ticket: ShopDrawingExportTicket) async throws -> Data {
        let renderer = try ViewportRenderer()
        var templates = [Template]()
        for item in guide.templateItems {
            try ticket.validate()
            templates.append(try await template(item: item, geometry: geometry))
        }
        let cover = try await illustrate(list.rows.flatMap(\.memberIDs), renderer: renderer, pixels: 1750)
        var stage = [CADID](), plates = [Plate]()
        let pixels = min(1350, sqrt(23_000_000 / Double(guide.steps.count)))
        for step in guide.steps {
            try ticket.validate()
            try Task.checkCancellation()
            stage += step.members
            let scene = try await illustrate(stage, renderer: renderer, highlight: Set(step.members),
                                             offset: step.offsetMM, pixels: pixels)
            let detail = try await illustrate(step.members, renderer: renderer, pixels: pixels * 0.5)
            plates.append(Plate(stage: scene, detail: detail))
        }
        let pages = BookPages(book: self, cover: cover, plates: plates, templates: templates, ticket: ticket)
        let worker = Task.detached(priority: .userInitiated) { try pages.draw() }
        return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
}

private struct BookPages: Sendable {
    typealias PDF = DrawingPDFPainter
    let book: BuildBook, cover: CGImage, plates: [BuildBook.Plate], templates: [BuildBook.Template]
    let ticket: ShopDrawingExportTicket
    private var guide: BuildBook.Guide { book.guide }
    private static let navy = CGColor(red: 0.05, green: 0.10, blue: 0.16, alpha: 1)
    private static let frost = CGColor(red: 0.93, green: 0.95, blue: 0.96, alpha: 1)
    private static let orange = CGColor(red: 0.98, green: 0.51, blue: 0.19, alpha: 1)
    private static let deep = CGColor(red: 0.03, green: 0.37, blue: 0.39, alpha: 1)
    private static let mint = CGColor(red: 0.53, green: 0.91, blue: 0.86, alpha: 1)

    private struct Page {
        let c: CGContext

        func text(_ s: String, _ x: Double, _ y: Double, _ size: Double = 11, _ color: CGColor = PDF.ink,
                  width: Double = 510, bold: Bool = false, track: Double = 0) {
            PDF.drawText(s, x: x, y: y, in: c, size: size, bold: bold, color: color,
                         maxWidth: width, truncate: true, tracking: track, minimumSize: size * 0.88)
        }

        func label(_ s: String, _ x: Double, _ y: Double, _ color: CGColor = BookPages.deep) {
            text(s.uppercased(), x, y, 9, color, bold: true, track: 1.4)
        }

        func panel(_ rect: CGRect, _ color: CGColor) { PDF.fill(rect, in: c, color: color) }

        func image(_ image: CGImage, _ rect: CGRect) {
            let scale = min(rect.width / Double(image.width), rect.height / Double(image.height))
            let size = CGSize(width: Double(image.width) * scale, height: Double(image.height) * scale)
            c.interpolationQuality = .high
            c.draw(image, in: CGRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height))
        }

        func check(_ s: String, _ y: Double) {
            c.setStrokeColor(BookPages.deep); c.setLineWidth(1)
            c.stroke(CGRect(x: 44, y: y - 1, width: 10, height: 10))
            text(s, 64, y, 11, width: 485)
        }
    }

    func draw() throws -> Data {
        let size = CGSize(width: 210 * PDF.mm, height: 297 * PDF.mm)
        let (data, _) = try PDF.makePDF(size: size, title: guide.title + " · Build Book",
                                        errorMessage: "Could not create the Build Book.") { c, rect in
            let p = Page(c: c)
            var n = 0
            func page(_ section: String, _ content: () throws -> Void) throws {
                try ticket.validate()
                n += 1
                try PDF.page(c) {
                    p.panel(rect, n == 1 ? Self.navy : PDF.white)
                    let ink = n == 1 ? Self.mint : Self.deep
                    p.label("MacCad   /   Build Book", 42, 790, ink)
                    p.text(section.uppercased(), 330, 790, 9, ink, width: 220, bold: true, track: 1.4)
                    p.panel(CGRect(x: 42, y: 774, width: 510, height: 0.8), ink)
                    try content()
                    p.panel(CGRect(x: 42, y: 58, width: 510, height: 0.65), ink)
                    p.text(guide.title, 42, 36, 9, ink, width: 282)
                    p.text("REV \(guide.revision)     /     mm", 337, 36, 9, ink, width: 148, bold: true)
                    p.text(String(format: "%03d", n), 521, 36, 10, ink, bold: true)
                }
            }
            try page("Workshop edition") {
                p.text(guide.title, 42, 710, 34, PDF.white, bold: true)
                let bodies = guide.quantity == 1 ? "1 body" : "\(guide.quantity) bodies"
                let sequence = guide.steps.count == 1 ? "1 assembly step" : "\(guide.steps.count) assembly steps"
                let scales = templates.count == 1 ? "1 template" : "\(templates.count) templates"
                p.text("\(bodies)    /    \(sequence)    /    \(scales)",
                       42, 681, 13, Self.mint)
                p.panel(CGRect(x: 42, y: 207, width: 510, height: 441), Self.frost)
                p.image(cover, CGRect(x: 54, y: 220, width: 486, height: 415))
                p.label(guide.sequence, 42, 169, Self.orange)
                p.text("Dry-fit before fastening. Check all dimensions against the model.", 42, 139, 13, PDF.white)
                p.text("Illustrations are schematic. Only marked templates use actual size.", 42, 116, 11, PDF.white)
                let hidden = guide.hidden > 0 ? "Hidden bodies included · \(guide.hidden)   /   " : ""
                p.text(hidden + "Check the review notes before ordering.", 42, 93, 11, PDF.white)
            }
            let scopeOrder: [ProcurementCSV.Scope] = [.buy, .cut, .make, .unassigned]
            let rows = scopeOrder.flatMap { scope in book.order.rows.filter(scope.includes) }
            let steps = Dictionary(uniqueKeysWithValues: guide.steps.flatMap { s in s.members.map { ($0, s.number) } })
            for start in stride(from: 0, to: rows.count, by: 12) {
                try page("01   /   Supply") {
                    p.text("Shopping & cut list", 42, 723, 26, bold: true)
                    p.text("Quoted subtotal USD \(String(format: "%.2f", guide.pricedSubtotalUSD))   /   \(guide.unpricedPurchases) unpriced purchases   /   \(guide.unassigned) unassigned", 42, 697)
                    p.label("Source", 42, 660); p.label("Qty", 117, 660); p.label("Item   /   Description", 160, 660)
                    p.label("Step", 475, 660)
                    for (index, row) in rows[start..<min(start + 12,rows.count)].enumerated() {
                        let y = 627 - Double(index) * 45
                        if index.isMultiple(of: 2) { p.panel(CGRect(x: 38, y: y - 24, width: 518, height: 44), Self.frost) }
                        p.text(row.part?.source.rawValue.uppercased() ?? "DECIDE", 42, y, 10, Self.deep, width: 70, bold: true)
                        p.text(String(row.quantity), 117, y, 11, width: 37, bold: true)
                        let name = row.part?.description ?? row.memberIDs.first.flatMap { book.names[$0] } ?? row.name
                        p.text(Self.ranges(row.items) + "   " + name, 160, y, 11, width: 306, bold: true)
                        p.text(Self.ranges(row.memberIDs.compactMap { steps[$0] }), 475, y, 10, width: 72)
                        let detail = [row.part?.code, row.part?.material, row.part?.partNumber, row.part?.finish, row.subtotalUSD.map { String(format: "USD %.2f", $0) }].compactMap { $0 }.joined(separator: "   /   ")
                        let sizes = [row.lengthMM, row.widthMM, row.thicknessMM].compactMap { $0 }.map(BuildBook.mm)
                        p.text((sizes.isEmpty ? "" : sizes.joined(separator: " × ") + " mm    ") + detail,
                               160, y - 15, 9, PDF.secondary, width: 384)
                    }
                    p.text("Stock dimensions exclude kerf and allowance. Use the CSV files for full specifications.", 42, 81, 10, PDF.secondary)
                }
            }
            let review = book.preparationLines
            for start in stride(from: 0, to: review.count, by: 19) {
                try page("02   /   Preparation") {
                    p.text("Tools & review", 42, 723, 26, bold: true)
                    p.text("Start with these suggested tools. Confirm tooling against the material and process.", 42, 693)
                    for (i, line) in review[start..<min(start + 19,review.count)].enumerated() {
                        p.check(line, 646 - Double(i) * 30)
                    }
                }
            }
            for (step, plate) in zip(guide.steps, plates) {
                try page("03   /   Assembly") {
                    p.text(String(format: "%02d", step.number), 42, 714, 36, Self.deep, bold: true)
                    p.text(step.label, 112, 719, 24, width: 438, bold: true)
                    p.panel(CGRect(x: 42, y: 330, width: 510, height: 359), Self.frost)
                    p.image(plate.stage, CGRect(x: 53, y: 344, width: 488, height: 330))
                    p.panel(CGRect(x: 42, y: 330, width: 5, height: 359), Self.orange)
                    p.label(step.offsetMM.z < 0 ? "Fit from below" : "Fit this set", 42, 289)
                    let itemText = (step.items.count == 1 ? "Item   " : "Items   ") + Self.ranges(step.items)
                    let itemLabel = PDF.textRun(itemText, size: 12, bold: true).width <= 297
                        ? itemText : "See the Step column in the supply list"
                    p.text(itemLabel, 42, 265, 12, width: 301, bold: true)
                    for (i, line) in PDF.wrap(step.instruction, width: 292, size: 12).enumerated() {
                        p.text(line, 42, 236 - Double(i) * 17, 12, width: 302)
                    }
                    p.panel(CGRect(x: 353, y: 139, width: 199, height: 161), Self.frost)
                    p.image(plate.detail, CGRect(x: 363, y: 149, width: 179, height: 141))
                    let count = step.members.count
                    let detail = count == 1 ? "1 body" : "\(count) bodies"
                    if let id = step.members.first, count == 1, let part = book.bodies[id] {
                        let properties = part.scene.properties
                        let size = properties.maximum - properties.minimum
                        let xyz = [size.x, size.y, size.z].map(BuildBook.mm).joined(separator: " × ")
                        p.text("X × Y × Z    /    " + xyz + " mm", 42, 155, 10, Self.deep, width: 300, bold: true)
                    }
                    let checkCount = step.checks.count == 1 ? "1 joint check" : "\(step.checks.count) joint checks"
                    p.text(detail + "   /   " + checkCount, 42, 133, 10, Self.deep, bold: true)
                    p.check("Confirm alignment and access to fasteners before continuing.", 95)
                }
            }
            let checks = (guide.inspection + guide.steps.flatMap { step in step.checks.map { "Step \(step.number)   /   " + $0 } }).flatMap { PDF.wrap($0, width: 480, size: 11) }
            for start in stride(from: 0, to: checks.count, by: 17) {
                try page("04   /   Inspection") {
                    p.text("Final checks", 42, 723, 26, bold: true)
                    p.text("Joint limits are design settings. Confirm permitted travel on the physical assembly.", 42, 693)
                    for (i, line) in checks[start..<min(start + 17,checks.count)].enumerated() {
                        p.check(line, 645 - Double(i) * 29)
                    }
                    p.label("Inspected by", 42, 114); p.label("Date", 405, 114)
                    p.panel(CGRect(x: 42, y: 83, width: 340, height: 0.7), PDF.rule)
                    p.panel(CGRect(x: 405, y: 83, width: 146, height: 0.7), PDF.rule)
                }
            }
            for t in templates {
                try page("05   /   Template   1:1") {
                    p.text("Item \(t.item)   /   \(t.view)   /   \(book.list.rows[t.item - 1].name)", 42, 741, 16, bold: true)
                    p.text("Visible edges of the first occurrence. Print at 100% and verify the bar before use.", 42, 720)
                    let rotated = t.bounds.width > t.bounds.height
                    try PDF.strokeOutlines(t.lines, in: c, color: PDF.black, width: 0.48) { v in
                        let x = (v.x - t.bounds.midX) * PDF.mm, y = (v.y - t.bounds.midY) * PDF.mm
                        return CGPoint(x: 297 + (rotated ? -y : x), y: 405 + (rotated ? x : y))
                    }
                    p.panel(CGRect(x: 42, y: 79, width: 50 * PDF.mm, height: 1), Self.navy)
                    p.text("50 mm", 196, 76, 10, bold: true)
                }
            }
        }
        return data
    }

    static func ranges(_ numbers: [Int]) -> String {
        var runs: [ClosedRange<Int>] = []
        for n in Set(numbers).sorted() {
            if let last = runs.last, last.upperBound + 1 == n { runs[runs.count - 1] = last.lowerBound...n }
            else { runs.append(n...n) }
        }
        return runs.map { $0.lowerBound == $0.upperBound ? String($0.lowerBound) : "\($0.lowerBound)–\($0.upperBound)" }.joined(separator: ", ")
    }
}
