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
        XCTAssertEqual(cut.blankMM,100,accuracy:1e-7); XCTAssertEqual(cut.start.angleDegrees,45,accuracy:1e-7)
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
        XCTAssertEqual(preview.count,2); XCTAssertTrue(FramePiece.csv(preview).contains("'=SUM(B2)"))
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
            let item = SpatialEdit(.member(a), sources: [root.id], editing: changed[0].featureID)
            try await captureHiddenPanel(FrameDesigner(document: document, edit: item, member: a), delay: .milliseconds(350), toPath: file)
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
        let cold = try await history.prepareOpen(package), rows = try FramePiece.list(cold)
        XCTAssertEqual(rows.count,8); XCTAssertEqual(rows.map(\.name),cold.package.manifest.bodies.map(\.name))
        for body in cold.bodies { XCTAssertEqual(body.scene.properties.volume,120,accuracy:1e-5) }
    }
}

extension SkeletonFrameTests {
    @MainActor func testSaddlesMatchRoundStockAndPreserveAxialGap() async throws {
        let service = geometry
        let points: [SIMD3<Double>] = [[0,0,0],[0,0,100],[-30,0,0],[30,0,0],[-30,0,100],[30,0,100]]
        let path = SpatialSketch(points.map { .init($0) },smooth:false)
        var post = FrameMember(from:1,to:2,profile:.circle,width:12,wall:1)
        post.startSaddle = 3; post.startStock = 20
        post.endSaddle = 6; post.endStock = 20
        let cut = try post.cut(on:points)
        XCTAssertEqual(cut.lengthMM,80,accuracy:1e-7)
        XCTAssertEqual(cut.blankMM,84,accuracy:1e-7)
        let branch = try await service.frameMember(post,on:path,id:CADID())
        let props = try await service.properties(of:branch)
        XCTAssertEqual(props.minimum.z,8,accuracy:1e-4)
        XCTAssertEqual(props.maximum.z,92,accuracy:1e-4)
        let lower = try await service.frameMember(.init(from:3,to:4,profile:.circle,width:20),on:path,id:CADID())
        let touching = try await service.clearance(between:lower,and:branch)
        XCTAssertEqual(touching.distance,0,accuracy:1e-6)
        XCTAssertEqual(touching.overlapVolume,0,accuracy:1e-6)
        post.startGap = 1
        let raised = try await service.frameMember(post,on:path,id:CADID())
        let gap = try await service.clearance(between:lower,and:raised)
        XCTAssertEqual(gap.distance,hypot(6,9)-10,accuracy:1e-5)
        XCTAssertEqual(try post.cut(on:points).blankMM,83,accuracy:1e-6)
        post.startButt = 3
        XCTAssertThrowsError(try post.cut(on:points))
        post.startButt = nil; post.endStock = 12
        XCTAssertThrowsError(try post.cut(on:points))
    }

    @MainActor func testObliqueSaddleLongPointAndRolledBoxFit() async throws {
        let service = geometry
        let points: [SIMD3<Double>] = [[0,0,0],[30,0,80],[-35,0,0],[35,0,0]]
        let path = SpatialSketch(points.map { .init($0) },smooth:false)
        let rail = try await service.frameMember(.init(from:3,to:4,profile:.circle,width:20,wall:1.5),on:path,id:CADID())
        for profile in [FrameMember.Profile.rectangle, .circle] {
            var brace = FrameMember(from:1,to:2,profile:profile,width:12,height:profile == .rectangle ? 8 : nil,wall:1,rollDegrees:32)
            brace.startSaddle = 4; brace.startStock = 20
            let cut = try brace.cut(on:points)
            let solid = try await service.frameMember(brace,on:path,id:CADID())
            let contact = try await service.clearance(between:rail,and:solid)
            XCTAssertEqual(contact.distance,0,accuracy:1e-5)
            XCTAssertEqual(contact.overlapVolume,0,accuracy:1e-6)
            let axis = simd_normalize(points[1]), y = simd_cross(axis,cut.widthAxis)
            var shortest = Double.infinity
            for i in 0..<3600 {
                let a = Double(i) * .pi / 1800
                let u = profile == .circle ? 6*cos(a) : (cos(a) > 0 ? 6.0 : -6.0)
                let v = profile == .circle ? 6*sin(a) : (sin(a) > 0 ? 4.0 : -4.0)
                let offset = u * cut.widthAxis + v * y
                shortest = min(shortest,(sqrt(100 - offset.y * offset.y) - offset.z) / axis.z)
            }
            XCTAssertEqual(cut.blankMM,simd_length(points[1]) - shortest,accuracy:1e-5)
        }
    }
}

