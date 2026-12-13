import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class HelicalBodyPatternTests: XCTestCase {
    func testSwitchingBetweenCircleAndHelixSeparatesSweepAndStepFormulas() throws {
        var command = ModelCommand(kind: .bodyPattern, amount: "").usingParameters([
            "total": .init(kind: .angle, value: .pi), "rotate_by": .init(kind: .angle, value: -.pi / 3)
        ])
        command.patternKind = .circular
        command.circularCount = "5"
        command.circularCenterX = "0"
        command.circularCenterY = "0"
        command.circularSweep = "total"
        command.setHelicalPattern(true, unit: .mm)
        command.axialStep = "-2.5"
        let initial = try XCTUnwrap(command.helicalPatternSpan(unit: .mm))
        XCTAssertEqual(initial.angle, .pi, accuracy: 1e-10)
        XCTAssertEqual(initial.rise, -10)
        command.circularSweep = "rotate_by"
        command.setHelicalPattern(false, unit: .mm)
        XCTAssertEqual(command.circularSweep, "total")
        command.setHelicalPattern(true, unit: .mm)
        XCTAssertEqual(command.circularSweep, "rotate_by")
        command.omittedBodyPositions = [.circular(instance: 5)]
        let span = try XCTUnwrap(command.helicalPatternSpan(unit: .mm))
        XCTAssertEqual(span.instance, 4)
        XCTAssertEqual(span.angle, -.pi, accuracy: 1e-10)
        XCTAssertEqual(span.rise, -7.5)
    }

    func testAxialStepRequiresCircularPositionsAndPreservesLegacyCircles() throws {
        let ring = CutPattern.circular(try .init(count: 4, center: .zero, sweep: .pi / 3))
        let old = try BodyPatternParameters(plane: .xy, pattern: ring)
        let data = try JSONEncoder().encode(old)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertNil(fields["axialStep"])
        XCTAssertEqual(try JSONDecoder().decode(BodyPatternParameters.self, from: data), old)
        for invalid in [NSNull(), 0, -0.0009, 100_001] as [Any] {
            fields["axialStep"] = invalid
            let bytes = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertThrowsError(try JSONDecoder().decode(BodyPatternParameters.self, from: bytes))
        }
        let grid = CutPattern.rectangular(try .init(columns: 2, rows: 1, columnSpacing: 7, rowSpacing: 0))
        XCTAssertThrowsError(try BodyPatternParameters(plane: .xy, pattern: grid, axialStep: 2))
    }

    @MainActor func testHelixUsesSignedStepsAndKeepsTheOriginalIndexAfterSkippingACopy() async throws {
        let history = makeHistory()
        let box = try await geometry.box(width: 4, depth: 2, height: 3)
        let (seed, _) = try await addImportedBody(box, name: "Vane", to: history)
        let ring = CutPattern.circular(try .init(count: 6, center: Point2(10, 4), sweep: .pi / 2))
        let pattern = try BodyPatternParameters(plane: .xy, pattern: ring, axialStep: -5, omittedPositions: [.circular(instance: 3)])
        let fan = Feature(.bodyPattern(pattern), inputs: [.target(seed)])
        try await append(fan, to: history)
        let part = try await roundTrip(history, named: "Spiral vanes.maccad")
        let copies = part.bodies.filter { $0.version.featureId == fan.id }
        XCTAssertEqual(copies.count, 4)
        let minima: [SIMD3<Double>] = [SIMD3(12, -6, -5), SIMD3(6, 10, -15), SIMD3(0, 0, -20), SIMD3(12, -6, -25)]
        for (copy, expected) in zip(copies, minima) {
            XCTAssertLessThan(simd_distance(copy.scene.properties.minimum, expected), 1e-7)
        }
        XCTAssertEqual(history.current.bodies.map(\.id), part.bodies.map(\.id))
    }

    @MainActor func testHelicalCopiesOnAnObliqueFaceRiseAlongTheNormal() async throws {
        let history = makeHistory()
        let box = try await geometry.box(width: 4, depth: 2, height: 3)
        let (seed, _) = try await addImportedBody(box, name: "Arm", to: history)
        let (_, block) = try await makeStock(in: history, size: Point2(8, 6), thickness: 2)
        let unposed = try bodyFor(block.id, in: history)
        let pose = RigidTransform(rotation: SIMD3(.pi / 4, 0, 0), translation: SIMD3(30, 40, 50))
        let move = try await add(.transform(pose), inputs: [.target(unposed.version)], to: history)
        let support = try bodyFor(move.id, in: history)
        let normal = simd_normalize(SIMD3<Double>(0, -1, 1))
        let key = try await support.planarFace(normal: normal, geometry: geometry)
        let frame = try await geometry.patternFaceFrame(of: key, on: support.scene.solid)
        let center = Point2(7, -3)
        let circle = CutPattern.circular(try .init(count: 3, center: center, sweep: -.pi / 4))
        let pivot = frame.world(center)
        for parallel in [false, true] {
            let parameters = try BodyPatternParameters(faceFrame: frame, pattern: circle,
                                                       keepOrientation: parallel, axialStep: 8)
            let array = Feature(.bodyPattern(parameters), inputs: [.target(seed), .face(support.version, key)])
            try await append(array, to: history)
            let copies = history.current.bodies.filter { $0.version.featureId == array.id }
            XCTAssertEqual(copies.count, 2)
            for (index, copy) in copies.enumerated() {
                let step = Double(index + 1)
                let turn = simd_quatd(angle: -step * Double.pi / 4, axis: normal)
                let offset = SIMD3<Double>(2, 1, 1.5) - pivot
                let expected = pivot + turn.act(offset) + normal * (step * 8)
                let props = copy.scene.properties
                XCTAssertLessThan(simd_distance((props.minimum + props.maximum) / 2, expected), 1e-6)
                if parallel {
                    XCTAssertLessThan(simd_distance(props.maximum - props.minimum, SIMD3(4, 2, 3)), 1e-6)
                }
            }
        }
    }
}

