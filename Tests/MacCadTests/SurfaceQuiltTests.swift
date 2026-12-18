import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class SurfaceQuiltTests: XCTestCase {
    typealias P = SIMD3<Double>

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
                XCTAssertEqual(scene.properties.solidCount,0)
                XCTAssertEqual(scene.properties.volume,0)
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
        XCTAssertEqual(properties.solidCount,1)
        XCTAssertEqual(properties.volume,1000,accuracy:1e-6)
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
}
