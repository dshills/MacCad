import Foundation
import MacCadPersistence
import MacCadSketch
import simd
import XCTest
import SwiftUI
@testable import MacCad
@testable import MacCadCore

final class PartLibraryGeometryTests: XCTestCase {
    @MainActor func testSpindleFeaturePickerCanStopBeforeTheRetainerAndThread() async throws {
        let history = makeHistory()
        try await history.reopen(NativePackage.open(copyExample("16 Spindle Cartridge")))
        let source = history.current, choices = LibraryFeaturePicker.choices(in: history.current)
        let tip = try XCTUnwrap(choices.first { $0.name.hasSuffix("Flange Mounting Bolt Circle") })
        let selected: Set<CADID> = [tip.id]
        let group = try source.libraryFeatureGroup(endingAt: selected)
        XCTAssertEqual(group.featureIDs.count, 3)
        XCTAssertEqual(group.solids.count, 1)
        if let path = ProcessInfo.processInfo.environment["MACCAD_GROUP_SCREENSHOT"] {
            let picker = LibraryFeaturePicker(source: source, choices: choices, selected: .constant(selected))
            let view = NSHostingView(rootView: picker.padding(18).frame(width: 355))
            let window = hostView(view, size: view.fittingSize, styleMask: [.borderless], hidden: true)
            defer { window.contentView = nil; window.close() }
            try await Task.sleep(for: .milliseconds(350))
            try view.capturePNGData().write(to: URL(fileURLWithPath: path))
        }
        let saved = try await history.captureLibraryFeatureGroup(featureIDs: selected)
        XCTAssertEqual(saved.package.manifest.parameters?.map(\.name), ["mounting_pcd"])
        XCTAssertEqual(saved.package.manifest.features.map(\.name), source.package.manifest.features.prefix(3).map(\.name))
    }

