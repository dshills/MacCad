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
        let service = geometry, solid = try await service.surfaceDesign(p, id: CADID())
        let props = try await service.properties(of: solid), v = 120.0 * 80 * 4 * 0.9
        assertSolid(props, volume: v, volumeAccuracy: 1e-4)
        XCTAssertEqual(props.minimum.y, 7, accuracy: 1e-4); XCTAssertEqual(props.maximum.z, 68, accuracy: 1e-4)
        let mesh = try await service.mesh(for: solid)
        XCTAssertEqual(mesh.faceReferences.count, 10)
        let stl = try await service.verifiedSTL(for: solid)
        XCTAssertEqual(stl.volume, v, accuracy: 0.01*v)
    }

    func testOneSidedDerivativesAtEveryJoinAndPersistence() throws {
        for continuity in SurfaceDesign.Continuity.allCases {
            let p = SurfaceDesign(patches:[crest,end], continuity:continuity, trimU:[0.12,1.14])
            let feature = Feature(.spatial(.surface(p)), inputs:[]), data = try JSONEncoder().encode(feature)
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
        XCTAssertEqual(grid.columns,2); XCTAssertEqual(grid.rows,2)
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
        XCTAssertEqual(center.gaussianPerMM2,-0.0001,accuracy:1e-10); XCTAssertEqual(center.depthMM,7.5)
        let solid = try await geometry.surfaceDesign(grid,id:CADID()), volume = 120.0*80*7.5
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
            XCTAssertEqual(cross[0].gapMM,0,accuracy:1e-9); XCTAssertGreaterThan(cross[0].normalTurnDegrees,0.1)
            XCTAssertEqual(cross[1].normalTurnDegrees,0,accuracy:1e-9)
            XCTAssertEqual(cross[1].curvatureJumpPerMM,0,accuracy:1e-10)
        }
        grid.setSeam(.G1,alongU:false,after:0)
        XCTAssertEqual(try grid.section(atU:0.52).seams[0].normalTurnDegrees,0,accuracy:1e-9)
        let solid = try await geometry.surfaceDesign(grid,id:CADID()), volume = 120.0*80*4*0.98*0.93
        assertSolid(try await geometry.properties(of:solid),volume:volume,volumeAccuracy:1e-4)
        grid.resize(alongU:true,adding:true)
        XCTAssertEqual(grid.seamsU,[.G1,.G2])
        grid.resize(alongU:false,adding:false)
        XCTAssertEqual(grid.seamsV,[.G1]); XCTAssertEqual(grid.patches.count,6)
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
        XCTAssertThrowsError(try panel.probe(atU:1.1,atV:0.3)); XCTAssertThrowsError(try panel.section(atU:-0.01))
        XCTAssertThrowsError(try panel.subdividing(alongU:true).subdividing(alongU:true))
    }
}

extension SurfaceDesignTests {
    func testSculptLocksTrimmedEdgesAndTangentsWhileChangingTheProbe() async throws {
        var filled = crest
        filled.fill = true
        let base = SurfaceDesign(axisU:[0,1,0], axisV:[0,0,1], patches:[filled,end], trimU:[0.08,1.02], trimV:[-0.03,0.87])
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
            for v in [0.25,0.75] { XCTAssertEqual(try dent.probe(atU:u,atV:v).positionMM.z,-4,accuracy:1e-9) }
        }
        XCTAssertThrowsError(try dent.analysis(field:.bend,intervals:0))
        var crease = SurfaceDesign(patches:[flat,flat,flat,flat],continuity:.G0,rows:2)
        // Only the low-U, low-V patch rises, approaching both seams from below.
        crease.patches[0].heights[10] = 10
        let scan = try crease.analysis(field:.bend,intervals:8)
        XCTAssertEqual(scan.values.count,4); XCTAssertEqual(scan.values[0].count,81)
        XCTAssertEqual(scan.maximum.patch,1); XCTAssertEqual(scan.minimum.value,0)
        XCTAssertGreaterThan(scan.maximum.value,0.001); XCTAssertGreaterThan(scan.joins[0].normalTurnDegrees.value,1)
        XCTAssertGreaterThan(scan.joins[1].principalJumpPerMM.value,0.001)
        XCTAssertEqual(scan.joins[0].normalTurnDegrees.atU,0.5)
        XCTAssertEqual(scan.joins[1].normalTurnDegrees.atV,0.5)
        XCTAssertLessThan(scan.joins[1].normalTurnDegrees.atU,0.5)
        let gaussian = try crease.analysis(field:.gaussian)
        XCTAssertLessThan(gaussian.minimum.value,0); XCTAssertGreaterThan(gaussian.maximum.value,0)
    }
}

