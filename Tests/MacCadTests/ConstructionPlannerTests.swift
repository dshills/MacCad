import XCTest
import MacCadCore
@testable import MacCad

/// MOD-76 · construction fit and assembly planning.
final class ConstructionPlannerTests: XCTestCase {
    func testPairedBearingStackAndStockLength() throws {
        let request = ConstructionPlanner.Request()
        let plan = try ConstructionPlanner.solve(request)
        XCTAssertEqual(plan.items.count,8)
        XCTAssertEqual(plan.items[1].lengthMM,4)
        XCTAssertEqual(plan.items[3].lengthMM,18.2,accuracy:1e-8)
        XCTAssertEqual(plan.runningGapMM,0.1,accuracy:1e-8)
        XCTAssertEqual(plan.housingGapMM,0.04,accuracy:1e-8)
        XCTAssertEqual(plan.overallMM,34)
        XCTAssertGreaterThanOrEqual(plan.threadProjectionMM,2 * request.screw.pitch)
        XCTAssertFalse(plan.passed)
    }

    func testFitsRejectThinWallsAndUnsafeProjection() throws {
        var request = ConstructionPlanner.Request()
        request.seat.boreMM = 10
        request.support = .bearing
        XCTAssertThrowsError(try ConstructionPlanner.solve(request))
        request.support = .automatic
        XCTAssertEqual(try ConstructionPlanner.solve(request).items.first?.role,.bushing)
        request.screw = .m8
        XCTAssertThrowsError(try ConstructionPlanner.solve(request))
        request.screw = .m4
        request.maxLengthMM = 10
        XCTAssertTrue(ConstructionPlanner.alternatives(request).isEmpty)
    }

    func testHubJunctionCoalescesButGapsAndShouldersDoNot() {
        typealias Seat = ConstructionPlanner.Seat
        let seats = ConstructionPlanner.mergeSeats([
            Seat(centerMM:[0,0,6],widthMM:12,face:3),
            Seat(centerMM:[0,0,13.5],widthMM:3,face:4),
            Seat(centerMM:[0,0,-1.5],widthMM:3,face:1),
            Seat(centerMM:[0,0,18],widthMM:4,face:5),
            Seat(centerMM:[0,0,21],boreMM:23,widthMM:2,face:6)
        ])
        XCTAssertEqual(seats.map(\.widthMM),[18,4,2])
        XCTAssertEqual(seats.first?.centerMM,[0,0,6])
    }

    @MainActor func testAxlePreviewAndBuildDoNotPlaceDuplicateHardware() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let rev = doc.part.package.manifest.revision
        var request = ConstructionPlanner.Request()
        request.reverse = true
        request.seat.plane = .xz
        let (plan, stock) = try await ConstructionPlanner.prepare(request,in:doc,at:rev,apply:false)
        XCTAssertTrue(plan.passed, plan.conflicts.joined())
        XCTAssertTrue(doc.part.active.isEmpty)
        XCTAssertEqual(stock.active.count,8)
        _ = try await ConstructionPlanner.prepare(request,in:doc,at:rev,apply:true)
        let next = doc.part.package.manifest.revision
        XCTAssertNotEqual(next,rev)
        let (blocked,_) = try await ConstructionPlanner.prepare(request,in:doc,at:next,apply:false)
        XCTAssertFalse(blocked.passed)
        XCTAssertFalse(blocked.conflicts.isEmpty)
        XCTAssertEqual(doc.part.active.count,8)
    }
}