    @MainActor func testFeatureGroupReplaysIndependentIntermediateStagesAndOnlyRequiredFormulas() async throws {
        let source = makeHistory(), destination = makeHistory()
        try await setParameters([length("base", "3 mm"), length("thickness", "2 * base"), length("unused", "9 mm")], in: source)
        let sketch = try await add(Feature.rectSketch(.zero, Point2(10, 20), offset: 0), to: source)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 6, expressions: [
            .init(field: .amount, formula: .init("thickness", unit: .mm))
        ]), to: source)
        let stock = try bodyFor(extrusion.id, in: source)
        let move = try await add(.transform(.init(rotation: .zero, translation: SIMD3(40, 0, 0))),
                                 inputs: [.target(stock.version)], to: source)
        let (_, other) = try await makeStock(in: source, size: Point2(2, 3), origin: Point2(-20, -20), thickness: 2)
        let original = source.current
        XCTAssertThrowsError(try original.libraryFeatureGroup(endingAt: []))
        XCTAssertThrowsError(try original.libraryFeatureGroup(endingAt: [sketch.id]))
        XCTAssertThrowsError(try original.libraryFeatureGroup(endingAt: [CADID(), extrusion.id]))
        let saved = try await source.captureLibraryFeatureGroup(featureIDs: [extrusion.id, other.id])
        XCTAssertEqual(saved.package.manifest.features.count, 4)
        XCTAssertEqual(saved.package.manifest.parameters?.map(\.name), ["base", "thickness"])
        XCTAssertEqual(saved.package.manifest.features.map(\.name), original.package.manifest.features.filter { $0.id != move.id }.map(\.name))
        checkBounds(try XCTUnwrap(saved.assembledBodies.first), against: stock)
        XCTAssertEqual(source.current.package.manifest, original.package.manifest)
        let reopened = try await destination.prepareOpen(saved.package)
        try await setParameters([length("base", "14 mm")], in: destination)
        let insertion = try await destination.prepareNativeInsertion(reopened, selection: .all, libraryOrigin: .zero)
        XCTAssertTrue(destination.current.active.isEmpty)
        try destination.commit(insertion)
        XCTAssertEqual(destination.current.active.count, 2)
        destination.undo()
        XCTAssertTrue(destination.current.active.isEmpty)
        destination.redo()
        let definitions = try XCTUnwrap(destination.current.package.manifest.parameters)
        let copied = try XCTUnwrap(definitions.first { $0.name.hasPrefix("base_") }?.name)
        try await setParameters(try definitions.map { $0.name == copied ? try length(copied, "5 mm") : $0 }, in: destination)
        XCTAssertEqual(destination.current.assembledBodies.first?.scene.properties.volume ?? 0, 2000, accuracy: 1e-6)
        XCTAssertEqual(try destination.current.package.manifest.parameterValues()["base"]?.value, 14)
        let single = try await source.captureLibraryFeatureGroup(featureIDs: [extrusion.id])
        XCTAssertEqual(single.package.manifest.parameters?.map(\.name), ["base", "thickness"])
        XCTAssertEqual(single.package.manifest.features.count, 2)
        let moved = try await source.captureLibraryFeatureGroup(featureIDs: [extrusion.id, move.id])
        XCTAssertEqual(moved.assembledBodies.count, 1)
        checkBounds(try XCTUnwrap(moved.assembledBodies.first), against: try bodyFor(move.id, in: source))
    }

    @MainActor func testLibraryCaptureAndPlacementPreserveEditableStockInOneUndo() async throws {
        let service = geometry, source = makeHistory(geometry: service)
        let dimensions = try [length("plate_thickness", "6 mm"), length("other_size", "11 mm")]
        try await setParameters(dimensions, in: source)
        let sketch = try await add(Feature.rectSketch(Point2(1, 2), Point2(13, 9), offset: 2), to: source)
        let extrusion = try await add(Feature.extrude(sketch.id, distance: 6, expressions: [
            .init(field: .amount, formula: .init("plate_thickness", unit: .mm))
        ]), to: source)
        let stock = try bodyFor(extrusion.id, in: source)
        let move = try await add(.transform(.init(rotation: SIMD3(0, 0, .pi / 3), translation: SIMD3(45, 17, 9))),
                                 inputs: [.target(stock.version)], to: source)
        let moved = try bodyFor(move.id, in: source)
        _ = try await makeStock(in: source, size: Point2(2, 3), origin: Point2(-20, -20), thickness: 2)
        try await edit(source) { draft in
            draft.manifest.displayLengthUnit = .inch
            let index = try XCTUnwrap(draft.manifest.bodies.firstIndex { $0.id == moved.id })
            draft.manifest.bodies[index].name = "Fixture Plate"
            draft.manifest.bodies[index].appearance = .steel
            draft.manifest.bodies[index].visible = false
        }
        let original = source.current, originalPose = original.resolvedPlacement(for: moved.version)
        checkPoint(originalPose.translation, equals: SIMD3(45, 17, 11))

        let captured = try await source.captureLibraryPart(bodyID: moved.id)
        let libraryBody = try XCTUnwrap(captured.visibleAssembledBodies.first)
        let record = try XCTUnwrap(captured.package.manifest.bodies.first)
        XCTAssertEqual(captured.assembledBodies.map(\.id), [record.id])
        XCTAssertEqual(captured.package.manifest.displayLengthUnit, .inch)
        XCTAssertEqual(captured.package.manifest.parameters, dimensions)
        XCTAssertEqual(captured.package.manifest.features.count, 3); XCTAssertEqual(record.name, "Fixture Plate")
        XCTAssertEqual(record.appearance, .steel); XCTAssertNotEqual(libraryBody.id, moved.id)
        XCTAssertNotEqual(captured.package.manifest.documentId, original.package.manifest.documentId)
        XCTAssertTrue(Set(captured.package.manifest.features.map(\.id)).isDisjoint(with: original.package.manifest.features.map(\.id)))
        XCTAssertTrue(captured.resolvedPlacement(for: libraryBody.version).matches(originalPose))
        checkBounds(libraryBody, against: moved)
        XCTAssertEqual(source.current.package.manifest, original.package.manifest)

        let url = try temporaryFolder().appendingPathComponent("Library Fixture.maccad")
        try await NativePackage.save(captured.package, to: url, expecting: .absent)
        let (destination, existing, _) = try await makeStockHistory(size: Point2(4, 5), origin: Point2(-25, 12), thickness: 2, geometry: service)
        try await setParameters([try length("plate_thickness", "3 mm")], in: destination)
        let before = destination.current, reopened = try await destination.prepareOpen(NativePackage.open(url))
        let fileInsertion = try await destination.prepareNativeInsertion(reopened, selection: .all)
        let atSavedPosition = try XCTUnwrap(fileInsertion.result.assembledBodies.first { $0.id != existing.id })
        checkBounds(atSavedPosition, against: moved)

        let drop = SIMD3<Double>(20, -30, 0)
        let insertion = try await destination.prepareNativeInsertion(reopened, selection: .all, libraryOrigin: drop)
        let placed = try XCTUnwrap(insertion.result.assembledBodies.first { $0.id != existing.id })
        XCTAssertNotEqual(placed.id, libraryBody.id)
        let pose = insertion.result.resolvedPlacement(for: placed.version)
        XCTAssertTrue(pose.matches(.init(rotation: originalPose.rotation, translation: drop)))
        checkBounds(placed, against: moved, delta: drop - originalPose.translation)
        XCTAssertEqual(destination.current.package.manifest, before.package.manifest)
        try destination.commit(insertion)
        XCTAssertThrowsError(try destination.commit(fileInsertion))
        destination.undo()
        XCTAssertEqual(destination.current.assembledBodies.map(\.id), [existing.id])
        XCTAssertEqual(destination.current.package.manifest.features, before.package.manifest.features)
        destination.redo()
        XCTAssertEqual(destination.current.active[placed.id], placed.version)

        let copiedExtrusion = try XCTUnwrap(insertion.result.package.manifest.features.dropFirst(before.package.manifest.features.count)
            .first { if case .extrude = $0.parameters { true } else { false } })
        let binding = try XCTUnwrap(copiedExtrusion.expressions.first?.formula.references().first)
        XCTAssertNotEqual(binding, "plate_thickness")
        let definitions = try XCTUnwrap(destination.current.package.manifest.parameters)
        try await setParameters(try definitions.map { $0.name == binding ? try length(binding, "8 mm") : $0 }, in: destination)
        let edited = try XCTUnwrap(destination.current.assembledBody(placed.version))
        XCTAssertEqual(edited.scene.properties.volume, placed.scene.properties.volume * 8 / 6, accuracy: 1e-6)
        XCTAssertTrue(destination.current.resolvedPlacement(for: placed.version).matches(pose))
        XCTAssertEqual(try destination.current.package.manifest.parameterValues()["plate_thickness"]?.value, 3)
        XCTAssertEqual(source.current.package.manifest, original.package.manifest)
    }

    @MainActor func testLibraryCapturesOneEmbeddedOccurrenceAndUsesSavedDocumentOrigin() async throws {
        let service = geometry, source = makeHistory(geometry: service)
        let shape = try await service.box(width: 4, depth: 3, height: 2), bakedPosition = SIMD3<Double>(13, -4, 8)
        let embedded = try await service.transform(shape, by: .init(translation: bakedPosition))
        let selected = ImportedPart(bodyId: CADID(), partKey: "Selected", payload: CADID(), rgba: [0.1, 0.3, 0.8, 1])
        let other = ImportedPart(bodyId: CADID(), partKey: "Other", payload: CADID())
        let bytes = try await service.encodeBRep(embedded), otherBytes = try await service.encodeBRep(shape)
        let outputs = [selected, other].map {
            FeatureOutput($0.bodyId, .create, Provenance.imported(partKey: $0.partKey, instancePath: $0.instancePath, slot: $0.bodySlot))
        }
        let imported = Feature(.importSTEP("Two Bodies.step", [selected, other]), inputs: [], outputs: outputs)
        try await edit(source, editing: imported.id) {
            $0.manifest.features.append(imported)
            $0.manifest.bodies += [BodyRecord(id: selected.bodyId, name: "Imported Pin"), BodyRecord(id: other.bodyId, name: "Other")]
            $0.manifest.payloads += [PayloadRecord(path: selected.payloadPath, bytes: bytes), PayloadRecord(path: other.payloadPath, bytes: otherBytes)]
            $0.geometry[selected.payloadPath] = bytes
            $0.geometry[other.payloadPath] = otherBytes
        }
        let captured = try await source.captureLibraryPart(bodyID: selected.bodyId)
        XCTAssertEqual(captured.package.geometry, [selected.payloadPath: bytes])
        XCTAssertEqual(captured.package.manifest.payloads.map(\.path), [selected.payloadPath])
        let copy = try XCTUnwrap(captured.assembledBodies.first)
        XCTAssertEqual(copy.rgba, selected.rgba)
        checkPoint(copy.scene.properties.minimum, equals: bakedPosition)

        let receiving = makeHistory(geometry: service), drop = SIMD3<Double>(25, 38, 0)
        let placed = try await receiving.prepareNativeInsertion(captured, selection: .body(copy.id), libraryOrigin: drop)
        let body = try XCTUnwrap(placed.result.assembledBodies.first)
        XCTAssertTrue(placed.result.resolvedPlacement(for: body.version).matches(.init(rotation: .init(real: 1, imag: .zero), translation: drop)))
        checkBounds(body, against: copy, delta: drop)
    }

    @MainActor func testLibraryGroupCaptureAndDropKeepTheInternalSliderInOneUndo() async throws {
        let service = geometry
        let (history, base, _) = try await makeStockHistory(size: Point2(20, 10), thickness: 5, direction: .reverse,
                                                           geometry: service)
        let savedOffset = SIMD3<Double>(10, -4, 6)
        let move = try await add(.transform(.init(translation: savedOffset)), inputs: [.target(base.version)], to: history)
        let parent = try bodyFor(move.id, in: history)
        let (_, runnerRow) = try await makeStock(in: history, size: Point2(20, 10), origin: Point2(70, 0), thickness: 4)
        let runner = try bodyFor(runnerRow.id, in: history)
        let (_, spareRow) = try await makeStock(in: history, size: Point2(4, 3), origin: Point2(-60, 0), thickness: 2)
        let spare = try bodyFor(spareRow.id, in: history)
        let parentFace = try await parent.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let runnerFace = try await runner.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let parentAnchor = try await AssemblyJoint.Anchor(bodyID: parent.id, faceKey: parentFace)
            .capturingClocking(for: parent, using: service)
        let runnerAnchor = try await AssemblyJoint.Anchor(bodyID: runner.id, faceKey: runnerFace)
            .capturingClocking(for: runner, using: service)
        let joint = try AssemblyJoint(name: "Fixture Travel", kind: .slider, parent: parentAnchor, child: runnerAnchor,
                                      position: 12, maximum: 20)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        do {
            _ = try await history.captureLibraryPart(bodyIDs: [runner.id, spare.id])
            XCTFail("A library group cannot leave the selected runner's slider parent behind.")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("joint"), error.localizedDescription)
        }
        XCTAssertEqual(Set(history.current.active.keys), [parent.id, runner.id, spare.id])

        let source = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { source.cancelOperations() }
        let original = source.part, originalRunner = try XCTUnwrap(original.assembledBody(runner.version))
        let capture = try await source.captureLibraryPart(bodyIDs: [parent.id, runner.id])
        XCTAssertEqual(Array(try XCTUnwrap(capture.thumbnail).prefix(8)), [137, 80, 78, 71, 13, 10, 26, 10])
        XCTAssertEqual(source.part.package.manifest, original.package.manifest)

        let folder = try temporaryFolder(), url = folder.appendingPathComponent("Editable Slider.maccad")
        try await NativePackage.save(capture.package, to: url, expecting: .absent)
        let reopened = try await history.prepareOpen(NativePackage.open(url))
        XCTAssertEqual(reopened.active.count, 2)
        XCTAssertTrue(Set(reopened.active.keys).isDisjoint(with: original.active.keys))
        XCTAssertTrue(reopened.assembly.diagnostics.isEmpty)
        let savedJoint = try XCTUnwrap(reopened.package.manifest.assemblyJoints.first)
        XCTAssertNotEqual(savedJoint.id, joint.id); XCTAssertEqual(savedJoint.position, joint.position)
        let savedParentVersion = try XCTUnwrap(reopened.active[savedJoint.parent.bodyID])
        let savedRunnerVersion = try XCTUnwrap(reopened.active[savedJoint.child.bodyID])
        let savedParent = try XCTUnwrap(reopened.assembledBody(savedParentVersion))
        let savedRunner = try XCTUnwrap(reopened.assembledBody(savedRunnerVersion))
        checkBounds(savedParent, against: parent)
        checkBounds(savedRunner, against: originalRunner)
        let savedParentPose = reopened.resolvedPlacement(for: savedParentVersion)
        checkPoint(savedParentPose.translation, equals: savedOffset)

        let store = ComponentLibraryStore(root: try temporaryFolder())
        let entry = try await store.add(name: "Editable Slider", package: reopened.package, thumbnail: capture.thumbnail)
        let (receiving, existing, _) = try await makeStockHistory(size: Point2(4, 5), origin: Point2(-25, 12),
                                                                 thickness: 2, geometry: service)
        let destination = try await openDocument(copyOf: receiving.current.package, geometry: service)
        defer { destination.cancelOperations() }
        let baseline = destination.part.package.manifest
        let drop = SIMD3<Double>(34, 29, 0), delta = drop - savedParentPose.translation
        await (try XCTUnwrap(destination.beginLibraryInsertion(entry, at: drop))).value
        XCTAssertTrue(destination.canApplyNativeInsertion, destination.error ?? "")
        XCTAssertEqual(destination.part.package.manifest, baseline)
        XCTAssertEqual(destination.nativeInsertionPreviewBodies.count, 2)

        let preview = try XCTUnwrap(destination.nativeInsertion?.candidate?.result)
        let placedJoint = try XCTUnwrap(preview.package.manifest.assemblyJoints.first)
        XCTAssertNotEqual(placedJoint.id, savedJoint.id); XCTAssertEqual(placedJoint.position, savedJoint.position)
        XCTAssertTrue(preview.assembly.diagnostics.isEmpty)
        let placedParentVersion = try XCTUnwrap(preview.active[placedJoint.parent.bodyID])
        let placedRunnerVersion = try XCTUnwrap(preview.active[placedJoint.child.bodyID])
        let placedParent = try XCTUnwrap(preview.assembledBody(placedParentVersion))
        let placedRunner = try XCTUnwrap(preview.assembledBody(placedRunnerVersion))
        checkBounds(placedParent, against: savedParent, delta: delta)
        checkBounds(placedRunner, against: savedRunner, delta: delta)
        checkPoint(preview.resolvedPlacement(for: placedParentVersion).translation, equals: drop)

        destination.applyNativeInsertion()
        XCTAssertEqual(destination.part.package.manifest.revision, baseline.revision + 1)
        XCTAssertEqual(Set(destination.part.active.keys), [existing.id, placedParent.id, placedRunner.id])
        destination.undo()
        XCTAssertEqual(Set(destination.part.active.keys), [existing.id])
        XCTAssertEqual(destination.part.package.manifest.features, baseline.features)
        XCTAssertTrue(destination.part.package.manifest.assemblyJoints.isEmpty)
        destination.redo()
        XCTAssertEqual(destination.part.active[placedRunner.id], placedRunnerVersion)
        XCTAssertEqual(destination.part.package.manifest.assemblyJoints, [placedJoint])
    }

    @MainActor func testLibraryRejectsCrossBodyDependenciesAndInvalidOrigins() async throws {
        let (source, stock, _) = try await makeStockHistory(size: Point2(20, 12), thickness: 8, geometry: geometry)
        let produced = try await add(.fittedPart(.init(kind: .enclosure, clearance: 0.3, thickness: 2)),
                                     inputs: [.target(stock.version)], to: source)
        let fit = try bodyFor(produced.id, in: source)
        do {
            _ = try await source.captureLibraryPart(bodyID: fit.id)
            XCTFail("A cross-body fitted history must not be captured as a single library part.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("other solids"), error.localizedDescription) }

        let snapshot = source.current.package.manifest
        let captured = try await source.captureLibraryPart(bodyID: stock.id)
        do {
            _ = try await source.prepareNativeInsertion(captured, selection: .all, libraryOrigin: SIMD3(.nan, 0, 0))
            XCTFail("A non-finite library origin must be rejected.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("world axis"), error.localizedDescription) }
        XCTAssertEqual(source.current.package.manifest, snapshot)
    }

    private func length(_ name: String, _ formula: String) throws -> DocumentParameter {
        try .init(name: name, kind: .length, formula: .init(formula, unit: .mm))
    }

    private func checkBounds(_ body: EvaluatedBody, against reference: EvaluatedBody, delta: SIMD3<Double> = .zero,
                             file: StaticString = #filePath, line: UInt = #line) {
        let actual = body.scene.properties, expected = reference.scene.properties
        XCTAssertEqual(actual.solidCount, 1, file: file, line: line)
        XCTAssertEqual(actual.volume, expected.volume, accuracy: 1e-6, file: file, line: line)
        checkPoint(actual.minimum, equals: expected.minimum + delta, file: file, line: line)
        checkPoint(actual.maximum, equals: expected.maximum + delta, file: file, line: line)
    }

    private func checkPoint(_ actual: SIMD3<Double>, equals expected: SIMD3<Double>, file: StaticString = #filePath, line: UInt = #line) {
        for axis in 0..<3 { XCTAssertEqual(actual[axis], expected[axis], accuracy: 1e-7, file: file, line: line) }
    }
}
