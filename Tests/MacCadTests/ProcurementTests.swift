import XCTest
import simd
import MacCadSketch
@testable import MacCadCore
import MacCadPersistence

final class ProcurementTests: XCTestCase {
    // MOD-120. Hidden solids still belong to the hardware order, even across save and undo.
    @MainActor func testGroupedPurchasesAndCutSizesRoundTrip() async throws {
        let (history, first, _) = try await makeStockHistory(size: Point2(25, 40), thickness: 100)
        let second = try await add(.bodyInstance(.init(translation: SIMD3(80,0,0))), inputs: [.target(first.version)], to: history)
        let other = try bodyFor(second.id, in: history)
        _ = try history.setBodyVisibility(false, for: [other.id])
        let members = Set([first.id,other.id])
        var buy = PartProcurement(code: "CAST100", source: .buy)
        buy.description = "=Caster, \"red\""; buy.material = "Steel"; buy.group = "front-left"
        buy.unitPrice = 12.50
        _ = try history.setProcurement(buy, for: members)
        let reopened = try await roundTrip(history)
        let order = ProcurementList(part: reopened)
        XCTAssertEqual(order.rows.count, 1)
        XCTAssertEqual(order.rows.first?.quantity, 1)
        XCTAssertEqual(order.rows.first?.memberIDs.count, 2)
        XCTAssertEqual(order.pricedSubtotalUSD, 12.50)
        let csv = String(decoding: try ProcurementCSV.data(for: order, scope: .buy), as: UTF8.self)
        XCTAssertTrue(csv.contains("\"'=Caster, \"\"red\"\"\""))
        XCTAssertThrowsError(try ProcurementCSV.data(for: order, scope: .cut))
        var otherPart = buy
        otherPart.unitPrice = 30
        _ = try history.setProcurement(otherPart, for: [other.id])
        XCTAssertThrowsError(try ProcurementCSV.data(for: ProcurementList(part: history.current)))
        history.undo()
        var rail = PartProcurement(code: "T40", source: .cut)
        rail.lengthAxis = .z
        _ = try history.setProcurement(rail, for: members)
        let cut = ProcurementList(part: history.current)
        XCTAssertEqual(cut.rows.first?.lengthMM, 100)
        XCTAssertEqual(cut.rows.first?.widthMM, 40)
        XCTAssertEqual(cut.rows.first?.thicknessMM, 25)
        XCTAssertEqual(cut.rows.first?.quantity, 2)
        let cutting = String(decoding: try ProcurementCSV.data(for: cut, scope: .cut), as: UTF8.self)
        XCTAssertTrue(cutting.contains(",200.0,"))
        history.undo()
        XCTAssertEqual(ProcurementList(part: history.current).pricedSubtotalUSD, 12.50)
        _ = try history.setProcurement(nil, for: members)
        XCTAssertEqual(ProcurementList(part: history.current).unassignedQuantity, 2)
    }

    func testInvalidSourceFieldsNeverEnterTheOrder() throws {
        for fields in [#""unitPrice":-1"#, #""supplierURL":"file:///tmp/test""#, #""lengthAxis":"x""#,
                       #""currency":"XYZ""#, #""unitPrice":null"#, #""description":"two\nlines""#] {
            let data = Data(("{\"source\":\"buy\",\"code\":\"A\"," + fields + "}").utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(PartProcurement.self, from: data))
        }
    }
}
