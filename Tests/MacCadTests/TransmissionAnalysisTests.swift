import XCTest
import Metal
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class TransmissionAnalysisTests: XCTestCase {
    private var sample: [String:Double] { Dictionary(uniqueKeysWithValues: TransmissionAnalysis.fields.map { ($0.key, $0.sample) }) }

    @MainActor func testAnimatedMetalStripFollowsSolvedBendAndStress() throws {
        XCTAssertNil(TransmissionMetal(device:nil))
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("Metal is unavailable.") }
        let renderer = try XCTUnwrap(TransmissionMetal(device:device))
        let report = try MechanicalCalculation.transmission.evaluate(sample)
        let peak = try XCTUnwrap(report.values["peakDeflectionMM"])
        let span = try XCTUnwrap(report.trace.last?["xMM"])
        let wheel = try XCTUnwrap(report.values["wheelPositionMM"])
        let strip = try XCTUnwrap(renderer.strip(report))
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm, width:600, height:320, mipmapped:false)
        descriptor.usage = [.renderTarget]
        descriptor.storageMode = .shared
        let texture = try XCTUnwrap(device.makeTexture(descriptor:descriptor))
        XCTAssertNil(renderer.encode(strip, fraction:1.1, into:texture))
        for fraction in [0.0,0.5,1.0] {
            let command = try XCTUnwrap(renderer.encode(strip, fraction:fraction, into:texture))
            command.commit()
            command.waitUntilCompleted()
            XCTAssertEqual(command.status,.completed)
            var bytes = [UInt8](repeating:0,count:600*320*4)
            bytes.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow:600*4, from:MTLRegionMake2D(0,0,600,320), mipmapLevel:0)
            }
            XCTAssertEqual(bytes[3],0)
            for row in report.trace.dropFirst().dropLast() {
                let station = try XCTUnwrap(row["xMM"])
                let bend = try XCTUnwrap(row["deflectionMM"])
                let x = Int(50+500*station/span)
                let opaque = (115..<205).filter { bytes[4*($0*600+x)+3] > 127 }
                let low = try XCTUnwrap(opaque.first), high = try XCTUnwrap(opaque.last)
                let center = Double(low+high+1)/2
                XCTAssertEqual(center, 138+49*fraction*bend/peak, accuracy:1)
                XCTAssertEqual(Double(opaque.count),11,accuracy:1)
                if station == wheel {
                    let i = 4*(Int(center)*600+x)
                    if fraction == 0 { XCTAssertGreaterThan(bytes[i],bytes[i+2]) }
                    if fraction == 1 { XCTAssertGreaterThan(bytes[i+2],bytes[i]) }
                }
            }
        }
    }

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
