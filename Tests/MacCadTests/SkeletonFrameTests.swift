import XCTest
import SwiftUI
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

extension SkeletonFrameTests {
    @MainActor func testFrameMitersStockLengthsAndKernelVolumes() async throws {
        let points:[SIMD3<Double>] = [[0,0,0],[90,0,0],[90,60,0],[0,60,0]]
        let path = SpatialSketch(points.map { .init($0) },smooth:false,closed:true)
        var rail = FrameMember(from:1,to:2,width:10,height:20,wall:2)
        rail.startMiter = 4; rail.endMiter = 3
        let cut = try rail.cut(on:points)
        XCTAssertEqual(cut.blankMM,100,accuracy:1e-7)
        XCTAssertEqual(cut.start.angleDegrees,45,accuracy:1e-7)
        let history = PartHistory(evaluator:PartEvaluator(geometry:geometry))
        let root = try await add(.spatial(.path(path)),inputs:[],to:history)
        let (body,_) = try await addBody(.spatial(.member(rail)),inputs:[.featureSource(root.id)],to:history)
        XCTAssertEqual(body.scene.properties.volume,90*(200-96),accuracy:0.001)
        var post = FrameMember(from:2,to:3,profile:.circle,width:4)
        post.startButt = 1; post.startStock = 10
        post.endGap = 3
        XCTAssertEqual(try post.cut(on:points).lengthMM,52,accuracy:1e-7)
        post.startStock = 114 // 60 minus a half thickness of 57 and a 3 mm end gap.
        XCTAssertThrowsError(try post.cut(on:points))
        post.startStock = nil
        XCTAssertThrowsError(try post.cut(on:points))
        rail.startMiter = 2
        XCTAssertThrowsError(try rail.cut(on:points))
    }

    @MainActor func testFrameBatchPreviewRebuildAndAtomicUndo() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        var path = SpatialSketch([.init(.zero),.init([100,0,0]),.init([100,50,0])],smooth:false)
        let root = SpatialEdit(.path(path))
        _ = try await root.apply(document,revision:0,preview:false)
        let revision = document.part.package.manifest.revision
        var a = FrameMember(from:1,to:2,width:8)
        a.endMiter = 3
        var b = FrameMember(from:2,to:3,width:8)
        b.startMiter = 1
        let ops = [FrameOperation(member:a,name:"=SUM(B2)"),FrameOperation(member:b)]
        let preview = try await FrameOperation.apply(ops,source:root.id,in:document,revision:revision,preview:true)
        XCTAssertEqual(preview.count,2)
        XCTAssertTrue(FramePiece.csv(preview).contains("'=SUM(B2)"))
        XCTAssertTrue(document.part.bodies.isEmpty)
        let rows = try await FrameOperation.apply(ops,source:root.id,in:document,revision:revision,preview:false)
        XCTAssertEqual(document.part.package.manifest.revision,revision+1)
        XCTAssertEqual(rows.map(\.cut),preview.map(\.cut))
        path.stations[1].point.x = 140; path.stations[2].point.x = 140
        let edit = SpatialEdit(.path(path),editing:root.id)
        let rebuilt = try await edit.apply(document,revision:revision+1,preview:false)
        let changed = try FramePiece.list(rebuilt)
        XCTAssertEqual(changed.map(\.bodyID),rows.map(\.bodyID))
        XCTAssertEqual(changed[0].cut.blankMM,144,accuracy:1e-7)
        if let file = ProcessInfo.processInfo.environment["MACCAD_FRAME_SHOT"] {
            let item = SpatialEdit(.member(a),sources:[root.id],editing:changed[0].featureID)
            let view = FrameDesigner(document:document,edit:item,member:a)
            let host = NSHostingView(rootView:view.environment(\.colorScheme,.dark))
            let panel = NSPanel(contentRect:NSRect(origin:.zero,size:host.fittingSize),
                                styleMask:[.titled],backing:.buffered,defer:false)
            panel.contentView = host
            panel.appearance = NSAppearance(named:.darkAqua)
            panel.alphaValue = 0
            panel.ignoresMouseEvents = true
            panel.orderBack(nil)
            defer { panel.orderOut(nil) }
            try await Task.sleep(for:.milliseconds(350))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in:host.bounds))
            host.cacheDisplay(in:host.bounds,to:bitmap)
            try XCTUnwrap(bitmap.representation(using:.png,properties:[:])).write(to:URL(fileURLWithPath:file))
        }
        document.undo()
        XCTAssertEqual(try FramePiece.list(document.part).map(\.cut),rows.map(\.cut))
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
    }
}

extension SkeletonFrameTests {
    @MainActor func testColdFrameRebuildKeepsRibNamesAndLengths() async throws {
        let history = PartHistory(evaluator:PartEvaluator(geometry:geometry))
        var package = history.current.package
        let path = SpatialSketch((0...8).map { .init([Double($0*10),0,0]) },smooth:false)
        let master = Feature(.spatial(.path(path)),inputs:[])
        package.manifest.features = [master]
        for n in 1...8 {
            let m = FrameMember(from:n,to:n+1,width:3,height:4)
            let rib = Feature(.spatial(.member(m)),inputs:[.featureSource(master.id)],name:"Rib \(n)")
            package.manifest.features.append(rib)
        }
        let cold = try await history.prepareOpen(package)
        let rows = try FramePiece.list(cold)
        XCTAssertEqual(rows.count,8)
        XCTAssertEqual(rows.map(\.name),cold.package.manifest.bodies.map(\.name))
        for body in cold.bodies { XCTAssertEqual(body.scene.properties.volume,120,accuracy:1e-5) }
    }
}
