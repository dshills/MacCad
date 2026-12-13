import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class HelicalCoilTests: XCTestCase {
    func testRejectsContactBeforeSendingTheProfileToTheKernel() throws {
        func tightlyWound(_ pitch: Double, turns: Double = 2) throws -> HelicalCoilParameters {
            try HelicalCoilParameters(meanDiameter: 8, wireDiameter: 4, pitch: pitch, turns: turns)
        }
        // Axial spacing can exceed the wire diameter while the turns still intersect.
        XCTAssertThrowsError(try tightlyWound(4.03)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.coilPitch, .coilWire])
        }
        let short = try tightlyWound(1, turns: 0.5)
        XCTAssertEqual(short.rise, 0.5)
        let valid = try tightlyWound(4.06)
        let bytes = try JSONEncoder().encode(valid)
        XCTAssertEqual(try JSONDecoder().decode(HelicalCoilParameters.self, from: bytes), valid)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for (key, value) in [("meanDiameter", 7.99), ("wireDiameter", 4.01), ("turns", 0.2),
                             ("pitch", 4), ("phase", 7), ("unused", 0)] {
            var changed = fields
            changed[key] = value
            let data = try JSONSerialization.data(withJSONObject: changed)
            XCTAssertThrowsError(try JSONDecoder().decode(HelicalCoilParameters.self, from: data), key)
        }
        XCTAssertThrowsError(try tightlyWound(251, turns: 40))
        XCTAssertThrowsError(try tightlyWound(.infinity))
    }

    func testFractionalCoilsPlaceBothCapsNormalToTheHelixAndPreserveTheirKeys() async throws {
        let service = geometry, id = CADID()
        var references = [String]()
        for hand in LeadScrewHand.allCases {
            let phase = hand == .right ? Double.pi / 3 : -.pi / 9
            let turns = hand == .right ? 3.25 : 2.75
            let pitch = hand == .right ? 6.0 : 9.0
            let coil = try HelicalCoilParameters(meanDiameter: 24, wireDiameter: 3, pitch: pitch,
                                                 turns: turns, hand: hand, phase: phase)
            let solid = try await service.helicalCoil(coil, id: id)
            let mesh = try await service.mesh(for: solid)
            XCTAssertEqual(mesh.planarFaceKeys.count, 2)
            var caps = [(String, SIMD3<Double>, SIMD3<Double>)]()
            for key in mesh.planarFaceKeys {
                let ref = try XCTUnwrap(mesh.faceReferences[key])
                let cap = try await service.planarFaceCentroid(of: ref, on: solid)
                caps.append((ref, cap.centroid, cap.normal))
            }
            caps.sort { $0.1.z < $1.1.z }
            if references.isEmpty { references = caps.map { $0.0 } }
            XCTAssertEqual(caps.map { $0.0 }, references)
            for (index, cap) in caps.enumerated() {
                let direction = hand == .right ? 1.0 : -1.0
                let t = index == 0 ? 0.0 : turns
                let a = phase + direction * 2 * Double.pi * t
                let center = SIMD3(12 * cos(a), 12 * sin(a), t * pitch)
                let slope = pitch / (2 * Double.pi)
                let normal = simd_normalize(SIMD3(-12 * direction * sin(a), 12 * direction * cos(a), slope))
                XCTAssertLessThan(simd_distance(cap.1, center), 1e-4)
                XCTAssertLessThan(simd_distance(cap.2, index == 0 ? -normal : normal), 1e-5)
            }
            let properties = try await service.properties(of: solid)
            XCTAssertEqual(properties.maximum.z - properties.minimum.z, coil.overallHeight, accuracy: 0.001)
            let volume = Double.pi * 2.25 * hypot(24 * .pi, pitch) * turns
            assertSolid(properties, volume: volume, volumeAccuracy: volume * 1e-5)
        }
    }

    func testQuarterTurnAndLongHelixMatchWireVolume() async throws {
        let service = geometry
        for p in [try HelicalCoilParameters(meanDiameter: 2, wireDiameter: 0.2, pitch: 0.25, turns: 0.25),
                  try HelicalCoilParameters(meanDiameter: 16, wireDiameter: 2, pitch: 3, turns: 40, hand: .left),
                  try HelicalCoilParameters(meanDiameter: 8, wireDiameter: 4, pitch: 4.06, turns: 3)] {
            let solid = try await service.helicalCoil(p, id: CADID())
            let properties = try await service.properties(of: solid)
            let volume = p.wireLength * .pi * p.wireDiameter * p.wireDiameter / 4
            assertSolid(properties, volume: volume, volumeAccuracy: volume * 1e-4)
        }
    }

    func testFractionalTurnScrubbingKeepsTheFormulaAcrossUnitChanges() throws {
        let values: [String: ParameterValue] = ["wraps": .init(kind: .number, value: 4)]
        var draft = ModelCommand(kind: .helicalCoil, amount: "").usingParameters(values)
        draft.loadHelicalCoil(nil, unit: .mm)
        draft.coilTurns = "wraps"
        draft.coilHand = .left
        let turns = try XCTUnwrap(ModelNumericInput(.coilTurns, for: draft, sketchSpace: .datum))
        _ = try turns.scrub(to: 4.25, unit: .mm, gesture: nil, previous: nil, in: &draft)
        let feature = try draft.feature(unit: .mm)
        guard case .helicalCoil(let coil) = feature.parameters else { return XCTFail("Expected a helical coil.") }
        let inline = InlineSolidDimension.fields(of: feature.parameters)
        XCTAssertEqual(inline.first { $0.0 == .coilTurns }?.2, 4.25)
        var edited = ModelCommand(id: feature.id, kind: .helicalCoil, amount: "")
        edited.loadHelicalCoil(coil, unit: .inch)
        let next = edited.usingParameters(["wraps": .init(kind: .number, value: 8)], expressions: feature.expressions)
        let changed = try next.resolvedHelicalCoil(unit: .inch)
        XCTAssertEqual(changed.turns, 8.25)
        XCTAssertEqual(changed.hand, .left)
        XCTAssertEqual(changed.meanDiameter, coil.meanDiameter, accuracy: 1e-8)
    }

    @MainActor func testCoilPitchEditsKeepTheOutputAndPreserveTheLastValidPreview() async throws {
        let history = makeHistory()
        func spacing(_ text: String) throws -> [DocumentParameter] {
            [.init(name: "spacing", kind: .length, formula: try .init(text, unit: .mm))]
        }
        try await setParameters(spacing("6 mm"), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        XCTAssertTrue(doc.canBegin(.helicalCoil))
        doc.beginCommand(.helicalCoil)
        await doc.previewCommand {
            $0.coilDiameter = "22"
            $0.coilWire = "3"
            $0.coilPitch = "spacing"
            $0.coilTurns = "4.5"
            $0.coilPhase = "-45"
            $0.coilHand = .left
        }
        let preview = try doc.firstPreviewBody()
        await doc.changeAndWait { $0.coilPitch = "3" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertTrue(doc.previewBodies.first?.scene.solid === preview.scene.solid)
        await doc.changeAndApply { $0.coilPitch = "spacing" }
        let feature = try XCTUnwrap(doc.selectedRecord)
        let body = try doc.firstBody()
        doc.editFeature(feature.id)
        XCTAssertEqual(doc.command?.coilPitch, "spacing")
        XCTAssertEqual(doc.command?.coilHand, .left)
        doc.cancelCommand()
        history.open(try await history.prepareOpen(doc.part.package))
        try await setParameters(spacing("9 mm"), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Adjustable coil.maccad")
        let taller = try XCTUnwrap(saved.versions[body.version])
        let expected = try HelicalCoilParameters(meanDiameter: 22, wireDiameter: 3, pitch: 9, turns: 4.5)
        let bounds = taller.scene.properties
        XCTAssertEqual(bounds.maximum.z - bounds.minimum.z, expected.overallHeight, accuracy: 0.001)
        XCTAssertEqual(Set(body.scene.mesh.faceReferences.values), Set(taller.scene.mesh.faceReferences.values))
        let library = try await history.captureLibraryPart(bodyID: body.id)
        let copied = try XCTUnwrap(library.package.manifest.features.first)
        XCTAssertNotEqual(copied.id, feature.id)
        XCTAssertEqual(copied.outputs.first?.provenanceKey, Feature.helicalCoilOutputKey(for: copied.id))
    }
}
