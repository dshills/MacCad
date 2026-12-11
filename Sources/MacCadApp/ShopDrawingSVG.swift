import CoreGraphics
import CoreText
import Foundation

enum ShopDrawingSVG {
    static func encode(_ page: ShopDrawingVectorPage) throws -> Data {
        var writer = Writer(bounds: page.bounds)
        return try writer.encode(page)
    }

    private struct Writer {
        private struct ClipKey: Hashable {
            let path: ObjectIdentifier
            let evenOdd: Bool
        }

        private struct Paint {
            let color: String
            let opacity: String?

            func attributes(for name: String) -> String {
                let suffix = opacity.map { " \(name)-opacity=\"\($0)\"" } ?? ""
                return "\(name)=\"\(color)\"\(suffix)"
            }
        }

        private let bounds: CGRect
        private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)
        private var clipIDs: [ClipKey: String] = [:]
        private var paints: [ObjectIdentifier: Paint] = [:]
        private var fontAttributes: [String: String] = [:]
        private var definitions = ""
        private var body = ""
        private var activeLayer: String?
        private var activeClips: [String] = []
        private var layerCount = 0

        init(bounds: CGRect) { self.bounds = bounds }

        mutating func encode(_ page: ShopDrawingVectorPage) throws -> Data {
            let pointsPerMillimeter = ShopDrawingVectorPage.pointsPerMillimeter
            guard bounds.width > 0, bounds.height > 0, pointsPerMillimeter > 0 else {
                throw ShopDrawingError.message("The drawing has no SVG page size.")
            }
            let width = try number(bounds.width), height = try number(bounds.height)
            let widthMM = try number(bounds.width / pointsPerMillimeter)
            let heightMM = try number(bounds.height / pointsPerMillimeter)
            for item in page.items {
                try Task.checkCancellation()
                let layer = item.layer.rawValue
                if layer != activeLayer {
                    closeLayer()
                    layerCount += 1
                    body += "<g id=\"layer-\(layerCount)\" data-layer=\"\(xml(layer))\">\n"
                    activeLayer = layer
                }
                let ids = try item.clips.map { try clipID($0) }
                setClips(ids)
                body += try element(item.content) + "\n"
            }
            closeLayer()

            let header = """
            <?xml version="1.0" encoding="UTF-8"?>
            <svg xmlns="http://www.w3.org/2000/svg" width="\(widthMM)mm" height="\(heightMM)mm" viewBox="0 0 \(width) \(height)">
            """
            let defs = definitions.isEmpty ? "" : "<defs>\n\(definitions)</defs>\n"
            return Data((header + "\n" + defs + body + "</svg>\n").utf8)
        }

        private mutating func closeLayer() {
            guard activeLayer != nil else { return }
            setClips([])
            body += "</g>\n"
            activeLayer = nil
        }

        private mutating func setClips(_ ids: [String]) {
            let common = zip(activeClips, ids).prefix { $0.0 == $0.1 }.count
            for _ in activeClips.dropFirst(common) { body += "</g>\n" }
            for id in ids.dropFirst(common) { body += "<g clip-path=\"url(#\(id))\">\n" }
            activeClips = ids
        }

        private mutating func clipID(_ clip: ShopDrawingVectorPage.Clip) throws -> String {
            let evenOdd = clip.rule == .evenOdd
            let key = ClipKey(path: ObjectIdentifier(clip.path), evenOdd: evenOdd)
            if let id = clipIDs[key] { return id }
            let id = "clip-\(clipIDs.count + 1)"
            let path = try pathData(clip.path)
            let rule = evenOdd ? "evenodd" : "nonzero"
            definitions += "<clipPath id=\"\(id)\" clipPathUnits=\"userSpaceOnUse\"><path d=\"\(path)\" clip-rule=\"\(rule)\"/></clipPath>\n"
            clipIDs[key] = id
            return id
        }

        private mutating func element(_ content: ShopDrawingVectorPage.Content) throws -> String {
            switch content {
            case .stroke(let path, let stroke):
                let path = try pathData(path)
                let paint = try paint(stroke.color).attributes(for: "stroke")
                let width = try number(stroke.width)
                let join: String = switch stroke.join {
                case .miter: "miter"
                case .round: "round"
                case .bevel: "bevel"
                @unknown default: "miter"
                }
                let cap: String = switch stroke.cap {
                case .butt: "butt"
                case .round: "round"
                case .square: "square"
                @unknown default: "butt"
                }
                let miter = stroke.join == .miter ? " stroke-miterlimit=\"10\"" : ""
                var dash = ""
                if stroke.dash.contains(where: { $0 > 0 }) {
                    let values = try stroke.dash.map(number).joined(separator: " ")
                    dash = " stroke-dasharray=\"\(values)\" stroke-dashoffset=\"\(try number(stroke.phase))\""
                }
                return "<path d=\"\(path)\" fill=\"none\" \(paint) stroke-width=\"\(width)\" stroke-linejoin=\"\(join)\" stroke-linecap=\"\(cap)\"\(miter)\(dash)/>"
            case .fill(let path, let color):
                return "<path d=\"\(try pathData(path))\" \(try paint(color).attributes(for: "fill"))/>"
            case .text(let text):
                let x = try number(text.origin.x - bounds.minX)
                let y = try number(bounds.maxY - text.origin.y)
                let rotation = text.rotation == 0 ? "" : " transform=\"rotate(\(try number(-text.rotation * 180 / .pi)) \(x) \(y))\""
                let font = fontAttributes(for: text.fontName)
                let size = try number(text.fontSize)
                let fill = try paint(text.color).attributes(for: "fill")
                return "<text x=\"\(x)\" y=\"\(y)\" \(font) font-size=\"\(size)\" \(fill) xml:space=\"preserve\"\(rotation)>\(xml(text.value))</text>"
            }
        }

