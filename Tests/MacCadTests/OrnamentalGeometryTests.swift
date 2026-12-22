import XCTest
import MacCadCore
import MacCadSketch
import simd
@testable import MacCad

/// MOD-79. The native editor and MCP consume the same solid recipe.
final class OrnamentalGeometryTests: XCTestCase {
    func testGeometryAndLimits() throws {
        var r = OrnamentRecipe()
        let p = try OrnamentPlan(r)
        XCTAssertEqual(p.count,144)
        XCTAssertEqual(p.loops[0][0].x,32,accuracy:1e-7)
        r.phaseDegrees = 180
        XCTAssertEqual(try OrnamentPlan(r).loops[0][0].x,28,accuracy:1e-7)
        r.innerMM = 29
        XCTAssertThrowsError(try OrnamentPlan(r))
        r.kind = .guilloche
        XCTAssertThrowsError(try OrnamentPlan(r))
        r.innerMM = 6
        let bands = try OrnamentPlan(r)
        XCTAssertEqual(bands.loops.count,6)
        XCTAssertGreaterThan(bands.areaMM2,0)
        XCTAssertLessThan(bands.areaMM2,.pi*900)
        r.rows = 10
        r.lobes = 48
        for kind in [OrnamentRecipe.Kind.guilloche,.relief,.knurl,.lace] {
            r.kind = kind
            XCTAssertThrowsError(try OrnamentPlan(r))
        }
    }

    @MainActor func testCreatePreviewUpdateAndRecipeRoundTrip() async throws {
        for kind in OrnamentRecipe.Kind.allCases {
            let doc = try makeDocument()
            defer { doc.cancelOperations() }
            var r = OrnamentRecipe(kind:kind)
            r.rows = 2
            r.lobes = 6
            let plan = try OrnamentPlan(r)
            let before = doc.part.package.manifest.revision
            let checked = try await plan.apply(doc,revision:before,preview:true,replace:nil,support:nil)
            XCTAssertEqual(doc.part.package.manifest.revision,before)
            XCTAssertTrue(doc.part.package.manifest.features.isEmpty)
            let made = try await plan.apply(doc,revision:before,preview:false,replace:nil,support:nil)
            XCTAssertEqual(doc.part.bodies.count,1)
            let p = try XCTUnwrap(doc.part.bodies.first?.scene.properties)
            let blank = Double.pi * r.radiusMM * r.radiusMM * r.thicknessMM
            let expected = switch kind {
            case .rosette: plan.areaMM2 * r.thicknessMM
            case .lace: blank - plan.areaMM2 * r.thicknessMM
            case .knurl, .relief: blank + plan.areaMM2 * r.depthMM
            case .guilloche: blank - plan.areaMM2 * r.depthMM
            }
            XCTAssertEqual(p.volume,expected,accuracy:0.001)
            XCTAssertEqual(checked.volumeMM3,made.volumeMM3,accuracy:0.001)
            r.lobes = 7
            let updated = try await OrnamentPlan(r).apply(doc,revision:doc.part.package.manifest.revision,
                    preview:false,replace:made.ornamentID,support:nil)
            XCTAssertEqual(updated.bodyID,made.bodyID)
            let data = try JSONEncoder().encode(doc.part.package.manifest.features)
            let list = OrnamentPlan.entries(try JSONDecoder().decode([Feature].self,from:data))
            XCTAssertEqual(list.first?.recipe,r)
        }
    }
}
