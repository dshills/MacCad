import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ShapeStudyTests: XCTestCase {
    private var crown: SurfaceDesign {
        var points = [SIMD3<Double>]()
        for i in 0..<4 {
            for j in 0..<4 {
                let z = (1...2).contains(i) && (1...2).contains(j) ? 11.0 : 0
                points.append([Double(i*24), Double(j*12), z])
            }
        }
        return .init(cage:.init(degreeU:3,degreeV:3,columns:4,poles:points),depth:2)
    }

    func testCrownKeepsRimAndDrivenPolesAndBoundsTravel() throws {
        var options = ShapeStudy.Options()
        options.fixedPoles = [6]
        let old = try XCTUnwrap(crown.cage?.poles)
        for index in 1...options.count {
            let trial = try ShapeStudy.variant(crown,options,index:index)
            let poles = try XCTUnwrap(trial.cage?.poles)
            for (i,p) in poles.enumerated() {
                if ![6,9,10].contains(i) { XCTAssertEqual(p,old[i]) }
                XCTAssertEqual(p.x,old[i].x)
                XCTAssertEqual(p.y,old[i].y)
                XCTAssertLessThanOrEqual(abs(p.z-old[i].z),options.travelMM+1e-10)
            }
        }
        options.fixedPoles = [0]
        XCTAssertThrowsError(try ShapeStudy.variant(crown,options,index:1))
        options.fixedPoles = []
        options.travelMM = .nan
        XCTAssertThrowsError(try ShapeStudy.variant(crown,options,index:1))
    }

    func testBoundCageFollowsBeamAndRejectsStaleIndex() throws {
        let field = Feature.Parameters.spatial(.surface(crown))
        let formula = try ParameterFormula("beam * 0.25",unit:.mm,locale:Locale(identifier:"en_US_POSIX"))
        let parameters = ["beam":ParameterValue(kind:.length,value:160)]
        let edit = try field.resolving([.init(field:.stationCoordinate(16,1),formula:formula)],parameters:parameters)
        guard case .spatial(.surface(let panel)) = edit else { return XCTFail() }
        XCTAssertEqual(panel.cage?.poles.last,[72,40,0])
        XCTAssertThrowsError(try field.resolving([.init(field:.stationCoordinate(17,1),formula:formula)],parameters:parameters))
    }

    func testRanksMeasuredSolidsByScoreAndExplainsRejections() async throws {
        var options = ShapeStudy.Options()
        options.goal = .mass
        let service = geometry
        let report = try await ShapeStudy.solve(crown,options:options,geometry:service)
        let scores = try report.rankedIndices.map { try XCTUnwrap(report.trials[$0-1].metrics).massGrams }
        XCTAssertEqual(scores.count,options.count)
        XCTAssertEqual(scores,scores.sorted())
        XCTAssertEqual(report.baseline.massGrams,report.baseline.volumeMM3*0.00065,accuracy:1e-8)
        options.minVolumeMM3 = 1e12
        options.count = 1
        let below = try await ShapeStudy.solve(crown,options:options,geometry:service)
        XCTAssertTrue(below.rankedIndices.isEmpty)
        XCTAssertTrue(try XCTUnwrap(below.trials.first?.rejection).contains("volume"))
        options.minVolumeMM3 = 0
        options.maxExtentChangeMM = 0.005
        let constrained = try await ShapeStudy.solve(crown,options:options,geometry:service)
        XCTAssertTrue(try XCTUnwrap(constrained.trials.first?.rejection).contains("dimensions"))
        options.fixedPoles = [6,7,10,11]
        let locked = try await ShapeStudy.solve(crown,options:options,geometry:service)
        XCTAssertNil(locked.trials.first?.metrics)
        XCTAssertTrue(try XCTUnwrap(locked.trials.first?.rejection).contains("distinct"))
    }
}
