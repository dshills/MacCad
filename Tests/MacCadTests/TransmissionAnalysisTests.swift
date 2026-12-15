import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class TransmissionAnalysisTests: XCTestCase {
    private var sample: [String:Double] { Dictionary(uniqueKeysWithValues: TransmissionAnalysis.fields.map { ($0.key, $0.sample) }) }

    @MainActor func testTorqueLoadAndThermalMargin() throws {
        var inputs = sample
        inputs["positionMM"] = 90
        let answer = try MechanicalCalculation.transmission.evaluate(inputs)
        let v = answer.values
        XCTAssertEqual(try XCTUnwrap(v["outputTorqueNm"]), 43.32, accuracy:1e-10)
        XCTAssertEqual(v["outputRPM"],150)
        XCTAssertEqual(try XCTUnwrap(v["lostMotionDegrees"]), 0.0015*180/Double.pi, accuracy:1e-10)
        let load = 866.4/cos(20 * Double.pi/180)
        let d = load * pow(180.0,3) / (48 * 210000 * Double.pi * pow(40.0,4) / 64)
        XCTAssertEqual(try XCTUnwrap(v["leftRadialN"]), load/2, accuracy:1e-10)
        XCTAssertEqual(v["leftAxialN"],160)
        XCTAssertEqual(v["rightAxialN"],320)
        XCTAssertEqual(try XCTUnwrap(v["peakDeflectionMM"]), d, accuracy:1e-10)
        XCTAssertEqual(try XCTUnwrap(v["runningMarginMM"]), (40.06*1.000285 - 40*1.00066)/2-d, accuracy:1e-10)
        XCTAssertEqual(answer.trace.first?["deflectionMM"],0)
        XCTAssertEqual(answer.trace.last?["deflectionMM"],0)
        XCTAssertEqual(answer.trace.compactMap { $0["equivalentMPa"] }.max(),v["equivalentMPa"])
        XCTAssertNotEqual(try TransmissionDiagram.png(answer, fraction:1),try TransmissionDiagram.png(answer,fraction:0))
        inputs["thrustN"] = -500
        let reverse = try MechanicalCalculation.transmission.evaluate(inputs)
        XCTAssertEqual(reverse.values["leftAxialN"],500)
        XCTAssertEqual(reverse.values["rightAxialN"],0)
        for (key,bad) in ["shaftMM":0, "insideMM":40, "positionMM":180, "efficiency":1.1, "pressureDegrees":90] {
            inputs[key] = Double(bad)
            XCTAssertThrowsError(try MechanicalCalculation.transmission.evaluate(inputs))
            inputs[key] = sample[key]
        }
    }

    @MainActor func testRebindsEngineeringCasesAtToleranceCorners() async throws {
        typealias Object = MacCadMCP.Object
        let h = makeHistory()
        try await setParameters([.init(name:"seat",kind:.length,formula:try .init("40 mm",unit:.mm))],in:h)
        let sketch = try await add(Feature.rectSketch(.zero,Point2(10,6)),to:h)
        var feature = Feature.extrude(sketch.id,distance:40)
        feature.expressions = [.init(field:.amount,formula:try .init("seat",unit:.mm))]
        try await append(feature,to:h)
        var hot = sample
        hot.removeValue(forKey:"shaftMM")
        var cold = hot
        cold["shaftDeltaC"] = 0
        cold["boreDeltaC"] = 0
        let operating: Object = ["bindings":["shaftMM":"seat"],"cases":[["name":"cold","inputs":cold] as Object,["name":"hot","inputs":hot] as Object]]
        let args: Object = ["operatingCases":operating,
                            "deviations":[["name":"seat","lower":-0.01,"upper":0.04] as Object],
                            "constraints":[["metric":"runningMarginMM","minimum":0.005] as Object]]
        let snapshot = h.current
        let checks = try DesignChecks(.init(values:args), in:snapshot)
        let service = geometry
        let report = try await checks.assess(in:snapshot, geometry:service, requirePass:false) { manifest in
            try await PartHistory.evaluateParameters(manifest,from:snapshot,geometry:service)
        }
        XCTAssertFalse(report.passed)
        XCTAssertTrue(report.nominal.problems.isEmpty)
        XCTAssertEqual(report.nominal.loadResults?.count,2)
        XCTAssertEqual(report.nominal.values[.runningMarginMM],report.nominal.loadResults?.last?["runningMarginMM"] as? Double)
        XCTAssertEqual(report.corners.compactMap { $0["passed"] as? Bool },[true,false])
        XCTAssertEqual(h.current.evaluationID,snapshot.evaluationID)
        var oppositeLimit = args
        oppositeLimit["constraints"] = [["metric":"runningMarginMM","maximum":0.022] as Object]
        let upper = try DesignChecks(.init(values:oppositeLimit), in:snapshot)
        let measured = try await upper.measure(snapshot, geometry:service)
        XCTAssertEqual(measured.problems.count,1)
        XCTAssertEqual(measured.problems.first?.hasPrefix("cold ·"),true)
        var invalid = args
        invalid["operatingCases"] = nil
        XCTAssertThrowsError(try DesignChecks(.init(values:invalid), in:snapshot))
    }
}
