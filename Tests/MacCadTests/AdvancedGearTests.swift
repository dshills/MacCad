import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class AdvancedGearTests: XCTestCase {
    func testNautilusBevelSolidPreservesBoreAndScalesOuterSection() async throws {
        let service = geometry
        for angle in [0.0, Double.pi / 9] {
            let unbored = try SpurGearParameters(teeth: 24, module: 4, faceWidth: 19.2, helixAngle: angle, bevelMateTeeth: 32)
            let blank = try await service.spurGear(unbored, id: CADID())
            let properties = try await service.properties(of: blank)
            let expected = properties.volume - Double.pi * 16 * 16 * 19.2
            let gear = try SpurGearParameters(teeth: 24, module: 4, faceWidth: 19.2, boreDiameter: 32,
                                              helixAngle: angle, bevelMateTeeth: 32)
            XCTAssertEqual(gear.apexDistance, 64); XCTAssertEqual(gear.endScale, 0.7, accuracy: 1e-12)
            XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: JSONEncoder().encode(gear)), gear)
            let solid = try await service.spurGear(gear, id: CADID())
            let result = try await service.properties(of: solid)
            XCTAssertEqual(result.solidCount, 1); XCTAssertEqual(result.volume, expected, accuracy: expected * 1e-5)
            XCTAssertEqual(result.maximum.z, 19.2, accuracy: 1e-4)
        }
    }

    func testNautilusOpposedFlanksLeaveSpaceAcrossThePitchCone() throws {
        // Sample radial cuts through both cones. Adding the two local pitch
        // coordinates cancels ANY linked input rotation. At overlapping radii
        // the closest possible flank-to-flank space must remain positive.
        for (n, k) in [(24, 32), (20, 36)] {
            let a = Double(k) * 2, b = Double(n) * 2
            let pinion = try SpurGearParameters(teeth: n, module: 4, faceWidth: 0.3 * a, toothThinning: 0.5,
                                                helixAngle: .pi / 9, bevelMateTeeth: k)
            let crown = try SpurGearParameters(teeth: k, module: 4, faceWidth: 0.3 * b, toothThinning: 0.5,
                                               helixAngle: -.pi / 9, bevelMateTeeth: n)
            let p = try XCTUnwrap(pinion.bevelSection), q = try XCTUnwrap(crown.bevelSection)
            var minimum = Double.infinity
            for i in 0...30 {
                let u = 1 - 0.01 * Double(i)
                for j in 0...30 {
                    let v = 1 - 0.01 * Double(j)
                    for y in -20...20 {
                        let t = Double(y), r = hypot(u * b, t) / v, s = hypot(v * a, t) / u
                        if r > pinion.tipDiameter / 2 || s > crown.tipDiameter / 2 { continue }
                        let hp = p.common * log(r / b), hq = q.common * log(s / a)
                        let tiltP = p.phase(r) + pinion.faceTwist * log(v) / log(pinion.endScale)
                        let tiltQ = q.phase(s) + crown.faceTwist * log(u) / log(crown.endScale)
                        let delta = b * (atan2(t, u * b) + tiltP) + a * (tiltQ - atan2(t, v * a))
                        let room = 2 * Double.pi - abs(delta) - b * p.halfAngle(hp) - a * q.halfAngle(hq)
                        minimum = min(minimum, room)
                    }
                }
            }
            XCTAssertGreaterThan(minimum, 0.44); XCTAssertLessThanOrEqual(minimum, 0.500001)
        }
    }

    func testBevelFlankSplinesFollowTheInvolute() throws {
        for (n, k, spiral) in [(12, 12, 0.0), (12, 60, 0.0), (18, 36, Double.pi / 9)] {
            let pressure = n == 12 ? SpurGearParameters.pressureAngleRange.upperBound : SpurGearParameters.pressureAngle
            let gear = try SpurGearParameters(teeth: n, module: 5, faceWidth: 5, pressureAngleRadians: pressure,
                                              helixAngle: spiral, bevelMateTeeth: k)
            let section = try XCTUnwrap(gear.bevelSection)
            let step = 2 * Double.pi / Double(n)
            var worst = 0.0, count = 0
            for edge in try section.profile(id: CADID(), gear: gear).entities {
                guard case .spline(let a, let b, let c, let d) = edge.curve else { continue }
                count += 1
                for i in 0...20 {
                    let t = Double(i) / 20, u = 1 - t
                    let head = (u * u * u) * a + (3 * u * u * t) * b
                    let tail = (3 * u * t * t) * c + (t * t * t) * d
                    let p = head + tail
                    let r = simd_length(p), h = section.common * log(r / section.pitch)
                    let angle = (atan2(p.y, p.x) - gear.phase - section.phase(r)).remainder(dividingBy: step)
                    worst = max(worst, r * abs(abs(angle) - section.halfAngle(h)))
                }
            }
            XCTAssertGreaterThanOrEqual(count, 12 * n)
            XCTAssertLessThan(worst, 0.001)
        }
    }

    func testWormLeadAndWatertightMultispanSolid() async throws {
        let service = geometry
        for starts in [1, -2] {
            let worm = try SpurGearParameters(teeth: 12, module: 2, faceWidth: 10, boreDiameter: 8, wormStarts: starts)
            XCTAssertEqual(worm.faceTwist, 10 / Double(starts), accuracy: 1e-10)
            let solid = try await service.spurGear(worm, id: CADID())
            let result = try await service.properties(of: solid)
            XCTAssertEqual(result.solidCount, 1); XCTAssertGreaterThan(result.volume, .pi * (9.5 * 9.5 - 16) * 10)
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