extension SurfaceDesignTests {
    func testWingDeformationMatchesSolidLatticeAndExactMidChord() async throws {
        let flat = SurfaceDesign.Patch(heights:Array(repeating:0,count:16))
        let tip = SurfaceDesign.Wing(sweepMM:20,riseMM:12,tipScale:0.6,twistDegrees:-12)
        var blade = SurfaceDesign(width:200,height:50,depth:4,patches:[flat],wing:tip)
        let root = try blade.probe(atU:0.5,atV:0)
        XCTAssertLessThan(simd_length(root.positionMM-[100,0,0]),1e-9)
        XCTAssertLessThan(simd_length(root.normal-[0,0,1]),1e-9)
        let angle = -12.0 * Double.pi/180, end = SIMD3<Double>(200,45+15*cos(angle),12+15*sin(angle))
        let lattice = try blade.lattice(intervalsU:8,intervalsV:6)
        XCTAssertLessThan(simd_distance(lattice[6][8],end),1e-9)
        XCTAssertLessThan(simd_distance(try blade.section(atU:1).spans[0].last!.localMM,end),1e-9)
        let grid = try blade.subdividing(alongU:true).subdividing(alongU:false), q = try grid.probe(atU:0.25,atV:0.5)
        XCTAssertLessThan(simd_distance(q.positionMM,[50,30,3]),1e-9)
        let body = try await geometry.surfaceDesign(grid,id:CADID())
        // Vertical thickness times the integral of chord projection.
        let volume = 200*50*4 * (2 + 0.6*cos(angle))/3
        assertSolid(try await geometry.properties(of:body),volume:volume,volumeAccuracy:1e-4)
        let mesh = try await geometry.verifiedSTL(for:body)
        XCTAssertEqual(mesh.volume,volume,accuracy:0.01*volume)
        blade.wing?.symmetric = false
        XCTAssertLessThan(simd_distance(try blade.probe(atU:0,atV:0.5).positionMM,[0,25,0]),1e-9)
        XCTAssertLessThan(simd_distance(try blade.probe(atU:0.5,atV:0.5).positionMM,[100,35,6]),1e-9)
    }

    func testFreeformPolesSurviveSplitTrimSculptAndKeepDerivativeContinuity() async throws {
        var p = SurfaceDesign(origin:[3,-4,5],axisU:[0,1,0],axisV:[0,0,1],patches:[crest],
                              trimU:[0.02,0.98],trimV:[-0.04,1.04],
                              wing:.init(sweepMM:14,riseMM:7,tipScale:0.86,twistDegrees:6))
        let old = try p.probe(atU:0.5,atV:0.5)
        try p.movePole(patch:0,column:2,row:1,by:[5,-3,7])
        let changed = try p.probe(atU:0.5,atV:0.5), expected = old.positionMM + SIMD3<Double>(7,5,-3)*(9.0/64)
        XCTAssertEqual(simd_distance(expected,changed.positionMM),0,accuracy:1e-9)
        let grid = try p.subdividing(alongU:true).subdividing(alongU:false)
        XCTAssertEqual(try JSONDecoder().decode(SurfaceDesign.self,from:JSONEncoder().encode(grid)),grid)
        let scan = try grid.analysis(field:.gaussian)
        XCTAssertEqual(scan.joins.count,2)
        for join in scan.joins {
            XCTAssertLessThan(join.normalTurnDegrees.value,1e-8)
            XCTAssertLessThan(join.principalJumpPerMM.value,1e-8)
        }
        let sculpt = try grid.sculpted(atU:0.42,atV:0.34,liftMM:3,spreadMM:[20,10],border:.tangent)
        for (u,v) in [(0.02,0.3),(0.3,1.04),(0.42,0.34),(0.81,-0.03)] {
            let a = try p.probe(atU:u,atV:v), b = try grid.probe(atU:u,atV:v)
            XCTAssertLessThan(simd_distance(a.positionMM,b.positionMM),1e-8)
            XCTAssertLessThan(simd_distance(a.normal,b.normal),1e-8)
            XCTAssertEqual(a.gaussianPerMM2,b.gaussianPerMM2,accuracy:1e-9)
            let c = try sculpt.probe(atU:u,atV:v)
            XCTAssertEqual(c.positionMM.y,b.positionMM.y,accuracy:1e-8)
            XCTAssertEqual(c.positionMM.z,b.positionMM.z,accuracy:1e-8)
            if u == 0.42 { XCTAssertEqual(c.positionMM.x,b.positionMM.x+3,accuracy:1e-8) }
        }
        let before = try await geometry.surfaceDesign(grid,id:CADID())
        let after = try await geometry.surfaceDesign(sculpt,id:CADID())
        let volume = try await geometry.properties(of:before).volume
        assertSolid(try await geometry.properties(of:after),volume:volume,volumeAccuracy:1e-4)
    }

