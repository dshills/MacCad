import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SurfaceDesignTests: XCTestCase {
    private let crest = SurfaceDesign.Patch(heights: [0,4,4,0, 5,22,22,5, 9,35,35,9, 10,38,38,10])
    private let end = SurfaceDesign.Patch(heights: [10,38,38,10, 8,23,23,8, 4,16,16,4, 0,3,3,0])

    func testCoonsFillAndStitchedSolidWithTrimExtensionAndRotation() async throws {
        var patch = crest
        patch.fill = true
        let p = SurfaceDesign(origin: [20,-8,4], axisU: [0,1,0], axisV: [0,0,1],
                              patches: [patch,end], continuity: .G1, trimU: [0.125,1.125], trimV: [-0.1,0.8])
        let z = p.controlHeights()
        XCTAssertEqual(z[0][5], 17.0, accuracy: 1e-8)
        let service = geometry
        let solid = try await service.surfaceDesign(p, id: CADID())
        let props = try await service.properties(of: solid)
        let v = 120.0 * 80 * 4 * 0.9
        assertSolid(props, volume: v, volumeAccuracy: 1e-4)
        XCTAssertEqual(props.minimum.y, 7, accuracy: 1e-4)
        XCTAssertEqual(props.maximum.z, 68, accuracy: 1e-4)
        let mesh = try await service.mesh(for: solid)
        XCTAssertEqual(mesh.faceReferences.count, 10)
        let stl = try await service.verifiedSTL(for: solid)
        XCTAssertEqual(stl.volume, v, accuracy: 0.01*v)
    }

    func testOneSidedDerivativesAtEveryJoinAndPersistence() throws {
        for continuity in SurfaceDesign.Continuity.allCases {
            let p = SurfaceDesign(patches:[crest,end], continuity:continuity, trimU:[0.12,1.14])
            let feature = Feature(.spatial(.surface(p)), inputs:[])
            let data = try JSONEncoder().encode(feature)
            XCTAssertEqual(try JSONDecoder().decode(Feature.self, from:data), feature)
            for v in [0, 0.27, 0.5, 0.92, 1] {
                let seam = try XCTUnwrap(p.section(atV:v).seams.first)
                XCTAssertEqual(seam.gapMM, 0, accuracy:1e-10)
                XCTAssertEqual(seam.turnDegrees < 1e-8, continuity != .G0)
                XCTAssertEqual(seam.curvatureJumpPerMM < 1e-9, continuity == .G2)
            }
        }
        let plane = SurfaceDesign(patches:[.init(heights: Array(repeating: 0, count:16))])
        XCTAssertThrowsError(try plane.section(atV:1.001))
        XCTAssertTrue(try plane.section(atV:0).spans[0].allSatisfy { $0.curvaturePerMM == 0 })
    }

    func testRejectInvalidPolesDegenerateFramesAndTrim() throws {
        var p = SurfaceDesign(patches:[crest])
        p.trimU = [1,1]
        XCTAssertThrowsError(try p.validate())
        p.trimU = [0,1]; p.axisU = p.axisV
        XCTAssertThrowsError(try p.validate())
        p.axisU = [1,0,0]; p.patches[0].heights[0] = .nan
        XCTAssertThrowsError(try p.validate())
        p.patches[0].heights = []
        XCTAssertThrowsError(try JSONDecoder().decode(SurfaceDesign.self, from: JSONEncoder().encode(p)))
    }

    func testDoubleSplitPreservesSaddleDerivativesAndBilinearDepth() async throws {
        // z = 0.01(x-60)(y-40), where x and y are measured in the rotated working frame.
        var z = [Double]()
        for x in [-60.0,-20,20,60] {
            for j in 0...3 { z.append(0.01*x*(Double(j)*80/3-40)) }
        }
        let patch = SurfaceDesign.Patch(heights:z,fill:true)
        let base = SurfaceDesign(origin:[15,8,3],axisU:[0,1,0],axisV:[0,0,1],patches:[patch],endDepths:[6,8,12])
        let grid = try base.subdividing(alongU:true).subdividing(alongU:false)
        XCTAssertEqual(grid.columns,2)
        XCTAssertEqual(grid.rows,2)
        XCTAssertFalse(grid.patches.contains(where: \.fill))
        for (u,v) in [(0.0,0.13),(0.17,0.9),(0.5,0.5),(0.96,0.73),(1,1)] {
            let a = try base.probe(atU:u,atV:v), b = try grid.probe(atU:u,atV:v)
            XCTAssertEqual(simd_distance(a.positionMM,b.positionMM),0,accuracy:1e-9)
            XCTAssertEqual(simd_distance(a.normal,b.normal),0,accuracy:1e-9)
            XCTAssertEqual(a.gaussianPerMM2,b.gaussianPerMM2,accuracy:1e-12)
        }
        let center = try grid.probe(atU:0.5,atV:0.5)
        XCTAssertEqual(simd_distance(center.normal,[1,0,0]),0,accuracy:1e-10)
        XCTAssertEqual(center.minimumCurvaturePerMM,-0.01,accuracy:1e-10)
        XCTAssertEqual(center.maximumCurvaturePerMM,0.01,accuracy:1e-10)
        XCTAssertEqual(center.gaussianPerMM2,-0.0001,accuracy:1e-10)
        XCTAssertEqual(center.depthMM,7.5)
        let solid = try await geometry.surfaceDesign(grid,id:CADID())
        let volume = 120.0*80*7.5
        assertSolid(try await geometry.properties(of:solid),volume:volume,volumeAccuracy:1e-4)
        let mesh = try await geometry.mesh(for:solid)
        XCTAssertEqual(mesh.faceReferences.count,16)
        let stl = try await geometry.verifiedSTL(for:solid)
        XCTAssertEqual(stl.volume,volume,accuracy:0.01*volume)
    }

    func testIndependentJoinsAndExtensionAlongBothAxes() async throws {
        var grid = SurfaceDesign(patches:[crest,end,crest,end,crest,end],trimU:[-0.03,0.95],trimV:[0.11,1.04],
                                 rows:3,seamsU:[.G1],seamsV:[.G0,.G2])
        let roundTrip = try JSONDecoder().decode(SurfaceDesign.self,from:JSONEncoder().encode(grid))
        XCTAssertEqual(roundTrip,grid)
        for value in [0.11,0.3,0.58,0.89] {
            let along = try grid.section(atV:value).seams[0]
            XCTAssertEqual(along.normalTurnDegrees,0,accuracy:1e-9)
            XCTAssertGreaterThan(along.curvatureJumpPerMM,0.00001)
            let cross = try grid.section(atU:value).seams
            XCTAssertEqual(cross[0].gapMM,0,accuracy:1e-9)
            XCTAssertGreaterThan(cross[0].normalTurnDegrees,0.1)
            XCTAssertEqual(cross[1].normalTurnDegrees,0,accuracy:1e-9)
            XCTAssertEqual(cross[1].curvatureJumpPerMM,0,accuracy:1e-10)
        }
        grid.setSeam(.G1,alongU:false,after:0)
        XCTAssertEqual(try grid.section(atU:0.52).seams[0].normalTurnDegrees,0,accuracy:1e-9)
        let solid = try await geometry.surfaceDesign(grid,id:CADID())
        let volume = 120.0*80*4*0.98*0.93
        assertSolid(try await geometry.properties(of:solid),volume:volume,volumeAccuracy:1e-4)
        grid.resize(alongU:true,adding:true)
        XCTAssertEqual(grid.seamsU,[.G1,.G2])
        grid.resize(alongU:false,adding:false)
        XCTAssertEqual(grid.seamsV,[.G1])
        XCTAssertEqual(grid.patches.count,6)
        try grid.validate()
    }

    func testRejectRaggedGridInvalidSeamAndInvertedExtension() throws {
        var panel = SurfaceDesign(patches:[crest,end,crest],rows:2)
        XCTAssertThrowsError(try panel.validate())
        panel.rows = 1
        panel.seamsU = [.G0]
        XCTAssertThrowsError(try panel.validate())
        panel.seamsU = nil
        panel.endDepths = [0.05,4,4]
        panel.trimU = [0,1.07]
        XCTAssertThrowsError(try panel.validate())
        panel.trimU = [0,1]
        XCTAssertThrowsError(try panel.probe(atU:1.1,atV:0.3))
        XCTAssertThrowsError(try panel.section(atU:-0.01))
        XCTAssertThrowsError(try panel.subdividing(alongU:true).subdividing(alongU:true))
    }
}

