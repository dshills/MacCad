import AppKit
import SwiftUI
import Foundation
import MacCadCore
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class VerifiedSTEPExchangeTests: XCTestCase {
    @MainActor func testAP242RestoresSemanticControlsAndRejectsDamagedAssociations() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 10, geometry: service)
        _ = try await addHole(on: stock, at: [12, 12, 10], diameter: 6, in: history, geometry: service)
        let body = try firstBody(in: history)
        let catalog = PrecisionInspection.Catalog(body.scene.mesh)
        let rim = try XCTUnwrap(catalog.rims.first { $0.centerMM.z < 1 })
        let datums = try [2, 0, 1].map { axis in try XCTUnwrap(catalog.planes.first { $0.direction[axis] < -0.999 }) }
        let path = try temporaryFolder().appendingPathComponent("GD&T.step")
        let groups = [GeometryService.STEPGroup(key: "1", name: "Table"), .init(key: "2", name: "Fixture")]
        for control in ManufacturingDefinition.Control.allCases {
            let mmc = control == .position || control == .perpendicularity
            let definition = try ManufacturingDefinition(bodyID: body.id, name: "Pilote Ø6", rim: rim.id,
                datums: datums.map(\.id), control: control, condition: mmc ? .hole : .regardless,
                toleranceMM: 0.086, deviationsMM: [-0.01, 0.035], raMicrometers: 0.8)
            var item = GeometryService.ExchangeBody(solid: body.scene.solid, name: "Plate", groups: groups)
            item.annotations = [try .init(definition, diameter: 6, rim: rim.ordinal, datums: datums.map { -Int32($0.ordinal) })]
            let file = try await service.verifiedSTEPExchange([item])
            let text = String(decoding: file.bytes, as: UTF8.self)
            for entity in ["DIMENSIONAL_SIZE(", "PLUS_MINUS_TOLERANCE(", "DATUM_FEATURE(", "GEOMETRIC_ITEM_SPECIFIC_USAGE("] {
                XCTAssertTrue(text.contains(entity), entity)
            }
            XCTAssertEqual(text.contains(".MAXIMUM_MATERIAL_REQUIREMENT."), mmc)
            try file.bytes.write(to: path)
            let imported = try await service.importSTEP(path)
            XCTAssertEqual(imported.skipped, [])
            let restored = try XCTUnwrap(imported.solids.first?.annotations.first)
            XCTAssertEqual(restored.control, control)
            XCTAssertEqual(restored.deviationsMM, definition.deviationsMM)
            XCTAssertEqual(restored.name, definition.name)
            XCTAssertEqual(restored.datums.count, 3)
            guard control == .position else { continue }
            // Change the semantic measurement alone. A descriptor-only round trip would miss it.
            func replaceMeasurement(after prefix: String, by value: String) throws -> String {
                let start = try XCTUnwrap(text.range(of: prefix)?.upperBound)
                let end = try XCTUnwrap(text[start...].firstIndex(of: ")"))
                return text.replacingCharacters(in: start..<end, with: value)
            }
            let changed = try replaceMeasurement(after: "LENGTH_MEASURE_WITH_UNIT(LENGTH_MEASURE(", by: "9.3E-02")
            try Data(changed.utf8).write(to: path)
            let edited = try await service.importSTEP(path)
            XCTAssertEqual(edited.solids.first?.annotations.first?.toleranceMM, 0.093)
            let invalid = try replaceMeasurement(after: "POSITIVE_LENGTH_MEASURE(", by: "7.")
            try Data(invalid.utf8).write(to: path)
            let damaged = try await service.importSTEP(path)
            XCTAssertTrue(damaged.solids.first?.annotations.isEmpty == true)
            XCTAssertTrue(damaged.skipped.contains { $0.contains("PMI") })
        }
    }

    @MainActor func testIGESPreparedSolidsReadBackInMillimetersAndRejectDamagedInput() async throws {
        let service = geometry, history = makeHistory(geometry: service)
        let blank = try await service.box(width: 10, depth: 8, height: 2)
        let moved = try await service.transform(blank, by: .init(translation: SIMD3(100, 25, 3)))
        let a = try await addImportedBody(blank, name: "First", to: history, geometry: service).0
        let b = try await addImportedBody(moved, name: "Second", to: history, geometry: service).0
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.chooseExport(.step, iges: true)
        let request = try XCTUnwrap(document.exportRequest), selected = [a.bodyId, b.bodyId]
        let proof = try await document.prepareSTEPExport(request, bodyIDs: selected)
        let ready = job(request, selected: selected, proof: proof)
        XCTAssertEqual(ready.fileExtension, "iges")
        let output = try temporaryFolder().appendingPathComponent("Reviewed.igs")
        await (try XCTUnwrap(document.exportSelection(ready, to: output))).value
        XCTAssertNil(document.error)
        let result = try await service.importSTEP(output)
        XCTAssertEqual(result.solids.map(\.scale), [1, 1])
        XCTAssertEqual(result.solids.map(\.name), ["IGES solid 1", "IGES solid 2"])
        XCTAssertTrue(result.skipped.isEmpty)
        try Data(contentsOf: output).dropLast(81).write(to: output)
        do {
            _ = try await service.importSTEP(output)
            XCTFail("Expected a damaged IGES file to be rejected")
        } catch { }
    }

    @MainActor func testPreparedSTEPSelectionSavesVerifiedBodiesWithTheirOriginalNamesColorsAndPoses() async throws {
        let service = geometry, history = makeHistory(geometry: service)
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
        let request = try XCTUnwrap(document.exportRequest), selected = [first.bodyId, hidden.bodyId]
        XCTAssertEqual(request.scope.visibleBodies.map(\.id), [first.bodyId, excluded.bodyId])
        let folder = try temporaryFolder(), output = folder.appendingPathComponent("Reviewed.step")
        let original = Data("existing STEP".utf8)
        try original.write(to: output)

        let noProof = job(request, selected: selected)
        XCTAssertFalse(noProof.hasPreparedSTEP); XCTAssertNil(document.exportSelection(noProof, to: output))
        XCTAssertEqual(try Data(contentsOf: output), original)
        let proof = try await document.prepareSTEPExport(request, bodyIDs: selected)
        XCTAssertEqual(proof.occurrenceCount, 2); XCTAssertGreaterThan(proof.byteCount, 1_000)
        XCTAssertFalse(job(request, selected: [first.bodyId], proof: proof).hasPreparedSTEP)
        let archiveProof = try await document.prepareSTEPExport(request, bodyIDs: selected, asZIP: true)
        var archive = job(request, selected: selected, proof: archiveProof)
        XCTAssertFalse(archive.hasPreparedSTEP)
        archive.stepZIP = true
        XCTAssertTrue(archive.hasPreparedSTEP); XCTAssertEqual(archive.fileExtension, "zip")
        XCTAssertTrue(archive.fileName.hasSuffix("-STEP.zip"))
        let zip = folder.appendingPathComponent(archive.fileName)
        await (try XCTUnwrap(document.exportSelection(archive, to: zip))).value
        XCTAssertNil(document.error); XCTAssertTrue(try Data(contentsOf: zip).starts(with: [0x50, 0x4b, 3, 4]))
        document.exportRequest = nil
        let ready = job(request, selected: selected, proof: proof)
        XCTAssertTrue(ready.hasPreparedSTEP)
        let write = try XCTUnwrap(document.exportSelection(ready, to: output))
        await write.value
        XCTAssertNil(document.error); XCTAssertEqual(document.exportedName, output.path)
        XCTAssertEqual(try Data(contentsOf: output).count, proof.byteCount)
        let result = try await service.importSTEP(output)
        XCTAssertTrue(result.skipped.isEmpty); XCTAssertEqual(result.solids.map(\.name), [bodyName, bodyName])
        XCTAssertEqual(result.solids.map(\.rgba), [[1, 0, 0, 1], [0, 0, 1, 1]])
        XCTAssertEqual(result.solids.map(\.sourceUnit), ["mm", "mm"])
        let restored = try await service.decodeBRep(try XCTUnwrap(result.solids.last).payload)
        let properties = try await service.properties(of: restored)
        XCTAssertEqual(properties.volume, 160, accuracy: 1e-8)
        assertDistance(properties.minimum, SIMD3(92, 25, 3), accuracy: 1e-6)
        assertDistance(properties.maximum, SIMD3(100, 35, 5), accuracy: 1e-6)

        let saved = try Data(contentsOf: output)
        document.setBodyVisibility(true, for: [hidden.bodyId])
        XCTAssertNil(document.exportSelection(ready, to: output)); XCTAssertEqual(try Data(contentsOf: output), saved)
    }

    func testVerifiedSTEPUsesTheFileProductIdentityForACoincidentAndHundredBodySelection() async throws {
        let service = geometry, solid = try await service.box(width: 3, depth: 4, height: 5)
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
            XCTAssertEqual(result.importedVolume, 60, accuracy: 1e-8); XCTAssertEqual(result.solidCount, 1)
            XCTAssertEqual(result.proofMode, "native-properties")
        }
        let folder = try temporaryFolder(), url = folder.appendingPathComponent("Verified 100.step")
        try verified.bytes.write(to: url)
        let reopened = try await service.importSTEP(url)
        XCTAssertEqual(reopened.solids.count, 100); XCTAssertTrue(reopened.skipped.isEmpty)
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

    func testCanceledIGESVerificationNeverReportsChangedGeometry() async throws {
        let service = geometry, stock = try await service.box(width: 3, depth: 4, height: 5)
        var bodies: [GeometryService.ExchangeBody] = []
        for index in 0..<64 {
            let moved = try await service.transform(stock, by: .init(translation: SIMD3(Double(index) * 8, 0, 0)))
            bodies.append(.init(solid: moved, name: "Pad \(index)"))
        }
        let items = bodies, clock = ContinuousClock(), start = clock.now
        _ = try await service.verifiedIGES(items)
        let total = start.duration(to: clock.now)
        for step in 6..<20 {
            let attempt = Task { try await service.verifiedIGES(items) }
            try await Task.sleep(for: total * (Double(step) / 20))
            attempt.cancel()
            do { _ = try await attempt.value } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
    }

    func testSingleSTEPPreservesOccurrencesBeyondSetChunkAndRejectsOverflow() async throws {
        let service = geometry
        let stock = try await service.box(width: 1, depth: 1, height: 2)
        let bodies = (0...STEPSet.maximumBodiesPerFile).map { GeometryService.ExchangeBody(solid: stock, name: "Pad \($0)") }
        let file = try await service.verifiedSTEPExchange(bodies)
        XCTAssertEqual(file.occurrences.count, 257)
        XCTAssertEqual(GeometryService.maximumVerifiedSTEPExchangeBodies, 2048)
        do {
            _ = try await service.verifiedSTEPExchange(Array(repeating: bodies[0], count: 2049))
            XCTFail("The single-file limit was not enforced")
        } catch let error as GeometryFailure {
            XCTAssertTrue(error.localizedDescription.contains("2048"))
        }
    }

    @MainActor func testSTEPPackingKeepsComponentsTogetherAndSplitsOnlyOversizedGroups() async throws {
        let service = geometry, shape = try await service.box(width: 1, depth: 2, height: 3)
        let properties = try await service.properties(of: shape)
        func group(_ count: Int) -> [SceneDocument.ExportScope.Body] {
            let id = CADID()
            return (0..<count).map { _ in
                .init(id: CADID(), label: "Stock", assemblyPath: [], visible: true,
                      item: .init(solid: shape, name: "Stock"), properties: properties, componentID: id, componentName: "Stock")
            }
        }
        let limit = STEPSet.maximumBodiesPerFile
        let big = group(limit + 1), medium = group(180), small = group(76), mixed = big + medium + small
        let files = STEPSet(mixed).files
        XCTAssertEqual(files.map { $0.bodies.count }, [256, 256, 1])
        XCTAssertEqual(files[1].bodies.map(\.id), (medium + small).map(\.id))
        XCTAssertEqual(files.flatMap { $0.bodies.map(\.id) }.sorted(), mixed.map(\.id).sorted())
        XCTAssertEqual(files.map(\.name), ["Assembly-001.step", "Assembly-002.step", "Assembly-003.step"])
        XCTAssertEqual(STEPSet(group(1000)).files.map { $0.bodies.count }, [256, 256, 256, 232])
        if let output = ProcessInfo.processInfo.environment["MACCAD_STEP_SHOT"] { try await renderMonarchPanel(path: output) }
    }

    @MainActor private func renderMonarchPanel(path: String) async throws {
        let name = "204 Monarch Toolroom Lathe.maccad", copy = try temporaryFolder().appendingPathComponent(name)
        try FileManager.default.copyItem(at: fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples").appendingPathComponent(name), to: copy)
        let document = try await openDocument(at: copy)
        defer { document.cancelOperations() }
        document.chooseExport(.step)
        let request = try XCTUnwrap(document.exportRequest)
        let panel = ExportOptionsView(request: request, inspect: { try await document.inspectExportShells(request, bodyIDs: $0) },
            verifySTEP: { try await document.prepareSTEPExport(request, bodyIDs: $0, asZIP: $1, preserveAssembly: $2) }, chooseFile: { _ in }, cancel: {})
        try await captureHiddenPanel(panel, delay: .milliseconds(300), toPath: path)
    }

    private func job(_ request: SceneDocument.ExportRequest, selected: [CADID],
                     proof: SceneDocument.STEPPreparation? = nil) -> SceneDocument.ExchangeSaveJob {
        .init(request: request, bodyIDs: selected, stlMode: .perBody, review: nil, acknowledged: false, stepPreparation: proof)
    }
}

extension VerifiedSTEPExchangeTests {
    @MainActor func testAP242TreePreservesCoincidentNamesRepeatedBranchesAndLooseBodies() async throws {
        let service = geometry
        let a = try await service.box(width:10,depth:8,height:2)
        let b = try await service.transform(a,by:.init(rotation:[0,0,.pi/2],translation:[75,0,0]))
        let root = GeometryService.STEPGroup(key:"0",name:"Étage d'essai")
        let one = GeometryService.STEPGroup(key:"1",name:"Clamp")
        let two = GeometryService.STEPGroup(key:"2",name:"Clamp")
        let parts: [GeometryService.ExchangeBody] = [
            .init(solid:a,name:"Shoe Ø8",rgba:[1,0,0,1],groups:[root,one]),
            .init(solid:b,name:"Shoe Ø8",rgba:[0,0,1,1],groups:[root,two]),
            .init(solid:a,name:"Pin",groups:[root,one]),
            .init(solid:a,name:"Loose")]
        let file = try temporaryFolder().appendingPathComponent("Tree.step")
        try await service.writeVerifiedSTEPExchange(parts,to:file)
        let read = try await service.importSTEP(file)
        XCTAssertTrue(read.skipped.isEmpty)
        XCTAssertEqual(read.solids.count,4)
        let shoes = read.solids.filter { $0.name == "Shoe Ø8" }
        XCTAssertEqual(shoes.count,2)
        XCTAssertEqual(shoes.map(\.instanceNames),Array(repeating:[root.name,"Clamp","Shoe Ø8"],count:2))
        XCTAssertEqual(Set(shoes.map { Array($0.instancePath.prefix(2)) }).count,2)
        let pin = try XCTUnwrap(read.solids.first { $0.name == "Pin" })
        XCTAssertEqual(pin.instanceNames,[root.name,"Clamp","Pin"])
        XCTAssertEqual(Set(shoes.compactMap(\.rgba)),Set([[1.0,0,0,1],[0.0,0,1,1]]))
        let bad = GeometryService.ExchangeBody(solid:a,name:"Other",groups:[one])
        do {
            _ = try await service.verifiedSTEPExchange([parts[0],bad])
            XCTFail("Conflicting assembly parents")
        } catch { XCTAssertTrue(error.localizedDescription.contains("conflicting"),error.localizedDescription) }
    }
}
