import AppKit
import MacCadCore
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class ScopedProfileCutViewportTests: XCTestCase {
    @MainActor func testClickScopePreviewsAndSavesOneCutAcrossTwoSelectedPlates() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let first = try await makePlate("First plate", x: 0, height: 5, in: history, geometry: service)
        let second = try await makePlate("Second plate", x: 25, height: 7, in: history, geometry: service)
        let omitted = try await makePlate("Excluded plate", x: 50, height: 4, in: history, geometry: service)
        let disjoint = try await makePlate("Disjoint plate", x: 78, height: 6, in: history, geometry: service)
        let profile = try await add(Feature.rectSketch(Point2(-2, 12), Point2(72, 18)), to: history)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let baseline = document.part.package.manifest
        let frame = NSRect(x: 0, y: 0, width: 700, height: 440)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close(); document.cancelOperations() }

        document.selectFeature(profile.id)
        document.beginCommand(.cut)
        document.setProfileCutScope(true)
        document.changeCommand { $0.extent = .throughAll }
        XCTAssertEqual(document.command?.profileCutTargets, [first])
        XCTAssertFalse(document.canApplyPreview)
        document.orient(.top, animated: false)
        document.toggleProfileCutTargetPicking()
        XCTAssertTrue(document.isPickingProfileCutTargets)
        func click(_ position: SIMD3<Double>) throws {
            viewport.update(increasedContrast: false, light: false)
            let camera = document.camera
            let matrix = camera.matrix(aspect: Float(frame.width / frame.height), relativeTo: camera.center)
            let point = try XCTUnwrap(camera.screenPoint(position, matrix: matrix, size: frame.size))
            let local = CGPoint(x: point.x, y: viewport.isFlipped ? point.y : frame.height - point.y)
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil),
                                                modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
            }
            viewport.mouseDown(with: try event(.leftMouseDown))
            viewport.mouseUp(with: try event(.leftMouseUp))
        }
        try click(SIMD3(35, 6, 7))
        XCTAssertEqual(document.command?.profileCutTargets, [first, second])
        document.toggleProfileCutTargetPicking()
        await document.previewAndAssert()
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.previewScopedCutRemovals.map(\.target), [first, second])
        let removals = document.previewScopedCutRemovals.map(\.removedVolume)
        XCTAssertEqual(removals.count, 2)
        XCTAssertEqual(try XCTUnwrap(removals.first), 400, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(removals.last), 560, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(document.previewRemovedVolume), 960, accuracy: 1e-6)
        let settled = try XCTUnwrap(document.preview?.result)
        XCTAssertEqual(settled.active[omitted.bodyId], omitted)
        let editedID = try XCTUnwrap(document.command?.id)

        document.setProfileCutTarget(disjoint)
        await document.waitUntilIdle()
        XCTAssertFalse(document.canApplyPreview)
        XCTAssertEqual(document.inputIssue?.subshapeKey, disjoint.bodyId.description)
        XCTAssertEqual(document.preview?.result.evaluationID, settled.evaluationID)
        XCTAssertEqual(document.part.package.manifest, baseline)
        document.setProfileCutTarget(nil, at: 2)
        await document.waitUntilIdle()
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")

        document.toggleProfileCutTargetPicking()
        try click(SIMD3(10, 6, 5))
        XCTAssertEqual(document.command?.profileCutTargets, [second])
        document.cancelCommand()
        XCTAssertEqual(document.command?.profileCutTargets, [first, second])
        XCTAssertTrue(document.canApplyPreview)
        document.applyPreview()
        XCTAssertEqual(document.part.active[first.bodyId], BodyVersion(first.bodyId, editedID))
        XCTAssertEqual(document.part.active[second.bodyId], BodyVersion(second.bodyId, editedID))
        XCTAssertEqual(document.part.active[omitted.bodyId], omitted)
        document.undo()
        XCTAssertEqual(document.part.active[first.bodyId], first)
        XCTAssertEqual(document.part.active[second.bodyId], second)
        document.redo()
        XCTAssertEqual(document.part.active[first.bodyId], BodyVersion(first.bodyId, editedID))

        let file = try temporaryFolder().appendingPathComponent("Scoped Cut.maccad")
        let saved = await document.savePart(to: file, asCopy: true).value
        XCTAssertTrue(saved, document.error ?? "")
        let reopened = try await openDocument(at: file, geometry: service)
        defer { reopened.cancelOperations() }
        reopened.editFeature(editedID)
        XCTAssertEqual(reopened.command?.profileCutTargets, [first, second])
        await reopened.previewAndAssert()
        XCTAssertEqual(reopened.previewScopedCutRemovals.map(\.target), [first, second])
    }

    @MainActor func testSecondTargetRetainsItsOwnVerifiedShopDrawingHole() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let first = try await makePlate("First plate", x: 0, height: 5, in: history, geometry: service)
        let second = try await makePlate("Second plate", x: 25, height: 7, in: history, geometry: service)
        let stock = try XCTUnwrap(history.current.versions[second])
        let cap = try await stock.planarFace(normal: SIMD3(0, 0, 1), offset: 7, geometry: service)
        let frame = try await service.frame(of: cap, on: stock.scene.solid)
        let center = SIMD3<Double>(35, 5, 7)
        let relative = center - frame.origin
        let hole = try HoleParameters(frame: frame, center: Point2(simd_dot(relative, frame.xDirection),
                                                                  simd_dot(relative, frame.yDirection)),
                                      diameter: 3, depth: .throughAll)
        let drilled = try await add(.hole(hole), inputs: [.target(second), .face(second, cap)], to: history)
        let drilledVersion = BodyVersion(second.bodyId, drilled.id)
        let profile = try await add(Feature.rectSketch(Point2(-2, 12), Point2(49, 18)), to: history)
        let cut = try await add(.extrude(.init(distance: 1, mode: .cut, extent: .throughAll, multipleTargets: true)),
                                inputs: [.profile(profile.id), .target(first), .target(drilledVersion)], to: history)
        let cutVersion = BodyVersion(second.bodyId, cut.id)
        let result = try XCTUnwrap(history.current.versions[cutVersion])
        XCTAssertEqual(history.current.targetChain(from: drilledVersion, to: result)?.map(\.feature.id), [cut.id])
        let notes = try await ShopDrawingHoles.resolve(for: result, in: history.current, using: service)
        let feature = try XCTUnwrap(notes.first { $0.id == drilled.id })
        XCTAssertNil(feature.issue, feature.issue ?? "")
        assertDistance(try XCTUnwrap(feature.centers.first?.world), center, accuracy: 1e-6)
        let firstResult = try XCTUnwrap(history.current.versions[BodyVersion(first.bodyId, cut.id)])
        let unrelated = try await ShopDrawingHoles.resolve(for: firstResult, in: history.current, using: service)
        XCTAssertTrue(unrelated.isEmpty)
    }

    @MainActor private func makePlate(_ name: String, x: Double, height: Double, in history: PartHistory,
                                      geometry: GeometryService) async throws -> BodyVersion {
        let blank = try await geometry.box(width: 20, depth: 16, height: height)
        let plate = try await geometry.transform(blank, by: .init(translation: SIMD3(x, 0, 0)))
        return try await addImportedBody(plate, name: name, to: history, geometry: geometry).0
    }
}
