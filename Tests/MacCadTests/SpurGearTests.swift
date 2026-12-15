import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SpurGearTests: XCTestCase {
    func testSpokedGearCutsStraightRoundedWindowsThroughHelicalTeethAndSurvivesSTEP() async throws {
        let service = geometry, id = CADID()
        let web = try SpurGearParameters.Spokes(count: 5, width: 4, innerDiameter: 20, outerDiameter: 38,
                                                cornerRadius: 1, angle: 0.37)
        func definition(_ spokes: SpurGearParameters.Spokes?) throws -> SpurGearParameters {
            try .init(teeth: 24, module: 2, faceWidth: 8, boreDiameter: 10, phase: 0.1, helixAngle: 0.42,
                      keyway: .init(width: 3, depth: 1.5), hub: .init(diameter: 16, start: 3, end: 4), spokes: spokes)
        }
        let flat = try await service.spurGear(definition(nil), id: id)
        let base = try await service.properties(of: flat)
        let gear = try definition(web)
        XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: JSONEncoder().encode(gear)), gear)
        let solid = try await service.spurGear(gear, id: id)
        let result = try await service.properties(of: solid)
        XCTAssertEqual(result.solidCount, 1)
        XCTAssertEqual(result.minimum.z, -3, accuracy: 1e-4)
        XCTAssertEqual(result.maximum.z, 12, accuracy: 1e-4)
        // The missing annulus retains at least five 4 mm wide bars and
        // their fillets. More than half of the annulus is open.
        let annulus = Double.pi * (19 * 19 - 10 * 10) * 8
        XCTAssertGreaterThan(base.volume - result.volume, annulus / 2)
        XCTAssertLessThan(base.volume - result.volume, annulus - 5 * 4 * 8 * 8)
        for z in [1.0, 7.0] {
            let section = try await service.section(of: solid, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
            let mesh = try XCTUnwrap(section).mesh
            for index in 0..<web.count {
                let angle = web.angle + Double(index) * 2 * .pi / Double(web.count)
                // Inner fillet center is at radius 11, offset 3 from the spoke axis.
                let x = sqrt(11.0 * 11 - 3 * 3)
                for y in [-2.0, 2.0] {
                    let tangent = SIMD3(x * cos(angle) - y * sin(angle), x * sin(angle) + y * cos(angle), z)
                    XCTAssertTrue(mesh.vertices.contains { simd_distance($0.position + mesh.origin, tangent) < 1e-5 })
                }
            }
        }
        let copy = try await roundTripSTEP(solid, geometry: service)
        let imported = try await service.properties(of: copy)
        assertSolid(imported, volume: result.volume, volumeAccuracy: 0.001)
    }

    func testSpokesRejectCrowdedWindowsAndProtectHubKeywayAndRoots() throws {
        func gear(_ count: Int = 6, inner: Double = 20, outer: Double = 38, radius: Double = 1,
                  hub: Double? = nil) throws -> SpurGearParameters {
            try .init(teeth: 24, module: 2, faceWidth: 8, boreDiameter: 10, keyway: .init(width: 4, depth: 2),
                      hub: hub.map { .init(diameter: $0, end: 5) },
                      spokes: .init(count: count, width: 4, innerDiameter: inner, outerDiameter: outer, cornerRadius: radius))
        }
        XCTAssertThrowsError(try gear(2))
        XCTAssertThrowsError(try gear(16))
        XCTAssertThrowsError(try gear(inner: 14.5))
        XCTAssertThrowsError(try gear(hub: 19.9))
        XCTAssertThrowsError(try gear(outer: 43))
        XCTAssertThrowsError(try gear(radius: 4.5))
        XCTAssertThrowsError(try gear(radius: .nan))
        let valid = try gear()
        XCTAssertEqual(valid.maximumBoreDiameter, 19.8)
        XCTAssertThrowsError(try SpurGearParameters(teeth: 48, module: 2, faceWidth: 8, rimThickness: 4, spokes: valid.spokes))
    }

    @MainActor func testSpokeEditorRestoresLinkedCountAndCanReturnToSolidWeb() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "arms", kind: .number, formula: .init("5", unit: .mm))], in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.beginCommand(.spurGear)
        await doc.applyCommand {
            $0.setGearSpokes(true, unit: .mm)
            ModelNumericInput(.gearSpokeCount, for: $0, sketchSpace: .datum)?.setText("arms", in: &$0)
        }
        let feature = try XCTUnwrap(doc.selectedRecord)
        let spoked = try doc.firstBody()
        XCTAssertEqual(feature.expressions.map(\.field), [.gearSpokeCount])
        doc.editFeature(feature.id)
        let edited = try XCTUnwrap(doc.command)
        XCTAssertEqual(try edited.resolvedSpurGear(unit: .mm).spokes?.count, 5)
        XCTAssertEqual(ModelNumericInput(.gearSpokeCount, for: edited, sketchSpace: .datum)?.text(in: edited), "arms")
        await doc.applyCommand { $0.setGearSpokes(false, unit: .mm) }
        let flat = try doc.firstBody()
        XCTAssertEqual(flat.id, spoked.id)
        XCTAssertGreaterThan(flat.scene.properties.volume, spoked.scene.properties.volume)
        XCTAssertEqual(try XCTUnwrap(doc.selectedRecord).expressions.map(\.field), [])
    }

    func testHubAddsOnlyTheExtensionsAndCarriesTheKeywayThroughBothFaces() async throws {
        let service = geometry, id = CADID()
        let key = SpurGearParameters.Keyway(width: 4, depth: 2)
        func gear(_ hub: SpurGearParameters.Hub?) throws -> SpurGearParameters {
            try .init(teeth: 18, module: 2, faceWidth: 8, boreDiameter: 10, helixAngle: 0.35,
                      herringbone: true, keyway: key, hub: hub)
        }
        let flat = try gear(nil)
        let raised = try gear(.init(diameter: 20, start: 3, end: 5))
        XCTAssertEqual(raised.centerTwist, flat.centerTwist)
        XCTAssertEqual(raised.overallWidth, 16)
        XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: JSONEncoder().encode(raised)), raised)
        let original = try await service.spurGear(flat, id: id)
        let base = try await service.properties(of: original)
        let body = try await service.spurGear(raised, id: id)
        let bounds = try await service.properties(of: body)
        let slotArea = 4 * 7.0 - 2 * sqrt(21.0) - 25 * asin(2.0 / 5)
        let volume = base.volume + 8 * (Double.pi * 75 - slotArea)
        assertSolid(bounds, volume: volume, volumeAccuracy: 0.001)
        XCTAssertEqual(bounds.minimum.z, -3, accuracy: 1e-4)
        XCTAssertEqual(bounds.maximum.z, 13, accuracy: 1e-4)
        for z in [-2.0, 12.0] {
            let slice = try await service.section(of: body, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
            let mesh = try XCTUnwrap(slice).mesh
            for y in [-2.0, 2.0] {
                XCTAssertTrue(mesh.vertices.contains { simd_distance($0.position + mesh.origin, SIMD3(7, y, z)) < 1e-5 })
            }
        }
        let copy = try await roundTripSTEP(body, geometry: service)
        let imported = try await service.properties(of: copy)
        assertSolid(imported, volume: volume, volumeAccuracy: 0.001)
    }

    func testHubRequiresExtensionAndStockAtKeyCornersAndRoots() throws {
        func gear(_ diameter: Double, _ start: Double, _ end: Double) throws -> SpurGearParameters {
            try .init(teeth: 20, module: 2, faceWidth: 8, boreDiameter: 10, keyway: .init(width: 4, depth: 2),
                      hub: .init(diameter: diameter, start: start, end: end))
        }
        XCTAssertThrowsError(try gear(20, 0, 0))
        XCTAssertThrowsError(try gear(20, -1, 2))
        XCTAssertThrowsError(try gear(20, 3, 0.05))
        XCTAssertThrowsError(try gear(20, .nan, 2))
        XCTAssertThrowsError(try gear(14.5, 0, 5))
        XCTAssertThrowsError(try gear(34.9, 0, 5))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 48, module: 2, faceWidth: 8, rimThickness: 4,
                                                   hub: .init(diameter: 20, end: 5)))
        XCTAssertEqual(try gear(15, 2, 0).maximumBoreDiameter, 14.8)
    }

    @MainActor func testHubEditorPreservesLinkedExtensionThenReturnsToFlushFaces() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "reach", kind: .length, formula: .init("6 mm", unit: .mm))], in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.beginCommand(.spurGear)
        await doc.applyCommand {
            $0.gearBore = "0"
            $0.gearHub = true
            ModelNumericInput(.gearHubEnd, for: $0, sketchSpace: .datum)?.setText("reach", in: &$0)
        }
        let feature = try XCTUnwrap(doc.selectedRecord)
        let extended = try doc.firstBody()
        XCTAssertEqual(extended.scene.properties.maximum.z, 14, accuracy: 1e-4)
        XCTAssertEqual(feature.expressions.map(\.field), [.gearHubEnd])
        doc.editFeature(feature.id)
        let command = try XCTUnwrap(doc.command)
        XCTAssertTrue(command.gearHub)
        XCTAssertEqual(ModelNumericInput(.gearHubEnd, for: command, sketchSpace: .datum)?.text(in: command), "reach")
        await doc.applyCommand { $0.gearHub = false }
        let flat = try doc.firstBody()
        XCTAssertEqual(extended.id, flat.id)
        XCTAssertEqual(extended.scene.properties.volume - flat.scene.properties.volume, 600 * Double.pi, accuracy: 1e-4)
        XCTAssertEqual(try XCTUnwrap(doc.selectedRecord).expressions.map(\.field), [])
    }

    func testKeywayCutsStraightThroughEveryToothStyleAndSurvivesSTEP() async throws {
        let service = geometry, id = CADID()
        let key = SpurGearParameters.Keyway(width: 4, depth: 2, angle: .pi / 2)
        // The cutter extends to radius 7. Its overlap with the original Ø10
        // bore is the integral of sqrt(25 - y²) over the 4 mm slot width.
        let removedArea = 4 * 7.0 - 2 * sqrt(21.0) - 25 * asin(2.0 / 5)
        for (helix, paired) in [(0.0, false), (-0.28, false), (0.36, true)] {
            func definition(_ slot: SpurGearParameters.Keyway?) throws -> SpurGearParameters {
                try .init(teeth: 18, module: 2, faceWidth: 8, boreDiameter: 10, phase: 0.3,
                          helixAngle: helix, herringbone: paired, keyway: slot)
            }
            let plain = try await service.spurGear(definition(nil), id: id)
            let original = try await service.properties(of: plain)
            let keyed = try await service.spurGear(definition(key), id: id)
            let result = try await service.properties(of: keyed)
            XCTAssertEqual(result.solidCount, 1)
            XCTAssertEqual(original.volume - result.volume, 8 * removedArea, accuracy: 0.001)
            for z in [1.0, 7.0] {
                let cut = try await service.section(of: keyed, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
                let mesh = try XCTUnwrap(cut).mesh
                for x in [-2.0, 2.0] {
                    let corner = SIMD3(x, 7, z)
                    XCTAssertTrue(mesh.vertices.contains { simd_distance($0.position + mesh.origin, corner) < 1e-5 })
                }
            }
            if paired {
                let exchange = try await roundTripSTEP(keyed, geometry: service)
                let copy = try await service.properties(of: exchange)
                assertSolid(copy, volume: result.volume, volumeAccuracy: 0.001)
            }
        }
    }

    func testKeywayRequiresRealBoreAndCornerStock() throws {
        func gear(_ width: Double, _ depth: Double, _ angle: Double = 0, bore: Double = 10) throws -> SpurGearParameters {
            try .init(teeth: 20, module: 1, faceWidth: 6, boreDiameter: bore,
                      keyway: .init(width: width, depth: depth, angle: angle))
        }
        XCTAssertThrowsError(try gear(2, 1, bore: 0))
        XCTAssertThrowsError(try gear(10, 1))
        XCTAssertThrowsError(try gear(9.9995, 1))
        XCTAssertThrowsError(try gear(3, 0))
        XCTAssertThrowsError(try gear(3, 2, 7))
        XCTAssertThrowsError(try gear(8, 3)) // Flat clears the roots but its corners do not.
        XCTAssertThrowsError(try SpurGearParameters(teeth: 48, module: 2, faceWidth: 8, rimThickness: 4,
                                                   keyway: .init(width: 2, depth: 1)))
        let valid = try gear(4, 2, -0.6)
        XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: JSONEncoder().encode(valid)), valid)
    }

    @MainActor func testKeywayEditorKeepsFormulasAndCanRestorePlainBore() async throws {
        let history = makeHistory()
        try await setParameters([.init(name: "slot_width", kind: .length, formula: .init("4 mm", unit: .mm))], in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.beginCommand(.spurGear)
        await doc.applyCommand {
            $0.gearBore = "12"
            $0.gearKeyway = true
            ModelNumericInput(.gearKeyWidth, for: $0, sketchSpace: .datum)?.setText("slot_width", in: &$0)
            ModelNumericInput(.gearKeyDepth, for: $0, sketchSpace: .datum)?.setText("2", in: &$0)
            ModelNumericInput(.gearKeyAngle, for: $0, sketchSpace: .datum)?.setText("45", in: &$0)
        }
        let gear = try XCTUnwrap(doc.selectedRecord)
        let body = try doc.firstBody()
        XCTAssertEqual(gear.expressions.map(\.field), [.gearKeyWidth])
        doc.editFeature(gear.id)
        XCTAssertEqual(doc.command?.gearKeyway, true)
        let edited = try XCTUnwrap(doc.command)
        XCTAssertEqual(ModelNumericInput(.gearKeyWidth, for: edited, sketchSpace: .datum)?.text(in: edited), "slot_width")
        await doc.applyCommand { $0.gearKeyway = false }
        let plain = try doc.firstBody()
        XCTAssertEqual(body.id, plain.id)
        XCTAssertGreaterThan(plain.scene.properties.volume, body.scene.properties.volume)
        XCTAssertEqual(try XCTUnwrap(doc.selectedRecord).expressions.map(\.field), [])
    }

    func testClearanceFindsOpposedHerringboneTipsBetweenTheEndsAndTheCenter() async throws {
        let service = geometry, radial = SIMD3<Double>(0.6, 0.8, 0)
        // Both gears fit in radius 10. Each tip turns 10° then returns.
        // At Z = 2 and 6 the opposing teeth attain the radial lower bound.
        let params = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 8,
                                            phase: atan2(4.0, 3.0) - .pi / 36,
                                            helixAngle: atan(.pi / 8), herringbone: true)
        let driver = try await service.spurGear(params, id: CADID())
        let mate = try await service.transform(driver, by: .init(translation: 20.125 * radial))
        let gap = try await service.clearance(between: driver, and: mate)
        XCTAssertEqual(gap.overlapVolume, 0)
        XCTAssertEqual(gap.distance, 0.125, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(gap.firstPoint, gap.secondPoint), gap.distance, accuracy: 1e-6)
        XCTAssertEqual(simd_dot(radial, gap.firstPoint), 10, accuracy: 1e-6)
        XCTAssertEqual(simd_dot(radial, gap.secondPoint), 10.125, accuracy: 1e-6)
    }

    func testHerringboneLimitsEachHalfAndPersistsTheChoiceThroughZero() throws {
        let limit = SpurGearParameters.maximumHelixAngle(pitchDiameter: 40, faceWidth: 80, herringbone: true)
        let gear = try SpurGearParameters(teeth: 20, module: 2, faceWidth: 80, helixAngle: limit, herringbone: true)
        XCTAssertEqual(gear.centerTwist, .pi / 2, accuracy: 1e-12)
        XCTAssertEqual(gear.faceTwist, 0)
        XCTAssertThrowsError(try SpurGearParameters(teeth: 20, module: 2, faceWidth: 80, helixAngle: limit))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 20, module: 2, faceWidth: 80, helixAngle: limit + 0.01,
                                                    herringbone: true))
        let formula = FeatureExpression(field: .gearHelix, formula: try .init("hand", unit: .mm))
        var feature = Feature.Parameters.spurGear(gear)
        for angle in [0, -limit] {
            let value = ParameterValue(kind: .angle, value: angle)
            feature = try feature.resolving([formula], parameters: ["hand": value])
            guard case .spurGear(let resolved) = feature else { return XCTFail("Lost gear") }
            let encoded = try JSONEncoder().encode(resolved)
            let saved = try JSONDecoder().decode(SpurGearParameters.self, from: encoded)
            feature = .spurGear(saved)
            XCTAssertTrue(saved.herringbone)
            XCTAssertEqual(saved.helixAngle, angle)
            XCTAssertEqual(saved.centerTwist, angle == 0 ? 0 : -.pi / 2, accuracy: 1e-12)
        }
    }

    func testHerringboneGearHasMirroredTeethWithOneContinuousBoreAndNoCenterCap() async throws {
        let id = CADID(), service = geometry
        let gear = try SpurGearParameters(teeth: 18, module: 2, faceWidth: 24, boreDiameter: 10,
                                          phase: 0.2, helixAngle: -0.43, herringbone: true)
        let corner = try XCTUnwrap(gear.profile(id: id).entities.first?.curve.point(.start))
        let solid = try await service.spurGear(gear, id: id)
        let scene = try await service.scene(for: solid)
        XCTAssertEqual(scene.properties.solidCount, 1)
        XCTAssertEqual(scene.mesh.planarFaceKeys.count, 2)
        XCTAssertEqual(scene.mesh.cylindricalFaceKeys.count, 1)
        for z in [0.0, 6, 12, 18, 24] {
            let mesh: DisplayMesh
            if z == 6 || z == 18 {
                let cut = try await service.section(of: solid, origin: SIMD3(0, 0, z), normal: SIMD3(0, 0, 1))
                let section = try XCTUnwrap(cut)
                XCTAssertEqual(section.area, scene.properties.volume / 24, accuracy: 1e-4)
                mesh = section.mesh
            } else {
                mesh = scene.mesh
            }
            let angle = min(z, 24 - z) * tan(-0.43) / 18
            let expected = SIMD3(corner.x * cos(angle) - corner.y * sin(angle),
                                 corner.y * cos(angle) + corner.x * sin(angle), z)
            let error = mesh.vertices.map { simd_distance($0.position + mesh.origin, expected) }.min()
            XCTAssertLessThan(try XCTUnwrap(error), 1e-4, "At height \(z)")
        }
        let exchange = try await roundTripSTEP(solid, geometry: service)
        let properties = try await service.properties(of: exchange)
        assertSolid(properties, volume: scene.properties.volume, volumeAccuracy: 0.001)
        let printMesh = try await service.verifiedSTL(for: solid)
        XCTAssertEqual(printMesh.volume, scene.properties.volume, accuracy: scene.properties.volume * 0.005)
    }

    func testHelixUsesTransverseDimensionsAndLimitsTotalFaceTwist() throws {
        let limit = SpurGearParameters.maximumHelixAngle(pitchDiameter: 40, faceWidth: 80)
        let initial = try SpurGearParameters(teeth: 20, module: 2, faceWidth: 80)
        let formula = FeatureExpression(field: .gearHelix, formula: try .init("inclination", unit: .mm))
        let raw = Feature.Parameters.spurGear(initial)
        for angle in [-limit, limit] {
            let parameters = ["inclination": ParameterValue(kind: .angle, value: angle)]
            guard case .spurGear(let gear) = try raw.resolving([formula], parameters: parameters) else {
                return XCTFail("Expected a gear.")
            }
            XCTAssertEqual(gear.helixAngle, angle)
            XCTAssertEqual(abs(gear.faceTwist), .pi / 2, accuracy: 1e-12)
            XCTAssertEqual(gear.pitchDiameter, initial.pitchDiameter)
            XCTAssertEqual(gear.basePitch, initial.basePitch)
            let saved = try JSONEncoder().encode(gear)
            XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: saved), gear)
        }
        let legacy = try JSONEncoder().encode(initial)
        XCTAssertFalse(String(decoding: legacy, as: UTF8.self).contains("helixAngle"))
        XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: legacy).helixAngle, 0)
        for angle in [limit + 0.001, -limit - 0.001, .nan, .infinity] {
            XCTAssertThrowsError(try SpurGearParameters(teeth: 20, module: 2, faceWidth: 80, helixAngle: angle))
        }
        XCTAssertThrowsError(try SpurGearParameters(teeth: 20, module: 2, faceWidth: 4, helixAngle: .pi / 4 + 0.01))
    }

    func testInternalHelixExpressionsPreserveRingDimensionsAndChoiceThroughZero() throws {
        let formula = FeatureExpression(field: .gearHelix, formula: try .init("lean", unit: .mm))
        let id = CADID()
        for paired in [false, true] {
            let ring = try SpurGearParameters(teeth: 40, module: 1, faceWidth: 80, phase: 0.22,
                                              rimThickness: 3, herringbone: paired)
            let limit = SpurGearParameters.maximumHelixAngle(pitchDiameter: 40, faceWidth: 80, herringbone: paired)
            var feature = Feature.Parameters.spurGear(ring)
            let fields = Dictionary(uniqueKeysWithValues: feature.expressionFields)
            XCTAssertEqual(fields[.gearHelix], .angle)
            XCTAssertNil(fields[.gearProfileShift])
            XCTAssertNil(fields[.gearBore])
            for angle in [limit, 0, -limit] {
                feature = try feature.resolving([formula], parameters: ["lean": .init(kind: .angle, value: angle)])
                guard case .spurGear(let gear) = feature else { return XCTFail("Lost ring gear.") }
                XCTAssertEqual(gear.helixAngle, angle)
                XCTAssertEqual(gear.herringbone, paired)
                XCTAssertEqual(gear.spanTwist, angle == 0 ? 0 : copysign(.pi / 2, angle), accuracy: 1e-12)
                XCTAssertEqual(try gear.profile(id: id), try ring.profile(id: id))
                let data = try JSONEncoder().encode(gear)
                if angle == 0 { XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("helixAngle")) }
                feature = .spurGear(try JSONDecoder().decode(SpurGearParameters.self, from: data))
                XCTAssertEqual(feature, .spurGear(gear))
            }
            XCTAssertThrowsError(try feature.resolving([formula], parameters: ["lean": .init(kind: .angle, value: limit + 0.01)]))
            XCTAssertThrowsError(try SpurGearParameters(teeth: 40, module: 1, faceWidth: 8, boreDiameter: 1,
                                                        rimThickness: 3, helixAngle: 0.3, herringbone: paired))
            XCTAssertThrowsError(try SpurGearParameters(teeth: 40, module: 1, faceWidth: 8, rimThickness: 3,
                                                        profileShift: 0.1, helixAngle: 0.3, herringbone: paired))
        }
    }

    func testHelicalAndHerringboneRingsKeepOneOuterWallAndTurnAtPitch() async throws {
        let service = geometry, id = CADID(), phase = -0.17
        func ring(_ angle: Double, paired: Bool) throws -> SpurGearParameters {
            try SpurGearParameters(teeth: 36, module: 1, faceWidth: 12, toothThinning: 0.075, phase: phase,
                                   rimThickness: 3, helixAngle: angle, herringbone: paired)
        }
        let straight = try await service.spurGear(ring(0, paired: true), id: id)
        let original = try await service.scene(for: straight)
        let caps = Set(original.mesh.planarFaceKeys.compactMap { original.mesh.faceReferences[$0] })
        XCTAssertEqual(caps.count, 2)
        for (angle, paired) in [(0.34, false), (-0.34, true)] {
            let gear = try ring(angle, paired: paired)
            let solid = try await service.spurGear(gear, id: id)
            let scene = try await service.scene(for: solid)
            let mesh = scene.mesh, radius = gear.outsideDiameter / 2
            assertSolid(scene.properties, volume: original.properties.volume, min: SIMD3(-radius, -radius, 0),
                        max: SIMD3(radius, radius, 12), volumeAccuracy: 1e-4)
            XCTAssertEqual(Set(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] }), caps)
            XCTAssertEqual(mesh.cylindricalFaceKeys.count, 1)
            let rims = mesh.circularEdges.filter { abs($0.radius - radius) < 1e-7 }
            XCTAssertEqual(rims.count, 2)
            for (rim, z) in zip(rims.sorted(by: { $0.center.z < $1.center.z }), [0.0, 12]) {
                assertDistance(mesh.worldPoint(rim.center), SIMD3(0, 0, z), accuracy: 1e-6)
            }
            // A real interior cut must match the same pitch travel as an
            // external pinion of the same hand. Both flanks bound tooth zero.
            let height = paired ? 9.0 : 6.0
            let cut = try await service.section(of: solid, origin: SIMD3(0, 0, height), normal: SIMD3(0, 0, 1))
            let section = try XCTUnwrap(cut)
            XCTAssertEqual(section.area, original.properties.volume / 12, accuracy: 1e-4)
            var samples = [(0.0, mesh), (height, section.mesh), (12.0, mesh)]
            if paired { samples.append((6, mesh)) }
            for (z, surface) in samples {
                let advance = (paired ? min(z, 12 - z) : z) * tan(angle)
                for sign in [-1.0, 1.0] {
                    let bearing = phase + (advance + sign * (.pi / 2 - 0.075) / 2) / 18
                    let target = SIMD3(18 * cos(bearing), 18 * sin(bearing), z)
                    let error = surface.vertices.map { simd_distance($0.position + surface.origin, target) }.min()
                    XCTAssertLessThan(try XCTUnwrap(error), 1e-4, "Pitch flank at height \(z), angle \(angle)")
                }
            }
        }
    }

    func testHelicalGearTurnsAtConstantRateWithoutChangingSectionOrBore() async throws {
        let service = geometry, id = CADID()
        func gear(_ angle: Double) throws -> SpurGearParameters {
            try SpurGearParameters(teeth: 18, module: 2, faceWidth: 14, boreDiameter: 10, toothThinning: 0.1,
                                   phase: 0.13, helixAngle: angle)
        }
        let straight = try gear(0)
        let profile = try straight.profile(id: id)
        let corner = try XCTUnwrap(profile.entities.first?.curve.point(.start))
        let base = try await service.spurGear(straight, id: id)
        let original = try await service.scene(for: base)
        let originalFaces = Set(original.mesh.faceReferences.values)
        for angle in [-0.36, 0.36] {
            let solid = try await service.spurGear(gear(angle), id: id)
            let scene = try await service.scene(for: solid)
            let mesh = scene.mesh
            let caps = Set(mesh.planarFaceKeys.compactMap { mesh.faceReferences[$0] })
            XCTAssertEqual(caps.count, 2)
            XCTAssertTrue(Set(mesh.faceReferences.values) == originalFaces, "Face references changed with helix angle.")
            XCTAssertTrue(Set(mesh.edgeReferences.values) == Set(original.mesh.edgeReferences.values),
                          "Edge references changed with helix angle.")
            XCTAssertTrue(Set(mesh.vertexReferences.values) == Set(original.mesh.vertexReferences.values),
                          "Vertex references changed with helix angle.")
            XCTAssertTrue(mesh.circularEdges.contains { abs($0.radius - 5) < 1e-6 })
            assertSolid(scene.properties, volume: original.properties.volume, volumeAccuracy: 1e-4)
            // Inspect an actual through-section, independent of the visual tessellation.
            let section = try await service.section(of: solid, origin: SIMD3(0, 0, 5), normal: SIMD3(0, 0, 1))
            let slice = try XCTUnwrap(section)
            XCTAssertEqual(slice.area, original.properties.volume / 14, accuracy: 1e-4)
            for (height, surface) in [(5.0, slice.mesh), (14.0, mesh)] {
                let theta = height * tan(angle) / 18
                let target = SIMD3(corner.x * cos(theta) - corner.y * sin(theta),
                                   corner.y * cos(theta) + corner.x * sin(theta), height)
                let error = surface.vertices.map { simd_distance($0.position + surface.origin, target) }.min()
                XCTAssertLessThan(try XCTUnwrap(error), 0.0001)
            }
        }
    }

    func testQuarterTurnHelicalPinionExchangesAsOneSolidWithAnOpenCenter() async throws {
        let service = geometry
        let width = 12 * Double.pi / 2
        let p = try SpurGearParameters(teeth: 12, module: 2, faceWidth: width, boreDiameter: 6,
                                      phase: -0.1, profileShift: 0.35, helixAngle: .pi / 4)
        let solid = try await service.spurGear(p, id: CADID())
        let before = try await service.properties(of: solid)
        let exchanged = try await roundTripSTEP(solid, geometry: service)
        let after = try await service.properties(of: exchanged)
        assertSolid(after, volume: before.volume, volumeAccuracy: 0.001)
        let mesh = try await service.mesh(for: exchanged)
        XCTAssertTrue(mesh.circularEdges.contains { abs($0.radius - 3) < 1e-5 })
    }

    func testNegativeProfileShiftReducesDiametersAndToothThicknessAtFixedPitch() throws {
        let shift = FeatureExpression(field: .gearProfileShift, formula: try .init("correction", unit: .inch))
        let raw = Feature.Parameters.spurGear(try .init(teeth: 36, module: 2, faceWidth: 4, toothThinning: 0.1))
        let variables: [String: ParameterValue] = ["correction": .init(kind: .number, value: -0.35)]
        guard case .spurGear(let gear) = try raw.resolving([shift], parameters: variables) else {
            return XCTFail("Expected a spur gear.")
        }
        XCTAssertEqual(gear.profileShiftDistance, -0.7, accuracy: 1e-12)
        XCTAssertEqual(gear.pitchDiameter, 72)
        XCTAssertEqual(gear.rootDiameter, 65.6, accuracy: 1e-12)
        XCTAssertEqual(gear.maximumBoreDiameter, 65.4, accuracy: 1e-12)
        XCTAssertEqual(gear.outsideDiameter, 74.6, accuracy: 1e-12)
        let thickness = Double.pi - 1.4 * tan(Double.pi / 9) - 0.1
        XCTAssertEqual(gear.pitchToothThickness, thickness, accuracy: 1e-12)
        let curves = try gear.profile(id: CADID()).entities.map(\.curve)
        let knots = curves.filter { $0.kind == .spline }.compactMap { $0.point(.end) }
        let pitchPoint = try XCTUnwrap(knots.first { abs(simd_length($0) - 36) < 1e-10 })
        XCTAssertEqual(atan2(pitchPoint.y, pitchPoint.x), -thickness / 72, accuracy: 1e-10)
        let record = try JSONEncoder().encode(gear)
        XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: record), gear)
        XCTAssertThrowsError(try raw.resolving([shift], parameters: ["correction": .init(kind: .length, value: 0.3)]))
        let ring = Feature.Parameters.spurGear(try .init(teeth: 36, module: 2, faceWidth: 4, rimThickness: 4))
        XCTAssertThrowsError(try ring.resolving([shift], parameters: variables))
    }

    func testProfileShiftRejectsUndercutVanishingTipsAndOversizeBore() throws {
        func gear(_ x: Double, teeth: Int = 12, bore: Double = 0) throws -> SpurGearParameters {
            try .init(teeth: teeth, module: 2, faceWidth: 5, boreDiameter: bore, profileShift: x)
        }
        let sine = sin(Double.pi / 9)
        let limit = 1 - 6 * sine * sine
        XCTAssertNoThrow(try gear(limit))
        XCTAssertThrowsError(try gear(limit - 1e-6))
        XCTAssertThrowsError(try gear(0.5, teeth: 11))
        XCTAssertThrowsError(try gear(-0.5, teeth: 36, bore: 65))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 36, module: 2, faceWidth: 5, rimThickness: 3, profileShift: 0.1))
        XCTAssertThrowsError(try SpurGearParameters(teeth: 12, module: 2, faceWidth: 5, toothThinning: 0.5,
                                                    pressureAngleRadians: 25 * .pi / 180, profileShift: 0.5))
        for invalid in [(-0.5).nextDown, 0.5.nextUp, Double.nan, .infinity] {
            XCTAssertThrowsError(try gear(invalid, teeth: 36)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearProfileShift])
            }
        }
    }

    func testSpurGearPressureAngleRejectsUndercutRingBaseAndVanishingExtensions() throws {
        func gear(_ teeth: Int, _ angle: Double, ring: Bool = false) throws -> SpurGearParameters {
            try .init(teeth: teeth, module: 1, faceWidth: 4, rimThickness: ring ? 2 : nil, pressureAngleRadians: angle)
        }
        let range = SpurGearParameters.pressureAngleRange
        for value in [range.lowerBound.nextDown, range.upperBound.nextUp, .nan, .infinity] {
            XCTAssertThrowsError(try gear(48, value)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearPressure])
            }
        }
        let low = 14.5 * Double.pi / 180
        XCTAssertNoThrow(try gear(32, low))
        XCTAssertNoThrow(try gear(24, asin(sqrt(2.0 / 24))))
        XCTAssertNoThrow(try gear(59, .pi / 12, ring: true))
        let transition = try gear(34, acos(15.75 / 17))
        XCTAssertFalse(try transition.profile(id: CADID()).entities.contains { $0.curve.kind == .line })
        let invalid: [(Int, Double, Bool)] = [
            (31, low, false), (60, low, true), (58, .pi / 12, true),
            (40, acos(19.0 / 20), true), (34, acos(15.7505 / 17), false)
        ]
        for (count, angle, ring) in invalid {
            XCTAssertThrowsError(try gear(count, angle, ring: ring)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearPressure, .gearTeeth])
            }
        }
    }

    func testSpurGearPressureAngleFormulaRebuildsBothGearFamiliesAndArchivesRadians() throws {
        let pressure = FeatureExpression(field: .gearPressure, formula: try .init("alpha", unit: .mm))
        let variables: [String: ParameterValue] = ["alpha": .init(kind: .angle, value: .pi / 8)]
        for rim: Double? in [nil, 4] {
            let original = try SpurGearParameters(teeth: 40, module: 2, faceWidth: 3, toothThinning: 0.25,
                                                  phase: -0.3, rimThickness: rim)
            let raw = Feature.Parameters.spurGear(original)
            guard case .spurGear(let gear) = try raw.resolving([pressure], parameters: variables) else {
                return XCTFail("Changed feature kind.")
            }
            XCTAssertEqual(gear.pressureAngleRadians, .pi / 8)
            XCTAssertEqual(gear.basePitch, 2 * .pi * cos(.pi / 8), accuracy: 1e-12)
            XCTAssertEqual(gear.pitchToothThickness, original.pitchToothThickness)
            XCTAssertEqual(gear.phase, original.phase)
            XCTAssertEqual(gear.rimThickness, rim)
            let record = try JSONEncoder().encode(gear)
            XCTAssertEqual(try JSONDecoder().decode(SpurGearParameters.self, from: record), gear)
            let id = CADID()
            let before = try original.profile(id: id).entities, after = try gear.profile(id: id).entities
            XCTAssertNotEqual(before, after)
            XCTAssertEqual(before.filter { $0.curve.kind == .arc }.map(\.id), after.filter { $0.curve.kind == .arc }.map(\.id))
            XCTAssertThrowsError(try raw.resolving([pressure], parameters: ["alpha": .init(kind: .length, value: 0.4)]))
        }
    }

    func testSpurGearSteepPressureMaintainsSubmicronInvoluteAccuracy() throws {
        try checkInvolute(.init(teeth: 26, module: 5, faceWidth: 4, toothThinning: 1.25, pressureAngleRadians: 25 * .pi / 180))
        // The extended tip needs an extra span in this small shifted pinion.
        try checkInvolute(.init(teeth: 12, module: 5, faceWidth: 4, pressureAngleRadians: 16.8 * .pi / 180, profileShift: 0.5))
    }

    private func checkInvolute(_ gear: SpurGearParameters) throws {
        let alpha = gear.pressureAngleRadians
        let curves = try gear.profile(id: CADID()).entities.map(\.curve)
        let spans = curves.drop(while: { $0.kind == .line }).prefix(while: { $0.kind == .spline })
        let base = gear.pitchDiameter / 2 * cos(alpha)
        let half = gear.pitchToothThickness / gear.pitchDiameter + tan(alpha) - alpha
        var error = 0.0
        func roll(_ point: Point2) -> Double {
            sqrt(max(0, simd_length_squared(point) / (base * base) - 1))
        }
        XCTAssertFalse(spans.isEmpty)
        for curve in spans {
            guard case .spline(let a, let b, let c, let d) = curve else { return XCTFail("Expected a cubic flank.") }
            for sample in 0...16 {
                let u = Double(sample) / 16, v = 1 - u, t = v * roll(a) + u * roll(d)
                let first = (v * v * v) * a + (3 * v * v * u) * b
                let last = (3 * v * u * u) * c + (u * u * u) * d
                let angle = t - atan(t) - half
                let expected = base * sqrt(1 + t * t) * Point2(cos(angle), sin(angle))
                error = max(error, simd_distance(first + last, expected))
            }
        }
        XCTAssertLessThan(error, 0.001)
    }

    func testInternalSpurGearDimensionsAndArchiveRejectInvalidRimsAndBores() throws {
        let ring = try SpurGearParameters(teeth: 40, module: 2, faceWidth: 8, toothThinning: 0.2,
                                          phase: -.pi / 4, rimThickness: 3)
        XCTAssertTrue(ring.isInternal)
        XCTAssertEqual(ring.pitchDiameter, 80)
        XCTAssertEqual(ring.tipDiameter, 76)
        XCTAssertEqual(ring.rootDiameter, 85)
        XCTAssertEqual(ring.outsideDiameter, 91)
        XCTAssertEqual(ring.maximumBoreDiameter, 0)
        let data = try JSONEncoder().encode(ring)
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SpurGearParameters.self, from: data), ring)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for (key, value): (String, Any) in [("teeth", 33), ("teeth", 61), ("rimThickness", NSNull()),
                                             ("rimThickness", 0), ("rimThickness", 1001), ("boreDiameter", 1)] {
            var invalid = fields
            invalid[key] = value
            let malformed = try JSONSerialization.data(withJSONObject: invalid)
            XCTAssertThrowsError(try decoder.decode(SpurGearParameters.self, from: malformed), key)
        }
        let limits = SpurGearParameters.rimThicknessRange
        for rim in [limits.lowerBound.nextDown, limits.upperBound.nextUp, Double.nan, .infinity] {
            XCTAssertThrowsError(try SpurGearParameters(teeth: 34, module: 1, faceWidth: 4, rimThickness: rim)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearRim])
            }
        }
        XCTAssertThrowsError(try SpurGearParameters(teeth: 34, module: 1, faceWidth: 4, boreDiameter: 5, rimThickness: 2)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.gearBore])
        }
    }

    func testInternalSpurGearThinningLeavesAToothCenteredOnPhaseAcrossTheSupportedRange() throws {
        let id = CADID(), phase = -0.37
        for count in SpurGearParameters.internalTeethRange {
            let ring = try SpurGearParameters(teeth: count, module: 0.5, faceWidth: 1, toothThinning: 0.125,
                                              phase: phase, rimThickness: 0.1)
            let profile = try ring.profile(id: id).entities
            XCTAssertEqual(profile.last?.curve, .circle(center: .zero, radius: ring.outsideDiameter / 2))
            let opening = profile.dropLast()
            guard opening.count == count * 10 else { return XCTFail("Expected eight involute spans and two arcs per tooth.") }
            let pitch = ring.pitchDiameter / 2, base = pitch * cos(.pi / 9)
            XCTAssertGreaterThan(ring.tipDiameter / 2, base)
            let thickness = Double.pi / 4 - 0.125
            XCTAssertEqual(ring.pitchToothThickness, thickness, accuracy: 1e-12)
            // Tooth zero straddles the ends of the opening loop. Its two pitch
            // points lie on the first and last spaces, respectively.
            let positive = try XCTUnwrap(opening[1].curve.point(.end))
            let negative = try XCTUnwrap(opening[opening.count - 3].curve.point(.start))
            for (point, sign) in [(positive, 1.0), (negative, -1.0)] {
                let angle = phase + sign * thickness / (2 * pitch)
                assertDistance(point, pitch * Point2(cos(angle), sin(angle)), accuracy: 1e-10)
            }
            guard case .arc(_, let tip, let start, let turn) = opening.last?.curve,
                  case .arc(_, let root, let gapStart, let gapTurn) = opening[4].curve else {
                return XCTFail("Expected a tooth tip and a root arc.")
            }
            XCTAssertEqual(tip, ring.tipDiameter / 2)
            XCTAssertEqual(root, ring.rootDiameter / 2)
            XCTAssertEqual(start + turn / 2, phase + 2 * .pi, accuracy: 1e-12)
            XCTAssertEqual(gapStart + gapTurn / 2, phase + .pi / Double(count), accuracy: 1e-12)
            XCTAssertGreaterThan(tip * turn, 0.001)
            XCTAssertGreaterThan(root * gapTurn, 0.001)
            for index in opening.indices {
                let end = try XCTUnwrap(opening[index].curve.point(.end))
                let next = try XCTUnwrap(opening[(index + 1) % opening.count].curve.point(.start))
                assertDistance(end, next, accuracy: 1e-10)
            }
        }
    }

    func testInternalSpurGearKeepsToothReferencesWhenResizedAndDoesNotReuseExternalIDs() throws {
        let id = CADID()
        let original = try SpurGearParameters(teeth: 34, module: 1, faceWidth: 4, rimThickness: 1)
        let resized = try SpurGearParameters(teeth: 34, module: 2, faceWidth: 8, toothThinning: 0.1,
                                             phase: .pi / 2, rimThickness: 5)
        let extended = try SpurGearParameters(teeth: 35, module: 1, faceWidth: 4, rimThickness: 1)
        let external = try SpurGearParameters(teeth: 34, module: 1, faceWidth: 4, boreDiameter: 5)
        let keys = try original.profile(id: id).entities.map(\.id)
        XCTAssertEqual(Set(keys).count, keys.count)
        XCTAssertEqual(keys, try resized.profile(id: id).entities.map(\.id))
        let expanded = try extended.profile(id: id).entities.map(\.id)
        XCTAssertEqual(keys.suffix(6), expanded.suffix(6), "The tooth at the seam should retain its lower flank, tip and rim.")
        XCTAssertTrue(try Set(keys).isDisjoint(with: external.profile(id: id).entities.map(\.id)))
    }

    func testInternalSpurGearExtrudesAsOneAnnularSolidAtBothRangeEnds() async throws {
        let cases = [
            try SpurGearParameters(teeth: 34, module: 0.5, faceWidth: 0.1, toothThinning: 0.125,
                                   phase: -.pi / 3, rimThickness: 0.1),
            try SpurGearParameters(teeth: 59, module: 1, faceWidth: 2, rimThickness: 3, pressureAngleRadians: .pi / 12),
            try SpurGearParameters(teeth: 60, module: 5, faceWidth: 8, rimThickness: 1000)
        ]
        let service = geometry
        for ring in cases {
            let profile = try ring.profile(id: CADID())
            let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: ring.faceWidth)
            XCTAssertEqual(solids.count, 1)
            let body = try XCTUnwrap(solids.first?.solid)
            let properties = try await service.properties(of: body)
            let (area, flankLength) = nominalSection(ring)
            let tolerance = 2 * Double(ring.teeth) * flankLength * 0.001 * ring.faceWidth
            let radius = ring.outsideDiameter / 2
            assertSolid(properties, volume: area * ring.faceWidth,
                        min: SIMD3(-radius, -radius, 0), max: SIMD3(radius, radius, ring.faceWidth),
                        volumeAccuracy: tolerance)
        }
    }

    func testStackedGearsUseTheFacingCapsAndAccountForLateralSeparation() async throws {
        let service = geometry
        let gear = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 2, boreDiameter: 4)
        let source = try await service.spurGear(gear, id: CADID())
        let plate = try await service.box(width: 30, depth: 30, height: 2)
        let carrier = try await service.transform(plate, by: .init(translation: SIMD3(-15, -15, -2.5)))
        for (a, b) in [(source, carrier), (carrier, source)] {
            let gap = try await service.clearance(between: a, and: b)
            XCTAssertEqual(gap.distance, 0.5, accuracy: 1e-6)
            XCTAssertEqual(simd_distance(gap.firstPoint, gap.secondPoint), gap.distance, accuracy: 1e-7)
        }
        for (x, z, distance) in [(3.0, 5.0, 3.0), (21.0, -5.0, sqrt(10.0))] {
            let other = try await service.transform(source, by: .init(translation: SIMD3(x, 0, z)))
            let gap = try await service.clearance(between: source, and: other)
            XCTAssertEqual(gap.distance, distance, accuracy: 1e-6)
            XCTAssertEqual(gap.firstPoint.z, z > 0 ? 2 : 0, accuracy: 1e-7)
            XCTAssertEqual(gap.secondPoint.z, z > 0 ? 5 : -3, accuracy: 1e-7)
            XCTAssertEqual(simd_distance(gap.firstPoint, gap.secondPoint), distance, accuracy: 1e-6)
        }
    }

    func testCutAwayToothCannotSupplyAClearancePoint() async throws {
        let service = geometry
        let wheel = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 2)
        let source = try await service.spurGear(wheel, id: CADID())
        let neighbor = try await service.transform(source, by: .init(translation: SIMD3(21, 0, 0)))
        let gap = try await service.clearance(between: source, and: neighbor)
        XCTAssertEqual(gap.distance, 1, accuracy: 1e-6)
        let box = try await service.box(width: 4, depth: 24, height: 4)
        let cutter = try await service.transform(box, by: .init(translation: SIMD3(8.75, -12, -1)))
        let trimmed = try await service.cut(source, with: [cutter])
        let changed = try await service.clearance(between: trimmed, and: neighbor)
        // The original profile ends at x=10. Only the finished solid ends at x=8.75.
        XCTAssertEqual(changed.distance, 2.25, accuracy: 1e-6)
        XCTAssertEqual(changed.firstPoint.x, 8.75, accuracy: 1e-6)
        XCTAssertEqual(changed.secondPoint.x, 11, accuracy: 1e-6)
    }

    func testHelicalOverlapScreenMatchesPlainBRepForMeshingAndCollidingTeeth() async throws {
        let service = geometry
        let ring = try await service.spurGear(.init(teeth: 36, module: 1, faceWidth: 2, toothThinning: 0.075,
                                                    rimThickness: 3, helixAngle: 0.12), id: CADID())
        let pinion = try await service.spurGear(.init(teeth: 18, module: 1, faceWidth: 2, boreDiameter: 4,
                                                      toothThinning: 0.075, helixAngle: 0.12), id: CADID())
        func plain(_ solid: Solid) async throws -> Solid {
            let bytes = try await service.encodeBRep(solid)
            return try await service.decodeBRep(bytes, requiringSingleSolid: true)
        }
        let reference = try await plain(ring)
        for phase in [Double.pi / 18, 0] {
            let placed = try await service.transform(pinion, by: .init(rotation: SIMD3(0,0,phase),
                                                                      translation: SIMD3(9,0,0)))
            let expected = try await service.overlapVolume(between: reference, and: plain(placed))
            let measured = try await service.overlapVolume(between: placed, and: ring)
            XCTAssertEqual(expected > 0, phase == 0)
            XCTAssertEqual(measured, expected, accuracy: 1e-6)
        }
        // Disjoint outlines alone cannot exclude containment in the web.
        let plug = try await service.box(width: 0.5, depth: 0.5, height: 1)
        let buried = try await service.transform(plug, by: .init(translation: SIMD3(4,0,0.5)))
        let overlap = try await service.overlapVolume(between: pinion, and: buried)
        XCTAssertEqual(overlap, 0.25, accuracy: 1e-7)
    }

    func testInternalGearClearanceAfterCutAndMoveMatchesBRepAndDetectsWrongPhase() async throws {
        let service = geometry
        func extrude(_ profile: SketchDraft, start: Double = 0, width: Double) async throws -> Solid {
            let bodies = try await service.extrude(profile, frame: SketchFrame(.xy), start: start, distance: width)
            return try XCTUnwrap(bodies.first?.solid)
        }
        let ring = try SpurGearParameters(teeth: 36, module: 1, faceWidth: 4, toothThinning: 0.075, rimThickness: 3)
        let pinion = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 2, boreDiameter: 4,
                                            toothThinning: 0.075, phase: .pi / 18)
        let blank = try await extrude(ring.profile(id: CADID()), width: ring.faceWidth)
        let drill = try await extrude(.circleDraft(Point2(0, 20.75), radius: 0.75), start: -1, width: 6)
        let drilled = try await service.cut(blank, with: [drill])
        let wheel = try await extrude(pinion.profile(id: CADID()), width: pinion.faceWidth)
        let offset = SIMD3<Double>(9, 0, 1)
        let placed = try await service.transform(wheel, by: .init(translation: offset))
        let gap = try await service.clearance(between: drilled, and: placed)

        let clearVolume = try await service.overlapVolume(between: drilled, and: placed)
        XCTAssertEqual(clearVolume, 0)
        // Both pins are wholly inside a wire. Only one lies in empty space.
        let pin = try await extrude(.circleDraft(Point2(9, 0), radius: 1), start: -1, width: 6)
        let stock = try await service.transform(pin, by: .init(translation: SIMD3(4, 0, 0)))
        let boreVolume = try await service.overlapVolume(between: pin, and: placed)
        let stockVolume = try await service.overlapVolume(between: placed, and: stock)
        XCTAssertEqual(boreVolume, 0)
        XCTAssertEqual(stockVolume, 2 * .pi, accuracy: 1e-6)

        // Reloading strips extrusion metadata, forcing the full solid-to-solid calculation.
        func reload(_ solid: Solid) async throws -> Solid {
            let bytes = try await service.encodeBRep(solid)
            return try await service.decodeBRep(bytes, requiringSingleSolid: true)
        }
        let reference = try await service.clearance(between: reload(drilled), and: reload(placed))
        XCTAssertEqual(reference.overlapVolume, 0)
        XCTAssertGreaterThan(reference.distance, 0)
        XCTAssertEqual(gap.overlapVolume, 0)
        XCTAssertEqual(gap.distance, reference.distance, accuracy: 1e-6)
        XCTAssertEqual(simd_distance(gap.firstPoint, gap.secondPoint), gap.distance, accuracy: 1e-7)
        for point in [gap.firstPoint, gap.secondPoint] {
            XCTAssertGreaterThanOrEqual(point.z, offset.z - 1e-7)
            XCTAssertLessThanOrEqual(point.z, offset.z + pinion.faceWidth + 1e-7)
        }

        // Undo the half-tooth shift so the teeth collide at the same center distance.
        let aligned = try await service.transform(wheel, by: .init(rotation: SIMD3(0, 0, -pinion.phase), translation: offset))
        let clash = try await service.clearance(between: drilled, and: aligned, includeOverlapMesh: false)
        XCTAssertEqual(clash.distance, 0)
        let clashVolume = try await service.overlapVolume(between: drilled, and: aligned)
        XCTAssertEqual(clashVolume, clash.overlapVolume, accuracy: 1e-6)
        XCTAssertGreaterThan(clash.overlapVolume, 0)
    }

    func testSpurGearThinningAndPhaseKeepLegacyRecordsAndRejectInvalidValues() throws {
        let legacy = Data(#"{"teeth":24,"module":2,"faceWidth":8,"boreDiameter":10}"#.utf8)
        let decoder = JSONDecoder(), encoder = JSONEncoder()
        let standard = try decoder.decode(SpurGearParameters.self, from: legacy)
        XCTAssertEqual(standard.pressureAngleRadians, SpurGearParameters.pressureAngle)
        XCTAssertEqual(standard.phase, 0)
        XCTAssertEqual(standard.profileShift, 0)
        XCTAssertEqual(standard.toothThinning, 0)
        XCTAssertEqual(standard.pitchToothThickness, .pi, accuracy: 1e-12)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: encoder.encode(standard)) as? [String: Any])
        XCTAssertEqual(Set(record.keys), ["teeth", "module", "faceWidth", "boreDiameter"])
        let adjusted = try SpurGearParameters(teeth: 24, module: 2, faceWidth: 8, boreDiameter: 10,
                                              toothThinning: 0.25, phase: -.pi / 3)
        XCTAssertEqual(try decoder.decode(SpurGearParameters.self, from: encoder.encode(adjusted)), adjusted)
        XCTAssertEqual(adjusted.pitchToothThickness, .pi - 0.25, accuracy: 1e-12)
        for (field, value): (String, Any) in [("phase", NSNull()), ("toothThinning", NSNull()), ("pressureAngleRadians", NSNull()),
                                               ("profileShift", NSNull()), ("profileShift", 0.51), ("phase", 7), ("toothThinning", 0.51)] {
            var invalid = record
            invalid[field] = value
            let data = try JSONSerialization.data(withJSONObject: invalid)
            XCTAssertThrowsError(try decoder.decode(SpurGearParameters.self, from: data))
        }
        for thinning in [-0.01, 0.125.nextUp, Double.nan] {
            XCTAssertThrowsError(try SpurGearParameters(teeth: 18, module: 0.5, faceWidth: 1, toothThinning: thinning)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearThinning])
            }
        }
        for phase in [(-2 * Double.pi).nextDown, (2 * Double.pi).nextUp, Double.infinity] {
            XCTAssertThrowsError(try SpurGearParameters(teeth: 18, module: 0.5, faceWidth: 1, phase: phase)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearPhase])
            }
        }
    }

    func testSpurGearMaximumThinningKeepsBothPitchPointsCenteredOnPhase() throws {
        let id = CADID()
        let cases: [(Int, Double, Double)] = [(18, 0.5, -0.32), (41, 5, .pi), (42, 0.5, -.pi), (60, 5, 1.72)]
        for (teeth, module, phase) in cases {
            let thinning = module * 0.25
            let standard = try SpurGearParameters(teeth: teeth, module: module, faceWidth: 4)
            let gear = try SpurGearParameters(teeth: teeth, module: module, faceWidth: 4,
                                              toothThinning: thinning, phase: phase)
            let profile = try gear.profile(id: id).entities
            XCTAssertEqual(profile.map(\.id), try standard.profile(id: id).entities.map(\.id))
            let radius = standard.pitchDiameter / 2
            let halfThickness = (Double.pi * module / 2 - thinning) / 2
            let flank = profile.filter { $0.curve.kind == .spline }
            guard flank.count == 8 * teeth else { return XCTFail("Expected two complete flanks per tooth.") }
            let pitchPoints = [try XCTUnwrap(flank[1].curve.point(.end)), try XCTUnwrap(flank[6].curve.point(.start))]
            for (point, side) in zip(pitchPoints, [-1.0, 1.0]) {
                let angle = phase + side * halfThickness / radius
                assertDistance(point, radius * Point2(cos(angle), sin(angle)), accuracy: 1e-10)
            }
            for i in profile.indices {
                let curve = profile[i].curve
                if case .arc(_, let r, _, let sweep) = curve { XCTAssertGreaterThan(r * sweep, 0.001) }
                let next = profile[(i + 1) % profile.count].curve
                assertDistance(try XCTUnwrap(curve.point(.end)), try XCTUnwrap(next.point(.start)), accuracy: 1e-10)
            }
        }
        let baseline = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 1).profile(id: id)
        for phase in [-2 * Double.pi, 2 * Double.pi] {
            let turned = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 1, phase: phase)
            XCTAssertEqual(try turned.profile(id: id).entities, baseline.entities)
        }
    }

    func testSpurGearThinningRemovesAnExactAngularStripFromEachTooth() async throws {
        let service = geometry
        func solid(_ gear: SpurGearParameters) async throws -> SolidProperties {
            let parts = try await service.extrude(gear.profile(id: CADID()), frame: SketchFrame(.xy), distance: gear.faceWidth)
            XCTAssertEqual(parts.count, 1)
            return try await service.properties(of: XCTUnwrap(parts.first?.solid))
        }
        let standard = try SpurGearParameters(teeth: 18, module: 2, faceWidth: 4, boreDiameter: 8)
        let adjusted = try SpurGearParameters(teeth: 18, module: 2, faceWidth: 4, boreDiameter: 8,
                                              toothThinning: 0.5, phase: .pi / 18)
        let before = try await solid(standard), after = try await solid(adjusted)
        let root = standard.rootDiameter / 2, tip = standard.outsideDiameter / 2
        // At every radius, each flank rotates inward by thinning / pitch diameter.
        let strip = (tip * tip - root * root) * adjusted.toothThinning / adjusted.pitchDiameter
        XCTAssertEqual(before.volume - after.volume, strip * Double(standard.teeth) * standard.faceWidth, accuracy: 1e-4)
        XCTAssertEqual(before.maximum.x, tip, accuracy: 1e-5)
        XCTAssertLessThan(after.maximum.x, tip - 0.01, "A half-pitch rotation places a gap on +X.")
    }

    func testSpurGearDimensionsAndWireValidation() throws {
        let gear = try SpurGearParameters(teeth: 24, module: 2, faceWidth: 8, boreDiameter: 10)
        XCTAssertEqual(gear.pitchDiameter, 48)
        XCTAssertEqual(gear.rootDiameter, 43)
        XCTAssertEqual(gear.outsideDiameter, 52)
        XCTAssertEqual(gear.maximumBoreDiameter, 42.8)
        XCTAssertEqual(SpurGearParameters.pressureAngle, .pi / 9, accuracy: 1e-14)
        let data = try JSONEncoder().encode(gear)
        let decoder = JSONDecoder()
        XCTAssertEqual(try decoder.decode(SpurGearParameters.self, from: data), gear)
        let record = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        for (key, value): (String, Any) in [("teeth", 17), ("module", 0.49), ("faceWidth", 1001),
                                             ("boreDiameter", 42.81), ("unrecognized", true)] {
            var invalid = record
            invalid[key] = value
            let malformed = try JSONSerialization.data(withJSONObject: invalid)
            XCTAssertThrowsError(try decoder.decode(SpurGearParameters.self, from: malformed), key)
        }
        func bore(_ diameter: Double) throws -> SpurGearParameters {
            try .init(teeth: 24, module: 2, faceWidth: 8, boreDiameter: diameter)
        }
        XCTAssertNoThrow(try bore(gear.maximumBoreDiameter))
        XCTAssertNoThrow(try bore(0.002))
        for diameter in [-1, 0.001, gear.maximumBoreDiameter.nextUp, Double.nan] {
            XCTAssertThrowsError(try bore(diameter)) { error in
                XCTAssertEqual((error as? ModelInputError)?.fields, [.gearBore])
            }
        }
    }

    func testSpurGearFlanksMatchTheInvoluteThroughThePitchPoint() throws {
        let alpha = Double.pi / 9
        // The standard 20° zero-shift tooth avoids undercut from 18 teeth up.
        for teeth in 18...SpurGearParameters.teethRange.upperBound {
            let gear = try SpurGearParameters(teeth: teeth, module: 5, faceWidth: 8)
            let outline = try gear.profile(id: CADID()).entities.map(\.curve)
            let pitch = gear.pitchDiameter / 2, base = pitch * cos(alpha)
            let halfPitchTooth = Double.pi / (2 * Double(teeth))
            let spans = outline.filter { $0.kind == .spline }
            XCTAssertEqual(spans.count, teeth * 8)
            XCTAssertEqual(outline.filter { $0.kind == .arc }.count, 2 * teeth)
            XCTAssertEqual(outline.filter { $0.kind == .line }.count, teeth <= 41 ? 2 * teeth : 0)
            // Use the polar equation of an involute, independently of the Cartesian fit.
            let rootRoll = sqrt(max(0, pow(gear.rootDiameter / (2 * base), 2) - 1))
            let pitchRoll = tan(alpha)
            let tipRoll = sqrt(pow(gear.outsideDiameter / (2 * base), 2) - 1)
            let knots = [rootRoll, (rootRoll + pitchRoll) / 2, pitchRoll, (pitchRoll + tipRoll) / 2, tipRoll]
            var maxError = 0.0
            for (index, span) in spans.prefix(8).enumerated() {
                guard case .spline(let a, let b, let c, let d) = span else { return XCTFail("Missing involute span.") }
                let lower = index < 4
                let i = lower ? index : 7 - index
                for sample in 0...16 {
                    let u = Double(sample) / 16, v = 1 - u
                    let first = (v * v * v) * a + (3 * v * v * u) * b
                    let last = (3 * v * u * u) * c + (u * u * u) * d
                    let t = lower ? v * knots[i] + u * knots[i + 1] : u * knots[i] + v * knots[i + 1]
                    let radius = base * sqrt(1 + t * t)
                    let angle = halfPitchTooth + (pitchRoll - alpha) - (t - atan(t))
                    let expected = radius * Point2(cos(angle), lower ? -sin(angle) : sin(angle))
                    maxError = max(maxError, simd_distance(first + last, expected))
                }
                if i == 1 {
                    let expectedPitch = pitch * Point2(cos(halfPitchTooth), lower ? -sin(halfPitchTooth) : sin(halfPitchTooth))
                    assertDistance(lower ? d : a, expectedPitch, accuracy: 1e-10)
                }
            }
            XCTAssertLessThan(maxError, 0.001, "\(teeth) teeth")
        }
    }

    func testSpurGearCurveReferencesSurviveResizingAndAddingABore() throws {
        let id = CADID()
        let blank = try SpurGearParameters(teeth: 24, module: 1, faceWidth: 4).profile(id: id)
        let resized = try SpurGearParameters(teeth: 24, module: 2, faceWidth: 8, boreDiameter: 10).profile(id: id)
        XCTAssertEqual(resized.entities.filter { $0.curve.kind != .circle }.map(\.id), blank.entities.map(\.id))
        XCTAssertEqual(Set(resized.entities.map(\.id)).count, resized.entities.count)
        XCTAssertEqual(resized.entities.last?.curve, .circle(center: .zero, radius: 5))
    }

    func testSpurGearExtrudesAtRangeEndsAndAcrossTheBaseCircleTransition() async throws {
        let service = geometry
        // At 41 teeth the root is just below the base circle. At 42 the involute
        // starts directly on the root and no radial extensions are present.
        let cases = [
            try SpurGearParameters(teeth: 12, module: 2, faceWidth: 4, boreDiameter: 6, profileShift: 0.35),
            try SpurGearParameters(teeth: 36, module: 2, faceWidth: 4, profileShift: -0.35),
            try SpurGearParameters(teeth: 18, module: 0.5, faceWidth: 0.1, boreDiameter: 2),
            try SpurGearParameters(teeth: 26, module: 5, faceWidth: 4, toothThinning: 1.25, pressureAngleRadians: 25 * .pi / 180),
            try SpurGearParameters(teeth: 41, module: 0.5, faceWidth: 4),
            try SpurGearParameters(teeth: 42, module: 2, faceWidth: 6, boreDiameter: 12),
            try SpurGearParameters(teeth: 60, module: 5, faceWidth: 8)
        ]
        for gear in cases {
            let profile = try gear.profile(id: CADID())
            let solids = try await service.extrude(profile, frame: SketchFrame(.xy), distance: gear.faceWidth)
            XCTAssertEqual(solids.count, 1)
            let solid = try XCTUnwrap(solids.first?.solid)
            let properties = try await service.properties(of: solid)
            let (area, flankLength) = nominalSection(gear)
            // Bound the swept area difference by the 0.001 mm flank error on both sides of each tooth.
            let tolerance = 2 * Double(gear.teeth) * flankLength * 0.001 * gear.faceWidth
            assertSolid(properties, volume: area * gear.faceWidth, volumeAccuracy: tolerance, "\(gear.teeth) teeth")
            XCTAssertEqual(properties.maximum.x, gear.outsideDiameter / 2, accuracy: 1e-5)
            XCTAssertEqual(properties.maximum.z - properties.minimum.z, gear.faceWidth, accuracy: 1e-5)
            if gear.teeth == 18 {
                let exchanged = try await roundTripSTEP(solid, named: "Spur Gear.step", geometry: service)
                let imported = try await service.properties(of: exchanged)
                assertSolid(imported, volume: properties.volume, volumeAccuracy: 1e-5)
            }
        }
    }

    /// Integrate tooth width against r dr. Ring teeth widen towards their roots
    /// and join a solid annulus, while external teeth grow out of a root disk.
    private func nominalSection(_ gear: SpurGearParameters) -> (area: Double, flankLength: Double) {
        let alpha = gear.pressureAngleRadians, count = Double(gear.teeth)
        let base = gear.pitchDiameter / 2 * cos(alpha)
        let root = gear.rootDiameter / 2, tip = gear.tipDiameter / 2
        let sign = gear.isInternal ? -1.0 : 1.0
        let half = (Double.pi / 2 + 2 * gear.profileShift * tan(alpha)) / count
            - gear.toothThinning / gear.pitchDiameter + sign * (tan(alpha) - alpha)
        let lo = sqrt(max(0, pow(min(root, tip) / base, 2) - 1))
        let hi = sqrt(pow(max(root, tip) / base, 2) - 1)
        func integral(_ t: Double) -> Double { 2 * t * t * t / 3 - (1 + t * t) * atan(t) + t }
        let tooth = half * abs(tip * tip - root * root) - sign * base * base * (integral(hi) - integral(lo))
        let stock = gear.isInternal ? pow(gear.outsideDiameter / 2, 2) - root * root : root * root - pow(gear.boreDiameter / 2, 2)
        return (.pi * stock + count * tooth, base * (hi * hi - lo * lo) / 2)
    }
}