extension SkeletonFrameTests {
    @MainActor func testStructuralSectionsHavePhysicalWebFlangeAndLongPoints() async throws {
        let service = geometry
        let points: [SIMD3<Double>] = [[0,0,0],[100,0,0],[0,-10,-10]]
        let path = SpatialSketch(points.map { .init($0) },smooth:false)
        for profile in FrameMember.Profile.allCases where profile.openSection {
            var m = FrameMember(profile:profile, width:24, height:30, wall:2, flangeThickness:4)
            let straight = try await service.frameMember(m,on:path,id:CADID())
            let props = try await service.properties(of:straight)
            let flanges = profile == .channel || profile == .iBeam ? 2.0 : 1.0
            XCTAssertEqual(props.volume,100*(30*2+22*4*flanges),accuracy:1e-5)
            XCTAssertEqual(props.maximum.y,12,accuracy:1e-5)
            XCTAssertEqual(props.minimum.z,-15,accuracy:1e-5)
            m.startMiter = 3
            let trimmed = try await service.frameMember(m,on:path,id:CADID())
            let bounds = try await service.properties(of:trimmed)
            let cut = try m.cut(on:points)
            XCTAssertEqual(cut.blankMM,bounds.maximum.x-bounds.minimum.x,accuracy:1e-5)
            let rise = profile == .angle ? 5.0 : 27.0
            XCTAssertEqual(cut.blankMM,100+rise/sqrt(2),accuracy:1e-6)
            XCTAssertEqual(try JSONDecoder().decode(FrameMember.self,from:JSONEncoder().encode(m)),m)
            m.wall = 0
            XCTAssertThrowsError(try m.cut(on:points))
            m.wall = 2; m.flangeThickness = 30
            XCTAssertThrowsError(try m.cut(on:points))
        }
        XCTAssertThrowsError(try FrameMember(profile:.rectangle,flangeThickness:1).cut(on:points))
        XCTAssertThrowsError(try FrameMember(profile:.channel,width:18,height:20,wall:2,flangeThickness:10).cut(on:points))
    }
}

extension SkeletonFrameTests {
    @MainActor func testFrameFormulasFollowStockAndKeepBodyIdentityAcrossEdits() async throws {
        let history = makeHistory(geometry:geometry)
        func stock(_ n: Int) throws -> DocumentParameter {
            try .init(name:"through_od",kind:.length,formula:.init("\(n) mm",unit:.mm))
        }
        try await setParameters([stock(22)],in:history)
        let sketch = SpatialSketch([.init(.zero),.init([120,0,0]),.init([0,50,0])],smooth:false)
        let root = try await add(.spatial(.path(sketch)),inputs:[],to:history)
        var member = FrameMember(profile:.circle,width:14,wall:2)
        member.startSaddle = 3
        let formulas = ["startStock":"through_od","width":"through_od / 2","rollDegrees":"45","endGap":"2 mm"]
        var op = FrameOperation(member:member,formulas:formulas)
        let (resolved,links) = try op.resolved(in:history.current.package.manifest)
        XCTAssertEqual(resolved.width,11)
        XCTAssertEqual(try XCTUnwrap(resolved.rollDegrees),45,accuracy:1e-9)
        let feature = try await add(.spatial(.member(resolved)),inputs:[.featureSource(root.id)],expressions:links,to:history)
        let old = try XCTUnwrap(FramePiece.list(history.current).first)
        try await setParameters([stock(26)],in:history,checkDownstream:true)
        let row = try XCTUnwrap(FramePiece.list(history.current).first)
        XCTAssertEqual(row.bodyID,old.bodyID)
        XCTAssertEqual(row.formulas,formulas)
        XCTAssertEqual(row.member.width,13)
        XCTAssertEqual(row.cut.lengthMM,105,accuracy:1e-8)
        XCTAssertLessThan(row.cut.blankMM,old.cut.blankMM)
        let manifest = try JSONDecoder().decode(PartManifest.self,from:JSONEncoder().encode(history.current.package.manifest))
        op = FrameOperation(member:resolved,editing:feature.id)
        XCTAssertEqual(try op.resolved(in:manifest).0,row.member)
        op.formulas = [:]
        XCTAssertTrue(try op.resolved(in:manifest).1.isEmpty)
        op.formulas = ["height":"5 mm"]
        XCTAssertThrowsError(try op.resolved(in:manifest))
        op.formulas = ["wall":"90°"]
        XCTAssertThrowsError(try op.resolved(in:manifest))
    }
}
