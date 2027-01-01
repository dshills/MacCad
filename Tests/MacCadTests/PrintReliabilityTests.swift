import XCTest
import MacCadCore
import MacCadPersistence
import MacCadSketch
@testable import MacCad

// MOD-173 · Reproducible fit estimates from actual packed axes and paired readings.
final class PrintReliabilityTests: XCTestCase {
    typealias Study = PrintReliability
    func testSharedScaleCancelsAndFeedbackDoesNotApplyCouponTwice() throws {
        var q = Study.Request(bodies:[CADID(),CADID()], nominalGapMM:0.4, firstLayerSides:2)
        let sample = PrinterFingerprint.Reading(outsideMM:0.04,holeMM:-0.12,footMM:0.02,xPercent:-1,yPercent:1,zPercent:0)
        let trial = PrinterFingerprint.Feedback(kind:"rotating",nominalGapMM:0.4,measuredGapMM:0.32,passed:true)
        let rows = Study.errors(q,nominal:0.4,axes:[0,0],readings:[sample],feedback:[trial])
        XCTAssertEqual(rows[0].total,-0.124,accuracy:1e-10)
        XCTAssertEqual(rows[1].total,-0.08,accuracy:1e-10)
        let turned = Study.errors(q,nominal:0.4,axes:[0,1],readings:[sample],feedback:[])
        XCTAssertEqual(turned[0].total,-0.224,accuracy:1e-10)
        q.kind = .gear
        let gear = Study.errors(q,nominal:0.4,axes:[2,2],readings:[sample],feedback:[])
        XCTAssertEqual(gear[0].total,-0.08,accuracy:1e-10)
        q.bodies.removeLast()
        XCTAssertThrowsError(try q.validate())
        q.firstLayerSides = 0
        q.kind = .sliding
        q.spanMM = 58
        // A purchased 58 mm lens barrel cannot shrink along with the printed cap.
        let cap = Study.errors(q,nominal:0.4,axes:[0],readings:[sample],feedback:[])
        XCTAssertEqual(cap[0].total,-0.354,accuracy:1e-10)
        q.replay = 10001
        XCTAssertThrowsError(try q.validate())
    }

    func testBoundedCorrectionBothDirectionsAndPinTransfer() throws {
        var q = Study.Request(bodies:[CADID()],nominalGapMM:0.2,minimumMM:0.15,maximumMM:0.35,
                              parameter:"pin",control:.pin)
        let rows = [Study.ErrorRow(scale:0,feature:-0.15,spread:0,actual:false)]
        let positive = Study.proposedDelta(q,nominal:0.2,rows:rows)
        XCTAssertEqual(positive,0.1,accuracy:1e-9)
        XCTAssertEqual(Study.proposedDelta(q,nominal:0.75,rows:rows),-0.25,accuracy:1e-9)
        q.limitMM = 0.02
        XCTAssertEqual(Study.proposedDelta(q,nominal:0.2,rows:rows),0)
        let changed = try Study.mapped(q,delta:positive,values:["pin":9,"housing":47])
        XCTAssertEqual(changed,["pin":8.8,"housing":47])
        XCTAssertThrowsError(try Study.mapped(q,delta:positive,values:[:]))
    }

    @MainActor func testPlanRepackUnknownProfilesAndEmpiricalFeedback() async throws {
        let p = PrinterProfile("Tiny",60,50,32)
        let solid = try await geometry.box(width:38,depth:42,height:8)
        let a = PrintStudio.Body(id:CADID(),name:"Fixture",solid:solid,properties:try await geometry.properties(of:solid))
        let plan = try await PrintStudio.plan([a],printer:p,orientation:.upright,geometry:geometry)
        let q = Study.Request(bodies:[a.id],nominalGapMM:0.2,minimumMM:0.19,replay:91)
        var library = Study.directions.map { PrinterFingerprint(profile:p,orientation:$0) }
        let root = try temporaryFolder()
        let fail = PrinterFingerprint.Feedback(kind:"rotating",nominalGapMM:0.2,measuredGapMM:-0.08,passed:false)
        let other = PrinterFingerprint.Feedback(kind:"gear",nominalGapMM:0.2,measuredGapMM:0.2,passed:true)
        try library[0].append(readings:Study.practice(.upright),feedback:[fail,other],root:root)
        let comparison = try await Study.compare(q,nominal:0.2,measured:nil,names:["Fixture"],plan:plan,
                                                 library:library,values:[:],demonstration:false)
        XCTAssertEqual(comparison.candidates.count,6)
        let active = try XCTUnwrap(comparison.candidates.first(where: { $0.orientation == .upright }))
        XCTAssertEqual(active.printerAxes,[1])
        XCTAssertEqual(active.trials,1)
        XCTAssertEqual(active.successfulTrials,0)
        XCTAssertEqual(active.lot?.selected.index,91)
        XCTAssertEqual(active.lot?.tight,10000)
        XCTAssertEqual(active.risk,.likelyFailure)
        XCTAssertGreaterThan(try XCTUnwrap(active.correction).validation.passed,9000)
        XCTAssertTrue(comparison.candidates.filter { $0.orientation != .upright }.allSatisfy { $0.lot == nil && $0.risk == .unknown })
        XCTAssertTrue(comparison.candidates.contains { !$0.fits })
    }
}