extension SurfaceDesignTests {
    func testSculptLocksTrimmedEdgesAndTangentsWhileChangingTheProbe() async throws {
        var filled = crest
        filled.fill = true
        let base = SurfaceDesign(axisU:[0,1,0], axisV:[0,0,1], patches:[filled,end],
                                 trimU:[0.08,1.02], trimV:[-0.03,0.87])
        let grid = try base.subdividing(alongU:true).subdividing(alongU:false)
        let lifted = try grid.sculpted(atU:0.36,atV:0.3,liftMM:7,spreadMM:[14,18],border:.tangent)
        for (u,v) in [(0.08,0.5),(1.02,0.45),(0.39,-0.03),(0.28,0.87),(0.36,0.3)] {
            let a = try grid.probe(atU:u, atV:v), b = try lifted.probe(atU:u, atV:v)
            XCTAssertEqual(simd_distance(a.positionMM,b.positionMM), u == 0.36 ? 7 : 0,accuracy:1e-8)
            if u == 0.36 { XCTAssertEqual(b.positionMM.x-a.positionMM.x,7,accuracy:1e-8) }
            else { XCTAssertEqual(simd_distance(a.normal,b.normal),0,accuracy:1e-8) }
        }
        let solid = try await geometry.surfaceDesign(lifted,id:CADID())
        assertSolid(try await geometry.properties(of:solid),volume:120*80*4*0.94*0.90,volumeAccuracy:1e-4)
        let report = try lifted.analysis(field:.slope)
        XCTAssertEqual(report.joins.count,4)
        for join in report.joins {
            XCTAssertLessThan(join.normalTurnDegrees.value,1e-8)
            XCTAssertLessThan(join.principalJumpPerMM.value,1e-8)
        }
        XCTAssertThrowsError(try grid.sculpted(atU:0.08,atV:0.5,liftMM:5,spreadMM:[4,8]))
        XCTAssertThrowsError(try grid.sculpted(atU:0.4,atV:0.5,liftMM:5,spreadMM:[4,8],mirrorU:true))
        XCTAssertThrowsError(try base.sculpted(atU:0.4,atV:0.5,liftMM:5,spreadMM:[4,8],border:.tangent))
    }

