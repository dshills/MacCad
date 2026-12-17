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

    @MainActor func testRouteFitAndViewportSelectionUseSolvedStations() async throws {
        let path = SpatialSketch([.init([210, 30, 4]), .init([250, 60, 15], relation: .x, length: 30),
                                  .init([258, 34, 20])], smooth: false)
        let edit = SpatialEdit(.path(path))
        let document = try makeDocument()
        defer { document.cancelOperations() }
        _ = try await edit.apply(document, revision: 0, preview: false)
        XCTAssertEqual(document.camera.center, [234, 32, 12])
        let view = try DrawableViewport(document: document)
        view.frame.size = CGSize(width: 640, height: 480)
        view.drawableSize = view.frame.size
        view.update(increasedContrast: false, light: false)
        let route = try XCTUnwrap(view.sketchPaths.first)
        XCTAssertEqual(route.spans.first, try path.solved())
        XCTAssertEqual(route.spans.count, 4)
        document.selectSketchPath(route.reference, additive: true, generation: document.viewportGeneration)
        XCTAssertNil(document.selectedFeature)
        view.update(increasedContrast: false, light: false)
        XCTAssertEqual(view.sketchPaths.first?.spans.count, 1)
        document.selectSketchPath(route.reference, additive: false, generation: document.viewportGeneration)
        XCTAssertEqual(document.selectedFeature, edit.id)
        XCTAssertTrue(document.canFitSelection)

        let (history, stock, _) = try await makeStockHistory(thickness: 8)
        var package = history.current.package
        let owner = PartComponent(name: "Feed", placement: .init(translation: [-200, 4, 5]))
        package.manifest.components = [.init(name: PartComponent.rootName), owner]
        package.manifest.features.append(Feature(.spatial(.path(path)), inputs: [], id: edit.id, componentID: owner.id))
        let solid = try await openDocument(copyOf: package)
        defer { solid.cancelOperations() }
        solid.selectFeature(edit.id)
        solid.fitSelection()
        XCTAssertEqual(solid.camera.center, [34, 36, 17])
        solid.setComponentVisible(false, for: owner.id)
        XCTAssertTrue(solid.viewportSpatialRoutes.isEmpty)
        solid.setComponentVisible(true, for: owner.id)
        solid.selectFeature(edit.id)
        XCTAssertEqual(solid.viewportSpatialRoutes.first?.stations.first, [10, 34, 9])
        solid.selectBody(stock.id)
        XCTAssertTrue(solid.viewportSpatialRoutes.isEmpty)
    }
}
