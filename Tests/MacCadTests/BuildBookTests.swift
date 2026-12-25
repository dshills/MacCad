import PDFKit
import XCTest
@testable import MacCad
import MacCadCore
import MacCadSketch

final class BuildBookTests: XCTestCase {
    // DRAW-23, MOD-120. The kit, hidden inventory and stock respond to edits.
    @MainActor func testBuildBookTracksGroupedHardwareAndReverseExplodedSequence() async throws {
        let (history, rail, _) = try await makeStockHistory(size: Point2(80, 15), thickness: 6)
        let (_, capFeature) = try await makeStock(in: history, size: Point2(13, 10), origin: Point2(84, 0), thickness: 6)
        let (_, pinFeature) = try await makeStock(in: history, size: Point2(4, 4), origin: Point2(100, 0), thickness: 12)
        let cap = try bodyFor(capFeature.id, in: history), pin = try bodyFor(pinFeature.id, in: history)
        var buy = PartProcurement(code: "Latch", source: .buy)
        buy.group = "Latch-L"; buy.unitPrice = 4.20
        _ = try history.setProcurement(buy, for: [cap.id, pin.id])
        _ = try history.setBodyVisibility(false, for: [pin.id])
        let first = try BuildBook(part: history.current, title: "Fixture")
        XCTAssertEqual(first.guide.sequence, "Purchasing rows")
        XCTAssertEqual(first.guide.unassigned, 1)
        XCTAssertEqual(first.guide.hidden, 1)
        XCTAssertEqual(first.guide.pricedSubtotalUSD, 4.20)
        XCTAssertEqual(first.guide.steps.count, 2)

        var cut = PartProcurement(code: "R1", source: .cut)
        cut.lengthAxis = .x
        _ = try history.setProcurement(cut, for: [rail.id])
        let groups = try ExplodedViewLayout(groups: [
            .init(name: "Keeper", bodyIDs: [pin.id], direction: SIMD3(1,0,0), distance: 25),
            .init(name: "Cover", bodyIDs: [cap.id], direction: SIMD3(0,0,1), distance: 10)])
        _ = try history.saveExplodedView(groups)
        let book = try BuildBook(part: history.current, title: "Fixture")
        XCTAssertEqual(book.guide.steps.map(\.label), ["Base assembly", "Cover", "Keeper"])
        XCTAssertEqual(book.guide.steps.flatMap(\.members), [rail.id, cap.id, pin.id])
        XCTAssertEqual(book.guide.steps.last?.offsetMM, SIMD3(25,0,0))
        XCTAssertEqual(book.guide.unassigned, 0)
        XCTAssertGreaterThan(book.guide.revision, first.guide.revision)
        XCTAssertEqual(try XCTUnwrap(book.order.rows.first?.lengthMM), 80, accuracy: 0.001)
        XCTAssertTrue(book.files.contains("Cut.csv"))
        XCTAssertFalse(first.files.contains("Cut.csv"))
        XCTAssertThrowsError(try BuildBook(part: history.current, title: "Fixture", templateItems: [2,2]))
        XCTAssertThrowsError(try BuildBook(part: history.current, title: "Fixture", templateItems: [4]))
    }

    // DRAW-23. Check the printed scale and the actual PDF and ZIP bytes.
    @MainActor func testTemplateBookAndStaleExportLeaveNoPartialFiles() async throws {
        let service = geometry
        let (history, _, _) = try await makeStockHistory(size: Point2(25, 80), thickness: 10, geometry: service)
        let book = try BuildBook(part: history.current, title: "Rail", templateItems: [1])
        let t = try await book.template(item: 1, geometry: service)
        XCTAssertEqual(t.view, "Top")
        XCTAssertEqual(t.bounds.height, 80, accuracy: 0.001)
        let ticket = ShopDrawingExportTicket()
        let data = try await book.pdf(geometry: service, ticket: ticket)
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        XCTAssertEqual(pdf.pageCount, 6)
        XCTAssertTrue(try XCTUnwrap(pdf.page(at: 5)?.string).contains("50 mm"))
        let url = try temporaryFolder().appendingPathComponent("Kit.zip")
        try await book.write(data, to: url, overwrite: false, geometry: service, ticket: ticket)
        let bytes = try Data(contentsOf: url)
        for name in book.files { XCTAssertNotNil(bytes.range(of: Data(name.utf8))) }
        XCTAssertNotNil(bytes.range(of: Data("ISO-10303-21".utf8)))
        ticket.stop(.drawingChanged)
        do {
            try await book.write(Data(), to: url, overwrite: true, geometry: service, ticket: ticket)
            XCTFail("A stale ticket replaced the package")
        } catch ShopDrawingExportTicket.Interruption.drawingChanged { }
        XCTAssertEqual(try Data(contentsOf: url), bytes)

        let (large, _, _) = try await makeStockHistory(size: Point2(300, 200), thickness: 10, geometry: service)
        let oversize = try BuildBook(part: large.current, title: "Oversize", templateItems: [1])
        do {
            _ = try await oversize.template(item: 1, geometry: service)
            XCTFail("Silent rescaling would create a false template")
        } catch { XCTAssertTrue(error.localizedDescription.contains("larger sheet")) }
    }
}
