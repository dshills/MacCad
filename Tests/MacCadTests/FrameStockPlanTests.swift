import XCTest
import MacCadCore
import MacCadSketch
import PDFKit
@testable import MacCad

final class FrameStockPlanTests: XCTestCase {
    private func piece(_ length: Double, _ width: Double = 8, wall: Double? = nil) throws -> FramePiece {
        let member = FrameMember(width:width,wall:wall)
        return FramePiece(featureID:CADID(),bodyID:CADID(),source:CADID(),name:" =DANGER,\"!",
                          member:member,cut:try member.cut(on:[[0,0,0],[length,0,0]]))
    }

    func testSearchImprovesBestFitWithoutOverstatingProofWhenBudgetRunsOut() throws {
        let lengths = [6,5,3,2,2,2]
        var budget = 1
        let fast = FrameStockPlan.pack(lengths,capacity:10,budget:&budget)
        XCTAssertEqual(fast.bins.count,3)
        XCTAssertEqual(fast.bound,2)
        let pieces = try lengths.map { try piece(Double($0)*10-2) }
        let settings = FrameStockPlan.Settings(stockMM:110,kerfMM:2,trimMM:5,reuseMM:0,copies:1)
        let p = try FrameStockPlan(pieces,bodies:[],revision:8,settings:settings)
        XCTAssertEqual(p.bars.count,2)
        XCTAssertTrue(p.minimumProven)
        XCTAssertEqual(Set(p.bars.flatMap { $0.cuts.map(\.featureID) }),Set(pieces.map(\.id)))
        XCTAssertEqual(p.blankMM,188)
        XCTAssertEqual(p.wasteMM,32)
        for bar in p.bars {
            XCTAssertFalse(bar.reusable)
            XCTAssertEqual(bar.cuts.first?.startMM,5)
            XCTAssertEqual(bar.cuts.last?.stopMM,103)
            for (a,b) in zip(bar.cuts,bar.cuts.dropFirst()) { XCTAssertEqual(a.stopMM+2,b.startMM) }
        }
        XCTAssertTrue(String(decoding:p.csv,as:UTF8.self).contains("\"'=DANGER,\"\"!\""))
    }

    func testStockSeparationRoundUpOffcutsAndPagination() throws {
        let pieces = try [piece(19.99999),piece(20),piece(20),piece(20,9)]
        let records = [BodyRecord(id:pieces[1].bodyID,name:"2",appearance:.steel),
                       BodyRecord(id:pieces[2].bodyID,name:"3",densityKgM3:2700)]
        let s = FrameStockPlan.Settings(stockMM:500,kerfMM:1,trimMM:5,reuseMM:70,copies:20)
        let plan = try FrameStockPlan(pieces,bodies:records,revision:72,settings:s)
        XCTAssertEqual(plan.bars.count,4)
        XCTAssertEqual(plan.sections.count,4)
        XCTAssertEqual(plan.reusableMM,280)
        XCTAssertEqual(plan.wasteMM,120)
        XCTAssertEqual(plan.bars[0].cuts.last?.copy,20)
        XCTAssertEqual(plan.bars[0].cuts[0].blankMM,20)
        let pdf = try XCTUnwrap(PDFDocument(data:plan.pdf()))
        XCTAssertEqual(pdf.pageCount,8)
        XCTAssertTrue(pdf.page(at:7)?.string?.contains("#20") == true)
    }

    func testZeroWallSharesStockWithOmittedWall() throws {
        let pieces = try [piece(100,20),piece(100,20,wall:0)]
        let s = FrameStockPlan.Settings(stockMM:500,kerfMM:2,trimMM:5,reuseMM:0,copies:1)
        let plan = try FrameStockPlan(pieces,bodies:[],revision:1,settings:s)
        XCTAssertEqual(plan.sections.count,1)
        XCTAssertEqual(plan.bars.count,1)
        let tube = try FrameStockPlan(pieces + [piece(100,20,wall:2)],bodies:[],revision:1,settings:s)
        XCTAssertEqual(tube.sections.count,2)
    }

    func testRejectInvalidAllowancesAndUncuttableStock() throws {
        let pieces = try [piece(100.0001)]
        for (stock,kerf,trim,count) in [(112.0,2.0,5.0,1),(200,-1,0,1),(200,1,100,1),(200,1,1,101),
                                        (200,Double.nan,1,1),(200,1,0.0005,1)] {
            XCTAssertThrowsError(try FrameStockPlan(pieces,bodies:[],revision:0,
                settings:.init(stockMM:stock,kerfMM:kerf,trimMM:trim,reuseMM:0,copies:count)))
        }
    }
}
