import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class GearRackTests: XCTestCase {
    func testGearRackWireFormatAndDimensionLimits() throws {
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let rack = try GearRackParameters(teeth: 7, module: 2, faceWidth: 8, baseThickness: 4,
                                          toothThinning: 0.1, travel: -12.5, leftExtension: 7.5, rightExtension: 1000,
                                          helixAngle: -.pi / 4, herringbone: true)
        let data = try encoder.encode(rack)
        XCTAssertEqual(try decoder.decode(GearRackParameters.self, from: data), rack)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let invalid: [(String, Double, ModelInputError.Field)] = [
            ("teeth", 1, .gearTeeth), ("teeth", 121, .gearTeeth), ("module", 0.49, .gearModule),
            ("faceWidth", 1001, .amount), ("baseThickness", 0, .rackBase), ("baseThickness", 1001, .rackBase),
            ("toothThinning", -0.01, .gearThinning), ("toothThinning", 0.51, .gearThinning),
            ("travel", -10_001, .rackTravel), ("travel", 10_001, .rackTravel),
            ("helixAngle", .pi / 4 + 0.001, .gearHelix),
            ("leftExtension", -0.01, .rackLeftExtension), ("leftExtension", 1000.01, .rackLeftExtension),
            ("rightExtension", -0.01, .rackRightExtension), ("rightExtension", 1000.01, .rackRightExtension),
            ("pressureAngleRadians", 14 * .pi / 180, .gearPressure), ("pressureAngleRadians", 26 * .pi / 180, .gearPressure)
        ]
        for (key, value, field) in invalid {
            var bad = record
            bad[key] = value
            let bytes = try JSONSerialization.data(withJSONObject: bad)
            XCTAssertThrowsError(try decoder.decode(GearRackParameters.self, from: bytes), key) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [field])
            }
        }
        for key in ["toothThinning", "travel", "pressureAngleRadians", "leftExtension", "rightExtension",
                    "helixAngle", "herringbone", "extra"] {
            var bad = record
            bad[key] = NSNull()
            let bytes = try JSONSerialization.data(withJSONObject: bad)
            XCTAssertThrowsError(try decoder.decode(GearRackParameters.self, from: bytes), key)
        }
        let standard = try GearRackParameters(teeth: 4, module: 1, faceWidth: 5, baseThickness: 3)
        XCTAssertEqual(standard.pressureAngleRadians, GearRackParameters.pressureAngle)
        let defaults = try encoder.encode(standard)
        let keys = try XCTUnwrap(JSONSerialization.jsonObject(with: defaults) as? [String: Any]).keys
        XCTAssertEqual(Set(keys), ["teeth", "module", "faceWidth", "baseThickness"])
        XCTAssertEqual(try decoder.decode(GearRackParameters.self, from: defaults), standard)
    }

    func testSlantedRackSectionsTrackEachHandAndKeepSquareBacking() async throws {
        let id = CADID(), service = geometry
        func rack(_ slope: Double, mirrored: Bool) throws -> GearRackParameters {
            try GearRackParameters(teeth: 6, module: 2, faceWidth: 12, baseThickness: 4, travel: 3,
                                   leftExtension: 1, rightExtension: 2, helixAngle: atan(slope), herringbone: mirrored)
        }
        let straight = try rack(0, mirrored: false)
        let baseline = try await service.scene(for: service.gearRack(straight, id: id))
        guard case .line(_, let tip) = try straight.profile(id: id).entities[3].curve else {
            return XCTFail("Expected a line up to the first tip.")
        }
        for (slope, mirrored) in [(0.5, false), (-0.5, true)] {
            let parameters = try rack(slope, mirrored: mirrored)
            let solid = try await service.gearRack(parameters, id: id)
            let scene = try await service.scene(for: solid)
            let shift = mirrored ? -3.0 : 6.0
            assertSolid(scene.properties, volume: baseline.properties.volume + abs(shift) * 12 * 4,
                        min: SIMD3(straight.leftEnd + min(0, shift), -6.5, 0),
                        max: SIMD3(straight.rightEnd + max(0, shift), 2, 12))
            let references = Set(scene.mesh.faceReferences.values)
            XCTAssertEqual(references.count, (mirrored ? 6 : 4) * parameters.teeth + 6)
            XCTAssertTrue(Set(baseline.mesh.faceReferences.values).isSubset(of: references))
            for z in [3.0, 9.0] {
                let cut = try await service.section(of: solid, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
                let mesh = try XCTUnwrap(cut).mesh
                let target = SIMD3(tip.x + slope * (mirrored ? min(z, 12 - z) : z), tip.y, z)
                let error = mesh.vertices.map { simd_distance($0.position + mesh.origin, target) }.min()
                XCTAssertLessThan(try XCTUnwrap(error), 1e-6)
            }
        }
    }

    func testRackMountingExtensionsPreserveToothGeometryAndFaceReferences() async throws {
        let id = CADID(), service = geometry
        let rack = try GearRackParameters(teeth: 7, module: 2, faceWidth: 8, baseThickness: 4,
                                          toothThinning: 0.1, travel: -12.5)
        let raw = Feature.Parameters.gearRack(rack)
        let left = FeatureExpression(field: .rackLeftExtension, formula: try .init("pad", unit: .mm))
        let right = FeatureExpression(field: .rackRightExtension, formula: try .init("0.5 in", unit: .mm))
        XCTAssertThrowsError(try raw.resolving([left], parameters: ["pad": .init(kind: .angle, value: 1)]))
        guard case .gearRack(let first) = try raw.resolving([left], parameters: ["pad": .init(kind: .length, value: 6)]),
              case .gearRack(let extended) = try Feature.Parameters.gearRack(first).resolving([right], parameters: [:]) else {
            return XCTFail("Expected a gear rack.")
        }
        XCTAssertEqual(first.leftEnd, rack.leftEnd - 6)
        XCTAssertEqual(first.rightEnd, rack.rightEnd)
        XCTAssertEqual(extended.leftEnd, first.leftEnd)
        XCTAssertEqual(extended.rightEnd, rack.rightEnd + 12.7, accuracy: 1e-12)
        XCTAssertEqual(extended.toothedLength, 14 * .pi, accuracy: 1e-12)
        XCTAssertEqual(extended.length, 14 * .pi + 18.7, accuracy: 1e-12)
        let before = try rack.profile(id: id).entities, after = try extended.profile(id: id).entities
        XCTAssertEqual(after.map(\.id), before.map(\.id))
        // Every edge above the root plane belongs to a tooth.
        let root = -1.25 * rack.module
        for (a, b) in zip(before, after) {
            guard case .line(let p, let q) = a.curve else { return XCTFail("Expected straight rack edges.") }
            if max(p.y, q.y) > root { XCTAssertEqual(a, b) }
        }
        let original = try await service.scene(for: service.gearRack(rack, id: id))
        let updated = try await service.scene(for: service.gearRack(extended, id: id))
        let references = Set(original.mesh.faceReferences.values)
        XCTAssertEqual(references.count, before.count + 2)
        XCTAssertEqual(Set(updated.mesh.faceReferences.values), references)
        let addedVolume = 18.7 * rack.baseThickness * rack.faceWidth
        assertSolid(updated.properties, volume: original.properties.volume + addedVolume,
                    min: SIMD3(rack.travel - 7 * .pi - 6, root - rack.baseThickness, 0),
                    max: SIMD3(rack.travel + 7 * .pi + 12.7, rack.module, rack.faceWidth))
    }

    func testGearRackPressureFormulaMovesFlanksWithoutChangingPitchOrCurveReferences() throws {
        let rack = try GearRackParameters(teeth: 5, module: 1.5, faceWidth: 6, baseThickness: 2, toothThinning: 0.3,
                                          travel: 1.5, pressureAngleRadians: 14.5 * .pi / 180)
        let pressure = FeatureExpression(field: .gearPressure, formula: try .init("25 deg", unit: .mm))
        let travel = FeatureExpression(field: .rackTravel, formula: try .init("-10 mm", unit: .mm))
        let raw = Feature.Parameters.gearRack(rack)
        guard case .gearRack(let changed) = try raw.resolving([pressure], parameters: [:]),
              case .gearRack(let moved) = try raw.resolving([travel], parameters: [:]) else {
            return XCTFail("Changed feature kind.")
        }
        XCTAssertEqual(moved.pressureAngleRadians, rack.pressureAngleRadians)
        XCTAssertEqual(changed.pressureAngleRadians, 25 * .pi / 180, accuracy: 1e-12)
        XCTAssertEqual(changed.travel, rack.travel)
        XCTAssertEqual(changed.length, rack.length)
        XCTAssertEqual(changed.pitchToothThickness, rack.pitchToothThickness)
        let id = CADID()
        let original = try rack.profile(id: id), updated = try changed.profile(id: id)
        XCTAssertEqual(original.entities.map(\.id), updated.entities.map(\.id))
        XCTAssertNotEqual(original.entities, updated.entities)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        for candidate in [rack, changed] {
            XCTAssertEqual(try decoder.decode(GearRackParameters.self, from: encoder.encode(candidate)), candidate)
            let gear = try SpurGearParameters(teeth: 32, module: candidate.module, faceWidth: 6,
                                              pressureAngleRadians: candidate.pressureAngleRadians)
            XCTAssertEqual(candidate.basePitch, gear.basePitch, accuracy: 1e-12)
            for entity in try candidate.profile(id: id).entities {
                guard case .line(let a, let b) = entity.curve, a.y * b.y < 0 else { continue }
                XCTAssertEqual(atan(abs((b.x - a.x) / (b.y - a.y))), candidate.pressureAngleRadians, accuracy: 1e-12)
            }
        }
    }

    func testGearRackFlanksMatchSpurPitchAndPressureAngleAtEveryTooth() throws {
        let pinion = try SpurGearParameters(teeth: 24, module: 2, faceWidth: 8, toothThinning: 0.2)
        let pitch = Double.pi * pinion.pitchDiameter / Double(pinion.teeth)
        for count in [4, 5] {
            let rack = try GearRackParameters(teeth: count, module: pinion.module, faceWidth: 8, baseThickness: 3,
                                              toothThinning: pinion.toothThinning, travel: -3.75)
            XCTAssertEqual(rack.circularPitch, pitch, accuracy: 1e-12)
            XCTAssertEqual(rack.length, Double(count) * pitch, accuracy: 1e-12)
            XCTAssertEqual(rack.overallHeight, 7.5, accuracy: 1e-12)
            XCTAssertEqual(rack.pitchToothThickness, pinion.pitchToothThickness, accuracy: 1e-12)
            let profile = try rack.profile(id: CADID())
            var intersections: [Double] = []
            for entity in profile.entities {
                guard case .line(let a, let b) = entity.curve else { return XCTFail("Expected straight rack edges.") }
                guard a.y * b.y < 0 else { continue }
                let slope = (b.x - a.x) / (b.y - a.y)
                XCTAssertEqual(atan(abs(slope)), SpurGearParameters.pressureAngle, accuracy: 1e-12)
                intersections.append(a.x - slope * a.y)
            }
            intersections.sort()
            guard intersections.count == 2 * count else { return XCTFail("Expected two pitch-line crossings per tooth.") }
            for tooth in 0..<count {
                let left = intersections[2 * tooth], right = intersections[2 * tooth + 1]
                let center = rack.travel - rack.length / 2 + (Double(tooth) + 0.5) * pitch
                XCTAssertEqual((left + right) / 2, center, accuracy: 1e-10)
                XCTAssertEqual(right - left, pitch / 2 - pinion.toothThinning, accuracy: 1e-10)
            }
        }
    }

    func testGearRackTravelMovesEveryCurveAndRetainsReferences() throws {
        let id = CADID()
        func draft(_ teeth: Int, _ travel: Double) throws -> SketchDraft {
            try GearRackParameters(teeth: teeth, module: 1.5, faceWidth: 8, baseThickness: 3, travel: travel).profile(id: id)
        }
        let original = try draft(6, 0), moved = try draft(6, 27)
        XCTAssertEqual(moved.entities.map(\.id), original.entities.map(\.id))
        let ids = Set(original.entities.map(\.id))
        XCTAssertEqual(ids.count, original.entities.count)
        for (a, b) in zip(original.entities, moved.entities) {
            for role in [SketchRef.Role.start, .end] {
                let before = try XCTUnwrap(a.curve.point(role)), after = try XCTUnwrap(b.curve.point(role))
                assertDistance(after - before, Point2(27, 0), accuracy: 1e-11)
            }
        }
        let extended = try draft(8, 27)
        XCTAssertTrue(ids.isSubset(of: Set(extended.entities.map(\.id))))
    }

    func testGearRackSolidMatchesTrapezoidAreaAndTravelBoundsAtExtremes() async throws {
        let service = geometry
        let cases = [
            try GearRackParameters(teeth: 2, module: 0.5, faceWidth: 0.1, baseThickness: 0.1, toothThinning: 0.125, travel: -10_000),
            try GearRackParameters(teeth: 6, module: 0.5, faceWidth: 2, baseThickness: 3, toothThinning: 0.125,
                                   pressureAngleRadians: 25 * .pi / 180),
            try GearRackParameters(teeth: 120, module: 5, faceWidth: 1000, baseThickness: 1000, travel: 10_000)
        ]
        for rack in cases {
            let solid = try await service.gearRack(rack, id: CADID())
            let properties = try await service.properties(of: solid)
            // The tooth trapezoid's midpoint is 0.125 modules below the pitch line.
            let m = rack.module, span = Double(rack.teeth) * .pi * m
            let meanWidth = Double.pi * m / 2 - rack.toothThinning + 0.25 * m * tan(rack.pressureAngleRadians)
            let area = span * rack.baseThickness + Double(rack.teeth) * 2.25 * m * meanWidth
            let volume = area * rack.faceWidth
            assertSolid(properties, volume: volume,
                        min: SIMD3(rack.travel - span / 2, -1.25 * m - rack.baseThickness, 0),
                        max: SIMD3(rack.travel + span / 2, m, rack.faceWidth),
                        volumeAccuracy: max(1e-7, volume * 1e-10))
        }
    }
}

