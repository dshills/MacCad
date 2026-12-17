import AppKit
import CoreGraphics
import CoreText
import MacCadCore
import MacCadPersistence
import MacCadSketch
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import simd

struct ExplodedAssemblyDrawing: Sendable {
    enum Style: String, CaseIterable, Sendable {
        case engineering = "Engineering"
        case presentation = "Presentation"
        case partsList = "Parts List"
        case figure = "Patent Figure"
    }

    struct Presentation: Sendable {
        let exploded: ExplodedAssemblyPresentation.ShadedView
        let assembled: ExplodedAssemblyPresentation.ShadedView
        let featureCount: Int
    }

    struct Body: Identifiable, Sendable {
        let id: CADID
        let offset: SIMD3<Double>
    }

    struct Group: Identifiable, Sendable {
        let id: CADID
        let number: Int
        let name: String
        let bodyIDs: [CADID]
        let distance: Double
        let from: SIMD2<Double>
        let to: SIMD2<Double>
        let leader: SIMD2<Double>?
    }

    let title: String
    let revision: UInt64
    let unit: LengthUnit
    let bodies: [Body]
    let groups: [Group]
    let hiddenBodyCount: Int
    let outlines: [[SIMD2<Double>]]
    let issues: [String]
    private let evaluationID: UUID
    private let anchors: [CADID: SIMD2<Double>]
    private let origin: SIMD3<Double>

    private static let orientation = ShopDrawingSheet.View.isometric
    static let maximumLabelCount = 24

