import MacCadCore
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// A first-article check of projected centers and visible entries. The template
/// carries the datum and the original nominal dimensions with every reading.
struct ShopHoleInspection {
    typealias Issue = ShopDrawingError
    enum Outcome: String, Encodable { case within, outside, pending }
    struct Row: Encodable {
        let tag: String
        let xMM, yMM, entryMM: Double
        let measuredXMM, measuredYMM, measuredEntryMM: Double?
        let alignedXMM, alignedYMM: Double?
        let reference: Bool
        var x: Double? { alignedXMM ?? measuredXMM }
        var y: Double? { alignedYMM ?? measuredYMM }
        let positionLimitMM, entryMinimumMM, entryMaximumMM: Double?
        let positionErrorMM: Double?
        let position, entry, outcome: Outcome
    }

    struct Fixture: Equatable {
        let origin, direction: String
    }

    struct Alignment: Encodable {
        let origin, direction: String
        let rotationDegrees, translationXMM, translationYMM: Double
        let nominalSpacingMM, measuredSpacingMM, spacingErrorMM: Double
    }

    struct Report {
        let rows: [Row]
        let alignment: Alignment?
    }

    private struct Reading {
        let x, y, entry, limit, low, high: Double?
    }

    let sheet: ShopDrawingSheet
    let table: ShopHoleTable

    // No open-ended text fields. Labels are controlled by the drawing system.
    static let header = "Tag,X_mm,Y_mm,Entry_mm,Measured_X_mm,Measured_Y_mm,Measured_entry_mm,Position_limit_dia_mm,Entry_min_mm,Entry_max_mm,View,Datum,Revision,Document_ID,Body_ID"
    static let byteLimit = 4 * 1024 * 1024

    private var context: [String] {
        [table.view.title, table.datumTitle, String(sheet.revision), sheet.source.documentID.description, sheet.source.bodyID.description]
    }

    var template: String {
        func n(_ v: Double) -> String { String(format: "%.9f", abs(v) < 5e-10 ? 0 : v) }
        let lines = table.rows.map { item in
            let nominal = [item.tag, n(item.xMM), n(item.yMM), n(item.entryMM)]
            return (nominal + Array(repeating: "", count: 6) + context).joined(separator: ",")
        }
        return ([Self.header] + lines).joined(separator: "\r\n") + "\r\n"
    }

