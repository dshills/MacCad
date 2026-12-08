import Foundation
@testable import MacCad
import MacCadCore
@testable import MacCadPersistence
import MacCadSketch
import simd
import XCTest

final class PhaseThreeTests: XCTestCase {
    private var geometry: GeometryService {
        GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"))
    }

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func rectangle(_ a: Point2, _ b: Point2) throws -> SketchDraft {
        var draft = SketchDraft()
        try draft.rectangle(a, b)
        return draft
    }

    @MainActor
    private func append(_ feature: Feature, to part: PartHistory) async throws {
        var package = part.current.package
        package.manifest.features.append(feature)
        try part.commit(try await part.prepare(package, editing: feature.id))
    }

    @MainActor
    func testSweepModesAndRejectedJoinPreserveRevision() async throws {
        let service = geometry
        let part = PartHistory(evaluator: PartEvaluator(geometry: service))
        func addSketch(_ draft: SketchDraft) async throws -> Feature {
            let sketch = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: draft)), inputs: [.datum(.xy)])
            try await append(sketch, to: part)
            return sketch
        }
        let base = try await addSketch(rectangle(.zero, Point2(10, 10)))
        try await append(Feature(.extrude(.init(distance: 5)), inputs: [.profile(base.id)]), to: part)
        let original = try XCTUnwrap(part.current.bodies.first)
        let touching = try await addSketch(rectangle(Point2(10, 0), Point2(15, 10)))
        let before = part.current.package.manifest
        do {
            try await append(Feature(.extrude(.init(distance: 5, mode: .join)),
                                     inputs: [.profile(touching.id), .target(original.version)]), to: part)
            XCTFail("Contact along a face must not pass the common-volume check.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("overlap"))
        }
        XCTAssertEqual(part.current.package.manifest, before)
        let extensionSketch = try await addSketch(rectangle(Point2(5, 0), Point2(15, 10)))
        let join = Feature(.extrude(.init(distance: 5, mode: .join)),
                           inputs: [.profile(extensionSketch.id), .target(original.version)])
        try await append(join, to: part)
        let joined = try XCTUnwrap(part.current.bodies.first)
        XCTAssertEqual(joined.id, original.id)
        XCTAssertEqual(joined.scene.properties.volume, 750, accuracy: 1e-6)

        let cutter = try await addSketch(rectangle(Point2(7, -1), Point2(8, 11)))
        let committed = part.current.package.manifest
        do {
            try await append(Feature(.extrude(.init(distance: 10, direction: .symmetric, mode: .cut)),
                                     inputs: [.profile(cutter.id), .target(joined.version)]), to: part)
            XCTFail("A cut cannot split a target into two bodies.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("one solid"))
        }
        XCTAssertEqual(part.current.package.manifest, committed)
        try await append(Feature(.extrude(.init(distance: 2, direction: .reverse)),
                                 inputs: [.profile(cutter.id)]), to: part)
        XCTAssertEqual(part.current.bodies.count, 2)
        XCTAssertEqual(try XCTUnwrap(part.current.bodies.last).scene.properties.minimum.z, -2, accuracy: 1e-8)
        let encoded = try JSONEncoder().encode(part.current.package.manifest)
        XCTAssertEqual(try JSONDecoder().decode(PartManifest.self, from: encoded), part.current.package.manifest)
    }

    func testSignedRevolveAxisContactAndCrossing() async throws {
        let service = geometry
        let axis = SketchEntity(.line(.zero, Point2(0, 10)), construction: true)
        var section = try rectangle(.zero, Point2(4, 5))
        section.entities.append(axis)
        let full = try await service.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: 2 * .pi)
        let cylinder = try await service.properties(of: XCTUnwrap(full.first?.solid))
        XCTAssertEqual(cylinder.volume, 80 * .pi, accuracy: 0.0001)
        let positive = try await service.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: .pi / 2)
        let negative = try await service.revolve(section, frame: SketchFrame(.xy), axis: axis.id, angle: -.pi / 2)
        let left = try await service.properties(of: XCTUnwrap(positive.first?.solid))
        let right = try await service.properties(of: XCTUnwrap(negative.first?.solid))
        XCTAssertEqual(left.volume, right.volume, accuracy: 1e-6)
        XCTAssertEqual(left.minimum.z, -4, accuracy: 1e-6)
        XCTAssertEqual(right.maximum.z, 4, accuracy: 1e-6)
        var crossed = try rectangle(Point2(-1, 1), Point2(3, 4))
        crossed.entities.append(axis)
        do {
            _ = try await service.revolve(crossed, frame: SketchFrame(.xy), axis: axis.id, angle: .pi)
            XCTFail("Crossing an axis must fail.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("crosses"))
        }
    }

    @MainActor
    func testColoredSTEPUnionChamferTransformAndSTL() async throws {
        let service = geometry
        let directory = try folder()
        let step = directory.appendingPathComponent("Colors.step")
        let stock = try await service.box(width: 10, depth: 10, height: 10)
        let moved = try await service.transform(stock, by: .init(translation: SIMD3(5, 0, 0)))
        let red = [0.8, 0.1, 0.1, 1.0]
        try await service.writeSTEP([
            .init(solid: stock, name: "Red stock", rgba: red),
            .init(solid: moved, name: "Blue tool", rgba: [0.1, 0.1, 0.8, 1])
        ], to: step)
        let document = SceneDocument(geometry: service, recoveryRoot: directory)
        await document.openSTEP(step).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.bodies.count, 2)
        XCTAssertEqual(document.part.package.manifest.bodies.map(\.name), ["Red stock", "Blue tool"])
        let target = try XCTUnwrap(document.part.bodies.first)
        let tool = try XCTUnwrap(document.part.bodies.last)
        XCTAssertEqual(tool.scene.properties.minimum.x, 5, accuracy: 1e-6)
        let color = try XCTUnwrap(target.rgba)
        for (value, expected) in zip(color, red) { XCTAssertEqual(value, expected, accuracy: 0.002) }
        document.selectedBody = target.id
        document.beginCommand(.boolean)
        document.changeCommand { $0.tool = tool.version }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertNil(document.error)
        XCTAssertNotNil(document.preview)
        document.applyPreview()
        XCTAssertEqual(document.part.bodies.count, 1)
        let union = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(union.id, target.id)
        XCTAssertEqual(union.rgba, target.rgba)
        XCTAssertEqual(union.scene.properties.volume, 1500, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(document.part.bodies.count, 2)
        document.redo()

        let edge = try XCTUnwrap(union.scene.mesh.edgeReferences.sorted(by: { $0.key < $1.key }).first?.value)
        document.beginCommand(.chamfer)
        document.changeCommand { $0.edges = [edge] }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertNil(document.error)
        document.applyPreview()
        let chamfer = try XCTUnwrap(document.part.bodies.first)
        XCTAssertLessThan(chamfer.scene.properties.volume, 1500)
        document.beginCommand(.transform)
        document.changeCommand { $0.rotation = ["90", "0", "90"]; $0.translation = ["20", "5", "0"] }
        document.previewCommand()
        await waitForWorker(document)
        XCTAssertNil(document.error)
        document.applyPreview()
        let transformed = try XCTUnwrap(document.part.bodies.first)
        XCTAssertEqual(transformed.id, target.id)
        XCTAssertEqual(transformed.scene.properties.minimum.y, 5, accuracy: 1e-6)
        XCTAssertEqual(transformed.scene.properties.maximum.y, 20, accuracy: 1e-6)
        XCTAssertEqual(transformed.scene.properties.volume, chamfer.scene.properties.volume, accuracy: 1e-6)

        let reexport = directory.appendingPathComponent("Red result.step")
        await document.exportSTEP(to: reexport)?.value
        let reopened = try await service.importSTEP(reexport)
        XCTAssertEqual(reopened.solids.first?.name, "Red stock")
        XCTAssertEqual(try XCTUnwrap(reopened.solids.first?.rgba?.first), red[0], accuracy: 0.002)

        let stl = directory.appendingPathComponent("Cube.stl")
        let inchCube = try await service.box(width: 25.4, depth: 25.4, height: 25.4)
        try await STEPDestination.write(to: stl) { try await service.writeSTL([.init(solid: inchCube, name: "Cube")], to: $0) }
        let bytes = try Data(contentsOf: stl)
        func word(_ offset: Int) -> UInt32 { bytes.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: offset, as: UInt32.self)) } }
        XCTAssertEqual(word(80), 12)
        XCTAssertEqual(bytes.count, 84 + 50 * 12)
        var volume = 0.0
        var minimum = SIMD3<Float>(repeating: .infinity)
        var maximum = -minimum
        for offset in stride(from: 84, to: bytes.count, by: 50) {
            func vector(_ position: Int) -> SIMD3<Float> {
                SIMD3(Float(bitPattern: word(position)), Float(bitPattern: word(position + 4)), Float(bitPattern: word(position + 8)))
            }
            let normal = vector(offset), a = vector(offset + 12), b = vector(offset + 24), c = vector(offset + 36)
            XCTAssertGreaterThan(simd_dot(normal, simd_cross(b - a, c - a)), 0)
            volume += Double(simd_dot(a, simd_cross(b, c))) / 6
            minimum = simd_min(minimum, simd_min(a, simd_min(b, c)))
            maximum = simd_max(maximum, simd_max(a, simd_max(b, c)))
        }
        XCTAssertEqual(volume, pow(25.4, 3), accuracy: 0.005)
        XCTAssertEqual(minimum, .zero)
        XCTAssertEqual(maximum, SIMD3(repeating: 25.4))
    }

    @MainActor
    func testSaveConflictCopyAndRecoveryLease() async throws {
        let service = geometry
        let directory = try folder()
        let native = directory.appendingPathComponent("Base.maccad")
        let copy = directory.appendingPathComponent("Copy.maccad")
        var package = PartPackage(manifest: PartManifest(occt: service.version))
        _ = try await NativePackage.save(package, to: native)
        let first = SceneDocument(geometry: service, recoveryRoot: directory)
        let second = SceneDocument(geometry: service, recoveryRoot: directory)
        await first.openPart(native).value
        await second.openPart(native).value
        second.setUnits(.cm)
        await waitForWorker(second)
        let secondSaved = await second.savePart(to: native).value
        XCTAssertTrue(secondSaved)
        first.setUnits(.inch)
        await waitForWorker(first)
        let rejected = await first.savePart(to: native).value
        XCTAssertFalse(rejected)
        XCTAssertTrue(first.saveConflict)
        XCTAssertTrue(first.dirty)
        let copied = await first.savePart(to: copy, asCopy: true).value
        XCTAssertTrue(copied)
        XCTAssertFalse(first.dirty)
        XCTAssertEqual(first.url, copy)
        XCTAssertNotEqual(first.part.package.manifest.documentId, package.manifest.documentId)
        XCTAssertTrue(first.canUndo)
        first.undo()
        XCTAssertEqual(first.part.package.manifest.displayLengthUnit, .mm)
        XCTAssertEqual(first.url, copy)
        let currentDisk = try await NativePackage.open(native)
        XCTAssertEqual(currentDisk.manifest.displayLengthUnit, .cm)

        let root = directory.appendingPathComponent("Recovery")
        var session: RecoveryStore.Session? = RecoveryStore.Session(root: root)
        package.manifest.revision = 10
        let saved = try await NativePackage.load(native)
        try await session?.snapshot(package, source: native, generation: saved.generation, epoch: 1)
        let activeOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(activeOffers.isEmpty)
        try await session?.clear(through: 9, epoch: 2)
        try await session?.snapshot(package, source: native, generation: saved.generation, epoch: 1)
        session = nil
        _ = try await NativePackage.save(package, to: native)
        let offers = await RecoveryStore.offers(in: root)
        let offer = try XCTUnwrap(offers.first)
        XCTAssertTrue(offer.divergent)
        let claim = try RecoveryStore.claim(offer, in: root)
        let recovered = try await claim.load()
        XCTAssertEqual(recovered.manifest.revision, 10)
        let claimedOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(claimedOffers.isEmpty)
        let restored = SceneDocument(geometry: service, recoveryRoot: root)
        await restored.openCopy(recovered, claim: claim).value
        XCTAssertTrue(restored.dirty)
        XCTAssertNotEqual(restored.part.package.manifest.documentId, recovered.manifest.documentId)
        let discarded = await restored.discardRecovery()
        XCTAssertTrue(discarded)
        let removedOffers = await RecoveryStore.offers(in: root)
        XCTAssertTrue(removedOffers.isEmpty)
    }

    private var fixtures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures")
    }

    @MainActor
    func testEmbeddedInstancesInchesAndPartialImport() async throws {
        let service = geometry
        let grid = try await service.importSTEP(fixtures.appendingPathComponent("Performance/plates-100-v1.step"))
        XCTAssertEqual(grid.solids.count, 100)
        XCTAssertTrue(grid.skipped.isEmpty)
        XCTAssertEqual(Set(grid.solids.map(\.partKey)).count, 1)
        XCTAssertEqual(Set(grid.solids.map(\.instancePath)).count, 100)
        var faceCount = 0
        for (index, item) in grid.solids.enumerated() {
            let row = index / 10, col = index % 10
            XCTAssertEqual(item.name, "Plate-r\(row)-c\(col)")
            let solid = try await service.decodeBRep(item.payload)
            let scene = try await service.scene(for: solid)
            XCTAssertEqual(scene.properties.volume, 200, accuracy: 1e-6)
            XCTAssertEqual(scene.properties.minimum.x, Double(col * 15), accuracy: 1e-6)
            XCTAssertEqual(scene.properties.minimum.y, Double(row * 15), accuracy: 1e-6)
            for key in scene.mesh.faceReferences.values { _ = try await service.frame(of: key, on: solid) }
            faceCount += scene.mesh.faceReferences.count
        }
        XCTAssertEqual(faceCount, 600)

        let inches = try await service.importSTEP(fixtures.appendingPathComponent("Exchange/inch-plate.step"))
        let plate = try XCTUnwrap(inches.solids.first)
        XCTAssertEqual(plate.sourceUnit, "in")
        XCTAssertEqual(plate.scale, 25.4)
        let solid = try await service.decodeBRep(plate.payload)
        let properties = try await service.properties(of: solid)
        XCTAssertEqual(properties.maximum.x, 25.4, accuracy: 1e-6)

        let doc = SceneDocument(geometry: service, recoveryRoot: try folder())
        let partial = fixtures.appendingPathComponent("Exchange/solid-and-surface.step")
        await doc.openSTEP(partial).value
        XCTAssertEqual(doc.validImportCount, 1)
        XCTAssertEqual(doc.importIssues.count, 1)
        XCTAssertTrue(doc.importIssues.first?.contains("Open Surface") == true)
        doc.resolveImport(accept: false)
        XCTAssertTrue(doc.part.bodies.isEmpty)
        await doc.openSTEP(partial).value
        doc.resolveImport(accept: true)
        await waitForWorker(doc)
        XCTAssertEqual(doc.part.bodies.count, 1)
        XCTAssertEqual(doc.part.package.manifest.features.count, 1)
        doc.undo()
        XCTAssertTrue(doc.part.bodies.isEmpty)
    }

    @MainActor
    func testFixed25FeaturePlate() async throws {
        let path = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        if ProcessInfo.processInfo.environment["MACCAD_WRITE_FIXTURE"] == "1" {
            let package = try await generatePlateFixture()
            _ = try await NativePackage.save(package, to: path, expecting: .absent)
        }
        let package = try await NativePackage.open(path)
        let replay = try await PartEvaluator(geometry: geometry).evaluate(package)
        XCTAssertEqual(replay.package.manifest.features.count, 25)
        XCTAssertEqual(replay.states.values.filter { $0 == .valid }.count, 25)
        let plate = try XCTUnwrap(replay.bodies.first)
        XCTAssertEqual(plate.scene.properties.maximum.x, 100, accuracy: 1e-6)
        XCTAssertEqual(plate.scene.properties.maximum.y, 80, accuracy: 1e-6)
        XCTAssertEqual(plate.scene.properties.maximum.z, 10, accuracy: 1e-6)
        let volume = 80_000 - 110 * Double.pi * 4 - 100 * (1 - Double.pi / 4)
        XCTAssertEqual(plate.scene.properties.volume, volume, accuracy: 0.01)
    }

    @MainActor
    private func generatePlateFixture() async throws -> PartPackage {
        let part = PartHistory(evaluator: PartEvaluator(geometry: geometry))
        var sequence = 0
        func id() throws -> CADID {
            sequence += 1
            let token = String(format: "4a1248ae-4d49-48ee-af98-%012d", sequence)
            return try JSONDecoder().decode(CADID.self, from: Data("\"\(token)\"".utf8))
        }
        func sketch(_ entities: [SketchEntity], name: String) async throws -> CADID {
            let feature = Feature(.sketch(.init(frame: SketchFrame(.xy), draft: SketchDraft(entities: entities))),
                                  inputs: [.datum(.xy)], name: name, id: try id())
            try await append(feature, to: part)
            return feature.id
        }
        let points: [Point2] = [.zero, Point2(100, 0), Point2(100, 80), Point2(0, 80)]
        let outline = try (0..<4).map { index in
            SketchEntity(.line(points[index], points[(index + 1) % 4]), id: try id())
        }
        let profile = try await sketch(outline, name: "Plate Sketch")
        let extrusion = Feature(.extrude(.init(distance: 10)), inputs: [.profile(profile)], id: try id())
        try await append(extrusion, to: part)
        let centers = [(15, 15), (35, 15), (55, 15), (75, 15), (15, 35), (35, 35),
                       (55, 35), (75, 35), (15, 55), (35, 55), (55, 55)]
        for (index, center) in centers.enumerated() {
            let circle = SketchEntity(.circle(center: Point2(Double(center.0), Double(center.1)), radius: 2), id: try id())
            let profile = try await sketch([circle], name: "Hole \(index + 1) Sketch")
            let body = try XCTUnwrap(part.current.bodies.first?.version)
            let cut = Feature(.extrude(.init(distance: 10, mode: .cut)), inputs: [.profile(profile), .target(body)],
                              name: "Hole \(index + 1)", id: try id())
            try await append(cut, to: part)
        }
        let body = try XCTUnwrap(part.current.bodies.first)
        let mesh = body.scene.mesh
        let edge = try XCTUnwrap(mesh.edges.first { edge in
            let points = mesh.edgePoints[edge.points]
            return points.allSatisfy { abs($0.y) < 1e-5 && abs($0.z - 10) < 1e-5 }
                && abs((points.first?.x ?? 0) - (points.last?.x ?? 0)) > 99
        })
        let key = try XCTUnwrap(mesh.edgeReferences[edge.key])
        try await append(Feature(.fillet(1), inputs: [.target(body.version), .edge(body.version, key)], id: try id()), to: part)
        var package = part.current.package
        let documentId = try id(), bodyId = try id()
        let originalBody = body.id.description
        let encoded = try JSONEncoder().encode(package.manifest)
        let remapped = String(decoding: encoded, as: UTF8.self).replacingOccurrences(of: originalBody, with: bodyId.description)
        package.manifest = try JSONDecoder().decode(PartManifest.self, from: Data(remapped.utf8))
        package.manifest.reidentify(documentId)
        return package
    }

    @MainActor
    func testSaveWithActivePreviewAndFailedReload() async throws {
        let service = geometry
        let directory = try folder()
        let doc = SceneDocument(geometry: service, recoveryRoot: directory)
        let source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let destination = directory.appendingPathComponent("Preview.maccad")
        try FileManager.default.copyItem(at: source, to: destination)
        await doc.openPart(destination).value
        doc.setUnits(.inch)
        await waitForWorker(doc)
        XCTAssertTrue(doc.dirty)
        let committed = doc.part.package.manifest
        doc.selectedBody = doc.part.bodies.first?.id
        doc.beginCommand(.transform)
        doc.changeCommand { $0.translation = ["1", "0", "0"] }
        doc.previewCommand()
        await waitForWorker(doc)
        XCTAssertNotNil(doc.preview)
        XCTAssertEqual(try XCTUnwrap(doc.preview?.result.bodies.first).scene.properties.minimum.x, 25.4, accuracy: 1e-6)
        let saved = await doc.savePart(to: destination).value
        XCTAssertTrue(saved)
        XCTAssertNotNil(doc.preview)
        XCTAssertFalse(doc.dirty)
        let other = SceneDocument(geometry: service, recoveryRoot: directory)
        await other.openPart(destination).value
        XCTAssertEqual(other.part.package.manifest, committed)
        XCTAssertEqual(try XCTUnwrap(other.part.bodies.first).scene.properties.minimum.x, 0, accuracy: 1e-6)
        doc.cancelEditing()
        doc.setUnits(.m)
        await waitForWorker(doc)
        let dirty = doc.part.package.manifest
        try Data("invalid".utf8).write(to: destination.appendingPathComponent("manifest.json"))
        await doc.openPart(destination, replacing: true).value
        XCTAssertNotNil(doc.error)
        XCTAssertEqual(doc.part.package.manifest, dirty)
        XCTAssertTrue(doc.dirty)
        XCTAssertTrue(doc.canUndo)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.copyItem(at: source, to: destination)
        await doc.openPart(destination, replacing: true).value
        XCTAssertNil(doc.error)
        XCTAssertFalse(doc.dirty)
        XCTAssertFalse(doc.canUndo)
        XCTAssertGreaterThan(doc.part.package.manifest.revision, dirty.revision)
        XCTAssertEqual(doc.unit, .mm)
    }

    func testStagedFailureAndFileLimits() async throws {
        let directory = try folder()
        let file = directory.appendingPathComponent("Stable.maccad")
        let initial = PartPackage(manifest: PartManifest(occt: geometry.version))
        let observed = try await NativePackage.save(initial, to: file)
        var edited = initial
        edited.manifest.revision = 1
        do {
            _ = try await NativePackage.save(edited, to: file, expecting: .matching(observed)) { stage in
                if stage == .beforeReplacement { throw POSIXError(.ENOSPC) }
            }
            XCTFail("The injected pre-replacement error must propagate.")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ENOSPC)
        }
        let preserved = try await NativePackage.load(file)
        XCTAssertEqual(preserved.generation, observed)
        XCTAssertEqual(preserved.package.manifest, initial.manifest)

        let allocated = try FileHandle(forWritingTo: file.appendingPathComponent("manifest.json"))
        try allocated.truncate(atOffset: 32 * 1024 * 1024 + 1)
        try allocated.close()
        do {
            _ = try await NativePackage.open(file)
            XCTFail("An oversized manifest must be rejected before parsing.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("32 MiB")) }

        let cube = try await geometry.box(width: 1, depth: 1, height: 1)
        let payload = try await geometry.encodeBRep(cube)
        let body = CADID()
        let record = ImportedPart(bodyId: body, partKey: "stock", payload: CADID())
        let feature = Feature(.importSTEP("Stock.step", [record]), inputs: [],
                              outputs: [.init(body, .create, Provenance.imported(partKey: "stock", instancePath: [], slot: 0))])
        edited.manifest.features = [feature]
        edited.manifest.bodies = [BodyRecord(id: body, name: "Stock")]
        edited.manifest.payloads = [PayloadRecord(path: record.payloadPath, bytes: payload)]
        edited.geometry[record.payloadPath] = payload
        let imports = directory.appendingPathComponent("Import.maccad")
        try await NativePackage.save(edited, to: imports)
        let payloadFile = try FileHandle(forWritingTo: imports.appendingPathComponent(record.payloadPath))
        try payloadFile.truncate(atOffset: 256 * 1024 * 1024 + 1)
        try payloadFile.close()
        do {
            _ = try await NativePackage.open(imports)
            XCTFail("Oversized imported geometry must be rejected before reading the B-rep.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("256 MiB")) }
    }

    func testCancelSTLReplacementPreservesPreviousBytes() async throws {
        let service = geometry
        let file = try folder().appendingPathComponent("Existing.stl")
        let previous = Data("previous STL bytes".utf8)
        try previous.write(to: file)
        let solid = try await service.box(width: 25.4, depth: 25.4, height: 25.4)
        let signal = AsyncStream<Void>.makeStream()
        let writing = Task {
            defer { signal.continuation.finish() }
            try await STEPDestination.write(to: file) { stage in
                try await service.writeSTL([.init(solid: solid, name: "Cube")], to: stage)
                signal.continuation.yield()
                try await Task.sleep(for: .seconds(5))
            }
        }
        for await _ in signal.stream {
            writing.cancel()
            break
        }
        signal.continuation.finish()
        do {
            try await writing.value
            XCTFail("Cancel must prevent replacement.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: file), previous)
    }

    func testNativePayloadBudgetsAndCacheFallback() async throws {
        let directory = try folder()
        let source = fixtures.appendingPathComponent("Performance/plate-25-v1.maccad")
        let file = directory.appendingPathComponent("Budgets.maccad")
        try FileManager.default.copyItem(at: source, to: file)
        let manifest = file.appendingPathComponent("manifest.json")
        let contents = try Data(contentsOf: manifest)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: contents) as? [String: Any])
        let payload: [String: Any] = [
            "path": "cache/00000000-0000-4000-8000-000000000001.brep",
            "lengthBytes": 256 * 1024 * 1024 + 1, "sha256": String(repeating: "a", count: 64),
            "purpose": "derivedBRep", "cacheKey": "other-kernel-build"
        ]
        let cache = file.appendingPathComponent("cache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: false)
        let cachedShape = file.appendingPathComponent(try XCTUnwrap(payload["path"] as? String))
        try Data().write(to: cachedShape)
        let sparse = try FileHandle(forWritingTo: cachedShape)
        try sparse.truncate(atOffset: 256 * 1024 * 1024 + 1)
        try sparse.close()
        object["payloads"] = [payload]
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        let reopened = try await NativePackage.open(file)
        let evaluation = try await PartEvaluator(geometry: geometry).evaluate(reopened)
        XCTAssertEqual(evaluation.states.values.filter { $0 == .valid }.count, 25)
        XCTAssertEqual(evaluation.bodies.count, 1)
        XCTAssertTrue(reopened.geometry.isEmpty)

        object["payloads"] = Array(repeating: payload, count: 10_001)
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        do {
            _ = try await NativePackage.open(file)
            XCTFail("The payload count limit should apply before processing cache files.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("10,000")) }

        var records: [[String: Any]] = []
        var parts: [[String: Any]] = []
        var outputs: [[String: Any]] = []
        var bodies: [[String: Any]] = []
        for _ in 0..<5 {
            let id = CADID().description, key = CADID().description, path = "geometry/\(CADID()).brep"
            records.append(["path": path, "lengthBytes": 256 * 1024 * 1024, "sha256": String(repeating: "a", count: 64),
                            "purpose": "importedBRep", "cacheKey": NSNull()])
            parts.append(["bodyId": id, "partKey": key, "instancePath": [], "bodySlot": 0, "sourceUnit": "mm",
                          "millimetersPerSourceUnit": 1, "rgba": NSNull(), "payloadPath": path])
            outputs.append(["bodyId": id, "disposition": "create", "provenanceKey": Provenance.imported(partKey: key, instancePath: [], slot: 0)])
            bodies.append(["id": id, "name": "Stock", "visible": true])
        }
        object["features"] = [["id": CADID().description, "type": "importSTEP", "name": "Import STEP", "enabled": true,
                               "inputs": [], "parameters": ["sourceName": "Stock.step", "solids": parts], "outputs": outputs]]
        object["bodies"] = bodies
        object["sketchVisibility"] = [:]
        object["payloads"] = records
        try JSONSerialization.data(withJSONObject: object).write(to: manifest)
        do {
            _ = try await NativePackage.open(file)
            XCTFail("The aggregate budget should reject the manifest before opening geometry files.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("1 GiB"), error.localizedDescription) }
    }

    func testTransformedBracketSTLHasOutwardOrientation() async throws {
        let service = geometry
        var draft = try rectangle(.zero, Point2(65, 40))
        draft.entities.append(SketchEntity(.circle(center: Point2(32.5, 20), radius: 5)))
        let sweep = try await service.extrude(draft, frame: SketchFrame(.xy), distance: 8)
        let moved = try await service.transform(XCTUnwrap(sweep.first?.solid),
                                               by: .init(rotation: SIMD3(0, 0, Double.pi / 2), translation: SIMD3(30, 0, 0)))
        let destination = try folder().appendingPathComponent("Bracket.stl")
        try await service.writeSTL([.init(solid: moved, name: "Bracket")], to: destination)
        let exact = try await service.properties(of: moved)
        let data = try Data(contentsOf: destination)
        var volume = 0.0
        for offset in stride(from: 84, to: data.count, by: 50) {
            func vertex(_ index: Int) -> SIMD3<Double> {
                let start = offset + 12 + 12 * index
                let values = (0..<3).map { axis in
                    data.withUnsafeBytes { Double(Float(bitPattern: UInt32(littleEndian: $0.loadUnaligned(
                        fromByteOffset: start + 4 * axis, as: UInt32.self)))) }
                }
                return SIMD3(values)
            }
            volume += simd_dot(vertex(0), simd_cross(vertex(1), vertex(2))) / 6
        }
        XCTAssertEqual(volume, exact.volume, accuracy: 5)
    }

    func testFileInterruptionDriver() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let folder = env["MACCAD_FILE_DRIVER_ROOT"], let phase = env["MACCAD_FILE_DRIVER_PHASE"] else {
            throw XCTSkip("Run Scripts/check-file-transactions.sh to exercise process interruption.")
        }
        let root = URL(fileURLWithPath: folder, isDirectory: true)
        let file = root.appendingPathComponent("Test.maccad")
        let recovery = root.appendingPathComponent("Recovery")
        let ready = root.appendingPathComponent("ready")
        let before = try await NativePackage.load(file)
        if env["MACCAD_FILE_DRIVER_VERIFY"] == "1" {
            let revision: UInt64 = phase == "afterReplacement" ? 26 : 25
            XCTAssertEqual(before.package.manifest.revision, revision)
            XCTAssertEqual(before.package.manifest.features.count, 25)
            if phase == "catalog" {
                let offers = await RecoveryStore.offers(in: recovery)
                let offer = try XCTUnwrap(offers.first)
                XCTAssertEqual(offers.count, 1)
                let claim = try RecoveryStore.claim(offer, in: recovery)
                let published = try await claim.load()
                XCTAssertEqual(published.manifest.revision, 25)
            }
            return
        }

        let pause: @Sendable () throws -> Void = {
            try Data(String(ProcessInfo.processInfo.processIdentifier).utf8).write(to: ready, options: .atomic)
            // The external driver terminates this isolated XCTest host at the selected checkpoint.
            Thread.sleep(forTimeInterval: 30)
            throw POSIXError(.ETIMEDOUT)
        }
        var edited = before.package
        edited.manifest.revision = 26
        if phase == "catalog" {
            let session = RecoveryStore.Session(root: recovery) { entry in
                if entry.revision == 26 { try pause() }
            }
            try await session.snapshot(before.package, source: nil, generation: nil, epoch: 1)
            try await session.snapshot(edited, source: nil, generation: nil, epoch: 1)
        } else {
            _ = try await NativePackage.save(edited, to: file, expecting: .matching(before.generation)) { stage in
                if stage.rawValue == phase { try pause() }
            }
        }
        XCTFail("The transaction driver did not terminate this process at \(phase).")
    }

    @MainActor
    private func waitForWorker(_ document: SceneDocument) async {
        for _ in 0..<500 where document.isWorking { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(document.isWorking)
    }
}
