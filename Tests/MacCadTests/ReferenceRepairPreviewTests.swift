import AppKit
import SwiftUI
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ReferenceRepairPreviewTests: XCTestCase {
    @MainActor func testFaceRepairProvesDownstreamSolidBeforeOneUndoableApply() async throws {
        let fixture = try await faceFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let originalBody = try bodyFor(fixture.result.id, in: document.part)
        let originalSketch = try XCTUnwrap(document.part.sketches[fixture.sketch.id])
        let face = try await fixture.spare.topFace(at: 14, geometry: geometry)
        let underside = try await fixture.spare.planarFace(normal: SIMD3(0, 0, -1), offset: 0, geometry: geometry)
        await suppress(fixture.original, in: document)
        let blocked = document.part.package.manifest
        XCTAssertEqual(document.part.states[fixture.sketch.id]?.title, "Blocked")
        XCTAssertEqual(document.part.states[fixture.result.id]?.title, "Blocked")

        document.selectFeature(fixture.sketch.id)
        document.replaceSelectedFace()
        document.selectReplacementSupport(.body(fixture.spare.version))
        document.selectReplacementFace(face.key)
        await document.waitUntilIdle()
        let guides = try XCTUnwrap(document.viewportReferenceRepairOverlay)
        let originalOutline = try XCTUnwrap(guides.original.first)
        let replacementOutline = try XCTUnwrap(guides.replacement.first)
        XCTAssertGreaterThanOrEqual(originalOutline.count, 4)
        XCTAssertGreaterThanOrEqual(replacementOutline.count, 4)
        XCTAssertTrue(originalOutline.allSatisfy { abs($0.z - 5) < 1e-7 })
        XCTAssertTrue(replacementOutline.allSatisfy { abs($0.z - 14) < 1e-7 })
        XCTAssertFalse(document.canApplyFaceRepair)
        try await captureIfRequested(document, overlay: guides)

        document.previewFaceRepair()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyFaceRepair, document.error ?? "The replacement cap should rebuild the part.")
        XCTAssertEqual(document.part.package.manifest, blocked)
        assertValid(document.displayPart, fixture.sketch.id, fixture.result.id)
        try assertRaisedPart(document.displayPart, body: originalBody)

        document.showFaceRepairInputs()
        document.selectReplacementFace(underside)
        XCTAssertFalse(document.canApplyFaceRepair, "Changing the face must retire its native proof immediately.")
        document.selectReplacementFace(face.key)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyFaceRepair, "Returning to an earlier choice requires a current proof.")
        document.cancelFaceRepair()
        XCTAssertEqual(document.part.package.manifest, blocked)

        document.selectFeature(fixture.sketch.id)
        document.replaceSelectedFace()
        document.selectReplacementSupport(.body(fixture.spare.version))
        document.selectReplacementFace(face.key)
        await document.waitUntilIdle()
        document.previewFaceRepair()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyFaceRepair, document.error ?? "")
        try await document.saveAndAssert(to: temporaryFolder().appendingPathComponent("Repair Copy.maccad"), asCopy: true)
        XCTAssertTrue(document.canApplyFaceRepair)
        document.applyFaceRepair()
        XCTAssertNil(document.faceRepair); XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.revision, blocked.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), blocked.features.map(\.id))
        try assertRaisedPart(document.part, body: originalBody)
        let repaired = try XCTUnwrap(document.part.package.manifest.features.first { $0.id == fixture.sketch.id })
        XCTAssertEqual(repaired.inputs, [.face(fixture.spare.version, face.key)])
        let solved = try XCTUnwrap(document.part.sketches[fixture.sketch.id])
        XCTAssertEqual(solved.solution.sketch.entities, originalSketch.solution.sketch.entities)
        XCTAssertEqual(solved.solution.sketch.constraints, originalSketch.solution.sketch.constraints)

        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, blocked.features)
        XCTAssertNil(document.part.active[originalBody.id])
        XCTAssertEqual(document.part.states[fixture.result.id]?.title, "Blocked")
        document.redo()
        try assertRaisedPart(document.part, body: originalBody)
        let reopened = try await saveAndReopenDocument(document, named: "Repaired Support.maccad").document
        defer { reopened.cancelOperations() }
        try assertRaisedPart(reopened.part, body: originalBody)
        XCTAssertEqual(reopened.part.sketches[fixture.sketch.id]?.solution.sketch.constraints, originalSketch.solution.sketch.constraints)
        let saved = reopened.part.package.manifest
        reopened.selectFeature(fixture.sketch.id)
        reopened.replaceSelectedFace()
        reopened.selectReplacementSupport(.body(fixture.spare.version))
        reopened.selectReplacementFace(face.key)
        await reopened.waitUntilIdle()
        reopened.previewFaceRepair()
        XCTAssertFalse(reopened.canApplyFaceRepair); XCTAssertEqual(reopened.part.package.manifest, saved)
    }

    @MainActor func testFaceRepairWithholdsApplyWhenReplacementBreaksDownstreamJoin() async throws {
        let fixture = try await faceFixture(join: true)
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        assertValid(document.part, fixture.sketch.id, fixture.result.id)
        await suppress(fixture.original, in: document)
        let blocked = document.part.package.manifest
        let face = try await fixture.spare.topFace(at: 14, geometry: geometry)
        document.editFeature(fixture.sketch.id)
        document.selectReplacementSupport(.body(fixture.spare.version))
        document.selectReplacementFace(face.key)
        await document.waitUntilIdle()
        XCTAssertNotNil(document.faceRepair?.frame)
        document.previewFaceRepair()
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyFaceRepair); XCTAssertNotNil(document.error)
        XCTAssertEqual(document.part.package.manifest, blocked)
        document.applyFaceRepair()
        XCTAssertEqual(document.part.package.manifest, blocked)
        XCTAssertEqual(document.part.states[fixture.result.id]?.title, "Blocked")
    }

    @MainActor func testMCPRepairUsesTheNativePreviewAndRetiresAClosedEditor() async throws {
        let fixture = try await faceFixture()
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        let body = try bodyFor(fixture.result.id, in: document.part)
        let face = try await fixture.spare.topFace(at: 14, geometry: geometry)
        await suppress(fixture.original, in: document)
        let baseline = document.part.package.manifest
        try document.openMCPReferenceRepair(featureID: fixture.sketch.id, at: baseline.revision, edgeSlot: nil)
        let opened = try document.mcpReferenceRepairStatus()
        let id = try XCTUnwrap((opened["repairId"] as? String).flatMap(UUID.init(uuidString:)))
        let choices = try XCTUnwrap(opened["choices"] as? [MCPServer.Object])
        let cap = try XCTUnwrap(choices.first { $0["reference"] as? String == face.key && $0["bodyID"] as? String == fixture.spare.id.description })
        try document.selectMCPReferenceRepair(id: id, choice: XCTUnwrap(cap["id"] as? Int))
        await document.waitUntilIdle()
        try document.previewMCPReferenceRepair(id: id)
        await document.waitUntilIdle()
        let status = try document.mcpReferenceRepairStatus(id: id)
        XCTAssertEqual(status["status"] as? String, "ready", document.error ?? "")
        let proof = try XCTUnwrap((status["proofId"] as? String).flatMap(UUID.init(uuidString:)))
        XCTAssertTrue(document.canApplyFaceRepair)
        try assertRaisedPart(document.displayPart, body: body)
        try await captureIfRequested(document, overlay: XCTUnwrap(document.viewportReferenceRepairOverlay),
                                     environmentKey: "MACCAD_MCP_REFERENCE_REPAIR_SCREENSHOT")

        document.cancelFaceRepair()
        XCTAssertThrowsError(try document.applyMCPReferenceRepair(id: id, proof: proof))
        XCTAssertEqual(try document.mcpReferenceRepairStatus()["status"] as? String, "closed")
        XCTAssertEqual(document.part.package.manifest, baseline)
    }

    @MainActor func testLostFilletEdgeUsesRecentNativeTraceAndNeverGuessesAfterReopening() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 8)
        let profile = try await add(Feature.sketch(.circle(center: Point2(30, 20), radius: 6)), to: history)
        let cut = try await add(Feature.extrude(profile.id, distance: 6, mode: .cut, extraInputs: [.target(stock.version)]), to: history)
        let pocketed = try bodyFor(cut.id, in: history)
        let floor = try pocketed.edgeKey { $0.count > 4 && $0.allSatisfy { abs($0.z - 6) < 1e-6 } }
        let fillet = try await add(.fillet(0.4), inputs: [.target(pocketed.version), .edge(pocketed.version, floor)], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        await document.editFeatureAndApply(extrusion.id) { $0.amount = "5 mm" }
        XCTAssertNotNil(document.confirmation)
        document.keepChange()
        let blocked = document.part.package.manifest
        XCTAssertEqual(document.part.states[fillet.id]?.title, "Blocked")
        document.editFeature(fillet.id)
        XCTAssertEqual(document.command?.replacingEdgeIndex, 0)
        let original = try XCTUnwrap(document.viewportReferenceRepairOverlay?.original.first)
        XCTAssertGreaterThan(original.count, 4)
        XCTAssertTrue(original.allSatisfy { abs($0.z - 6) < 1e-6 })

        let reduced = try XCTUnwrap(document.part.versions[pocketed.version])
        let replacement = try reduced.edgeKey {
            $0.count == 2 && $0.allSatisfy { abs($0.z - 5) < 1e-6 && abs($0.y) < 1e-6 }
        }
        document.inspectCommandEdge(replacement, generation: document.viewportGeneration)
        let proposed = try XCTUnwrap(document.viewportReferenceRepairOverlay?.replacement.first)
        XCTAssertTrue(proposed.allSatisfy { abs($0.z - 5) < 1e-6 && abs($0.y) < 1e-6 })
        document.selectCommandEdge(replacement, toggling: false)
        await document.previewAndAssert()
        XCTAssertEqual(document.part.package.manifest, blocked)
        document.applyPreview()
        assertValid(document.part, fillet.id)
        XCTAssertEqual(document.part.package.manifest.revision, blocked.revision + 1)
        document.undo()
        XCTAssertEqual(document.part.states[fillet.id]?.title, "Blocked")

        let url = try temporaryFolder().appendingPathComponent("Missing Floor Edge.maccad")
        await document.saveAndAssert(to: url)
        let reopened = try await openDocument(at: url, assertNoError: false)
        defer { reopened.cancelOperations() }
        reopened.editFeature(fillet.id)
        XCTAssertEqual(reopened.command?.replacingEdgeIndex, 0)
        XCTAssertTrue(reopened.viewportReferenceRepairOverlay?.original.isEmpty ?? true)
        reopened.cancelEditing()

        let revision = reopened.part.package.manifest.revision
        try reopened.openMCPReferenceRepair(featureID: fillet.id, at: revision, edgeSlot: 0)
        let ticket = try reopened.mcpReferenceRepairStatus()
        let id = try XCTUnwrap((ticket["repairId"] as? String).flatMap(UUID.init(uuidString:)))
        reopened.selectCommandEdge(replacement, toggling: true)
        XCTAssertNotNil(try reopened.mcpReferenceRepairStatus(id: id)["choiceId"])
        try reopened.previewMCPReferenceRepair(id: id)
        await reopened.waitUntilIdle()
        let proof = try reopened.mcpReferenceRepairStatus(id: id)["proofId"] as? String
        let proofID = try XCTUnwrap(proof.flatMap(UUID.init(uuidString:)))
        reopened.changeCommand { $0.amount = "0.5 mm" }
        XCTAssertThrowsError(try reopened.applyMCPReferenceRepair(id: id, proof: proofID))
        XCTAssertEqual(reopened.part.package.manifest.revision, revision)
    }

    private struct FaceFixture {
        let history: PartHistory
        let original: Feature
        let spare: EvaluatedBody
        let sketch: Feature
        let result: Feature
    }

    @MainActor private func faceFixture(join: Bool = false) async throws -> FaceFixture {
        let (history, original, originalExtrusion) = try await makeStockHistory(size: Point2(20, 14), thickness: 5)
        let (_, spareExtrusion) = try await makeStock(in: history, size: Point2(22, 16), thickness: 14)
        let spare = try bodyFor(spareExtrusion.id, in: history)
        let target: BodyVersion?
        if join {
            let (_, targetExtrusion) = try await makeStock(in: history, size: Point2(18, 12), thickness: 8)
            target = try bodyFor(targetExtrusion.id, in: history).version
        } else { target = nil }
        let top = try await original.topFace(at: 5, geometry: geometry)
        let draft = try SketchDraft.rectangle(Point2(3, 4), Point2(11, 10), dimensioned: true)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy).offsetAlongNormal(by: 5), draft: draft, planeOffset: 2)),
                             inputs: [.face(original.version, top.key)], name: "Mounted Plate Outline")
        let result = Feature.extrude(sketch.id, distance: 3, mode: join ? .join : .newBody,
                                    extraInputs: target.map { [.target($0)] } ?? [], name: "Mounted Plate")
        try await append([sketch, result], to: history)
        return FaceFixture(history: history, original: originalExtrusion, spare: spare, sketch: sketch, result: result)
    }

    @MainActor private func suppress(_ feature: Feature, in document: SceneDocument) async {
        document.selectFeature(feature.id)
        document.toggleSuppressed()
        await document.waitUntilIdle()
        XCTAssertNotNil(document.confirmation)
        document.keepChange()
        XCTAssertEqual(document.part.states[feature.id], .suppressed)
    }

    private func assertRaisedPart(_ evaluation: PartEvaluation, body: EvaluatedBody,
                                  file: StaticString = #filePath, line: UInt = #line) throws {
        let raised = try XCTUnwrap(evaluation.assembledBody(body.version), file: file, line: line)
        XCTAssertEqual(raised.scene.properties.volume, 144, accuracy: 1e-6, file: file, line: line)
        XCTAssertEqual(raised.scene.properties.minimum.z, 16, accuracy: 1e-7, file: file, line: line)
        XCTAssertEqual(raised.scene.properties.maximum.z, 19, accuracy: 1e-7, file: file, line: line)
    }

    @MainActor private func captureIfRequested(_ document: SceneDocument, overlay: ViewportReferenceRepairOverlay,
                                               environmentKey: String = "MACCAD_REFERENCE_REPAIR_SCREENSHOT") async throws {
        guard let path = ProcessInfo.processInfo.environment[environmentKey] else { return }
        let bodies = document.visibleGeometry
        let points = bodies.flatMap { [$0.scene.properties.minimum, $0.scene.properties.maximum] }
            + (overlay.original + overlay.replacement).flatMap { $0 }
        let first = try XCTUnwrap(points.first)
        var camera = document.camera
        camera.fit(minimum: points.reduce(first, simd_min), maximum: points.reduce(first, simd_max))
        let renderer = try ViewportRenderer()
        try renderer.setMeshes(bodies.map(\.scene.mesh))
        renderer.setReferenceRepairOverlay(overlay, light: false)
        let background = StudioSettings.clearColor(nil, light: false, increasedContrast: false, forPNG: true)
        let image = try await renderer.captureViewport(width: 1100, height: 680, camera: camera, framing: nil,
                                                       blueprintSplit: nil, section: nil, clearColor: background, contourWidth: 1)
        try writePNG(image, toPath: path)
    }
}