    func inspect(_ csv: String, fixture: Fixture? = nil) throws -> Report {
        guard csv.utf8.count <= Self.byteLimit else { throw Issue.message("Use an inspection CSV up to 4 MB.") }
        // Support spreadsheets that quote numeric fields or emit a UTF-8 BOM.
        // No permitted field contains a comma, newline or embedded quote.
        func fields(_ line: Substring) throws -> [String] {
            guard line.utf8.count < 4096 else { throw Issue.message("The inspection CSV contains an oversized row.") }
            return try line.split(separator: ",", omittingEmptySubsequences: false).map {
                var s = $0.trimmingCharacters(in: .whitespaces)
                if s.count >= 2, s.first == "\"", s.last == "\"" { s = String(s.dropFirst().dropLast()) }
                guard !s.contains("\"") else { throw Issue.message("Use plain CSV fields without embedded quotes.") }
                return s
            }
        }
        let source = csv.first == "\u{feff}" ? csv.dropFirst() : csv[...]
        let lines = source.split(whereSeparator: \.isNewline)
        guard let first = lines.first, try fields(first).joined(separator: ",") == Self.header else {
            throw Issue.message("Use a MacCad inspection template with its original column headers and comma separators.")
        }
        let byTag = Dictionary(uniqueKeysWithValues: table.rows.map { ($0.tag, $0) })
        var checks: [String: Reading] = [:]
        for (index, line) in lines.dropFirst().enumerated() {
            let f = try fields(line)
            guard f.count == 15, let item = byTag[f[0]], checks[f[0]] == nil else {
                throw Issue.message("Check the column count and unique hole tag on row \(index + 2).")
            }
            let tag = item.tag
            func value(_ i: Int) throws -> Double? {
                if f[i].isEmpty { return nil }
                guard let v = Double(f[i]), v.isFinite, abs(v) <= 1e8,
                      f[i].allSatisfy({ "0123456789.+-eE".contains($0) }) else {
                    throw Issue.message("\(tag) needs a finite decimal in column \(i + 1). Use a period as decimal separator.")
                }
                return v
            }
            // Spreadsheets can round nominals to about ten significant digits.
            func matches(_ value: Double, _ nominal: Double) -> Bool { abs(value - nominal) <= max(1e-6, abs(nominal) * 1e-9) }
            guard Array(f.suffix(5)) == context, let x = try value(1), let y = try value(2), let diameter = try value(3),
                  matches(x, item.xMM), matches(y, item.yMM), matches(diameter, item.entryMM) else {
                throw Issue.message("\(tag) does not match this document, revision, datum or nominal geometry. Export a fresh template.")
            }
            let mx = try value(4), my = try value(5), measured = try value(6)
            let limit = try value(7), low = try value(8), high = try value(9)
            guard (mx == nil) == (my == nil), (low == nil) == (high == nil) else {
                throw Issue.message("\(tag) needs both center coordinates or neither, and both entry limits or neither.")
            }
            guard (limit ?? 0) >= 0, (measured ?? 1) > 0, (low ?? 1) > 0, (high ?? 1) >= (low ?? 1) else {
                throw Issue.message("\(tag) needs positive entry sizes in increasing order and a nonnegative position tolerance.")
            }
            checks[tag] = Reading(x: mx, y: my, entry: measured, limit: limit, low: low, high: high)
        }

        var alignment: Alignment?
        var origin = SIMD2<Double>.zero, target = SIMD2<Double>.zero
        var cosine = 1.0, sine = 0.0
        if let fixture {
            guard fixture.origin != fixture.direction,
                  let a = byTag[fixture.origin], let b = byTag[fixture.direction],
                  let ax = checks[a.tag]?.x, let ay = checks[a.tag]?.y,
                  let bx = checks[b.tag]?.x, let by = checks[b.tag]?.y else {
                throw Issue.message("Choose two different hole tags with measured X and Y coordinates.")
            }
            origin = SIMD2(ax, ay)
            target = SIMD2(a.xMM, a.yMM)
            let u = SIMD2(bx, by) - origin, v = SIMD2(b.xMM, b.yMM) - target
            let actual = hypot(u.x, u.y), nominal = hypot(v.x, v.y)
            guard actual > 1e-6, nominal > 1e-6 else {
                throw Issue.message("The alignment needs two separated centers in the fixture and on the drawing.")
            }
            // Apply one proper rotation. Preserve the observed baseline error.
            cosine = (u.x * v.x + u.y * v.y) / (actual * nominal)
            sine = (u.x * v.y - u.y * v.x) / (actual * nominal)
            alignment = Alignment(origin: a.tag, direction: b.tag, rotationDegrees: atan2(sine, cosine) * 180 / .pi,
                                  translationXMM: target.x - cosine * ax + sine * ay,
                                  translationYMM: target.y - sine * ax - cosine * ay,
                                  nominalSpacingMM: nominal, measuredSpacingMM: actual, spacingErrorMM: actual - nominal)
        }
        let rows = try table.rows.map { item -> Row in
            let tag = item.tag
            guard let reading = checks[tag] else {
                throw Issue.message("Missing \(tag). Keep every tag and leave unmeasured fields blank.")
            }
            let measured = reading.entry, limit = reading.limit, low = reading.low, high = reading.high
            let reference = tag == fixture?.origin || tag == fixture?.direction
            var aligned: SIMD2<Double>?
            var error: Double?
            if let mx = reading.x, let my = reading.y {
                let q = SIMD2(mx, my) - origin
                let point = target + SIMD2(cosine * q.x - sine * q.y, sine * q.x + cosine * q.y)
                if alignment != nil { aligned = point }
                // Reference centers cannot independently attest their own positions.
                if !reference { error = 2 * hypot(point.x - item.xMM, point.y - item.yMM) }
            }
            let position: Outcome, entry: Outcome
            if let error, let limit {
                position = error <= limit + 1e-9 ? .within : .outside
            } else { position = .pending }
            if let measured, let low, let high {
                entry = measured >= low - 1e-9 && measured <= high + 1e-9 ? .within : .outside
            } else { entry = .pending }
            let outcome: Outcome = position == .outside || entry == .outside ? .outside :
                (position == .within && entry == .within ? .within : .pending)
            return Row(tag: tag, xMM: item.xMM, yMM: item.yMM, entryMM: item.entryMM,
                              measuredXMM: reading.x, measuredYMM: reading.y, measuredEntryMM: measured,
                              alignedXMM: aligned?.x, alignedYMM: aligned?.y, reference: reference,
                              positionLimitMM: limit, entryMinimumMM: low, entryMaximumMM: high,
                              positionErrorMM: error, position: position, entry: entry, outcome: outcome)
        }
        return Report(rows: rows, alignment: alignment)
    }
}


