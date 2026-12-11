import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class DirectBodyPlacementTests: XCTestCase {
    @MainActor func testDragPreservesRotationLinkedTranslationAndOneApplyUndo() async throws {
        let service = geometry
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(24, 16), origin: Point2(10, 6),
                                                                    thickness: 6, geometry: service)
        let travel = try DocumentParameter(name: "travel", kind: .length, formula: .init("3 mm", unit: .mm))
        try await setParameters([travel], in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let committed = document.part.package.manifest
        document.beginCommand(.transform)
        let identity = try XCTUnwrap(document.directBodyPlacementGuide)
        XCTAssertEqual(identity.bodyID, stock.id)
        assertDistance(identity.origin, SIMD3(22, 14, 3), accuracy: 1e-8)
        XCTAssertEqual(identity.translation, .zero)

        document.setTransformPivot(.centroid)
        let initial = try XCTUnwrap(document.command)
        let x = try XCTUnwrap(ModelNumericInput(.translation(0), for: initial, sketchSpace: .datum))
        document.changeCommand {
            $0.rotation = ["0", "0", "90"]
            $0.translation = ["0", "2", "-1"]
            x.setText("travel", in: &$0)
        }
        XCTAssertNil(document.directBodyPlacementGuide)
        await document.previewAndAssert()
        let settled = try document.firstPreviewBody()
        let draft = try XCTUnwrap(document.command)
        let guide = try XCTUnwrap(document.directBodyPlacementGuide)
        assertDistance(guide.translation, SIMD3(3, 2, -1), accuracy: 1e-8)
        assertDistance(guide.origin, SIMD3(25, 16, 2), accuracy: 1e-8)

        XCTAssertTrue(document.beginDirectBodyPlacement(axis: 0))
        XCTAssertEqual(document.directBodyPlacementActiveAxis, 0)
        document.updateDirectBodyPlacement(offset: 7)
        document.updateDirectBodyPlacement(offset: 4.625)
        document.updateDirectBodyPlacement(offset: .infinity)
        assertDistance(document.directBodyPlacementDelta, SIMD3(4.625, 0, 0), accuracy: 1e-9)
        XCTAssertEqual(document.directBodyPlacementGuide, guide)
        XCTAssertEqual(document.command, draft)
        XCTAssertEqual(document.part.package.manifest, committed)
        XCTAssertEqual(try document.firstPreviewBody().scene.mesh.id, settled.scene.mesh.id)
        XCTAssertFalse(document.isWorking)
        XCTAssertFalse(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, committed)
        document.cancelCommand()
        XCTAssertEqual(document.command, draft)
        XCTAssertEqual(document.directBodyPlacementDelta, .zero)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(try document.firstPreviewBody().scene.mesh.id, settled.scene.mesh.id)

        XCTAssertTrue(document.beginDirectBodyPlacement(axis: 0))
        document.updateDirectBodyPlacement(offset: 4.625)
        document.finishDirectBodyPlacement()
        XCTAssertNil(document.directBodyPlacementActiveAxis)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, committed)
        let exactDraft = try XCTUnwrap(document.command)
        XCTAssertEqual(exactDraft.rotation, draft.rotation)
        XCTAssertEqual(exactDraft.transformPivot, .centroid)
        XCTAssertTrue(x.linkedExpression(in: exactDraft, unit: .mm)?.contains("travel") == true)
        XCTAssertEqual(try XCTUnwrap(x.value(in: exactDraft, unit: .mm)), 7.625, accuracy: 1e-10)

        let moved = try document.firstPreviewBody()
        let delta = SIMD3<Double>(4.625, 0, 0)
        assertDistance(moved.scene.properties.minimum, settled.scene.properties.minimum + delta, accuracy: 1e-7)
        assertDistance(moved.scene.properties.maximum, settled.scene.properties.maximum + delta, accuracy: 1e-7)
        XCTAssertEqual(moved.scene.properties.volume, settled.scene.properties.volume, accuracy: 1e-7)
        document.applyPreview()
        XCTAssertNil(document.command)
        XCTAssertEqual(try document.firstBody().version, moved.version)
        XCTAssertEqual(try document.firstBody().id, stock.id)
        document.undo()
        XCTAssertEqual(try document.firstBody().version, stock.version)
        XCTAssertFalse(document.part.package.manifest.features.contains { $0.id == moved.version.featureId })
        document.redo()
        XCTAssertEqual(try document.firstBody().version, moved.version)

        document.editFeature(extrusion.id)
        await document.applyCommand { $0.amount = "8" }
        let rebuilt = try document.firstBody()
        XCTAssertEqual(rebuilt.version, moved.version)
        assertDistance(rebuilt.scene.properties.minimum, moved.scene.properties.minimum, accuracy: 1e-7)
        assertDistance(rebuilt.scene.properties.maximum, moved.scene.properties.maximum + SIMD3(0, 0, 2), accuracy: 1e-7)
        document.editFeature(moved.version.featureId)
        await document.previewAndAssert()
        XCTAssertTrue(document.beginDirectBodyPlacement(axis: 2))
        document.updateDirectBodyPlacement(offset: 0.75)
        document.finishDirectBodyPlacement()
        await document.waitUntilIdle()
        let edited = try XCTUnwrap(document.command)
        let z = try XCTUnwrap(ModelNumericInput(.translation(2), for: edited, sketchSpace: .datum))
        XCTAssertEqual(try XCTUnwrap(z.value(in: edited, unit: .mm)), -0.25, accuracy: 1e-10)
        XCTAssertEqual(try XCTUnwrap(x.value(in: edited, unit: .mm)), 7.625, accuracy: 1e-10)
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        document.cancelEditing()
    }

    @MainActor func testInvalidationDropsGhostAndCannotCompleteAgainstAChangedDraft() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 5)
        let document = try await openDocument(copyOf: history.current.package)
        let baseline = document.part.package.manifest
        document.beginCommand(.transform)
        XCTAssertFalse(document.beginDirectBodyPlacement(axis: -1))
        XCTAssertFalse(document.beginDirectBodyPlacement(axis: 3))
        XCTAssertTrue(document.beginDirectBodyPlacement(axis: 1))
        document.updateDirectBodyPlacement(offset: 12)
        document.changeCommand { $0.rotation = ["0", "30", "0"] }
        XCTAssertNil(document.directBodyPlacementActiveAxis)
        XCTAssertEqual(document.directBodyPlacementDelta, .zero)
        document.finishDirectBodyPlacement()
        XCTAssertEqual(document.command?.translation, ["0", "0", "0"])
        XCTAssertEqual(document.part.package.manifest, baseline)

        await document.previewAndAssert()
        XCTAssertTrue(document.beginDirectBodyPlacement(axis: 2))
        document.updateDirectBodyPlacement(offset: -8)
        document.showCommandInputs()
        document.finishDirectBodyPlacement()
        XCTAssertNil(document.directBodyPlacementActiveAxis)
        XCTAssertNil(document.directBodyPlacementGuide)
        XCTAssertEqual(document.command?.translation, ["0", "0", "0"])
        XCTAssertEqual(document.part.package.manifest, baseline)

        document.setTransformMode(.faces)
        XCTAssertNil(document.directBodyPlacementGuide)
        XCTAssertFalse(document.beginDirectBodyPlacement(axis: 0))
        document.cancelEditing()

        document.beginCommand(.transform)
        XCTAssertNil(document.preview)
        XCTAssertTrue(document.beginDirectBodyPlacement(axis: 1))
        document.updateDirectBodyPlacement(offset: 5.083123456)
        document.finishDirectBodyPlacement()
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let preview = try document.firstPreviewBody()
        assertDistance(preview.scene.properties.minimum, stock.scene.properties.minimum + SIMD3(0, 5.083123456, 0), accuracy: 1e-8)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.cancelEditing()

        document.setBodyVisibility(false, for: [stock.id])
        document.beginCommand(.transform)
        XCTAssertNil(document.directBodyPlacementGuide)
        XCTAssertFalse(document.beginDirectBodyPlacement(axis: 0))
    }
}