    func testSculptMirrorAndMapOneSidedSeamExtrema() throws {
        let flat = SurfaceDesign.Patch(heights:Array(repeating:0,count:16))
        let grid = SurfaceDesign(patches:Array(repeating:flat,count:12),rows:3)
        let dent = try grid.sculpted(atU:0.21,atV:0.25,liftMM:-4,spreadMM:[9,12],mirrorU:true,mirrorV:true)
        for u in [0.21,0.79] {
            for v in [0.25,0.75] {
                XCTAssertEqual(try dent.probe(atU:u,atV:v).positionMM.z,-4,accuracy:1e-9)
            }
        }
        XCTAssertThrowsError(try dent.analysis(field:.bend,intervals:0))
        var crease = SurfaceDesign(patches:[flat,flat,flat,flat],continuity:.G0,rows:2)
        // Only the low-U, low-V patch rises, approaching both seams from below.
        crease.patches[0].heights[10] = 10
        let scan = try crease.analysis(field:.bend,intervals:8)
        XCTAssertEqual(scan.values.count,4)
        XCTAssertEqual(scan.values[0].count,81)
        XCTAssertEqual(scan.maximum.patch,1)
        XCTAssertEqual(scan.minimum.value,0)
        XCTAssertGreaterThan(scan.maximum.value,0.001)
        XCTAssertGreaterThan(scan.joins[0].normalTurnDegrees.value,1)
        XCTAssertGreaterThan(scan.joins[1].principalJumpPerMM.value,0.001)
        XCTAssertEqual(scan.joins[0].normalTurnDegrees.atU,0.5)
        XCTAssertEqual(scan.joins[1].normalTurnDegrees.atV,0.5)
        XCTAssertLessThan(scan.joins[1].normalTurnDegrees.atU,0.5)
        let gaussian = try crease.analysis(field:.gaussian)
        XCTAssertLessThan(gaussian.minimum.value,0)
        XCTAssertGreaterThan(gaussian.maximum.value,0)
    }
}
