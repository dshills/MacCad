import Foundation
import XCTest
import MacCadCore
import MacCadSketch
import MacCadPersistence
@testable import MacCad

final class PrintStudioTests: XCTestCase {
    private func piece(_ dimensions: SIMD3<Double>, _ origin: SIMD3<Double> = .zero) async throws -> PrintStudio.Body {
        let box = try await geometry.box(width:dimensions.x,depth:dimensions.y,height:dimensions.z)
        let solid = try await geometry.transform(box,by:.init(translation:origin))
        return .init(id:CADID(),name:"Fixture",solid:solid,properties:try await geometry.properties(of:solid))
    }

    func testFitRotatesVerifiedMeshAndPaginatesWithoutMovingSource() async throws {
        let p = PrinterProfile("Fixture",80,50,30)
        let a = try await piece([28,18,66],[101,-120,9]), b = try await piece([33,65,20])
        let before = a.properties.minimum
        let plan = try await PrintStudio.plan([a,b],printer:p,geometry:geometry)
        XCTAssertEqual(plan.report.plateCount,2)
        XCTAssertFalse(plan.report.blocked)
        XCTAssertEqual(plan.report.placements.count,2)
        for item in plan.report.placements {
            let source = try XCTUnwrap(plan.parts.first { $0.body.id == item.body })
            for f in source.triangles {
                for point in [f.a,f.b,f.c] {
                    let v = item.pose.point(point)
                    XCTAssertTrue(v.x >= 5 && v.x <= 75 && v.y >= 5 && v.y <= 45 && v.z >= 0 && v.z <= 30)
                }
            }
        }
        XCTAssertEqual(a.properties.minimum,before)
        let url = try temporaryFolder().appendingPathComponent("kit.zip")
        try await plan.write(to:url,geometry:geometry)
        let data = try Data(contentsOf:url)
        for path in ["Plate-01.3mf","Plate-02.3mf","Print-plan.json","Assembly.html"] {
            XCTAssertNotNil(data.range(of:Data(path.utf8)))
        }
        let fixed = try await PrintStudio.plan([a],printer:p,orientation:.upright,geometry:geometry)
        XCTAssertTrue(fixed.report.blocked)
        XCTAssertEqual(fixed.report.plateCount,0)
    }

    func testPrintInPlacePreservesGapAndFlagsThroughWallAndOverlap() async throws {
        let a = try await piece([18,22,0.6]), b = try await piece([10,10,8],[18.15,0,0])
        let plan = try await PrintStudio.plan([a,b],printer:.presets[0],orientation:.upright,assembled:true,geometry:geometry,loadAxis:2)
        XCTAssertEqual(plan.report.placements[0].pose.translation,plan.report.placements[1].pose.translation)
        let risks = Set(plan.report.findings.map(\.kind))
        XCTAssertTrue(risks.isSuperset(of:["wall","clearance","strength"]))
        XCTAssertFalse(plan.report.blocked)
        let c = try await piece([1,1,1])
        let bad = try await PrintStudio.plan([a,c],printer:.presets[0],assembled:true,geometry:geometry)
        XCTAssertTrue(bad.report.blocked)
        var p = PrinterProfile.presets[0]
        p.nozzle = .nan
        XCTAssertThrowsError(try p.validate())
        p.nozzle = 0.4; p.margin = 90
        XCTAssertThrowsError(try p.validate())
    }
}
