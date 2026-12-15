import CoreGraphics
import Darwin
import Foundation
import ImageIO
import MacCadSketch
import UniformTypeIdentifiers
import XCTest
@testable import MacCadCore
@testable import MacCadPersistence

final class ComponentLibraryStoreTests: XCTestCase {
    @MainActor func testLibraryConfirmationAndNewOnlyExportsProtectExistingCopies() async throws {
        let folder = try temporaryFolder()
        let store = ComponentLibraryStore(root: folder.appendingPathComponent("library"), geometry: geometry)
        let entry = try await store.add(name: "Original", package: sample())
        let pack = folder.appendingPathComponent("Parts.maccadlib")
        let part = folder.appendingPathComponent("Plate.maccad")
        try await store.exportPack(to: pack, replacingExisting: false)
        try await store.exportPart(id: entry.id, to: part, replacingExisting: false)
        let generation = try await NativePackage.load(part).generation
        try await store.rename(id: entry.id, name: "Renamed")
        await assertLibraryRejects { try await store.remove(id: entry.id, confirmingName: "Original") }
        let remaining = try await store.list()
        XCTAssertEqual(remaining.map(\.name), ["Renamed"])
        await assertLibraryRejects { try await store.exportPack(to: pack, replacingExisting: false) }
        await assertLibraryRejects { try await store.exportPart(id: entry.id, to: part, replacingExisting: false) }
        let preview = try await store.previewImport(from: pack)
        XCTAssertEqual(preview.names, ["Original"])
        let preserved = try await NativePackage.load(part)
        XCTAssertEqual(preserved.generation, generation)
    }

    @MainActor func testPortableCopiesKeepTheEditablePartAndReceiveFreshIDs() async throws {
        let temporary = try temporaryFolder()
        let source = ComponentLibraryStore(root: temporary.appendingPathComponent("source"), geometry: geometry)
        let receivingRoot = temporary.appendingPathComponent("receiving")
        let receiving = ComponentLibraryStore(root: receivingRoot, geometry: geometry)
        let package = try await sample()
        let thumbnail = try png(width: 8)
        let saved = try await source.add(name: "  Plate  ", package: package, thumbnail: thumbnail)
        XCTAssertEqual(saved.name, "Plate")
        XCTAssertEqual(saved.thumbnail, thumbnail)

        let backup = temporary.appendingPathComponent("Parts.maccadlib")
        try await source.exportPack(to: backup)
        let previous = try await receiving.add(name: "PLATE", package: package)
        let preview = try await receiving.previewImport(from: backup)
        XCTAssertEqual(preview.names, ["Plate"])
        XCTAssertEqual(preview.duplicateNames, 1)
        let before = try await receiving.list()
        XCTAssertEqual(before.map(\.id), [previous.id])
        try FileManager.default.removeItem(at: backup)
        let firstImport = try await receiving.applyImport(preview)
        let secondImport = try await receiving.applyImport(preview)
        let first = try XCTUnwrap(firstImport.first)
        let second = try XCTUnwrap(secondImport.first)
        XCTAssertEqual(Set([saved.id, previous.id, first.id, second.id]).count, 4)
        XCTAssertEqual(first.thumbnail, thumbnail)
        XCTAssertEqual(first.package.manifest, package.manifest)
        XCTAssertEqual(first.package.geometry, package.geometry)

        try await receiving.rename(id: first.id, name: "Mounting Plate")
        try await receiving.remove(id: second.id)
        let reopened = ComponentLibraryStore(root: receivingRoot, geometry: geometry)
        let entries = try await reopened.list()
        XCTAssertEqual(entries.map(\.name), ["PLATE", "Mounting Plate"])
        let document = temporary.appendingPathComponent("Saved Plate.maccad", isDirectory: true)
        try await reopened.exportPart(id: first.id, to: document)
        let exported = try await NativePackage.open(document)
        XCTAssertEqual(exported.manifest, package.manifest)
        XCTAssertEqual(exported.geometry, package.geometry)
    }

