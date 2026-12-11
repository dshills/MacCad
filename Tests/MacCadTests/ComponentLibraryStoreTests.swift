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