    func testFreeformRejectsFoldAndDrivenPoleWithoutPartialEdit() throws {
        let flat = SurfaceDesign.Patch(heights:Array(repeating:0,count:16))
        var p = SurfaceDesign(patches:[flat,flat])
        let initial = p
        XCTAssertThrowsError(try p.movePole(patch:1,column:2,row:1,by:[0,3,0]))
        XCTAssertThrowsError(try p.movePole(patch:0,column:1,row:1,by:[-21,0,0]))
        XCTAssertThrowsError(try p.movePole(patch:0,column:1,row:1,by:[0,.infinity,8])); XCTAssertEqual(p,initial)
        p.wing = .init(tipScale:0.1)
        p.trimU = [-0.2,1]
        XCTAssertThrowsError(try p.validate())
        p.wing = nil
        p.patches[0].offsets = [.zero]
        XCTAssertThrowsError(try p.validate())
    }
}

extension SurfaceDesignTests {
    private var quarter:SurfaceDesign {
        let poles:[SIMD3<Double>] = [[20,0,0],[20,0,50],[20,20,0],[20,20,50],[0,20,0],[0,20,50]]
        let w=sqrt(0.5)
        return SurfaceDesign(cage:.init(degreeU:2,degreeV:1,columns:3,poles:poles,weights:[1,1,w,w,1,1]),depth:2)
    }

    func testRationalCylinderOffsetIntersectionsAndSubdivision() async throws {
        let panel=quarter
        let probe=try panel.probe(atU:0.5,atV:0.4)
        XCTAssertEqual(probe.positionMM.x,sqrt(200),accuracy:1e-9)
        XCTAssertEqual(probe.positionMM.z,20,accuracy:1e-9)
        XCTAssertEqual(probe.minimumCurvaturePerMM,-0.05,accuracy:1e-10)
        XCTAssertEqual(probe.maximumCurvaturePerMM,0,accuracy:1e-10)
        let solid=try await geometry.surfaceDesign(panel,id:CADID())
        let props=try await geometry.properties(of:solid)
        assertSolid(props,volume:.pi*0.25*(400-324)*50,volumeAccuracy:0.02)
        var folded=panel
        folded.depth=22
        do {
            _ = try await geometry.surfaceDesign(folded,id:CADID())
            XCTFail("An offset beyond the radius would fold through the cylinder axis.")
        } catch SketchError.invalid(let reason) {
            XCTAssertFalse(reason.isEmpty)
        }
        let split=try panel.subdividing(alongU:true)
        XCTAssertEqual(split.cage?.columns,4)
        XCTAssertEqual(try JSONDecoder().decode(SurfaceDesign.self,from:JSONEncoder().encode(split)),split)
        let report=try split.analysis(field:.bend)
        XCTAssertEqual(report.minimum.value,0.05,accuracy:1e-10)
        XCTAssertEqual(report.maximum.value,0.05,accuracy:1e-10)
        for t in [0,0.14,0.5,0.88,1] {
            XCTAssertEqual(simd_distance(try split.probe(atU:t,atV:0.6).positionMM,
                                         try panel.probe(atU:t,atV:0.6).positionMM),0,accuracy:1e-9)
        }
        let plane=SurfaceDesign(cage:.init(degreeU:1,degreeV:1,columns:2,
             poles:[[-2,-2,25],[-2,22,25],[22,-2,25],[22,22,25]]),depth:2)
        let curves=try panel.intersections(with:plane)
        XCTAssertEqual(curves.count,1)
        for p in curves.flatMap({$0}) {
            XCTAssertEqual(p.z,25,accuracy:1e-5); XCTAssertEqual(hypot(p.x,p.y),20,accuracy:1e-5)
        }
        var trimmed=panel
        trimmed.trimU=[0.25,0.75]; trimmed.trimV=[0.1,0.7]
        let matches=try trimmed.projecting([[24,24,20],[20,0,-5]])
        XCTAssertEqual(matches[0].atU,0.5,accuracy:1e-7); XCTAssertEqual(matches[0].atV,0.4,accuracy:1e-7)
        XCTAssertEqual(matches[1].atU,0.25,accuracy:1e-7); XCTAssertEqual(matches[1].atV,0.1,accuracy:1e-7)
        let cropped=try await geometry.surfaceDesign(trimmed,id:CADID())
        let rim=try panel.probe(atU:0.25,atV:0).positionMM
        let angle=Double.pi/2-2*atan2(rim.y,rim.x)
        assertSolid(try await geometry.properties(of:cropped),volume:angle*38*30,volumeAccuracy:0.02)
    }

