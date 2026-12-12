import AppKit
import MacCadSketch
import QuartzCore
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchRegionTests: XCTestCase {
    func testCrossingDividersHaveStableRegionsWhenCurvesMoveOrReverse() throws {
        var draft = dividedRectangle(at: 20)
        let second = SketchEntity(.line(Point2(-5, 15), Point2(65, 15)))
        draft.entities.append(second)
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.map(\.area).sorted(), [300, 500, 600, 1000])
        let lowerLeft = try XCTUnwrap(regions.first { $0.contains(Point2(10, 6)) })
        XCTAssertFalse(lowerLeft.contains(Point2(20, 6)))
        XCTAssertFalse(lowerLeft.contains(Point2(10, 15)))
        XCTAssertEqual(lowerLeft.reference.spans.count, 4)
        XCTAssertEqual(try JSONDecoder().decode(SketchRegionReference.self, from: JSONEncoder().encode(lowerLeft.reference)),
                       lowerLeft.reference)

        let divider = draft.entities[4].id
        draft.entities[4] = SketchEntity(.line(Point2(30, -5), Point2(30, 45)), id: divider)
        draft.entities = draft.entities.reversed().map { entity in
            guard case .line(let a, let b) = entity.curve else { return entity }
            return SketchEntity(.line(b, a), id: entity.id)
        }
        let changed = try SketchRegions.find(in: draft)
        let sameRegion = try XCTUnwrap(changed.first { $0.reference == lowerLeft.reference })
        XCTAssertEqual(sameRegion.area, 450, accuracy: 1e-8)
        XCTAssertEqual(sameRegion.draft.entities.map(\.id), lowerLeft.draft.entities.map(\.id))
    }

    func testNestedLineLoopsKeepHolesAndRejectOverlappingEdges() throws {
        var draft = SketchDraft(entities: rectangle(from: .zero, to: Point2(60, 40)) +
                                            rectangle(from: Point2(10, 10), to: Point2(20, 25)))
        let regions = try SketchRegions.find(in: draft)
        XCTAssertEqual(regions.map(\.area).sorted(), [150, 2250])
        let outer = try XCTUnwrap(regions.first { $0.contains(Point2(5, 5)) })
        XCTAssertEqual(outer.boundaries.count, 2)
        XCTAssertFalse(outer.contains(Point2(15, 15)))
        XCTAssertEqual(outer.reference.spans.count, 8)

        draft.entities.append(SketchEntity(.line(Point2(5, 0), Point2(30, 0))))
        XCTAssertThrowsError(try SketchRegions.find(in: draft)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Overlapping profile lines"))
        }
    }

    @MainActor func testNativeViewportPicksExtrudesAndReopensOnlyTheClickedRegion() async throws {
        let history = makeHistory()
        let source = dividedRectangle(at: 20)
        let profile = Feature(.sketch(SketchParameters(frame: SketchFrame(.xy), draft: source)), inputs: [.datum(.xy)])
        try await append(profile, to: history)
        let document = try await openDocument(copyOf: history.current.package)
        document.selectFeature(profile.id)
        document.beginCommand(.extrude)
        document.changeCommand { $0.amount = "6" }
        document.setProfileGeometry(.region)
        document.orient(.top, animated: false)
        document.fit()
        document.toggleProfileRegionPicking()
        XCTAssertTrue(document.isPickingProfileRegion)
        try click(in: document, at: SIMD3(10, 20, 0))
        XCTAssertFalse(document.isPickingProfileRegion)
        let picked = try XCTUnwrap(document.command?.profileRegion)
        XCTAssertEqual(document.profileRegionOptions.first { $0.reference == picked }?.area, 800)
        try await waitUntil(iterations: 600) { document.canApplyPreview }
        XCTAssertEqual(try XCTUnwrap(document.preview?.result.bodies.first).scene.properties.volume, 4_800, accuracy: 1e-7)
        document.applyPreview()
        try await waitUntil { !document.editing }
        let body = try document.firstBody()
        XCTAssertEqual(body.scene.properties.maximum, SIMD3(20, 40, 6))
        XCTAssertEqual(document.part.sketches[profile.id]?.solution.sketch.entities.map(\.id), source.entities.map(\.id))
        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
        document.redo()
        XCTAssertEqual(try document.firstBody().id, body.id)

        let reopened = try await saveAndReopenDocument(document, named: "Picked region.maccad").document
        XCTAssertEqual(try reopened.firstBody().version, body.version)
        reopened.editFeature(body.version.featureId)
        XCTAssertEqual(reopened.command?.profileGeometryMode, .region)
        XCTAssertEqual(reopened.command?.profileRegion, picked)
        XCTAssertEqual(reopened.profileRegionOptions.count, 2)
        reopened.cancelEditing()
        await document.discardRecovery()
        await reopened.discardRecovery()
    }

    @MainActor func testSelectedRegionRebuildsResizesAndFailsWhenItsDividerIsRemoved() async throws {
        let history = makeHistory()
        let source = dividedRectangle(at: 20), divider = source.entities[4].id
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: source)), inputs: [.datum(.xy)])
        try await append(sketch, to: history)
        let original = try XCTUnwrap(SketchRegions.find(in: source).first { $0.contains(Point2(10, 20)) })
        let extrusion = try await add(.extrude(.init(distance: 6, profileRegion: original.reference)),
                                      inputs: [.profile(sketch.id)], to: history)
        let savedBody = try firstBody(in: history)
        let resized = try await editFeature(sketch.id, in: history) { feature in
            guard case .sketch(var parameters) = feature.parameters else { return }
            parameters.entities[4] = SketchEntity(.line(Point2(30, 0), Point2(30, 40)), id: divider)
            feature.parameters = .sketch(parameters)
        }
        XCTAssertTrue(resized.downstreamProblems.isEmpty)
        let rebuilt = try firstBody(in: history)
        XCTAssertEqual(rebuilt.version, savedBody.version)
        XCTAssertEqual(rebuilt.scene.properties.volume, 7_200, accuracy: 1e-7)

        let destination = makeHistory()
        let copied = try await destination.prepareNativeInsertion(history.current, selection: .all)
        let insertedBody = try firstBody(in: copied.result)
        XCTAssertNotEqual(insertedBody.id, rebuilt.id)
        XCTAssertEqual(insertedBody.scene.properties.volume, rebuilt.scene.properties.volume, accuracy: 1e-7)

        let missing = try await prepareFeatureEdit(sketch.id, in: history) { feature in
            guard case .sketch(var parameters) = feature.parameters else { return }
            parameters.entities.removeAll { $0.id == divider }
            feature.parameters = .sketch(parameters)
        }
        XCTAssertNotNil(missing.result.states[extrusion.id]?.message)
        XCTAssertEqual(missing.result.blockingReference(for: extrusion.id)?.featureID, sketch.id)
        XCTAssertNotNil(missing.downstreamProblems.first { $0.id == extrusion.id })
        XCTAssertEqual(history.current.active[savedBody.id], savedBody.version)
    }

    @MainActor func testSelectedRegionPreservesAnOpeningAndCanDriveARevolve() async throws {
        let withOpening = SketchDraft(entities: rectangle(from: .zero, to: Point2(60, 40)) +
                                               rectangle(from: Point2(10, 10), to: Point2(20, 25)))
        let outline = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: withOpening)), inputs: [.datum(.xy)])
        let ring = try XCTUnwrap(SketchRegions.find(in: withOpening).first { $0.contains(Point2(5, 5)) })
        let extrusion = Feature(.extrude(.init(distance: 2, profileRegion: ring.reference)), inputs: [.profile(outline.id)])
        let history = makeHistory()
        try await append([outline, extrusion], to: history)
        XCTAssertEqual(try firstBody(in: history).scene.properties.volume, 4_500, accuracy: 1e-7)

        let source = dividedRectangle(at: 20)
        let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: source)), inputs: [.datum(.xy)])
        let right = try XCTUnwrap(SketchRegions.find(in: source).first { $0.contains(Point2(40, 20)) })
        try await append(sketch, to: history)
        let turned = try await add(.revolve(.init(angle: 2 * .pi, axis: .sketchY, profileRegion: right.reference)),
                                   inputs: [.profile(sketch.id)], to: history)
        let body = try bodyFor(turned.id, in: history)
        XCTAssertEqual(body.scene.properties.volume, 40 * (60 * 60 - 20 * 20) * .pi, accuracy: 1e-6)
        XCTAssertEqual(body.scene.properties.solidCount, 1)
    }

    private func dividedRectangle(at x: Double) -> SketchDraft {
        SketchDraft(entities: rectangle(from: .zero, to: Point2(60, 40)) +
                              [SketchEntity(.line(Point2(x, -5), Point2(x, 45)))])
    }

    private func rectangle(from lower: Point2, to upper: Point2) -> [SketchEntity] {
        let corners = [lower, Point2(upper.x, lower.y), upper, Point2(lower.x, upper.y), lower]
        return zip(corners, corners.dropFirst()).map { SketchEntity(.line($0, $1)) }
    }

    @MainActor private func click(in document: SceneDocument, at point: SIMD3<Double>) throws {
        let frame = NSRect(x: 0, y: 0, width: 720, height: 420)
        let viewport = try DrawableViewport(document: document)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        viewport.frame = frame
        viewport.drawableSize = frame.size
        defer { window.close() }

        viewport.update(increasedContrast: false, light: false)
        let size = viewport.bounds.size, camera = document.camera
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let screen = try XCTUnwrap(camera.screenPoint(point, matrix: matrix, size: size))
        let local = CGPoint(x: screen.x, y: viewport.isFlipped ? screen.y : size.height - screen.y)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: viewport.convert(local, to: nil),
                                            modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                                            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        viewport.mouseDown(with: try event(.leftMouseDown))
        viewport.mouseUp(with: try event(.leftMouseUp))
    }
}