extension GearRackTests {
    @MainActor func testRackCommandTravelMovesTheSameBodyAndRestoresItsLink() async throws {
        let history = makeHistory()
        func stroke(_ text: String) throws -> [DocumentParameter] {
            [.init(name: "stroke", kind: .length, formula: try .init(text, unit: .mm))]
        }
        try await setParameters(stroke("-5 mm"), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        XCTAssertTrue(doc.canBegin(.gearRack))
        doc.beginCommand(.gearRack)
        await doc.previewCommand {
            $0.gearTeeth = "16"
            $0.gearModule = "2"
            $0.amount = "9"
            $0.rackBase = "6"
            $0.gearThinning = "0.15"
            $0.rackTravel = "stroke"
        }
        let preview = try doc.firstPreviewBody()
        await doc.changeAndWait { $0.rackBase = "0" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertEqual(doc.inputIssue?.fields, [.rackBase])
        XCTAssertTrue(doc.previewBodies.first?.scene.solid === preview.scene.solid)
        await doc.changeAndApply { $0.rackBase = "6" }
        let feature = try XCTUnwrap(doc.selectedRecord)
        let body = try doc.firstBody()
        XCTAssertEqual(body.scene.properties.minimum.x, -5 - 16 * .pi, accuracy: 1e-6)
        doc.editFeature(feature.id)
        XCTAssertEqual(doc.command?.rackTravel, "stroke")
        doc.cancelCommand()
        history.open(try await history.prepareOpen(doc.part.package))
        try await setParameters(stroke("15 mm"), in: history, checkDownstream: true)
        let saved = try await roundTrip(history, named: "Sliding gear rack.maccad")
        let shifted = try XCTUnwrap(saved.versions[body.version])
        XCTAssertEqual(shifted.scene.properties.minimum.x, 15 - 16 * .pi, accuracy: 1e-6)
        XCTAssertEqual(shifted.scene.properties.volume, body.scene.properties.volume, accuracy: 1e-6)
        let library = try await history.captureLibraryPart(bodyID: body.id)
        let copied = try XCTUnwrap(library.package.manifest.features.first)
        XCTAssertNotEqual(copied.id, feature.id)
        XCTAssertEqual(copied.outputs.first?.provenanceKey, Feature.gearRackOutputKey(for: copied.id))
    }
}
