import AppKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ConstructionReferenceRepairTests: XCTestCase {
    @MainActor func testMidplaneRepairProvesBothReplacementFacesAndPreservesTheDownstreamBody() async throws {
        let fixture = try await midplaneFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let original = try XCTUnwrap(document.part.sketches[fixture.sketch.id])
        await suppress(fixture.second, in: document)
        await suppress(fixture.first, in: document)
        let blocked = document.part.package.manifest
        XCTAssertEqual(document.part.states[fixture.sketch.id]?.title, "Blocked")
        XCTAssertEqual(document.part.states[fixture.extrusion.id]?.title, "Blocked")
        XCTAssertNil(document.part.active[fixture.output.bodyId])

        document.selectFeature(fixture.sketch.id)
        document.replaceSketchMidplane()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canPreviewConstructionRepair)
        try await chooseMidplaneFace(fixture.replacements[0], slot: .first, in: document)
        XCTAssertFalse(document.canPreviewConstructionRepair, "Both faces must resolve before preview.")
        try await chooseMidplaneFace(fixture.replacements[1], slot: .second, in: document)
        XCTAssertTrue(document.canPreviewConstructionRepair, document.error ?? "")
        XCTAssertFalse(document.canApplyConstructionRepair)
        let pickingCamera = document.camera

        document.previewConstructionRepair()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyConstructionRepair, document.error ?? "")
        XCTAssertTrue(document.hasConstructionRepairPreview)
        XCTAssertEqual(document.part.package.manifest, blocked)
        XCTAssertEqual(document.part.states[fixture.extrusion.id]?.title, "Blocked")
        try assertMidplane(fixture, in: document.displayPart, original: original)
        try await waitUntil { document.viewportReferenceRepairOverlay?.original.isEmpty == false }
        let overlay = try XCTUnwrap(document.viewportReferenceRepairOverlay)
        for (paths, heights) in [(overlay.original, [4.0, 10.0]), (overlay.replacement, [8.0, 18.0])] {
            for height in heights {
                XCTAssertTrue(paths.contains { path in path.count >= 3 && path.allSatisfy { abs($0.z - height) < 1e-7 } },
                              "The comparison should include the support at Z \(height).")
            }
        }
        try await captureIfRequested(document, overlay: overlay)

        document.showConstructionRepairInputs()
        XCTAssertFalse(document.hasConstructionRepairPreview)
        XCTAssertEqual(document.camera, pickingCamera)
        document.setMidplaneFace(nil, for: .second)
        XCTAssertFalse(document.canApplyConstructionRepair)
        try await chooseMidplaneFace(fixture.replacements[1], slot: .second, in: document)
        XCTAssertFalse(document.canApplyConstructionRepair, "Re-selecting an earlier face requires a fresh preview.")
        document.applyConstructionRepair()
        XCTAssertEqual(document.part.package.manifest, blocked)

        document.previewConstructionRepair()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyConstructionRepair, document.error ?? "")
        document.applyConstructionRepair()
        XCTAssertNil(document.error)
        XCTAssertFalse(document.hasConstructionRepairPreview)
        XCTAssertEqual(document.part.package.manifest.revision, blocked.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), blocked.features.map(\.id))
        try assertMidplane(fixture, in: document.part, original: original)

        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, blocked.features)
        XCTAssertEqual(document.part.states[fixture.extrusion.id]?.title, "Blocked")
        document.redo()
        try assertMidplane(fixture, in: document.part, original: original)
        let reopened = try await saveAndReopenDocument(document, named: "Repaired Midplane.maccad").document
        defer { reopened.cancelOperations() }
        try assertMidplane(fixture, in: reopened.part, original: original)
    }

    @MainActor func testAngledRepairKeepsTheNamedAngleSignedOffsetAndStraightHinge() async throws {
        let fixture = try await angledFixture()
        let sketch = fixture.sketch, tab = fixture.extrusion, output = fixture.output
        let source = fixture.source, spare = fixture.replacement
        let angle = fixture.angle, offset = fixture.offset
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let original = try XCTUnwrap(document.part.sketches[sketch.id])
        let originalRecord = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == sketch.id })
        await suppress(fixture.first, in: document)
        let blocked = document.part.package.manifest
        let camera = document.camera
        XCTAssertEqual(document.part.states[tab.id]?.title, "Blocked")

        func chooseReplacement() async {
            document.selectFeature(sketch.id)
            document.editAngledPlane()
            await document.waitUntilIdle()
            document.setAngledPlaneBody(spare.body)
            document.setAngledPlaneFace(spare.face)
            await document.waitUntilIdle()
            XCTAssertFalse(document.canPreviewConstructionRepair, "The replacement face does not determine the hinge.")
            document.setAngledPlaneEdge(spare.edge)
            await document.waitUntilIdle()
            XCTAssertTrue(document.canPreviewConstructionRepair, document.error ?? "")
            document.previewConstructionRepair()
            await document.waitUntilIdle()
            XCTAssertTrue(document.canApplyConstructionRepair, document.error ?? "")
        }
        func assertTab(in part: PartEvaluation) throws {
            assertValid(part, sketch.id, tab.id)
            let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == sketch.id })
            XCTAssertEqual(record.sketchPlaneInputs, spare.inputs)
            XCTAssertEqual(record.expressions, originalRecord.expressions)
            guard case .sketch(let parameters) = record.parameters else { return XCTFail("Repair must preserve the sketch.") }
            XCTAssertEqual(try XCTUnwrap(parameters.planeAngle), angle, accuracy: 1e-9)
            XCTAssertEqual(parameters.planeOffset, offset)
            let repaired = try XCTUnwrap(part.sketches[sketch.id])
            let expected = try spare.hinge.frame(angle: angle)
            assertDistance(repaired.supportFrame.origin, expected.origin, accuracy: 1e-8)
            assertDistance(repaired.supportFrame.normal, expected.normal, accuracy: 1e-8)
            assertDistance(repaired.supportFrame.xDirection, expected.xDirection, accuracy: 1e-8)
            assertDistance(repaired.frame.origin, expected.origin + offset * expected.normal, accuracy: 1e-8)
            XCTAssertEqual(repaired.solution.sketch.entities, original.solution.sketch.entities)
            XCTAssertEqual(repaired.solution.sketch.constraints, original.solution.sketch.constraints)
            XCTAssertEqual(part.active[output.bodyId], output)
            let solid = try XCTUnwrap(part.versions[output])
            XCTAssertEqual(solid.scene.properties.volume, 48, accuracy: 1e-7)
        }

        await chooseReplacement()
        XCTAssertEqual(document.part.package.manifest, blocked)
        try assertTab(in: document.displayPart)
        try await waitUntil { document.viewportReferenceRepairOverlay?.original.isEmpty == false }
        let guides = try XCTUnwrap(document.viewportReferenceRepairOverlay)
        for (paths, hinge) in [(guides.original, source.hinge), (guides.replacement, spare.hinge)] {
            XCTAssertTrue(paths.contains { path in path.contains { simd_distance($0, hinge.start) < 1e-7 }
                && path.contains { simd_distance($0, hinge.end) < 1e-7 } }, "The guide should trace the original straight hinge.")
        }
        document.cancelEditing()
        XCTAssertEqual(document.part.package.manifest, blocked)
        XCTAssertEqual(document.camera, camera)
        XCTAssertFalse(document.canApplyConstructionRepair)
        XCTAssertNil(document.viewportReferenceRepairOverlay)

        await chooseReplacement()
        document.applyConstructionRepair()
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.revision, blocked.revision + 1)
        try assertTab(in: document.part)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, blocked.features)
        XCTAssertEqual(document.part.states[tab.id]?.title, "Blocked")
        document.redo()
        try assertTab(in: document.part)
        let reopened = try await saveAndReopenDocument(document, named: "Repaired Hinge.maccad").document
        defer { reopened.cancelOperations() }
        try assertTab(in: reopened.part)
    }

    @MainActor func testConstructionRepairWithholdsApplyWhenTheRebuiltJoinFails() async throws {
        let fixture = try await midplaneFixture(join: true)
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        assertValid(document.part, fixture.sketch.id, fixture.extrusion.id)
        await suppress(fixture.second, in: document)
        let blocked = document.part.package.manifest
        document.selectFeature(fixture.sketch.id)
        document.replaceSketchMidplane()
        await document.waitUntilIdle()
        try await chooseMidplaneFace(fixture.replacements[1], slot: .second, in: document)
        XCTAssertTrue(document.canPreviewConstructionRepair, document.error ?? "The proposed support pair should form a plane.")
        document.previewConstructionRepair()
        await document.waitUntilIdle()
        XCTAssertFalse(document.hasConstructionRepairPreview)
        XCTAssertFalse(document.canApplyConstructionRepair)
        XCTAssertTrue(document.error?.contains(fixture.extrusion.name) == true, document.error ?? "Expected a downstream join error.")
        document.applyConstructionRepair()
        XCTAssertEqual(document.part.package.manifest, blocked)
        XCTAssertEqual(document.part.states[fixture.extrusion.id]?.title, "Blocked")
    }

    @MainActor func testMCPMidplaneRepairUsesOrderedSupportsAndRequiresTheCurrentNativeProof() async throws {
        let fixture = try await midplaneFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let original = try XCTUnwrap(document.part.sketches[fixture.sketch.id])
        await suppress(fixture.second, in: document)
        await suppress(fixture.first, in: document)
        let blocked = document.part.package.manifest

        try document.openMCPReferenceRepair(featureID: fixture.sketch.id, at: blocked.revision, edgeSlot: nil)
        let opened = try document.mcpReferenceRepairStatus()
        XCTAssertEqual(opened["kind"] as? String, "midplane")
        let id = try uuid("repairId", in: opened)
        XCTAssertEqual(try orderedChoices(in: opened), [nil, nil])
        XCTAssertNil(opened["proofId"])
        XCTAssertThrowsError(try document.previewMCPReferenceRepair(id: id))
        let choices = try fixture.replacements.map { try choiceID(for: $0, in: opened) }

        try document.selectMCPReferenceRepair(id: id, choices: Array(choices.reversed()))
        await document.waitUntilIdle()
        let reversed = try document.mcpReferenceRepairStatus(id: id)
        XCTAssertEqual(reversed["status"] as? String, "open", document.error ?? "")
        XCTAssertEqual(try orderedChoices(in: reversed), choices.reversed().map(Optional.some))
        XCTAssertNil(reversed["proofId"])

        try document.selectMCPReferenceRepair(id: id, choices: choices)
        await document.waitUntilIdle()
        try document.previewMCPReferenceRepair(id: id)
        await document.waitUntilIdle()
        let ready = try document.mcpReferenceRepairStatus(id: id)
        XCTAssertEqual(ready["status"] as? String, "ready", document.error ?? "")
        XCTAssertEqual(try orderedChoices(in: ready), choices.map(Optional.some))
        let obsolete = try uuid("proofId", in: ready)
        XCTAssertTrue(document.canApplyConstructionRepair)
        XCTAssertEqual(document.part.package.manifest, blocked)
        try assertMidplane(fixture, in: document.displayPart, original: original)
        try await waitUntil { document.viewportReferenceRepairOverlay?.original.isEmpty == false }
        let overlay = try XCTUnwrap(document.viewportReferenceRepairOverlay)
        XCTAssertFalse(overlay.replacement.isEmpty)
        try await captureIfRequested(document, overlay: overlay, environmentKey: "MACCAD_MCP_CONSTRUCTION_REPAIR_SCREENSHOT")

        try document.selectMCPReferenceRepair(id: id, choices: choices)
        await document.waitUntilIdle()
        XCTAssertFalse(document.hasConstructionRepairPreview)
        XCTAssertNil(try document.mcpReferenceRepairStatus(id: id)["proofId"])
        XCTAssertThrowsError(try document.applyMCPReferenceRepair(id: id, proof: obsolete))
        try document.previewMCPReferenceRepair(id: id)
        await document.waitUntilIdle()
        let proof = try uuid("proofId", in: document.mcpReferenceRepairStatus(id: id))
        XCTAssertNotEqual(proof, obsolete)
        XCTAssertThrowsError(try document.applyMCPReferenceRepair(id: id, proof: obsolete))
        XCTAssertEqual(document.part.package.manifest, blocked)

        try document.applyMCPReferenceRepair(id: id, proof: proof)
        XCTAssertEqual(try document.mcpReferenceRepairStatus()["status"] as? String, "closed")
        XCTAssertEqual(document.part.package.manifest.revision, blocked.revision + 1)
        try assertMidplane(fixture, in: document.part, original: original)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, blocked.features)
        XCTAssertEqual(document.part.states[fixture.extrusion.id]?.title, "Blocked")
        document.redo()
        try assertMidplane(fixture, in: document.part, original: original)
    }

    @MainActor func testMCPAngledRepairDiscoversHingesForTheCurrentFaceAndCanCancelTheNativePreview() async throws {
        let fixture = try await angledFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        await suppress(fixture.first, in: document)
        let blocked = document.part.package.manifest
        let camera = document.camera, spare = fixture.replacement
        let body = try XCTUnwrap(document.part.versions[spare.body])
        let side = try await body.planarFace(normal: SIMD3(0, -1, 0), geometry: geometry)

        try document.openMCPReferenceRepair(featureID: fixture.sketch.id, at: blocked.revision, edgeSlot: nil)
        let opened = try document.mcpReferenceRepairStatus()
        XCTAssertEqual(opened["kind"] as? String, "angled")
        XCTAssertEqual(try orderedChoices(in: opened), [nil, nil])
        let id = try uuid("repairId", in: opened)
        let face = try choiceID(for: .face(spare.body, spare.face), in: opened)
        let sideFace = try choiceID(for: .face(spare.body, side), in: opened)

        try document.selectMCPReferenceRepair(id: id, choices: [face])
        await document.waitUntilIdle()
        let topChoices = try document.mcpReferenceRepairStatus(id: id)
        XCTAssertEqual(try orderedChoices(in: topChoices), [face, nil])
        XCTAssertThrowsError(try document.previewMCPReferenceRepair(id: id))
        let topHinge = try choiceID(for: .edge(spare.body, spare.edge), in: topChoices, face: face)

        // This edge belongs to both faces. Its choice ID must still be bound to the face it was discovered on.
        try document.selectMCPReferenceRepair(id: id, choices: [sideFace])
        await document.waitUntilIdle()
        let sideChoices = try document.mcpReferenceRepairStatus(id: id)
        let sideHinge = try choiceID(for: .edge(spare.body, spare.edge), in: sideChoices, face: sideFace)
        XCTAssertNotEqual(topHinge, sideHinge)
        XCTAssertThrowsError(try document.selectMCPReferenceRepair(id: id, choices: [sideFace, topHinge]))
        XCTAssertEqual(try orderedChoices(in: document.mcpReferenceRepairStatus(id: id)), [sideFace, nil])
        XCTAssertNil(try document.mcpReferenceRepairStatus(id: id)["proofId"])

        try document.selectMCPReferenceRepair(id: id, choices: [face])
        await document.waitUntilIdle()
        let discovered = try document.mcpReferenceRepairStatus(id: id)
        let currentHinge = try choiceID(for: .edge(spare.body, spare.edge), in: discovered, face: face)
        XCTAssertEqual(currentHinge, topHinge)
        try document.selectMCPReferenceRepair(id: id, choices: [face, currentHinge])
        await document.waitUntilIdle()
        try document.previewMCPReferenceRepair(id: id)
        await document.waitUntilIdle()
        let ready = try document.mcpReferenceRepairStatus(id: id)
        XCTAssertEqual(ready["status"] as? String, "ready", document.error ?? "")
        XCTAssertEqual(try orderedChoices(in: ready), [face, currentHinge])
        let proof = try uuid("proofId", in: ready)
        XCTAssertTrue(document.canApplyConstructionRepair)
        XCTAssertEqual(document.part.package.manifest, blocked)
        assertValid(document.displayPart, fixture.sketch.id, fixture.extrusion.id)
        let proposed = try XCTUnwrap(document.displayPart.sketches[fixture.sketch.id])
        let expected = try spare.hinge.frame(angle: fixture.angle)
        assertDistance(proposed.frame.origin, expected.origin + fixture.offset * expected.normal, accuracy: 1e-8)
        let previewBody = try XCTUnwrap(document.displayPart.versions[fixture.output])
        XCTAssertEqual(previewBody.scene.properties.volume, 48, accuracy: 1e-7)
        let guide = try XCTUnwrap(document.viewportReferenceRepairOverlay)
        XCTAssertTrue(guide.replacement.contains { path in
            path.contains { simd_distance($0, spare.hinge.start) < 1e-7 }
                && path.contains { simd_distance($0, spare.hinge.end) < 1e-7 }
        })

        try document.cancelMCPReferenceRepair(id: id)
        XCTAssertEqual(try document.mcpReferenceRepairStatus()["status"] as? String, "closed")
        XCTAssertThrowsError(try document.applyMCPReferenceRepair(id: id, proof: proof))
        XCTAssertEqual(document.part.package.manifest, blocked)
        XCTAssertEqual(document.camera, camera)
        XCTAssertNil(document.viewportReferenceRepairOverlay)
    }

    private func orderedChoices(in status: MCPServer.Object) throws -> [Int?] {
        try XCTUnwrap(status["choiceIds"] as? [Any]).map { $0 as? Int }
    }

    private func uuid(_ key: String, in status: MCPServer.Object) throws -> UUID {
        try XCTUnwrap((status[key] as? String).flatMap(UUID.init(uuidString:)))
    }

    private func choiceID(for input: FeatureInput, in status: MCPServer.Object, face: Int? = nil) throws -> Int {
        let body: BodyVersion, key: String, kind: String
        switch input {
        case .face(let version, let reference): (body, key, kind) = (version, reference, "face")
        case .edge(let version, let reference): (body, key, kind) = (version, reference, "edge")
        default: throw SketchError.invalid("Construction test fixture requires a face or edge.")
        }
        let choices = try XCTUnwrap(status["choices"] as? [MCPServer.Object])
        let choice = try XCTUnwrap(choices.first {
            $0["bodyID"] as? String == body.bodyId.description && $0["featureID"] as? String == body.featureId.description
                && $0["kind"] as? String == kind && $0["reference"] as? String == key && $0["faceChoiceId"] as? Int == face
        }, "Expected the exact \(kind) reference in this ticket.")
        return try XCTUnwrap(choice["id"] as? Int)
    }

    private struct MidplaneFixture {
        let history: PartHistory
        let first: Feature
        let second: Feature
        let sketch: Feature
        let extrusion: Feature
        let output: BodyVersion
        let replacements: [FeatureInput]
    }

    @MainActor private func midplaneFixture(join: Bool = false) async throws -> MidplaneFixture {
        let history = makeHistory()
        let left = Point2(-14, 0), right = Point2(13, 0), stockSize = Point2(11, 12)
        let (_, first) = try await makeStock(in: history, size: stockSize, origin: left, thickness: 4)
        let (_, second) = try await makeStock(in: history, size: stockSize, origin: right, thickness: 10)
        let (_, spareFirst) = try await makeStock(in: history, size: stockSize, origin: left, thickness: 8)
        let (_, spareSecond) = try await makeStock(in: history, size: stockSize, origin: right, thickness: 18)
        let targets: [FeatureInput]
        if join {
            let (_, target) = try await makeStock(in: history, size: Point2(12, 11), thickness: 7)
            targets = [.target(try bodyFor(target.id, in: history).version)]
        } else { targets = [] }
        func top(of feature: Feature) async throws -> FeatureInput {
            let body = try bodyFor(feature.id, in: history)
            let key = try await body.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
            return .face(body.version, key)
        }
        let profile = try SketchDraft.rectangle(Point2(2, 3), Point2(10, 9), dimensioned: true)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy).offsetAlongNormal(by: 7), draft: profile, planeOffset: -1.25)),
                             inputs: try await [top(of: first), top(of: second)], name: "Bridge Outline")
        let extrusion = Feature.extrude(sketch.id, distance: 3, mode: join ? .join : .newBody, extraInputs: targets,
                                        name: join ? "Join Bridge to Target" : "Bridge")
        try await append([sketch, extrusion], to: history)
        let output = try bodyFor(extrusion.id, in: history).version
        return MidplaneFixture(history: history, first: first, second: second, sketch: sketch, extrusion: extrusion, output: output,
                               replacements: try await [top(of: spareFirst), top(of: spareSecond)])
    }

    @MainActor private func chooseMidplaneFace(_ input: FeatureInput, slot: MidplaneDraft.Slot, in document: SceneDocument) async throws {
        guard case .face(let body, let key) = input else { return XCTFail("Expected a planar face.") }
        document.setMidplaneBody(body, for: slot)
        await document.waitUntilIdle()
        document.setMidplaneFace(key, for: slot)
        await document.waitUntilIdle()
    }

    @MainActor private func suppress(_ feature: Feature, in document: SceneDocument) async {
        document.selectFeature(feature.id)
        document.toggleSuppressed()
        await document.waitUntilIdle()
        if document.confirmation != nil { document.keepChange() }
        XCTAssertEqual(document.part.states[feature.id], .suppressed)
    }

    private func assertMidplane(_ fixture: MidplaneFixture, in part: PartEvaluation, original: EvaluatedSketch) throws {
        assertValid(part, fixture.sketch.id, fixture.extrusion.id)
        let record = try XCTUnwrap(part.package.manifest.features.first { $0.id == fixture.sketch.id })
        XCTAssertEqual(record.sketchPlaneInputs, fixture.replacements)
        guard case .sketch(let parameters) = record.parameters else { return XCTFail("Repair must preserve the sketch.") }
        XCTAssertEqual(parameters.planeOffset, -1.25)
        let repaired = try XCTUnwrap(part.sketches[fixture.sketch.id])
        XCTAssertEqual(repaired.supportFrame.origin.z, 13, accuracy: 1e-8)
        XCTAssertEqual(repaired.frame.origin.z, 11.75, accuracy: 1e-8)
        XCTAssertEqual(repaired.solution.sketch.entities, original.solution.sketch.entities)
        XCTAssertEqual(repaired.solution.sketch.constraints, original.solution.sketch.constraints)
        XCTAssertEqual(part.active[fixture.output.bodyId], fixture.output)
        let body = try XCTUnwrap(part.versions[fixture.output])
        XCTAssertEqual(body.scene.properties.minimum.z, 11.75, accuracy: 1e-8)
        XCTAssertEqual(body.scene.properties.maximum.z, 14.75, accuracy: 1e-8)
        XCTAssertEqual(body.scene.properties.volume, 144, accuracy: 1e-7)
    }

    private struct CapHinge {
        let body: BodyVersion
        let face: String
        let edge: String
        let hinge: SketchHinge
        var inputs: [FeatureInput] { [.face(body, face), .edge(body, edge)] }
    }

    private struct AngledFixture {
        let history: PartHistory
        let first: Feature
        let source: CapHinge
        let replacement: CapHinge
        let sketch: Feature
        let extrusion: Feature
        let output: BodyVersion
        let angle: Double
        let offset: Double
    }

    @MainActor private func angledFixture() async throws -> AngledFixture {
        let history = makeHistory()
        let angle = Double.pi / 6, offset = -1.5
        try await setParameters([.init(name: "tab_angle", kind: .angle, formula: try ParameterFormula("30 deg", unit: .mm))], in: history)
        let (_, first) = try await makeStock(in: history, size: Point2(14, 9), origin: Point2(-20, 0), thickness: 6)
        let (_, second) = try await makeStock(in: history, size: Point2(20, 12), origin: Point2(1, 0), thickness: 14)
        let source = try await capHinge(of: first, height: 6, in: history)
        let replacement = try await capHinge(of: second, height: 14, in: history)
        let profile = try SketchDraft.rectangle(Point2(2, 1), Point2(8, 5), dimensioned: true)
        let expression = FeatureExpression(field: .planeAngle, formula: try ParameterFormula("tab_angle", unit: .mm))
        let sketch = Feature(.sketch(.init(frame: try source.hinge.frame(angle: 0), draft: profile, planeOffset: offset,
                                          planeAngle: angle)), inputs: source.inputs, name: "Angled Tab Outline", expressions: [expression])
        let extrusion = Feature.extrude(sketch.id, distance: 2, name: "Angled Tab")
        try await append([sketch, extrusion], to: history)
        let output = try bodyFor(extrusion.id, in: history).version
        return .init(history: history, first: first, source: source, replacement: replacement, sketch: sketch,
                     extrusion: extrusion, output: output, angle: angle, offset: offset)
    }

    @MainActor private func capHinge(of feature: Feature, height: Double, in history: PartHistory) async throws -> CapHinge {
        let body = try bodyFor(feature.id, in: history)
        let face = try await body.planarFace(normal: SIMD3(0, 0, 1), offset: height, geometry: geometry)
        let edge = try body.edgeKey { $0.count == 2 && $0.allSatisfy { abs($0.y) < 1e-8 && abs($0.z - height) < 1e-8 } }
        return CapHinge(body: body.version, face: face, edge: edge,
                        hinge: try await geometry.faceHinge(face: face, edge: edge, on: body.scene.solid))
    }

    @MainActor private func captureIfRequested(_ document: SceneDocument, overlay: ViewportReferenceRepairOverlay,
                                               environmentKey: String = "MACCAD_CONSTRUCTION_REPAIR_SCREENSHOT") async throws {
        guard let path = ProcessInfo.processInfo.environment[environmentKey] else { return }
        document.fitConstructionRepairReferences()
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(document.visibleGeometry.map(\.scene.mesh))
        renderer.setReferenceRepairOverlay(overlay, light: false)
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 1100, height: 680, camera: document.camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        let data = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
