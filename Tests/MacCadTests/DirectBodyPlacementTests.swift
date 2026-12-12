import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class DirectBodyPlacementTests: XCTestCase {
    @MainActor func testRotationGhostMatchesNativeEulerRotationAboutTranslatedCustomPivot() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(17, 9), origin: Point2(9, -7),
                                                            thickness: 4, geometry: service)
        let tilt = try DocumentParameter(name: "tilt", kind: .angle, formula: .init("20 deg", unit: .mm))
        try await setParameters([tilt], in: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        document.beginCommand(.transform)
        let fresh = try XCTUnwrap(document.directBodyPlacementGuide)
        XCTAssertEqual(fresh.rotationPivot, .zero)
        XCTAssertEqual(fresh.rotationAxes, [SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1)])
        XCTAssertTrue(document.beginDirectBodyRotation(axis: 2))
        XCTAssertTrue(document.cancelDirectBodyPlacement())
        document.setTransformPivot(.custom)
        let initial = try XCTUnwrap(document.command)
        let x = try XCTUnwrap(ModelNumericInput(.rotation(0), for: initial, sketchSpace: .datum))
        let pivotFields = try (0..<3).map { try XCTUnwrap(ModelNumericInput(.pivot($0), for: initial, sketchSpace: .datum)) }
        let pivot = SIMD3<Double>(2, -5, 9), translation = SIMD3<Double>(11, -3, 7)
        await document.previewCommand { draft in
            draft.rotation = ["0", "-35", "42"]
            x.setText("tilt", in: &draft)
            draft.translation = ["11", "-3", "7"]
            for axis in 0..<3 { pivotFields[axis].setExact(pivot[axis], unit: .mm, in: &draft) }
        }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let frozen = try XCTUnwrap(document.command)
        let original = try document.firstPreviewBody()
        let guide = try XCTUnwrap(document.directBodyPlacementGuide)
        let nativeStart = try XCTUnwrap(document.preview?.result.resolvedAxisMoves[initial.id])
        let radians = Double.pi / 180
        let y = simd_quatd(angle: -35 * radians, axis: SIMD3(0, 1, 0))
        let z = simd_quatd(angle: 42 * radians, axis: SIMD3(0, 0, 1))
        assertDistance(guide.rotation, SIMD3(20, -35, 42) * radians, accuracy: 1e-12)
        assertDistance(try XCTUnwrap(guide.rotationPivot), pivot + translation, accuracy: 1e-12)
        assertDistance(guide.rotationAxes[0], z.act(y.act(SIMD3(1, 0, 0))), accuracy: 1e-12)
        assertDistance(guide.rotationAxes[1], z.act(SIMD3(0, 1, 0)), accuracy: 1e-12)
        assertDistance(guide.rotationAxes[2], SIMD3(0, 0, 1), accuracy: 1e-12)

        XCTAssertTrue(document.beginDirectBodyRotation(axis: 1))
        document.updateDirectBodyRotation(angle: -0.18)
        XCTAssertTrue(document.isDirectBodyPlacementActive)
        XCTAssertEqual(document.directBodyRotationActiveAxis, 1)
        XCTAssertEqual(document.directBodyPlacementDelta, .zero)
        XCTAssertFalse(document.beginDirectBodyPlacement(axis: 0))
        document.applyPreview()
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.cancelCommand()
        XCTAssertFalse(document.isDirectBodyPlacementActive)
        XCTAssertNil(document.directBodyPlacementWorldRotation)
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.command, frozen)
        XCTAssertEqual(try document.firstPreviewBody().scene.mesh.id, original.scene.mesh.id)

        XCTAssertTrue(document.beginDirectBodyRotation(axis: 0))
        document.updateDirectBodyRotation(angle: -0.125)
        document.updateDirectBodyRotation(angle: Double.infinity)
        document.updateDirectBodyPlacement(offset: 25)
        XCTAssertNil(document.directBodyPlacementActiveAxis)
        XCTAssertEqual(document.directBodyRotationActiveAxis, 0)
        XCTAssertEqual(document.command, frozen)
        XCTAssertFalse(document.isWorking)
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(try document.firstPreviewBody().scene.mesh.id, original.scene.mesh.id)
        let ghost = try XCTUnwrap(document.directBodyPlacementWorldRotation)
        XCTAssertEqual(ghost.angle, -0.125, accuracy: 1e-12)
        assertDistance(ghost.axis, guide.rotationAxes[0], accuracy: 1e-12)
        assertDistance(ghost.pivot, pivot + translation, accuracy: 1e-12)

        document.finishDirectBodyRotation()
        XCTAssertFalse(document.isDirectBodyPlacementActive)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertEqual(document.part.package.manifest, baseline)
        let exact = try XCTUnwrap(document.command)
        XCTAssertTrue(x.linkedExpression(in: exact, unit: .mm)?.contains("tilt") == true)
        XCTAssertEqual(try XCTUnwrap(x.value(in: exact, unit: .mm)), 20 * radians - 0.125, accuracy: 1e-12)
        XCTAssertEqual(exact.translation, frozen.translation)
        XCTAssertEqual(Array(exact.rotation.dropFirst()), Array(frozen.rotation.dropFirst()))
        XCTAssertEqual(exact.transformPivot, .custom)
        let nativeEnd = try XCTUnwrap(document.preview?.result.resolvedAxisMoves[exact.id])
        let quaternion = simd_quatd(angle: ghost.angle, axis: ghost.axis)
        let bounds = stock.scene.properties
        var minimum = SIMD3<Double>(repeating: .infinity), maximum = SIMD3<Double>(repeating: -.infinity)
        for x in [bounds.minimum.x, bounds.maximum.x] {
            for y in [bounds.minimum.y, bounds.maximum.y] {
                for z in [bounds.minimum.z, bounds.maximum.z] {
                    let corner = SIMD3(x, y, z)
                    let placed = nativeStart.rotation.act(corner) + nativeStart.translation
                    let shown = ghost.pivot + quaternion.act(placed - ghost.pivot)
                    assertDistance(shown, nativeEnd.rotation.act(corner) + nativeEnd.translation, accuracy: 1e-9)
                    minimum = simd_min(minimum, shown)
                    maximum = simd_max(maximum, shown)
                }
            }
        }
        let rotated = try document.firstPreviewBody()
        assertDistance(rotated.scene.properties.minimum, minimum, accuracy: 1e-8)
        assertDistance(rotated.scene.properties.maximum, maximum, accuracy: 1e-8)
        XCTAssertEqual(rotated.scene.properties.volume, stock.scene.properties.volume, accuracy: 1e-8)
        document.applyPreview()
        XCTAssertEqual(try document.firstBody().version, rotated.version)
        document.undo()
        XCTAssertEqual(try document.firstBody().version, stock.version)
        document.redo()
        XCTAssertEqual(try document.firstBody().version, rotated.version)
    }

    @MainActor func testBodyCentroidRotationUsesNativeMassPivotAndHidesOnStaleInput() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(28, 16), origin: Point2(2, 3), thickness: 5,
                                                            geometry: service)
        let cap = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 5, geometry: service)
        let frame = try await service.frame(of: cap, on: stock.scene.solid)
        let delta = SIMD3<Double>(7, 7, 5) - frame.origin
        let center = Point2(simd_dot(delta, frame.xDirection), simd_dot(delta, frame.yDirection))
        let hole = try HoleParameters(frame: frame, center: center, diameter: 5, depth: .throughAll)
        _ = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, cap)], to: history)
        let bored = try firstBody(in: history)
        let mass = try await service.massProperties(of: bored.scene.solid)
        let bounds = bored.scene.properties
        XCTAssertGreaterThan(simd_distance(mass.centroid, (bounds.minimum + bounds.maximum) / 2), 0.25)

        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        document.beginCommand(.transform)
        document.setTransformPivot(.centroid)
        XCTAssertNotNil(document.directBodyPlacementGuide)
        XCTAssertNil(document.directBodyPlacementGuide?.rotationPivot)
        XCTAssertFalse(document.beginDirectBodyRotation(axis: 2))
        await document.previewCommand { $0.translation = ["4", "-2", "1"] }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        let pivot = try XCTUnwrap(document.directBodyPlacementGuide?.rotationPivot)
        assertDistance(pivot, mass.centroid + SIMD3(4, -2, 1), accuracy: 1e-9)
        XCTAssertTrue(document.beginDirectBodyRotation(axis: 2))
        document.updateDirectBodyRotation(angle: 0.29)
        document.showCommandInputs()
        document.finishDirectBodyRotation()
        XCTAssertNil(document.directBodyPlacementWorldRotation)
        XCTAssertNil(document.directBodyPlacementGuide)
        XCTAssertEqual(document.command?.rotation, ["0", "0", "0"])
        document.cancelEditing()
    }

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
