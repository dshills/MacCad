import XCTest
import MacCadSketch
import simd
import PDFKit
@testable import MacCad
@testable import MacCadCore

final class RolledSheetPanelTests: XCTestCase {
    @MainActor func testConicalAndParallelRollsKeepNeutralLengthsAndRealVolume() async throws {
        let points: [SIMD3<Double>] = [[0,0,0],[48,64,0]]
        let history = makeHistory(geometry:geometry)
        let axis = try await add(.spatial(.path(SpatialSketch(points.map { .init($0) },smooth:false))),inputs:[],to:history)
        for (a,b,angle) in [(180.0,60.0,360.0),(60,180,235),(60,60,360),(180,180,180)] {
            let roll = RolledSheet(startDiameter:a,endDiameter:b,thickness:2,kFactor:0.4,sweepDegrees:angle,seamDegrees:17)
            let d = try roll.develop(on:points)
            let f = try await add(.spatial(.rolled(roll)),inputs:[.featureSource(axis.id)],to:history)
            let actual = try bodyFor(f.id,in:history).scene.properties.volume
            XCTAssertEqual(actual,d.volumeMM3,accuracy:1e-5)
            XCTAssertEqual(d.slantMM,a==b ? 80 : 100,accuracy:1e-8)
            let span = angle/180 * .pi
            let start = (a/2 + (a==b ? 0.8 : 0.64))*span
            let end = (b/2 + (a==b ? 0.8 : 0.64))*span
            XCTAssertEqual(d.startLengthMM,start,accuracy:1e-8)
            XCTAssertEqual(d.endLengthMM,end,accuracy:1e-8)
            XCTAssertEqual(d.areaMM2,(start+end)*d.slantMM/2,accuracy:1e-6)
            let sketch = try SketchDXF.decode(d.dxf())
            XCTAssertEqual(sketch.entities.count,4)
            XCTAssertEqual(sketch.entities.filter { $0.curve.kind == .arc }.count,a==b ? 0 : 2)
            if a != b {
                XCTAssertEqual(try XCTUnwrap(d.sectorDegrees),angle*0.6,accuracy:1e-8)
                XCTAssertEqual(try XCTUnwrap(d.outerRadiusMM)-XCTUnwrap(d.innerRadiusMM),100,accuracy:1e-8)
            }
            let pdf = try XCTUnwrap(PDFDocument(data:d.report(roll,name:"Sample",revision:38)))
            XCTAssertEqual(pdf.pageCount,1)
            XCTAssertTrue(pdf.string?.contains(a == b ? "CYLINDER" : "CONICAL FRUSTUM") == true)
        }
    }

    func testEditingARollWithAnUnavailableAxisDoesNotChooseAnother() {
        let ends: [SIMD3<Double>] = [[0,0,40],[0,30,0]]
        let paths = ends.map { Feature(.spatial(.path(SpatialSketch([.init(.zero),.init($0)],smooth:false))),inputs:[]) }
        let missing = CADID()
        XCTAssertNil(SpatialEdit(.rolled(.init()),sources:[missing],editing:CADID()).initialSource(in:paths))
        XCTAssertEqual(SpatialEdit(.rolled(.init()),sources:[paths[0].id],editing:CADID()).initialSource(in:paths),paths[0].id)
        XCTAssertEqual(SpatialEdit(.rolled(.init()),sources:[missing]).initialSource(in:paths),paths[1].id)
    }

    @MainActor func testDrivenDiametersAndAxisRebuildWithStableOutput() async throws {
        let h = makeHistory(geometry:geometry)
        func diameter(_ n: Int) throws -> DocumentParameter { try .init(name:"mouth",kind:.length,formula:.init("\(n) mm",unit:.mm)) }
        try await setParameters([diameter(120)],in:h)
        let axis = try await add(.spatial(.path(SpatialSketch([.init(.zero),.init([0,0,144])],smooth:false))),inputs:[],to:h)
        var form = RollForm(.init())
        form.formulas = ["startDiameter":"mouth","sweepDegrees":"315","kFactor":"0.45"]
        let (s,links) = try form.resolve(h.current.package.manifest)
        let f = try await add(.spatial(.rolled(s)),inputs:[.featureSource(axis.id)],expressions:links,to:h)
        let old = try bodyFor(f.id,in:h)
        try await setParameters([diameter(60)],in:h,checkDownstream:true)
        let new = try bodyFor(f.id,in:h)
        XCTAssertEqual(old.id,new.id)
        XCTAssertLessThan(new.scene.properties.volume,old.scene.properties.volume)
        XCTAssertThrowsError(try SpatialEdit.checkNumbering(axis.id,firstChanged:2,expressions:[],in:h.current.package.manifest))
        let m = h.current.package.manifest
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self,from:JSONEncoder().encode(m)),m)
        for r in [RolledSheet(from:1,to:1),RolledSheet(kFactor:1.05),RolledSheet(sweepDegrees:360.1),RolledSheet(endDiameter:0)] {
            XCTAssertThrowsError(try r.develop(on:[.zero,[0,1,0]]))
        }
    }
}