    static func prepare(for part: PartEvaluation, geometry: GeometryService, title: String) async throws -> Self {
        let manifest = part.package.manifest
        guard let layout = manifest.explodedView, !layout.groups.isEmpty else {
            throw ShopDrawingError.message("Save an exploded view before creating its assembly drawing.")
        }
        let visible = part.visibleAssembledBodies
        let records = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0) })
        let active = Dictionary(uniqueKeysWithValues: part.assembledBodies.map { ($0.id, $0) })
        let offsets = layout.offsets
        let names = BodyDisplayNames(manifest.bodies)
        var issues: [String] = []
        var hidden: Set<CADID> = []
        for group in layout.groups {
            let missing = group.bodyIDs.filter { active[$0] == nil }
            if !missing.isEmpty {
                let labels = missing.prefix(3).map { records[$0] == nil ? "Removed body" : names.label(for: $0) }
                let remaining = missing.count > 3 ? " and \(missing.count - 3) more" : ""
                issues.append("\(group.name): unavailable \(labels.joined(separator: ", "))\(remaining).")
            }
            hidden.formUnion(group.bodyIDs.filter { active[$0] != nil && records[$0]?.visible == false })
        }
        for body in visible where part.upstreamFailures[body.version]?.isEmpty == false {
            issues.append("\(names.label(for: body.id)): there are unresolved features in this body's history.")
        }
        if visible.isEmpty { issues.append("Show at least one available body in the model to draw the assembly.") }
        let bodies = visible.map { Body(id: $0.id, offset: offsets[$0.id] ?? .zero) }
        let centers = Dictionary(uniqueKeysWithValues: visible.map { body in
            let properties = body.scene.properties
            return (body.id, properties.minimum + (properties.maximum - properties.minimum) / 2)
        })
        var origin = SIMD3<Double>.zero
        if !bodies.isEmpty {
            origin = bodies.reduce(into: .zero) { sum, body in sum += (centers[body.id] ?? .zero) + body.offset }
                / Double(bodies.count)
        }
        let outlines: [[SIMD2<Double>]]
        var anchors: [CADID: SIMD2<Double>] = [:]
        if visible.isEmpty { outlines = [] }
        else {
            let projection = try await geometry.assemblyDrawingProjection(of: zip(visible, bodies).map { ($0.scene.solid, $1.offset) },
                                                                          origin: origin, right: orientation.right,
                                                                          towardViewer: orientation.towardViewer)
            outlines = projection.lines
            for (body, point) in zip(bodies, projection.visibleAnchors) { anchors[body.id] = point }
        }
        try Task.checkCancellation()
        let groups = layout.groups.enumerated().compactMap { index, group -> Group? in
            let members = group.bodyIDs.filter { centers[$0] != nil }
            guard !members.isEmpty else { return nil }
            let center = members.compactMap { centers[$0] }.reduce(.zero, +) / Double(members.count) - origin
            let leader = members.compactMap { anchors[$0] }.max { $0.x < $1.x }
            return Group(id: group.id, number: index + 1, name: group.name, bodyIDs: members, distance: group.distance,
                         from: orientation.project(center), to: orientation.project(center + group.offset), leader: leader)
        }
        if groups.isEmpty && !visible.isEmpty { issues.append("Show an available body from an exploded group.") }
        if groups.count > maximumLabelCount {
            issues.append("This single-page sheet fits \(maximumLabelCount) group labels. Hide groups to fit the page.")
        }
        return Self(title: title, revision: manifest.revision, unit: manifest.displayLengthUnit, bodies: bodies,
                    groups: groups, hiddenBodyCount: hidden.count, outlines: outlines, issues: issues,
                    evaluationID: part.evaluationID, anchors: anchors, origin: origin)
    }

    @MainActor
    func makePresentation(in part: PartEvaluation) async throws -> Presentation {
        guard part.evaluationID == evaluationID else { throw CancellationError() }
        guard !bodies.isEmpty else {
            throw ShopDrawingError.message("Show at least one available solid to create the presentation.")
        }
        let worker = Task.detached(priority: .userInitiated) { try self.presentationInputs(in: part) }
        let inputs = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        try Task.checkCancellation()
        let renderer = try ViewportRenderer()
        let exploded = try await renderer.capturePresentation(inputs.exploded.bodies, view: inputs.exploded.view)
        let assembled = try await renderer.capturePresentation(inputs.assembled.bodies, view: inputs.assembled.view,
                                                               includesAnchors: false)
        try Task.checkCancellation()
        var anchors: [CADID: SIMD2<Double>] = [:]
        for (body, anchor) in zip(bodies, exploded.visibleAnchors) { anchors[body.id] = anchor }
        return Presentation(exploded: .init(image: exploded.image, bounds: exploded.bounds, anchors: anchors),
                            assembled: .init(image: assembled.image, bounds: assembled.bounds, anchors: [:]),
                            featureCount: part.package.manifest.features.count)
    }

    private struct PresentationInput: Sendable {
        let bodies: [ViewportRenderer.PresentationBody]
        let view: ViewportRenderer.PresentationView
    }

    private struct ProjectedExtent {
        var minimum = SIMD3<Double>(repeating: .infinity)
        var maximum = SIMD3<Double>(repeating: -.infinity)

        mutating func include(_ point: SIMD3<Double>) {
            minimum = simd_min(minimum, point)
            maximum = simd_max(maximum, point)
        }

        mutating func include(_ extent: Self, at offset: SIMD3<Double>) {
            include(extent.minimum + offset)
            include(extent.maximum + offset)
        }

        func drawingView(origin: SIMD3<Double>, maximumPixels: Double) throws -> ViewportRenderer.PresentationView {
            let size = maximum - minimum
            guard size.x.isFinite, size.y.isFinite, size.z.isFinite, size.x > 0, size.y > 0, size.z >= 0 else {
                throw ShopDrawingError.message("The visible solids have no drawable presentation area.")
            }
            let padding = min(size.x, size.y) * 0.025
            let bounds = CGRect(x: minimum.x - padding, y: minimum.y - padding,
                                width: size.x + 2 * padding, height: size.y + 2 * padding)
            let pixelsPerMillimeter = maximumPixels / max(bounds.width, bounds.height)
            let width = max(64, Int((bounds.width * pixelsPerMillimeter).rounded()))
            let height = max(64, Int((bounds.height * pixelsPerMillimeter).rounded()))
            let orientation = ExplodedAssemblyDrawing.orientation
            return .init(origin: origin, right: orientation.right, towardViewer: orientation.towardViewer,
                         bounds: bounds, depth: minimum.z...maximum.z, width: width, height: height)
        }
    }

    private func presentationInputs(in part: PartEvaluation) throws -> (exploded: PresentationInput, assembled: PresentationInput) {
        let orientation = Self.orientation
        func project(_ point: SIMD3<Double>) -> SIMD3<Double> {
            let plane = orientation.project(point)
            return SIMD3(plane.x, plane.y, simd_dot(point, orientation.towardViewer))
        }

        let visibleBodies = part.visibleAssembledBodies
        let visible = Dictionary(uniqueKeysWithValues: visibleBodies.map { ($0.id, $0.scene.mesh) })
        let assembledOrigin = visibleBodies.reduce(into: SIMD3<Double>.zero) { sum, body in
            let bounds = body.scene.properties
            sum += bounds.minimum + (bounds.maximum - bounds.minimum) / 2
        } / Double(visibleBodies.count)
        let groupNumbers = Dictionary(uniqueKeysWithValues: groups.flatMap { group in group.bodyIDs.map { ($0, group.number) } })
        var meshExtents: [UUID: ProjectedExtent] = [:]
        var assembledExtent = ProjectedExtent(), explodedExtent = ProjectedExtent()
        var assembledBodies: [ViewportRenderer.PresentationBody] = []
        var explodedBodies: [ViewportRenderer.PresentationBody] = []
        for body in bodies {
            try Task.checkCancellation()
            guard let mesh = visible[body.id], !mesh.vertices.isEmpty else {
                throw ShopDrawingError.message("One or more visible solids have no display geometry. Rebuild the assembly to create its presentation.")
            }
            let extent: ProjectedExtent
            if let cached = meshExtents[mesh.id] { extent = cached }
            else {
                var local = ProjectedExtent()
                for (index, vertex) in mesh.vertices.enumerated() {
                    if index.isMultiple(of: 4096) { try Task.checkCancellation() }
                    local.include(project(vertex.position))
                }
                meshExtents[mesh.id] = local
                extent = local
            }
            let color = ExplodedAssemblyPresentation.color(for: groupNumbers[body.id])
            assembledExtent.include(extent, at: project(mesh.origin - assembledOrigin))
            explodedExtent.include(extent, at: project(mesh.origin - origin + body.offset))
            assembledBodies.append(.init(mesh: mesh, offset: .zero, color: color))
            explodedBodies.append(.init(mesh: mesh, offset: body.offset, color: color))
        }
        let guideDepth = explodedExtent.minimum.z
        for group in groups {
            explodedExtent.include(SIMD3(group.from.x, group.from.y, guideDepth))
            explodedExtent.include(SIMD3(group.to.x, group.to.y, guideDepth))
        }
        return (
            PresentationInput(bodies: explodedBodies, view: try explodedExtent.drawingView(origin: origin, maximumPixels: 2200)),
            PresentationInput(bodies: assembledBodies, view: try assembledExtent.drawingView(origin: assembledOrigin, maximumPixels: 1100))
        )
    }

    /// Item numbers come from the same design order as Parts List and its CSV.
    /// A hidden or fully occluded part has no reliable projected target.
    struct Balloon: Sendable {
        let item: Int
        let row: PartsList.Row
        let target: SIMD2<Double>?
    }

    func balloons(for list: PartsList) throws -> [[Balloon]] {
        guard list.evaluationID == evaluationID, list.revision == revision else {
            throw ShopDrawingError.message("Refresh the Parts List and drawing from the same model revision.")
        }
        guard list.isComplete, !list.rows.isEmpty else {
            throw ShopDrawingError.message(list.incompleteReasons.first ?? "No parts are available for this drawing.")
        }
        let entries = list.rows.enumerated().map { index, row in
            Balloon(item: index + 1, row: row, target: row.memberIDs.compactMap { anchors[$0] }.max { $0.x < $1.x })
        }
        return stride(from: 0, to: entries.count, by: 16).map { first in
            entries[first..<min(first + 16, entries.count)].sorted {
                let lhs = $0.target?.y ?? -.infinity, rhs = $1.target?.y ?? -.infinity
                return lhs == rhs ? $0.item < $1.item : lhs > rhs
            }
        }
    }

    func render(presentation: Presentation? = nil, partsList: PartsList? = nil, figure: Bool = false) throws -> ShopDrawingPDF {
        try Task.checkCancellation()
        let pointsPerMillimeter = 72.0 / 25.4
        var page = CGRect(x: 0, y: 0, width: 420 * pointsPerMillimeter, height: 297 * pointsPerMillimeter)
        let bytes = NSMutableData()
        let subtitle = figure ? "Patent Figure" : presentation == nil ? "Exploded Assembly" : "Assembly Presentation"
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &page,
                                      [kCGPDFContextTitle: "\(title) - \(subtitle)"] as CFDictionary) else {
            throw ShopDrawingError.message("MacCad couldn’t create the assembly drawing PDF.")
        }
        do {
            defer { context.closePDF() }
            let designer = Designer(context: context, page: page)
            if let partsList {
                let pages = try balloons(for: partsList)
                for (index, rows) in pages.enumerated() {
                    try Task.checkCancellation()
                    context.beginPDFPage(nil)
                    defer { context.endPDFPage() }
                    try designer.draw(self, labeledGroups: [], balloons: rows, number: index + 1, count: pages.count)
                }
            } else {
                context.beginPDFPage(nil)
                defer { context.endPDFPage() }
                if figure {
                    try designer.figure(self)
                } else if let presentation {
                    try ExplodedAssemblyPresentation.draw(self, exploded: presentation.exploded, assembled: presentation.assembled,
                                                          in: context, page: page, featureCount: presentation.featureCount)
                } else {
                    try designer.draw(self, labeledGroups: Array(groups.prefix(Self.maximumLabelCount)))
                }
            }
        }
        return ShopDrawingPDF(data: bytes as Data, issues: issues)
    }

    private struct Designer {
        let context: CGContext
        let page: CGRect
        private let ink = CGColor(red: 0.09, green: 0.14, blue: 0.20, alpha: 1)
        private let secondary = CGColor(red: 0.30, green: 0.38, blue: 0.46, alpha: 1)
        private let rule = CGColor(red: 0.77, green: 0.81, blue: 0.85, alpha: 1)
        private let accent = CGColor(red: 0.07, green: 0.30, blue: 0.50, alpha: 1)

        /// A monochrome plate with stable reference numbers and no dimensions.
        /// Only attach a leader where the projection found a visible edge.
        func figure(_ drawing: ExplodedAssemblyDrawing) throws {
            let black = CGColor(gray:0,alpha:1)
            context.setFillColor(CGColor(gray:1,alpha:1))
            context.fill(page)
            let box = bounds(of:drawing.outlines,guides:[])
            let field = page.insetBy(dx:140,dy:86).offsetBy(dx:0,dy:19)
            let scale = min(field.width/max(box.width,1e-9),field.height/max(box.height,1e-9))
            func point(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x:field.midX+(p.x-box.midX)*scale,y:field.midY+(p.y-box.midY)*scale)
            }
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setStrokeColor(black)
            context.setLineWidth(0.72)
            for (i,span) in drawing.outlines.enumerated() {
                if i.isMultiple(of:512) {
                    try Task.checkCancellation()
                    context.strokePath()
                }
                context.addLines(between:span.map(point))
            }
            context.strokePath()
            let leaders = drawing.groups.compactMap { group in group.leader.map { (group.number,point($0)) } }
            let halfWidth = box.width*scale/2
            for side in [-1.0,1.0] {
                let lane = leaders.filter { ($0.1.x < field.midX) == (side < 0) }.sorted {
                    $0.1.y == $1.1.y ? $0.0 < $1.0 : $0.1.y < $1.1.y
                }
                let x = field.midX + side*(halfWidth+58)
                var last = field.minY-27
                for (index,item) in lane.enumerated() {
                    let (number, anchor) = item
                    let limit = field.maxY - 27*Double(lane.count-index-1)
                    let y = min(limit,max(last+27,anchor.y))
                    last = y
                    let points = [anchor, CGPoint(x:x-side*23,y:y), CGPoint(x:x,y:y)]
                    line(points,color:CGColor(gray:1,alpha:1),width:3.1)
                    line(points,color:black,width:0.86)
                    context.setFillColor(black)
                    context.fillEllipse(in:CGRect(x:anchor.x-1.8,y:anchor.y-1.8,width:3.6,height:3.6))
                    text(String(100+number),x:x+(side < 0 ? -36 : 7),y:y-6,size:16,color:black)
                }
            }
            text("FIG. 1",x:page.midX-28,y:43,size:20,color:black)
        }

        func draw(_ drawing: ExplodedAssemblyDrawing, labeledGroups: [Group], balloons: [Balloon] = [],
                  number: Int = 1, count pages: Int = 1) throws {
            let margin = 36.0, top = page.maxY - margin, right = page.maxX - margin
            let legendX = right - 260
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(page)
            text(balloons.isEmpty ? "EXPLODED ASSEMBLY" : "ASSEMBLY   /   PARTS LIST", x: margin, y: top - 3, size: 14, bold: true, color: accent)
            text(drawing.title, x: margin, y: top - 42, size: 30, bold: true, color: ink, width: legendX - margin - 12)
            text("MODEL REVISION \(drawing.revision)", x: legendX, y: top - 3, size: 12, bold: true, color: secondary)
            text("A3 landscape · Sheet \(number) of \(pages)", x: legendX, y: top - 28, size: 12, color: secondary)
            line([CGPoint(x: margin, y: top - 60), CGPoint(x: right, y: top - 60)], color: rule, width: 0.8)
            line([CGPoint(x: margin, y: 65), CGPoint(x: right, y: 65)], color: rule, width: 0.8)
            let bodyCount = drawing.bodies.count
            let count = bodyCount == 1 ? "1 visible body" : "\(bodyCount) visible bodies"
            let omitted = !balloons.isEmpty ? " · Quantities include hidden parts · Item numbers match Parts List"
                : drawing.hiddenBodyCount > 0 ? " · \(drawing.hiddenBodyCount) hidden group bodies omitted" : ""
            text("Isometric (NTS) · Sampled vector linework · \(count)\(omitted)", x: margin, y: 43, size: 11, color: secondary)
            if !drawing.issues.isEmpty {
                text("Preview · Resolve drawing issues to export", x: legendX, y: 43, size: 11, bold: true, color: accent, width: 260)
            }

            let frame = CGRect(x: margin + 21, y: 106, width: legendX - margin - 116, height: top - 212)
            let bounds = bounds(of: drawing.outlines, guides: labeledGroups)
            let scale = min(frame.width / max(bounds.width, 1e-9), frame.height / max(bounds.height, 1e-9))
            func place(_ p: SIMD2<Double>) -> CGPoint {
                CGPoint(x: frame.midX + (p.x - bounds.midX) * scale, y: frame.midY + (p.y - bounds.midY) * scale)
            }
            if drawing.outlines.isEmpty {
                text("No available assembly geometry", x: frame.minX, y: frame.midY, size: 18, color: secondary)
            }
            for group in labeledGroups { arrow(from: place(group.from), to: place(group.to)) }
            context.setStrokeColor(ink)
            context.setLineCap(.round)
            context.setLineJoin(.round)
            context.setLineWidth(0.7)
            for (index, span) in drawing.outlines.enumerated() {
                if index.isMultiple(of: 512) {
                    try Task.checkCancellation()
                    context.strokePath()
                }
                context.addLines(between: span.map(place))
            }
            context.strokePath()

            if !balloons.isEmpty {
                let gap = min(55, (top - 192) / Double(max(1, balloons.count - 1)))
                let first = page.midY - 12 + gap * Double(balloons.count - 1) / 2
                for (i, entry) in balloons.enumerated() {
                    let y = first - gap * Double(i)
                    let centerX = legendX + 14
                    if let anchor = entry.target.map(place) {
                        line([anchor, CGPoint(x: legendX - 15, y: y), CGPoint(x: legendX, y: y)], color: accent, width: 0.7)
                        context.setFillColor(accent)
                        context.fillEllipse(in: CGRect(x: anchor.x - 2.5, y: anchor.y - 2.5, width: 5, height: 5))
                    }
                    let disk = CGRect(x: legendX, y: y - 14, width: 28, height: 28)
                    context.setFillColor(accent)
                    context.fillEllipse(in: disk)
                    let number = String(entry.item)
                    text(number, x: centerX - 3.1 * Double(number.count), y: y - 4, size: 11, bold: true, color: CGColor(gray: 1, alpha: 1))
                    text(entry.row.name, x: legendX + 38, y: y + 1, size: 12, bold: true, color: ink, width: 220)
                    let status = entry.row.hiddenQuantity == entry.row.quantity ? " · Hidden"
                        : entry.target == nil ? " · No visible edge"
                        : entry.row.hiddenQuantity > 0 ? " · \(entry.row.hiddenQuantity) hidden" : ""
                    text("Item \(entry.item) · Qty \(entry.row.quantity)\(status)", x: legendX + 38, y: y - 13, size: 10,
                         color: secondary, width: 220)
                }
                return
            }

            let rows = labeledGroups.sorted {
                let first = ($0.leader ?? $0.to).y, second = ($1.leader ?? $1.to).y
                return first == second ? $0.number < $1.number : first > second
            }
            let minimum = 93.0, maximum = top - 90
            let gap = min(46, (maximum - minimum) / Double(max(rows.count - 1, 1)))
            var previous = maximum + gap
            for (index, group) in rows.enumerated() {
                try Task.checkCancellation()
                let anchor = group.leader.map(place)
                let lower = minimum + Double(rows.count - 1 - index) * gap
                let rowY = max(lower, min(anchor?.y ?? place(group.to).y, previous - gap))
                label(group, anchor: anchor, x: legendX, y: rowY, rowHeight: gap, unit: drawing.unit)
                previous = rowY
            }
        }

        private func bounds(of spans: [[SIMD2<Double>]], guides: [Group]) -> CGRect {
            var low = SIMD2<Double>(repeating: .infinity), high = -low
            func include(_ point: SIMD2<Double>) {
                low = simd_min(low, point)
                high = simd_max(high, point)
            }
            for span in spans { for point in span { include(point) } }
            for group in guides { include(group.from); include(group.to) }
            guard low.x.isFinite else { return CGRect(x: -0.5, y: -0.5, width: 1, height: 1) }
            return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
        }

        private func arrow(from start: CGPoint, to end: CGPoint) {
            let delta = SIMD2(end.x - start.x, end.y - start.y)
            let length = simd_length(delta)
            guard length >= 5 else { return }
            let direction = delta / length, normal = SIMD2(-direction.y, direction.x)
            let tail = SIMD2(end.x, end.y) - direction * min(8, length / 2)
            context.saveGState()
            context.setLineDash(phase: 0, lengths: [4, 3])
            line([start, end], color: accent, width: 0.75)
            context.restoreGState()
            let side = normal * min(3.5, length / 4)
            line([CGPoint(x: tail.x + side.x, y: tail.y + side.y), end,
                  CGPoint(x: tail.x - side.x, y: tail.y - side.y)], color: accent, width: 0.75)
        }

        private func label(_ group: Group, anchor: CGPoint?, x: Double, y: Double, rowHeight: Double, unit: LengthUnit) {
            let badge = CGRect(x: x, y: y - 9, width: 23, height: 18)
            if let anchor {
                line([anchor, CGPoint(x: x - 47, y: anchor.y), CGPoint(x: x - 12, y: y), CGPoint(x: x, y: y)],
                     color: secondary, width: 0.55)
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fillEllipse(in: CGRect(x: anchor.x - 2.3, y: anchor.y - 2.3, width: 4.6, height: 4.6))
                context.setStrokeColor(accent)
                context.setLineWidth(0.7)
                context.strokeEllipse(in: CGRect(x: anchor.x - 2.3, y: anchor.y - 2.3, width: 4.6, height: 4.6))
            }
            context.setFillColor(accent)
            context.fill(badge)
            let number = String(group.number)
            text(number, x: x + (number.count == 1 ? 8 : 5), y: y - 3.5, size: 10, bold: true, color: CGColor(gray: 1, alpha: 1))
            text(group.name, x: x + 32, y: y + (rowHeight >= 34 ? 2 : -4), size: 13, bold: true, color: ink, width: 226)
            if rowHeight >= 34 {
                let count = group.bodyIDs.count
                let countText = count == 1 ? "1 body" : "\(count) bodies"
                let distance = Dimensions.format(group.distance, unit: unit)
                text("\(countText) · \(distance) \(unit.rawValue)", x: x + 32, y: y - 13, size: 11, color: secondary, width: 226)
            }
        }

        private func text(_ value: String, x: Double, y: Double, size: Double, bold: Bool = false,
                          color: CGColor, width: Double? = nil) {
            let font = CTFontCreateWithName((bold ? "HelveticaNeue-Bold" : "HelveticaNeue") as CFString, size, nil)
            let attributes: [NSAttributedString.Key: Any] = [
                .init(kCTFontAttributeName as String): font,
                .init(kCTForegroundColorAttributeName as String): color
            ]
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: value, attributes: attributes))
            let result: CTLine
            if let width, CTLineGetTypographicBounds(line, nil, nil, nil) > width {
                let omission = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
                result = CTLineCreateTruncatedLine(line, width, .end, omission) ?? omission
            } else { result = line }
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(result, context)
        }

        private func line(_ points: [CGPoint], color: CGColor, width: Double) {
            context.setStrokeColor(color)
            context.setLineWidth(width)
            context.addLines(between: points)
            context.strokePath()
        }
    }
}

