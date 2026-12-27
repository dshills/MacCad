import AppKit
import ImageIO
import MacCadCore
import MacCadSketch
import SwiftUI
import UniformTypeIdentifiers

/// A matched camera makes size and placement directly comparable across trials.
struct StudySheet {
    struct Panel {
        let bodies: [ViewportPNG.Body]
        let label: String
        let dimensions: String
        let measurement: String
        let flagged: Bool
    }

    static func number(_ value: Double) -> String {
        String(format: "%.7g", locale: Locale(identifier: "en_US_POSIX"), value)
    }

    // Suppress sub-picometer residuals on the sheet only. Keep the original
    // measurement for comparisons, MCP responses and small physical moments.
    static func display(_ value: Double, metric: DesignChecks.Metric, tick: Bool = false) -> String {
        switch metric {
        case .centerXMM, .centerYMM, .centerZMM:
            if value != 0 && abs(value) < 1e-10 { return "≈ 0" }
        default: break
        }
        return tick ? String(format: "%.5g", locale: Locale(identifier: "en_US_POSIX"), value) : number(value)
    }

    @MainActor static func withNSGraphics<T>(_ context: CGContext, _ body: () throws -> T) rethrows -> T {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        return try body()
    }

    nonisolated static func makeBitmapContext(width: Int, height: Int, space: CGColorSpace? = nil, bytesPerRow: Int = 0) throws -> CGContext {
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: bytesPerRow,
                                      space: space ?? CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ViewportPNG.Failure.encode
        }
        return context
    }

    nonisolated static func encodePNGData(_ context: CGContext) throws -> Data {
        let data = NSMutableData()
        guard let image = context.makeImage(),
              let dst = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
            throw ViewportPNG.Failure.encode
        }
        CGImageDestinationAddImage(dst, image, nil)
        guard CGImageDestinationFinalize(dst) else { throw ViewportPNG.Failure.encode }
        return data as Data
    }

    @MainActor static func encodePNG(_ context: CGContext) throws -> Data {
        try encodePNGData(context)
    }

    @MainActor static func bodyPhoto(_ bodies: [EvaluatedBody], records: [CADID: BodyRecord], camera: Camera,
                                     fill: Double, error: String) async throws -> CGImage {
        guard let pose = camera.framedForHD(bodies, offsets: [:], section: nil, fill: fill) else { throw MCPFailure(error) }
        return try await ViewportPNG.image(ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, records), camera: pose),
                                           resolution: .viewport)
    }

    static func scopeLabel(from details: MacCadMCP.Object, fallback: String, inspectionLabel: String? = nil,
                           separator: String = "    /    ") -> String {
        var parts = [fallback]
        if details["planId"] != nil { parts = ["PLAN PREVIEW"] }
        if let index = details["index"] as? Int { parts = ["STUDY ROW \(index)"] }
        if let corner = details["cornerIndex"] as? Int { parts.append("CORNER \(corner)") }
        if let inspectionLabel { parts.append(inspectionLabel) }
        return parts.joined(separator: separator)
    }

    nonisolated static func parseDecimal(_ text: String) -> Double? {
        let raw = text.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard let value = Double(raw), value.isFinite else { return nil }
        return value
    }

    @MainActor static func saveFile(name: String, types: [UTType], write: (URL) throws -> Void) -> String? {
        guard let url = MacCadSavePanel.choose(name: name, types: types) else { return nil }
        do { try write(url); return nil } catch { return error.localizedDescription }
    }

    nonisolated static func drawLabel(_ text: String, in rect: CGRect, size: CGFloat, color: NSColor,
                                     weight: NSFont.Weight = .semibold, alignment: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        (text as NSString).draw(in: rect, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    /// Use one camera and renderer across every alternative. Interactive cards
    /// consume the full frames directly without composing and decoding a PNG.
    @MainActor static func renderPhotos(_ panels: [Panel], view: Camera, preset: StudioSettings.Preset,
                                        consume: (Int, Panel, CGImage) -> Void) async throws {
        guard (2...6).contains(panels.count),
              let camera = view.framedForHD(meshes: panels.flatMap(\.bodies).map({ ($0.mesh, $0.offset) }), fill: 0.89) else {
            throw MCPFailure("Choose two to six views with visible geometry.")
        }
        let renderer = try ViewportRenderer()
        for (i, panel) in panels.enumerated() {
            let frame = ViewportPNG.comparisonFrame(panel.bodies, camera: camera, preset: preset)
            let image = try await ViewportPNG.image(frame, resolution: .viewport, renderer: renderer)
            try Task.checkCancellation()
            consume(i, panel, image)
        }
    }

    @MainActor static func render(_ panels: [Panel], view: Camera, preset: StudioSettings.Preset, plot: Plot? = nil) async throws -> Data {
        guard (2...6).contains(panels.count) else { throw MCPFailure("Choose two to six views with visible geometry.") }
        let columns = panels.count == 4 ? 2 : min(panels.count, 3)
        let width = columns == 3 ? 720 : 864
        let photo = width * 9 / 16, height = photo + 100, gutter = 12
        let w = (width + gutter) * columns + gutter
        let h = (height + gutter) * ((panels.count + columns - 1) / columns) + gutter + (plot == nil ? 0 : 400 + gutter)
        let context = try makeBitmapContext(width: w, height: h)
        context.setFillColor(CGColor(gray: 0.035, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .high
        try await renderPhotos(panels, view: view, preset: preset) { i, panel, image in
            let x = gutter + i % columns * (width + gutter)
            let y = h - (1 + i / columns) * (height + gutter)
            context.draw(image, in: CGRect(x: x, y: y + 100, width: width, height: photo))
            caption(panel, in: context, at: CGRect(x: x, y: y, width: width, height: 100))
        }
        plot?.draw(in: context, width: CGFloat(w))
        return try encodePNG(context)
    }

    @MainActor private static func caption(_ panel: Panel, in context: CGContext, at rect: CGRect) {
        withNSGraphics(context) {
            NSColor(srgbRed: 0.068, green: 0.094, blue: 0.13, alpha: 1).setFill()
            rect.fill()
            let accent = panel.flagged ? NSColor(srgbRed: 1, green: 0.71, blue: 0.33, alpha: 1)
                                       : NSColor(srgbRed: 0.41, green: 0.84, blue: 0.86, alpha: 1)
            func line(_ text: String, y: CGFloat, size: CGFloat, color: NSColor, right: Bool = false) {
                drawLabel(text, in: CGRect(x: rect.minX + 24, y: rect.minY + y, width: rect.width - 48, height: size + 10),
                          size: size, color: color, alignment: right ? .right : .left)
            }
            line(panel.label, y: 54, size: 17, color: accent)
            line(panel.measurement, y: 54, size: 18, color: .init(white: 0.86, alpha: 1), right: true)
            line(panel.dimensions, y: 10, size: 25, color: .white)
        }
    }
}

extension DesignChecks.Metric {
    var caption: String { label.name + " · " + label.unit }

    var label: (name: String, unit: String) {
        switch self {
        case .peakDeflectionMM: ("Peak deflection", "mm")
        case .equivalentMPa: ("Peak equivalent stress", "MPa")
        case .runningMarginMM: ("Minimum running margin", "mm")
        case .retainedPreloadN: ("Minimum preload", "N")
        case .peakBearingN: ("Peak bearing load", "N")
        case .outputTorqueNm: ("Minimum torque", "N·m")
        case .lostMotionDegrees: ("Output backlash", "°")
        case .materialCost: ("Material cost", "currency")
        case .volumeMM3: ("Volume", "mm³")
        case .massGrams: ("Mass", "g")
        case .widthMM: ("Width", "mm")
        case .depthMM: ("Depth", "mm")
        case .heightMM: ("Height", "mm")
        case .gapMM: ("Gap", "mm")
        case .centerXMM: ("Center X", "mm")
        case .centerYMM: ("Center Y", "mm")
        case .centerZMM: ("Center Z", "mm")
        case .inertiaXXKgM2: ("Ixx", "kg·m²")
        case .inertiaYYKgM2: ("Iyy", "kg·m²")
        case .inertiaZZKgM2: ("Izz", "kg·m²")
        }
    }
}

extension StudySheet {
    /// Plot only measured, feasible alternatives. Discrete samples do not
    /// establish which designs, if any, exist between two points.
    struct Plot {
        struct Point {
            let index: Int
            let x, y: Double
            let frontier: Bool
        }
        let xLabel, yLabel: String
        let xMetric, yMetric: DesignChecks.Metric
        let points: [Point]
        let selected: [Int]

        private struct Scale {
            let low, high: Double

            init(_ values: [Double]) {
                low = values.min() ?? 0
                high = values.max() ?? 0
            }

            func fraction(_ value: Double) -> Double {
                guard high > low else { return 0.5 }
                if (high - low).isFinite { return (value - low) / (high - low) }
                return (value / 2 - low / 2) / (high / 2 - low / 2)
            }

            func ticks(for metric: DesignChecks.Metric) -> [(Double, String)] {
                if high == low { return [(0.5, StudySheet.display(low, metric: metric))] }
                return (0...4).map { i in
                    let f = Double(i) / 4
                    let value = (1 - f) * low + f * high
                    return (f, StudySheet.display(value, metric: metric, tick: true))
                }
            }
        }

        @MainActor func draw(in context: CGContext, width: CGFloat) {
            StudySheet.withNSGraphics(context) {
            let teal = NSColor(srgbRed: 0.41, green: 0.84, blue: 0.86, alpha: 1)
            let muted = NSColor(srgbRed: 0.62, green: 0.70, blue: 0.79, alpha: 1)
            func label(_ text: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ color: NSColor, align: CGFloat = 0) {
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold), .foregroundColor: color
                ]
                let w = (text as NSString).size(withAttributes: attributes).width
                (text as NSString).draw(at: CGPoint(x: x - w * align, y: y), withAttributes: attributes)
            }
            NSColor(srgbRed: 0.068, green: 0.094, blue: 0.13, alpha: 1).setFill()
            CGRect(x: 12, y: 12, width: width - 24, height: 400).fill()
            label("DESIGN STUDY     /     TRADEOFFS", 40, 354, 19, teal)
            guard !points.isEmpty else {
                label("No rows met all requirements", 40, 284, 28, .white)
                return
            }
            let count = points.filter(\.frontier).count
            label("\(count) of \(points.count) feasible designs on the frontier", 40, 300, 26, .white)
            label("X    " + xLabel, 40, 246, 20, muted)
            label("Y    " + yLabel, 40, 210, 20, muted)
            let chart = CGRect(x: 796, y: 82, width: width - 920, height: 237)
            let xAxis = Scale(points.map(\.x)), yAxis = Scale(points.map(\.y))
            context.setStrokeColor(muted.withAlphaComponent(0.24).cgColor)
            context.setLineWidth(1)
            for (f, title) in xAxis.ticks(for: xMetric) {
                let x = chart.minX + f * chart.width
                context.move(to: CGPoint(x: x, y: chart.minY))
                context.addLine(to: CGPoint(x: x, y: chart.maxY))
                label(title, x, 36, 18, muted, align: 0.5)
            }
            for (f, title) in yAxis.ticks(for: yMetric) {
                let y = chart.minY + f * chart.height
                context.move(to: CGPoint(x: chart.minX, y: y))
                context.addLine(to: CGPoint(x: chart.maxX, y: y))
                label(title, chart.minX - 28, y - 10, 18, muted, align: 1)
            }
            context.strokePath()
            label("◆  Frontier", chart.minX, 354, 18, teal)
            label("●  Dominated", chart.minX + 165, 354, 18, muted)
            label("◯  Shown above", chart.minX + 350, 354, 18, .white)
            for point in points {
                let x = chart.minX + xAxis.fraction(point.x) * chart.width
                let y = chart.minY + yAxis.fraction(point.y) * chart.height
                if point.frontier {
                    context.setFillColor(teal.cgColor)
                    context.move(to: CGPoint(x: x - 11, y: y))
                    context.addLine(to: CGPoint(x: x, y: y + 11))
                    context.addLine(to: CGPoint(x: x + 11, y: y))
                    context.addLine(to: CGPoint(x: x, y: y - 11))
                    context.fillPath()
                } else {
                    context.setFillColor(muted.cgColor)
                    context.fillEllipse(in: CGRect(x: x - 7, y: y - 7, width: 14, height: 14))
                }
                if selected.contains(point.index) {
                    context.setStrokeColor(NSColor.white.cgColor)
                    context.setLineWidth(2)
                    context.strokeEllipse(in: CGRect(x: x - 17, y: y - 17, width: 34, height: 34))
                }
            }
            for (i, index) in selected.enumerated() {
                let y = CGFloat(152 - 36 * i)
                label("ROW \(index)", 40, y, 18, .white)
                if let point = points.first(where: { $0.index == index }) {
                    label("X   " + StudySheet.display(point.x, metric: xMetric), 155, y, 18, muted)
                    label("Y   " + StudySheet.display(point.y, metric: yMetric), 394, y, 18, muted)
                } else { label("Excluded by constraints", 155, y, 18, muted) }
            }
            }
        }
    }
}

extension StudySheet {
    /// Keep model strings outside markup and executable code. The offline
    /// template reads UTF-8 JSON and inserts labels only as text nodes.
    @MainActor static func explorer(_ panels: [Panel], entries: [MacCadMCP.Object],
                                    summary: MacCadMCP.Object, view: Camera, preset: StudioSettings.Preset) async throws -> Data {
        var payload = summary
        payload["captions"] = Dictionary(uniqueKeysWithValues: DesignChecks.Metric.allCases.map { ($0.rawValue, ["name": $0.label.name, "unit": $0.label.unit]) })
        return try await offlineReport("StudyExplorer", frames: panels.map(\.bodies), entries: entries,
                                      summary: payload, view: view, preset: preset)
    }

    @MainActor static func offlineReport(_ resource: String, frames: [[ViewportPNG.Body]], entries: [MacCadMCP.Object],
                                         summary: MacCadMCP.Object, view: Camera, preset: StudioSettings.Preset) async throws -> Data {
        guard frames.count == entries.count,
              let template = Bundle.main.url(forResource: resource, withExtension: "html"),
              let camera = view.framedForHD(meshes: frames.flatMap { $0 }.map({ ($0.mesh, $0.offset) }), fill: 0.89) else {
            throw MCPFailure("The report template and visible geometry are required for export.")
        }
        let renderer = try ViewportRenderer()
        var payload = summary, images = entries
        for (i, bodies) in frames.enumerated() {
            try Task.checkCancellation()
            let frame = ViewportPNG.comparisonFrame(bodies, camera: camera, preset: preset)
            let image = try await ViewportPNG.image(frame, resolution: .viewport, renderer: renderer)
            guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.94]) else {
                throw ViewportPNG.Failure.encode
            }
            images[i]["jpeg"] = jpeg.base64EncodedString()
        }
        payload["panels"] = images
        let encoded = try JSONSerialization.data(withJSONObject: payload, options: [.withoutEscapingSlashes]).base64EncodedString()
        let html = try String(contentsOf: template, encoding: .utf8)
            .replacingOccurrences(of: "__NONCE__", with: UUID().uuidString)
            .replacingOccurrences(of: "__STUDY_DATA__", with: encoded)
        return Data(html.utf8)
    }
}

