import XCTest
import SwiftUI
import simd
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class FrameGussetPanelTests: XCTestCase {
    @MainActor func testGussetFollowsArmsWithRealCutoutThroughSaveAndUndo() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        var path = SpatialSketch([.init(.zero),.init([180,0,0]),.init([0,0,150])],smooth:false)
        let master = SpatialEdit(.path(path))
        _ = try await master.apply(doc,revision:0,preview:false)
        let g = FrameGusset(legA:90,legB:80,thickness:8,insetA:4,insetB:5,offset:-6,relief:10,tipClip:4,holeDiameter:28)
        let layout = try g.layout(on:path.solved())
        XCTAssertEqual(layout.origin,[5,6,4])
        XCTAssertEqual(layout.polygon.count,6)
        XCTAssertEqual(try SketchDXF.decode(layout.dxf()).entities.count,7)
        let op = SpatialEdit(.gusset(g),sources:[master.id],name:"Web")
        let rev = doc.part.package.manifest.revision
        let preview = try await op.apply(doc,revision:rev,preview:true)
        XCTAssertEqual(try firstBody(in:preview).scene.properties.volume,layout.volumeMM3,accuracy:1e-5)
        XCTAssertTrue(doc.part.bodies.isEmpty)
        let built = try await op.apply(doc,revision:rev,preview:false)
        let body = try firstBody(in:built)
        XCTAssertThrowsError(try SpatialEdit.checkNumbering(master.id,firstChanged:3,expressions:[],in:built.package.manifest))
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self,from:JSONEncoder().encode(built.package.manifest)),built.package.manifest)
        path.stations[2].point.x = -55
        let changed = try await SpatialEdit(.path(path),editing:master.id).apply(doc,revision:rev+1,preview:false)
        let revised = try firstBody(in:changed)
        XCTAssertEqual(revised.id,body.id)
        let second = try g.layout(on:path.solved())
        XCTAssertGreaterThan(second.angleDegrees,90)
        XCTAssertNotEqual(layout.volumeMM3,second.volumeMM3)
        XCTAssertEqual(revised.scene.properties.volume,second.volumeMM3,accuracy:1e-5)
        if let file = ProcessInfo.processInfo.environment["MACCAD_GUSSET_SHOT"] {
            let item = SpatialEdit(.gusset(g),sources:[master.id],editing:op.id)
            try await captureHiddenPanel(FrameGussetPanel(document:doc,edit:item,plate:g),delay:.milliseconds(300),toPath:file)
        }
        doc.undo()
        XCTAssertEqual(try firstBody(in:doc.part).scene.properties.volume,layout.volumeMM3,accuracy:1e-5)
    }

    func testTrimmedBoundariesRejectCollapsedOrBrokenPlates() throws {
        let points: [SIMD3<Double>] = [.zero,[2,0,0],[0,3,0]]
        var g = FrameGusset()
        let base = try g.layout(on:points)
        XCTAssertEqual(base.areaMM2,1800,accuracy:1e-8)
        XCTAssertThrowsError(try g.layout(on:[.zero,[1,0,0],[-1,0,0]]))
        g.holeDiameter = 24
        g.relief = 30
        XCTAssertThrowsError(try g.layout(on:points))
        g.holeDiameter = 0
        g.tipClip = 30
        XCTAssertThrowsError(try g.layout(on:points))
        g.relief = 0; g.tipClip = 44
        XCTAssertThrowsError(try g.layout(on:points))
    }
}
