import XCTest
import simd
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class SpatialSketchTests: XCTestCase {
    func testChordRelationsAreDrivenInComponentCoordinates() throws {
        var route = SpatialSketch([.init([0,0,2]),.init([8,2,3],relation:.x,length:12),
                                   .init([7,3,6],relation:.perpendicular,length:10),.init([11,9,14],relation:.parallel)])
        let points = try route.solved()
        XCTAssertEqual(points[1],[12,0,2])
        XCTAssertEqual(simd_distance(points[2],[12,6,10]),0,accuracy:1e-9)
        XCTAssertEqual(simd_length(simd_cross(points[3]-points[2],points[2]-points[1])),0,accuracy:1e-8)
        let samples = try route.samples()
        XCTAssertEqual(samples[24],points[2])
        route.stations[1].length = 18
        XCTAssertEqual(try route.solved()[2].x,18)
        route.stations[2].point = [16,0,2]
        XCTAssertThrowsError(try route.solved())
    }

    @MainActor func test3DSketchHistoryRoundTripAndUndo() async throws {
        let path = SpatialSketch([.init([0,0,0]),.init([12,0,5]),.init([22,7,4])])
        let f = Feature(.spatial(.path(path)), inputs:[])
        let decoded = try JSONDecoder().decode(Feature.self, from:JSONEncoder().encode(f))
        XCTAssertEqual(decoded.parameters,f.parameters)
        let history = PartHistory(evaluator:PartEvaluator(geometry:geometry))
        var package = history.current.package
        package.manifest.features.append(decoded)
        let edit = try await history.prepare(package, editing:f.id)
        try history.commit(edit)
        XCTAssertEqual(history.current.states[f.id],.valid)
        XCTAssertTrue(history.current.active.isEmpty)
        history.undo()
        XCTAssertNil(history.current.states[f.id])
    }
}
