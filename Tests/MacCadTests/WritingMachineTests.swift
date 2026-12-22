import XCTest
import MacCadCore
import MacCadSketch
import simd
@testable import MacCad

/// MOD-74, MOD-77. Physical edge geometry alone determines pen travel.
final class WritingMachineTests:XCTestCase {
    func testStrokeCompilationAndLimits() throws {
        let lines=try PenArtwork.svg(#"<svg><path d="M2,1 l2 2 h4 v3 Z M2 2 C4,5 8,3 1,5"/></svg>"#)
        XCTAssertEqual(lines.count,2)
        XCTAssertEqual(lines[0],[[2,-1],[4,-3],[8,-3],[8,-6],[2,-1]])
        XCTAssertThrowsError(try PenArtwork.svg("M0 -1 L1"))
        XCTAssertThrowsError(try PenArtwork.svg("M0 0 A 2 2 0 1 1 1 0"))
        XCTAssertThrowsError(try WritingMachine.solve(.init(lines:[[[3,4],[3,4]]])))
        let options=try WritingMachine.solve(.init(lines:try PenArtwork.lettering("CAD")))
        XCTAssertEqual(options.count,3)
        XCTAssertTrue(options[0].choice.warnings.isEmpty)
        let tight=try WritingMachine.solve(.init(bed:219,compactM3:true))
        XCTAssertTrue(tight.allSatisfy { $0.choice.requiredBedMM==220 && !$0.choice.warnings.isEmpty })
        let tiny=try WritingMachine.solve(.init(torqueLimit:0.001,bed:20))
        XCTAssertTrue(tiny.allSatisfy{$0.choice.warnings.count>=2})
        let design=options[0]
        for axis in 0..<3 {
            let rim=design.rims[axis]
            for i in rim.indices {
                let angle=Double(i)*360/Double(rim.count)
                let r=WritingBank.radius(rim,axis:axis,degrees:angle)
                let gain=axis==2 ? 1:design.choice.gain
                XCTAssertEqual((r-design.choice.radiusMM)*gain,design.route[i][axis],accuracy:1e-7)
            }
        }
    }

    @MainActor func testRebuildReadsChangedRimWithoutProgrammedKeys() async throws {
        let doc=try makeDocument()
        defer { doc.cancelOperations() }
        let design=try XCTUnwrap(WritingMachine.solve(.init(samples:120)).first)
        try await WritingMachine.install(design,in:doc,revision:doc.part.package.manifest.revision,preview:false)
        var package=doc.part.package
        let old=try XCTUnwrap(package.manifest.compoundMotion)
        let nib=try XCTUnwrap(old.writingBank?.nib)
        XCTAssertTrue(old.joints.allSatisfy { $0.track==nil && $0.swing==nil })
        guard case .sketch(var s)=package.manifest.features[0].parameters,
              case .line(let a,let p)=s.entities[29].curve,
              case .line(_,let b)=s.entities[30].curve else { return XCTFail("Missing cam edges") }
        let vertex=p+simd_normalize(p)*0.2
        s.entities[29]=SketchEntity(.line(a,vertex),id:s.entities[29].id)
        s.entities[30]=SketchEntity(.line(vertex,b),id:s.entities[30].id)
        package.manifest.features[0].parameters = .sketch(s)
        let changed=try await PartEvaluator(geometry:doc.geometry).evaluate(package)
        let rig=try XCTUnwrap(changed.package.manifest.compoundMotion)
        let before=try XCTUnwrap(old.pose([90,0,0])[nib])
        let after=try XCTUnwrap(rig.pose([90,0,0])[nib])
        XCTAssertEqual(after.translation.x-before.translation.x,design.choice.gain*0.2,accuracy:1e-7)
        XCTAssertEqual(after.translation.z,before.translation.z)
    }
}