extension SpurGearTests {
    @MainActor func testSpurGearCommandKeepsExpressionsAndEndFaceAttachmentsAcrossToothCountChanges() async throws {
        let history = makeHistory()
        func parameters(_ teeth: Int) throws -> [DocumentParameter] {
            [.init(name: "tooth_count", kind: .number, formula: try .init(String(teeth), unit: .mm)),
             .init(name: "gear_width", kind: .length, formula: try .init("8 mm", unit: .mm))]
        }
        try await setParameters(parameters(20), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        XCTAssertTrue(doc.canBegin(.spurGear))
        doc.beginCommand(.spurGear)
        await doc.previewCommand {
            $0.gearTeeth = "tooth_count"
            $0.gearModule = "2"
            $0.amount = "gear_width"
            $0.gearBore = "10"
        }
        let preview = try doc.firstPreviewBody()
        await doc.changeAndWait { $0.gearBore = "35" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertEqual(doc.inputIssue?.fields, [.gearBore])
        XCTAssertTrue(doc.previewBodies.first?.scene.solid === preview.scene.solid)
        await doc.changeAndApply { $0.gearBore = "10" }
        let gear = try XCTUnwrap(doc.selectedRecord)
        let body = try doc.firstBody()
        XCTAssertEqual(InlineSolidDimension.fields(of: gear.parameters).map { $0.0 },
                       [.gearTeeth, .gearModule, .amount, .gearBore, .gearThinning, .gearPhase, .gearPressure, .gearProfileShift, .gearHelix])
        XCTAssertEqual(Set(gear.expressions.map(\.field)), [.gearTeeth, .amount])
        doc.editFeature(gear.id)
        XCTAssertEqual(doc.command?.gearTeeth, "tooth_count")
        XCTAssertEqual(doc.command?.amount, "gear_width")
        XCTAssertEqual(doc.visibleGeometry.map(\.version), [body.version], "Editing the first gear must keep it visible.")
        await doc.changeAndWait { $0.gearBore = "12" }
        XCTAssertTrue(doc.canApplyPreview)
        let proposed = try XCTUnwrap(doc.visibleGeometry.first?.scene.properties.volume)
        XCTAssertLessThan(proposed, body.scene.properties.volume)
        doc.setReviewView(.current)
        XCTAssertFalse(doc.showsUncommittedGeometry)
        XCTAssertEqual(doc.visibleGeometry.first?.scene.properties.volume, body.scene.properties.volume)
        doc.setReviewView(.proposed)
        XCTAssertEqual(doc.visibleGeometry.first?.scene.properties.volume, proposed)
        doc.cancelCommand()
        XCTAssertEqual(doc.visibleGeometry.first?.scene.properties.volume, body.scene.properties.volume)
        history.open(try await history.prepareOpen(doc.part.package))
        let key = try await body.planarFace(normal: SIMD3(0, 0, 1), offset: 8, geometry: geometry)
        let frame = try await geometry.frame(of: key, on: body.scene.solid)
        let sketch = try await add(.sketch(.init(frame: frame, draft: .circleDraft(Point2(11, 0), radius: 1))),
                                   inputs: [.face(body.version, key)], to: history)
        try await setParameters(parameters(24), in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Resized spur gear.maccad")
        let edited = try XCTUnwrap(reopened.versions[body.version])
        XCTAssertEqual(reopened.states[sketch.id], .valid)
        XCTAssertGreaterThan(edited.scene.properties.volume, body.scene.properties.volume)
        let cap = try await geometry.plane(ofFace: key, on: edited.scene.solid)
        XCTAssertEqual(cap.origin.z, 8, accuracy: 1e-7)
    }

    @MainActor func testSpurGearLibraryCopyRemapsItsFeatureAndKeepsAnEditableBore() async throws {
        let history = makeHistory()
        let spec = try SpurGearParameters(teeth: 18, module: 1, faceWidth: 4)
        let (body, feature) = try await addBody(.spurGear(spec), inputs: [], to: history)
        let copy = try await history.captureLibraryPart(bodyID: body.id)
        let gear = try XCTUnwrap(copy.package.manifest.features.first)
        XCTAssertNotEqual(gear.id, feature.id)
        XCTAssertEqual(gear.outputs.first?.provenanceKey, Feature.spurGearOutputKey(for: gear.id))
        let saved = try firstBody(in: copy)
        XCTAssertNotEqual(saved.id, body.id)
        let destination = makeHistory()
        destination.open(try await destination.prepareOpen(copy.package))
        try await editFeature(gear.id, in: destination) {
            $0.parameters = .spurGear(try SpurGearParameters(teeth: 18, module: 1, faceWidth: 4, boreDiameter: 6))
        }
        let bored = try firstBody(in: destination)
        XCTAssertEqual(bored.id, saved.id)
        XCTAssertEqual(body.scene.properties.volume - bored.scene.properties.volume, 36 * .pi, accuracy: 1e-4)
    }
}

extension SpurGearTests {
    func testSpurGearFitExpressionsUseTheResolvedModuleAndPreserveUnboundPhase() throws {
        let raw = Feature.Parameters.spurGear(try .init(teeth: 20, module: 1, faceWidth: 9, phase: 0.4))
        let size = FeatureExpression(field: .gearModule, formula: try .init("size", unit: .mm))
        let fit = FeatureExpression(field: .gearThinning, formula: try .init("0.45 mm", unit: .mm))
        let clock = FeatureExpression(field: .gearPhase, formula: try .init("10 deg - 2 * input", unit: .mm))
        let vars: [String: ParameterValue] = ["size": .init(kind: .length, value: 2), "input": .init(kind: .angle, value: .pi / 6)]
        guard case .spurGear(let wheel) = try raw.resolving([fit, size], parameters: vars),
              case .spurGear(let pinion) = try raw.resolving([clock, size, fit], parameters: vars)
        else { return XCTFail("Gear definition changed kind") }
        XCTAssertEqual(wheel.phase, 0.4)
        XCTAssertEqual(pinion.phase, -50 * .pi / 180, accuracy: 1e-12)
        XCTAssertEqual(pinion.pitchToothThickness, .pi - 0.45, accuracy: 1e-12)
        XCTAssertThrowsError(try raw.resolving([fit], parameters: vars)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.gearThinning])
        }
        XCTAssertThrowsError(try raw.resolving([clock], parameters: ["input": .init(kind: .length, value: 1)]))
    }
}

extension SpurGearTests {
    @MainActor func testRingGearCommandKeepsRimAndHelixFormulasThroughStraightTeethAndReopen() async throws {
        let history = makeHistory()
        func parameters(_ rim: Int, lean: Int) throws -> [DocumentParameter] {
            [.init(name: "ring_stock", kind: .length, formula: try .init("\(rim) mm", unit: .mm)),
             .init(name: "ring_lean", kind: .angle, formula: try .init("\(lean) deg", unit: .mm))]
        }
        try await setParameters(parameters(4, lean: 0), in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.beginCommand(.spurGear)
        doc.changeCommand { $0.gearBore = "ring_stock * 2" }
        doc.setInternalGear(true)
        await doc.previewCommand {
            $0.gearTeeth = "36"
            $0.gearModule = "2"
            $0.amount = "5"
            $0.gearRim = "ring_stock"
            $0.gearHelix = "ring_lean"
            $0.setHerringbone(true, unit: .mm)
        }
        let original = try doc.firstPreviewBody()
        XCTAssertEqual(original.scene.properties.maximum.x, 42.5, accuracy: 1e-5)
        await doc.changeAndWait { $0.gearRim = "0" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertEqual(doc.inputIssue?.fields, [.gearRim])
        XCTAssertTrue(doc.previewBodies.first?.scene.solid === original.scene.solid)
        await doc.changeAndApply { $0.gearRim = "ring_stock" }
        let ring = try XCTUnwrap(doc.selectedRecord)
        let body = try doc.firstBody()
        XCTAssertEqual(ring.expressions.map(\.field), [.gearRim, .gearHelix])
        let fields = InlineSolidDimension.fields(of: ring.parameters).map { $0.0 }
        XCTAssertTrue(fields.contains(.gearRim))
        XCTAssertTrue(fields.contains(.gearHelix))
        XCTAssertFalse(fields.contains(.gearBore))
        XCTAssertFalse(fields.contains(.gearProfileShift))
        doc.editFeature(ring.id)
        XCTAssertEqual(doc.command?.internalGear, true)
        XCTAssertEqual(doc.command?.gearRim, "ring_stock")
        XCTAssertEqual(doc.command?.gearHelix, "ring_lean")
        XCTAssertEqual(doc.command?.herringbone, true)
        doc.cancelCommand()
        history.open(try await history.prepareOpen(doc.part.package))
        try await setParameters(parameters(7, lean: -20), in: history, checkDownstream: true)
        let reopened = try await roundTrip(history, named: "Larger ring.maccad")
        let larger = try XCTUnwrap(reopened.versions[body.version])
        XCTAssertEqual(larger.scene.properties.maximum.x, 45.5, accuracy: 1e-5)
        // The teeth split into two halves, while both caps and the rim remain whole.
        XCTAssertEqual(larger.scene.mesh.faceReferences.count, 2 * body.scene.mesh.faceReferences.count - 3)
        XCTAssertEqual(larger.scene.mesh.cylindricalFaceKeys.count, 1)
        let extraStock = Double.pi * (45.5 * 45.5 - 42.5 * 42.5) * 5
        XCTAssertEqual(larger.scene.properties.volume - body.scene.properties.volume, extraStock, accuracy: 1e-4)
    }
}
