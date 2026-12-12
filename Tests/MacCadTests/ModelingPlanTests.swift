import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class ModelingPlanTests: XCTestCase {
    @MainActor func testNativeReviewComparesAndAppliesAllStepsInOneUndo() async throws {
        let document = try makeDocument()
        let plan = try platePlan()
        let sketch = try Feature.rectSketch(.zero, Point2(30, 20), on: .xy, dimensioned: true)
        let extrusion = Feature.extrude(sketch.id, distance: 4)
        try document.beginModelingPlan(plan, revision: 0) { history, progress in
            try await self.accept(sketch, in: history)
            progress(1)
            try await self.accept(extrusion, in: history)
            progress(2)
            return []
        }
        try await waitUntil { document.modelingPlan?.phase == .ready }
        XCTAssertEqual(document.modelingPlan?.completedSteps, 2)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.dirty)
        XCTAssertTrue(document.showsUncommittedGeometry)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 2_400, accuracy: 1e-7)
        document.setReviewView(.current)
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        document.setReviewView(.proposed)
        XCTAssertEqual(document.visibleGeometry.count, 1)
        document.keepChange()
        XCTAssertEqual(document.modelingPlan?.phase, .applied)
        XCTAssertNil(document.confirmation)
        XCTAssertEqual(document.part.package.manifest.revision, 1)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [sketch.id, extrusion.id])
        document.undo()
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [sketch.id, extrusion.id])
        await document.discardRecovery()
    }

    @MainActor func testCancelWhilePreparingDiscardsAnAlreadyAcceptedPrivateStep() async throws {
        let document = try makeDocument()
        var workerCanceled = false
        try document.beginModelingPlan(platePlan(), revision: 0) { history, progress in
            try await self.accept(Feature.rectSketch(.zero, Point2(30, 20), on: .xy), in: history)
            progress(1)
            do { try await Task.sleep(for: .seconds(30)) }
            catch is CancellationError { workerCanceled = true; throw CancellationError() }
            return []
        }
        try await waitUntil { document.modelingPlan?.completedSteps == 1 }
        document.cancelCommand()
        try await waitUntil { workerCanceled }
        XCTAssertEqual(document.modelingPlan?.phase, .canceled)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertNil(document.confirmation)
        XCTAssertTrue(document.canStartFeature)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testSelectionChangeInvalidatesAReadyPlanAndItsApplyToken() async throws {
        let source = makeHistory()
        let (_, extrusion) = try await makeStock(in: source, thickness: 5)
        let sketch = try XCTUnwrap(source.current.package.manifest.features.first)
        let document = try await openDocument(copyOf: source.current.package)
        let revision = document.part.package.manifest.revision
        try document.beginModelingPlan(platePlan(), revision: revision) { history, _ in
            try await self.accept(Feature.rectSketch(.zero, Point2(10, 20), on: .xy), in: history)
            return []
        }
        try await waitUntil { document.modelingPlan?.phase == .ready }
        let planID = try XCTUnwrap(document.modelingPlan?.id)
        document.selectFeature(sketch.id)
        XCTAssertEqual(document.selectedFeature, sketch.id)
        XCTAssertEqual(document.modelingPlan?.phase, .invalidated)
        XCTAssertNil(document.confirmation)
        XCTAssertThrowsError(try document.applyModelingPlan(id: planID))
        XCTAssertEqual(document.part.package.manifest.revision, revision)
        XCTAssertEqual(document.part.package.manifest.features.map(\.id), [sketch.id, extrusion.id])
        await document.discardRecovery()
    }

    @MainActor func testInvalidNativeStepCannotPublishPartOfThePlan() async throws {
        let document = try makeDocument()
        try document.beginModelingPlan(platePlan(), revision: 0) { history, progress in
            let sketch = try Feature.rectSketch(.zero, Point2(30, 20), on: .xy)
            try await self.accept(sketch, in: history)
            progress(1)
            try await self.accept(Feature.extrude(sketch.id, distance: 0), in: history)
            return []
        }
        try await waitUntil { document.modelingPlan?.phase == .failed }
        XCTAssertEqual(document.modelingPlan?.completedSteps, 1)
        XCTAssertNotNil(document.modelingPlan?.issue)
        XCTAssertNil(document.confirmation)
        XCTAssertTrue(document.part.package.manifest.features.isEmpty)
        XCTAssertFalse(document.canUndo)
    }

    @MainActor func testPlanarFacePocketMatchesInteractiveCutAndFollowsStockDepth() async throws {
        let (history, _, stockFeature) = try await makeStockHistory(size: Point2(40, 30), thickness: 12)
        let interactive = try await openDocument(copyOf: history.current.package)
        let stock = try interactive.firstBody()
        let top = try XCTUnwrap(interactive.part.shellOpenings(for: stock.version).end)
        interactive.select(.init(kind: .face, version: stock.version, key: top), additive: false,
                           generation: interactive.viewportGeneration)
        interactive.beginSketch(onFace: true)
        try await waitUntil { interactive.sketch != nil && !interactive.isWorking }
        let frame = try XCTUnwrap(interactive.sketch?.frame)
        let center = SIMD3<Double>(20, 15, 12) - frame.origin
        interactive.editSketch {
            try $0.positionedCircle(center: Point2(simd_dot(center, frame.xDirection), simd_dot(center, frame.yDirection)), radius: 3)
        }
        interactive.finishSketch()
        try await waitUntil { !interactive.editing }
        interactive.beginCommand(.cut)
        await interactive.applyCommand { $0.amount = "6"; $0.direction = .reverse }
        let expected = try interactive.firstBody().scene.properties.volume
        XCTAssertEqual(expected, 14_400 - 54 * .pi, accuracy: 1e-7)

        let document = try await openDocument(copyOf: history.current.package)
        let revision = document.part.package.manifest.revision
        let automation = MacCadMCP(application: Application())
        let objects: [MCPServer.Object] = [
            ["command": "maccad_create_face_sketch", "as": "outline",
             "arguments": ["shape": "circle", "radius": 3, "support": ["body": stock.id.description, "cap": "end"]]],
            ["command": "maccad_pocket", "as": "cut",
             "arguments": ["sketch": "$outline", "target": stock.id.description, "distance": 6]]
        ]
        let plan = try MacCadModelingPlan(label: "Pocket the stock", objects: objects)
        try automation.beginPlan(plan, in: document, revision: revision)
        try await waitUntil { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        let proposed = try XCTUnwrap(document.visibleGeometry.first)
        XCTAssertEqual(proposed.id, stock.id)
        XCTAssertEqual(proposed.scene.properties.volume, expected, accuracy: 1e-7)
        document.setReviewView(.current)
        XCTAssertEqual(try XCTUnwrap(document.visibleGeometry.first).scene.properties.volume, 14_400, accuracy: 1e-7)
        document.setReviewView(.proposed)
        document.keepChange()
        let faceSketch = try XCTUnwrap(document.part.package.manifest.features.dropFirst(2).first?.id)
        XCTAssertEqual(try XCTUnwrap(document.part.sketches[faceSketch]).frame.origin.z, 12, accuracy: 1e-7)

        let update = try MacCadModelingPlan(label: "Thicker stock", objects: [
            ["command": "maccad_set_extrusion_depth", "arguments": ["featureID": stockFeature.id.description, "distance": 14]]
        ])
        try automation.beginPlan(update, in: document, revision: document.part.package.manifest.revision)
        try await waitUntil { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        document.keepChange()
        XCTAssertEqual(try XCTUnwrap(document.part.sketches[faceSketch]).frame.origin.z, 14, accuracy: 1e-7)
        XCTAssertEqual(try document.firstBody().version, proposed.version)
        XCTAssertEqual(try document.firstBody().scene.properties.volume, 16_800 - 54 * .pi, accuracy: 1e-7)
        await interactive.discardRecovery()
        await document.discardRecovery()
    }

    @MainActor func testStartCapPocketCanCutThroughAndConvertToAnEditableBlindDepth() async throws {
        let (history, body, _) = try await makeStockHistory(size: Point2(40, 30), thickness: 12)
        let document = try await openDocument(copyOf: history.current.package)
        let plan = try MacCadModelingPlan(label: "Start-cap through pocket", objects: [
            ["command": "maccad_create_face_sketch", "as": "opening",
             "arguments": ["shape": "rectangle", "width": 6, "height": 8, "support": ["body": body.id.description, "cap": "start"]]],
            ["command": "maccad_pocket", "as": "cut",
             "arguments": ["sketch": "$opening", "target": body.id.description, "throughAll": true]],
            ["command": "maccad_set_extrusion_depth", "arguments": ["featureID": "$cut.featureID", "distance": 3]]
        ])
        try MacCadMCP(application: Application()).beginPlan(plan, in: document, revision: document.part.package.manifest.revision)
        try await waitUntil { document.modelingPlan?.phase != .preparing }
        XCTAssertEqual(document.modelingPlan?.phase, .ready, document.modelingPlan?.issue ?? "")
        let steps = try XCTUnwrap(document.modelingPlan?.results)
        let through = try XCTUnwrap((steps[1]["bodies"] as? [MCPServer.Object])?.first)
        XCTAssertEqual(try XCTUnwrap(through["volumeMM3"] as? Double), 14_400 - 48 * 12, accuracy: 1e-7)
        document.keepChange()
        let finished = try document.firstBody()
        XCTAssertEqual(finished.id, body.id)
        XCTAssertEqual(finished.version.featureId.description, steps[1]["featureID"] as? String)
        XCTAssertEqual(finished.scene.properties.volume, 14_400 - 48 * 3, accuracy: 1e-7)
        await document.discardRecovery()
    }

    private func platePlan() throws -> MacCadModelingPlan {
        try MacCadModelingPlan(label: "Build a plate", objects: [
            ["command": "maccad_create_sketch", "arguments": [:]],
            ["command": "maccad_extrude", "arguments": [:]]
        ])
    }

    @MainActor private func accept(_ feature: Feature, in history: PartHistory) async throws {
        let candidate = try await prepareEdit(history, editing: feature.id) { $0.manifest.features.append(feature) }
        try history.acceptModelingPlanStep(candidate)
    }
}