extension ShopHoleInspection {
    func pdf(_ report: Report) throws -> Data {
        let rows = report.rows
        typealias P = DrawingPDFPainter
        let red = CGColor(red: 0.72, green: 0.17, blue: 0.09, alpha: 1)
        let green = CGColor(red: 0.02, green: 0.40, blue: 0.34, alpha: 1)
        let gray = CGColor(gray: 0.96, alpha: 1)
        func color(_ o: Outcome) -> CGColor {
            switch o { case .pending: P.secondary; case .outside: red; case .within: green }
        }
        func n(_ v: Double?) -> String {
            guard let v else { return "—" }
            return String(format: "%.5f", abs(v) < 0.5e-5 ? 0 : v)
        }
        let perPage = 9
        let count = (rows.count + perPage - 1) / perPage
        let totals = Dictionary(grouping: rows, by: \.outcome).mapValues(\.count)
        return try P.makePDF(size: CGSize(width: 842, height: 595), title: "Hole inspection · \(sheet.bodyName)",
                             errorMessage: "Cannot create the hole inspection report.") { context, _ in
            func text(_ s: String, _ x: Double, _ y: Double, _ width: Double, _ size: Double, _ c: CGColor = P.ink, bold: Bool = false) {
                P.drawText(s, x: x, y: y, in: context, size: size, bold: bold, color: c, maxWidth: width)
            }
            func rect(_ y: Double, _ height: Double, _ fill: CGColor) {
                context.setFillColor(fill)
                context.fill(CGRect(x: 25, y: y, width: 792, height: height))
            }
            for page in 0..<count {
                try P.page(context) {
                    text("MACCAD      /      HOLE INSPECTION      /      MILLIMETERS", 25, 562, 390, 10, P.accent, bold: true)
                    text("MODEL REVISION  \(sheet.revision)      /      SHEET  \(page + 1) OF \(count)", 620, 562, 197, 9, P.secondary, bold: true)
                    text(sheet.bodyName, 25, 532, 390, 20, bold: true)
                    text("\(table.view.title)    •    Datum   \(table.datumTitle)    •    +X right, +Y up", 25, 513, 390, 10, P.secondary)
                    for (i, status) in [Outcome.within, .outside, .pending].enumerated() {
                        let x = 460.0 + Double(i) * 123
                        text(status.rawValue.uppercased(), x, 538, 100, 9, color(status), bold: true)
                        text(String(totals[status, default: 0]), x, 513, 100, 19, color(status), bold: true)
                    }
                    rect(475, 24, P.ink)
                    let labels: [(String, Double)] = [("TAG", 34), ("NOMINAL X / Y", 83), (report.alignment == nil ? "MEASURED X / Y" : "ALIGNED X / Y", 175),
                        ("POSITION Ø", 315), ("LIMIT Ø", 395), ("ENTRY Ø", 471), ("ACTUAL Ø", 545), ("ENTRY MIN / MAX", 622), ("RESULT", 735)]
                    for (label, x) in labels { text(label, x, 484, 100, 8.5, P.white, bold: true) }
                    for (i, r) in rows.dropFirst(page * perPage).prefix(perPage).enumerated() {
                        let y = 475.0 - Double(i + 1) * 42
                        if i % 2 == 0 { rect(y, 42, gray) }
                        text(r.tag, 34, y + 18, 44, 11, P.accent, bold: true)
                        func pair(_ x: Double, _ a: Double?, _ b: Double?, _ c: CGColor = P.ink) {
                            text(n(a), x, y + 24, 80, 10, c)
                            text(n(b), x, y + 10, 80, 10, c)
                        }
                        pair(83, r.xMM, r.yMM)
                        pair(175, r.x, r.y)
                        if r.reference {
                            text("REF", 271, y + 18, 33, 9, P.accent, bold: true)
                        } else if let mx = r.x, let my = r.y, let limit = r.positionLimitMM, limit > 0 {
                            let center = CGPoint(x: 284, y: y + 21)
                            context.setStrokeColor(P.hatch)
                            context.setLineWidth(0.7)
                            context.strokeEllipse(in: CGRect(x: center.x - 10, y: center.y - 10, width: 20, height: 20))
                            context.move(to: CGPoint(x: 272, y: center.y)); context.addLine(to: CGPoint(x: 296, y: center.y))
                            context.move(to: CGPoint(x: 284, y: center.y - 12)); context.addLine(to: CGPoint(x: 284, y: center.y + 12))
                            context.strokePath()
                            let scale = 10 / max(limit / 2, hypot(mx - r.xMM, my - r.yMM) / 1.5, 1e-12)
                            context.setFillColor(color(r.position))
                            context.fillEllipse(in: CGRect(x: center.x + (mx - r.xMM) * scale - 2.5,
                                                           y: center.y + (my - r.yMM) * scale - 2.5, width: 5, height: 5))
                        }
                        text(n(r.positionErrorMM), 315, y + 18, 73, 10, color(r.position), bold: true)
                        text(n(r.positionLimitMM), 395, y + 18, 70, 10)
                        text(n(r.entryMM), 471, y + 18, 70, 10)
                        text(n(r.measuredEntryMM), 545, y + 18, 72, 10, color(r.entry), bold: true)
                        pair(622, r.entryMinimumMM, r.entryMaximumMM)
                        text(r.outcome.rawValue.uppercased(), 735, y + 18, 75, 9, color(r.outcome), bold: true)
                    }
                    rect(91, 0.8, P.rule)
                    text("Position Ø = 2 × center offset in the selected view. Each target shows its own limit. Dots stop at 1.5× the radius.", 25, 74, 792, 9, P.secondary)
                    text("Entry is the visible mouth. Blank measurements or limits stay pending. An outside result takes priority. Values shown rounded.", 25, 58, 792, 9, P.secondary)
                    if let a = report.alignment {
                        text("Fixture   \(a.origin) → \(a.direction)    /    Rotate \(n(a.rotationDegrees))°    /    Spacing \(n(a.measuredSpacingMM)) mm, Δ \(n(a.spacingErrorMM)) mm    /    REF positions remain pending.",
                             25, 42, 792, 9, P.accent, bold: true)
                    }
                    text("Document  \(sheet.source.documentID)     /     Body  \(sheet.source.bodyID)", 25, 29, 792, 8, P.secondary)
                }
            }
        }.0
    }
}


