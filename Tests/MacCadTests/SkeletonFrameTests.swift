import XCTest
import simd
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class SkeletonFrameTests: XCTestCase {
    @MainActor func testMasterDimensionRebuildsOffsetRibAndPreservesBody() async throws {
        let history = PartHistory(evaluator:PartEvaluator(geometry:geometry))
        func span(_ length: Int) throws -> DocumentParameter {
            try .init(name:"wing_span",kind:.length,formula:.init("\(length) mm",unit:.mm))
        }
        try await setParameters([span(100)],in:history)
        let master = SpatialSketch([.init(.zero),.init([50,0,0]),.init([0,5,0],link:.init(.between,source:1,pivot:2,fraction:0.5))])
        let expression = FeatureExpression(field:.stationCoordinate(2,0),formula:try .init("wing_span / 2",unit:.mm))
        let root = try await add(.spatial(.path(master)),inputs:[],expressions:[expression],to:history)
        let rib = SpatialSketch([.init(.zero),.init([25,0,0])],smooth:false,constraints:[
            .init(.fixed,stations:[1],point:.zero,pin:.init(source:root.id,station:1)),
            .init(.fixed,stations:[2],point:[25,0,0],pin:.init(source:root.id,station:3,translation:[0,-5,0]))])
        let branch = try await add(.spatial(.path(rib)),inputs:[.featureSource(root.id)],to:history)
        let (body,_) = try await addBody(.spatial(.loft(.init(width:4))),inputs:[.featureSource(branch.id)],to:history)
        XCTAssertEqual(body.scene.properties.volume,100 * .pi,accuracy:1e-5)
        try await setParameters([span(160)],in:history,checkDownstream:true)
        XCTAssertEqual(try firstBody(in:history).id,body.id)
        XCTAssertEqual(try firstBody(in:history).scene.properties.volume,160 * .pi,accuracy:1e-5)
        let manifest = history.current.package.manifest
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self,from:JSONEncoder().encode(manifest)),manifest)
        XCTAssertThrowsError(try SpatialEdit.checkNumbering(root.id,firstChanged:3,expressions:[],in:manifest))
        history.undo()
        XCTAssertEqual(try firstBody(in:history).scene.properties.volume,100 * .pi,accuracy:1e-5)
    }
}
