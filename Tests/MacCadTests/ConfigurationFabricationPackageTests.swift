import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence

final class ConfigurationFabricationPackageTests: XCTestCase {
    @MainActor func testNativeFabricationZIPContainsOneEditableVerifiedVariant() async throws {
        let service = geometry
        let (history, plateID, importedID, payloadPath) = try await makeFabricationFixture(using: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let live = document.part
        document.beginProductConfigurations()
        let configurations = document.productConfigurations
        let variant = try XCTUnwrap(configurations.first { $0.name == "Quarter Inch" })
        document.compareProductConfigurations(configurations.map(\.id))
        try await waitUntil(iterations: 1000) { !document.isWorking }
        let comparison = try XCTUnwrap(document.productConfigurationComparison, document.error ?? "")
        let row = try XCTUnwrap(comparison.rows.first { $0.id == variant.id })
        XCTAssertEqual(Set(row.bodies.map(\.id)), [plateID, importedID])
        let folder = try temporaryFolder()
        let archive = folder.appendingPathComponent("Quarter Inch Fabrication.zip")
        XCTAssertNil(document.exportConfigurationFabricationPackage(to: archive))
        document.previewProductConfiguration(variant.id)
        document.selectConfigurationFabricationDrawingBody(plateID)
        XCTAssertTrue(document.canExportConfigurationFabricationPackage, document.error ?? "")
        let selection = try XCTUnwrap(document.configurationFabricationSelection)
        await (try XCTUnwrap(document.exportConfigurationFabricationPackage(to: archive, selection: selection))).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.evaluationID, live.evaluationID)
        XCTAssertEqual(document.part.package.manifest, live.package.manifest)
        XCTAssertEqual(document.productConfigurationComparison?.id, comparison.id)

        _ = try unzip(["-t", archive.path])
        let list = try String(decoding: unzip(["-Z1", archive.path]), as: UTF8.self)
            .split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(Set(list).count, list.count)
        XCTAssertEqual(Set(list.filter { !$0.hasPrefix("stl/") }), [
            "manifest.json", "model.step", "drawing.svg", "parts-list.csv",
            "project.maccad/manifest.json", "project.maccad/\(payloadPath)"
        ])
        let stls = list.filter { $0.hasPrefix("stl/") }
        XCTAssertEqual(stls.count, 2)
        let proof = try JSONDecoder().decode(ArchiveProof.self, from: unzip(["-p", archive.path, "manifest.json"]))
        XCTAssertEqual(proof.units, "mm")
        XCTAssertEqual(proof.documentId, live.package.manifest.documentId)
        XCTAssertEqual(proof.configuration.id, variant.id)
        XCTAssertEqual(proof.drawing.bodyId, plateID)
        XCTAssertEqual(proof.parts.map(\.bodyId), row.bodies.map(\.id))
        XCTAssertEqual(Set(proof.parts.map(\.filename)), Set(stls))
        let selectedPlate = try XCTUnwrap(row.bodies.first { $0.id == plateID })
        XCTAssertGreaterThan(selectedPlate.minimum.z, 5, "The fixture must exercise assembly placement.")
        let midplane = (selectedPlate.minimum.z + selectedPlate.maximum.z) / 2
        XCTAssertEqual(proof.drawing.sectionHeightMm, midplane, accuracy: 1e-7)
        for path in stls {
            let bytes = try unzip(["-p", archive.path, path])
            XCTAssertGreaterThanOrEqual(bytes.count, 84)
            guard bytes.count >= 84 else { continue }
            let triangleCount = bytes.withUnsafeBytes {
                UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: 80, as: UInt32.self))
            }
            XCTAssertGreaterThan(triangleCount, 0)
            XCTAssertEqual(bytes.count, 84 + 50 * Int(triangleCount))
        }

        _ = try unzip(["-q", archive.path, "-d", folder.path])
        let project = folder.appendingPathComponent("project.maccad", isDirectory: true)
        let reopened = try await history.prepareOpen(NativePackage.open(project))
        XCTAssertEqual(reopened.package.manifest.features.map(\.id), live.package.manifest.features.map(\.id))
        XCTAssertEqual(reopened.package.manifest.assemblyJoints, live.package.manifest.assemblyJoints)
        XCTAssertEqual(reopened.package.geometry[payloadPath], live.package.geometry[payloadPath])
        let selectedParameters = try reopened.package.manifest.parameterValues()
        XCTAssertEqual(try XCTUnwrap(selectedParameters["bore_diameter"]?.value), 6.35, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(live.package.manifest.parameterValues()["bore_diameter"]?.value), 5.2, accuracy: 1e-9)
        for expected in row.bodies {
            let native = try XCTUnwrap(reopened.assembledBodies.first { $0.id == expected.id })
            XCTAssertEqual(native.scene.properties.volume, expected.volume, accuracy: 1e-7)
            assertBounds(native.scene.properties, minimum: expected.minimum, maximum: expected.maximum)
        }
        let edited = makeHistory(geometry: service)
        edited.open(reopened)
        try await edit(edited) { package in
            var parameters = try XCTUnwrap(package.manifest.parameters)
            let bore = try XCTUnwrap(parameters.firstIndex { $0.name == "bore_diameter" })
            parameters[bore] = .init(name: parameters[bore].name, kind: parameters[bore].kind, formula: try .init("7 mm", unit: .mm))
            package.manifest.setParameters(parameters)
        }
        let editedPlate = try XCTUnwrap(edited.current.assembledBodies.first { $0.id == plateID })
        let exportedPlate = try XCTUnwrap(row.bodies.first { $0.id == plateID })
        XCTAssertLessThan(editedPlate.scene.properties.volume, exportedPlate.volume)

        let reimport = try await service.importSTEP(folder.appendingPathComponent("model.step"))
        XCTAssertEqual(reimport.skipped, [])
        XCTAssertEqual(reimport.solids.count, 2)
        for (part, expected) in zip(proof.parts, row.bodies) {
            let imported = try XCTUnwrap(reimport.solids.first { $0.name == part.stepName })
            let solid = try await service.decodeBRep(imported.payload, requiringSingleSolid: true)
            let actual = try await service.properties(of: solid)
            XCTAssertEqual(actual.volume, expected.volume, accuracy: 1e-5)
            assertBounds(actual, minimum: expected.minimum, maximum: expected.maximum)
        }
        let drawing = try XMLDocument(contentsOf: folder.appendingPathComponent("drawing.svg"))
        let labels = try drawing.nodes(forXPath: "//*[local-name()='text']").compactMap(\.stringValue).joined(separator: "\n")
        let drawingAttachment = XCTAttachment(data: try Data(contentsOf: folder.appendingPathComponent("drawing.svg")),
                                              uniformTypeIdentifier: "public.svg-image")
        drawingAttachment.name = "Fabrication drawing for the positioned Quarter Inch variant"
        drawingAttachment.lifetime = .keepAlways
        add(drawingAttachment)
        XCTAssertTrue(labels.contains("Section plane"), labels)
        XCTAssertTrue(labels.contains("Mounting Plate"), labels)
        XCTAssertTrue(labels.contains("6.35"), "The drawing should call out the selected bore diameter.\n\(labels)")
        XCTAssertTrue(labels.contains("Counterbore Ø10 mm") && labels.contains("3 mm deep"), labels)
        let csv = try String(contentsOf: folder.appendingPathComponent("parts-list.csv"), encoding: .utf8)
        XCTAssertTrue(csv.contains(plateID.description))
        XCTAssertTrue(csv.contains(importedID.description))
        XCTAssertTrue(csv.contains("\"'=Spare, \"\"pin\"\"\""), "Spreadsheet formulas are neutralized and commas and quotes are escaped.")

        let published = try Data(contentsOf: archive)
        document.selectConfigurationFabricationDrawingBody(importedID)
        XCTAssertNil(document.exportConfigurationFabricationPackage(to: archive, selection: selection, replacingExisting: true))
        document.compareProductConfigurations(configurations.map(\.id))
        try await waitUntil(iterations: 1000) { !document.isWorking }
        XCTAssertNotEqual(document.productConfigurationComparison?.id, comparison.id)
        XCTAssertNil(document.exportConfigurationFabricationPackage(to: archive, selection: selection, replacingExisting: true))
        XCTAssertEqual(try Data(contentsOf: archive), published)
    }

    @MainActor func testFabricationPackageCancelAndInvalidDrawingPreserveDestination() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 4, geometry: service)
        try await setParameters([.init(name: "stock_thickness", kind: .length, formula: .init("4 mm", unit: .mm))], in: history)
        try await edit(history) { _ = try $0.manifest.captureConfiguration(name: "Original") }
        let configuration = try XCTUnwrap(history.current.package.manifest.configurations.first)
        let comparison = try await history.compareConfigurations([configuration.id])
        let folder = try temporaryFolder()
        let destination = folder.appendingPathComponent("Fabrication.zip")
        let oldData = Data("Existing archive".utf8)
        try oldData.write(to: destination)
        let validSVG = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"20\" viewBox=\"0 0 20 20\"><path d=\"M0 0L20 20\"/></svg>".utf8)
        do {
            try await ConfigurationFabricationPackage.write(comparison, configurationID: configuration.id, drawingBodyID: stock.id,
                to: destination, using: service, beforeReplacement: { throw CancellationError() }) { _, _ in
                    .init(svg: validSVG, sectionHeightMm: 2, warnings: [])
                }
            XCTFail("The publication checkpoint must honor cancellation.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: destination), oldData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Fabrication.zip"])

        do {
            try await ConfigurationFabricationPackage.write(comparison, configurationID: configuration.id, drawingBodyID: stock.id,
                to: destination, using: service) { _, _ in
                    .init(svg: Data("invalid drawing".utf8), sectionHeightMm: 2, warnings: [])
                }
            XCTFail("An invalid drawing must prevent publication.")
        } catch {
            XCTAssertTrue(error.localizedDescription.localizedCaseInsensitiveContains("drawing"), error.localizedDescription)
        }
        XCTAssertEqual(try Data(contentsOf: destination), oldData)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["Fabrication.zip"])
    }

    func testVerifiedSTEPKeepsCoincidentOccurrencesAndEnforcesStreamLimit() async throws {
        let service = geometry
        let stock = try await service.box(width: 12, depth: 9, height: 5)
        let bore = try await service.extrude(try .circle(center: Point2(4, 3), radius: 1.5, positioned: true),
                                             frame: SketchFrame(.xy), distance: 5)
        let drilled = try await service.cut(stock, with: [XCTUnwrap(bore.first?.solid)])
        let body = try await service.transform(drilled, by: .init(rotation: SIMD3(0.1, 0.2, 0.3), translation: SIMD3(27, 11, 19)))
        let occurrences: [GeometryService.ExchangeBody] = [
            .init(solid: body, name: "Plate One"),
            .init(solid: body, name: "Plate Two")
        ]
        let verified = try await service.verifiedSTEP(occurrences, maximumByteCount: 1024 * 1024)
        XCTAssertEqual(verified.occurrences.count, 2)
        for occurrence in verified.occurrences {
            XCTAssertEqual(occurrence.solidCount, 1)
            XCTAssertEqual(occurrence.sourceVolume, occurrence.importedVolume, accuracy: 1e-6)
            XCTAssertEqual(occurrence.sourceArea, occurrence.importedArea, accuracy: 1e-5)
            XCTAssertFalse(occurrence.proofMode.isEmpty)
        }
        let file = try temporaryFolder().appendingPathComponent("Coincident.step")
        try verified.bytes.write(to: file)
        let imported = try await service.importSTEP(file)
        XCTAssertEqual(Set(imported.solids.map(\.name)), ["Plate One", "Plate Two"])
        XCTAssertEqual(imported.solids.count, 2)
        let constrained = 1000
        XCTAssertGreaterThan(verified.bytes.count, constrained)
        do {
            _ = try await service.verifiedSTEP(occurrences, maximumByteCount: constrained)
            XCTFail("The writer must enforce the STEP byte limit before publishing.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("byte limit"), error.localizedDescription)
        }
    }

    @MainActor private func makeFabricationFixture(using service: GeometryService) async throws -> (PartHistory, CADID, CADID, String) {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/02 Counterbored Mounting Plate.maccad")
        let history = makeHistory(geometry: service)
        history.open(try await history.prepareOpen(NativePackage.open(source)))
        let plate = try firstBody(in: history)
        let pin = try await service.box(width: 8, depth: 6, height: 4)
        let (imported, _) = try await addImportedBody(pin, name: "=Spare, \"pin\"", to: history, geometry: service)
        let placement = RigidTransform(rotation: SIMD3(0, 0, .pi / 6), translation: SIMD3(150, 75, 9))
        let transform = try await add(.transform(placement), inputs: [.target(imported)], to: history)
        XCTAssertTrue(try history.setBodyVisibility(false, for: [imported.bodyId]))
        let positionedPin = try bodyFor(transform.id, in: history)
        let parentFace = try await positionedPin.planarFace(normal: SIMD3(0, 0, 1), geometry: service)
        let childFace = try await plate.planarFace(normal: SIMD3(0, 0, -1), geometry: service)
        let parent = try await AssemblyJoint.Anchor(bodyID: positionedPin.id, faceKey: parentFace)
            .capturingClocking(for: positionedPin, using: service)
        let child = try await AssemblyJoint.Anchor(bodyID: plate.id, faceKey: childFace)
            .capturingClocking(for: plate, using: service)
        let joint = try AssemblyJoint(name: "Plate position", kind: .slider, parent: parent, child: child, maximum: 10)
        try history.commit(await history.prepareAssemblyJoints([joint.withPosition(7)]))
        try await edit(history) { package in
            _ = try package.manifest.captureConfiguration(name: "Standard")
            let variant = try package.manifest.captureConfiguration(name: "Quarter Inch")
            let bore = try XCTUnwrap(package.manifest.parameterIdentity(named: "bore_diameter"))
            try package.manifest.editConfiguration(variant.id, name: variant.name, overriding: [bore: .init("0.25", unit: .inch)])
        }
        let payloadPath = try XCTUnwrap(history.current.package.manifest.payloads.first { $0.purpose == .importedBRep }?.path)
        return (history, plate.id, imported.bodyId, payloadPath)
    }

    private func assertBounds(_ properties: SolidProperties, minimum: SIMD3<Double>, maximum: SIMD3<Double>,
                              file: StaticString = #filePath, line: UInt = #line) {
        for axis in 0..<3 {
            XCTAssertEqual(properties.minimum[axis], minimum[axis], accuracy: 2e-6, file: file, line: line)
            XCTAssertEqual(properties.maximum[axis], maximum[axis], accuracy: 2e-6, file: file, line: line)
        }
    }

    private func unzip(_ arguments: [String]) throws -> Data {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
        return output
    }

    private struct ArchiveProof: Decodable {
        let units: String
        let documentId: CADID
        let configuration: Configuration
        let drawing: Drawing
        let parts: [Part]

        struct Configuration: Decodable { let id: CADID }
        struct Drawing: Decodable { let bodyId: CADID; let sectionHeightMm: Double }
        struct Part: Decodable { let bodyId: CADID; let filename: String; let stepName: String }
    }
}
