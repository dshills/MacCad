import XCTest
import PDFKit
import SwiftUI
import MacCadCore
import MacCadSketch
@testable import MacCad

/// MOD-168 · PDF callouts mapped to measured model dimensions.
final class DrawingVerificationTests: XCTestCase {
    typealias V = DrawingVerification
    private var reference: URL { examplesDirectory.appendingPathComponent("drawings/383-observatory-base.pdf") }

    @MainActor func testGalileoDrawingAndMeasuredReport() async throws {
        let source = try await V.read(reference)
        XCTAssertEqual(source.rows.count, 5)
        XCTAssertEqual(source.digest.count, 64)
        XCTAssertThrowsError(try source.validateDestination(reference))
        let (doc, _) = try await openExampleDocument("383 Galileo Observatory Mount")
        defer { doc.cancelOperations() }
        let base = try XCTUnwrap(doc.exportScope().visibleBodies.first { $0.label.localizedCaseInsensitiveContains("Observatory base") })
        let version = try XCTUnwrap(doc.part.active[base.id])
        let body = try XCTUnwrap(doc.part.assembledBody(version))
        let measurements = V.measurements(body)
        let checks = try V.compare(source, to: measurements, bindings: [])
        XCTAssertEqual(Set(checks.compactMap { $0.target?.id }), ["x", "y", "z", "centerZ", "patternZ"])
        XCTAssertTrue(checks.allSatisfy { $0.status == .pass }, "\(checks) / \(measurements)")
        // UI-39. Drawing findings are evidence about one evaluation only.
        doc.lastDrawingCheck = .init(doc.part, body: base.id, source: source, checks: checks)
        let dashboard = try await EngineeringDashboard.evaluate(doc, interference: false)
        XCTAssertEqual(dashboard.rows.last?.state, .pass)
        XCTAssertEqual(dashboard.rows.first { $0.title == "Interference" }?.state, .unchecked)
        XCTAssertEqual(dashboard.state, .review)
        XCTAssertEqual(dashboard.massGrams ?? 0, 40316, accuracy: 2)
        let badPilot = measurements.map { $0.id == "centerZ" ? V.Measurement(id: $0.id, label: $0.label, valuesMM: [72.5]) : $0 }
        let review = try V.compare(source, to: badPilot, bindings: [])
        XCTAssertEqual(review.filter { $0.status == .mismatch }.map(\.row.nominal), [72])
        let data = try V.report(source, body: base.label, revision: doc.part.package.manifest.revision, checks: review)
        let report = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(report.pageCount, 1)
        let text = try XCTUnwrap(report.string)
        XCTAssertTrue(text.contains("72.5") && text.contains("MISMATCH") && text.contains(source.digest))
        if ProcessInfo.processInfo.environment["MACCAD_GALILEO_CAPTURE"] == "1" {
            try await capture(doc, base.id)
            try await capture(doc, base.id, dashboard: true)
        }
    }

    func testAsymmetricLimitsCountMismatchAndMissingToleranceRemainConservative() throws {
        let holes = try XCTUnwrap(V.parse("4 × Ø11 +0.20/−0.02 mm"))
        let scan = try XCTUnwrap(V.parse("X 1.5 in", id: 2, ocr: true))
        XCTAssertEqual(scan.nominal, 38.1, accuracy: 0.00001)
        XCTAssertNil(scan.inferred)
        let uncertain = try XCTUnwrap(V.parse("CENTER Ø72 +0.05", ocr: true))
        XCTAssertNil(uncertain.inferred)
        XCTAssertNil(uncertain.high)
        XCTAssertEqual(uncertain.nominal, 72)
        XCTAssertEqual(uncertain.text, "CENTER Ø72 +0.05")
        XCTAssertNil(V.parse("REV 10"))
        XCTAssertNil(V.parse("12 x 38"))
        let source = V.Source(url: reference, data: Data(), digest: "", pages: 1, rows: [holes,scan], blankPages: [])
        let x = V.Measurement(id: "x", label: "Span", valuesMM: [38.10])
        let pattern = V.Measurement(id: "patternZ", label: "Mounts", valuesMM: [11.19,10.97,11,11])
        let result = try V.compare(source, to: [x,pattern], bindings: [.init(row: 2, measurement: "x")])
        XCTAssertEqual(result[0].status, .mismatch)
        XCTAssertEqual(result[0].worst, 10.97)
        XCTAssertEqual(result[1].status, .unchecked)
        let wrongCount = V.Measurement(id: "patternZ", label: "Mounts", valuesMM: [11,11,11])
        let bind = V.Binding(row: 2, measurement: "x", toleranceMM: 0.02)
        let confirmed = try V.compare(source, to: [x,wrongCount], bindings: [bind])
        XCTAssertEqual(confirmed.map(\.status), [.unchecked, .pass])
        XCTAssertThrowsError(try V.compare(source, to: [x,pattern], bindings: [bind,bind]))
        XCTAssertThrowsError(try V.compare(source, to: [x,pattern], bindings: [.init(row: 1, measurement: "patternZ", toleranceMM: 2)]))
        XCTAssertThrowsError(try V.compare(source, to: [x], bindings: [.init(row: 1, measurement: "x")]))
    }

    @MainActor private func capture(_ doc: SceneDocument, _ base: CADID, dashboard: Bool = false) async throws {
        let size = dashboard ? CGSize(width: 880, height: 650) : CGSize(width: 950, height: 865)
        let sheet = Group {
            if dashboard { EngineeringDashboardSheet(document: doc, close: {}) }
            else { DrawingVerificationSheet(document: doc, close: {}, initialURL: reference, initialBody: base) }
        }
        let host = NSHostingView(rootView: sheet.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
        let panel = NSPanel(contentRect: CGRect(origin: CGPoint(x: -23000, y: -23000), size: size),
                            styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setFrameOrigin(NSPoint(x: -23000, y: -23000))
        panel.orderBack(nil)
        defer { panel.close() }
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .seconds(2))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        if !dashboard {
            // PDFKit uses tiled layers that cacheDisplay skips on an offscreen panel.
            // Draw the displayed PDF page and its live annotations into the same rect.
            func pdfView(in view: NSView) -> PDFView? {
                if let pdf = view as? PDFView { return pdf }
                for child in view.subviews { if let pdf = pdfView(in: child) { return pdf } }
                return nil
            }
            let pdf = try XCTUnwrap(pdfView(in: host))
            let page = try XCTUnwrap(pdf.document?.page(at: 0))
            let rect = page.bounds(for: pdf.displayBox)
            let dest = host.convert(pdf.convert(rect, from: page), from: pdf)
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
            context.saveGState()
            let frame = host.convert(pdf.bounds, from: pdf)
            context.clip(to: CGRect(x: frame.minX, y: size.height - frame.maxY, width: frame.width, height: frame.height))
            context.translateBy(x: dest.minX, y: size.height - dest.maxY)
            context.scaleBy(x: dest.width / rect.width, y: dest.height / rect.height)
            page.draw(with: pdf.displayBox, to: context)
            context.restoreGState()
        }
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let name = dashboard ? "dashboard" : "verification"
        try png.write(to: repoRoot.appendingPathComponent("docs/screenshots/galileo-\(name).png"))
    }
}