    @MainActor func testMixedPackPreservesComponentMarkerAndSketchOnlySnapshot() async throws {
        let temporary = try temporaryFolder()
        let source = ComponentLibraryStore(root: temporary.appendingPathComponent("source"), geometry: geometry)
        let receiving = ComponentLibraryStore(root: temporary.appendingPathComponent("receiving"), geometry: geometry)
        let legacy = try await sample()
        let group = try await source.add(name: "Legacy Plate", package: legacy)
        XCTAssertNil(group.componentID)

        let history = makeHistory()
        let (create, component) = try await history.prepareCreateComponent(name: "Layout")
        try history.commit(create)
        var sketch = try Feature.rectSketch(Point2(4, 3), Point2(24, 15), name: "Editable Layout")
        sketch.componentID = component
        try await append(sketch, to: history)
        let layout = history.current.package
        let tagged = try await source.add(name: "Layout", package: layout, componentID: component)
        XCTAssertEqual(tagged.componentID, component)
        XCTAssertNil(tagged.thumbnail)
        await assertLibraryRejects { _ = try await source.add(name: "Missing marker", package: layout) }
        await assertLibraryRejects { _ = try await source.add(name: "Unknown marker", package: layout, componentID: CADID()) }
        try await append(Feature.rectSketch(Point2(50, 0), Point2(70, 12), name: "Other Owner"), to: history)
        await assertLibraryRejects {
            _ = try await source.add(name: "Scope Mismatch", package: history.current.package, componentID: component)
        }

        let pack = temporary.appendingPathComponent("Mixed.maccadlib")
        try await source.exportPack(to: pack)
        let preview = try await receiving.previewImport(from: pack)
        let copied = try await receiving.applyImport(preview)
        let entries = try await receiving.list()
        XCTAssertEqual(entries.map(\.componentID), [nil, component])
        XCTAssertEqual(entries.map(\.id), copied.map(\.id))
        XCTAssertNotEqual(entries.last?.id, tagged.id)
        XCTAssertEqual(entries.last?.package.manifest, layout.manifest)
        let exported = temporary.appendingPathComponent("Layout Only.maccad")
        try await receiving.exportPart(id: try XCTUnwrap(entries.last?.id), to: exported)
        let opened = try await NativePackage.open(exported)
        XCTAssertEqual(opened.manifest.features, layout.manifest.features)
        XCTAssertTrue(opened.manifest.bodies.isEmpty)
    }

    @MainActor func testPortableSolidGroupRetainsJointAndConsumedHistory() async throws {
        let temporary = try temporaryFolder()
        let source = ComponentLibraryStore(root: temporary.appendingPathComponent("source"), geometry: geometry)
        let receiving = ComponentLibraryStore(root: temporary.appendingPathComponent("receiving"), geometry: geometry)
        let history = makeHistory()
        let (base, _) = try await makeStock(in: history, size: Point2(20, 10), thickness: 5, direction: .reverse)
        let (_, tabFeature) = try await makeStock(in: history, size: Point2(8, 10), origin: Point2(18, 0),
                                                 thickness: 5, direction: .reverse)
        let tab = try bodyFor(tabFeature.id, in: history)
        let jointBase = try await add(.boolean(.union), inputs: [.target(base.version), .tool(tab.version)], to: history)
        let merged = try bodyFor(jointBase.id, in: history)
        let (_, movingFeature) = try await makeStock(in: history, size: Point2(20, 10), origin: Point2(70, 0), thickness: 4)
        let moving = try bodyFor(movingFeature.id, in: history)
        func anchor(_ body: EvaluatedBody, normal: SIMD3<Double>) async throws -> AssemblyJoint.Anchor {
            let face = try await body.planarFace(normal: normal, geometry: geometry)
            return try await AssemblyJoint.Anchor(bodyID: body.id, faceKey: face).capturingClocking(for: body, using: geometry)
        }
        let parent = try await anchor(merged, normal: SIMD3(0, 0, 1))
        let child = try await anchor(moving, normal: SIMD3(0, 0, -1))
        let joint = try AssemblyJoint(name: "Travel", kind: .slider, parent: parent, child: child, position: 8, maximum: 12)
        try history.commit(await history.prepareAssemblyJoints([joint]))
        let package = history.current.package
        XCTAssertEqual(package.manifest.bodies.count, 3)
        XCTAssertEqual(Set(history.current.active.keys), [base.id, moving.id])

        let saved = try await source.add(name: "Slide", package: package)
        let pack = temporary.appendingPathComponent("Slide.maccadlib")
        try await source.exportPack(to: pack)
        let preview = try await receiving.previewImport(from: pack)
        let applied = try await receiving.applyImport(preview)
        let imported = try XCTUnwrap(applied.first)
        XCTAssertNotEqual(imported.id, saved.id)
        XCTAssertEqual(imported.package.manifest, package.manifest)
        let result = try await PartEvaluator(geometry: geometry).evaluate(imported.package)
        XCTAssertEqual(result.active, history.current.active)
        let before = try XCTUnwrap(history.current.assembly.placements[moving.id])
        let after = try XCTUnwrap(result.assembly.placements[moving.id])
        XCTAssertTrue(before.matches(after))

        let external = try AssemblyJoint.Anchor(bodyID: CADID(), faceKey: child.faceKey)
        let consumed = try await anchor(tab, normal: SIMD3(0, 0, -1))
        for invalidAnchor in [external, consumed] {
            var invalid = package
            try invalid.manifest.setAssemblyJoints([
                AssemblyJoint(name: "Unavailable member", kind: .fixed, parent: parent, child: invalidAnchor)
            ])
            await assertLibraryRejects { _ = try await receiving.add(name: "Broken slide", package: invalid) }
        }
        let remaining = try await receiving.list()
        XCTAssertEqual(remaining.map(\.id), [imported.id])
    }

