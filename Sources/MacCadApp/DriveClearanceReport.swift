import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static var exportDrivePDFTool: Tool {
        var fields = driveProperties
        fields.merge(["revision": integer, "path": string, "overwrite": boolean, "title": string,
                      "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
                      "configurationID": string, "variation": variationSchema]) { old, _ in old }
        return tool("export_drive_pdf", "Write one A4 PDF for a pair on the saved motor drive. Uses check_drive inputs and defaults to adaptive true. Includes the limiting measured pose, a magnified gap section when available, measured gaps and interval coverage. Sample-only results do not verify intervening travel. Accepts temporary variations and ready plans or study rows. Give an absolute local .pdf path. Set overwrite only to replace an existing file.",
                    fields, requiring: ["revision", "bodyIDs", "path"])
    }

    func exportDrivePDF(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, url = try args.path(extensions: ["pdf"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        let title: String = try args.optional("title") ?? "Drive clearance"
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 180 else {
            throw MCPFailure("Choose a report title of 1–180 UTF-8 bytes.")
        }
        let source = try await variedInspection(args, in: doc)
        let camera = doc.camera
        var values = args.values
        if values["adaptive"] == nil { values["adaptive"] = true }
        var receipt = source.details
        try await withModelExportTicket(in: window) { ticket in
            let report = try await Self.measureDrive(.init(values: values), source: source, geometry: doc.geometry)
            var scope = ["MODEL"]
            if source.details["planId"] != nil { scope = ["PLAN PREVIEW"] }
            if let index = source.details["index"] as? Int { scope = ["STUDY ROW \(index)"] }
            if let corner = source.details["cornerIndex"] as? Int { scope.append("CORNER \(corner)") }
            if let label = source.inspectionLabel { scope.append(label) }
            let pdf = try await report.pdf(in: source.part, geometry: doc.geometry, camera: camera,
                                           title: title, scope: scope.joined(separator: "   /   "))
            try source.validate()
            try ticket.validate()
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                try pdf.data.write(to: staged)
            }
            receipt["path"] = url.path
            receipt["sectionIncluded"] = pdf.sectionIncluded
            receipt["driveStatus"] = report.verdict
            receipt["sampleCount"] = report.scan.samples.count
            receipt["limitingSample"] = report.scan.worst.record
            receipt["unresolvedCount"] = report.scan.unresolved.count
        }
        return receipt
    }
}

@MainActor struct DriveClearanceReport {
    let pair: MacCadMCP.DrivePair
    let scan: DriveClearanceScan
    let minimum: Double
    let maximum: Double?

    var verdict: String {
        if scan.intervals.isEmpty && scan.failures.isEmpty { return "sampledOnly" }
        return scan.status
    }

    func pdf(in part: PartEvaluation, geometry: GeometryService, camera: Camera,
             title: String, scope: String) async throws -> (data: Data, sectionIncluded: Bool) {
        let worst = scan.worst
        let bodies = try await pair.positioned(at: worst.fraction, using: geometry)
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let names = bodies.map { records[$0.id]?.name ?? $0.id.description }
        guard let pose = camera.framedForHD(bodies, offsets: [:], section: nil, fill: 0.86) else {
            throw MCPFailure("Unable to frame the measured pair.")
        }
        let frame = ViewportPNG.comparisonFrame(ViewportPNG.comparisonBodies(bodies, records), camera: pose)
        let photo = try await ViewportPNG.image(frame, resolution: .viewport)
        let section: ClearanceInspection?
        if worst.gap.distance > 0 {
            section = try? await ClearanceInspection.section(bodies, reading: worst.gap,
                                                             width: 8 * worst.gap.distance, geometry: geometry)
        } else { section = nil }
        try Task.checkCancellation()
        let bytes = NSMutableData()
        var page = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
        guard let consumer = CGDataConsumer(data: bytes as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &page, [kCGPDFContextTitle: title] as CFDictionary) else {
            throw ViewportPNG.Failure.encode
        }
        context.beginPDFPage(nil)
        context.scaleBy(x: page.width / 1680, y: page.height / 2376)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        let pageContent = Page(context: context)
        pageContent.header(self, title: title, revision: part.package.manifest.revision, scope: scope)
        context.saveGState()
        context.translateBy(x: 0, y: 1048)
        if let section {
            try section.draw(in: context, photo: photo, names: names, minimum: minimum, maximum: maximum,
                             subject: "INPUT \(StudySheet.number(worst.degrees))°", pull: nil)
        } else {
            pageContent.fallback(self, photo: photo, names: names)
        }
        context.restoreGState()
        pageContent.chart(self)
        context.endPDFPage()
        context.closePDF()
        return (bytes as Data, section != nil)
    }