extension ReferenceRepairPreviewTests {
    @MainActor func testBatchRecoversBothSketchesWithOneSharedPickAndOneUndo() async throws {
        let fixture = try await faceFixture()
        let draft = try SketchDraft.rectangle(Point2(4, 4), Point2(10, 9), dimensioned: true)
        let second = Feature(.sketch(.init(frame: SketchFrame(.xy).offsetAlongNormal(by: 5), draft: draft)),
                             inputs: fixture.sketch.inputs, name: "Baseplate Drill Guide")
        try await append([second], to: fixture.history)
        let document = try await openDocument(copyOf: fixture.history.current.package)
        defer { document.cancelOperations() }
        await suppress(fixture.original, in: document)
        let baseline = document.part.package.manifest
        let server = MacCadMCP(application: Application())
        typealias Object = MacCadMCP.Object
        func invoke(_ action: String, _ data: Object = [:]) throws -> Object {
            var request = data
            request["revision"] = baseline.revision
            return try server.batchReferences(.init(values: request), action: action, in: document, offset: 0, limit: 100)
        }
        let rows = try XCTUnwrap(try invoke("audit")["items"] as? [Object])
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0["sharedCount"] as? Int == 2 && $0["featureIssue"] != nil })
        var request: Object = ["featureID": fixture.sketch.id.description, "input": 0]
        let bodies = try XCTUnwrap(try invoke("targets", request)["items"] as? [Object])
        XCTAssertEqual(bodies.count, 1)
        request["bodyID"] = fixture.spare.id.description
        let ranked = try invoke("targets", request)
        let faces = try XCTUnwrap(ranked["items"] as? [Object])
        let top = try XCTUnwrap(faces.first { ($0["normal"] as? [Double])?.last == 1 })
        XCTAssertEqual(ranked["suggestedOrdinal"] as? Int, top["ordinal"] as? Int)
        XCTAssertGreaterThan(try XCTUnwrap(ranked["confidence"] as? Double), 0.90)
        request["producerID"] = fixture.spare.version.featureId.description
        request["ordinal"] = top["ordinal"]
        request["shared"] = true
        let audit = ReferenceAudit(document.part)
        if let path = ProcessInfo.processInfo.environment["MACCAD_BATCH_REFERENCE_SCREENSHOT"] {
            let panel = ReferenceRepairBatch(document: document, audit: audit, root: .feature(fixture.sketch.id))
            let view = NSHostingView(rootView: panel)
            let window = hostView(view, size: view.fittingSize, styleMask: [.borderless], hidden: true)
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(for: .milliseconds(400))
            try view.capturePNGData().write(to: URL(fileURLWithPath: path))
        }
        XCTAssertThrowsError(try invoke("batch", ["changes": [request, request]]))
        var invalid = request
        invalid["ordinal"] = 9999
        XCTAssertThrowsError(try invoke("batch", ["changes": [invalid]]))
        _ = try invoke("batch", ["changes": [request]])
        try await waitUntil(iterations: 600) { document.modelingPlan?.phase != .preparing }
        let plan = try XCTUnwrap(document.modelingPlan)
        XCTAssertEqual(plan.phase, .ready, plan.issue ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        try document.applyModelingPlan(id: plan.id)
        assertValid(document.part, fixture.sketch.id, fixture.result.id, second.id)
        XCTAssertThrowsError(try invoke("audit"))
        XCTAssertThrowsError(try audit.preview([:], in: document))
        for id in [fixture.sketch.id, second.id] {
            XCTAssertEqual(document.part.feature(id: id)?.inputs.first?.bodyVersion, fixture.spare.version)
        }
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, baseline.features)
    }
}
