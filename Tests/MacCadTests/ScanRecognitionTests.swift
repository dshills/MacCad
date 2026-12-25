import MacCadCore
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class ScanRecognitionTests: XCTestCase {
    typealias Point = SIMD3<Double>

    private func scan(_ name: String) throws -> ScanCloud {
        try ScanCloud.load(examplesDirectory.appendingPathComponent("references/360-" + name))
    }

    /// MOD-136. Recover the Forma dock shoe as real constrained CAD and check
    /// that all four bores subtract material through the full measured depth.
    @MainActor func testFormasRoundedDockAndHolePatternRebuild() async throws {
        let report = try jsonRoundTrip(ScanRecognition.analyze(scan("shoe.obj"), toleranceMM: 0.01))
        let plate = try XCTUnwrap(report.candidates.first)
        XCTAssertEqual(plate.kind,"plate")
        XCTAssertEqual(plate.sizeMM,[60,38,6])
        XCTAssertEqual(plate.centerMM,[0,0,-11])
        XCTAssertEqual(try XCTUnwrap(plate.radiusMM),4,accuracy:1e-6)
        XCTAssertLessThan(plate.peakMM,1e-6)
        XCTAssertEqual(report.candidates.filter { $0.kind == "hole" }.count,4)
        let pattern = try XCTUnwrap(report.candidates.first { $0.kind == "pattern" })
        XCTAssertTrue(pattern.summary.contains("44 × 24"))
        XCTAssertThrowsError(try report.features(index:pattern.index,depthMM:6))
        let history = makeHistory()
        let features = try report.features(index:plate.index,depthMM:6)
        guard case .sketch(let sketch) = features.first?.parameters else { return XCTFail("No editable sketch") }
        _ = try solveConstrained(sketch.draft)
        try await append(features, to:history)
        let solid = try firstBody(in:history).scene.properties
        XCTAssertEqual(solid.volume,(60*38-64)*6,accuracy:1e-5)
        XCTAssertEqual(solid.minimum.z,-14,accuracy:1e-5)
        XCTAssertEqual(solid.maximum.z,-8,accuracy:1e-5)
    }

    /// MOD-136. Reject a blind counterexample and a torn mesh rather than
    /// manufacturing the same part from radically different evidence.
    func testPlateEvidenceAndRingPitch() throws {
        var torn = try scan("shoe.obj"), blind = torn
        torn.triangles.removeLast()
        for i in blind.points.indices {
            let p = blind.points[i]
            if p.z == -14 && simd_distance(Point2(p.x,p.y),[-22,-12]) < 3 { blind.points[i].z = -11 }
        }
        for scan in [torn, blind] {
            let report = try ScanRecognition.analyze(scan)
            XCTAssertFalse(report.candidates.contains { $0.kind == "plate" })
        }
        var ringScan = try scan("shoe.obj")
        // Rotate a square pitch to distinguish circular from aligned rectangular layouts.
        let centers: [Point2] = [[-22,-12],[-22,12],[22,-12],[22,12]]
        let targets: [Point2] = [[-12,0],[0,12],[0,-12],[12,0]]
        for i in ringScan.points.indices {
            let p = ringScan.points[i]
            if let k = centers.firstIndex(where: { simd_distance(Point2(p.x,p.y),$0) < 3 }) {
                let xy = Point2(p.x,p.y) - centers[k] + targets[k]
                ringScan.points[i] = Point(xy.x, xy.y, p.z)
            }
        }
        let ring = try ScanRecognition.analyze(ringScan)
        XCTAssertTrue(ring.candidates.contains { $0.kind == "pattern" && $0.summary.contains("Ø24 mm bolt circle") })
        XCTAssertThrowsError(try ScanRecognition.analyze(torn, axis:3))
        XCTAssertThrowsError(try ScanRecognition.analyze(torn, toleranceMM:.nan))
        XCTAssertThrowsError(try ScanRecognition.analyze(torn, regionMinMM:.zero))
    }

    /// MOD-136. In XZ the extrusion points down Y. Restrict the region to a
    /// single round and verify the recovered extrusion starts at the correct end.
    func testCroppedCylinderOnNegativeNormal() throws {
        var cloud = try scan("shoe.obj")
        cloud.points = cloud.points.map { Point($0.x, $0.z, $0.y) }
        let result = try ScanRecognition.analyze(cloud, axis:1, regionMinMM:[19,-15,9], regionMaxMM:[25,-7,15])
        let cylinder = try XCTUnwrap(result.candidates.first { $0.kind == "cylinder" })
        XCTAssertEqual(try XCTUnwrap(cylinder.radiusMM),2,accuracy:1e-6)
        let features = try result.features(index:cylinder.index,depthMM:6)
        guard case .sketch(let sketch) = features.first?.parameters else { return XCTFail("Missing sketch") }
        XCTAssertEqual(sketch.frame.normal,[0,-1,0])
        XCTAssertEqual(sketch.planeOffset,8,accuracy:1e-7)
        XCTAssertEqual(result.sampleCount,48)
        XCTAssertFalse(result.candidates.contains { $0.kind == "sphere" },
                       "Two rims fit a sphere, but the connecting walls rule it out.")
    }

    /// MOD-136. Registered samples extend the observed surface by ten mm.
    func testFormasMatchedGripScans() throws {
        let initial = try scan("grip.xyz")
        let joined = try initial.merged(with: scan("grip-second.ply"),
            source: [[10,5,14],[30,5,13],[10,25,9]], target: [[0,0,12],[20,0,11],[0,20,7]])
        XCTAssertLessThan(joined.rmsMM, 1e-8)
        for (observation,width) in [(initial,80.0),(joined.cloud,90.0)] {
            let fit = try XCTUnwrap(ScanRecognition.analyze(observation,toleranceMM:0.2).candidates.first)
            let surface = try XCTUnwrap(fit.surface)
            XCTAssertEqual(surface.width,width,accuracy:1e-7)
            XCTAssertLessThan(fit.peakMM,1e-7)
            XCTAssertEqual(try surface.probe(atU:40/width,atV:0.5).positionMM.z,12,accuracy:1e-7)
        }
    }

    /// MOD-136. The patch fits irregular heights. A conflicting skin must block
    /// reconstruction even if almost all points fit the surface well.
    func testNoisyPatchAndPlaneConsensus() throws {
        var points = [Point]()
        for x in -5...5 {
            for y in -5...5 {
                let dx = Double(x), dy = Double(y)
                points.append(Point(dx,dy,3+dx*dx*0.08+dy*0.4+0.002*cos(dx*dy)))
            }
        }
        let report = try ScanRecognition.analyze(ScanCloud(points:points,triangles:[]),toleranceMM:0.01)
        let patch = try XCTUnwrap(report.candidates.first { $0.kind == "surface" })
        let features = try report.features(index:patch.index,depthMM:2)
        guard case .spatial(.surface(let design)) = features.first?.parameters else { return XCTFail("Missing patch") }
        XCTAssertEqual(design.depth,2)
        XCTAssertLessThan(patch.peakMM,0.01)
        XCTAssertEqual(try design.probe(atU:0.8,atV:0.1).positionMM.z,2.12,accuracy:0.01)
        points.append([0,0,-6])
        let conflict = try ScanRecognition.analyze(ScanCloud(points:points,triangles:[]))
        XCTAssertFalse(conflict.candidates.contains { $0.kind == "surface" })
        for i in 0..<121 { points[i].z = 0.7 * points[i].y + 1 }
        let plane = try ScanRecognition.analyze(ScanCloud(points:points,triangles:[]))
        let fit = try XCTUnwrap(plane.candidates.first { $0.kind == "plane" })
        XCTAssertEqual(fit.support,121)
        XCTAssertLessThan(fit.peakMM,1e-6)
    }
}
