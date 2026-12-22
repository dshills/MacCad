import XCTest
import MacCadCore
import MacCadSketch
import simd
@testable import MacCad

final class FlexibleMotionTests: XCTestCase {
    // MOD-85. Verify the neutral line and the static balance independently.
    func testIdlerBalancesSpringAtFixedLength() throws {
        var p = FlexibleMotion()
        let length = try XCTUnwrap(p.frame(0).beltLengthMM)
        for a in stride(from:-180.0, through:360, by:15) {
            let f = try p.frame(a)
            let idler = f.stations[2].center
            XCTAssertEqual(f.beltLengthMM!, length, accuracy:1e-7)
            XCTAssertEqual(f.stations[0].angle,a * .pi / 180,accuracy:1e-8)
            XCTAssertEqual(f.springLengthMM!+idler.y,p.liftMM+50,accuracy:1e-6)
            var vertical = 0.0
            for i in 0...1 {
                let v = idler-f.stations[i].center
                let r = f.stations[i].size-p.idlerMM
                vertical += sin(atan2(v.y,abs(v.x))-asin(r/simd_length(v)))
            }
            XCTAssertEqual(vertical*f.tensionN!,f.springForceN!,accuracy:1e-6)
        }
        XCTAssertEqual(try p.frame(90).idlerHeightMM!,52.53874,accuracy:1e-4)
        p.travelMM = 12
        XCTAssertThrowsError(try p.validate())
    }

    func testChainPitchAndTangentHandoff() throws {
        var p = FlexibleMotion(kind:.chain)
        for angle in [-351.0, -9, 9, 81, 171] {
            let before = try p.frame(angle-1e-5).stations
            let after = try p.frame(angle+1e-5).stations
            for i in stride(from:2,to:before.count,by:2) {
                let pin = before[i+1].center
                let next = before[i+3 < before.count ? i+3 : 3].center
                XCTAssertEqual(simd_distance(pin,next),p.pitchMM,accuracy:1e-9)
                XCTAssertEqual(simd_distance((pin+next)/2,before[i].center),0,accuracy:1e-9)
                XCTAssertLessThan(simd_distance(pin,after[i+1].center),0.0001)
            }
        }
        p.teeth = 19
        XCTAssertThrowsError(try p.frame(0))
    }

    func testFlexuresKeepTheirDevelopedLength() throws {
        var tine = FlexibleMotion(kind:.tine)
        let spring = FlexibleMotion(kind:.spring)
        for a in [-90.0,0,30,79.4,90] {
            let y = tine.travelMM*sin(a * .pi / 180)
            let f = try tine.frame(a)
            XCTAssertEqual(f.tipTravelMM!,y,accuracy:1e-7)
            XCTAssertEqual(f.stations.reduce(0) { $0+$1.size },tine.lengthMM,accuracy:1e-7)
            let g = try spring.frame(a)
            XCTAssertEqual(g.springForceN!,(20+y)*spring.springRate,accuracy:1e-7)
            XCTAssertTrue(g.stations.filter{$0.shape == .fold}.allSatisfy{abs($0.size-10)<1e-7})
        }
        tine.travelMM = 0.21*tine.lengthMM
        XCTAssertThrowsError(try tine.validate())
    }
}