        private mutating func paint(_ color: CGColor) throws -> Paint {
            let key = ObjectIdentifier(color)
            if let result = paints[key] { return result }
            guard let colorSpace, let converted = color.converted(to: colorSpace, intent: .defaultIntent, options: nil),
                  let components = converted.components, components.count == 4, components.allSatisfy(\.isFinite) else {
                throw ShopDrawingError.message("A drawing color could not be represented in SVG.")
            }
            func byte(_ component: CGFloat) -> Int { Int((min(1, max(0, component)) * 255).rounded()) }
            let (red, green, blue) = (byte(components[0]), byte(components[1]), byte(components[2]))
            let alpha = min(1, max(0, components[3]))
            let result = Paint(color: "rgb(\(red),\(green),\(blue))", opacity: alpha < 1 ? try number(alpha) : nil)
            paints[key] = result
            return result
        }

        private mutating func fontAttributes(for postScriptName: String) -> String {
            if let attributes = fontAttributes[postScriptName] { return attributes }
            let font = CTFontCreateWithName(postScriptName as CFString, 12, nil)
            let family = CTFontCopyFamilyName(font) as String
            let traits = CTFontGetSymbolicTraits(font)
            let weight = traits.contains(.traitBold) ? "700" : "400"
            let style = traits.contains(.traitItalic) ? "italic" : "normal"
            let attributes = "font-family=\"\(xml(family)), Helvetica, Arial, sans-serif\" font-weight=\"\(weight)\" font-style=\"\(style)\" data-font-name=\"\(xml(postScriptName))\""
            fontAttributes[postScriptName] = attributes
            return attributes
        }

        private func pathData(_ path: CGPath) throws -> String {
            var data = ""
            var count = 0
            var failure: Error?
            path.applyWithBlock { pointer in
                guard failure == nil else { return }
                if count.isMultiple(of: 4096), Task.isCancelled {
                    failure = CancellationError()
                    return
                }
                let element = pointer.pointee
                let instruction: (String, Int) = switch element.type {
                case .moveToPoint: ("M", 1)
                case .addLineToPoint: ("L", 1)
                case .addQuadCurveToPoint: ("Q", 2)
                case .addCurveToPoint: ("C", 3)
                case .closeSubpath: ("Z", 0)
                @unknown default: ("", 0)
                }
                guard !instruction.0.isEmpty else {
                    failure = ShopDrawingError.message("A drawing path could not be represented in SVG.")
                    return
                }
                do {
                    if count > 0 { data += " " }
                    data += instruction.0
                    for index in 0..<instruction.1 {
                        let point = element.points[index]
                        data += " \(try number(point.x - bounds.minX)) \(try number(bounds.maxY - point.y))"
                    }
                    count += 1
                } catch { failure = error }
            }
            if let failure { throw failure }
            return data
        }

        private func number(_ value: CGFloat) throws -> String {
            guard value.isFinite else { throw ShopDrawingError.message("The SVG drawing contains a nonfinite coordinate or style value.") }
            // Six fractional places in sheet points also keeps published paper dimensions stable in millimeters.
            let rounded = (Double(value) * 1_000_000).rounded() / 1_000_000
            let precise = rounded.isFinite && (rounded != 0 || value == 0) ? rounded : Double(value)
            if let whole = Int(exactly: precise) { return String(whole) }
            return String(precise)
        }

        private func xml(_ value: String) -> String {
            var escaped = ""
            escaped.reserveCapacity(value.utf8.count)
            for scalar in value.unicodeScalars {
                switch scalar.value {
                case 0x26: escaped += "&amp;"
                case 0x3C: escaped += "&lt;"
                case 0x3E: escaped += "&gt;"
                case 0x22: escaped += "&quot;"
                case 0x27: escaped += "&apos;"
                case 0..<0x20 where scalar.value != 0x9 && scalar.value != 0xA && scalar.value != 0xD,
                     0xFFFE, 0xFFFF: escaped += "\u{FFFD}"
                default: escaped.unicodeScalars.append(scalar)
                }
            }
            return escaped
        }
    }
}