    func testNURBSOverhangValidationAndNormalWall() async throws {
        var panel=SurfaceDesign(cage:.init(degreeU:3,degreeV:1,columns:4,
            poles:[[0,0,0],[0,40,0],[40,0,0],[40,40,0],[40,0,55],[40,40,55],[15,0,55],[15,40,55]]),depth:2)
        XCTAssertLessThan(try panel.probe(atU:1,atV:0.5).normal.z,-0.99)
        let solid=try await geometry.surfaceDesign(panel,id:CADID())
        let mesh=try await geometry.mesh(for:solid)
        XCTAssertEqual(mesh.faceReferences.count,6)
        let original=panel
        try panel.movePole(patch:0,column:2,row:1,by:[-6,1,4])
        XCTAssertNotEqual(panel,original)
        panel.cage?.knotsU=[0,0,0,0,1,1,1,1]
        try panel.validate()
        panel.cage?.knotsU=[0,1]
        XCTAssertThrowsError(try panel.validate())
        panel.cage?.knotsU=nil
        panel.cage?.weights=[1,1,1,1,1,1,1,0]
        XCTAssertThrowsError(try panel.validate())
        panel=original
        panel.trimV=[-0.2,1]
        XCTAssertThrowsError(try panel.validate())
        panel=original
        panel.cage?.degreeU=Int.max
        XCTAssertThrowsError(try panel.validate())
    }
}

extension SurfaceDesignTests {
    func testMatchingCageStitchAndG2BridgeMatchRims() async throws {
        func strip(_ offset:Double) -> SurfaceDesign {
            var points=[SIMD3<Double>]()
            for j in 0..<4 {
                let x=Double(j)*10+offset
                let z=x*x/100-(j==1 || j==2 ? 1:0)
                points += [[x,0,z],[x,20,z]]
            }
            return .init(cage:.init(degreeU:3,degreeV:1,columns:4,poles:points),depth:1)
        }
        let a=strip(0), b=strip(30), c=strip(45)
        XCTAssertThrowsError(try a.joined(to:c,using:.stitch))
        let joined=try a.joined(to:b,using:.stitch)
        XCTAssertEqual(joined.cage?.columns,6); XCTAssertEqual(joined.cage?.knotsU,[0,0,0,0,0.5,0.5,1,1,1,1])
        for u in [0,0.24,0.5,0.71,1] {
            let sample=try joined.probe(atU:u,atV:0.3)
            XCTAssertEqual(sample.positionMM.x,60*u,accuracy:1e-9)
            XCTAssertEqual(sample.positionMM.z,36*u*u,accuracy:1e-9)
        }
        let bridge=try a.joined(to:c,using:.curvature,reach:0.5)
        for v in [0.0,0.5,1.0] {
            for start in [true,false] {
                let side=try (start ? a:c).probe(atU:start ? 1:0,atV:v)
                let join=try bridge.probe(atU:start ? 0:1,atV:v)
                XCTAssertEqual(simd_distance(side.positionMM,join.positionMM),0,accuracy:1e-9)
                XCTAssertEqual(simd_distance(side.normal,join.normal),0,accuracy:1e-9)
                XCTAssertEqual(side.maximumCurvaturePerMM,join.maximumCurvaturePerMM,accuracy:1e-10)
            }
        }
        _ = try await geometry.surfaceDesign(bridge,id:CADID())
        _ = try await geometry.surfaceDesign(joined,id:CADID())
        let pattern=try bridge.zebraGrid(intervals:24,plan:false)
        XCTAssertEqual(pattern.bands.count,25)
        XCTAssertTrue(pattern.bands.flatMap{$0}.allSatisfy{(0...1).contains($0)})
    }
}

