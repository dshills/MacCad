import AppKit
import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class CollaborationFrameTests: XCTestCase {
    // HIST-04, HIST-07. A display point cannot authorize a replacement target.
    @MainActor func testFrozenMarksRemainOnTheOriginalSurfaceAfterCameraAndVisibilityChanges() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.parametricBox).value
        let (window, view) = try hostViewport(document)
        defer { window.close() }
        view.update(increasedContrast: false, light: false)
        let frame = try CollaborationFrame(document: document)
        let center = CGPoint(x: 0.5, y: 0.5)
        let tap = CollaborationFrame.Mark(kind: .tap, points: [center])
        let hits = try await frame.resolve(tap)
        let hit = try XCTUnwrap(hits.first)
        XCTAssertEqual(hit.bodyID, document.part.visibleAssembledBodies.first?.id)
        XCTAssertTrue(hit.confirmed)
        XCTAssertFalse(hit.outline.isEmpty)
        XCTAssertNotNil(hit.pick.location)
        XCTAssertNotNil(hit.meshNormal)
        XCTAssertTrue(JSONSerialization.isValidJSONObject([frame.object, hit.object, tap.object]))
        let whole = try await frame.resolve(.init(kind: .tap, points: [center], targetKind: .body))
        XCTAssertEqual(whole.first?.pick.kind, .body)
        let edge = try await frame.resolve(.init(kind: .tap, points: [hit.outline.currentPoint], targetKind: .edge))
        XCTAssertEqual(edge.first?.pick.kind, .edge)
        XCTAssertFalse(try XCTUnwrap(edge.first).pick.key.isEmpty)
        document.selectCurrent(hit.pick)
        XCTAssertEqual(try frame.selection(in: document).first?.pick, hit.pick)
        document.selectBody(hit.bodyID)
        let selected = try XCTUnwrap(frame.selection(in: document).first)
        XCTAssertEqual(selected.pick.kind, .body)
        XCTAssertEqual(selected.bodyID, hit.bodyID)

        document.camera.angles.x += 1.5
        document.toggleBodyVisibility(hit.bodyID)
        view.update(increasedContrast: false, light: false)
        XCTAssertThrowsError(try CollaborationFrame(document: document))
        let replay = try await frame.resolve(tap)
        XCTAssertEqual(replay.first?.pick, hit.pick)
        XCTAssertEqual(replay.first?.pick.location, hit.pick.location)
        let circle = CollaborationFrame.Mark(kind: .circle, points: [
            CGPoint(x: 0.4, y: 0.4), CGPoint(x: 0.6, y: 0.4),
            CGPoint(x: 0.6, y: 0.6), CGPoint(x: 0.4, y: 0.6)])
        let candidates = try await frame.resolve(circle)
        XCTAssertEqual(candidates.map(\.bodyID), [hit.bodyID])
        XCTAssertFalse(try XCTUnwrap(candidates.first).confirmed)
        let arrow = CollaborationFrame.Mark(kind: .arrow, points: [.zero, center])
        let endpoints = try await frame.resolve(arrow)
        XCTAssertEqual(endpoints.map(\.bodyID), [hit.bodyID])
        XCTAssertFalse(try XCTUnwrap(endpoints.first).confirmed)
        let annotation = try await frame.annotatedPNG(marks: [circle, arrow], hits: hits)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: annotation))
        let original = try await frame.image()
        XCTAssertEqual(bitmap.pixelsWide, original.width)
        XCTAssertEqual(bitmap.pixelsHigh, original.height)
        XCTAssertNotEqual(annotation, try pngData(for: original))
        let miss = try await frame.resolve(.init(kind: .tap, points: [.zero]))
        XCTAssertTrue(miss.isEmpty)
        do {
            _ = try await frame.resolve(.init(kind: .tap, points: [.init(x: -0.01, y: 0.5)]))
            XCTFail("A point outside the frozen image must not be snapped to a part")
        } catch is MCPFailure {}
    }

    @MainActor func testCircleFindsSmallPinsAndRequiresConfirmation() async throws {
        let (document, _) = try await openExampleDocument("06 Modular Pin Fixture")
        defer { document.cancelOperations() }
        let (window, view) = try hostViewport(document)
        defer { window.close() }
        document.camera.angles = Camera.Orientation.top.angles
        view.update(increasedContrast: false, light: false)
        let frame = try CollaborationFrame(document: document)
        let candidates = try await frame.resolve(.init(kind: .circle, points: [
            .zero, CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)
        ]))
        XCTAssertEqual(Set(candidates.map(\.bodyID)), Set(document.part.visibleAssembledBodies.map(\.id)))
        XCTAssertFalse(candidates.contains(where: \.confirmed))
        let points = candidates.prefix(2).map(\.point)
        let endpoints = try await frame.resolve(.init(kind: .arrow, points: points))
        XCTAssertEqual(endpoints.map(\.bodyID), candidates.prefix(2).map(\.bodyID))
        XCTAssertFalse(endpoints.contains(where: \.confirmed))
    }

    @MainActor func testSectionAndDisplayedOffsetConstrainFrozenPicks() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        await document.openTemplate(.parametricBox).value
        let body = try XCTUnwrap(document.part.visibleAssembledBodies.first)
        func pick(_ camera: Camera, offset: SIMD3<Double>, section: ViewportSection? = nil) -> SceneDocument.Pick? {
            if case .solid(let target)? = ViewportPick.findSelection(
                point: .init(360, 210), size: .init(width: 720, height: 420), camera: camera,
                bodies: [body], kind: .body, section: section, radius: 0, displayedOffsets: [body.id: offset]
            ) { return target }
            return nil
        }
        let shift = SIMD3<Double>(10_000, 0, 0)
        var camera = document.camera
        XCTAssertEqual(pick(camera, offset: .zero)?.version, body.version)
        XCTAssertNil(pick(camera, offset: shift))
        camera.fit(minimum: body.scene.properties.minimum + shift, maximum: body.scene.properties.maximum + shift)
        XCTAssertEqual(pick(camera, offset: shift)?.version, body.version)
        XCTAssertNil(pick(camera, offset: shift, section: .init(axis: .x, offset: 20_000)))
    }

    /// Opt-in release check. Time the local path from pointer-down through
    /// construction of the highlight, excluding GPU presentation and MCP.
    @MainActor func testBreguetMarkingDuringRebuild() async throws {
        guard let report = ProcessInfo.processInfo.environment["MACCAD_COLLABORATE_FRAME_REPORT"] else {
            throw XCTSkip("Set TEST_RUNNER_MACCAD_COLLABORATE_FRAME_REPORT=1 to measure Breguet highlights during a rebuild.")
        }
        let (document, _) = try await openExampleDocument("295 Breguet Astronomical Clock")
        defer { document.cancelOperations() }
        let package = document.part.package
        let dial = try XCTUnwrap(package.manifest.savedCameraViews.first { $0.name == "Chapter" })
        let ring = try XCTUnwrap(package.manifest.bodies.first { $0.name == "Chapter ring 5" })
        document.camera = Camera(savedPose: dial.pose)
        document.selectBody(ring.id)
        let (window, view) = try hostViewport(document, size: CGSize(width: 960, height: 540))
        defer { window.close() }
        view.update(increasedContrast: false, light: false)
        let pinned = try CollaborationFrame(document: document)
        let selected = try XCTUnwrap(pinned.selection(in: document).first)
        XCTAssertEqual(selected.bodyID, ring.id)
        let tap = CollaborationFrame.Mark(kind: .tap, points: [selected.point])
        let evaluator = PartEvaluator(geometry: document.geometry)
        let rebuild = Task.detached(priority: .userInitiated) {
            let start = ProcessInfo.processInfo.systemUptime
            let model = try await evaluator.evaluate(package)
            return (start, ProcessInfo.processInfo.systemUptime, model.active.count)
        }
        defer { rebuild.cancel() }
        var timings = [(start: Double, end: Double)]()
        for _ in 0..<20 {
            await Task.yield()
            let start = ProcessInfo.processInfo.systemUptime
            let frozen = try CollaborationFrame(document: document)
            let hits = try await frozen.resolve(tap)
            timings.append((start, ProcessInfo.processInfo.systemUptime))
            XCTAssertEqual(hits.first?.bodyID, ring.id)
            XCTAssertFalse(try XCTUnwrap(hits.first).outline.isEmpty)
        }
        let (start, end, count) = try await rebuild.value
        XCTAssertEqual(count, pinned.part.active.count)
        let samples = timings.filter { $0.start >= start && $0.end <= end }.map { ($0.end - $0.start) * 1000 }.sorted()
        let peak = try XCTUnwrap(samples.last)
        let result: [String: Any] = ["model": "Breguet", "bodies": count, "target": ring.name,
                                     "x": selected.point.x, "y": selected.point.y,
                                     "rebuildMS": (end - start) * 1000, "samplesMS": samples,
                                     "medianMS": samples[samples.count/2], "maxMS": peak]
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        print("Breguet CollaborationFrame", String(decoding: data, as: UTF8.self))
        if report.hasPrefix("/") { try data.write(to: URL(fileURLWithPath: report), options: .atomic) }

        XCTAssertTrue(document.canOpenCompound)
        document.showCompound(.init(angle: 30))
        XCTAssertFalse(document.viewportMotion.isEmpty)
        view.update(increasedContrast: false, light: false)
        let moving = try CollaborationFrame(document: document)
        XCTAssertFalse(moving.transforms.isEmpty)
        let firstPose = moving.transforms
        document.showCompound(.init(angle: 120))
        document.camera.angles.x += 0.7
        view.update(increasedContrast: false, light: false)
        let changed = try CollaborationFrame(document: document)
        XCTAssertNotEqual(changed.transforms, firstPose)
        XCTAssertEqual(moving.transforms, firstPose)
        XCTAssertTrue(pinned.transforms.isEmpty)
        let replay = try await pinned.resolve(tap)
        XCTAssertEqual(replay.first?.bodyID, ring.id)
    }
}