    @MainActor private struct Page {
        let context: CGContext
        let ink = NSColor(srgbRed: 0.042, green: 0.10, blue: 0.17, alpha: 1)
        let muted = NSColor(srgbRed: 0.29, green: 0.38, blue: 0.47, alpha: 1)
        let sea = NSColor(srgbRed: 0.02, green: 0.42, blue: 0.42, alpha: 1)
        let amber = NSColor(srgbRed: 0.70, green: 0.38, blue: 0.04, alpha: 1)
        let red = NSColor(srgbRed: 0.79, green: 0.18, blue: 0.13, alpha: 1)

        func text(_ value: String, _ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ size: CGFloat,
                  _ color: NSColor, _ weight: NSFont.Weight = .medium, _ alignment: NSTextAlignment = .left) {
            let style = NSMutableParagraphStyle()
            style.lineBreakMode = .byTruncatingTail
            style.alignment = alignment
            let font = NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            (value.replacingOccurrences(of: "\n", with: " ") as NSString).draw(
                in: CGRect(x: x, y: y, width: width, height: size * 1.42),
                withAttributes: [.paragraphStyle: style, .foregroundColor: color, .font: font])
        }

        func fill(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: x, y: y, width: w, height: h))
        }

        func header(_ report: DriveClearanceReport, title: String, revision: UInt64, scope: String) {
            fill(0, 0, 1680, 2376, .white)
            fill(0, 2356, 1680, 20, sea)
            text("MACCAD     /     MOTION     +     FIT", 64, 2281, 620, 26, sea, .bold)
            text("\(scope)    /    REV \(revision)", 676, 2281, 940, 25, muted, .semibold, .right)
            text(title, 60, 2168, 1120, 64, ink, .bold)
            let mark: (String, NSColor) = switch report.verdict {
            case "clear": ("VERIFIED", sea)
            case "violation": ("VIOLATION", red)
            case "unresolved": ("UNRESOLVED", amber)
            default: ("SAMPLES ONLY", muted)
            }
            fill(1208, 2195, 408, 70, mark.1.withAlphaComponent(0.09))
            text(mark.0, 1208, 2206, 408, 34, mark.1, .bold, .center)
        }

        func fallback(_ report: DriveClearanceReport, photo: CGImage, names: [String]) {
            let sample = report.scan.worst
            fill(0, 0, 1680, 1100, ink)
            context.draw(photo, in: CGRect(x: 96, y: 112, width: 1488, height: 837))
            text(names.joined(separator: "   ×   "), 44, 967, 1592, 48, .white, .bold)
            let reason = sample.gap.overlapVolume > 0 ? "Overlap  \(StudySheet.number(sample.gap.overlapVolume)) mm³"
                : sample.gap.distance == 0 ? "Contact" : "\(StudySheet.number(sample.gap.distance)) mm gap"
            text("Input \(StudySheet.number(sample.degrees))°    /    \(reason)    /    No resolved gap section",
                 44, 30, 1592, 34, .white)
        }

        func chart(_ report: DriveClearanceReport) {
            let scan = report.scan, samples = scan.samples
            guard let first = samples.first, let last = samples.last else { return }
            let number = StudySheet.number
            let limits = report.minimum == 0
                ? (report.maximum.map { "> 0 to \(number($0))" } ?? "Positive")
                : (report.maximum.map { "\(number(report.minimum)) – \(number($0))" } ?? "≥ \(number(report.minimum))")
            let metrics = [("REQUIRED  /  mm", limits), ("LOWEST MEASURED", number(scan.low.gap.distance) + " mm"),
                           ("HIGHEST MEASURED", number(scan.high.gap.distance) + " mm"), ("MEASUREMENTS", String(samples.count))]
            for (i, metric) in metrics.enumerated() {
                let x = CGFloat(i) * 396 + 64
                text(metric.0, x, 952, 380, 23, muted, .semibold)
                text(metric.1, x, 873, 386, metric.1.count > 14 ? 29 : 44, ink, .semibold)
            }
            fill(64, 841, 1552, 2, muted.withAlphaComponent(0.22))
            text("Gap across the drive", 64, 739, 805, 42, ink, .bold)
            text("MOTOR INPUT  /  DEGREES", 907, 749, 709, 24, muted, .semibold, .right)
            let left = 224.0, width = 1392.0, base = 385.0, height = 314.0
            let low = min(report.minimum, scan.low.gap.distance)
            let high = max(scan.high.gap.distance, report.maximum ?? report.minimum)
            let pad = max(1e-6, max(high - low, high * 0.08) * 0.12)
            let bottom = max(0, low - pad), top = high + pad
            func x(_ f: Double) -> CGFloat { left + (f - first.fraction) / (last.fraction - first.fraction) * width }
            func y(_ gap: Double) -> CGFloat { base + (gap - bottom) / (top - bottom) * height }
            fill(left, base, width, height, muted.withAlphaComponent(0.035))
            fill(left, y(report.minimum), width, y(report.maximum ?? top) - y(report.minimum), sea.withAlphaComponent(0.09))
            for i in 0...4 {
                let t = Double(i) / 4, level = base + height * t
                fill(left, level, width, 1, muted.withAlphaComponent(0.27))
                let gap = bottom + t * (top - bottom)
                let tick = String(format: "%.4g", locale: Locale(identifier: "en_US_POSIX"), gap)
                text(tick, 13, level - 19, 186, 27, muted, .medium, .right)
                let angle = first.degrees + t * (last.degrees - first.degrees)
                let alignment: NSTextAlignment = i == 0 ? .left : i == 4 ? .right : .center
                let shift = i == 0 ? 0.0 : i == 4 ? 310.0 : 155.0
                text(number(angle) + "°", left + width * t - shift, 302, 310, 26, muted, .medium, alignment)
            }
            for limit in [report.minimum, report.maximum].compactMap({ $0 }) {
                context.setStrokeColor(sea.cgColor)
                context.setLineDash(phase: 0, lengths: [12, 8])
                context.setLineWidth(2)
                context.move(to: CGPoint(x: left, y: y(limit)))
                context.addLine(to: CGPoint(x: left + width, y: y(limit)))
                context.strokePath()
            }
            context.setLineDash(phase: 0, lengths: [])
            for span in scan.intervals {
                let color = span.status == "clear" ? sea : span.status == "violation" ? red : amber
                fill(x(span.range.lowerBound), 355, max(1, x(span.range.upperBound) - x(span.range.lowerBound)), 12, color)
            }
            if scan.symmetry != nil {
                fill(left, y(first.gap.distance) - 1.5, width, 3, ink)
            }
            for point in samples {
                let highlight = point.fraction == scan.worst.fraction
                let radius = highlight ? 12.0 : 7.0
                let box = CGRect(x: x(point.fraction) - radius, y: y(point.gap.distance) - radius, width: 2 * radius, height: 2 * radius)
                context.setFillColor(point.status == "clear" ? ink.cgColor : red.cgColor)
                context.fillEllipse(in: box)
                if highlight {
                    context.setStrokeColor(ink.cgColor)
                    context.setLineWidth(2)
                    context.strokeEllipse(in: box.insetBy(dx: -6, dy: -6))
                }
            }
            text("GAP  /  mm", 64, 305, 152, 22, muted, .bold)
            let note: String
            if scan.intervals.isEmpty {
                note = "Only the measured positions were checked. Travel between them is unverified."
            } else if let first = scan.unresolved.first {
                note = "First unresolved interval  \(number(first.lowerBound * 100))–\(number(first.upperBound * 100))% of the drive."
            } else if !scan.failures.isEmpty {
                let count = scan.failures.count
                let subject = count == 1 ? "One measured position falls" : "\(count) measured positions fall"
                note = "\(subject) outside the limits. Inspect the marked angle."
            } else if let axis = scan.symmetry?.axis {
                note = "Axial symmetry keeps the gap constant during rotation about \(axis.rawValue.uppercased())."
            } else if let orbit = scan.eccentricity {
                note = "Offset from \(orbit.axis.rawValue.uppercased()) axis  \(number(orbit.radius)) mm     /     Center path diameter  \(number(orbit.radius * 2)) mm"
            } else if let fixed = scan.fixedSeparation {
                note = "The gap stays at least \(number(fixed.distance)) mm wide along \(fixed.axis.rawValue.uppercased())."
            } else {
                note = "The measured gaps and motion bounds verify the selected pair throughout the indicated range."
            }
            text(note, 64, 206, 1552, 29, ink, .semibold)
            text("Dots show measured gaps. Dashed lines mark limits. The ring identifies the illustrated pose.", 64, 146, 1552, 26, muted)
            if !scan.intervals.isEmpty {
                text("Interval strip     /     Teal verified     ·     Red failed measurement     ·     Amber unresolved", 64, 93, 1552, 26, muted)
            }
            fill(64, 66, 1552, 2, muted.withAlphaComponent(0.22))
            text("PAIR CHECK ONLY     /     \(number(report.pair.motor.drive.rpm)) RPM     /     \(number(report.pair.motor.drive.turns)) TURNS IN FULL DRIVE",
                 64, 14, 1310, 22, muted, .bold)
            text("01   /   01", 1380, 14, 236, 22, sea, .bold, .right)
        }
    }
}


extension MotorPairReading {
    func exportPDF(in document: SceneDocument, title: String, to url: URL) async throws {
        let part = document.part
        func validate() throws {
            try Task.checkCancellation()
            guard document.motorEditorID == editor, document.part.evaluationID == evaluation,
                  document.part.package.manifest.revision == revision, part.package.manifest.motorDrive == drive else {
                throw MCPFailure("The model changed. Recheck the saved drive before exporting.")
            }
        }
        try validate()
        let report = try DriveClearanceReport(pair: .init(settings.pair, in: part), scan: scan,
                                              minimum: settings.minimum, maximum: settings.maximum)
        let output = try await report.pdf(in: part, geometry: document.geometry, camera: document.camera,
                                          title: title.isEmpty ? "Drive clearance" : title, scope: "MODEL")
        try validate()
        try await STEPDestination.write(to: url) { staged in try output.data.write(to: staged) }
    }
}
