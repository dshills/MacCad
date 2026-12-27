import CryptoKit
import MacCadCore
import MacCadSketch
import PDFKit
import Vision
import simd

/// MOD-168. Only semantic references are automatic. A closer number is never
/// evidence for choosing a different feature, especially after a failed check.
enum DrawingVerification {
    struct Callout: Identifiable, Sendable {
        let id: Int, page: Int, bounds: CGRect, text: String, ocr: Bool
        let nominal: Double, low: Double?, high: Double?, count: Int
        let diameter: Bool, inferred: String?
    }

    struct Source: Sendable {
        let url: URL, data: Data, digest: String, pages: Int, rows: [Callout]
        let blankPages: [Int]
        func validateDestination(_ target: URL) throws {
            guard target.pathExtension.lowercased() == "pdf",
                  target.resolvingSymlinksInPath().standardizedFileURL.path.caseInsensitiveCompare(
                    url.resolvingSymlinksInPath().standardizedFileURL.path) != .orderedSame else {
                throw MCPFailure("Save the verification report to a different PDF.")
            }
        }
    }

    private static let dimension = try! NSRegularExpression(pattern:
        #"(?i)^\s*(?:(X|Y|Z|WIDTH|HEIGHT|DEPTH|THICKNESS|CENTER|CENTRE)\s*[:=]?\s*)?(?:(\d{1,3})\s*[x×]\s*)?(Ø|⌀|∅|DIA\.?)?\s*(\d{1,7}(?:\.\d{1,7})?|\.\d{1,7})\s*(?:(?:±|\+\s*/\s*-)\s*(\d*\.?\d+)|\+\s*(\d*\.?\d+)\s*/?\s*-\s*(\d*\.?\d+))?\s*(mm|in|inches|\x22)?\s*$"#)

    static func parse(_ line: String, id: Int = 1, page: Int = 1, bounds: CGRect = .zero, ocr: Bool = false) -> Callout? {
        guard line.utf8.count <= 150 else { return nil }
        // Some scans turn ± into a single + or an unrelated symbol. Preserve
        // the original reading and require a manual tolerance in that case.
        var token = line.replacingOccurrences(of: "−", with: "-")
        if ocr, let suffix = token.range(of: #"\s[+#₴]\s*0\.\d+\s*$"#, options: .regularExpression) {
            token.removeSubrange(suffix)
        }
        let string = token as NSString
        guard let match = dimension.firstMatch(in: string as String, range: NSRange(location: 0, length: string.length)) else { return nil }
        func value(_ index: Int) -> String {
            let range = match.range(at: index)
            return range.location == NSNotFound ? "" : string.substring(with: range).uppercased()
        }
        let name = value(1), count = Int(value(2)) ?? 1, diameter = !value(3).isEmpty
        let scale = ["", "MM"].contains(value(8)) ? 1.0 : 25.4
        guard let amount = Double(value(4)), amount > 0, count > 0, count == 1 || diameter else { return nil }
        let nominal = scale * amount
        let symmetric = Double(value(5))
        let low = (symmetric ?? Double(value(7))).map { nominal - scale * $0 }
        let high = (symmetric ?? Double(value(6))).map { nominal + scale * $0 }
        let automatic: String?
        if ocr { automatic = nil }
        else if !diameter && ["X", "Y", "Z"].contains(name) { automatic = name.lowercased() }
        else if diameter && ["CENTER", "CENTRE"].contains(name) && count == 1 { automatic = "centerZ" }
        else if diameter && name.isEmpty && count > 1 { automatic = "patternZ" }
        else { automatic = nil }
        return Callout(id: id, page: page, bounds: bounds, text: line, ocr: ocr,
                       nominal: nominal, low: low, high: high, count: count, diameter: diameter, inferred: automatic)
    }

    @concurrent static func read(_ url: URL, scan: Bool = false) async throws -> Source {
        let data: Data
        do { data = try MacPolySession.read(url, limit: 32 * 1024 * 1024) }
        catch { throw MCPFailure("Choose a readable, regular PDF file up to 32 MiB.") }
        guard let pdf = PDFDocument(data: data), !pdf.isLocked, pdf.allowsCopying, (1...24).contains(pdf.pageCount) else {
            throw MCPFailure("Choose an unlocked PDF with text extraction permitted and 1–24 pages.")
        }
        var rows = [Callout](), empty = [Int]()
        for i in 0..<pdf.pageCount {
            try Task.checkCancellation()
            guard let page = pdf.page(at: i), page.numberOfCharacters <= 100_000 else {
                throw MCPFailure("A page is unreadable or exceeds 100,000 characters.")
            }
            let start = rows.count
            func collect(_ text: String, _ box: CGRect, _ scanned: Bool) throws {
                guard let item = parse(text.trimmingCharacters(in: .whitespacesAndNewlines),
                                       id: rows.count + 1, page: i + 1, bounds: box, ocr: scanned) else { return }
                guard rows.count < 256 else { throw MCPFailure("Split the drawing into sets of at most 256 callouts.") }
                rows.append(item)
            }
            if scan {
                try recognize(page) { try collect($0, $1, true) }
            } else if page.numberOfCharacters > 0 {
                let selection = page.selection(for: NSRange(location: 0, length: page.numberOfCharacters))
                for line in selection?.selectionsByLine() ?? [] {
                    if let text = line.string { try collect(text, line.bounds(for: page), false) }
                }
            }
            if rows.count == start { empty.append(i + 1) }
        }
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return Source(url: url, data: data, digest: digest, pages: pdf.pageCount, rows: rows, blankPages: empty)
    }

    private static func recognize(_ page: PDFPage, collect: (String, CGRect) throws -> Void) throws {
        guard let ref = page.pageRef else { throw MCPFailure("Cannot rasterize the PDF.") }
        let rect = page.bounds(for: .cropBox)
        guard rect.width > 0, rect.height > 0, max(rect.width, rect.height) < 50_000 else {
            throw MCPFailure("The drawing has an invalid paper size.")
        }
        let scale = 3000 / max(rect.width, rect.height)
        let pixels = CGRect(x: 0, y: 0, width: ceil(rect.width * scale), height: ceil(rect.height * scale))
        guard let c = CGContext(data: nil, width: Int(pixels.width), height: Int(pixels.height),
                                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                bitmapInfo: CGImageAlphaInfo.none.rawValue) else { throw MCPFailure("Cannot read the scan.") }
        c.setFillColor(gray: 1, alpha: 1)
        c.fill(pixels)
        let transform = ref.getDrawingTransform(.cropBox, rect: pixels, rotate: 0, preserveAspectRatio: true)
        c.concatenate(transform)
        c.drawPDFPage(ref)
        guard let image = c.makeImage() else { throw MCPFailure("Cannot render the scan.") }
        // At full-page scale Vision often detects only the title. Use overlapping
        // tiles, rejecting cropped strings and duplicate detections at the seams.
        func starts(_ size: Int) -> [Int] {
            let last = max(0, size - 1000)
            let count = max(1, (last + 749) / 750)
            return last == 0 ? [0] : (0...count).map { last * $0 / count }
        }
        var seen = [CGRect]()
        for y in starts(image.height) {
            for x in starts(image.width) {
                try Task.checkCancellation()
                let crop = CGRect(x: x, y: y, width: 1000, height: 1000).intersection(pixels)
                guard let tile = image.cropping(to: crop) else { throw MCPFailure("Cannot read a drawing tile.") }
                let request = VNRecognizeTextRequest()
                request.usesLanguageCorrection = false
                request.recognitionLevel = .accurate
                request.minimumTextHeight = 0.003
                do { try VNImageRequestHandler(cgImage: tile, options: [:]).perform([request]) }
                catch { throw MCPFailure("Local text recognition failed. Try a PDF with selectable text and turn off Scan with OCR.") }
                for result in request.results ?? [] {
                    let r = VNImageRectForNormalizedRect(result.boundingBox, tile.width, tile.height)
                    guard r.minX > 4, r.minY > 4, r.maxX < crop.width - 4, r.maxY < crop.height - 4,
                          let text = result.topCandidates(1).first?.string, parse(text, ocr: true) != nil else { continue }
                    let box = r.offsetBy(dx: crop.minX, dy: pixels.height - crop.maxY)
                    let center = CGPoint(x: box.midX, y: box.midY)
                    guard !seen.contains(where: { $0.contains(center) }) else { continue }
                    seen.append(box)
                    try collect(text, box.applying(transform.inverted()))
                }
            }
        }
    }

    struct Measurement: Identifiable, Encodable, Sendable {
        let id: String, label: String, valuesMM: [Double]
        var diameter: Bool { id != "x" && id != "y" && id != "z" }
        func compatible(_ row: Callout) -> Bool {
            valuesMM.count == row.count && (!row.diameter || diameter)
        }
    }

    /// Only collapse opposite, coaxial rims at the same position and diameter.
    /// Count the actual off-center locations, even if one diameter is wrong.
    static func measurements(_ body: EvaluatedBody) -> [Measurement] {
        let p = body.scene.properties, span = p.maximum - p.minimum
        let center = (p.maximum + p.minimum) / 2
        var result: [Measurement] = ["x", "y", "z"].enumerated().map {
            Measurement(id: $1, label: $1.uppercased() + " overall", valuesMM: [span[$0]])
        }
        let rims = PrecisionInspection.Catalog.completeRims(body.scene.mesh)
        struct Station: Hashable {
            let x, y: Double
            init(_ relative: SIMD3<Double>) {
                x = (relative.x * 1e5).rounded()
                y = (relative.y * 1e5).rounded()
            }
        }
        var stations = [Station: Set<Double>]()
        for r in rims where abs(r.direction.z) > 0.99999999 {
            if let d = r.diameterMM { stations[Station(r.centerMM - center), default: []].insert(d) }
        }
        let zero = Station(.zero)
        if let axis = stations.removeValue(forKey: zero), axis.count == 1 {
            result.append(.init(id: "centerZ", label: "Center Ø · XY", valuesMM: Array(axis)))
        }
        if stations.count > 1, stations.count <= 999, stations.values.allSatisfy({ $0.count == 1 }) {
            result.append(.init(id: "patternZ", label: "Off-center Ø · XY × \(stations.count)",
                                valuesMM: stations.values.flatMap { $0 }.sorted()))
        }
        for rim in rims.prefix(512) {
            if let d = rim.diameterMM {
                result.append(.init(id: "rim-\(rim.ordinal)", label: rim.label, valuesMM: [d]))
            }
        }
        return result
    }

    struct Binding: Codable, Sendable {
        let row: Int
        let measurement: String
        var toleranceMM: Double? = nil
    }

    enum Outcome: String, Sendable { case pass, mismatch, unchecked }
    struct Check: Identifiable, Sendable {
        let row: Callout, target: Measurement?, low: Double?, high: Double?, manual: Bool
        var id: Int { row.id }
        var worst: Double? {
            // Prefer a failing value even if the allowed deviations are asymmetric.
            let mid = ((low ?? row.nominal) + (high ?? row.nominal)) / 2
            return target?.valuesMM.max { abs($0 - mid) < abs($1 - mid) }
        }
        var status: Outcome {
            guard let worst, let low, let high else { return .unchecked }
            return worst < low - 1e-7 || worst > high + 1e-7 ? .mismatch : .pass
        }
        var reason: String {
            if target == nil { return row.ocr ? "Confirm the scan and assign a measurement" : "Assign a measurement" }
            if low == nil || high == nil { return "Missing tolerance" }
            return status == .pass ? "Inside limits" : "Outside limits"
        }
    }

    static func compare(_ source: Source, to measurements: [Measurement], bindings: [Binding]) throws -> [Check] {
        let lookup = Dictionary(uniqueKeysWithValues: measurements.map { ($0.id, $0) })
        var overrides = [Int: Binding]()
        for binding in bindings {
            guard binding.row > 0, source.rows.indices.contains(binding.row - 1), overrides[binding.row] == nil else {
                throw MCPFailure("Use a distinct row number from this drawing for each assignment.")
            }
            let row = source.rows[binding.row - 1]
            guard binding.measurement == "none" || lookup[binding.measurement]?.compatible(row) == true else {
                throw MCPFailure("Choose a compatible measurement for row \(binding.row).")
            }
            if let tolerance = binding.toleranceMM {
                guard row.low == nil, tolerance.isFinite, (0...1000).contains(tolerance) else {
                    throw MCPFailure("Only supply a missing tolerance, from 0 to 1,000 mm.")
                }
            }
            overrides[binding.row] = binding
        }
        return source.rows.map { row in
            let binding = overrides[row.id]
            let target = (binding?.measurement ?? row.inferred).flatMap { lookup[$0] }
            let low = row.low ?? binding?.toleranceMM.map { row.nominal - $0 }
            let high = row.high ?? binding?.toleranceMM.map { row.nominal + $0 }
            return Check(row: row, target: target?.compatible(row) == true ? target : nil, low: low, high: high,
                         manual: binding != nil)
        }
    }
}

extension DrawingVerification {
    static func mm(_ n: Double) -> String {
        n.formatted(.number.locale(Locale(identifier: "en_US_POSIX")).grouping(.never).precision(.fractionLength(0...8)))
    }

