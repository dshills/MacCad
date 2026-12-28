import Foundation
import XCTest
import MacCadCore
import MacCadSketch
import MacCadPersistence
@testable import MacCad

/// UI-36, XCHG-11 · verified placements and physical screening.
final class PrintStudioTests: XCTestCase {
    @MainActor func testPrintScopeFollowsFieldKitSelectionWithoutExpandingAnEmptyChoice() async throws {
        let (document, _) = try await openExampleDocument("385 Bronica Field Kit")
        defer { document.cancelOperations() }
        document.selectCurrent(nil)
        let all = document.exportScope()
        XCTAssertNil(all.initialPrintSelection)
        XCTAssertEqual(all.printScopeLabel(nil), "All 2 visible solids")
        let gauge = try XCTUnwrap(all.visibleBodies.first { $0.label == "Test gauge" })
        document.selectBody(gauge.id)
        let scope = document.exportScope()
        XCTAssertEqual(scope.initialPrintSelection, [gauge.id])
        XCTAssertEqual(scope.printScopeLabel(scope.initialPrintSelection), "Test gauge only")
        XCTAssertEqual(scope.printScopeLabel([]), "Choose solids")
        XCTAssertEqual(scope.selectedBodies(try XCTUnwrap(scope.initialPrintSelection)).map(\.id), [gauge.id])
    }

    private func piece(_ dimensions: SIMD3<Double>, _ origin: SIMD3<Double> = .zero) async throws -> PrintStudio.Body {
        let box = try await geometry.box(width:dimensions.x,depth:dimensions.y,height:dimensions.z)
        let solid = try await geometry.transform(box,by:.init(translation:origin))
        return .init(id:CADID(),name:"Fixture",solid:solid,properties:try await geometry.properties(of:solid))
    }

    func testCurrentPlateFindingsLeadWithoutHidingOtherPlates() async throws {
        let a = try await piece([42,42,8]), b = try await piece([42,42,8])
        let plan = try await PrintStudio.plan([a,b], printer: .init("Fixture",62,62,30),
                                               orientation: .upright, geometry: geometry, loadAxis: 2)
        let report = plan.report
        XCTAssertEqual(report.plateCount, 2)
        for page in 1...2 {
            let order = report.findingOrder(on: page)
            XCTAssertEqual(order.sorted(), Array(report.findings.indices))
            let onPage = Set(report.placements.filter { $0.plate == page }.map(\.body))
            let flags = order.map { onPage.contains(report.findings[$0].body) }
            XCTAssertEqual(flags.first, true)
            XCTAssertEqual(flags.last, false)
            XCTAssertFalse(flags.drop(while: { $0 }).contains(true))
        }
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
        let pinned = try await PrintStudio.plan([a,b],printer:p,orientation:.upright,geometry:geometry,overrides:[a.id:.front])
        XCTAssertFalse(pinned.report.blocked)
        XCTAssertEqual(pinned.report.placements.first { $0.body == a.id }?.pose.orientation,.front)
        XCTAssertEqual(pinned.report.placements.first { $0.body == b.id }?.pose.orientation,.upright)
        do {
            _ = try await PrintStudio.plan([a,b],printer:p,assembled:true,geometry:geometry,overrides:[a.id:.front])
            XCTFail("Independent rotations would destroy relative placements.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("separate")) }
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
        let separated = try await PrintStudio.plan([a,c],printer:.presets[0],geometry:geometry)
        XCTAssertFalse(separated.report.blocked)
        XCTAssertEqual(separated.report.plateCount,1)
        let places = separated.report.placements
        XCTAssertTrue(places[1].minimum.x >= places[0].minimum.x+places[0].size.x+3 ||
                      places[1].minimum.y >= places[0].minimum.y+places[0].size.y+3)
        var p = PrinterProfile.presets[0]
        p.nozzle = .nan
        XCTAssertThrowsError(try p.validate())
        p.nozzle = 0.4; p.margin = 90
        XCTAssertThrowsError(try p.validate())
    }
}
