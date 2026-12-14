import AppKit
import SwiftUI
import Foundation
import MacCadCore
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class VerifiedSTEPExchangeTests: XCTestCase {
    @MainActor func testPreparedSTEPSelectionSavesVerifiedBodiesWithTheirOriginalNamesColorsAndPoses() async throws {
        let service = geometry
        let history = makeHistory(geometry: service)
        let blank = try await service.box(width: 10, depth: 8, height: 2)
        let rotated = try await service.transform(blank, by: .init(rotation: SIMD3(0, 0, .pi / 2), translation: SIMD3(100, 25, 3)))
        let bodyName = String(repeating: "⚙🛠", count: 50) + #" \X2\00F6\X0\ O'Rourke"#
        let first = try await addImportedBody(blank, name: bodyName, rgba: [1, 0, 0, 1], to: history, geometry: service).0
        let hidden = try await addImportedBody(rotated, name: bodyName, rgba: [0, 0, 1, 1], to: history, geometry: service).0
        let excluded = try await addImportedBody(blank, name: "Excluded", to: history, geometry: service).0
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.setBodyVisibility(false, for: [hidden.bodyId])
        document.chooseExport(.step)
        let request = try XCTUnwrap(document.exportRequest)
        let selected = [first.bodyId, hidden.bodyId]
        XCTAssertEqual(request.scope.visibleBodies.map(\.id), [first.bodyId, excluded.bodyId])
        let folder = try temporaryFolder(), output = folder.appendingPathComponent("Reviewed.step")
        let original = Data("existing STEP".utf8)
        try original.write(to: output)

        let noProof = job(request, selected: selected)
        XCTAssertFalse(noProof.hasPreparedSTEP)
        XCTAssertNil(document.exportSelection(noProof, to: output))
        XCTAssertEqual(try Data(contentsOf: output), original)
        let proof = try await document.prepareSTEPExport(request, bodyIDs: selected)
        XCTAssertEqual(proof.occurrenceCount, 2)
        XCTAssertGreaterThan(proof.byteCount, 1_000)
        XCTAssertFalse(job(request, selected: [first.bodyId], proof: proof).hasPreparedSTEP)
        let archiveProof = try await document.prepareSTEPExport(request, bodyIDs: selected, asZIP: true)
        var archive = job(request, selected: selected, proof: archiveProof)
        XCTAssertFalse(archive.hasPreparedSTEP)
        archive.stepZIP = true
        XCTAssertTrue(archive.hasPreparedSTEP)
        XCTAssertEqual(archive.fileExtension, "zip")
        XCTAssertTrue(archive.fileName.hasSuffix("-STEP.zip"))
        let zip = folder.appendingPathComponent(archive.fileName)
        await (try XCTUnwrap(document.exportSelection(archive, to: zip))).value
        XCTAssertNil(document.error)
        XCTAssertTrue(try Data(contentsOf: zip).starts(with: [0x50, 0x4b, 3, 4]))
        document.exportRequest = nil
        let ready = job(request, selected: selected, proof: proof)
        XCTAssertTrue(ready.hasPreparedSTEP)
        let write = try XCTUnwrap(document.exportSelection(ready, to: output))
        await write.value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.exportedName, output.path)
        XCTAssertEqual(try Data(contentsOf: output).count, proof.byteCount)
        let result = try await service.importSTEP(output)
        XCTAssertTrue(result.skipped.isEmpty)
        XCTAssertEqual(result.solids.map(\.name), [bodyName, bodyName])
        XCTAssertEqual(result.solids.map(\.rgba), [[1, 0, 0, 1], [0, 0, 1, 1]])
        XCTAssertEqual(result.solids.map(\.sourceUnit), ["mm", "mm"])
        let restored = try await service.decodeBRep(try XCTUnwrap(result.solids.last).payload)
        let properties = try await service.properties(of: restored)
        XCTAssertEqual(properties.volume, 160, accuracy: 1e-8)
        assertDistance(properties.minimum, SIMD3(92, 25, 3), accuracy: 1e-6)
        assertDistance(properties.maximum, SIMD3(100, 35, 5), accuracy: 1e-6)

        let saved = try Data(contentsOf: output)
        document.setBodyVisibility(true, for: [hidden.bodyId])
        XCTAssertNil(document.exportSelection(ready, to: output))
        XCTAssertEqual(try Data(contentsOf: output), saved)
    }

    func testVerifiedSTEPUsesTheFileProductIdentityForACoincidentAndHundredBodySelection() async throws {
        let service = geometry
        let solid = try await service.box(width: 3, depth: 4, height: 5)
        var items = [GeometryService.ExchangeBody(solid: solid, name: "Plate"),
                     .init(solid: solid, name: "Plate", rgba: [1, 0, 0, 1])]
        for index in 2..<100 {
            let position = SIMD3<Double>(Double(index % 10) * 8, Double(index / 10) * 9, 0)
            let body = try await service.transform(solid, by: .init(translation: position))
            items.append(.init(solid: body, name: "Plate"))
        }
        let verified = try await service.verifiedSTEPExchange(items)
        XCTAssertEqual(verified.occurrences.count, 100)
        for (index, result) in verified.occurrences.enumerated() {
            let position = index < 2 ? .zero : SIMD3<Double>(Double(index % 10) * 8, Double(index / 10) * 9, 0)
            assertDistance(result.minimum, position, accuracy: 1e-6)
            XCTAssertEqual(result.sourceVolume, 60, accuracy: 1e-8)
            XCTAssertEqual(result.importedVolume, 60, accuracy: 1e-8)
            XCTAssertEqual(result.solidCount, 1)
            XCTAssertEqual(result.proofMode, "native-properties")
        }
        let folder = try temporaryFolder()
        let url = folder.appendingPathComponent("Verified 100.step")
        try verified.bytes.write(to: url)
        let reopened = try await service.importSTEP(url)
        XCTAssertEqual(reopened.solids.count, 100)
        XCTAssertTrue(reopened.skipped.isEmpty)
        XCTAssertEqual(reopened.solids.filter { $0.rgba == [1, 0, 0, 1] }.count, 1)
    }

    @MainActor func testPendingSTEPVerificationCancelsAndDiscardsObsoleteDocumentRevision() async throws {
        let gate = QualificationGate(resources: testResources, holdTimeout: .seconds(10))
        let history = makeHistory(geometry: gate.geometry)
        let box = try await gate.geometry.box(width: 5, depth: 4, height: 3)
        let body = try await addImportedBody(box, name: "Test stock", to: history, geometry: gate.geometry).0
        let document = try await openDocument(copyOf: history.current.package, geometry: gate.geometry)
        defer { gate.signal(); document.cancelOperations() }
        for (cancel, archive) in [(true, false), (true, true), (false, true)] {
            document.chooseExport(.step)
            let request = try XCTUnwrap(document.exportRequest)
            gate.arm()
            let attempt = Task { try await document.prepareSTEPExport(request, bodyIDs: [body.bodyId], asZIP: archive) }
            _ = try await waitForObservation("STEP verification worker", timeout: .seconds(5)) { gate.isEntered ? true : nil }
            if cancel { attempt.cancel() }
            else { document.setBodyVisibility(false, for: [body.bodyId]) }
            gate.signal()
            do {
                _ = try await attempt.value
                XCTFail("Canceled or obsolete preparation must not produce a save receipt.")
            } catch is CancellationError {
                XCTAssertTrue(cancel)
            } catch {
                XCTAssertFalse(cancel)
                XCTAssertTrue(error.localizedDescription.contains("changed during verification"))
            }
            document.exportRequest = nil
        }
    }

    @MainActor func testSTEPPackingKeepsComponentsTogetherAndSplitsOnlyOversizedGroups() async throws {
        let service = geometry
        let shape = try await service.box(width: 1, depth: 2, height: 3)
        let properties = try await service.properties(of: shape)
        func group(_ count: Int) -> [SceneDocument.ExportScope.Body] {
            let id = CADID()
            return (0..<count).map { _ in
                .init(id: CADID(), label: "Stock", assemblyPath: [], visible: true,
                      item: .init(solid: shape, name: "Stock"), properties: properties, componentID: id, componentName: "Stock")
            }
        }
        let limit = GeometryService.maximumVerifiedSTEPExchangeBodies
        let big = group(limit + 1), medium = group(180), small = group(76)
        let mixed = big + medium + small
        let files = STEPSet(mixed).files
        XCTAssertEqual(files.map { $0.bodies.count }, [256, 256, 1])
        XCTAssertEqual(files[1].bodies.map(\.id), (medium + small).map(\.id))
        XCTAssertEqual(files.flatMap { $0.bodies.map(\.id) }.sorted(), mixed.map(\.id).sorted())
        XCTAssertEqual(files.map(\.name), ["Assembly-001.step", "Assembly-002.step", "Assembly-003.step"])
        XCTAssertEqual(STEPSet(group(1000)).files.map { $0.bodies.count }, [256, 256, 256, 232])
        if let output = ProcessInfo.processInfo.environment["MACCAD_STEP_SHOT"] {
            try await renderMonarchPanel(path: output)
        }
    }

    @MainActor private func renderMonarchPanel(path: String) async throws {
        let name = "204 Monarch Toolroom Lathe.maccad"
        let copy = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples").appendingPathComponent(name), to: copy)
        let document = try await openDocument(at: copy)
        defer { document.cancelOperations() }
        document.chooseExport(.step)
        let request = try XCTUnwrap(document.exportRequest)
        let panel = ExportOptionsView(request: request, inspect: { try await document.inspectExportShells(request, bodyIDs: $0) },
            verifySTEP: { try await document.prepareSTEPExport(request, bodyIDs: $0, asZIP: $1) }, chooseFile: { _ in }, cancel: {})
        let host = NSHostingView(rootView: panel.environment(\.colorScheme, .dark))
        let window = NSPanel(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                             styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.appearance = NSAppearance(named: .darkAqua)
        window.ignoresMouseEvents = true
        window.alphaValue = 0
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: path))
    }

    private func job(_ request: SceneDocument.ExportRequest, selected: [CADID],
                     proof: SceneDocument.STEPPreparation? = nil) -> SceneDocument.ExchangeSaveJob {
        .init(request: request, bodyIDs: selected, stlMode: .perBody, review: nil, acknowledged: false, stepPreparation: proof)
    }
}
