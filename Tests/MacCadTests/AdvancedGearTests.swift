import Foundation
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class AdvancedGearTests: XCTestCase {
    func testNautilusBevelSolidPreservesBoreAndScalesOuterSection() async throws {
        let service = geometry
        let cylindrical = try SpurGearParameters(teeth: 24, module: 4, faceWidth: 19.2)
        let blank = try await service.spurGear(cylindrical, id: CADID())
        let properties = try await service.properties(of: blank)
        let expected = properties.volume * (1 + 0.7 + 0.49) / 3 - Double.pi * 16 * 16 * 19.2
        for angle in [0.0, Double.pi / 9] {
            let gear = try SpurGearParameters(teeth: 24, module: 4, faceWidth: 19.2, boreDiameter: 32,
                                              helixAngle: angle, bevelMateTeeth: 32)
            XCTAssertEqual(gear.apexDistance, 64)
            XCTAssertEqual(gear.endScale, 0.7, accuracy: 1e-12)
            XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: JSONEncoder().encode(gear)), gear)
            let solid = try await service.spurGear(gear, id: CADID())
            let result = try await service.properties(of: solid)
            XCTAssertEqual(result.solidCount, 1)
            XCTAssertEqual(result.volume, expected, accuracy: expected * 1e-5)
            XCTAssertEqual(result.maximum.z, 19.2, accuracy: 1e-4)
        }
    }

    func testWormLeadAndWatertightMultispanSolid() async throws {
        let service = geometry
        for starts in [1, -2] {
            let worm = try SpurGearParameters(teeth: 12, module: 2, faceWidth: 10, boreDiameter: 8, wormStarts: starts)
            XCTAssertEqual(worm.faceTwist, 10 / Double(starts), accuracy: 1e-10)
            let solid = try await service.spurGear(worm, id: CADID())
            let result = try await service.properties(of: solid)
            XCTAssertEqual(result.solidCount, 1)
            XCTAssertGreaterThan(result.volume, .pi * (9.5 * 9.5 - 16) * 10)
            XCTAssertLessThan(result.volume, .pi * (14 * 14 - 16) * 10)
        }
    }

    @MainActor func testMCPDriveRecipesResolveSignedSpeedsAfterPlacement() async throws {
        let server = MacCadMCP(application: Application())
        for worm in [false, true] {
            let document = try makeDocument()
            defer { document.cancelOperations() }
            var arguments: MacCadMCP.Object = ["layout": worm ? "worm" : "differential", "moduleMM": 2,
                                              "faceWidthMM": 6, "driverTeeth": 18, "wheelTeeth": 24, "motorRPM": 60]
            if worm { arguments["wormStarts"] = -2 } else { arguments["spiralDegrees"] = 15 }
            let report = try server.gearDrive(.init(values: arguments))
            let steps = try XCTUnwrap(report["steps"] as? [MacCadMCP.Object])
            let plan = try MacCadModelingPlan(label: "Right-angle drive", objects: steps)
            try server.beginPlan(plan, in: document, revision: 0)
            try await waitUntil(iterations: 2400) { document.modelingPlan?.phase != .preparing }
            let review = try XCTUnwrap(document.modelingPlan)
            XCTAssertEqual(review.phase, .ready, review.issue ?? "")
            try document.applyModelingPlan(id: review.id)
            let motor = try XCTUnwrap(document.part.package.manifest.motorDrive)
            let pair = try MacCadMCP.DrivePair(motor.stages.prefix(2).map { $0.body }, in: document.part)
            XCTAssertEqual(pair.pitches, worm ? 2 : 18)
            let ratios = try motor.resolve(in: document.part).steps.map(\.ratio)
            XCTAssertEqual(ratios, worm ? [1, -2.0 / 24] : [1, -0.75, -1, 0.75])
        }
    }

    func testCrossAxisLimits() {
        XCTAssertThrowsError(try SpurGearParameters(teeth: 24, module: 4, faceWidth: 26, bevelMateTeeth: 32))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 24, module: 4, faceWidth: 19.2, boreDiameter: 61, bevelMateTeeth: 32))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 24, module: 4, faceWidth: 10, bevelMateTeeth: 32, wormStarts: 1))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 12, module: 1, faceWidth: 38, wormStarts: 1))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 12, module: 1, faceWidth: 10, wormStarts: 0))
    }
}
