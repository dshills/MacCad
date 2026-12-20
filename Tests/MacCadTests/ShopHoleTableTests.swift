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
        let table = try Layout(view: .front, datum: .hole, reference: center, order: .diameter, anchors: [center], ordinates: .x)
        let settings = try ShopDrawingSettings(bodyID: CADID(), holeTable: table)
        let decoded = try JSONDecoder().decode(ShopDrawingSettings.self, from: JSONEncoder().encode(settings))
        XCTAssertEqual(try ShopDrawingLayoutDraft(layout: decoded).settings(for: settings.bodyID), settings)
    }

    @MainActor func testLongRowContinuesFromZeroWithoutDroppingOrRepeatingTags() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(140, 28), thickness: 8)
        let top = try await stock.topFace(at: 8, geometry: geometry)
        let frame = SketchFrame(origin: SIMD3(0, 0, 8), xDirection: SIMD3(1, 0, 0), yDirection: SIMD3(0, 1, 0))
        let grid = try RectangularCutPattern(columns: 20, rows: 1, columnSpacing: 6, rowSpacing: 0)
        let cut = try HoleParameters(frame: frame, center: Point2(13, 14), diameter: 3, depth: .blind(5),
                                     pattern: .rectangular(grid))
        try await append(Feature(.hole(cut), inputs: [.target(stock.version), .face(stock.version, top.key)]), to: history)
        let sheet = try await ShopDrawingSheet.prepare(for: firstBody(in: history), sectionPosition: .fraction(0.5),
                                                       in: history.current, geometry: geometry)
        let table = try ShopHoleTable(.init(view: .top, datum: .lowerRight, ordinates: .x), sheet: sheet)
        let pages = table.ordinateSheets(on: .letter)
        XCTAssertEqual(pages.count, 2)
        XCTAssertTrue(pages.allSatisfy { $0.y.isEmpty && $0.x.last?.valueMM == 0 && $0.x.last?.tags == [] })
        XCTAssertEqual(pages.flatMap { $0.x.flatMap(\.tags) }, table.rows.map(\.tag))
        XCTAssertEqual(table.ordinateSheets(on: .a3).count, 1)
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
        XCTAssertTrue(shifted.ordinateSheets(on: .a4).isEmpty)
        let drawing = try ShopDrawingPDF.render(sheet, holeTable: reference, paperSize: .a4)
        let pdf = try XCTUnwrap(PDFDocument(data: drawing.data))
        XCTAssertEqual(pdf.pageCount, 3)
        XCTAssertTrue(pdf.page(at: 1)?.string?.contains("H05") == true)
        XCTAssertTrue(pdf.page(at: 2)?.string?.contains("Sheet 3 of 3") == true)
        let both = try ShopHoleTable.Layout(view: .top, datum: .hole, reference: last.center,
                                             anchors: initial.layout.anchors, ordinates: .both)
        let original = try ShopHoleTable(both, sheet: sheet)
        let ordinates = try XCTUnwrap(original.ordinateSheets(on: .a4).first)
        XCTAssertEqual(ordinates.x.map(\.valueMM), [-48, -32, -16, 0])
        XCTAssertEqual(ordinates.y.map(\.valueMM), [-36, -18, 0])
        XCTAssertEqual(ordinates.x[1].tags, ["H02", "H06", "H10"])
        let data = try ShopDrawingPDF.render(sheet, holeTable: both, paperSize: .a4).data
        let output = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(output.pageCount, 4)
        XCTAssertTrue(output.page(at: 2)?.string?.contains("Sheet 3 of 4") == true)
        let text = try XCTUnwrap(output.page(at: 3)?.string)
        XCTAssertTrue(text.contains("ORDINATE DIMENSIONS") && text.contains("Center of H12"))
        XCTAssertTrue(text.contains("-36.000") && text.contains("Sheet 4 of 4"))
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
        let updated = try ShopHoleTable(both, sheet: await prepare())
        XCTAssertEqual(updated.ordinateSheets(on: .letter).first?.x.map(\.valueMM), [-45, -30, -15, 0, 15])
        let limits = 20.0...100.0
        let labels = ShopHoleTable.spread([20, 21, 22, 99, 100], in: limits)
        XCTAssertEqual(labels, [20, 37, 54, 83, 100])
        XCTAssertEqual(ShopHoleTable.spread([40, 42], in: limits), [32.5, 49.5])
    }
}