extension SurfaceDesignTests {
    func testContinueRationalSpanAtEitherEndAndRejectWeightCollapse() async throws {
        var panel=quarter
        panel.cage=try XCTUnwrap(quarter.cage).inserting(0.3,alongU:true)
        for edge in SurfaceDesign.Edge.allCases {
            let extended=try panel.extending(edge,fraction:0.5)
            let start=edge == .uStart || edge == .vStart
            let uAxis=edge == .uStart || edge == .uEnd
            let growth=0.5*(uAxis ? (start ? 0.3:0.7):1)
            func mapped(_ t:Double) -> Double { (t+(start ? growth:0))/(1+growth) }
            for u in [0.0,0.14,0.3,0.68,1] {
                for v in [0.0,0.32,1.0] {
                    let a=try panel.probe(atU:u,atV:v)
                    let b=try extended.probe(atU:uAxis ? mapped(u):u,atV:uAxis ? v:mapped(v))
                    XCTAssertEqual(simd_distance(a.positionMM,b.positionMM),0,accuracy:1e-9)
                    XCTAssertEqual(simd_distance(a.normal,b.normal),0,accuracy:1e-9)
                }
            }
            let outer=try extended.probe(atU:uAxis ? (start ? 0:1):0.5,atV:uAxis ? 0.5:(start ? 0:1))
            XCTAssertEqual(hypot(outer.positionMM.x,outer.positionMM.y),20,accuracy:1e-8)
            if uAxis { XCTAssertLessThan(start ? outer.positionMM.y:outer.positionMM.x,0) }
            else { XCTAssertEqual(outer.positionMM.z,start ? -25:75,accuracy:1e-8) }
            let solid=try await geometry.surfaceDesign(extended,id:CADID())
            let properties=try await geometry.properties(of:solid)
            XCTAssertGreaterThan(properties.volume,950*Double.pi)
        }
        panel.trimU=[0.15,1]
        XCTAssertThrowsError(try panel.extending(.uStart,fraction:0.5))
        let cropped=try panel.extending(.uEnd,fraction:0.5)
        XCTAssertEqual(cropped.trimU.x,0.15/1.35,accuracy:1e-10)
        var singular=quarter
        singular.cage?.weights=[1,1,1,1,0.1,0.1]
        XCTAssertThrowsError(try singular.extending(.uEnd,fraction:1))
    }
}

extension SurfaceDesignTests {
    func testRegionTrimRetainsOneSideAndRebuildsOnRestore() async throws {
        func plane(_ points:[SIMD3<Double>]) -> SurfaceDesign {
            SurfaceDesign(cage:.init(degreeU:1,degreeV:1,columns:2,poles:points),depth:2)
        }
        let panel = plane([[0,0,0],[0,80,0],[100,0,0],[100,80,0]])
        let cutter = plane([[30,-10,-20],[30,-10,20],[60,90,-20],[60,90,20]])
        let left = try panel.trimmed(by:cutter,keepUV:[0.2,0.5])
        let restored = try JSONDecoder().decode(SurfaceDesign.self,from:JSONEncoder().encode(left))
        XCTAssertEqual(restored,left)
        let right = try panel.trimmed(by:cutter,keepUV:[0.8,0.5])
        for (design,volume) in [(restored,7200.0),(right,8800.0)] {
            let solid = try await geometry.surfaceDesign(design,id:CADID())
            let props = try await geometry.properties(of:solid)
            assertSolid(props,volume:volume,volumeAccuracy:1e-5)
        }
        let point = try left.projecting([[66,40,9]])[0].positionMM
        XCTAssertEqual(point.x,33+0.3*point.y,accuracy:1e-6)
        XCTAssertEqual(try right.projecting([[66,40,9]])[0].positionMM.x,66,accuracy:1e-6)
        let stop = plane([[90,-10,-5],[90,-10,5],[90,90,-5],[90,90,5]])
        XCTAssertTrue(try left.intersections(with:stop).isEmpty)
        XCTAssertFalse(try right.intersections(with:stop).isEmpty)
        XCTAssertThrowsError(try panel.trimmed(by:cutter,keepUV:[-1,0.2]))
        XCTAssertThrowsError(try left.joined(to:right,using:.tangent))
        let onEdge = try panel.trimmed(by:cutter,keepUV:[0.45,0.5])
        let inside = plane([[30,4,-10],[30,4,10],[50,70,-10],[50,70,10]])
        for invalid in [onEdge,try panel.trimmed(by:inside,keepUV:[0.5,0.5])] {
            do {
                _ = try await geometry.surfaceDesign(invalid,id:CADID())
                XCTFail("An ambiguous or incomplete split cannot identify a retained region")
            } catch is GeometryFailure {}
        }
    }

