import AppKit
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import XCTest
@testable import MacCad

final class NativeComponentTests: XCTestCase {
    @MainActor func testComponentModelingScopesProfilesAndTargetsAndReopensWithSameOwnership() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        XCTAssertEqual(document.componentRows.map(\.name), ["Root"])
        document.commandSearch = true
        XCTAssertEqual(CommandSearch.Command.search("Add Component", in: document).defaultCommand, .addComponent)
        CommandSearch.Command.addComponent.run(in: document)
        XCTAssertFalse(document.commandSearch)
        XCTAssertTrue(document.takeComponentCreationRequest())
        XCTAssertFalse(document.takeComponentCreationRequest())

        let bracketID = try await createComponent("Bracket", in: document)
        let bracketSketch = try await draw(.rectangle, from: .zero, to: Point2(20, 10), in: document)
        let bracket = try await extrude(bracketSketch, distance: 10, in: document)
        XCTAssertEqual(document.componentOwner(ofFeature: bracketSketch), bracketID)
        XCTAssertEqual(document.componentOwner(ofFeature: bracket.version.featureId), bracketID)
        XCTAssertEqual(document.componentOwner(ofBody: bracket.id), bracketID)
        check(bracket, volume: 2_000, minimum: .zero, maximum: SIMD3(20, 10, 10))

        let coverID = try await createComponent("Cover", in: document)
        XCTAssertNotEqual(coverID, bracketID)
        XCTAssertNil(document.selectedFeature)
        XCTAssertFalse(document.canBegin(.extrude))
        let coverSketch = try await draw(.rectangle, from: Point2(32, 0), to: Point2(42, 10), in: document)
        let cover = try await extrude(coverSketch, distance: 10, in: document)
        XCTAssertEqual(document.componentOwner(ofFeature: coverSketch), coverID)
        XCTAssertEqual(document.componentOwner(ofFeature: cover.version.featureId), coverID)
        XCTAssertEqual(document.componentOwner(ofBody: cover.id), coverID)
        check(cover, volume: 1_000, minimum: SIMD3(32, 0, 0), maximum: SIMD3(42, 10, 10))

        document.activateComponent(bracketID)
        XCTAssertEqual(document.activeComponentID, bracketID)
        XCTAssertNil(document.selectedFeature)
        let boreSketch = try await draw(.circle, from: Point2(10, 5), to: Point2(12, 5), in: document)
        await document.beginCommandAndWait(.cut)
        let cut = try XCTUnwrap(document.command)
        XCTAssertEqual(cut.profile, boreSketch)
        XCTAssertEqual(document.commandBodies(for: cut).map(\.id), [bracket.id])
        document.setCommandProfile(coverSketch)
        document.setCommandBody(cover.version, for: .target)
        XCTAssertEqual(document.command?.profile, boreSketch)
        XCTAssertNotEqual(document.command?.target, cover.version)
        document.setCommandBody(bracket.version, for: .target)
        await document.applyCommand { $0.amount = "10 mm" }
        XCTAssertEqual(document.part.active[bracket.id]?.featureId, cut.id)
        XCTAssertEqual(document.part.active[cover.id], cover.version)
        XCTAssertEqual(document.componentOwner(ofFeature: boreSketch), bracketID)
        XCTAssertEqual(document.componentOwner(ofFeature: cut.id), bracketID)
        XCTAssertEqual(document.componentOwner(ofBody: bracket.id), bracketID)
        let bracketVolume = 2_000 - 40 * Double.pi
        check(try currentBody(bracket.id, in: document), volume: bracketVolume, minimum: .zero, maximum: SIMD3(20, 10, 10))

        document.selectFeature(cover.version.featureId)
        XCTAssertEqual(document.activeComponentID, coverID)
        document.editSelected()
        await document.applyCommand { $0.amount = "12 mm" }
        check(try currentBody(cover.id, in: document), volume: 1_200, minimum: SIMD3(32, 0, 0), maximum: SIMD3(42, 10, 12))
        check(try currentBody(bracket.id, in: document), volume: bracketVolume, minimum: .zero, maximum: SIMD3(20, 10, 10))