extension GraphicsContext {
    func strokeLine(_ a: CGPoint, _ b: CGPoint, color: Color, width: CGFloat = 1,
                    dash: [CGFloat] = [], lineCap: CGLineCap = .butt) {
        var path = Path(); path.move(to: a); path.addLine(to: b)
        stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: lineCap, dash: dash))
    }

    func drawGrid(in size: CGSize, step: CGFloat, color: Color, width: CGFloat = 0.7) {
        var grid = Path()
        for x in stride(from: 0, to: size.width, by: step) { grid.move(to: .init(x: x, y: 0)); grid.addLine(to: .init(x: x, y: size.height)) }
        for y in stride(from: 0, to: size.height, by: step) { grid.move(to: .init(x: 0, y: y)); grid.addLine(to: .init(x: size.width, y: y)) }
        stroke(grid, with: .color(color), lineWidth: width)
    }
}

extension Path {
    static func circle(center: CGPoint, radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: 2 * radius, height: 2 * radius))
    }

    static func polyline(_ points: [CGPoint], closed: Bool = false) -> Path {
        var path = Path(); path.addLines(points); if closed { path.closeSubpath() }; return path
    }
}

extension View {
    func errorAlert(_ title: String, message: Binding<String?>) -> some View {
        alert(title, isPresented: .isPresent(message)) { Button("OK") { message.wrappedValue = nil } } message: { Text(message.wrappedValue ?? "") }
    }
}

struct AxisSegmentPicker: View {
    let title: String
    @Binding var selection: Int
    var body: some View {
        Picker(title, selection: $selection) { Text("X").tag(0); Text("Y").tag(1); Text("Z").tag(2) }.pickerStyle(.segmented)
    }
}

struct DecimalTextField: View {
    let title: String
    @Binding var value: Double
    var decimals = 6
    var width: CGFloat? = nil
    var body: some View {
        TextField(title, value: $value, format: .number.precision(.fractionLength(0...decimals)))
            .multilineTextAlignment(.trailing).frame(width: width)
    }
}

extension MacCadMCP {
    static func withInspectionContext(_ base: Object = [:], extra: Object = [:]) -> Object {
        var fields = base
        let context: Object = ["revision": integer, "planId": string, "studyID": string, "index": integer,
                               "cornerIndex": integer, "configurationID": string, "variation": variationSchema]
        fields.merge(context) { old, _ in old }
        fields.merge(extra) { _, new in new }
        return fields
    }
}