    func testMutualTrimFollowsLaterEditsToTheFirstFace() throws {
        func plane(_ points:[SIMD3<Double>]) -> SurfaceDesign {
            SurfaceDesign(cage:.init(degreeU:1,degreeV:1,columns:2,poles:points),depth:2)
        }
        let first = plane([[0,0,0],[0,80,0],[100,0,0],[100,80,0]])
        let second = plane([[30,-10,-20],[30,-10,20],[60,90,-20],[60,90,20]])
        let otherID = CADID()
        var edit = SurfaceEdit(design:try first.trimmed(by:second,keepUV:[0.2,0.5]),editing:true)
        edit.mutual = (otherID,try second.trimmed(by:first,keepUV:[0.5,0.2]))
        XCTAssertEqual(try edit.resolvedMutual()?.design,edit.mutual?.design)
        try edit.design.movePole(patch:0,column:0,row:0,by:[0,0,4])
        edit.design.trimU = [0.05,1]
        let paired = try XCTUnwrap(edit.resolvedMutual())
        XCTAssertEqual(paired.id,otherID)
        XCTAssertEqual(paired.design.region?.cutter,edit.design.cage)
        XCTAssertEqual(paired.design.region?.trimU,edit.design.trimU)
        XCTAssertEqual(paired.design.region?.keepUV,SIMD2(0.5,0.2))
        XCTAssertEqual(paired.design.cage,second.cage)
    }

    func testCrossAxisCurvatureBlendRefinesUnequalRimsAndMatchesBothEnds() async throws {
        var a = [SIMD3<Double>](), b = [SIMD3<Double>]()
        for i in 0..<4 {
            for j in 0..<4 {
                a.append([Double(i)*10,Double(j)*10,i==1 ? 1:0])
                b.append([Double(j)*10,Double(3-i)*10+48,2])
            }
        }
        let c = SurfaceDesign.Cage(degreeU:3,degreeV:3,columns:4,poles:a)
        let d = SurfaceDesign.Cage(degreeU:3,degreeV:3,columns:4,poles:b)
        let first = SurfaceDesign(cage:try c.inserting(0.3,alongU:true),depth:1)
        let second = SurfaceDesign(cage:try d.inserting(0.5,alongU:false),depth:1)
        let bridge = try first.joined(to:second,using:.curvature,reach:0.5,endReach:0.6,from:.vEnd,to:.uEnd)
        XCTAssertEqual(bridge.cage?.rows,6)
        for v in [0.0,0.1,0.3,0.8,1] {
            let from = try first.probe(atU:1-v,atV:1), to = try second.probe(atU:1,atV:1-v)
            for (u,target) in [(0.0,from),(1.0,to)] {
                let sample = try bridge.probe(atU:u,atV:v)
                XCTAssertEqual(simd_distance(sample.positionMM,target.positionMM),0,accuracy:1e-8)
                XCTAssertEqual(simd_distance(sample.normal,target.normal),0,accuracy:1e-8)
                XCTAssertEqual(sample.minimumCurvaturePerMM,target.minimumCurvaturePerMM,accuracy:1e-8)
            }
        }
        _ = try await geometry.surfaceDesign(bridge,id:CADID())
        XCTAssertThrowsError(try first.joined(to:second,using:.curvature,endReach:0))
    }
}

extension SurfaceDesignTests {
    func testVerticalSplineCutterVolumeAgainstNormalOffsetIntegral() async throws {
        // A vertical offset over y = 9 - 141u(1-u), x = 288u - 144.
        // Neither curved skin contributes to a Z projection. The 1 mm
        // inward offset has area arcLength - (total tangent turn)/2.
        var poles = [SIMD3<Double>]()
        for x in [-144.0,-48,48,144] {
            for z in [-18.0,14,50,87] { poles.append([x,abs(x)>100 ? 9 : -38,z]) }
        }
        let surface = SurfaceDesign(cage:.init(degreeU:3,degreeV:3,columns:4,poles:poles),depth:1)
        let solid = try await geometry.surfaceDesign(surface,id:CADID())
        let props = try await geometry.properties(of:solid)
        let length = hypot(288.0,141.0)/2 + 288.0*288/282*asinh(141.0/288)
        assertSolid(props,volume:105*(length-atan(141.0/288)),volumeAccuracy:0.001)
    }
}
