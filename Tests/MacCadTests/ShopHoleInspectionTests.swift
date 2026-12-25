import Foundation
@testable import MacCadCore
import MacCadSketch
import PDFKit
import XCTest
@testable import MacCad

final class ShopHoleInspectionTests: XCTestCase {
    @MainActor func testDiametralDeviationLimitsBlankAndInvalidReadings() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(120, 28), thickness: 10)
        let top = try await stock.topFace(at: 10, geometry: geometry)
        let frame = SketchFrame(origin: SIMD3(0, 0, 10), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let grid = try RectangularCutPattern(columns: 10, rows: 1, columnSpacing: 10, rowSpacing: 0)
        let cut = try HoleParameters(frame: frame, center: Point2(10, 14), diameter: 4, depth: .throughAll,
                                     entrance: .counterbore(diameter: 7, depth: 3), pattern: .rectangular(grid))
        try await append(Feature(.hole(cut), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let sheet = try await ShopDrawingSheet.prepare(for: firstBody(in: history), sectionPosition: .fraction(0.5),
                                                       in: history.current, geometry: geometry)
        let table = try ShopHoleTable(.init(view: .top, datum: .lowerLeft), sheet: sheet)
        let check = ShopHoleInspection(sheet: sheet, table: table)
        var lines = check.template.split(whereSeparator: \.isNewline).map(String.init)
        func fill(_ i: Int, _ values: String) -> String {
            lines[i].replacingOccurrences(of: ",,,,,,,", with: "," + values + ",")
        }
        var rotated = lines
        rotated[1] = fill(1, "120,-10,7,0.1,6.99,7.03")
        rotated[2] = fill(2, "120,0.2,7.2,0.1,6.99,7.03")
        rotated[3] = fill(3, "119.96,10.03,7,0.1,6.99,7.03")
        let fixture = ShopHoleInspection.Fixture(origin: "H01", direction: "H02")
        let sample = rotated.joined(separator: "\n")
        let aligned = try check.inspect(sample, fixture: fixture)
        let alignment = try XCTUnwrap(aligned.alignment)
        XCTAssertEqual(alignment.rotationDegrees, -90, accuracy: 1e-9)
        XCTAssertEqual(alignment.spacingErrorMM, 0.2, accuracy: 1e-9)
        XCTAssertEqual(aligned.rows[0].outcome, .pending)
        XCTAssertNil(aligned.rows[1].positionErrorMM)
        XCTAssertEqual(aligned.rows[1].outcome, .outside)
        XCTAssertEqual(aligned.rows[2].measuredXMM, 119.96)
        XCTAssertEqual(try XCTUnwrap(aligned.rows[2].alignedXMM), 30.03, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(aligned.rows[2].positionErrorMM), 0.1, accuracy: 1e-9)
        XCTAssertEqual(aligned.rows[2].outcome, .within)
        XCTAssertThrowsError(try check.inspect(sample, fixture: .init(origin: "H01", direction: "H04")))
        XCTAssertThrowsError(try check.inspect(sample, fixture: .init(origin: "H01", direction: "H01")))
        XCTAssertThrowsError(try check.inspect(sample.replacingOccurrences(of: "120,0.2,", with: "120,-10,"), fixture: fixture))
        let reportPDF = try XCTUnwrap(PDFDocument(data: check.pdf(aligned)))
        XCTAssertTrue(reportPDF.page(at: 1)?.string?.contains("Spacing") == true)

        let first = fill(1, "10.03,14.04,7.03,0.10,6.99,7.03")
        let second = fill(2, "20.03,14.041,7,0.10,6.99,7.03")
        let third = fill(3, ",,6.98,,6.99,7.03")
        for values in ["10,,7,.1,6,8", "10,14,nan,.1,6,8", "10,14,7,.1,8,6", "10,14,7,-1,6,8"] {
            XCTAssertThrowsError(try check.inspect(([lines[0], fill(1, values)] + lines.dropFirst(2)).joined(separator: "\n")))
        }
        lines[1] = second; lines[2] = first; lines[3] = third
        let csv = "\u{feff}" + lines.joined(separator: "\r\n")
        let report = try check.inspect(csv), rows = report.rows
        XCTAssertEqual(rows[0].tag, "H01")
        XCTAssertEqual(rows[0].entryMM, 7)
        XCTAssertEqual(try XCTUnwrap(rows[0].positionErrorMM), 0.1, accuracy: 1e-8)
        XCTAssertEqual(rows[0].outcome, .within)
        XCTAssertEqual(rows[1].position, .outside)
        XCTAssertEqual(rows[2].entry, .outside)
        XCTAssertEqual(rows[2].position, .pending)
        XCTAssertEqual(rows[2].outcome, .outside)
        XCTAssertTrue(rows.dropFirst(3).allSatisfy { $0.outcome == .pending })
        let nominal = "H02,20.000000000,"
        XCTAssertTrue(csv.contains(nominal))
        XCTAssertNoThrow(try check.inspect(csv.replacingOccurrences(of: nominal, with: "H02,20.00000003,")))
        XCTAssertThrowsError(try check.inspect(csv.replacingOccurrences(of: nominal, with: "H02,20.001,")))
        XCTAssertThrowsError(try check.inspect(csv + "\n" + first))
        XCTAssertThrowsError(try check.inspect(lines.dropLast().joined(separator: "\n")))
        XCTAssertThrowsError(try check.inspect(csv.replacingOccurrences(of: "H01,", with: "H99,")))
        let shifted = try ShopHoleTable(.init(view: .top, datum: .center), sheet: sheet)
        XCTAssertThrowsError(try ShopHoleInspection(sheet: sheet, table: shifted).inspect(csv))
        let pdf = try XCTUnwrap(PDFDocument(data: check.pdf(report)))
        XCTAssertEqual(pdf.pageCount, 2)
        XCTAssertTrue(pdf.page(at: 1)?.string?.contains("H10") == true)
    }
}
