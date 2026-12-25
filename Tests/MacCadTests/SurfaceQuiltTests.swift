import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class SurfaceQuiltTests: XCTestCase {
    typealias P = SIMD3<Double>

    // MOD-141. Measure the actual front skin independently of the solver grid.
    func testCurvatureFairingBoundsRationalCrownAndPreservesSecondDerivatives() throws {
        var poles = [P]()
        for u in 0...6 {
            for v in 0...6 { poles.append(P(Double(u)*12, Double(v)*9, 0)) }
        }
        poles[24].z = 7
        var weights = Array(repeating: 1.0, count: poles.count)
        weights[24] = 1.2
        let crown = SurfaceDesign(cage: .init(degreeU: 3, degreeV: 3, columns: 7, poles: poles,
            weights: weights, knotsU: [0,0,0,0,0.1,0.54,0.82,1,1,1,1]), depth: 0)
        let trial = try crown.faired(.init(hold: .G2, maxDeviationMM: 0.8))
        let report = trial.report
        XCTAssertEqual(report.lockedPoles, 48)
        XCTAssertEqual(report.movedPoles, 1)
        let drives: [ModelInputError.Field] = [.stationCoordinate(25,0), .stationCoordinate(25,1)]
        let heightOnly = try crown.faired(.init(hold:.G2), driven:drives)
        let center = try XCTUnwrap(heightOnly.design.cage).poles[24]
        XCTAssertEqual(center.x, poles[24].x)
        XCTAssertEqual(center.y, poles[24].y)
        XCTAssertLessThan(center.z, poles[24].z)
        XCTAssertThrowsError(try crown.faired(.init(hold:.G2), driven:drives + [.stationCoordinate(25,2)]))
        XCTAssertLessThan(report.afterRMSPerMM, report.beforeRMSPerMM)
        XCTAssertGreaterThan(report.sampledDeviationMM, 0)
        XCTAssertLessThanOrEqual(report.maxPoleMoveMM, 0.8 + 1e-9)
        for k in poles.indices where k != 24 { XCTAssertEqual(trial.design.cage?.poles[k],poles[k]) }
        for i in 0...8 {
            for j in 0...8 {
                let u = Double(i)/8, v = Double(j)/8
                let a = try crown.probe(atU:u,atV:v), b = try trial.design.probe(atU:u,atV:v)
                XCTAssertLessThanOrEqual(simd_distance(a.positionMM,b.positionMM),0.8 + 1e-9)
                if i == 0 || j == 0 || i == 8 || j == 8 {
                    XCTAssertLessThan(simd_distance(a.normal,b.normal),1e-9)
                    XCTAssertEqual(a.minimumCurvaturePerMM,b.minimumCurvaturePerMM,accuracy:1e-9)
                    XCTAssertEqual(a.maximumCurvaturePerMM,b.maximumCurvaturePerMM,accuracy:1e-9)
                }
            }
        }
    }

    func testFairingRespectsDrivenBandsAndDirectionalCurvature() throws {
        // Extruded S curve. Straight V sections should not drive a change.
        var poles = [P]()
        for (i,z) in [0.0,3,-4,2,0].enumerated() {
            for j in 0..<5 { poles.append(P(Double(i)*15,Double(j)*10,z)) }
        }
        var face = SurfaceDesign(cage:.init(degreeU:3, degreeV:3, columns:5, poles:poles),depth:0)
        face.matches = [.init(featureID: CADID(),edge: .uStart,sourceEdge: .uEnd,continuity: .G2)]
        XCTAssertEqual(try face.faired(.init(direction:.V)).design,face)
        let trial = try face.faired(.init(direction:.U,iterations:1))
        XCTAssertEqual(trial.report.acceptedSteps,1)
        XCTAssertEqual(trial.report.lockedPoles,22)
        XCTAssertEqual(Array(try XCTUnwrap(trial.design.cage).poles.prefix(15)), Array(poles.prefix(15)))
        XCTAssertEqual(trial.design.matches,face.matches)
        XCTAssertThrowsError(try face.faired(.init(hold:.G2)))
        XCTAssertThrowsError(try face.faired(.init(iterations:33)))
        XCTAssertThrowsError(try face.faired(.init(maxDeviationMM: .nan)))
        face.trimU.x = 0.1
        XCTAssertThrowsError(try face.faired(.init()))
    }

    func testIndependentSheetsAndSewRequiresAClosedShell() async throws {
        let service=geometry
        var sheets=[Solid]()
        for axis in 0..<3 {
            for offset in [0.0,10.0] {
                func corner(_ i:Double,_ j:Double) -> P {
                    var p=P.zero
                    p[axis]=offset
                    p[(axis+1)%3]=i
                    p[(axis+2)%3]=j
                    return p
                }
                let a=corner(0,0), b=corner(10,0), c=corner(0,10), d=corner(10,10)
                let face=try SurfaceDesign.boundary([[a,c],[b,d],[a,b],[c,d]])
                let sheet=try await service.surfaceDesign(face,id:CADID())
                let scene=try await service.scene(for:sheet)
                XCTAssertEqual(scene.properties.solidCount,0); XCTAssertEqual(scene.properties.volume,0)
                XCTAssertEqual(scene.mesh.faceReferences.count,1)
                sheets.append(sheet)
            }
        }
        do {
            _ = try await service.sewSheets(Array(sheets.dropLast()),id:CADID())
            XCTFail("An open quilt must not become a solid")
        } catch { XCTAssertTrue(error.localizedDescription.contains("closed shell")) }
        let solid=try await service.sewSheets(sheets,id:CADID())
        let properties=try await service.properties(of:solid)
        XCTAssertEqual(properties.solidCount,1); XCTAssertEqual(properties.volume,1000,accuracy:1e-6)
        let exported=try await service.verifiedSTL(for:solid)
        XCTAssertEqual(exported.volume,1000,accuracy:1e-4)
    }

    func testInterpolatingNetworkPassesThroughStationsAndSmoothKeepsBorders() throws {
        let grid:[[P]] = [[[-20,0,2],[-20,5,9],[-20,10,0]],
                          [[0,0,0],[0,6,7],[0,12,0]],
                          [[18,0,1],[17,5,5],[18,9,0]]]
        let design=try SurfaceDesign.network(grid)
        let smooth=try design.smoothed(strength:0.6)
        for i in 0...2 {
            for j in 0...2 {
                let u=Double(i)/2, v=Double(j)/2
                let point=try design.probe(atU:u,atV:v).positionMM
                XCTAssertLessThan(simd_distance(point,grid[i][j]),1e-7)
                let changed=try smooth.probe(atU:u,atV:v).positionMM
                if i==1 && j==1 { XCTAssertGreaterThan(simd_distance(point,changed),0.01) }
                else { XCTAssertLessThan(simd_distance(point,changed),1e-7) }
            }
        }
        XCTAssertThrowsError(try SurfaceDesign.network([grid[0],Array(grid[1].dropLast())]))
        XCTAssertThrowsError(try SurfaceDesign.boundary([grid[0],grid[1],grid[2],grid[2]]))
    }

    func testDrivenCrossAxisRimResolvesSecondDerivativesAfterUpstreamChange() throws {
        var a=try SurfaceDesign.network([[[0,0,0],[0,30,2]],[[10,0,4],[10,30,6]],[[20,0,4],[20,30,6]]])
        let b=try SurfaceDesign.network([[[21,30,6],[31,30,1],[41,30,-3]],[[21,0,3],[31,0,2],[41,0,0]]])
        let source=CADID()
        for quality in SurfaceDesign.Continuity.allCases {
            let rule=SurfaceDesign.RimMatch(featureID:source,edge:.vStart,sourceEdge:.uEnd,continuity:quality,reverse:true)
            var result=try b.matched(to:a,by:rule)
            let encoded = try JSONEncoder().encode(result)
            result=try JSONDecoder().decode(SurfaceDesign.self,from:encoded)
            XCTAssertEqual(result.surfaceSources,[source])
            a.cage!.poles[22].z+=0.6
            result=try result.resolvingSurfaces { id in XCTAssertEqual(id,source);return a }
            let report=try result.seamReport(to:a,by:rule)
            XCTAssertLessThan(report.gapMM,1e-8)
            if quality != .G0 { XCTAssertLessThan(report.normalTurnDegrees,0.00001) }
            if quality == .G2 { XCTAssertLessThan(report.curvatureJumpPerMM,1e-8) }
        }
    }

    func testFourRimsResolveTogetherAndRejectSharedPoleConflicts() throws {
        func panel(_ x: Double,_ y: Double) throws -> SurfaceDesign {
            try .network([[[x,y,0],[x,y+30,0]],[[x+30,y,0],[x+30,y+30,0]]])
        }
        let edges: [SurfaceDesign.Edge] = [.uStart,.uEnd,.vStart,.vEnd]
        let ids = edges.map { _ in CADID() }
        var sources = try [panel(-30,0),panel(30,0),panel(0,-30),panel(0,30)]
        var design = try panel(0,0)
        design.matches = edges.indices.map {
            .init(featureID:ids[$0], edge:edges[$0], sourceEdge:edges[$0 ^ 1], continuity:.G2)
        }
        func resolve() throws -> SurfaceDesign {
            try design.resolvingSurfaces { sources[try XCTUnwrap(ids.firstIndex(of:$0))] }
        }
        let resolved = try resolve()
        XCTAssertEqual(resolved.surfaceSources,ids)
        XCTAssertEqual(resolved.cage?.degreeU,5)
        XCTAssertEqual(resolved.cage?.degreeV,5)
        let reopened = try JSONDecoder().decode(SurfaceDesign.self,from:JSONEncoder().encode(resolved))
        XCTAssertEqual(reopened,resolved)
        for (i,rule) in reopened.matches.enumerated() {
            let report = try reopened.seamReport(to:sources[i],by:rule)
            XCTAssertLessThan(report.gapMM,1e-8)
            XCTAssertLessThan(report.normalTurnDegrees,1e-5)
            XCTAssertLessThan(report.curvatureJumpPerMM,1e-8)
        }
        sources[0].cage!.poles[12].z += 1
        XCTAssertThrowsError(try resolve()) { XCTAssertTrue($0.localizedDescription.contains("conflict")) }
        design.matches = [resolved.matches[0],resolved.matches[0]]
        XCTAssertThrowsError(try design.validate())
    }

    func testOpposingCurvatureLinksHaveIndependentJetsOnShortNets() throws {
        let west = try SurfaceDesign.network([[[-10,0,0],[-10,10,0]],[[0,0,0],[0,10,0]]])
        let east = try SurfaceDesign.network([[[10,0,3],[10,10,3]],[[20,0,3],[20,10,3]]])
        let a = CADID(), b = CADID()
        for subdivide in [false,true] {
            var panel = try SurfaceDesign.network([[[0,0,0],[0,10,0]],[[10,0,0],[10,10,0]]])
            if subdivide { panel.cage = try panel.cage?.inserting(0.4,alongU:true) }
            panel.matches = [.init(featureID:a,edge:.uStart,sourceEdge:.uEnd,continuity:.G2),
                             .init(featureID:b,edge:.uEnd,sourceEdge:.uStart,continuity:.G2)]
            let resolved = try panel.resolvingSurfaces { $0 == a ? west : east }
            XCTAssertEqual(resolved.cage?.columns,6)
            for rule in resolved.matches {
                let report = try resolved.seamReport(to:rule.featureID == a ? west : east,by:rule)
                XCTAssertLessThan(report.gapMM,1e-8)
                XCTAssertLessThan(report.normalTurnDegrees,1e-5)
                XCTAssertLessThan(report.curvatureJumpPerMM,1e-8)
            }
        }
    }

    func testIndependentMatchedRimsRefineKnotsAndElevateBezierDegree() throws {
        var panel = try SurfaceDesign.network([[[0,0,0],[0,10,0]],[[5,0,1],[5,10,1]],[[10,0,0],[10,10,0]]])
        let left = try SurfaceDesign.boundary([[[-5,0,0],[-5,10,0]],[[0,0,0],[0,10,0]],
                                              [[-5,0,0],[0,0,0]],[[-5,10,0],[0,10,0]]])
        var right = try SurfaceDesign.network([[[10,0,0],[10,5,1],[10,10,0]],[[15,0,0],[15,5,1],[15,10,0]]])
        let a = CADID(), b = CADID()
        panel.matches = [.init(featureID:a,edge:.uStart,sourceEdge:.uEnd,continuity:.G1),
                         .init(featureID:b,edge:.uEnd,sourceEdge:.uStart,continuity:.G2)]
        for _ in 0...1 {
            panel = try panel.resolvingSurfaces { $0 == a ? left : right }
            XCTAssertEqual(panel.cage?.rows,6)
            for rule in panel.matches {
                let report = try panel.seamReport(to:rule.featureID == a ? left : right,by:rule)
                XCTAssertLessThan(report.gapMM,1e-8)
                XCTAssertLessThan(report.normalTurnDegrees,1e-5)
                if rule.continuity == .G2 { XCTAssertLessThan(report.curvatureJumpPerMM,1e-8) }
            }
            right.cage!.poles[2].z += 0.4
        }
    }
}
