import XCTest
@testable import MacCad

final class MechanismCatalogTests: XCTestCase {
    private func design(_ item: MechanismPart, _ inputs: [String:Double] = [:]) throws -> MechanismPart.Design {
        try item.design(frame:PartFrame(center:.init(3,4,5), axis:.init(1,0,0)), prefix:"test", inputs:inputs)
    }

    func testCatalogDimensionsCreateBoundedPlans() throws {
        for item in MechanismPart.allCases {
            let result = try design(item)
            let recipe = result.recipe
            _ = try MacCadModelingPlan(label:item.name, objects:recipe.steps)
            XCTAssertLessThanOrEqual(recipe.steps.count + (recipe.definitions.isEmpty ? 0 : 1),
                                     MacCadModelingPlan.maximumModeledEdits, item.name)
            XCTAssertFalse(result.metrics.isEmpty, item.name)
            XCTAssertTrue(result.metrics.values.allSatisfy(\.isFinite))
            for field in item.fields {
                XCTAssertThrowsError(try design(item, [field.key:field.range.upperBound + 1]))
                if field.integer { XCTAssertThrowsError(try design(item, [field.key:field.sample+0.5])) }
            }
        }
        XCTAssertThrowsError(try design(.cam, ["camLift":8]))
        XCTAssertThrowsError(try design(.cam, ["discMM":22,"liftMM":14]))
        XCTAssertThrowsError(try design(.spiral, ["teeth":12,"moduleMM":1]))
        XCTAssertThrowsError(try design(.compression, ["wireMM":4,"pitchMM":4]))
        XCTAssertThrowsError(try design(.hydraulic, ["extensionMM":81]))
    }

    func testKinematicsUseRollerCenterAndCardanVelocity() throws {
        let cam = try design(.cam, ["liftMM":14, "discMM":48])
        XCTAssertEqual(cam.trace.first?["followerXMM"],37)
        XCTAssertEqual(cam.trace[18]["followerXMM"],23)
        XCTAssertEqual(try XCTUnwrap(cam.trace[9]["followerXMM"]),sqrt(900.0-49), accuracy:1e-9)
        let joint = try design(.cardan, ["bendDegrees":60])
        XCTAssertEqual(try XCTUnwrap(joint.trace[9]["speedRatio"]),2,accuracy:1e-9)
        XCTAssertEqual(try XCTUnwrap(joint.trace[0]["speedRatio"]),0.5,accuracy:1e-9)
        let bearing = try design(.roller)
        let pitch = try XCTUnwrap(bearing.metrics["pitchDiameterMM"])
        let ratio = try XCTUnwrap(bearing.metrics["cageSpeedRatio"])
        let spin = try XCTUnwrap(bearing.metrics["rollerSpinRatio"])
        XCTAssertEqual(pitch*ratio + 6*spin,0,accuracy:1e-9)
    }

    func testDifferentialPressureAndCoilRate() throws {
        let cylinder = try design(.pneumatic, ["boreMM":20,"strokeMM":40,"extensionMM":40,"pressureMPa":0.6])
        XCTAssertEqual(try XCTUnwrap(cylinder.metrics["extendN"]),60 * .pi,accuracy:1e-9)
        XCTAssertEqual(try XCTUnwrap(cylinder.metrics["retractN"]),45 * .pi,accuracy:1e-9)
        XCTAssertEqual(cylinder.metrics["travelRemainingMM"],0)
        let k = try XCTUnwrap(design(.compression).metrics["rateNPerMM"])
        XCTAssertEqual(try XCTUnwrap(design(.compression,["wireMM":4]).metrics["rateNPerMM"]),16*k,accuracy:1e-9)
        XCTAssertEqual(try XCTUnwrap(design(.compression,["turns":14]).metrics["rateNPerMM"]),k/2,accuracy:1e-9)
    }
}
