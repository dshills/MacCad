import AppKit
import SwiftUI
import XCTest
@testable import MacCad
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
        XCTAssertEqual(PartsList.build(from: reopened).rows.first?.procurementCode, "CAST100")
        let order = ProcurementList(part: reopened)
        XCTAssertEqual(order.rows.count, 1)
        XCTAssertEqual(order.rows.first?.quantity, 1)
        XCTAssertEqual(order.rows.first?.memberIDs.count, 2)
        XCTAssertEqual(order.pricedSubtotalUSD, 12.50)
        let csv = String(decoding: try ProcurementCSV.data(for: order, scope: .buy), as: UTF8.self)
        XCTAssertTrue(csv.contains("\"'=Caster, \"\"red\"\"\""))
        XCTAssertThrowsError(try ProcurementCSV.data(for: order, scope: .cut))
        var otherPart = buy
        otherPart.code = "CAST75"
        _ = try history.setProcurement(otherPart, for: [other.id])
        XCTAssertNil(PartsList.build(from: history.current).rows.first?.procurementCode)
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

        if let path = ProcessInfo.processInfo.environment["MACCAD_STANDARD_CAPTURE"] {
            let doc: SceneDocument
            if let model = ProcessInfo.processInfo.environment["MACCAD_STOCK_EXAMPLE"] {
                doc = try await openExampleDocument(model).document
            } else {
                doc = try await openDocument(copyOf: reopened.package)
            }
            defer { doc.cancelOperations() }
            let view = NSHostingView(rootView: ProcurementPanel(document: doc, back: {}))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 915, height: 550),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = view
            window.appearance = NSAppearance(named: .darkAqua)
            window.alphaValue = 0
            window.ignoresMouseEvents = true
            window.orderBack(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .milliseconds(420))
            try view.writePNG(toPath: path + "/purchasing.png")
        }
    }

    @MainActor func testInventoryWireRowsFollowMetadataEditsAndUndo() async throws {
        let (history, body, _) = try await makeStockHistory(thickness: 8)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let client = MacCadMCP(application: Application(documentRecoveryRoot: try temporaryFolder()))
        func firstRow(_ report: MCPServer.Object) throws -> MCPServer.Object {
            let bytes = try MCPServer.ToolResult(value: report, pngs: []).serialized()
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? MCPServer.Object)
            return try XCTUnwrap((object["rows"] as? [MCPServer.Object])?.first)
        }
        func check(_ code: String?, hidden: Int) throws {
            let row = try firstRow(doc.inventoryReport(using: client))
            XCTAssertEqual(row["procurementCode"] as? String, code)
            XCTAssertEqual(row["hiddenQuantity"] as? Int, hidden)
            let purchase = try firstRow(client.procurementSummary(in: doc))
            XCTAssertEqual((purchase["part"] as? MCPServer.Object)?["code"] as? String, code)
            XCTAssertEqual(purchase["quantity"] as? Int, 1)
        }
        try check(nil, hidden: 0)
        XCTAssertTrue(doc.setProcurement(.init(code: "Plate", source: .make), for: [body.id]))
        try check("Plate", hidden: 0)
        doc.setBodyVisibility(false, for: [body.id])
        try check("Plate", hidden: 1)
        doc.undo()
        try check("Plate", hidden: 0)
        doc.undo()
        try check(nil, hidden: 0)
        doc.redo()
        try check("Plate", hidden: 0)
        doc.redo()
        try check("Plate", hidden: 1)
    }

    // MOD-120. A batch edit must refresh mass and cost without modifying a retained snapshot.
    @MainActor func testBulkPricingAndDensityFollowSnapshot() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        let grid = try RectangularCutPattern(columns: 5, rows: 2, columnSpacing: 10, rowSpacing: 8)
        try await add(.bodyPattern(try .init(plane: .xy, pattern: .rectangular(grid))),
                      inputs: [.target(seed.version)], to: history)
        let original = history.current
        let members = Set(original.active.keys)
        let initial = PartsList.build(from: original)
        var screw = PartProcurement(code: "Hardware", source: .buy)
        screw.unitPrice = 0.10
        XCTAssertTrue(try history.setProcurement(screw, for: members))
        XCTAssertFalse(try history.setProcurement(screw, for: members))
        let order = ProcurementList(part: history.current)
        XCTAssertEqual(order.rows.count, 1)
        XCTAssertEqual(order.rows.first?.quantity, 10)
        XCTAssertEqual(order.pricedSubtotalUSD, 1)
        XCTAssertEqual(order.rows.first?.subtotalUSD, order.pricedSubtotalUSD)
        XCTAssertTrue(try history.setBodyDensity(7_850, for: members))
        let current = PartsList.build(from: history.current)
        XCTAssertEqual(try XCTUnwrap(current.totalMassKg), 240e-9 * 7_850, accuracy: 1e-12)
        XCTAssertEqual(PartsList.build(from: original), initial)
        XCTAssertEqual(ProcurementList(part: original).unassignedQuantity, 10)
        history.undo()
        XCTAssertEqual(PartsList.build(from: history.current).totalMassKg, initial.totalMassKg)
    }

    func testInvalidSourceFieldsNeverEnterTheOrder() throws {
        for fields in [#""unitPrice":-1"#, #""supplierURL":"file:///tmp/test""#, #""lengthAxis":"x""#,
                       #""currency":"XYZ""#, #""unitPrice":null"#, #""description":"two\nlines""#] {
            let data = Data(("{\"source\":\"buy\",\"code\":\"A\"," + fields + "}").utf8)
            XCTAssertThrowsError(try JSONDecoder().decode(PartProcurement.self, from: data))
        }
    }
}
