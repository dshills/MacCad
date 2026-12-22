import XCTest
import MacCadCore
import MacCadSketch
import simd
@testable import MacCad

final class RoseEngineTests: XCTestCase {
    // MOD-80. Cycle closure, inverse gearing, independent ray picks and negative control.
    func testSixDesignsAndLimits() throws {
        let variants=try RoseWorkshop.options(.init())
        XCTAssertEqual(variants.count,6)
        XCTAssertTrue(variants[0].feasible)
        for v in variants {
            let p=v.pattern
            XCTAssertEqual(p.gearing*v.camLobes,12)
            XCTAssertEqual(p.travel(360),0,accuracy:1e-8)
            XCTAssertEqual(p.travel(15),2*p.amplitude,accuracy:1e-8)
            let rim=p.rim
            for angle in [-14.5,30.3,89.5,274.1] {
                let r=WritingBank.radius(rim,axis:0,degrees:angle*Double(p.gearing))
                XCTAssertEqual(p.travel(angle),p.radius(at:0)-r,accuracy:1e-8)
            }
            let full=p.removedVolume(through:360)
            XCTAssertGreaterThan(full,0)
            XCTAssertEqual(p.removedVolume(through:-180),full/2,accuracy:1e-7)
        }
        XCTAssertTrue(try RoseWorkshop.options(.init(stockLimitMM:20)).allSatisfy{!$0.feasible})
        XCTAssertThrowsError(try RoseWorkshop.options(.init(petals:11,gearing:2)))
    }

    // MOD-81/83. Use native B-reps for both blank and finished volume.
    @MainActor func testBuildAndReplaceCartridge() async throws {
        let doc=try makeDocument()
        defer { doc.cancelOperations() }
        let choice=try XCTUnwrap(RoseWorkshop.options(.init()).first)
        let r=doc.part.package.manifest.revision
        let result=try await RoseWorkshop.install(choice,doc:doc,revision:r,preview:false,dialOnly:false)
        XCTAssertEqual(result.removedMM3,choice.pattern.removedVolume(through:360),accuracy:0.0001)
        let rig=try XCTUnwrap(doc.part.package.manifest.compoundMotion)
        let engine=try XCTUnwrap(rig.roseEngine)
        func meshVolume(_ degrees:Double) throws -> Double {
            let visible = engine.displaying(doc.part.visibleBodies,through:degrees)
            let mesh=try XCTUnwrap(visible.first(where:{$0.id==engine.dial})).scene.mesh
            func point(_ i:Int) -> SIMD3<Double> {mesh.vertices[Int(mesh.indices[i])].position}
            var volume=0.0, normal=SIMD3<Double>.zero
            for i in stride(from:0,to:mesh.indices.count,by:3) {
                let a=point(i), b=point(i+1), c=point(i+2)
                normal += simd_cross(b-a,c-a)
                volume += simd_dot(a,simd_cross(b,c))/6
            }
            XCTAssertLessThan(simd_length(normal),1e-7)
            return volume
        }
        let blank=try meshVolume(0)
        XCTAssertGreaterThan(blank,3300)
        for angle in [0.1,15,180.39,-271.25,359.99] {
            let lost = try blank-meshVolume(angle)
            XCTAssertEqual(lost,engine.pattern.removedVolume(through:angle),accuracy:1e-6)
        }
        let t=try XCTUnwrap(rig.pose([15,0,0])[result.dialID])
        let pivot = simd_quatd(angle:t.angle,axis:t.axis).act(SIMD3<Double>(0,0,100))
        XCTAssertEqual(t.translation.x+pivot.x,6.6,accuracy:0.00001)
        let next=try XCTUnwrap(RoseWorkshop.options(.init(petals:8,lanes:2)).first)
        let again=try await RoseWorkshop.install(next,doc:doc,revision:doc.part.package.manifest.revision,preview:false,dialOnly:false)
        XCTAssertEqual(again.dialID,result.dialID)
        XCTAssertEqual(again.camID,result.camID)
        XCTAssertNotEqual(again.removedMM3,result.removedMM3)
    }
}