        let manifest = document.part.package.manifest
        XCTAssertEqual(manifest.components.map(\.name), ["Root", "Bracket", "Cover"])
        let reopened = try await saveAndReopenDocument(document).document
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.package.manifest.components, manifest.components)
        XCTAssertEqual(reopened.part.active, document.part.active)
        XCTAssertEqual(reopened.componentOwner(ofFeature: bracketSketch), bracketID)
        XCTAssertEqual(reopened.componentOwner(ofFeature: cut.id), bracketID)
        XCTAssertEqual(reopened.componentOwner(ofFeature: coverSketch), coverID)
        XCTAssertEqual(reopened.componentOwner(ofFeature: cover.version.featureId), coverID)
        XCTAssertEqual(reopened.componentOwner(ofBody: bracket.id), bracketID)
        XCTAssertEqual(reopened.componentOwner(ofBody: cover.id), coverID)
        check(try currentBody(bracket.id, in: reopened), volume: bracketVolume, minimum: .zero, maximum: SIMD3(20, 10, 10))
        check(try currentBody(cover.id, in: reopened), volume: 1_200, minimum: SIMD3(32, 0, 0), maximum: SIMD3(42, 10, 12))

        reopened.activateComponent(bracketID)
        try await captureIfRequested(reopened)
        reopened.selectBody(bracket.id)
        reopened.chooseExport(.stl)
        let request = try XCTUnwrap(reopened.exportRequest)
        let job = SceneDocument.ExchangeSaveJob(request: request, bodyIDs: [bracket.id], stlMode: .perBody,
                                               review: nil, acknowledged: false)
        reopened.exportRequest = nil
        let stlURL = try temporaryFolder().appendingPathComponent("Bracket.stl")
        let operation = try XCTUnwrap(reopened.exportSelection(job, to: stlURL), reopened.error ?? "")
        await operation.value
        XCTAssertNil(reopened.error)
        let mesh = try BinarySTL(contentsOf: stlURL)
        XCTAssertFalse(mesh.facets.isEmpty)
        XCTAssertEqual(mesh.signedVolume, bracketVolume, accuracy: bracketVolume * 0.001)
        assertDistance(mesh.bounds.minimum, .zero)
        assertDistance(mesh.bounds.maximum, SIMD3<Double>(20, 10, 10))
    }

    @MainActor func testComponentCreationAndRenameUndoPreserveLegacyRootBodiesAndStableIDs() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(8, 6), thickness: 5)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        XCTAssertTrue(document.part.package.manifest.components.isEmpty)
        XCTAssertNil(document.activeComponentID)
        let assembly = try await createComponent("Insert", in: document)
        let added = document.part.package.manifest.components
        let root = try XCTUnwrap(added.first)
        XCTAssertEqual(added.map(\.name), ["Root", "Insert"])
        XCTAssertNotEqual(root.id, assembly)
        XCTAssertNil(document.componentOwner(ofFeature: extrusion.id))
        XCTAssertNil(document.componentOwner(ofBody: stock.id))
        XCTAssertEqual(document.part.active[stock.id], stock.version)

        document.undo()
        XCTAssertTrue(document.part.package.manifest.components.isEmpty)
        XCTAssertNil(document.activeComponentID)
        XCTAssertEqual(document.part.active[stock.id], stock.version)
        document.redo()
        XCTAssertEqual(document.part.package.manifest.components, added)
        XCTAssertEqual(document.part.active[stock.id], stock.version)

        let rename = try XCTUnwrap(document.renameComponent(assembly, to: "Mounting Insert"))
        await rename.value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.componentRows.map(\.name), ["Root", "Mounting Insert"])
        XCTAssertEqual(document.part.package.manifest.components.map(\.id), added.map(\.id))
        document.undo()
        XCTAssertEqual(document.part.package.manifest.components, added)
        document.redo()
        XCTAssertEqual(document.componentRows.map(\.name), ["Root", "Mounting Insert"])
        XCTAssertEqual(document.part.package.manifest.components.map(\.id), added.map(\.id))
        document.activateComponent(nil)
        XCTAssertNil(document.activeComponentID)
        check(try currentBody(stock.id, in: document), volume: 240, minimum: .zero, maximum: SIMD3(8, 6, 5))
    }

    @MainActor func testModernManifestRejectsForeignModelInputsAndAllowsExplicitLinkedInstances() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(size: Point2(20, 10), thickness: 5)
        let (candidate, componentID) = try await history.prepareCreateComponent(name: "Bracket")
        try history.commit(candidate)
        var sketch = try Feature.rectSketch(Point2(3, 3), Point2(8, 6))
        sketch.componentID = componentID
        try await append(sketch, to: history)
        let rootProfile = try XCTUnwrap(extrusion.inputs.first?.producer)
        let top = try await stock.topFace(at: 5, geometry: geometry)
        let valid = history.current.package.manifest
        try valid.validate()

        var explicitRoot = valid
        let rootID = try XCTUnwrap(explicitRoot.components.first?.id)
        let stockIndex = try XCTUnwrap(explicitRoot.features.firstIndex { $0.id == extrusion.id })
        explicitRoot.features[stockIndex].componentID = rootID
        try explicitRoot.validate()
        XCTAssertNil(explicitRoot.componentOwner(ofFeature: extrusion.id))
        XCTAssertNil(explicitRoot.componentOwner(ofBody: stock.id))

        func assertRejected(_ draft: PartManifest, _ input: String, file: StaticString = #filePath, line: UInt = #line) throws {
            XCTAssertThrowsError(try draft.validate(), input, file: file, line: line) {
                XCTAssertTrue($0.localizedDescription.localizedCaseInsensitiveContains("component"),
                              $0.localizedDescription, file: file, line: line)
            }
            let bytes = try JSONEncoder().encode(draft)
            XCTAssertThrowsError(try JSONDecoder().decode(PartManifest.self, from: bytes), input, file: file, line: line)
        }

        var unknown = valid
        let index = try XCTUnwrap(unknown.features.firstIndex { $0.id == sketch.id })
        unknown.features[index].componentID = CADID()
        try assertRejected(unknown, "Unknown component identity")

        let forbidden: [(String, Feature)] = [
            ("Foreign sketch profile", .extrude(rootProfile, distance: 3)),
            ("Foreign cut target", .extrude(sketch.id, distance: 3, mode: .cut, extraInputs: [.target(stock.version)])),
            ("Foreign termination face", .extrude(sketch.id, distance: 5, extent: .toFace, extraInputs: [.face(stock.version, top.key)])),
            ("Component identity substituted for sketch", .extrude(componentID, distance: 3)),
            ("Component identity substituted for body", .extrude(sketch.id, distance: 3, mode: .cut,
                                                                  extraInputs: [.target(BodyVersion(componentID, extrusion.id))])),
            ("Component identity substituted for producer", .extrude(sketch.id, distance: 3, mode: .cut,
                                                                      extraInputs: [.target(BodyVersion(stock.id, componentID))]))
        ]
        for (input, feature) in forbidden {
            var forged = feature
            forged.componentID = componentID
            var draft = valid
            draft.features.append(forged)
            try assertRejected(draft, input)
        }

        var instance = Feature(.bodyInstance(.init(translation: SIMD3(30, 0, 0))), inputs: [.target(stock.version)])
        instance.componentID = componentID
        try await append(instance, to: history)
        let copy = try bodyFor(instance.id, in: history)
        let linked = history.current.package.manifest
        XCTAssertEqual(linked.componentOwner(ofFeature: instance.id), componentID)
        XCTAssertEqual(linked.componentOwner(ofBody: copy.id), componentID)
        XCTAssertNil(linked.componentOwner(ofBody: stock.id))
        XCTAssertEqual(history.current.active[stock.id], stock.version)
        check(copy, volume: 1_000, minimum: SIMD3(30, 0, 0), maximum: SIMD3(50, 10, 5))
        let decoded = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(linked))
        XCTAssertEqual(decoded, linked)
    }

    @MainActor func testNativePartInsertionRemapsNamedOwnersAndKeepsSelectedBodyCopiesInDestination() async throws {
        let (source, rootStock, _) = try await makeStockHistory(size: Point2(10, 6), thickness: 4)
        let (create, sourceComponent) = try await source.prepareCreateComponent(name: "Bracket")
        try source.commit(create)
        var instance = Feature(.bodyInstance(.init(translation: SIMD3(24, 0, 0))), inputs: [.target(rootStock.version)])
        instance.componentID = sourceComponent
        try await append(instance, to: source)
        let sourceCopy = try bodyFor(instance.id, in: source)

        let destination = makeHistory()
        let (existing, destinationComponent) = try await destination.prepareCreateComponent(name: "Bracket")
        try destination.commit(existing)
        let insertion = try await destination.prepareNativeInsertion(source.current, selection: .all,
                                                                     componentID: destinationComponent)
        try destination.commit(insertion)
        let project = destination.current
        let manifest = project.package.manifest
        XCTAssertEqual(manifest.components.map(\.name), ["Root", "Bracket", "Bracket 2"])
        let insertedComponent = try XCTUnwrap(manifest.components.last?.id)
        XCTAssertNotEqual(insertedComponent, sourceComponent)
        XCTAssertNotEqual(insertedComponent, destinationComponent)
        let insertedCopy = try XCTUnwrap(project.bodies.first { manifest.componentOwner(ofBody: $0.id) == insertedComponent })
        XCTAssertNotEqual(insertedCopy.id, sourceCopy.id)
        let insertedRoot = try XCTUnwrap(project.bodies.first { manifest.componentOwner(ofBody: $0.id) == destinationComponent })
        XCTAssertNotEqual(insertedRoot.id, rootStock.id)
        let insertedInstance = try XCTUnwrap(manifest.features.first { $0.id == insertedCopy.version.featureId })
        XCTAssertEqual(insertedInstance.inputs, [.target(insertedRoot.version)])
        check(insertedCopy, volume: 240, minimum: SIMD3(24, 0, 0), maximum: SIMD3(34, 6, 4))

        let single = try await destination.prepareNativeInsertion(source.current, selection: .body(rootStock.id),
                                                                  componentID: destinationComponent)
        try destination.commit(single)
        let final = destination.current
        XCTAssertEqual(final.package.manifest.components, manifest.components)
        let newBody = try XCTUnwrap(final.bodies.first { project.active[$0.id] == nil })
        XCTAssertEqual(final.package.manifest.componentOwner(ofBody: newBody.id), destinationComponent)
        check(newBody, volume: 240, minimum: .zero, maximum: SIMD3(10, 6, 4))
    }

    @MainActor func testComponentVisibilityAndIsolationOnlyChangeViewportFraming() async throws {
        let (history, bracket, bracketExtrusion) = try await makeStockHistory(size: Point2(10, 8), thickness: 4)
        let (_, hiddenFeature) = try await makeStock(in: history, size: Point2(10, 8), origin: Point2(300, 0), thickness: 4)
        let hiddenBody = try bodyFor(hiddenFeature.id, in: history)
        let (create, coverID) = try await history.prepareCreateComponent(name: "Cover")
        try history.commit(create)
        try history.commit(await history.prepareRenameComponent(nil, name: "Bracket"))

        var coverProfile = try Feature.rectSketch(Point2(100, 0), Point2(120, 8))
        coverProfile.componentID = coverID
        var coverExtrusion = Feature.extrude(coverProfile.id, distance: 6)
        coverExtrusion.componentID = coverID
        var hiddenSketch = try Feature.rectSketch(Point2(100, 40), Point2(120, 48))
        hiddenSketch.componentID = coverID
        try await append([coverProfile, coverExtrusion, hiddenSketch], to: history)
        let cover = try bodyFor(coverExtrusion.id, in: history)
        let bracketProfile = try XCTUnwrap(bracketExtrusion.inputs.first?.producer)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }
        document.setBodyVisibility(false, for: [hiddenBody.id])
        document.toggleSketchVisibility(bracketProfile)
        await document.waitUntilIdle()
        document.toggleSketchVisibility(coverProfile.id)
        await document.waitUntilIdle()
        document.toggleSketchVisibility(hiddenSketch.id)
        await document.waitUntilIdle()
        let baseline = document.part.package.manifest

        func checkViewport(bodies: Set<CADID>, sketches: Set<CADID>, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertEqual(Set(document.visibleGeometry.map(\.id)), bodies, file: file, line: line)
            XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), sketches, file: file, line: line)
        }
        let storedBodies: Set<CADID> = [bracket.id, cover.id]
        let storedSketches: Set<CADID> = [bracketProfile, coverProfile.id]
        checkViewport(bodies: storedBodies, sketches: storedSketches)
        document.setComponentVisible(false, for: coverID)
        XCTAssertFalse(document.componentIsVisible(coverID))
        checkViewport(bodies: [bracket.id], sketches: [bracketProfile])
        document.fit()
        assertDistance(document.camera.center, SIMD3<Double>(5, 4, 2))

        document.showAllComponents()
        XCTAssertTrue(document.componentIsVisible(coverID))
        checkViewport(bodies: storedBodies, sketches: storedSketches)
        document.fit()
        assertDistance(document.camera.center, SIMD3<Double>(60, 4, 3))
        let projectCamera = document.camera

        document.activateComponent(coverID)
        document.setComponentVisible(false, for: nil)
        XCTAssertFalse(document.componentIsVisible(nil))
        XCTAssertTrue(document.canIsolateComponent(coverID))
        document.isolateComponent(coverID)
        XCTAssertFalse(document.canIsolateComponent(coverID))
        checkViewport(bodies: [cover.id], sketches: [coverProfile.id])
        assertDistance(document.camera.center, SIMD3<Double>(110, 4, 3))
        XCTAssertLessThan(document.camera.radius, projectCamera.radius)
        XCTAssertEqual(document.part.package.manifest, baseline)
        try await captureIfRequested(document, environmentKey: "MACCAD_COMPONENT_VISIBILITY_SCREENSHOT")

        document.chooseExport(.stl)
        let scope = try XCTUnwrap(document.exportRequest?.scope)
        XCTAssertEqual(Set(scope.visibleBodies.map(\.id)), storedBodies)
        XCTAssertTrue(scope.isolatedBodyIDs.isEmpty)
        document.exportRequest = nil

        document.showAllComponents()
        XCTAssertTrue(document.componentIsVisible(nil))
        XCTAssertEqual(document.camera, projectCamera)
        checkViewport(bodies: storedBodies, sketches: storedSketches)

        document.setComponentVisible(false, for: nil)
        checkViewport(bodies: [cover.id], sketches: [coverProfile.id])
        let url = try temporaryFolder().appendingPathComponent("Component Visibility.maccad")
        await document.saveAndAssert(to: url)
        await document.openPart(url, replacing: true).value
        XCTAssertNil(document.error)
        XCTAssertNil(document.activeComponentID)
        XCTAssertTrue(document.componentIsVisible(nil))
        XCTAssertTrue(document.componentIsVisible(coverID))
        checkViewport(bodies: storedBodies, sketches: storedSketches)
        XCTAssertEqual(document.part.package.manifest.components, baseline.components)
    }

    @MainActor func testSketchOnlyComponentIsolationRestoresPriorHiddenRowsAndCamera() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 8), thickness: 4)
        let (layout, layoutID) = try await history.prepareCreateComponent(name: "Layout")
        try history.commit(layout)
        let (notes, notesID) = try await history.prepareCreateComponent(name: "Notes")
        try history.commit(notes)
        var drawing = try Feature.rectSketch(Point2(100, 30), Point2(120, 50))
        drawing.componentID = layoutID
        var annotation = try Feature.rectSketch(Point2(200, 0), Point2(220, 10))
        annotation.componentID = notesID
        try await append([drawing, annotation], to: history)
        let document = try await openDocument(copyOf: history.current.package)
        defer { document.cancelOperations() }

        document.setComponentVisible(false, for: nil)
        document.setComponentVisible(false, for: layoutID)
        XCTAssertFalse(document.componentIsVisible(layoutID))
        XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), [annotation.id])
        document.fit()
        let priorCamera = document.camera
        XCTAssertTrue(document.canIsolateComponent(layoutID))
        document.isolateComponent(layoutID)
        XCTAssertTrue(document.componentIsVisible(layoutID))
        XCTAssertFalse(document.componentIsVisible(nil))
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), [drawing.id])
        assertDistance(document.camera.center, SIMD3<Double>(110, 40, 0))

        document.exitBodyIsolation()
        XCTAssertFalse(document.componentIsVisible(nil))
        XCTAssertTrue(document.componentIsVisible(layoutID))
        XCTAssertTrue(document.visibleGeometry.isEmpty)
        XCTAssertEqual(document.camera, priorCamera)
        XCTAssertEqual(Set(document.viewportSketches.map(\.reference.profile)), [drawing.id, annotation.id])
        document.showAllComponents()
        XCTAssertEqual(document.visibleGeometry.map(\.id), [stock.id])
    }

    @MainActor private func captureIfRequested(_ document: SceneDocument, environmentKey: String = "MACCAD_COMPONENT_SCREENSHOT") async throws {
        guard let path = ProcessInfo.processInfo.environment[environmentKey] else { return }
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _ in }, save: { nil })
        let window = try XCTUnwrap(controller.window)
        window.appearance = NSAppearance(named: .darkAqua)
        window.orderFrontRegardless()
        defer { window.close() }
        document.orient(.isometric, animated: false)
        document.fit()
        try await Task.sleep(for: .milliseconds(180))
        let content = try XCTUnwrap(window.contentView)
        content.layoutSubtreeIfNeeded()
        let viewport = try XCTUnwrap(document.solidViewport)
        viewport.update(increasedContrast: false, light: false)
        let model = try await ViewportPNG.image(viewport.pngSnapshot(), resolution: .viewport)
        let slot = try XCTUnwrap(viewport.superview)
        let modelFrame = NSImageView(frame: viewport.frame)
        modelFrame.imageScaling = .scaleAxesIndependently
        modelFrame.image = NSImage(cgImage: model, size: viewport.bounds.size)
        slot.addSubview(modelFrame, positioned: .above, relativeTo: viewport)
        viewport.isHidden = true
        defer { modelFrame.removeFromSuperview(); viewport.isHidden = false }
        let bitmap = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
    }

    @MainActor private func createComponent(_ name: String, in document: SceneDocument) async throws -> CADID {
        let operation = try XCTUnwrap(document.createComponent(named: name))
        await operation.value
        XCTAssertNil(document.error)
        let id = try XCTUnwrap(document.activeComponentID)
        XCTAssertEqual(document.componentRows.first { $0.id == id }?.name, name)
        return id
    }

    @MainActor private func draw(_ tool: SketchTools.Tool, from first: Point2, to second: Point2,
                                 in document: SceneDocument) async throws -> CADID {
        document.beginSketch(plane: .xy)
        let id = try XCTUnwrap(document.sketch?.id)
        document.sketchTools.choose(tool)
        document.sketchTools.placePrimitivePoint(.init(point: first), in: document)
        document.sketchTools.placePrimitivePoint(.init(point: second), in: document)
        try await waitUntil { !document.isSolvingSketchDraft && document.sketch?.draft.entities.isEmpty == false }
        await document.finishSketchAndWait()
        XCTAssertNil(document.error)
        XCTAssertNil(document.sketch)
        XCTAssertNotNil(document.part.sketches[id])
        return id
    }

    @MainActor private func extrude(_ profile: CADID, distance: Int, in document: SceneDocument) async throws -> EvaluatedBody {
        document.selectFeature(profile)
        await document.beginCommandAndWait(.extrude)
        let command = try XCTUnwrap(document.command)
        XCTAssertEqual(command.profile, profile)
        await document.applyCommand {
            $0.mode = .newBody
            $0.amount = "\(distance) mm"
        }
        return try bodyFor(command.id, in: document.part)
    }

    @MainActor private func currentBody(_ id: CADID, in document: SceneDocument) throws -> EvaluatedBody {
        try XCTUnwrap(document.part.bodies.first { $0.id == id })
    }

    private func check(_ body: EvaluatedBody, volume: Double, minimum: SIMD3<Double>, maximum: SIMD3<Double>,
                       file: StaticString = #filePath, line: UInt = #line) {
        let properties = body.scene.properties
        XCTAssertEqual(properties.solidCount, 1, file: file, line: line)
        XCTAssertEqual(properties.volume, volume, accuracy: 1e-7, file: file, line: line)
        assertBounds(properties, min: minimum, max: maximum, accuracy: 1e-8, file: file, line: line)
    }
}
