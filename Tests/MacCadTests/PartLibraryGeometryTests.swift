import Foundation
import MacCadPersistence
import MacCadSketch
import simd
import XCTest
@testable import MacCadCore

final class PartLibraryGeometryTests: XCTestCase {
    @MainActor func testLibraryCaptureAndPlacementPreserveEditableStockInOneUndo() async throws {
        let service = geometry
        let source = makeHistory(geometry: service)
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
        let original = source.current
        let originalPose = original.resolvedPlacement(for: moved.version)
        checkPoint(originalPose.translation, equals: SIMD3(45, 17, 11))

        let captured = try await source.captureLibraryPart(bodyID: moved.id)
        let libraryBody = try XCTUnwrap(captured.visibleAssembledBodies.first)
        let record = try XCTUnwrap(captured.package.manifest.bodies.first)
        XCTAssertEqual(captured.assembledBodies.map(\.id), [record.id])
        XCTAssertEqual(captured.package.manifest.displayLengthUnit, .inch)
        XCTAssertEqual(captured.package.manifest.parameters, dimensions)
        XCTAssertEqual(captured.package.manifest.features.count, 3)
        XCTAssertEqual(record.name, "Fixture Plate")
        XCTAssertEqual(record.appearance, .steel)
        XCTAssertNotEqual(libraryBody.id, moved.id)
        XCTAssertNotEqual(captured.package.manifest.documentId, original.package.manifest.documentId)
        XCTAssertTrue(Set(captured.package.manifest.features.map(\.id)).isDisjoint(with: original.package.manifest.features.map(\.id)))
        XCTAssertTrue(captured.resolvedPlacement(for: libraryBody.version).matches(originalPose))
        checkBounds(libraryBody, against: moved)
        XCTAssertEqual(source.current.package.manifest, original.package.manifest)

        let url = try temporaryFolder().appendingPathComponent("Library Fixture.maccad")
        try await NativePackage.save(captured.package, to: url, expecting: .absent)
        let (destination, existing, _) = try await makeStockHistory(size: Point2(4, 5), origin: Point2(-25, 12), thickness: 2, geometry: service)
        try await setParameters([try length("plate_thickness", "3 mm")], in: destination)
        let before = destination.current
        let reopened = try await destination.prepareOpen(NativePackage.open(url))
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
        let service = geometry
        let source = makeHistory(geometry: service)
        let shape = try await service.box(width: 4, depth: 3, height: 2)
        let bakedPosition = SIMD3<Double>(13, -4, 8)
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

        let receiving = makeHistory(geometry: service)
        let drop = SIMD3<Double>(25, 38, 0)
        let placed = try await receiving.prepareNativeInsertion(captured, selection: .body(copy.id), libraryOrigin: drop)
        let body = try XCTUnwrap(placed.result.assembledBodies.first)
        XCTAssertTrue(placed.result.resolvedPlacement(for: body.version).matches(.init(rotation: .init(real: 1, imag: .zero), translation: drop)))
        checkBounds(body, against: copy, delta: drop)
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
