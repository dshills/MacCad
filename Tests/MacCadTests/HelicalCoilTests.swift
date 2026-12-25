import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class HelicalCoilTests: XCTestCase {
    func testStripClearanceAccountsForTiltedInnerCornersAndRejectsMixedSections() throws {
        // A 10 mm wide strip can fit a pitch far smaller than its width.
        func strip(_ pitch: Double) throws -> HelicalCoilParameters {
            try .init(meanDiameter: 20, wireDiameter: 10, pitch: pitch, turns: 3, stripThickness: 4)
        }
        XCTAssertThrowsError(try strip(4.01)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.coilPitch, .coilStripThickness])
        }
        let safe = try strip(4.04)
        XCTAssertEqual(safe.innerDiameter, 10); XCTAssertGreaterThan(safe.outerDiameter, 30)
        let encoded = try JSONEncoder().encode(safe)
        XCTAssertEqual(try JSONDecoder().decode(HelicalCoilParameters.self, from: encoded), safe)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        for (key, value) in ["wallThickness": 1, "endMeanDiameter": 20, "endPitch": 4.04, "stripThickness": 0.1] {
            var invalid = fields
            invalid[key] = value
            let data = try JSONSerialization.data(withJSONObject: invalid)
            XCTAssertThrowsError(try JSONDecoder().decode(HelicalCoilParameters.self, from: data))
        }
    }

    func testStripCoilKeepsSixFacesAndExportsClosedFacetsAcrossHandAndGaugeEdits() async throws {
        let service = geometry, id = CADID()
        var references: Set<String>?
        for (hand, thickness) in [(LeadScrewHand.right, 2.0), (.left, 3.5)] {
            let coil = try HelicalCoilParameters(meanDiameter: 36, wireDiameter: 8, pitch: 6, turns: 5.25,
                                                 hand: hand, phase: .pi / 3, stripThickness: thickness)
            let solid = try await service.helicalCoil(coil, id: id), mesh = try await service.mesh(for: solid)
            let faces = Set(mesh.faceReferences.values)
            XCTAssertEqual(faces.count, 6)
            if let references { XCTAssertEqual(faces, references) }
            references = faces
            XCTAssertEqual(mesh.planarFaceKeys.count, 2)
            for key in mesh.planarFaceKeys {
                let ref = try XCTUnwrap(mesh.faceReferences[key])
                let cap = try await service.planarFaceCentroid(of: ref, on: solid)
                let start = cap.centroid.z < coil.rise / 2, sign = hand == .right ? 1.0 : -1.0
                let angle = coil.phase + (start ? 0 : sign * 2 * .pi * coil.turns)
                let center = SIMD3(18 * cos(angle), 18 * sin(angle), start ? 0 : coil.rise)
                let tangent = simd_normalize(SIMD3(-sign * center.y, sign * center.x, coil.pitch / (2 * .pi)))
                XCTAssertLessThan(simd_distance(cap.centroid, center), 1e-5)
                XCTAssertLessThan(simd_distance(cap.normal, start ? -tangent : tangent), 1e-5)
            }
            let properties = try await service.properties(of: solid)
            let volume = 8 * thickness * hypot(36 * Double.pi, 6) * 5.25
            assertSolid(properties, volume: volume, volumeAccuracy: volume * 1e-5)
            XCTAssertEqual(properties.maximum.z - properties.minimum.z, coil.overallHeight, accuracy: 0.001)
            XCTAssertEqual(properties.maximum.x - properties.minimum.x, coil.outerDiameter, accuracy: 0.001)
            let stl = try await service.verifiedSTL(for: solid)
            XCTAssertEqual(stl.volume, volume, accuracy: volume * 0.01)
        }
    }

    func testTwinHelixWallsFollowTheirNormalsAndExportAsClosedTubes() async throws {
        let service = geometry
        for phase in [0.0, Double.pi] {
            // Almach, example 163. Both phases previously had faces spanning the bore.
            let parameters = try HelicalCoilParameters(meanDiameter: 80, wireDiameter: 9, pitch: 26, turns: 4,
                                                      phase: phase, wallThickness: 1.4, endMeanDiameter: 32)
            let tube = try await service.helicalCoil(parameters, id: CADID())
            let mesh = try await service.mesh(for: tube)
            XCTAssertEqual(mesh.freeformFaceKeys.count, 2)
            let rims = mesh.edges.filter(\.isCircular)
            XCTAssertEqual(rims.count, 4)
            XCTAssertTrue(rims.allSatisfy { !$0.displayIndices.isEmpty })
            var minimumAlignment = 1.0
            for i in stride(from: 0, to: mesh.indices.count, by: 3) {
                let a = mesh.vertices[Int(mesh.indices[i])], b = mesh.vertices[Int(mesh.indices[i + 1])]
                let c = mesh.vertices[Int(mesh.indices[i + 2])]
                let normal = simd_normalize(simd_cross(b.position - a.position, c.position - a.position))
                for vertex in [a, b, c] {
                    let alignment = simd_dot(normal, SIMD3<Double>(vertex.normal))
                    guard alignment.isFinite else { return XCTFail("Degenerate coil facet") }
                    minimumAlignment = min(minimumAlignment, alignment)
                }
            }
            XCTAssertGreaterThan(minimumAlignment, cos(0.25))
            let limited = try await service.refinedDisplayMesh(for: tube, linear: 0.01, angular: 0.1,
                                                               maximumTriangleCount: 100_000)
            XCTAssertNil(limited)
            let stl = try await service.verifiedSTL(for: tube)
            XCTAssertLessThanOrEqual(stl.triangleCount, 100_000)
            let volume = Double.pi * (4.5 * 4.5 - 3.1 * 3.1) * parameters.wireLength
            XCTAssertEqual(stl.volume, volume, accuracy: volume * 0.01)
        }
    }

    func testPlacedVariablePitchWireHasClosedEndCaps() async throws {
        let service = geometry
        let p = try HelicalCoilParameters(meanDiameter: 30, wireDiameter: 4, pitch: 7, turns: 2.25,
                                          hand: .left, endMeanDiameter: 44, endPitch: 12)
        let wire = try await service.helicalCoil(p, id: CADID())
        let placed = try await service.transform(wire, by: .init(rotation: SIMD3(0.35, 0.7, 0), translation: SIMD3(10, 20, 30)))
        let stl = try await service.verifiedSTL(for: placed), volume = 4 * Double.pi * p.wireLength
        XCTAssertEqual(stl.volume, volume, accuracy: volume * 0.01)
    }

    func testMirroredWireAndTubeCoilsKeepOutwardEndCaps() async throws {
        let service = geometry
        for wall in [nil, 1.0] as [Double?] {
            let p = try HelicalCoilParameters(meanDiameter: 30, wireDiameter: 4, pitch: 7, turns: 2.25, wallThickness: wall)
            let coil = try await service.helicalCoil(p, id: CADID())
            let mirrored = try await service.reflect(coil, origin: SIMD3(25, 0, 0), normal: SIMD3(1, 0, 0))
            let stl = try await service.verifiedSTL(for: mirrored)
            let volume = Double.pi * (wall == nil ? 4 : 3) * p.wireLength
            XCTAssertEqual(stl.volume, volume, accuracy: volume * 0.01)
        }
    }

    func testPartialStripTurnNeedsNoClearanceFromAnAdjacentTurn() async throws {
        func strip(_ turns: Double) throws -> HelicalCoilParameters {
            try .init(meanDiameter: 40, wireDiameter: 4, pitch: 2, turns: turns, stripThickness: 3)
        }
        XCTAssertThrowsError(try strip(1.5)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.coilPitch, .coilStripThickness])
        }
        let service = geometry, solid = try await service.helicalCoil(try strip(0.5), id: CADID())
        let properties = try await service.properties(of: solid), volume = 12 * hypot(40 * Double.pi, 2) * 0.5
        assertSolid(properties, volume: volume, volumeAccuracy: volume * 1e-5)
    }

    func testVariablePitchChecksBothEndsAndKeepsASharedEndFormulaAtEqualPitch() throws {
        func coil(_ end: Double, _ count: Double = 4) throws -> HelicalCoilParameters {
            try .init(meanDiameter: 20, wireDiameter: 4, pitch: 6, turns: count, endPitch: end)
        }
        XCTAssertThrowsError(try coil(3)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.coilEndPitch, .coilWire])
        }
        XCTAssertThrowsError(try coil(200, 0.25)); XCTAssertThrowsError(try coil(500, 40))
        XCTAssertEqual(try coil(6.0.nextUp).wireLength, try coil(6).wireLength, accuracy: 1e-10)
        let values: [String: ParameterValue] = ["opening": .init(kind: .length, value: 6)]
        var draft = ModelCommand(kind: .helicalCoil, amount: "").usingParameters(values)
        draft.loadHelicalCoil(try coil(6), unit: .mm)
        draft[.coilEndPitch] = "opening"
        let feature = try draft.feature(unit: .mm)
        draft = draft.usingParameters(["opening": .init(kind: .length, value: 18)], expressions: feature.expressions)
        XCTAssertEqual(try draft.resolvedHelicalCoil(unit: .mm).rise, 48)
        draft.setCoilVariablePitch(false, unit: .mm)
        XCTAssertTrue(try draft.feature(unit: .mm).expressions.isEmpty)
        XCTAssertEqual(try draft.resolvedHelicalCoil(unit: .mm).rise, 24)
        draft.setCoilVariablePitch(true, unit: .mm)
        XCTAssertEqual(try draft.resolvedHelicalCoil(unit: .mm).endPitch, 18)
    }

    func testVariablePitchRampsIndependentlyOfTaperAndPreservesTheSection() async throws {
        let service = geometry
        for tapered in [false, true] {
            let start = tapered ? 34.0 : 6.0, end = tapered ? 6.0 : 34.0
            let p = try HelicalCoilParameters(meanDiameter: 32, wireDiameter: 4, pitch: start, turns: 2.5,
                                              hand: tapered ? .left : .right, wallThickness: tapered ? 0.5 : nil,
                                              endMeanDiameter: tapered ? 14 : nil, endPitch: end)
            let solid = try await service.helicalCoil(p, id: CADID()), props = try await service.properties(of: solid)
            let delta = tapered ? -9.0 : 0
            var length = 0.0
            for i in 0..<10_000 {
                let t = (Double(i) + 0.5) / 10_000, circumferential = 5 * Double.pi * (16 + delta * t)
                let axial = 2.5 * (start + (end - start) * t)
                length += hypot(circumferential, hypot(delta, axial)) / 10_000
            }
            XCTAssertEqual(p.wireLength, length, accuracy: 1e-6); XCTAssertEqual(p.rise, 50)
            XCTAssertEqual(props.maximum.z - props.minimum.z, p.overallHeight, accuracy: 0.001)
            let volume = length * .pi * (tapered ? 1.75 : 4)
            assertSolid(props, volume: volume, volumeAccuracy: volume * 1e-5)
            let mesh = try await service.mesh(for: solid)
            XCTAssertEqual(mesh.planarFaceKeys.count, 2)
            for key in mesh.planarFaceKeys {
                let cap = try await service.planarFaceCentroid(of: XCTUnwrap(mesh.faceReferences[key]), on: solid)
                let last = cap.centroid.z > 25, r = last ? 16 + delta : 16
                let k = (last ? end : start) / (2 * Double.pi), axial = k / hypot(hypot(r, delta / (5 * .pi)), k)
                XCTAssertEqual(cap.normal.z, last ? axial : -axial, accuracy: 1e-6)
                XCTAssertEqual(cap.centroid.z, last ? 50 : 0, accuracy: 1e-6)
            }
        }
    }

    func testConicalSpacingAllowsNestedTurnsAndRejectsUnsafeEnds() throws {
        func winding(_ end: Double) throws -> HelicalCoilParameters {
            try .init(meanDiameter: 50, wireDiameter: 4, pitch: 1, turns: 4, endMeanDiameter: end)
        }
        let nested = try winding(14)
        XCTAssertEqual(nested.innerDiameter, 10); XCTAssertEqual(nested.outerDiameter, 54)
        XCTAssertEqual(try JSONDecoder().decode(HelicalCoilParameters.self, from: JSONEncoder().encode(nested)), nested)
        XCTAssertThrowsError(try winding(20)) // One turn advances 3.75 mm radially, 1 mm axially.
        XCTAssertThrowsError(try winding(7)) { error in
            XCTAssertEqual((error as? ModelInputError)?.fields, [.coilWire, .coilEndDiameter])
        }
        for end in [Double.nan, .infinity, 1.99, 501] { XCTAssertThrowsError(try winding(end)) }
        let nominal = try HelicalCoilParameters(meanDiameter: 24, wireDiameter: 2, pitch: 5, turns: 3)
        for end in [24.0, 24.0.nextUp, 24.0.nextDown] {
            let p = try HelicalCoilParameters(meanDiameter: 24, wireDiameter: 2, pitch: 5, turns: 3, endMeanDiameter: end)
            XCTAssertEqual(p.wireLength, nominal.wireLength, accuracy: 1e-10)
            XCTAssertEqual(p.overallHeight, nominal.overallHeight, accuracy: 1e-10)
        }
    }

    func testConicalCoilEndDriverSurvivesTheCylindricalPositionAndUnitChange() throws {
        let values: [String: ParameterValue] = ["nose": .init(kind: .length, value: 24)]
        var draft = ModelCommand(kind: .helicalCoil, amount: "").usingParameters(values)
        draft.loadHelicalCoil(nil, unit: .mm)
        draft[.coilDiameter] = "24"
        draft.setCoilTapered(true, unit: .mm)
        draft[.coilEndDiameter] = "nose"
        let feature = try draft.feature(unit: .mm)
        guard case .helicalCoil(let p) = feature.parameters else { return XCTFail("Expected a coil.") }
        XCTAssertEqual(p.endMeanDiameter, p.meanDiameter)
        var edited = ModelCommand(id: feature.id, kind: .helicalCoil, amount: "")
        edited.loadHelicalCoil(p, unit: .inch)
        edited = edited.usingParameters(["nose": .init(kind: .length, value: 16)], expressions: feature.expressions)
        XCTAssertEqual(edited[.coilEndDiameter], "nose")
        let fields = InlineSolidDimension.fields(of: try edited.feature(unit: .inch).parameters)
        XCTAssertEqual(fields.first { $0.0 == .coilEndDiameter }?.2, 16)
        edited.setCoilTapered(false, unit: .inch)
        XCTAssertNil(try edited.resolvedHelicalCoil(unit: .inch).endMeanDiameter)
        XCTAssertTrue(try edited.feature(unit: .inch).expressions.isEmpty)
        edited.setCoilTapered(true, unit: .inch)
        XCTAssertEqual(try edited.resolvedHelicalCoil(unit: .inch).endMeanDiameter, 16)
    }

    func testConicalWireAndTubeFollowNormalEndPlanesAndHoldTheirFaceReferences() async throws {
        let service = geometry, id = CADID()
        var original = Set<String>()
        let cases: [(Double?, LeadScrewHand, Double?, Double, Double)] = [
            (nil, .right, nil, 1.25, 6), (16, .right, nil, 1.25, 6), (54, .left, 0.55, 2.75, 8), (10, .left, nil, 3, 1)
        ]
        for (end, hand, wall, turns, pitch) in cases {
            let p = try HelicalCoilParameters(meanDiameter: 32, wireDiameter: 3, pitch: pitch, turns: turns,
                                              hand: hand, phase: .pi / 6, wallThickness: wall, endMeanDiameter: end)
            let solid = try await service.helicalCoil(p, id: id), mesh = try await service.mesh(for: solid)
            let keys = Set(mesh.faceReferences.values)
            if original.isEmpty { original = keys }
            XCTAssertTrue(original.isSubset(of: keys)); XCTAssertEqual(keys.count, wall == nil ? 3 : 4)
            XCTAssertEqual(mesh.circularEdges.count, wall == nil ? 2 : 4)
            XCTAssertEqual(mesh.planarFaceKeys.count, 2)
            let turn = 2 * Double.pi * turns, delta = ((end ?? 32) - 32) / 2
            let dr = delta / turn, dz = pitch / (2 * Double.pi), sense = hand == .left ? -1.0 : 1.0
            for key in mesh.planarFaceKeys {
                let face = try XCTUnwrap(mesh.faceReferences[key])
                let cap = try await service.planarFaceCentroid(of: face, on: solid)
                let last = cap.centroid.z > p.rise / 2, radius = last ? 16 + delta : 16
                let a = p.phase + (last ? sense * turn : 0), c = cos(a), s = sin(a)
                let tangent = SIMD3(dr * c - sense * radius * s, dr * s + sense * radius * c, dz)
                let normal = simd_normalize(last ? tangent : -tangent)
                let center = SIMD3(radius * c, radius * s, last ? p.rise : 0)
                XCTAssertLessThan(simd_distance(cap.centroid, center), 1e-5)
                XCTAssertLessThan(simd_distance(cap.normal, normal), 1e-6)
            }
            // Independent midpoint quadrature of the centerline speed.
            let samples = 10_000
            var sum = 0.0
            for i in 0..<samples {
                let r = 16 + delta * (Double(i) + 0.5) / Double(samples)
                sum += sqrt(r * r + dr * dr + dz * dz)
            }
            let length = sum * turn / Double(samples)
            XCTAssertEqual(p.wireLength, length, accuracy: 1e-6)
            let volume = length * Double.pi * (wall.map { $0 * (3 - $0) } ?? 2.25)
            let properties = try await service.properties(of: solid)
            assertSolid(properties, volume: volume, volumeAccuracy: volume * 1e-5)
            XCTAssertEqual(properties.maximum.z - properties.minimum.z, p.overallHeight, accuracy: 0.001)
        }
    }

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
        let valid = try tightlyWound(4.06), bytes = try JSONEncoder().encode(valid)
        XCTAssertEqual(try JSONDecoder().decode(HelicalCoilParameters.self, from: bytes), valid)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        for (key, value) in [("meanDiameter", 7.99), ("wireDiameter", 4.01), ("turns", 0.2),
                             ("pitch", 4), ("phase", 7), ("unused", 0)] {
            var changed = fields
            changed[key] = value
            let data = try JSONSerialization.data(withJSONObject: changed)
            XCTAssertThrowsError(try JSONDecoder().decode(HelicalCoilParameters.self, from: data), key)
        }
        XCTAssertThrowsError(try tightlyWound(251, turns: 40)); XCTAssertThrowsError(try tightlyWound(.infinity))
    }

    func testFractionalCoilsPlaceBothCapsNormalToTheHelixAndPreserveTheirKeys() async throws {
        let service = geometry, id = CADID()
        var references = [String]()
        for hand in LeadScrewHand.allCases {
            let phase = hand == .right ? Double.pi / 3 : -.pi / 9, turns = hand == .right ? 3.25 : 2.75
            let pitch = hand == .right ? 6.0 : 9.0
            let coil = try HelicalCoilParameters(meanDiameter: 24, wireDiameter: 3, pitch: pitch,
                                                 turns: turns, hand: hand, phase: phase)
            let solid = try await service.helicalCoil(coil, id: id), mesh = try await service.mesh(for: solid)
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
                let direction = hand == .right ? 1.0 : -1.0, t = index == 0 ? 0.0 : turns
                let a = phase + direction * 2 * Double.pi * t, center = SIMD3(12 * cos(a), 12 * sin(a), t * pitch)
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
        draft[.coilTurns] = "wraps"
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
        XCTAssertEqual(changed.turns, 8.25); XCTAssertEqual(changed.hand, .left)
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
            $0[.coilDiameter] = "22"
            $0[.coilWire] = "3"
            $0[.coilPitch] = "spacing"
            $0[.coilTurns] = "4.5"
            $0[.coilPhase] = "-45"
            $0.coilHand = .left
        }
        let preview = try doc.firstPreviewBody()
        await doc.changeAndWait { $0[.coilPitch] = "3" }
        XCTAssertFalse(doc.canApplyPreview)
        XCTAssertTrue(doc.previewBodies.first?.scene.solid === preview.scene.solid)
        await doc.changeAndApply { $0[.coilPitch] = "spacing" }
        let feature = try XCTUnwrap(doc.selectedRecord), body = try doc.firstBody()
        doc.editFeature(feature.id)
        XCTAssertEqual(doc.command?[.coilPitch], "spacing"); XCTAssertEqual(doc.command?.coilHand, .left)
        doc.cancelCommand()
        try await history.reopen(doc.part.package)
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

extension HelicalCoilTests {
    func testCoilTubeHasOpenEndsAndAnAnnularSectionNormalToThePath() async throws {
        let service = geometry, id = CADID()
        var originalKeys: Set<String> = []
        for wall in [nil, 1.0, 0.5] as [Double?] {
            let p = try HelicalCoilParameters(meanDiameter: 40, wireDiameter: 6, pitch: 12, turns: 0.5,
                                              hand: .left, wallThickness: wall)
            let solid = try await service.helicalCoil(p, id: id), mesh = try await service.mesh(for: solid)
            let keys = Set(mesh.faceReferences.values)
            XCTAssertEqual(mesh.planarFaceKeys.count, 2)
            guard let wall else {
                XCTAssertEqual(keys.count, 3)
                originalKeys = keys
                continue
            }
            XCTAssertTrue(originalKeys.isSubset(of: keys)); XCTAssertEqual(keys.count, 4)
            let rims = mesh.circularEdges.map(\.radius).sorted()
            XCTAssertEqual(rims.count, 4)
            for (actual, expected) in zip(rims, [3 - wall, 3 - wall, 3, 3]) { XCTAssertEqual(actual, expected, accuracy: 1e-6) }
            let area = Double.pi * wall * (6 - wall), props = try await service.properties(of: solid)
            assertSolid(props, volume: area * p.wireLength, volumeAccuracy: 1e-4)
            let middle = SIMD3(0.0, -20, 3), axis = simd_normalize(SIMD3(-20.0, 0, 6 / Double.pi))
            let section = try await service.section(of: solid, origin: middle, normal: axis)
            let cut = try XCTUnwrap(section)
            XCTAssertEqual(cut.area, area, accuracy: 1e-4)
            XCTAssertLessThan(simd_distance(cut.centroid, middle), 1e-4)
        }
    }

    func testCoilWireFormatDistinguishesSolidFromInvalidTubeWalls() throws {
        let wire = try HelicalCoilParameters(meanDiameter: 18, wireDiameter: 4, pitch: 6, turns: 5)
        let bytes = try JSONEncoder().encode(wire)
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        XCTAssertNil(fields["wallThickness"])
        for invalid in [NSNull(), 0, -1, 0.009, 1.991, 2.1] as [Any] {
            fields["wallThickness"] = invalid
            let data = try JSONSerialization.data(withJSONObject: fields)
            XCTAssertThrowsError(try JSONDecoder().decode(HelicalCoilParameters.self, from: data))
        }
        for wall in [0.01, 1.99] {
            fields["wallThickness"] = wall
            let data = try JSONSerialization.data(withJSONObject: fields)
            let p = try JSONDecoder().decode(HelicalCoilParameters.self, from: data)
            XCTAssertEqual(try XCTUnwrap(p.tubeInnerDiameter), 4 - 2 * wall, accuracy: 1e-12)
            XCTAssertEqual(wire.outerDiameter, p.outerDiameter); XCTAssertEqual(wire.innerDiameter, p.innerDiameter)
        }
    }

    func testSwitchingToWireRemovesOnlyTheWallBinding() throws {
        let values: [String: ParameterValue] = ["gauge": .init(kind: .length, value: 0.5),
                                                 "span": .init(kind: .length, value: 26)]
        var draft = ModelCommand(kind: .helicalCoil, amount: "").usingParameters(values)
        draft.loadHelicalCoil(nil, unit: .mm)
        draft[.coilDiameter] = "span"
        draft.setCoilHollow(true, unit: .mm)
        draft[.coilWall] = "gauge"
        let feature = try draft.feature(unit: .mm)
        guard case .helicalCoil(let p) = feature.parameters else { return XCTFail("Expected a coil.") }
        XCTAssertEqual(p.tubeInnerDiameter, 2)
        XCTAssertEqual(Set(feature.expressions.map(\.field)), [.coilWall, .coilDiameter])
        var edited = ModelCommand(id: feature.id, kind: .helicalCoil, amount: "")
        edited.loadHelicalCoil(p, unit: .inch)
        edited = edited.usingParameters(values, expressions: feature.expressions)
        XCTAssertTrue(edited.coilHollow); XCTAssertEqual(edited[.coilWall], "gauge")
        edited.setCoilHollow(false, unit: .inch)
        let wire = try edited.feature(unit: .inch)
        XCTAssertEqual(wire.expressions.map(\.field), [.coilDiameter])
        XCTAssertFalse(InlineSolidDimension.fields(of: wire.parameters).contains { $0.0 == .coilWall })
        guard case .helicalCoil(let round) = wire.parameters else { return XCTFail("Expected a coil.") }
        XCTAssertNil(round.wallThickness); XCTAssertEqual(round.meanDiameter, 26)
    }
}
