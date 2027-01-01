import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

// MOD-172 / SCOPE-03. Use the geometry kernel, not a fabricated gap series.
final class ProductionMotionTests: XCTestCase {
    @MainActor func testJournalMotorIsReadOnlyAndReturnsReplayableCriticalPose() async throws {
        let (doc, _) = try await openExampleDocument("225 Achernar Spindle")
        defer { doc.cancelOperations() }
        let part = doc.part
        let ids = try ["Spindle journal", "Bronze liner"].map { name in
            try XCTUnwrap(part.package.manifest.bodies.first { $0.name == name }?.id)
        }
        let args = MacCadMCP.Arguments(values: ["motion": [
            "bodyIDs": ids.map(\.description), "start": 0, "end": 1, "samples": 5, "minimumClearanceMM": 0.015
        ] as MacCadMCP.Object])
        let request: ProductionMotion = try args.required("motion")
        let preset = try XCTUnwrap(ProductionMotion.savedMotor(in: part))
        XCTAssertEqual(preset.bodyIDs, ids)
        XCTAssertEqual(preset.minimumClearanceMM, request.minimumClearanceMM)
        let result = try await request.measure(in: part, geometry: doc.geometry)
        XCTAssertEqual(try jsonRoundTrip(result), result)
        XCTAssertEqual(result.samples.map(\.position), [0, 0.25, 0.5, 0.75, 1])
        XCTAssertEqual(result.unit, "fraction")
        XCTAssertEqual(result.coverage, "sampledOnly")
        for sample in result.samples { XCTAssertEqual(sample.gapMM, 0.03, accuracy: 1e-6) }
        XCTAssertFalse(result.hasOverlap)
        XCTAssertEqual(result.criticalInspection.motorFraction, result.critical.position)
        XCTAssertNil(result.criticalInspection.pose)
        XCTAssertEqual(doc.part.evaluationID, part.evaluationID)
        var invalid = request
        invalid.end = 1.01
        do {
            _ = try await invalid.measure(in: part, geometry: doc.geometry)
            XCTFail("A motor fraction outside 0–1 must fail rather than clamp.")
        } catch is MCPFailure {}
    }

    @MainActor func testReverseSlideSeparatesContactFromOverlapWithoutMovingTheModel() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(thickness: 5, geometry: service)
        let (_, feature) = try await makeStock(in: history, size: [8, 4], origin: [80, 0], thickness: 2)
        let shoe = try bodyFor(feature.id, in: history)
        func face(_ body: EvaluatedBody, _ z: Double) async throws -> AssemblyJoint.Anchor {
            let key = try await body.planarFace(normal: [0, 0, z], geometry: service)
            return try await AssemblyJoint.Anchor(bodyID: body.id, faceKey: key).capturingClocking(for: body, using: service)
        }
        let slide = try await AssemblyJoint(name: "Lift", kind: .slider,
            parent: face(base, 1), child: face(shoe, -1), position: 1, minimum: -1, maximum: 3)
        try history.commit(await history.prepareAssemblyJoints([slide]))
        let before = history.current
        let request = ProductionMotion(bodyIDs: [base.id, shoe.id], samples: 4, motionID: slide.id,
                                       start: 2, end: -1, minimumClearanceMM: 0.1)
        let result = try await request.measure(in: before, geometry: service)
        XCTAssertEqual(result.samples.map(\.position), [2, 1, 0, -1])
        for (sample, distance) in zip(result.samples, [2.0, 1, 0, 0]) {
            XCTAssertEqual(sample.gapMM, distance, accuracy: 1e-7)
        }
        XCTAssertEqual(result.samples[2].overlapMM3, 0)
        XCTAssertTrue(result.hasOverlap)
        XCTAssertGreaterThan(result.critical.overlapMM3, 0)
        XCTAssertEqual(result.criticalInspection.pose?.motionID, slide.id)
        XCTAssertEqual(result.criticalInspection.pose?.target, -1)
        XCTAssertEqual(result.criticalInspection.pose?.unit, "mm")
        XCTAssertEqual(before.evaluationID, history.current.evaluationID)
    }
}