struct HoleInspectionPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var document: SceneDocument
    let check: ShopHoleInspection
    @State private var preview: PDFDocument?
    @State private var bytes: Data?
    @State private var fileName: String?
    @State private var feedback: String?
    @State private var readings: String?
    @State private var align = false
    @State private var origin = ""
    @State private var direction = ""

    private var fixture: ShopHoleInspection.Fixture? {
        align ? .init(origin: origin, direction: direction) : nil
    }

    private var current: Bool {
        let part = document.part
        return part.evaluationID == check.sheet.source.evaluationID && part.package.manifest.revision == check.sheet.revision && !document.editing
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Inspect Holes", systemImage: "scope").font(.title2.bold())
                Spacer()
                Text(fileName ?? "Blank inspection sheet").lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            }
            Text("Export the template. Fill columns E–J with measured X, Y, entry diameter, position Ø limit and minimum and maximum entry sizes in mm. Leave unknowns blank. Use the drawing datum or align the fixture by two measured holes.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if readings != nil, check.table.rows.count >= 2 {
                HStack {
                    Toggle("Align by two holes", isOn: $align)
                    if align {
                        Picker("Origin", selection: $origin) {
                            ForEach(check.table.rows, id: \.tag) { Text($0.tag).tag($0.tag) }
                        }
                        Picker("Direction", selection: $direction) {
                            ForEach(check.table.rows, id: \.tag) { Text($0.tag).tag($0.tag) }
                        }
                        Text("Rigid XY · reference positions pending").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if let preview {
                ShopDrawingPreview(document: preview).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else { Spacer() }
            if let feedback { Text(feedback).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
            HStack {
                Button("Template CSV…") { save(Data(check.template.utf8), pdf: false) }
                Button("Load Readings…", action: load)
                Button("Export PDF…") { if let bytes { save(bytes, pdf: true) } }.disabled(bytes == nil)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20).frame(width: 776, height: 595)
        .onAppear { display(check.template, name: nil) }
        .onChange(of: fixture) {
            if let readings { display(readings, name: fileName) }
        }
        .onChange(of: current) { if !current { dismiss() } }
    }

    private func display(_ csv: String, name: String?) {
        do {
            let report = try check.inspect(csv, fixture: fixture)
            let data = try check.pdf(report)
            guard let pdf = PDFDocument(data: data) else { throw ShopDrawingError.message("Cannot open the report.") }
            preview = pdf; bytes = data; feedback = nil; fileName = name
        } catch { reject(error) }
    }

    private func reject(_ error: Error) {
        feedback = error.localizedDescription
        preview = nil; bytes = nil
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.title = "Choose Inspection Readings"
        guard panel.runModal() == .OK, let url = panel.url, current else { return }
        readings = nil; fileName = nil; align = false
        do {
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount: ShopHoleInspection.byteLimit + 1),
                  let csv = String(data: data, encoding: .utf8) else { throw ShopDrawingError.message("Choose a UTF-8 CSV file.") }
            let rows = try check.inspect(csv).rows
            let measured = rows.filter { $0.measuredXMM != nil }
            origin = measured.first?.tag ?? rows.first?.tag ?? ""
            direction = measured.dropFirst().first?.tag ?? rows.first(where: { $0.tag != origin })?.tag ?? ""
            readings = csv
            display(csv, name: url.lastPathComponent)
        } catch { reject(error) }
    }

    private func save(_ data: Data, pdf: Bool) {
        let suffix = pdf ? " Inspection.pdf" : " Template.csv"
        guard let url = MacCadSavePanel.choose(name: check.sheet.bodyName + suffix, types: [pdf ? .pdf : .commaSeparatedText],
                                                title: "Export Hole Inspection", allowsOther: false), current else { return }
        do { try data.write(to: url, options: .atomic); feedback = nil }
        catch { feedback = error.localizedDescription }
    }
}