    static func report(_ source: Source, body: String, revision: UInt64, checks: [Check]) throws -> Data {
        typealias PDF = DrawingPDFPainter
        let teal = CGColor(red: 0.03, green: 0.40, blue: 0.39, alpha: 1)
        let rust = CGColor(red: 0.70, green: 0.20, blue: 0.08, alpha: 1)
        let pages = max(1, (checks.count + 12) / 13)
        let (bytes, _) = try PDF.makePDF(size: CGSize(width: 595, height: 842), title: "Drawing verification",
                                          errorMessage: "Cannot create the report.") { c, _ in
            func text(_ line: String, _ x: Double, _ y: Double, _ width: Double, _ size: Double = 10,
                      _ color: CGColor = PDF.ink, _ bold: Bool = false) {
                PDF.drawText(line, x: x, y: y, in: c, size: size, bold: bold, color: color, maxWidth: width, truncate: true)
            }
            for index in 0..<pages {
                try PDF.page(c) {
                    text("MACCAD    /    DRAWING VERIFICATION      •      mm", 36, 795, 432, 11, teal, true)
                    text("\(index + 1)   /   \(pages)", 490, 795, 72, 11)
                    text(body, 36, 764, 520, 20, PDF.ink, true)
                    text("Model rev \(revision)    /    " + source.url.lastPathComponent, 36, 743, 520)
                    text("SOURCE   /   TARGET", 36, 708, 214, 9, teal, true)
                    text("LIMITS", 263, 708, 115, 9, teal, true)
                    text("MODEL¹", 393, 708, 78, 9, teal, true)
                    text("RESULT", 474, 708, 84, 9, teal, true)
                    for (i, check) in checks.dropFirst(index * 13).prefix(13).enumerated() {
                        let y = 680 - Double(i) * 45
                        let row = check.row
                        PDF.fill(CGRect(x: 36, y: y + 16, width: 523, height: 0.6), in: c, color: teal)
                        text("#\(row.id)  p\(row.page)   " + row.text, 36, y, 221, 10, PDF.ink, true)
                        text(check.target?.label ?? "Unassigned", 36, y-15, 221, 9)
                        if let low = check.low, let high = check.high {
                            text(mm(low) + " – " + mm(high), 263, y, 122)
                        }
                        text(check.worst.map(mm) ?? "—", 393, y, 76)
                        text(check.status.rawValue.uppercased(), 474, y, 85, 10,
                             check.status == .pass ? teal : rust, true)
                        let method = (row.ocr ? "OCR · " : "") + (check.manual ? "Manual" : "Auto")
                        let added = row.low == nil && check.low != nil ? " · supplied tolerance" : ""
                        text("\(method)\(added)   /   \(check.reason)", 263, y-15, 295, 9)
                    }
                    let empty = source.blankPages.map(String.init).joined(separator: ", ")
                    if !empty.isEmpty { text("No dimensions extracted on pages " + empty, 36, 98, 524, 9, rust, true) }
                    text("¹ Worst value in each group. Model comparison only. Review all omitted and unassigned callouts.", 36, 78, 524, 9)
                    text("Source SHA-256   " + source.digest, 36, 56, 524, 8)
                }
            }
        }
        return bytes
    }
}
