import XCTest
import simd
@testable import MacCad

final class LinkageSynthesisTests: XCTestCase {
    func testInverseSynthesisClosesAndHitsBothLimitsWithoutBranchChanges() throws {
        var request = LinkageSynthesis.Request()
        for order in LinkageSynthesis.Objective.allCases {
            request.objective = order
            let options = try LinkageSynthesis.search(request)
            XCTAssertEqual(options.count,3)
            XCTAssertEqual(options.map { $0.score(order) }, options.map { $0.score(order) }.sorted())
            for d in options {
                var angles = [Double]()
                var maxError = 0.0
                for i in 0...1440 {
                    let p = d.points(.pi*Double(i)/720)
                    maxError = max(maxError,abs(simd_distance(p[1],p[2])-d.couplerMM),
                                   abs(simd_distance(p[2],p[3])-d.rockerMM))
                    let v = p[2]-p[3]
                    angles.append(atan2(v.y,v.x)*180 / .pi)
                }
                XCTAssertLessThan(maxError,1e-8)
                XCTAssertEqual(angles.max()! - angles.min()!,request.strokeDegrees,accuracy:0.002)
                XCTAssertLessThanOrEqual(d.crankMM,request.maxCrankMM)
                XCTAssertGreaterThanOrEqual(d.pinClearanceMM,request.clearanceMM)
                XCTAssertGreaterThanOrEqual(d.minTransmissionDegrees,request.minTransmissionDegrees)
            }
        }
        request.maxCrankMM = 1
        XCTAssertTrue(try LinkageSynthesis.search(request).isEmpty)
        request.groundMM = .infinity
        XCTAssertThrowsError(try LinkageSynthesis.search(request))
    }
}
