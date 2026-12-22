import MacCadCore
import MacCadSketch
import XCTest
import simd
@testable import MacCad

/// MOD-69 · Motion Designer fits world coordinates in mm and replays
/// the same path through the independent constrained assembly solver.
final class MotionSynthesisTests: XCTestCase {
    typealias Solver = MotionSynthesis

    // MOD-72 · Time is an independent design input. A dwell is a repeated point.
    func testInversePhasesAndConstructionLimits() throws {
        var input = Solver.Request(path:[[0,0],[36,0],[36,0]],families:[.crankSlider],
                                   objective:.fabrication,samples:72,phasesDegrees:[0,90,180])
        let stroke = try XCTUnwrap(Solver.search(input).first)
        XCTAssertEqual(stroke.frames[9].target.x,18,accuracy:1e-8)
        XCTAssertEqual(stroke.frames[27].target.x,36,accuracy:1e-8)
        XCTAssertEqual(stroke.frames[54].target.x,18,accuracy:1e-8)
        XCTAssertGreaterThan(stroke.fabricationPenalty,0)
        XCTAssertGreaterThan(stroke.stockLengthMM,stroke.crankMM)
        input.minPinMM = 300
        XCTAssertTrue(try Solver.search(input).isEmpty)
        input.minPinMM = 0
        for bad in [[0,90,90],[0,120,30],[0,45,360],[20,40,80],[0,180]] as [[Double]] {
            input.phasesDegrees = bad
            XCTAssertThrowsError(try Solver.search(input))
        }
    }

    func testCoordinatedRotorChainReplaysTimedTrace() throws {
        for spiral in [false,true] {
            let request = Solver.Request.harmonograph(spiral:spiral)
            let d = try XCTUnwrap(Solver.search(request).first)
            XCTAssertFalse(d.hasPassiveJoints)
            XCTAssertEqual(d.linkCount,spiral ? 8 : 4)
            XCTAssertEqual(d.linkCount,d.hingeRatios.count)
            XCTAssertLessThan(d.maxErrorMM,spiral ? 0.75 : 1e-7)
            let assembly = Solver.Assembly(d)
            let graph = assembly.graph(ids:assembly.parts.map { _ in CADID() })
            let solved = try graph.run(XCTUnwrap(graph.study))
            XCTAssertNil(solved.stop)
            XCTAssertEqual(solved.frames.count,d.frames.count+1)
            for (i,f) in solved.frames.enumerated() {
                let tip = try XCTUnwrap(f.trace)
                let fit = d.frames[i % d.frames.count]
                XCTAssertLessThan(simd_distance(Solver.P(tip.x,tip.y),fit.point),0.002)
            }
        }
    }

    func testSliderRetracesStraightStrokeWithStationaryEndsAndSpeedScaling() throws {
        var request = Solver.Request(path: [[12,18], [12,18], [12,60]], families: [.crankSlider])
        let d = try XCTUnwrap(Solver.search(request).first)
        XCTAssertEqual(d.crankMM, 21, accuracy: 1e-6)
        XCTAssertLessThan(d.maxErrorMM, 1e-6)
        XCTAssertEqual(d.frames[0].point.y, 18, accuracy: 1e-6)
        XCTAssertEqual(d.frames[36].point.y, 60, accuracy: 1e-6)
        XCTAssertNil(d.frames[0].advantage)
        XCTAssertNil(d.frames[36].advantage)
        XCTAssertEqual(try XCTUnwrap(d.frames[18].advantage), 1, accuracy: 1e-5)
        request.rpm *= 2
        let fast = try XCTUnwrap(Solver.search(request).first)
        XCTAssertEqual(fast.peakSpeedMMs, d.peakSpeedMMs * 2, accuracy: 1e-8)
        XCTAssertEqual(fast.peakAccelerationMMs2, d.peakAccelerationMMs2 * 4, accuracy: 1e-8)
        request.maxSpanMM = 10
        let report = try Solver.analyze(request)
        XCTAssertTrue(report.candidates.isEmpty)
        XCTAssertFalse(report.diagnostics.isEmpty)
        request.path = [[0,0], [0,0]]
        XCTAssertThrowsError(try Solver.search(request))
        request.path = [[0,0], [.nan, 15]]
        XCTAssertThrowsError(try Solver.search(request))
    }

    @MainActor func testEveryFamilyBuildsAsOneEditAndReplaysItsFittedPath() async throws {
        let designs = try await Task.detached { try Solver.search(.init(samples: 36)) }.value
        XCTAssertEqual(Set(designs.map(\.family)), Set(Solver.Request().families))
        XCTAssertEqual(designs.map(\.score), designs.map(\.score).sorted())
        for (i,d) in designs.enumerated() {
            let doc = try makeDocument()
            defer { doc.cancelOperations() }
            let source = doc.part.package.manifest
            XCTAssertLessThan(d.rmsErrorMM, 1.5)
            XCTAssertGreaterThanOrEqual(d.minTransmissionDegrees, 15)
            XCTAssertLessThanOrEqual(d.spanMM, 500)
            let version = source.revision
            if i == 0 {
                try await Solver.install(d, in: doc, revision: version, preview: true)
                XCTAssertEqual(doc.part.package.manifest, source)
            }
            try await Solver.install(d, in: doc, revision: version, preview: false)
            let graph = try XCTUnwrap(doc.part.package.manifest.mechanism)
            XCTAssertEqual(graph.groups.count, d.linkCount)
            let study = try XCTUnwrap(graph.study)
            let result = try await Task.detached { try graph.run(study) }.value
            XCTAssertNil(result.stop)
            XCTAssertEqual(result.frames.count, d.frames.count + 1)
            for (j,pose) in result.frames.enumerated() {
                let fitted = d.frames[j % d.frames.count]
                let tip = try XCTUnwrap(pose.trace)
                XCTAssertLessThan(simd_distance(Solver.P(tip.x, tip.y), fitted.point), 1e-4)
                for link in fitted.links {
                    for p in [link.start, link.end] {
                        XCTAssertGreaterThanOrEqual((p - d.minimum).min(), -1e-6)
                        XCTAssertLessThanOrEqual((p - d.maximum).max(), 1e-6)
                    }
                }
            }
            doc.undo()
            XCTAssertTrue(doc.part.package.manifest.features.isEmpty)
            XCTAssertNil(doc.part.package.manifest.mechanism)
        }
    }

    func testFrameOrientationAndMinimumTransmissionAreIndependentOfTheDrawingPlane() throws {
        for plane in [DatumPlane.xz, .yz] {
            let input = Solver.Request(path: [[0,0],[32,8]], plane: plane, families: [.crankSlider],
                                       samples: 24, minTransmissionDegrees: 60)
            let candidate = try XCTUnwrap(Solver.search(input).first)
            let assembly = Solver.Assembly(candidate)
            let graph = assembly.graph(ids: assembly.parts.map { _ in CADID() })
            let result = try graph.run(XCTUnwrap(graph.study))
            XCTAssertNil(result.stop)
            let tip = try XCTUnwrap(result.frames[12].trace)
            let basis = SketchFrame(plane)
            XCTAssertEqual(simd_dot(basis.xDirection, tip), 32, accuracy: 1e-4)
            XCTAssertEqual(simd_dot(basis.yDirection, tip), 8, accuracy: 1e-4)
        }
    }
}
