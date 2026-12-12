import AppKit
import MacCadSketch
import SwiftUI
import XCTest
import simd
@testable import MacCad
@testable import MacCadCore

final class NamedPartWorkflowTests: XCTestCase {
    @MainActor func testNamedPartCommitsSketchAndComponentTogetherAndExportsTheXZSolid() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        let before = document.part.package.manifest
        let idleGeneration = document.viewportGeneration
        XCTAssertTrue(document.canStartNamedPart)
        document.commandSearch = true
        let start = CommandSearch.Command.search("Start Named Part", in: document).defaultCommand
        XCTAssertEqual(start, .startNamedPart)
        try XCTUnwrap(start).run(in: document)
        XCTAssertFalse(document.commandSearch)
        XCTAssertTrue(document.takeNamedPartCreationRequest())
        XCTAssertFalse(document.takeNamedPartCreationRequest())

        document.beginNamedPart(named: "Discard this part")
        XCTAssertTrue(document.isChoosingSketchPlane)
        XCTAssertFalse(document.canStartNamedPart)
        XCTAssertEqual(document.part.package.manifest, before)
        document.selectSketchSupport(.datum(.xy), generation: idleGeneration)
        XCTAssertNil(document.sketch)
        XCTAssertTrue(document.isChoosingSketchPlane)
        let canceledGeneration = document.viewportGeneration
        document.cancelEditing()
        document.selectSketchSupport(.datum(.xy), generation: canceledGeneration)
        XCTAssertEqual(document.part.package.manifest, before)
        XCTAssertFalse(document.canUndo)

        document.beginNamedPart(named: "  Inspection Bracket  ")
        let selecting = document.viewportGeneration
        document.selectSketchSupport(.datum(.xz), generation: selecting)
        document.selectSketchSupport(.datum(.yz), generation: selecting)
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        XCTAssertFalse(document.isChoosingSketchPlane)
        let component = try XCTUnwrap(document.activeComponentID)
        let sketch = try XCTUnwrap(document.sketch)
        let created = document.part.package.manifest
        XCTAssertEqual(created.revision, before.revision + 1)
        XCTAssertEqual(document.componentRows.map(\.name), ["Root", "Inspection Bracket"])
        XCTAssertEqual(created.features.map(\.id), [sketch.id])
        XCTAssertEqual(created.features.first?.componentID, component)
        XCTAssertEqual(created.features.first?.inputs, [.datum(.xz)])
        XCTAssertEqual(sketch.frame, SketchFrame(.xz))
        XCTAssertTrue(sketch.draft.entities.isEmpty)
        XCTAssertTrue(document.part.bodies.isEmpty)

        try await drawRectangle(from: Point2(3, 5), to: Point2(27, 21), in: document)
        try await captureIfRequested(document)
        let body = try await finishAndExtrude(sketch.id, depth: 7.5, in: document)
        assertSolid(body, volume: 2_880, minimum: SIMD3(3, -7.5, 5), maximum: SIMD3(27, 0, 21))
        XCTAssertEqual(document.componentOwner(ofBody: body.id), component)
        let finished = document.part.package.manifest

