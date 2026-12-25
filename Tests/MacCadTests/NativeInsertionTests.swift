import Foundation
import MacCadPersistence
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class NativeInsertionTests: XCTestCase {
    @MainActor func testNativeInsertionDoesNotBorrowAParameterFromAnOlderCopyOfTheDocument() async throws {
        let service = geometry
        let (sourceHistory, original, extrusion) = try await makeStockHistory(size: Point2(20, 10), thickness: 5,
                                                                             geometry: service)
        try await edit(sourceHistory) { package in
            package.manifest.setParameters([try parameter("stock_depth", "5 mm")])
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == extrusion.id })
            package.manifest.features[index].expressions = [.init(field: .amount, formula: try ParameterFormula("stock_depth", unit: .mm))]
        }
        let sharedID = try XCTUnwrap(sourceHistory.current.package.manifest.parameterIdentity(named: "stock_depth"))
        let receiving = makeHistory(geometry: service)
        var earlier = sourceHistory.current.package
        earlier.manifest.reidentify(CADID())
        try await receiving.reopen(earlier)
        let before = receiving.current

        try await setParameters([], in: sourceHistory, checkDownstream: false)
        XCTAssertEqual(sourceHistory.current.states[extrusion.id]?.title, "Blocked")
        let candidate = try await receiving.prepareNativeInsertion(sourceHistory.current, selection: .all)
        let copiedManifest = candidate.result.package.manifest, copied = try XCTUnwrap(copiedManifest.features.last)
        let missingID = try XCTUnwrap(copied.expressions.first?.formula.parameterBindings?["stock_depth"])
        XCTAssertNotEqual(missingID, sharedID); XCTAssertNil(copiedManifest.parameterName(for: missingID))
        XCTAssertEqual(copiedManifest.parameterIdentity(named: "stock_depth"), sharedID)
        XCTAssertEqual(candidate.result.states[copied.id]?.title, "Blocked")
        XCTAssertEqual(candidate.result.active, before.active)
        try compare(try XCTUnwrap(candidate.result.versions[original.version]), original)

        try receiving.commit(candidate)
        let reopened = try await roundTrip(receiving, named: "Copied Lost Parameter.maccad")
        XCTAssertEqual(reopened.states[copied.id]?.title, "Blocked")
        XCTAssertEqual(reopened.package.manifest.features.last?.expressions.first?.formula.parameterBindings?["stock_depth"], missingID)
        receiving.open(reopened)
        var repaired = reopened.package
        try repaired.manifest.rebindMissingParameter(missingID, to: sharedID)
        let rebuilt = try await receiving.prepareParameterEdit(repaired)
        XCTAssertEqual(rebuilt.result.states[copied.id], .valid)
        let repairedBody = try XCTUnwrap(rebuilt.result.bodies.first { $0.version.featureId == copied.id })
        try compare(repairedBody, original)
        XCTAssertEqual(rebuilt.result.active[original.id], original.version)
    }

    @MainActor func testNativeInsertionTwiceRemapsMachiningAndKeepsParametersIndependent() async throws {
        let service = geometry
        let (stock, sourceBody) = try await machinedPlate(geometry: service)
        XCTAssertTrue(try stock.setBodyDensity(2700, for: [sourceBody.id]))
        let sourceURL = try temporaryFolder().appendingPathComponent("Machined Plate.maccad")
        try await NativePackage.save(stock.current.package, to: sourceURL)
        let (destination, originalBody, _) = try await makeStockHistory(size: Point2(4, 6), origin: Point2(-30, 0),
                                                                      thickness: 4, geometry: service)
        try await edit(destination) { $0.manifest.displayLengthUnit = .inch }
        try await setParameters(try [parameter("sheet_thickness", "16 mm"), parameter("sheet_thickness_2", "4 mm"),
                                     parameter("bore_size", "9 mm")], in: destination)
        let original = destination.current, source = try await destination.prepareOpen(NativePackage.open(sourceURL))
        let sourceFeatures = source.package.manifest.features

        let first = try await destination.prepareNativeInsertion(source, selection: .body(sourceBody.id))
        let stale = try await destination.prepareNativeInsertion(source, selection: .all)
        XCTAssertEqual(destination.current.package.manifest, original.package.manifest)
        let inserted = try XCTUnwrap(first.result.bodies.first { $0.id != originalBody.id })
        XCTAssertNotEqual(inserted.id, sourceBody.id)
        XCTAssertEqual(first.result.package.manifest.bodies.first { $0.id == inserted.id }?.densityKgM3, 2700)
        try compare(inserted, sourceBody)
        XCTAssertEqual(first.result.package.manifest.documentId, original.package.manifest.documentId)
        XCTAssertEqual(first.result.package.manifest.displayLengthUnit, .inch)
        XCTAssertEqual(first.result.package.manifest.features.prefix(original.package.manifest.features.count),
                       original.package.manifest.features[...])
        try destination.commit(first)
        XCTAssertThrowsError(try destination.commit(stale))
        let second = try await destination.prepareNativeInsertion(source, selection: .all)
        let secondBody = try XCTUnwrap(second.result.bodies.first { $0.id != originalBody.id && $0.id != inserted.id })
        try compare(secondBody, sourceBody)
        try destination.commit(second)

        let features = Array(destination.current.package.manifest.features.dropFirst(original.package.manifest.features.count))
        let firstBranch = Array(features.prefix(sourceFeatures.count)), secondBranch = Array(features.suffix(sourceFeatures.count))
        let sourceIDs = Set(sourceFeatures.map(\.id)), copiedIDs = Set(features.map(\.id))
        XCTAssertTrue(sourceIDs.isDisjoint(with: copiedIDs)); XCTAssertEqual(copiedIDs.count, 2 * sourceIDs.count)
        XCTAssertEqual(firstBranch.sorted { $0.id < $1.id }.map(\.name), sourceFeatures.sorted { $0.id < $1.id }.map(\.name))
        guard case .sketch(let originalSketch) = sourceFeatures[0].parameters,
              case .sketch(let copiedSketch) = firstBranch[0].parameters,
              case .sketch(let otherSketch) = secondBranch[0].parameters else { return XCTFail("Expected copied editable sketches.") }
        let authored = Set(originalSketch.entities.map(\.id) + originalSketch.constraints.map(\.id))
        let copied = Set(copiedSketch.entities.map(\.id) + copiedSketch.constraints.map(\.id))
        let other = Set(otherSketch.entities.map(\.id) + otherSketch.constraints.map(\.id))
        XCTAssertTrue(authored.isDisjoint(with: copied) && copied.isDisjoint(with: other))
        XCTAssertEqual(copiedSketch.entities.sorted { $0.id < $1.id }.map(\.curve),
                       originalSketch.entities.sorted { $0.id < $1.id }.map(\.curve))
        let oldNamed = try XCTUnwrap(firstBranch.first { $0.parameters.title == "Extrude" })
        let thickness = try XCTUnwrap(oldNamed.expressions.first?.formula.references().first)
        let all = try XCTUnwrap(destination.current.package.manifest.parameters)
        let transitive = try XCTUnwrap(all.first { $0.name == thickness }?.formula.references().first)
        XCTAssertFalse(["sheet_thickness", "sheet_thickness_2"].contains(transitive))
        let copiedManifest = destination.current.package.manifest
        let copiedDepth = try XCTUnwrap(copiedManifest.parameterIdentity(named: thickness))
        let copiedThickness = try XCTUnwrap(copiedManifest.parameterIdentity(named: transitive))
        let secondDepthFormula = try XCTUnwrap(secondBranch.first { $0.parameters.title == "Extrude" }?.expressions.first?.formula)
        let secondDepth = try XCTUnwrap(secondDepthFormula.parameterBindings?.values.first)
        XCTAssertEqual(oldNamed.expressions.first?.formula.parameterBindings, [thickness: copiedDepth])
        XCTAssertEqual(all.first { $0.name == thickness }?.formula.parameterBindings, [transitive: copiedThickness])
        XCTAssertNotEqual(copiedDepth, secondDepth)
        XCTAssertFalse(source.package.manifest.parameterNamesByID.keys.contains(copiedDepth))
        XCTAssertEqual(copiedManifest.parameterIdentity(named: "sheet_thickness"),
                       original.package.manifest.parameterIdentity(named: "sheet_thickness"))
        let firstHole = try XCTUnwrap(firstBranch.first { $0.parameters.title == "Hole" })
        let firstBore = try XCTUnwrap(firstHole.expressions.first?.formula.references().first)
        XCTAssertNotEqual(firstBore, "bore_size")

        destination.undo()
        XCTAssertNil(destination.current.active[secondBody.id])
        destination.redo()
        XCTAssertEqual(destination.current.active[secondBody.id], secondBody.version)
        let updated = try all.map { original in
            if original.name == transitive { return try parameter(transitive, "10 mm") }
            if original.name == firstBore { return try parameter(firstBore, "8 mm") }
            return original
        }
        try await setParameters(updated, in: destination, checkDownstream: true)
        let reopened = try await roundTrip(destination, named: "Two Editable Copies.maccad")
        let edited = try XCTUnwrap(reopened.versions[inserted.version])
        XCTAssertEqual(edited.scene.properties.maximum.z, 12, accuracy: 1e-7)
        XCTAssertNotEqual(edited.scene.properties.volume, inserted.scene.properties.volume)
        try compare(XCTUnwrap(reopened.versions[secondBody.version]), secondBody)
        try compare(XCTUnwrap(reopened.versions[originalBody.version]), originalBody)
        XCTAssertEqual(reopened.states[try XCTUnwrap(firstBranch.last).id], .valid)
        XCTAssertEqual(reopened.package.manifest.parameterIdentity(named: thickness), copiedDepth)
        XCTAssertEqual(reopened.package.manifest.parameterIdentity(named: transitive), copiedThickness)
        let untouchedSource = try await NativePackage.open(sourceURL)
        XCTAssertEqual(untouchedSource.manifest.features, sourceFeatures)
    }

    @MainActor func testNativeAssemblyInsertionPreservesJointClockingHiddenSTEPAndSharedPayload() async throws {
        let service = geometry
        let (sourceHistory, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse,
                                                                geometry: service)
        let (_, extrusion) = try await makeStock(in: sourceHistory, size: Point2(20, 10), origin: Point2(70, 0), thickness: 4)
        let runner = try bodyFor(extrusion.id, in: sourceHistory)
        let box = try await service.box(width: 6, depth: 4, height: 2)
        let placedStop = try await service.transform(box, by: .init(translation: SIMD3(7, 3, 7)))
        let (stop, _) = try await addImportedBody(placedStop, name: "Hidden Stop", rgba: [0.8, 0.3, 0.1, 1],
                                                  to: sourceHistory, geometry: service)
        XCTAssertTrue(try sourceHistory.setBodyVisibility(false, for: [stop.bodyId]))
        let parent = try await anchor(base, normal: SIMD3(0, 0, 1), using: service)
        let child = try await anchor(runner, normal: SIMD3(0, 0, -1), using: service)
        let slider = try AssemblyJoint(name: "Travel", kind: .slider, parent: parent, child: child, position: 12, maximum: 12)
        try sourceHistory.commit(await sourceHistory.prepareAssemblyJoints([slider]))
        let source = sourceHistory.current, destination = makeHistory(geometry: service)
        do {
            _ = try await destination.prepareNativeInsertion(source, selection: .body(runner.id))
            XCTFail("A single joint endpoint cannot be inserted without the assembly.")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("joint"), error.localizedDescription)
        }
        try destination.commit(await destination.prepareNativeInsertion(source, selection: .all))
        let first = destination.current, copied = try XCTUnwrap(first.package.manifest.assemblyJoints.first)
        XCTAssertNotEqual(copied.id, slider.id); XCTAssertNotEqual(copied.parent.bodyID, slider.parent.bodyID)
        XCTAssertNotEqual(copied.child.bodyID, slider.child.bodyID); XCTAssertNotNil(copied.parent.clockingEdgeKey)
        XCTAssertNotNil(copied.child.clockingEdgeKey); XCTAssertEqual(copied.position, 12)
        let copiedRunner = try XCTUnwrap(first.assembledBodies.first { $0.id == copied.child.bodyID })
        let originalRunner = try XCTUnwrap(source.assembledBody(runner.version))
        try compare(copiedRunner, originalRunner)
        let stopRecord = try XCTUnwrap(first.package.manifest.bodies.first { !$0.visible })
        let samples = try await AssemblyInterference.checkTravel(from: 0, to: 12, moving: [copied.child.bodyID], using: service) { value in
            let result = try await AssemblyJoint.solve([copied.withPosition(value)], in: first, using: service)
            return first.bodies.map { result.bodies[$0.id] ?? $0 }
        }
        XCTAssertEqual(samples.map { $0.report.overlaps.count }, [0, 0, 1, 0, 0])
        let interference = try XCTUnwrap(samples.dropFirst(2).first?.report.overlaps.first)
        XCTAssertEqual(Set([interference.firstBodyID, interference.secondBodyID]), [stopRecord.id, copied.child.bodyID])
        XCTAssertEqual(interference.volume, 48, accuracy: 1e-7)

        try destination.commit(await destination.prepareNativeInsertion(source, selection: .all))
        XCTAssertEqual(destination.current.package.manifest.payloads.count, 1)
        XCTAssertEqual(destination.current.package.geometry.count, 1)
        let imports = destination.current.package.manifest.features.filter { $0.parameters.title == "Import STEP" }
        XCTAssertEqual(imports.count, 2)
        let remove = try XCTUnwrap(imports.first)
        try await edit(destination, deletingOrSuppressing: remove.id) { SceneDocument.remove(remove, from: &$0) }
        let reopened = try await roundTrip(destination, named: "Reused Slide.maccad")
        XCTAssertEqual(reopened.package.manifest.assemblyJoints.count, 2)
        XCTAssertTrue(reopened.assembly.diagnostics.isEmpty)
        XCTAssertEqual(reopened.package.manifest.payloads.count, 1); XCTAssertEqual(reopened.bodies.count, 5)
        XCTAssertEqual(reopened.bodies.filter { $0.rgba == [0.8, 0.3, 0.1, 1] }.count, 1)
    }

    @MainActor func testNativeInsertionReplaysOnlyAClosedEditableFittedGroup() async throws {
        let service = geometry, source = makeHistory(geometry: service)
        try await setParameters(try [parameter("plate_depth", "source_depth * 2"), parameter("source_depth", "2.5 mm"),
                                     parameter("other_depth", "3 mm")], in: source)
        let profile = try await add(Feature.rectSketch(.zero, Point2(20, 10), name: "Group Profile"), to: source)
        let stockRow = try await add(Feature.extrude(profile.id, distance: 5, name: "Group Stock", expressions: [
            .init(field: .amount, formula: .init("plate_depth", unit: .mm))
        ]), to: source)
        let stock = try bodyFor(stockRow.id, in: source)
        let fitRow = try await add(.fittedPart(.init(kind: .sleeve, clearance: 2, thickness: 2)),
                                   inputs: [.target(stock.version)], name: "Group Sleeve", to: source)
        let sleeve = try bodyFor(fitRow.id, in: source)
        let otherProfile = try await add(Feature.rectSketch(Point2(60, 0), Point2(64, 5), name: "Unrelated Profile"), to: source)
        let otherRow = try await add(Feature.extrude(otherProfile.id, distance: 3, name: "Unrelated Stock", expressions: [
            .init(field: .amount, formula: .init("other_depth", unit: .mm))
        ]), to: source)
        let other = try bodyFor(otherRow.id, in: source), original = source.current

        let (destination, existing, _) = try await makeStockHistory(size: Point2(4, 5), origin: Point2(-30, 0),
                                                                   thickness: 2, geometry: service)
        try await setParameters(try [parameter("plate_depth", "13 mm"), parameter("source_depth", "9 mm")], in: destination)
        let baseline = destination.current.package.manifest
        do {
            _ = try await destination.prepareNativeInsertion(original, selection: .bodies([sleeve.id, other.id]))
            XCTFail("A selected group cannot omit the active stock used by its fitted sleeve.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Group Sleeve"), error.localizedDescription)
        }
        XCTAssertEqual(destination.current.package.manifest, baseline)

        let candidate = try await destination.prepareNativeInsertion(original, selection: .bodies([stock.id, sleeve.id]))
        XCTAssertEqual(destination.current.package.manifest, baseline)
        XCTAssertEqual(candidate.result.active.count, 3)
        let copies = Array(candidate.result.package.manifest.features.dropFirst(baseline.features.count))
        XCTAssertEqual(copies.map(\.name), [profile.name, stockRow.name, fitRow.name])
        XCTAssertTrue(Set(copies.map(\.id)).isDisjoint(with: original.package.manifest.features.map(\.id)))
        let link = try XCTUnwrap(candidate.result.fitFollowLinks.first)
        XCTAssertTrue(Set([link.source.bodyId, link.child.bodyId]).isDisjoint(with: original.active.keys))
        let copiedStock = try XCTUnwrap(candidate.result.assembledBody(link.source))
        let copiedSleeve = try XCTUnwrap(candidate.result.assembledBody(link.child))
        try compare(copiedStock, stock)
        try compare(copiedSleeve, sleeve)
        let copiedStockRow = try XCTUnwrap(copies.first { $0.name == stockRow.name })
        let copiedParameter = try XCTUnwrap(copiedStockRow.expressions.first?.formula.references().first)
        XCTAssertNotEqual(copiedParameter, "plate_depth")
        let copiedDefinition = try XCTUnwrap(candidate.result.package.manifest.parameters?.first { $0.name == copiedParameter })
        let copiedSourceDepth = try XCTUnwrap(copiedDefinition.formula.references().first)
        XCTAssertNotEqual(copiedSourceDepth, "source_depth")
        XCTAssertEqual(try candidate.result.package.manifest.parameterValues()[copiedSourceDepth]?.value, 2.5)
        XCTAssertNil(try candidate.result.package.manifest.parameterValues()["other_depth"])

        try destination.commit(candidate)
        XCTAssertEqual(destination.current.package.manifest.revision, baseline.revision + 1)
        destination.undo()
        XCTAssertEqual(Set(destination.current.active.keys), [existing.id])
        XCTAssertEqual(destination.current.package.manifest.features, baseline.features)
        XCTAssertEqual(destination.current.package.manifest.parameters, baseline.parameters)
        destination.redo()
        let definitions = try XCTUnwrap(destination.current.package.manifest.parameters)
        try await setParameters(try definitions.map { $0.name == copiedParameter ? try parameter(copiedParameter, "8 mm") : $0 },
                                in: destination)
        let edited = destination.current, editedStock = try XCTUnwrap(edited.assembledBody(link.source))
        let editedSleeve = try XCTUnwrap(edited.assembledBody(link.child))
        XCTAssertEqual(editedStock.scene.properties.maximum.z, 8, accuracy: 1e-7)
        XCTAssertEqual(editedSleeve.scene.properties.volume, 2016, accuracy: 1e-6)
        XCTAssertEqual(try edited.package.manifest.parameterValues()["plate_depth"]?.value, 13)
        try compare(XCTUnwrap(edited.assembledBody(existing.version)), existing)
        XCTAssertEqual(source.current.package.manifest, original.package.manifest)

        let folder = try temporaryFolder(), url = folder.appendingPathComponent("Larger Fixture.maccad")
        try await NativePackage.save(original.package, to: url)
        let document = try makeDocument(geometry: service, recoveryRoot: folder)
        defer { document.cancelOperations() }
        let editorBaseline = document.part.package.manifest
        await (try XCTUnwrap(document.beginNativeInsertion(from: url))).value
        document.setNativeInsertionSelection(.bodies([stock.id, sleeve.id]))
        await (try XCTUnwrap(document.previewNativeInsertion())).value
        XCTAssertTrue(document.canApplyNativeInsertion, document.error ?? "")
        XCTAssertEqual(document.nativeInsertionPreviewBodies.count, 2)
        document.setNativeInsertionSelection(.bodies([]))
        XCTAssertFalse(document.canPreviewNativeInsertion); XCTAssertFalse(document.canApplyNativeInsertion)
        XCTAssertTrue(document.nativeInsertionPreviewBodies.isEmpty)
        XCTAssertEqual(document.part.package.manifest, editorBaseline)
        document.cancelNativeInsertion()
    }

    @MainActor func testNativeInsertionEditorStagesAndCancelsBeforeOneUndoableApply() async throws {
        let service = geometry
        let (source, first, _) = try await makeStockHistory(size: Point2(15, 10), thickness: 3, geometry: service)
        _ = try await makeStock(in: source, size: Point2(8, 9), origin: Point2(18, 0), thickness: 2)
        let folder = try temporaryFolder(), url = folder.appendingPathComponent("Reusable Plate.maccad")
        try await NativePackage.save(source.current.package, to: url)
        let document = try makeDocument(geometry: service, recoveryRoot: folder)
        defer { document.cancelOperations() }
        let baseline = document.part.package.manifest, camera = document.camera
        XCTAssertEqual(CommandSearch.Command.matching("Insert Reusable Part", in: document).first, .insertReusablePart)

        let loading = try XCTUnwrap(document.beginNativeInsertion(from: url))
        await loading.value
        XCTAssertNil(document.error); XCTAssertNotNil(document.nativeInsertion)
        XCTAssertFalse(document.canStartFeature)
        document.setNativeInsertionSelection(.body(first.id))
        let preview = try XCTUnwrap(document.previewNativeInsertion())
        await preview.value
        XCTAssertTrue(document.canApplyNativeInsertion, document.error ?? "")
        XCTAssertEqual(document.visibleGeometry.count, 1); XCTAssertEqual(document.part.package.manifest, baseline)
        document.cancelNativeInsertion()
        XCTAssertNil(document.nativeInsertion); XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.camera, camera)

        await (try XCTUnwrap(document.beginNativeInsertion(from: url))).value
        document.setNativeInsertionSelection(.all)
        await (try XCTUnwrap(document.previewNativeInsertion())).value
        XCTAssertTrue(document.canApplyNativeInsertion, document.error ?? "")
        document.applyNativeInsertion()
        XCTAssertEqual(document.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(document.part.assembledBodies.count, 2)
        document.undo()
        XCTAssertTrue(document.part.assembledBodies.isEmpty)
        document.redo()
        XCTAssertEqual(document.part.assembledBodies.count, 2)
    }

    @MainActor func testLibraryEntryCapturesThumbnailAndPreviewsOneCopyAtTheGroundDrop() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(size: Point2(12, 10), thickness: 4, geometry: service)
        let source = try await openDocument(copyOf: history.current.package, geometry: service)
        let destination = try makeDocument(geometry: service)
        defer { source.cancelOperations(); destination.cancelOperations() }
        let sourceManifest = source.part.package.manifest
        let capture = try await source.captureLibraryPart(bodyID: stock.id), png = try XCTUnwrap(capture.thumbnail)
        XCTAssertEqual(Array(png.prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        let store = ComponentLibraryStore(root: try temporaryFolder())
        let entry = try await store.add(name: "Adjustable Plate", package: capture.package, thumbnail: png)
        XCTAssertEqual(source.part.package.manifest, sourceManifest)
        XCTAssertEqual(CommandSearch.Command.matching("Part Library", in: destination).first, .partLibrary)
        let drag = PartLibraryWindow.dragItem(for: entry.id), type = PartLibraryWindow.entryDragType
        XCTAssertEqual(drag.types, [type])
        XCTAssertEqual(PartLibraryWindow.draggedEntryID(drag.data(forType: type)), entry.id)
        XCTAssertNil(PartLibraryWindow.draggedEntryID(Data(repeating: 0, count: 37)))

        let baseline = destination.part.package.manifest, target = SIMD3<Double>(12, 20, 0)
        let size = CGSize(width: 800, height: 640)
        var camera = Camera()
        camera.projection = .perspective
        let matrix = camera.matrix(aspect: Float(size.width / size.height), projection: .orthographic, relativeTo: camera.center)
        let cursor = try XCTUnwrap(camera.screenPoint(target, matrix: matrix, size: size))
        let drawableSize = CGSize(width: size.width * 2, height: size.height * 2)
        let placement = try XCTUnwrap(DrawableViewport.libraryGroundPoint(under: cursor, size: size, drawableSize: drawableSize,
                                                                         split: 0.05, camera: camera))
        XCTAssertEqual(placement.x, target.x, accuracy: 1e-5); XCTAssertEqual(placement.y, target.y, accuracy: 1e-5)
        XCTAssertEqual(placement.z, 0, accuracy: 1e-7)
        camera.angles = Camera.Orientation.front.angles
        camera.projection = .orthographic
        XCTAssertNil(DrawableViewport.libraryGroundPoint(under: cursor, size: size, drawableSize: drawableSize, split: nil, camera: camera))
        await (try XCTUnwrap(destination.beginLibraryInsertion(entry, at: placement))).value
        let preview = try XCTUnwrap(destination.nativeInsertionPreviewBodies.first)
        XCTAssertTrue(destination.canApplyNativeInsertion, destination.error ?? "")
        XCTAssertEqual(preview.scene.properties.minimum.x, placement.x, accuracy: 1e-7)
        XCTAssertEqual(preview.scene.properties.minimum.y, placement.y, accuracy: 1e-7)
        XCTAssertEqual(destination.part.package.manifest, baseline)
        destination.cancelNativeInsertion()
        XCTAssertEqual(destination.part.package.manifest, baseline)

        await (try XCTUnwrap(destination.beginLibraryInsertion(entry))).value
        destination.applyNativeInsertion()
        XCTAssertEqual(destination.part.package.manifest.revision, baseline.revision + 1)
        let inserted = try XCTUnwrap(destination.part.bodies.first)
        XCTAssertNotEqual(inserted.id, stock.id)
        try await store.remove(id: entry.id)
        XCTAssertEqual(destination.part.active[inserted.id], inserted.version)
        destination.undo()
        XCTAssertTrue(destination.part.active.isEmpty)
        destination.redo()
        XCTAssertEqual(destination.part.active[inserted.id], inserted.version)
    }

    @MainActor func testReusableExamplesReplaySweepPatternSplitAndMachining() async throws {
        let service = geometry, examples = examplesDirectory
        for name in ["06 Modular Pin Fixture", "08 Split Transition Duct", "11 Tangent Spline Tube", "13 Face-Offset Fixture"] {
            let destination = makeHistory(geometry: service), url = examples.appendingPathComponent(name + ".maccad")
            let source = try await destination.prepareOpen(NativePackage.open(url))
            do {
                let candidate = try await destination.prepareNativeInsertion(source, selection: .all)
                XCTAssertEqual(candidate.result.bodies.count, source.bodies.count, name)
                XCTAssertEqual(candidate.result.package.manifest.features.map(\.parameters.title),
                               source.package.manifest.features.map(\.parameters.title), name)
                XCTAssertEqual(candidate.result.states.values.filter { $0 == .valid }.count,
                               source.states.values.filter { $0 == .valid }.count, name)
            } catch {
                XCTFail("\(name) failed to insert. \(error.localizedDescription)")
            }
        }
    }

    @MainActor func testInsertionKeepsSuppressedStockAndItsMachiningRepairable() async throws {
        let service = geometry
        let (source, result) = try await machinedPlate(geometry: service)
        let expected = source.current
        let upstream = try XCTUnwrap(expected.package.manifest.features.first { $0.parameters.title == "Extrude" })
        _ = try await makeStock(in: source, size: Point2(3, 3), origin: Point2(-40, 0), thickness: 2)
        try await edit(source, deletingOrSuppressing: upstream.id) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == upstream.id })
            package.manifest.features[index].enabled = false
        }
        let destination = makeHistory(geometry: service)
        try destination.commit(await destination.prepareNativeInsertion(source.current, selection: .all))
        let copiedStock = try XCTUnwrap(destination.current.package.manifest.features.first { $0.parameters.title == "Extrude" })
        let copiedFinish = try XCTUnwrap(destination.current.package.manifest.features.first { $0.parameters.title == "Fillet" })
        let reserved = try XCTUnwrap(copiedStock.outputs.first?.bodyId)
        XCTAssertEqual(destination.current.states[copiedStock.id], .suppressed)
        XCTAssertNil(destination.current.active[reserved])
        XCTAssertEqual(destination.current.states[copiedFinish.id]?.title, "Blocked")
        try await editFeature(copiedStock.id, in: destination, checkDownstream: true) { $0.enabled = true }
        let restored = try XCTUnwrap(destination.current.versions[BodyVersion(reserved, copiedFinish.id)])
        XCTAssertEqual(destination.current.states[copiedFinish.id], .valid)
        try compare(restored, result)
    }

    @MainActor func testInsertedComponentArrayKeepsItsSpacingAndOneSharedFamily() async throws {
        let service = geometry
        let (source, stock, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 4, geometry: service)
        let family = CADID()
        for index in 1...2 {
            let (create, component) = try await source.prepareCreateComponent(name: "Plate \(index + 1)")
            try source.commit(create)
            var occurrence = Feature(.bodyInstance(.init()), inputs: [.target(stock.version)], componentID: component)
            occurrence.instanceFamily = family
            try await append(occurrence, to: source)
            let placement = ComponentPlacement(translation: SIMD3(Double(index) * 83, 0, 0))
            try source.commit(await source.prepareComponentPlacement(component, placement: placement))
        }
        let origins: [SIMD3<Double>?] = [nil, SIMD3(5, 60, 0)]
        for origin in origins {
            let candidate = try await makeHistory(geometry: service).prepareNativeInsertion(source.current, selection: .all,
                                                                                           libraryOrigin: origin)
            let families = candidate.result.package.manifest.features.compactMap(\.instanceFamily)
            XCTAssertEqual(families.count, 2); XCTAssertEqual(Set(families).count, 1); XCTAssertFalse(families.contains(family))
            let positions = candidate.result.assembledBodies.map { $0.scene.properties.minimum.x }.sorted()
            XCTAssertEqual(positions.count, 3)
            for (index, position) in positions.enumerated() {
                XCTAssertEqual(position, (origin?.x ?? 0) + Double(index) * 83, accuracy: 1e-6)
            }
        }
    }

    @MainActor func testInsertionKeepsFaceFinishesOnFlatAndCurvedFaces() async throws {
        let service = geometry
        let (source, body) = try await machinedPlate(geometry: service)
        let mesh = body.scene.mesh, top = try await body.topFace(at: 8, geometry: service).key
        let wall = try XCTUnwrap(mesh.cylindricalFaceKeys.sorted().first), bore = try XCTUnwrap(mesh.faceReferences[wall])
        XCTAssertTrue(try source.setFaceFinish(.steel, on: body.id, reference: top))
        XCTAssertTrue(try source.setFaceFinish(.brass, on: body.id, reference: bore))
        let origins: [SIMD3<Double>?] = [nil, SIMD3(90, 0, 0)]
        for origin in origins {
            let candidate = try await makeHistory(geometry: service).prepareNativeInsertion(source.current, selection: .all,
                                                                                           libraryOrigin: origin)
            let copy = try firstBody(in: candidate.result), copied = copy.scene.mesh
            let record = try XCTUnwrap(candidate.result.package.manifest.bodies.first { $0.id == copy.id })
            XCTAssertEqual(record.faceFinishes.count, 2)
            for (key, finish) in record.faceFinishes {
                let ordinal = try XCTUnwrap(copied.faceOrdinal(for: copied.preferredFaceReference(key)))
                let actual = try await service.measure(copy.scene.solid, key: "", kind: .area, meshOrdinal: ordinal)
                let expected = try await service.measure(body.scene.solid, key: finish == .steel ? top : bore, kind: .area)
                XCTAssertEqual(actual.0, expected.0, accuracy: 1e-6)
                assertDistance(actual.1, expected.1 + (origin ?? .zero), accuracy: 1e-5)
            }
        }
    }

    @MainActor func testInsertionKeepsSamePurchaseOnAPointPattern() async throws {
        let (source, stock, _) = try await makeStockHistory(size: Point2(4, 2), thickness: 3)
        let points = [Point2.zero, Point2(12, 2)].map { SketchEntity(.point($0)) }
        let layout = try await add(Feature.sketch(SketchDraft(entities: points)), to: source)
        try await add(.pointPattern(.init(centers: points.map(\.id), samePurchase: true)),
                      inputs: [.target(stock.version), .profile(layout.id)], to: source)
        let candidate = try await makeHistory().prepareNativeInsertion(source.current, selection: .all)
        guard case .pointPattern(let copied)? = candidate.result.package.manifest.features.last?.parameters else {
            return XCTFail("Missing inserted point pattern.")
        }
        XCTAssertTrue(copied.samePurchase)
    }

    @MainActor func testInsertionRemapsSurfaceMatchesAndPinnedPaths() async throws {
        let service = geometry, source = makeHistory(geometry: service)
        let panel = try SurfaceDesign.network([[[-30, 0, 0], [-30, 30, 0]], [[0, 0, 0], [0, 30, 0]]])
        let master = try await add(.spatial(.surface(panel)), inputs: [], to: source)
        var driven = try SurfaceDesign.network([[[0, 0, 0], [0, 30, 0]], [[30, 0, 0], [30, 30, 0]]])
        driven.matches = [.init(featureID: master.id, edge: .uStart, sourceEdge: .uEnd, continuity: .G1)]
        try await add(.spatial(.surface(driven)), inputs: [.featureSource(master.id)], to: source)
        let path = SpatialSketch([.init([-15, 15, 0]), .init([-15, 15, 40])], smooth: false, constraints: [
            .init(.fixed, stations: [1], point: [-15, 15, 0], pin: .init(source: master.id, u: 0.5, v: 0.5)),
            .init(.fixed, stations: [2], point: [-15, 15, 40])
        ])
        let route = try await add(.spatial(.path(path)), inputs: [.featureSource(master.id)], to: source)
        try await add(.spatial(.loft(.init(width: 4))), inputs: [.featureSource(route.id)], to: source)

        let destination = makeHistory(geometry: service)
        try destination.commit(await destination.prepareNativeInsertion(source.current, selection: .all))
        let copies = destination.current.package.manifest.features
        XCTAssertEqual(copies.count, 4)
        guard copies.count == 4, case .spatial(.surface(let matched)) = copies[1].parameters,
              case .spatial(.path(let pinned)) = copies[2].parameters else { return XCTFail("Missing copied surface or path.") }
        XCTAssertNotEqual(copies[0].id, master.id)
        XCTAssertEqual(matched.surfaceSources, [copies[0].id]); XCTAssertEqual(pinned.pinSources, [copies[0].id])

        try await editFeature(copies[0].id, in: destination, checkDownstream: true) { feature in
            guard case .spatial(.surface(var design)) = feature.parameters, var cage = design.cage else {
                return XCTFail("Missing copied panel.")
            }
            for index in cage.poles.indices { cage.poles[index].z += 2 }
            design.cage = cage
            feature.parameters = .spatial(.surface(design))
        }
        let sweep = try bodyFor(copies[3].id, in: destination)
        XCTAssertEqual(sweep.scene.properties.volume, 4 * .pi * 38, accuracy: 0.001)
    }

    @MainActor func testInsertionRemapsTheSheetsOfASewnSolid() async throws {
        let service = geometry, source = makeHistory(geometry: service)
        var sheets: [SurfaceDesign] = [], ids: [CADID] = []
        for axis in 0..<3 {
            for offset in [0.0, 10.0] {
                func corner(_ i: Double, _ j: Double) -> SIMD3<Double> {
                    var point = SIMD3<Double>.zero
                    point[axis] = offset; point[(axis + 1) % 3] = i; point[(axis + 2) % 3] = j
                    return point
                }
                let a = corner(0, 0), b = corner(10, 0), c = corner(0, 10), d = corner(10, 10)
                let sheet = try SurfaceDesign.boundary([[a, c], [b, d], [a, b], [c, d]])
                ids.append(try await add(.spatial(.surface(sheet)), inputs: [], to: source).id)
                sheets.append(sheet)
            }
        }
        let sewn = try XCTUnwrap(sheets.first).sewing(ids)
        try await add(.spatial(.surface(sewn)), inputs: ids.map(FeatureInput.featureSource), to: source)
        let result = try await makeHistory(geometry: service).prepareNativeInsertion(source.current, selection: .all).result
        let copies = result.package.manifest.features
        guard let last = copies.last, case .spatial(.surface(let copied)) = last.parameters else {
            return XCTFail("Missing copied sewn solid.")
        }
        XCTAssertEqual(copied.sew, copies.dropLast().map(\.id))
        XCTAssertEqual(try bodyFor(last.id, in: result).scene.properties.volume, 1000, accuracy: 1e-6)
    }

    private func parameter(_ name: String, _ value: String) throws -> DocumentParameter {
        DocumentParameter(name: name, kind: .length, formula: try .init(value, unit: .mm))
    }

    private func compare(_ result: EvaluatedBody, _ expected: EvaluatedBody, file: StaticString = #filePath, line: UInt = #line) throws {
        let first = result.scene.properties, second = expected.scene.properties
        XCTAssertEqual(first.volume, second.volume, accuracy: 1e-6, file: file, line: line)
        assertBounds(first, min: second.minimum, max: second.maximum, accuracy: 1e-7, file: file, line: line)
    }

    private func anchor(_ body: EvaluatedBody, normal: SIMD3<Double>, using service: GeometryService, isolation: isolated (any Actor)? = #isolation) async throws -> AssemblyJoint.Anchor {
        let face = try await body.planarFace(normal: normal, geometry: service)
        return try await AssemblyJoint.Anchor(bodyID: body.id, faceKey: face).capturingClocking(for: body, using: service)
    }

    @MainActor private func machinedPlate(geometry service: GeometryService) async throws -> (PartHistory, EvaluatedBody) {
        let history = makeHistory(geometry: service)
        try await setParameters(try [parameter("sheet_thickness", "6 mm"), parameter("blank_depth", "sheet_thickness + 2 mm"),
                                     parameter("bore_size", "6 mm")], in: history)
        let plate = try await add(Feature.rectSketch(.zero, Point2(40, 30), dimensioned: true), to: history)
        var extrusion = Feature.extrude(plate.id, distance: 8)
        extrusion.expressions = [.init(field: .amount, formula: try .init("blank_depth", unit: .mm))]
        try await append(extrusion, to: history)
        let stock = try firstBody(in: history), top = try await stock.topFace(at: 8, geometry: service)
        let offset = SIMD3<Double>(20, 15, 8) - top.frame.origin
        let center = Point2(simd_dot(offset, top.frame.xDirection), simd_dot(offset, top.frame.yDirection))
        let hole = try await add(.hole(.init(frame: top.frame, center: center, diameter: 6, depth: .throughAll)),
                                 inputs: [.target(stock.version), .face(stock.version, top.key)],
                                 expressions: [.init(field: .diameter, formula: .init("bore_size", unit: .mm))], to: history)
        let drilled = try bodyFor(hole.id, in: history)
        let rim = try drilled.holeRim(center: Point2(20, 15), height: 8, radius: 3)
        let finish = try await add(.fillet(0.4), inputs: [.target(drilled.version), .edge(drilled.version, rim)], to: history)
        return (history, try bodyFor(finish.id, in: history))
    }
}
