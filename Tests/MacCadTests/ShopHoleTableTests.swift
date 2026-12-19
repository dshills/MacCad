import Foundation
@testable import MacCadCore
import MacCadSketch
import PDFKit
import XCTest
@testable import MacCad

final class ShopHoleTableTests: XCTestCase {
    func testDatumAndSlotValidation() throws {
        typealias Layout = ShopDrawingSettings.HoleTable
        let center = ShopDrawingHoleCenter(featureID: CADID(), position: .seed)
        XCTAssertThrowsError(try Layout(view: .top, datum: .hole))
        XCTAssertThrowsError(try Layout(view: .top, reference: center))
        XCTAssertThrowsError(try Layout(view: .top, anchors: [center, center]))
        XCTAssertThrowsError(try JSONDecoder().decode(Layout.self, from: Data(#"{"view":"top","originn":"center"}"#.utf8)))
        let table = try Layout(view: .front, datum: .hole, reference: center, order: .diameter, anchors: [center])
        let settings = try ShopDrawingSettings(bodyID: CADID(), holeTable: table)
        let decoded = try JSONDecoder().decode(ShopDrawingSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(try ShopDrawingLayoutDraft(layout: decoded).settings(for: settings.bodyID), settings)
    }

    @MainActor func testGridAssociativityOriginSortPaginationAndLostDatum() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(80, 60), thickness: 20, geometry: service)
        let top = try await stock.topFace(at: 20, geometry: service)
        let frame = SketchFrame(origin: SIMD3(0, 0, 20), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        func grid(_ count: Int, _ pitch: Double) throws -> HoleParameters {
            try HoleParameters(frame: frame, center: Point2(10, 10), diameter: 4, depth: .blind(12),
                               entrance: .counterbore(diameter: 8, depth: 2),
                               pattern: .rectangular(RectangularCutPattern(columns: count, rows: 3,
                                                                            columnSpacing: pitch, rowSpacing: 18)))
        }
        let feature = try await add(.hole(grid(4, 16)), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        func prepare() async throws -> ShopDrawingSheet {
            try await ShopDrawingSheet.prepare(for: firstBody(in: history), sectionPosition: .fraction(0.5),
                                               in: history.current, geometry: service)
        }
        let sheet = try await prepare()
        let initial = try ShopHoleTable(.init(view: .top), sheet: sheet)
        XCTAssertThrowsError(try ShopHoleTable(.init(view: .front), sheet: sheet))
        XCTAssertEqual(initial.rows.count, 12)
        let last = try XCTUnwrap(initial.rows.last)
        XCTAssertEqual(last.xMM, 58, accuracy: 1e-6)
        XCTAssertEqual(last.yMM, 46, accuracy: 1e-6)
        XCTAssertEqual(last.entryMM, 8)
        XCTAssertEqual(last.cut?.diameterMM, 4)
        XCTAssertEqual(last.cut?.depthMM, 12)
        XCTAssertEqual(last.cut?.counterboreDepthMM, 2)
        let reference = try ShopHoleTable.Layout(view: .top, datum: .hole, reference: last.center,
                                                order: .xThenY, anchors: initial.layout.anchors)
        let shifted = try ShopHoleTable(reference, sheet: sheet)
        XCTAssertEqual(shifted.rows.first?.tag, "H01")
        XCTAssertEqual(shifted.rows[1].tag, "H05")
        XCTAssertEqual(shifted.rows[0].xMM, -48, accuracy: 1e-6)
        XCTAssertEqual(shifted.rows[0].yMM, -36, accuracy: 1e-6)
        XCTAssertEqual(shifted.csv.components(separatedBy: "\r\n").count, 14)
        let drawing = try ShopDrawingPDF.render(sheet, holeTable: reference, paperSize: .a4)
        let pdf = try XCTUnwrap(PDFDocument(data: drawing.data))
        XCTAssertEqual(pdf.pageCount, 3)
        XCTAssertTrue(pdf.page(at: 1)?.string?.contains("H05") == true)
        XCTAssertTrue(pdf.page(at: 2)?.string?.contains("Sheet 3 of 3") == true)
        try await editFeature(feature.id, in: history) { $0.parameters = .hole(try grid(3, 17)) }
        let fewer = try await prepare()
        XCTAssertThrowsError(try ShopDrawingPDF.render(fewer, holeTable: reference))
        let table = try ShopHoleTable(initial.layout, sheet: fewer)
        XCTAssertEqual(table.missing, ["H04", "H08", "H12"])
        XCTAssertEqual(table.rows[4].tag, "H06")
        XCTAssertEqual(table.rows[4].xMM, 27, accuracy: 1e-6)
        try await editFeature(feature.id, in: history) { $0.parameters = .hole(try grid(5, 15)) }
        let expanded = try ShopHoleTable(reference, sheet: await prepare())
        XCTAssertTrue(expanded.missing.isEmpty)
        XCTAssertEqual(expanded.rows.last?.tag, "H15")
        XCTAssertEqual(expanded.rows.last?.xMM, 15)
        XCTAssertEqual(expanded.rows.first?.xMM, -45)
    }
}