        document.undo()
        XCTAssertTrue(document.part.bodies.isEmpty)
        XCTAssertEqual(document.part.sketches[sketch.id]?.solution.sketch.entities.count, 4)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.features, created.features)
        XCTAssertEqual(document.part.package.manifest.components, created.components)
        XCTAssertTrue(document.canUndo)
        document.undo()
        XCTAssertEqual(document.part.package.manifest.components, before.components)
        XCTAssertEqual(document.part.package.manifest.features, before.features)
        XCTAssertNil(document.activeComponentID)
        XCTAssertFalse(document.canUndo)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.components, created.components)
        XCTAssertEqual(document.part.package.manifest.features, created.features)
        document.redo()
        document.redo()
        XCTAssertEqual(document.part.package.manifest.features, finished.features)
        XCTAssertEqual(document.part.active[body.id], body.version)

        let reopened = try await saveAndReopenDocument(document, named: "Inspection Bracket.maccad").document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.componentOwner(ofFeature: sketch.id), component)
        XCTAssertEqual(reopened.part.sketches[sketch.id]?.frame, SketchFrame(.xz))
        XCTAssertEqual(reopened.part.sketches[sketch.id]?.solution.sketch.entities.count, 4)
        XCTAssertEqual(reopened.part.active[body.id], body.version)
        assertSolid(try reopened.firstBody(), volume: 2_880, minimum: SIMD3(3, -7.5, 5), maximum: SIMD3(27, 0, 21))

        reopened.chooseExport(.stl)
        let request = try XCTUnwrap(reopened.exportRequest)
        let job = SceneDocument.ExchangeSaveJob(request: request, bodyIDs: [body.id], stlMode: .perBody,
                                               review: nil, acknowledged: false)
        reopened.exportRequest = nil
        let output = try temporaryFolder().appendingPathComponent("Inspection Bracket.stl")
        let export = try XCTUnwrap(reopened.exportSelection(job, to: output), reopened.error ?? "")
        await export.value
        XCTAssertNil(reopened.error)
        let mesh = try BinarySTL(contentsOf: output)
        XCTAssertEqual(mesh.signedVolume, 2_880, accuracy: 1e-7)
        assertDistance(mesh.bounds.minimum, SIMD3<Double>(3, -7.5, 5))
        assertDistance(mesh.bounds.maximum, SIMD3<Double>(27, 0, 21))
    }

    @MainActor func testNamedPartCancellationDiscardsPendingNativeFaceConfirmation() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let (history, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, geometry: gate.geometry)
        let top = try await stock.topFace(at: 5, geometry: gate.geometry)
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        let before = document.part.package.manifest
        document.beginNamedPart(named: "Discarded Face Part")
        let generation = document.viewportGeneration
        gate.arm()
        document.selectSketchSupport(.solid(.init(kind: .face, version: stock.version, key: top.key)), generation: generation)
        _ = try await waitForObservation("named part confirmation starts resolving the native face", timeout: .seconds(5)) {
            gate.isEntered ? true : nil
        }
        XCTAssertEqual(document.part.package.manifest, before)
        document.cancelEditing()
        gate.signal()
        await document.waitUntilIdle()
        XCTAssertNil(document.sketch)
        XCTAssertEqual(document.part.package.manifest, before)
        XCTAssertFalse(document.canUndo)

        document.beginNamedPart(named: "Replacement")
        document.selectSketchSupport(.solid(.init(kind: .face, version: stock.version, key: top.key)), generation: generation)
        XCTAssertTrue(document.isChoosingSketchPlane)
        XCTAssertEqual(document.part.package.manifest, before)
        document.selectSketchSupport(.datum(.yz), generation: document.viewportGeneration)
        await document.waitUntilIdle()
        XCTAssertEqual(document.componentRows.map(\.name), ["Root", "Replacement"])
        XCTAssertEqual(document.sketch?.support, .datum(.yz))
        XCTAssertEqual(document.part.package.manifest.revision, before.revision + 1)
        XCTAssertEqual(document.part.package.manifest.features.count, before.features.count + 1)
        XCTAssertEqual(document.part.active[stock.id], stock.version)
    }

    @MainActor func testNamedPartOnPlacedFaceFollowsUpstreamThicknessAndComponentPlacement() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let (createSupport, source) = try await history.prepareCreateComponent(name: "Fixture")
        try history.commit(createSupport)
        var supportProfile = try Feature.rectSketch(.zero, Point2(20, 10))
        supportProfile.componentID = source
        try await append(supportProfile, to: history)
        var supportExtrusion = Feature.extrude(supportProfile.id, distance: 5)
        supportExtrusion.componentID = source
        try await append(supportExtrusion, to: history)
        let stock = try bodyFor(supportExtrusion.id, in: history)
        let top = try await stock.topFace(at: 5, geometry: service)
        let initial = ComponentPlacement(translation: SIMD3(35, 4, 8), rotation: SIMD3(0, 0, .pi / 2))
        try history.commit(await history.prepareComponentPlacement(source, placement: initial))

        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.activateComponent(source)
        XCTAssertTrue(document.canStartNamedPart, document.error ?? "")
        document.beginNamedPart(named: "Mounted Block")
        XCTAssertTrue(document.isChoosingSketchPlane, document.error ?? "")
        XCTAssertTrue(document.canPickInViewport, document.error ?? "")
        XCTAssertTrue(document.visibleGeometry.contains(where: { $0.version == stock.version }))
        var camera = document.camera
        camera.angles = Camera.Orientation.top.angles
        camera.projection = .orthographic
        let size = CGSize(width: 800, height: 640)
        let cursor = camera.screenPoint(SIMD3<Float>(30, 14, 13), in: size)
        let hit = try XCTUnwrap(ViewportPick.findSelection(point: cursor, size: size, camera: camera, bodies: document.visibleGeometry,
                                                           datums: document.sketchSupportDatums, kind: .face,
                                                           planarFacesOnly: true, persistentFacesOnly: true))
        guard case .solid(let selection) = hit else { return XCTFail("The viewport did not pick the placed top face.") }
        XCTAssertEqual(selection.version, stock.version)
        document.selectSketchSupport(hit, generation: document.viewportGeneration)
        await document.waitUntilIdle()
        let sketch = try XCTUnwrap(document.sketch, document.error ?? "")
        let owner = try XCTUnwrap(document.activeComponentID)
        XCTAssertNotEqual(owner, source)
        XCTAssertEqual(sketch.support, .face(stock.version, top.key))
        XCTAssertEqual(document.componentOwner(ofFeature: sketch.id), owner)
        XCTAssertEqual(document.part.active[stock.id], stock.version)

        try await drawRectangle(from: Point2(2, 3), to: Point2(10, 7), in: document)
        let body = try await finishAndExtrude(sketch.id, depth: 3, in: document)
        XCTAssertEqual(document.componentOwner(ofBody: body.id), owner)
        assertSolid(try XCTUnwrap(document.part.assembledBody(body.version)), volume: 96,
                    minimum: SIMD3(28, 6, 13), maximum: SIMD3(32, 14, 16))
        XCTAssertEqual(try XCTUnwrap(document.part.assembledBody(stock.version)).scene.properties.volume, 1_000, accuracy: 1e-7)

        document.editFeature(supportExtrusion.id)
        await document.applyCommand { $0.amount = "7 mm" }
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.states[sketch.id], .valid)
        assertSolid(try XCTUnwrap(document.part.assembledBody(body.version)), volume: 96,
                    minimum: SIMD3(28, 6, 15), maximum: SIMD3(32, 14, 18))

        let moved = ComponentPlacement(translation: SIMD3(51, -2, 11))
        document.beginComponentPlacement(source)
        let draft = try XCTUnwrap(document.componentPlacementDraft)
        let operation = try XCTUnwrap(document.previewComponentPlacement(moved.translation, rotation: moved.rotation, draftID: draft.id))
        await operation.value
        XCTAssertTrue(document.hasComponentPlacementReview, document.error ?? "")
        document.keepChange()
        XCTAssertNil(document.error)
        assertSolid(try XCTUnwrap(document.part.assembledBody(body.version)), volume: 96,
                    minimum: SIMD3(53, 1, 18), maximum: SIMD3(61, 5, 21))

        let reopened = try await saveAndReopenDocument(document, named: "Mounted Block.maccad", geometry: service).document
        defer { reopened.cancelOperations() }
        let saved = try XCTUnwrap(reopened.part.package.manifest.features.first { $0.id == sketch.id })
        guard case .sketch(let parameters) = saved.parameters else { return XCTFail("Missing mounted sketch") }
        XCTAssertTrue(parameters.usesPlacedFaceSupport)
        XCTAssertEqual(saved.componentID, owner)
        XCTAssertEqual(saved.inputs, [.face(stock.version, top.key)])
        assertSolid(try XCTUnwrap(reopened.part.assembledBody(body.version)), volume: 96,
                    minimum: SIMD3(53, 1, 18), maximum: SIMD3(61, 5, 21))

        let earlierStock = try XCTUnwrap(reopened.part.versions[stock.version])
        let underside = try await earlierStock.planarFace(normal: SIMD3(0, 0, -1), offset: 0, geometry: service)
        reopened.selectFeature(sketch.id)
        reopened.replaceSelectedFace()
        XCTAssertTrue(reopened.faceRepair?.bodies.contains(where: { $0.version == stock.version }) == true)
        reopened.selectReplacementFace(underside)
        await reopened.waitUntilIdle()
        XCTAssertEqual(try XCTUnwrap(reopened.faceRepair?.frame).origin.z, 11, accuracy: 1e-7)
        reopened.continueFaceRepair()
        await reopened.waitUntilIdle()
        XCTAssertEqual(reopened.sketch?.support, .face(stock.version, underside))
        await reopened.finishSketchAndWait()
        let repaired = try XCTUnwrap(reopened.part.assembledBody(body.version))
        XCTAssertEqual(repaired.scene.properties.minimum.z, 11, accuracy: 1e-7)
        XCTAssertEqual(repaired.scene.properties.maximum.z, 14, accuracy: 1e-7)
        XCTAssertEqual(repaired.scene.properties.volume, 96, accuracy: 1e-7)
    }

    @MainActor private func drawRectangle(from first: Point2, to second: Point2, in document: SceneDocument) async throws {
        document.sketchTools.choose(.rectangle)
        document.sketchTools.placePrimitivePoint(.init(point: first), in: document)
        document.sketchTools.placePrimitivePoint(.init(point: second), in: document)
        _ = try await waitForObservation("the named part rectangle solves", timeout: .seconds(5)) {
            document.sketch?.draft.entities.count == 4 && !document.isSolvingSketchDraft ? true : nil
        }
        XCTAssertNil(document.error)
    }

    @MainActor private func finishAndExtrude(_ sketch: CADID, depth: Double, in document: SceneDocument) async throws -> EvaluatedBody {
        XCTAssertTrue(document.canFinishSketchAndModel)
        document.finishSketch()
        _ = try await waitForObservation("Finish Sketch opens a native extrusion preview", timeout: .seconds(5)) {
            document.canApplyPreview ? document.command : nil
        }
        let command = try XCTUnwrap(document.command)
        XCTAssertEqual(command.profile, sketch)
        XCTAssertEqual(command.mode, .newBody)
        XCTAssertNil(command.sketchHandoffFaceTarget)
        document.changeCommand { $0.amount = "\(depth) mm" }
        _ = try await waitForObservation("the requested extrusion depth is ready", timeout: .seconds(5)) {
            document.canApplyPreview ? true : nil
        }
        let beforeApply = document.part.package.manifest.revision
        document.applyPreview()
        await document.waitUntilIdle()
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest.revision, beforeApply + 1)
        return try bodyFor(command.id, in: document.part)
    }

    private func assertSolid(_ body: EvaluatedBody, volume: Double, minimum: SIMD3<Double>, maximum: SIMD3<Double>,
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(body.scene.properties.solidCount, 1, file: file, line: line)
        XCTAssertEqual(body.scene.properties.volume, volume, accuracy: 1e-7, file: file, line: line)
        assertBounds(body.scene.properties, min: minimum, max: maximum, accuracy: 1e-7, file: file, line: line)
    }

    @MainActor private func captureIfRequested(_ document: SceneDocument) async throws {
        guard let path = ProcessInfo.processInfo.environment["MACCAD_NAMED_PART_SCREENSHOT"] else { return }
        let window = MacCadWindow(contentRect: NSRect(x: 80, y: 100, width: 1_100, height: 690),
                                  styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.sceneDocument = document
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        let host = NSHostingView(rootView: WorkspaceView(document: document, openSTEP: {}, exportToFile: { _ in },
            openShopDrawing: {}, openExplodedDrawing: {}, openPartsList: {}, openModelingWorkflows: {},
            chooseImageExport: { _ in }, completeSaveOrExport: { _, _ in }, openReusablePart: {},
            openPartLibrary: { _ in }, dropLibraryPart: { _, _ in false }, chooseConfigurationSTLArchive: { _ in },
            chooseConfigurationFabricationPackage: { _ in }))
        window.contentView = host
        window.orderFrontRegardless()
        defer { window.close() }
        host.layoutSubtreeIfNeeded()
        document.fit()
        try await Task.sleep(for: .milliseconds(160))
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