struct ExplodedAssemblyDrawingPanel: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var workspaceStyle

    private struct Source: Equatable {
        let documentID: CADID
        let evaluationID: UUID
        let revision: UInt64
        let layout: ExplodedViewLayout
        let visibleBodyIDs: [CADID]
        let title: String
    }

    private struct Request: Equatable {
        let source: Source
        let style: ExplodedAssemblyDrawing.Style
    }

    private struct Preview {
        let request: Request
        let pdf: ShopDrawingPDF
        let page: PDFDocument
    }

    private struct Export {
        let request: Request
        let window: ObjectIdentifier?
        let ticket: ShopDrawingExportTicket
        let task: Task<Void, Never>
        var isStopping = false
    }

    @State private var preview: Preview?
    @State private var prepared: (source: Source, drawing: ExplodedAssemblyDrawing)?
    @State private var failure: (request: Request, message: String)?
    @State private var feedback: String?
    @State private var export: Export?
    @State private var style = ExplodedAssemblyDrawing.Style.engineering

    private var request: Request? { request(for: document.part) }
    private var current: Preview? { preview?.request == request ? preview : nil }

    private func request(for part: PartEvaluation) -> Request? {
        let manifest = part.package.manifest
        guard let layout = manifest.explodedView, !layout.groups.isEmpty else { return nil }
        let title = document.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
        let source = Source(documentID: manifest.documentId, evaluationID: part.evaluationID, revision: manifest.revision,
                            layout: layout, visibleBodyIDs: part.visibleBodies.map(\.id), title: title)
        return Request(source: source, style: style)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text("Exploded Assembly Drawing").font(.headline)
                LearningHelpButton("exploded")
                Spacer()
                Picker("Style", selection: Binding(get: { style }, set: { @MainActor in selectStyle($0) })) {
                    ForEach(ExplodedAssemblyDrawing.Style.allCases, id: \.self) { value in
                        Text(value.rawValue).tag(value)
                    }
                }
                .fixedSize()
                .help("Choose Engineering, Presentation, Parts List or a monochrome Patent Figure.")
                .disabled(request == nil)
                if let export {
                    ProgressView().controlSize(.small)
                    Button(export.isStopping ? "Canceling…" : "Cancel Export") { stopExport(.canceled) }
                        .disabled(export.isStopping)
                }
                Button("Export PDF…", action: exportPDF)
                    .disabled(!document.canShowExplodedDrawing || current?.pdf.issues.isEmpty != true || export != nil)
            }
            .padding(12)
            Divider()
            Group {
                if let current {
                    ShopDrawingPreview(document: current.page)
                } else if let failure, failure.request == request {
                    ContentUnavailableView("Drawing unavailable", systemImage: "doc.text.magnifyingglass",
                                           description: Text(failure.message))
                } else if request == nil {
                    ContentUnavailableView("Save an Exploded View", systemImage: "square.3.layers.3d",
                                           description: Text("Save the assembly’s groups in View → Exploded View to draw them."))
                } else {
                    ProgressView(style == .presentation ? "Preparing presentation…" : "Preparing assembly drawing…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let current, !current.pdf.issues.isEmpty {
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(Array(current.pdf.issues.enumerated()), id: \.offset) { _, issue in
                            Label(issue, systemImage: "exclamationmark.triangle")
                        }
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                }
                .frame(maxHeight: 125)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let feedback {
                Divider()
                Text(feedback).font(.caption).frame(maxWidth: .infinity, alignment: .leading).padding(9)
            }
        }
        .frame(minWidth: 700, minHeight: 510)
        .background(workspaceStyle.window)
        .tint(workspaceStyle.controlTint)
        .task(id: request) { await generate(request) }
        .onChange(of: request) { _, next in
            if let export, export.request != next { stopExport(.drawingChanged) }
            feedback = nil
        }
        .onReceive(document.$part) { part in
            if let export, export.request != request(for: part) { stopExport(.drawingChanged) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { notification in
            if let export, let window = notification.object as? NSWindow, export.window == ObjectIdentifier(window) {
                stopExport(.closed)
            }
        }
        .onDisappear { stopExport(.closed) }
    }

    private func generate(_ key: Request?) async {
        let part = document.part
        guard let key, key == request(for: part), preview?.request != key else { return }
        do {
            let drawing: ExplodedAssemblyDrawing
            if let prepared, prepared.source == key.source { drawing = prepared.drawing }
            else {
                drawing = try await ExplodedAssemblyDrawing.prepare(for: part, geometry: document.geometry, title: key.source.title)
                try Task.checkCancellation()
                guard key == request else { return }
                prepared = (key.source, drawing)
            }
            let presentation = key.style == .presentation ? try await drawing.makePresentation(in: part) : nil
            let parts = key.style == .partsList ? PartsList.build(from: part) : nil
            let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(presentation: presentation, partsList: parts, figure: key.style == .figure) }
            try Task.checkCancellation()
            guard key == request else { return }
            guard let page = PDFDocument(data: pdf.data), page.pageCount > 0 else {
                throw ShopDrawingError.message("MacCad couldn’t open the generated assembly sheet.")
            }
            failure = nil
            preview = Preview(request: key, pdf: pdf, page: page)
        } catch is CancellationError {
            return
        } catch {
            if key == request { failure = (key, error.localizedDescription) }
        }
    }

    private func selectStyle(_ next: ExplodedAssemblyDrawing.Style) {
        guard style != next else { return }
        if export != nil { stopExport(.drawingChanged) }
        style = next
    }

    private func exportPDF() {
        guard export == nil, document.canShowExplodedDrawing, let current, current.pdf.issues.isEmpty else { return }
        let window = NSApp.keyWindow
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        let suffix = current.request.style == .presentation ? " Presentation.pdf" : " Exploded Assembly.pdf"
        panel.nameFieldStringValue = current.request.source.title.replacingOccurrences(of: "/", with: "-") + suffix
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard window?.isVisible != false, document.canShowExplodedDrawing, request == current.request else {
            feedback = "The assembly changed. Export the refreshed drawing."
            return
        }

        feedback = nil
        let key = current.request, data = current.pdf.data
        let ticket = ShopDrawingExportTicket()
        let task = Task {
            defer { export = nil }
            do {
                try await STEPDestination.write(to: url, beforeReplacement: { try ticket.validate() }) { stagedFile in
                    try Task.checkCancellation()
                    try data.write(to: stagedFile)
                }
                feedback = if request == key { "Exported \(url.path)" }
                    else { "Exported \(key.style.rawValue) revision \(key.source.revision) to \(url.path)" }
            } catch {
                if error is CancellationError || error is ShopDrawingExportTicket.Interruption {
                    switch ticket.reason {
                    case .drawingChanged: feedback = "The assembly or drawing style changed. Export the refreshed drawing."
                    case .canceled: feedback = "PDF export canceled."
                    case .closed, nil: break
                    }
                } else { feedback = error.localizedDescription }
            }
        }
        export = Export(request: key, window: window.map(ObjectIdentifier.init), ticket: ticket, task: task)
    }

    private func stopExport(_ reason: ShopDrawingExportTicket.Interruption) {
        guard let export, !export.isStopping else { return }
        export.ticket.stop(reason)
        export.task.cancel()
        self.export?.isStopping = true
    }
}
