import XCTest
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class SculptTests:XCTestCase {
    func testConvertingASeedToEditableControlsKeepsItsRefinedExtents() throws {
        for seed in [SculptDesign.Seed.cube,.sphere,.cylinder,.plane] {
            var primitive = SculptDesign(seed:seed)
            primitive.center = [7,-3,2]
            primitive.size = [30,28,56]
            var edited = SculptDesign(seed:.custom)
            edited.cage = try primitive.editableControls()
            let before = try primitive.resolved(), after = try edited.resolved()
            XCTAssertEqual(before.faces,after.faces)
            for (a,b) in zip(before.vertices,after.vertices) {
                XCTAssertLessThan(abs(a.x-b.x)+abs(a.y-b.y)+abs(a.z-b.z),1e-9)
            }
        }
    }
    func testCoverPreservesPocketThroughNormalPull() async throws {
        let service = geometry
        var cover = try SculptDesign.cover(low: [-5,0,0], high: [31,20,12], gap:1, stock:3)
        let cage = try cover.controls()
        let roof = try XCTUnwrap(cage.faces.first { f in f.allSatisfy { cage.vertices[$0].z == 16 } })
        let normal = try cage.direction(of:roof)
        XCTAssertEqual(normal, [0,0,1])
        XCTAssertThrowsError(try cage.direction(of:[roof[0],roof[2]]))
        let shape = try await service.sculpt(cover,id:CADID())
        let props = try await service.properties(of:shape)
        let block = try await service.box(width:36,depth:20,height:12)
        let insert = try await service.transform(block,by:RigidTransform(translation:[-5,0,0]))
        let overlap = try await service.overlapVolume(between:shape,and:insert)
        XCTAssertEqual(overlap,0,accuracy:1e-7)
        cover.cage = try cage.moving(roof, by:normal*1.5, radius:8)
        let edited = try await service.sculpt(cover,id:CADID())
        let editedVolume = try await service.properties(of:edited).volume
        XCTAssertGreaterThan(editedVolume,props.volume)
        let diagnostic = try cover.resolved().bending()
        XCTAssertEqual(diagnostic.count,216)
        XCTAssertGreaterThan(try XCTUnwrap(diagnostic.max()),0)
        XCTAssertEqual(try JSONDecoder().decode(SculptDesign.self,from:JSONEncoder().encode(cover)),cover)
        cover.pocket?.high.z += 15
        do { _ = try await service.sculpt(cover,id:CADID()); XCTFail("Pocket broke through the roof") }
        catch { XCTAssertTrue(error.localizedDescription.contains("protected pocket")) }
    }
    @MainActor func testUndoCageEditKeepsLaterSettingsAndSourceChangesTheDraft() throws {
        let start = try SculptDraft(featureID:nil,in:makeHistory().current)
        var moved = start
        moved.use(try start.design.editableControls().moving([0],by:[0,0,-5]))
        let edit = SculptDraft.CageEdit(before:start,after:moved)
        XCTAssertEqual(edit.undo(in:moved),start)
        var later = moved
        later.design.operations = [.init(kind:.twist,amount:30)]
        later.design.sharpness = 0.4
        later.design.divisions = 3
        let undone = edit.undo(in:later)
        XCTAssertEqual(undone.design.seed,start.design.seed)
        XCTAssertEqual(undone.design.cage,start.design.cage)
        XCTAssertEqual(undone.design.operations,later.design.operations)
        XCTAssertEqual(undone.design.sharpness,0.4)
        XCTAssertEqual(undone.design.divisions,3)
        var other = start
        other.source = BodyVersion(CADID(),CADID())
        XCTAssertEqual(other.design,start.design)
        XCTAssertNotEqual(other,start)
    }

    func testClosedQuadSeedsAndEditedLoop() async throws {
        let service=geometry
        for seed in [SculptDesign.Seed.cube,.plane,.sphere,.cylinder] {
            var design=SculptDesign(seed:seed)
            design.size=[100,50,20]
            design.divisions=1
            design.sharpness=0.6
            design.operations=[.init(kind:.bulge,axis:.z,amount:0.12)]
            let solid=try await service.sculpt(design,id:CADID())
            let props=try await service.properties(of:solid)
            XCTAssertGreaterThan(props.volume,10000); XCTAssertEqual(props.solidCount,1)
        }
        var cage=try SculptDesign().controls().loop(0,1)
        XCTAssertEqual(cage.faces.count,10)
        cage.creases=[[0,4]]
        let moved=try cage.moving([4],by:[0,0,4],mirror:.x)
        XCTAssertEqual(moved.vertices[5].z,cage.vertices[5].z+4)
        var design=SculptDesign(seed:.custom)
        design.cage=moved
        design.divisions=1
        let feature=Feature(.spatial(.sculpt(design)),inputs:[])
        XCTAssertEqual(try JSONDecoder().decode(Feature.self,from:JSONEncoder().encode(feature)),feature)
        _=try await service.sculpt(design,id:CADID())
        design.cage?.faces.removeLast()
        XCTAssertThrowsError(try design.validate(inputs:[]))
    }

    func testModifiersAndProtection() throws {
        typealias Op=SculptDesign.Operation
        let points:[SIMD3<Double>]=[[0,-1,-1],[0,1,1],[5,1,1],[10,-1,-1],[10,1,1]]
        let twist=Op(kind:.twist,amount:90)
        let result=try twist.apply(to:points)
        XCTAssertEqual(result[4].y,-1,accuracy:1e-8)
        XCTAssertEqual(try Op(kind:.stretch,amount:0.3).apply(to:points)[4].x,13)
        XCTAssertEqual(try Op(kind:.taper,amount:0.5).apply(to:points)[4].z,1.5)
        XCTAssertEqual(try Op(kind:.bulge,amount:0.25).apply(to:points)[2].y,1.25)
        var bend=Op(kind:.bend,amount:90)
        bend.start=0.25
        let bent=try bend.apply(to:points)
        XCTAssertEqual(bent[0],points[0]); XCTAssertEqual(bent[4].x,2.5+15/Double.pi-1,accuracy:1e-7)
        var lattice=Op(kind:.lattice)
        lattice.offsets=Array(repeating:[0,1,0],count:27)
        XCTAssertEqual(try lattice.apply(to:points),points.map{$0+[0,1,0]})
        var rail=Op(kind:.path)
        rail.path=[[0,0,0],[5,0,0],[5,5,0]]
        let final=try rail.apply(to:points)
        XCTAssertEqual(final[4].x,4,accuracy:1e-8); XCTAssertEqual(final[4].y,5,accuracy:1e-8)
        rail.path=[[1,0,0],[1,0,0]]
        XCTAssertThrowsError(try rail.validate())
    }

    func testSourceBodyDeformsIntoSeparateSolid() async throws {
        let service=geometry
        var cube=SculptDesign()
        cube.divisions=0; cube.sharpness=1
        let original=try await service.sculpt(cube,id:CADID())
        let source=try await service.mesh(for:original)
        var deform=SculptDesign(seed:.body)
        deform.divisions=1
        deform.operations=[.init(kind:.stretch,axis:.x,amount:0.5)]
        let copy=try await service.sculpt(deform,source:source,id:CADID())
        let props=try await service.properties(of:copy)
        XCTAssertEqual(props.volume,270000,accuracy:1)
    }
}
