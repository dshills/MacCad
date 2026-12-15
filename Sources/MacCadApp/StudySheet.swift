import AppKit
import MacCadCore
import MacCadSketch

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

    @MainActor static func render(_ panels: [Panel], view: Camera, preset: StudioSettings.Preset) async throws -> Data {
        guard (2...4).contains(panels.count),
              let camera = view.framedForHD(meshes: panels.flatMap(\.bodies).map(\.mesh), fill: 0.89) else {
            throw MCPFailure("Choose two to four views with visible geometry.")
        }
        let columns = panels.count == 4 ? 2 : panels.count
        let width = columns == 3 ? 720 : 864
        let photo = width * 9 / 16, height = photo + 100, gutter = 12
        let w = (width + gutter) * columns + gutter
        let h = (height + gutter) * (panels.count / columns) + gutter
        guard let context = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw ViewportPNG.Failure.encode
        }
        context.setFillColor(CGColor(gray: 0.035, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
        context.interpolationQuality = .high
        for (i, panel) in panels.enumerated() {
            let frame = ViewportPNG.comparisonFrame(panel.bodies, camera: camera, preset: preset)
            let image = try await ViewportPNG.image(frame, resolution: .viewport)
            try Task.checkCancellation()
            let x = gutter + i % columns * (width + gutter)
            let y = h - (1 + i / columns) * (height + gutter)
            context.draw(image, in: CGRect(x: x, y: y + 100, width: width, height: photo))
            caption(panel, in: context, at: CGRect(x: x, y: y, width: width, height: 100))
        }
        guard let image = context.makeImage(),
              let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ViewportPNG.Failure.encode
        }
        return data
    }

    @MainActor private static func caption(_ panel: Panel, in context: CGContext, at rect: CGRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        NSColor(srgbRed: 0.068, green: 0.094, blue: 0.13, alpha: 1).setFill()
        rect.fill()
        let accent = panel.flagged ? NSColor(srgbRed: 1, green: 0.71, blue: 0.33, alpha: 1)
                                   : NSColor(srgbRed: 0.41, green: 0.84, blue: 0.86, alpha: 1)
        func line(_ text: String, y: CGFloat, size: CGFloat, color: NSColor, right: Bool = false) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = right ? .right : .left
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: .semibold)
            let box = CGRect(x: rect.minX + 24, y: rect.minY + y, width: rect.width - 48, height: size + 10)
            (text as NSString).draw(in: box, withAttributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }
        line(panel.label, y: 54, size: 17, color: accent)
        line(panel.measurement, y: 54, size: 18, color: .init(white: 0.86, alpha: 1), right: true)
        line(panel.dimensions, y: 10, size: 25, color: .white)
    }
}

extension DesignChecks.Metric {
    var caption: String {
        switch self {
        case .volumeMM3: "Volume · mm³"
        case .massGrams: "Mass · g"
        case .widthMM: "Width · mm"
        case .depthMM: "Depth · mm"
        case .heightMM: "Height · mm"
        case .gapMM: "Gap · mm"
        case .centerXMM: "Center X · mm"
        case .centerYMM: "Center Y · mm"
        case .centerZMM: "Center Z · mm"
        case .inertiaXXKgM2: "Ixx · kg·m²"
        case .inertiaYYKgM2: "Iyy · kg·m²"
        case .inertiaZZKgM2: "Izz · kg·m²"
        }
    }
}
