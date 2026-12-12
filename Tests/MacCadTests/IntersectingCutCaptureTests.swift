import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class IntersectingCutCaptureTests: XCTestCase {
    @MainActor func testCaptureUsesDepthAndHistoricalStockAndPreservesThePreviewOnMissOrCancel() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let lower = try await box("Lower Plate", at: SIMD3(-3, 1, 0), size: SIMD3(6, 4, 4), in: history, using: service)
        let upper = try await box("Hidden Upper Plate", at: SIMD3(7, 2, 7), size: SIMD3(6, 4, 5), in: history, using: service)
        let touching = try await box("Touching Plate", at: SIMD3(10, 2, 2), size: SIMD3(2, 4, 3), in: history, using: service)
        let profile = try await add(Feature.rectSketch(.zero, Point2(10, 8)), to: history)
        _ = try history.setBodyVisibility(false, for: [upper.bodyId])
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest
        document.selectFeature(profile.id)
        document.beginCommand(.cut)
        document.changeCommand {
            $0.amount = "5"
            $0.target = touching
        }
        try await capture(document)
        XCTAssertEqual(document.command?.target, lower)
        XCTAssertFalse(document.command?.isScopedProfileCut ?? true)
        XCTAssertEqual(document.part.package.manifest, baseline)

        let stale = try XCTUnwrap(document.captureIntersectingProfileTargets())
        document.changeCommand {
            $0.extent = .throughAll
            $0.target = touching
        }
        await stale.value
        XCTAssertFalse(document.isCapturingIntersectingProfileTargets)
        XCTAssertEqual(document.command?.target, touching)
        try await capture(document)
        XCTAssertEqual(document.command?.profileCutTargets, [lower, upper])
        XCTAssertFalse(document.visibleBodyIDs.contains(upper.bodyId))
        XCTAssertNil(document.preview)
        await document.previewAndAssert()
        let good = try XCTUnwrap(document.preview?.result.evaluationID)
        XCTAssertEqual(document.previewScopedCutRemovals.map(\.target), [lower, upper])
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 108, accuracy: 1e-7)

        let checking = try XCTUnwrap(document.captureIntersectingProfileTargets())
        XCTAssertFalse(document.canApplyPreview)
        document.cancelCommand()
        await checking.value
        XCTAssertTrue(document.canApplyPreview)
        XCTAssertEqual(document.preview?.result.evaluationID, good)

        await document.changeAndWait { $0.direction = .reverse }
        XCTAssertFalse(document.canApplyPreview)
        try await capture(document)
        XCTAssertEqual(document.command?.profileCutTargets, [lower, upper])
        XCTAssertEqual(document.preview?.result.evaluationID, good)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertNotNil(document.intersectingProfileTargetCaptureFeedback)

        await document.changeAndAssertPreview { $0.direction = .normal }
        let cut = try XCTUnwrap(document.command?.id)
        document.applyPreview()
        XCTAssertEqual(document.part.active[lower.bodyId], BodyVersion(lower.bodyId, cut))
        XCTAssertEqual(document.part.active[upper.bodyId], BodyVersion(upper.bodyId, cut))
        XCTAssertEqual(document.part.active[touching.bodyId], touching)
        document.undo()
        XCTAssertEqual(document.part.active[lower.bodyId], lower)
        XCTAssertEqual(document.part.active[upper.bodyId], upper)
        document.redo()

        let updated = makeHistory(geometry: service)
        updated.open(try await updated.prepareOpen(document.part.package))
        let later = try await box("Downstream Plate", at: SIMD3(1, 6, 3), size: SIMD3(3, 4, 3), in: updated, using: service)
        let reopened = try await openDocument(copyOf: updated.current.package, geometry: service)
        defer { reopened.cancelOperations() }
        reopened.editFeature(cut)
        XCTAssertEqual(reopened.command?.profileCutTargets, [lower, upper])
        try await capture(reopened)
        XCTAssertEqual(reopened.command?.profileCutTargets, [lower, upper])
        XCTAssertEqual(reopened.part.active[later.bodyId], later)
    }

    @MainActor func testCaptureRevolveIgnoresAxialContactAndStockInsideTheBore() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let first = try await box("East Stock", at: SIMD3(5.8, 1, -0.5), size: SIMD3(1.9, 2, 1), in: history, using: service)
        let second = try await box("West Stock", at: SIMD3(-7.7, 2, -0.5), size: SIMD3(1.9, 2, 1), in: history, using: service)
        let bore = try await box("Inside Bore", at: SIMD3(-1, 1, -1), size: SIMD3(2, 2, 2), in: history, using: service)
        let touching = try await box("Axial Contact", at: SIMD3(5, 6, -0.5), size: SIMD3(1, 2, 1), in: history, using: service)
        let profile = try await add(Feature.rectSketch(Point2(4, 0), Point2(7, 6)), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.selectFeature(profile.id)
        document.beginCommand(.revolve)
        document.changeCommand {
            $0.mode = .cut
            $0.revolveAxisSource = .sketchY
            $0.amount = "360"
            $0.target = bore
        }
        let baseline = document.part.package.manifest
        try await capture(document)
        XCTAssertEqual(document.command?.profileCutTargets, [first, second])
        XCTAssertEqual(document.part.package.manifest, baseline)
        await document.previewAndAssert()
        XCTAssertEqual(document.previewScopedCutRemovals.map(\.target), [first, second])
        XCTAssertGreaterThan(try XCTUnwrap(document.previewRemovedVolume), 4)
        let id = try XCTUnwrap(document.command?.id)
        document.applyPreview()
        XCTAssertEqual(document.part.active[first.bodyId], BodyVersion(first.bodyId, id))
        XCTAssertEqual(document.part.active[second.bodyId], BodyVersion(second.bodyId, id))
        XCTAssertEqual(document.part.active[bore.bodyId], bore)
        XCTAssertEqual(document.part.active[touching.bodyId], touching)
        let output = try temporaryFolder().appendingPathComponent("Scoped Turn.maccad")
        await document.saveAndAssert(to: output, asCopy: true)
        let reopened = try await openDocument(at: output, geometry: service)
        defer { reopened.cancelOperations() }
        reopened.editFeature(id)
        XCTAssertEqual(reopened.command?.profileCutTargets, [first, second])
        XCTAssertEqual(reopened.command?.revolveAxisSource, .sketchY)
        await reopened.previewAndAssert()
    }

    @MainActor private func capture(_ document: SceneDocument, file: StaticString = #filePath, line: UInt = #line) async throws {
        let task = try XCTUnwrap(document.captureIntersectingProfileTargets(), file: file, line: line)
        await task.value
        XCTAssertFalse(document.isCapturingIntersectingProfileTargets, file: file, line: line)
    }

    @MainActor private func box(_ name: String, at offset: SIMD3<Double>, size: SIMD3<Double>, in history: PartHistory,
                               using geometry: GeometryService) async throws -> BodyVersion {
        let blank = try await geometry.box(width: size.x, depth: size.y, height: size.z)
        let placed = try await geometry.transform(blank, by: .init(translation: offset))
        return try await addImportedBody(placed, name: name, to: history, geometry: geometry).0
    }
}