extension HelicalBodyPatternTests {
    @MainActor func testHelixCommandRetainsTheStepFormulasAndReusesEveryOutput() async throws {
        let (history, seed, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        func dimensions(_ pitch: Int, degrees: Int) throws -> [DocumentParameter] {
            [.init(name: "climb", kind: .length, formula: try .init("\(pitch) mm", unit: .mm)),
             .init(name: "twist", kind: .angle, formula: try .init("\(degrees) deg", unit: .mm))]
        }
        try await setParameters(dimensions(6, degrees: 60), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectBody(seed.id)
        doc.beginCommand(.bodyPattern)
        await doc.previewCommand {
            $0.setHelicalPattern(true, unit: .mm)
            $0.patternPlane = .xy
            $0.circularCount = "5"
            $0.circularCenterX = "10"
            $0.circularCenterY = "4"
            $0.circularSweep = "twist"
            $0.axialStep = "climb"
        }
        XCTAssertTrue(doc.canApplyPreview)
        await doc.changeAndWait { $0.axialStep = "0" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertEqual(doc.inputIssue?.fields, [.axialStep])
        await doc.changeAndApply { $0.axialStep = "climb" }
        let record = try XCTUnwrap(doc.selectedRecord)
        let copies = doc.part.bodies.filter { $0.version.featureId == record.id }
        XCTAssertEqual(copies.count, 4)
        for (i, copy) in copies.enumerated() {
            XCTAssertEqual(copy.scene.properties.minimum.z, 6 * Double(i + 1), accuracy: 1e-7)
        }
        doc.editFeature(record.id)
        XCTAssertEqual(doc.command?.helicalPattern, true)
        XCTAssertEqual(doc.command?.circularSweep, "twist")
        XCTAssertEqual(doc.command?.axialStep, "climb")
        doc.cancelCommand()
        history.open(try await history.prepareOpen(doc.part.package))
        try await setParameters(dimensions(-4, degrees: 90), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Descending turns.maccad")
        for (i, copy) in copies.enumerated() {
            let updated = try XCTUnwrap(saved.versions[copy.version])
            XCTAssertEqual(updated.scene.properties.minimum.z, -4 * Double(i + 1), accuracy: 1e-7)
            if i == 3 {
                XCTAssertLessThan(simd_distance(updated.scene.properties.minimum, SIMD3(0, 0, -16)), 1e-7)
            }
        }
    }
}

extension HelicalBodyPatternTests {
    @MainActor func testHelicalJoinAndIndependentCopiesReplayTheSameAxialPlacement() async throws {
        let history = makeHistory()
        let (source, _) = try await makeStock(in: history, size: Point2(8, 4), thickness: 4)
        func step(_ value: Double) throws -> DocumentParameter {
            .init(name: "rise", kind: .length, formula: try .init("\(value) mm", unit: .mm))
        }
        try await setParameters([step(3)], in: history)
        let ring = CutPattern.circular(try .init(count: 3, center: Point2(4, 2), sweep: .pi / 2))
        let expression = FeatureExpression(field: .axialStep, formula: try .init("rise", unit: .mm))
        func pattern(_ result: BodyCopyResult) throws -> Feature {
            let parameters = try BodyPatternParameters(plane: .xy, pattern: ring, result: result, axialStep: 3)
            return Feature(.bodyPattern(parameters), inputs: [.target(source.version)], expressions: [expression])
        }
        let separate = try pattern(.newBody), fused = try pattern(.joinSource)
        try await append([separate, fused], to: history)
        let versions = history.current.bodies.filter { $0.version.featureId == separate.id }.map(\.version)
        let joined = BodyVersion(source.id, fused.id)
        XCTAssertEqual(try XCTUnwrap(history.current.versions[joined]).scene.properties.maximum.z, 10, accuracy: 1e-7)
        try await setParameters([step(2.5)], in: history, checkDownstream: true)
        let replay = try await roundTrip(history, named: "Helical overlap.maccad")
        XCTAssertEqual(replay.active[source.id], joined)
        XCTAssertNil(replay.independentBodyCopy(joined, producedBy: fused))
        let body = try XCTUnwrap(replay.versions[joined])
        // Adjacent plates overlap in a 4 × 4 square through 1.5 mm of height.
        assertSolid(body.scene.properties, volume: 336, min: SIMD3(0, -2, 0), max: SIMD3(8, 6, 9),
                    volumeAccuracy: 1e-6, boundsAccuracy: 1e-7)
        let operands = try XCTUnwrap(replay.joinedBodyCopies[fused.id])
        XCTAssertEqual(operands.count, 2)
        XCTAssertEqual(versions.count, 2)
        for (i, pair) in zip(versions, operands).enumerated() {
            let (version, operand) = pair
            let copy = try XCTUnwrap(replay.versions[version])
            let info = try XCTUnwrap(replay.independentBodyCopy(version, producedBy: separate))
            XCTAssertEqual(info.source, source.version)
            let expected: SIMD3<Double> = i == 0 ? SIMD3(4, 6, 2.5) : SIMD3(0, 2, 5)
            for motion in [info.placement, operand.placement] {
                guard case .move(let rotation, let translation) = motion else { return XCTFail("Expected a rigid placement.") }
                let point = rotation.act(SIMD3(8, 2, 0)) + translation
                XCTAssertLessThan(simd_distance(point, expected), 1e-7)
            }
            let bounds = try await geometry.properties(of: operand.solid)
            XCTAssertLessThan(simd_distance(bounds.minimum, copy.scene.properties.minimum), 1e-7)
            XCTAssertLessThan(simd_distance(bounds.maximum, copy.scene.properties.maximum), 1e-7)
        }
    }
}
