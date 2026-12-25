import XCTest
import simd
@testable import MacCad

/// MOD-139. Compare to analytic distances, independent of the tessellation.
final class ScanFitTests: XCTestCase {
    typealias Point = SIMD3<Double>
    private let box = ScanCloud(points: [[0,0,0],[2,0,0],[2,2,0],[0,2,0],[0,0,2],[2,0,2],[2,2,2],[0,2,2]],
                                triangles: [[0,2,1],[0,3,2],[4,5,6],[4,6,7],[0,1,5],[0,5,4],
                                            [3,7,6],[3,6,2],[0,4,7],[0,7,3],[1,2,6],[1,6,5]])
    private func scan(_ points: [Point]) -> ScanCloud { .init(points: points, triangles: []) }

    func testSignedBoxDistancesIncludeSeamsCornersAndRaysOnDiagonals() throws {
        var split = scan([])
        for t in box.triangles {
            let first = split.points.count
            split.points += [box.points[t.x], box.points[t.y], box.points[t.z]]
            split.triangles.append([first,first+1,first+2])
        }
        var points = [Point]()
        for x in -1...5 { for y in -1...5 { for z in -1...5 {
            points.append(Point(Double(x),Double(y),Double(z)) / 2)
        } } }
        let result = try ScanFit.analyze(scan: scan(points), body: split)
        XCTAssertTrue(result.signed)
        XCTAssertEqual(result.samples.count, points.count)
        XCTAssertEqual(result.path.count, 1)
        XCTAssertEqual(result.minimumMM, -1, accuracy: 1e-10)
        for sample in result.samples {
            let q = simd_abs(sample.point - Point(repeating: 1)) - Point(repeating: 1)
            let expected = simd_length(simd_max(q, .zero)) + min(0, simd_reduce_max(q))
            XCTAssertEqual(sample.distanceMM, expected, accuracy: 1e-10, "\(sample.point)")
        }
    }

    func testContactClustersAndMeasurementUncertainty() throws {
        let data = scan([[1,0.5,0], [1,0.7,0], [1,0.9,0], [1,1.1,0], [1,2,0], [1,1,0.2],
                         [1,1,-0.23], [1,1,-0.5], [1,1,1]])
        let r = try ScanFit.analyze(scan: data, body: box, toleranceMM: 0.2, uncertaintyMM: 0.05)
        XCTAssertEqual(r.uncertainCount, 2)
        XCTAssertEqual(r.intrusionCount, 1)
        XCTAssertEqual(r.contactCount, 5)
        XCTAssertEqual(r.patches.map(\.count), [4,1])
        XCTAssertEqual(try XCTUnwrap(r.patches.first?.center.y), 0.8, accuracy: 1e-10)
        XCTAssertEqual(r.maximumMM, 0.5, accuracy: 1e-10)
        XCTAssertEqual(r.rmsMM, sqrt((1 + 0.25 + 0.04 + 0.0529) / 9), accuracy: 1e-10)
    }

    func testSampledInsertionDetectsIntermediateCollisionWithClearEnds() throws {
        let r = try ScanFit.analyze(scan: scan([[3,1,1]]), body: box, insertionMM: [4,0,0], steps: 4)
        XCTAssertEqual(r.path.map(\.minimumMM), [1,0,-1,0,1])
        XCTAssertEqual(r.minimumMM, 1)
        XCTAssertEqual(r.intrusionCount, 0)
        XCTAssertEqual(r.worstMM, -1)
        XCTAssertEqual(r.worstFraction, 0.5)
        XCTAssertEqual(try JSONDecoder().decode(ScanFit.Report.self, from: JSONEncoder().encode(r)).worstMM, -1)
    }

    func testUnsignedFallbackAndLimits() throws {
        var open = box
        open.triangles.removeLast()
        var inconsistent = box
        inconsistent.triangles[0] = [0,1,2]
        let observation = scan([[1,1,1], [1,1,0], [2.5,1,1]])
        for body in [open, inconsistent] {
            let r = try ScanFit.analyze(scan: observation, body: body, sampleLimit: 2)
            XCTAssertFalse(r.signed)
            XCTAssertEqual(r.samples.map(\.distanceMM), [1,0.5])
            XCTAssertEqual(r.intrusionCount, 0)
        }
        let sheet = ScanCloud(points: [[0,0,0], [1,0,0], [1,1,0]], triangles: [[0,1,2], [0,2,1]])
        XCTAssertFalse(try ScanFit.analyze(scan: observation, body: sheet).signed)
        XCTAssertThrowsError(try ScanFit.analyze(scan: observation, body: observation))
        XCTAssertThrowsError(try ScanFit.analyze(scan: observation, body: box, uncertaintyMM: -.infinity))
        XCTAssertThrowsError(try ScanFit.analyze(scan: observation, body: box, steps: 0))
        XCTAssertThrowsError(try ScanFit.analyze(scan: observation, body: box, sampleLimit: .max))
        XCTAssertThrowsError(try ScanFit.analyze(scan: scan(Array(repeating: .zero, count: 4000)),
                                                body: box, insertionMM: [1,0,0], steps: 128))
    }
}