    @MainActor func testMalformedPacksAndUnbuildablePartsLeaveTheSavedSnapshotUntouched() async throws {
        let temporary = try temporaryFolder()
        let root = temporary.appendingPathComponent("library")
        let store = ComponentLibraryStore(root: root, geometry: geometry)
        let package = try await sample()
        let saved = try await store.add(name: "Good Stock", package: package)
        let catalog = root.appendingPathComponent("library.json")
        let original = try Data(contentsOf: catalog)
        let goodBackup = temporary.appendingPathComponent("Good.maccadlib")
        try await store.exportPack(to: goodBackup)
        let healthy = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: goodBackup)) as? [String: Any])
        let entries = try XCTUnwrap(healthy["entries"] as? [[String: Any]])
        var badVersion = healthy
        badVersion["version"] = 2
        var duplicate = healthy
        duplicate["entries"] = entries + entries
        var unknown = healthy
        unknown["surprise"] = true
        for (index, object) in [badVersion, duplicate, unknown].enumerated() {
            let pack = temporary.appendingPathComponent("Malformed-\(index).maccadlib")
            try JSONSerialization.data(withJSONObject: object).write(to: pack)
            do {
                _ = try await store.previewImport(from: pack)
                XCTFail("An unsupported portable pack was accepted.")
            } catch is CancellationError { throw CancellationError() }
            catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        }

        let tooWide = try png(width: 257)
        do {
            _ = try await store.add(name: "Oversized Thumbnail", package: package, thumbnail: tooWide)
            XCTFail("An oversized PNG was accepted.")
        } catch is CancellationError { throw CancellationError() }
        catch { XCTAssertTrue(error.localizedDescription.contains("PNG")) }

        let invalidBRep = Data("Invalid native geometry".utf8)
        let bodyID = CADID(), payloadID = CADID()
        let part = ImportedPart(bodyId: bodyID, partKey: "fixture", payload: payloadID)
        var manifest = PartManifest(occt: geometry.version)
        manifest.bodies = [BodyRecord(id: bodyID, name: "Bad BRep")]
        manifest.payloads = [PayloadRecord(path: part.payloadPath, bytes: invalidBRep)]
        let provenance = Provenance.imported(partKey: part.partKey, instancePath: part.instancePath, slot: part.bodySlot)
        manifest.features = [Feature(.importSTEP("Invalid.step", [part]), inputs: [],
                                     outputs: [FeatureOutput(bodyID, .create, provenance)])]
        try manifest.validate()
        do {
            _ = try await store.add(name: "Bad native payload",
                                    package: PartPackage(manifest: manifest, geometry: [part.payloadPath: invalidBRep]))
            XCTFail("Unbuildable bytes with a valid payload checksum were accepted.")
        } catch is CancellationError { throw CancellationError() }
        catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        XCTAssertEqual(try Data(contentsOf: catalog), original)
        let listed = try await store.list()
        XCTAssertEqual(listed.map(\.id), [saved.id])
    }

    @MainActor func testPortableNativeBRepCopiesKeepTheirPayloadAndRejectDigestMismatch() async throws {
        let temporary = try temporaryFolder()
        let store = ComponentLibraryStore(root: temporary.appendingPathComponent("source"), geometry: geometry)
        let receiving = ComponentLibraryStore(root: temporary.appendingPathComponent("receiving"), geometry: geometry)
        let history = makeHistory()
        let solid = try await geometry.box(width: 5, depth: 4, height: 3)
        _ = try await addImportedBody(solid, name: "Reference Blank", to: history)
        let package = history.current.package
        let part = try await store.add(name: "Reference Blank", package: package)
        let portable = temporary.appendingPathComponent("Reference Blank.maccadlib")
        try await store.exportPack(to: portable)
        let preview = try await receiving.previewImport(from: portable)
        let applied = try await receiving.applyImport(preview)
        let copied = try XCTUnwrap(applied.first)
        XCTAssertNotEqual(part.id, copied.id)
        XCTAssertEqual(copied.package.manifest, package.manifest)
        XCTAssertEqual(copied.package.geometry, package.geometry)

        var wire = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: portable)) as? [String: Any])
        var entries = try XCTUnwrap(wire["entries"] as? [[String: Any]])
        var payload = try XCTUnwrap(entries[0]["geometry"] as? [String: String])
        let file = try XCTUnwrap(payload.keys.first)
        let bytes = try XCTUnwrap(payload[file].flatMap { Data(base64Encoded: $0) })
        var changed = bytes
        changed[changed.startIndex] ^= 1
        payload[file] = changed.base64EncodedString()
        entries[0]["geometry"] = payload
        wire["entries"] = entries
        try JSONSerialization.data(withJSONObject: wire).write(to: portable)
        do {
            _ = try await receiving.previewImport(from: portable)
            XCTFail("A changed B-rep with a stale digest was accepted.")
        } catch is CancellationError { throw CancellationError() }
        catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        let remaining = try await receiving.list()
        XCTAssertEqual(remaining.map(\.id), [copied.id])
    }

    @MainActor func testExistingLibraryLockMayNotBeAnAlias() async throws {
        let root = try temporaryFolder()
        let store = ComponentLibraryStore(root: root, geometry: geometry)
        let other = root.appendingPathComponent("other")
        let lock = root.appendingPathComponent("library.lock")
        let marker = Data("leave unchanged".utf8)
        try marker.write(to: other)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: other)
        await assertLibraryRejects { _ = try await store.list() }
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.linkItem(at: other, to: lock)
        await assertLibraryRejects { _ = try await store.list() }
        XCTAssertEqual(try Data(contentsOf: other), marker)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("library.json").path))
    }

    @MainActor func testConcurrentActorsDoNotLoseWritesAndCanceledLockWaitDoesNotPublish() async throws {
        let root = try temporaryFolder().appendingPathComponent("library")
        let first = ComponentLibraryStore(root: root, geometry: geometry)
        let second = ComponentLibraryStore(root: root, geometry: geometry)
        let package = try await sample()
        async let plate = first.add(name: "Plate", package: package)
        async let bracket = second.add(name: "Bracket", package: package)
        let (a, b) = try await (plate, bracket)
        let listed = try await second.list()
        XCTAssertEqual(Set(listed.map(\.id)), [a.id, b.id])

        let descriptor = open(root.appendingPathComponent("library.lock").path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
        XCTAssertGreaterThanOrEqual(descriptor, 0)
        guard descriptor >= 0 else { return }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return XCTFail("Could not hold the test's library lease.") }
        let waiting = Task { try await second.rename(id: a.id, name: "Unpublished") }
        try await Task.sleep(for: .milliseconds(50))
        waiting.cancel()
        do {
            try await waiting.value
            XCTFail("A canceled transaction published a rename.")
        } catch is CancellationError {}
        _ = flock(descriptor, LOCK_UN)
        let final = try await first.list()
        XCTAssertEqual(final.first(where: { $0.id == a.id })?.name, "Plate")
        XCTAssertEqual(Set(final.map(\.id)), [a.id, b.id])
    }

    @MainActor func testApplyRechecksCapacityAgainstALaterWriter() async throws {
        let temporary = try temporaryFolder()
        let source = ComponentLibraryStore(root: temporary.appendingPathComponent("source"), geometry: geometry)
        _ = try await source.add(name: "Stock", package: sample())
        let portable = temporary.appendingPathComponent("Stock.maccadlib")
        try await source.exportPack(to: portable)
        let destination = temporary.appendingPathComponent("destination")
        let first = ComponentLibraryStore(root: destination, geometry: geometry)
        let second = ComponentLibraryStore(root: destination, geometry: geometry)
        let previousPreview = try await first.previewImport(from: portable)
        let otherPreview = try await second.previewImport(from: portable)
        for _ in 0..<ComponentLibraryStore.maximumEntries {
            _ = try await second.applyImport(otherPreview)
        }
        let originalFile = try Data(contentsOf: destination.appendingPathComponent("library.json"))
        do {
            _ = try await first.applyImport(previousPreview)
            XCTFail("Apply used the capacity from before its preview.")
        } catch is CancellationError { throw CancellationError() }
        catch { XCTAssertTrue(error.localizedDescription.contains("50")) }
        let entries = try await first.list()
        XCTAssertEqual(entries.count, ComponentLibraryStore.maximumEntries)
        XCTAssertEqual(Set(entries.map(\.id)).count, entries.count)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent("library.json")), originalFile)
    }

    @MainActor func testUsableRowsRemainAvailableDuringTargetedRecovery() async throws {
        let temporary = try temporaryFolder()
        let root = temporary.appendingPathComponent("library")
        let store = ComponentLibraryStore(root: root, geometry: geometry)
        let file = root.appendingPathComponent("library.json")
        let package = try await sample()
        let first = try await store.add(name: "First plate", package: package)
        let last = try await store.add(name: "Last plate", package: package)
        let rows = try storedRows(file)
        var damaged = rows[0]
        damaged["id"] = UUID().uuidString
        damaged["name"] = "Broken plate"
        damaged["manifest"] = Data("{ incomplete manifest".utf8).base64EncodedString()
        let firstRow = try JSONSerialization.data(withJSONObject: rows[0])
        let brokenRow = try JSONSerialization.data(withJSONObject: damaged, options: [.prettyPrinted])
        let lastRow = try JSONSerialization.data(withJSONObject: rows[1])
        let original = storeWire([firstRow, brokenRow, lastRow])
        try original.write(to: file, options: .atomic)

        let recovery = try await store.catalog()
        XCTAssertEqual(recovery.entries.map(\.id), [first.id, last.id])
        XCTAssertFalse(recovery.isPartial)
        let broken = try XCTUnwrap(recovery.damagedRows.first)
        XCTAssertEqual(recovery.damagedRows.count, 1)
        XCTAssertTrue(broken.label.contains("Broken plate"))
        XCTAssertFalse(broken.diagnostic.isEmpty)
        let reset = try XCTUnwrap(recovery.resetToken)
        await assertLibraryRejects { try await store.rename(id: first.id, name: "Changed") }
        await assertLibraryRejects { _ = try await store.add(name: "Extra", package: package) }
        let backup = temporary.appendingPathComponent("Complete.maccadlib")
        await assertLibraryRejects { try await store.exportPack(to: backup) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: backup.path))
        XCTAssertEqual(try Data(contentsOf: file), original)

        let document = temporary.appendingPathComponent("Usable.maccad", isDirectory: true)
        try await store.exportPart(id: first.id, to: document)
        let exported = try await NativePackage.open(document)
        XCTAssertEqual(exported.manifest, package.manifest)
        let otherProcess = ComponentLibraryStore(root: root, geometry: geometry)
        await assertLibraryRejects { try await otherProcess.removeDamaged(broken) }
        try await otherProcess.remove(id: first.id)
        XCTAssertEqual(try Data(contentsOf: file), storeWire([brokenRow, lastRow]))
        await assertLibraryRejects { try await store.removeDamaged(broken) }
        await assertLibraryRejects { try await store.reset(reset) }

        let refreshed = try await store.catalog()
        try await store.removeDamaged(try XCTUnwrap(refreshed.damagedRows.first))
        XCTAssertEqual(try Data(contentsOf: file), storeWire([lastRow]))
        let healthy = try await store.catalog()
        XCTAssertEqual(healthy.entries.map(\.id), [last.id])
        XCTAssertNil(healthy.resetToken)
        XCTAssertTrue(healthy.damagedRows.isEmpty)
    }

    @MainActor func testOffPageAndMalformedRowsCannotAliasAUsableID() async throws {
        let root = try temporaryFolder().appendingPathComponent("library")
        let store = ComponentLibraryStore(root: root, geometry: geometry)
        let package = try await sample()
        let aliased = try await store.add(name: "Aliased", package: package)
        let usable = try await store.add(name: "Usable", package: package)
        let file = root.appendingPathComponent("library.json")
        let prefix = try storedRows(file).map { try JSONSerialization.data(withJSONObject: $0) }
        let filler = Array(repeating: Data("null".utf8), count: ComponentLibraryStore.maximumEntries - 2)
        let tail = Data(#"{"\u0069d":"\#(aliased.id.uuidString.lowercased())","id":"\#(UUID().uuidString)","unused":true}"#.utf8)
        let original = storeWire(prefix + filler + [tail])
        try original.write(to: file, options: .atomic)

        let partial = try await store.catalog()
        XCTAssertTrue(partial.isPartial)
        XCTAssertEqual(partial.entries.map(\.id), [usable.id])
        XCTAssertEqual(partial.damagedRows.count, ComponentLibraryStore.maximumEntries - 1)
        XCTAssertTrue(partial.damagedRows.first?.diagnostic.contains("identifier") == true)
        await assertLibraryRejects { try await store.remove(id: aliased.id) }
        XCTAssertEqual(try Data(contentsOf: file), original)

        try await store.remove(id: usable.id)
        XCTAssertEqual(try Data(contentsOf: file), storeWire([prefix[0]] + filler + [tail]))
        let whole = try await store.catalog()
        XCTAssertFalse(whole.isPartial)
        XCTAssertTrue(whole.entries.isEmpty)
        XCTAssertEqual(whole.damagedRows.count, ComponentLibraryStore.maximumEntries)
        try await store.removeDamaged(try XCTUnwrap(whole.damagedRows.last))
        let unaliased = try await store.catalog()
        XCTAssertEqual(unaliased.entries.map(\.id), [aliased.id])
        XCTAssertEqual(try Data(contentsOf: file), storeWire([prefix[0]] + filler))
    }

    @MainActor func testUnrecoverableResetOnlyReplacesTheLibraryGeneration() async throws {
        let temporary = try temporaryFolder()
        let root = temporary.appendingPathComponent("library")
        let store = ComponentLibraryStore(root: root, geometry: geometry)
        _ = try await store.catalog()
        let file = root.appendingPathComponent("library.json")
        let recoveryFile = temporary.appendingPathComponent("Recovery.maccad")
        let sentinel = Data("unrelated recovery data".utf8)
        try sentinel.write(to: recoveryFile)
        try Data("{\"entries\":[".utf8).write(to: file)
        let broken = try await store.catalog()
        XCTAssertTrue(broken.entries.isEmpty)
        XCTAssertTrue(broken.damagedRows.isEmpty)
        XCTAssertNotNil(broken.diagnostic)
        let obsolete = try XCTUnwrap(broken.resetToken)

        let unsupported = Data(#"{"entries":[],"format":"maccad-component-library-store","version":2}"#.utf8)
        try unsupported.write(to: file, options: .atomic)
        await assertLibraryRejects { try await store.reset(obsolete) }
        XCTAssertEqual(try Data(contentsOf: file), unsupported)
        let refreshed = try await store.catalog()
        try await store.reset(try XCTUnwrap(refreshed.resetToken))
        let healthy = try await store.catalog()
        XCTAssertTrue(healthy.entries.isEmpty)
        XCTAssertNil(healthy.resetToken)
        XCTAssertEqual(try Data(contentsOf: recoveryFile), sentinel)
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("library.lock").path))

        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: recoveryFile)
        await assertLibraryRejects { _ = try await store.catalog() }
        XCTAssertEqual(try Data(contentsOf: recoveryFile), sentinel)
    }

    private func storedRows(_ file: URL) throws -> [[String: Any]] {
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        return try XCTUnwrap(envelope["entries"] as? [[String: Any]])
    }

    private func storeWire(_ rows: [Data]) -> Data {
        var data = Data(#"{"entries":["#.utf8)
        for (index, row) in rows.enumerated() {
            if index > 0 { data.append(UInt8(ascii: ",")) }
            data.append(row)
        }
        data.append(Data(#"],"format":"maccad-component-library-store","version":1}"#.utf8))
        return data
    }

    @MainActor private func assertLibraryRejects(_ work: @MainActor () async throws -> Void,
                                               file: StaticString = #filePath, line: UInt = #line) async {
        do {
            try await work()
            XCTFail("The library accepted an unavailable operation.", file: file, line: line)
        } catch {
            XCTAssertFalse(error is CancellationError, file: file, line: line)
        }
    }

    @MainActor private func sample() async throws -> PartPackage {
        let history = makeHistory()
        _ = try await makeStock(in: history, size: Point2(8, 6), thickness: 4)
        return history.current.package
    }

    private func png(width: Int) throws -> Data {
        let canvas = try XCTUnwrap(CGContext(data: nil, width: width, height: 4, bitsPerComponent: 8, bytesPerRow: 0,
                                             space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        canvas.setFillColor(red: 0.3, green: 0.7, blue: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: 4))
        let image = try XCTUnwrap(canvas.makeImage())
        let output = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return output as Data
    }
}
