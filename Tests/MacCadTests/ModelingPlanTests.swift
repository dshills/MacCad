import MacCadSketch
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
