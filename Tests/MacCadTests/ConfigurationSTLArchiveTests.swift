import Foundation
import PDFKit
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence

final class ConfigurationSTLArchiveTests: XCTestCase {
    @MainActor func testConfigurationDrawingsBindFamilyFieldsAndRebuildPartsListsAtomically() async throws {
        let source = repoRoot.appendingPathComponent("Examples/02 Counterbored Mounting Plate.maccad")
        let history = makeHistory()
        try await history.reopen(NativePackage.open(source))
        let (_, extra) = try await makeStock(in: history, size: .init(8, 6), origin: .init(150, 75), thickness: 4)
        let hidden = try bodyFor(extra.id, in: history)
        XCTAssertTrue(try history.setBodyVisibility(false, for: [hidden.id]))
        try await edit(history) { package in
            let parent = try package.manifest.captureConfiguration(name: "Metric")
            let child = try package.manifest.captureConfiguration(name: "Imperial")
            let id = try XCTUnwrap(package.manifest.parameterIdentity(named: "bore_diameter"))
            try package.manifest.editConfiguration(parent.id, name: parent.name, overriding: [:],
                family: .init(partNumber: "M-52", properties: ["title": "Mounting base", "material": "steel"]))
            try package.manifest.editConfiguration(child.id, name: child.name, overriding: [id: .init("0.25", unit: .inch)],
                family: .init(parentID: parent.id, partNumber: "I-25", properties: ["title": "Inch variant"]))
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        let original = document.part.package.manifest
        document.beginProductConfigurations()
        document.compareProductConfigurations(document.productConfigurations.map(\.id))
        try await waitUntil(iterations: 1000) { !document.isWorking }
        let rows = try XCTUnwrap(document.productConfigurationComparison)
        let output = try temporaryFolder().appendingPathComponent("Drawings.zip")
        await (try XCTUnwrap(document.exportConfigurationDrawings(to: output, comparisonID: rows.id))).value
        XCTAssertNil(document.error)
        XCTAssertEqual(document.part.package.manifest, original)
        let data = try unzip(["-p", output.path, "manifest.json"])
        let index = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let variants = try XCTUnwrap(index["configurations"] as? [[String: Any]])
        XCTAssertEqual(variants.compactMap { $0["number"] as? String }, ["M-52", "I-25"])
        XCTAssertEqual(variants.compactMap { $0["title"] as? String }, ["Mounting base", "Inch variant"])
        var volumes: [Double] = []
        for (row, entry) in zip(rows.rows, variants) {
            XCTAssertEqual((entry["properties"] as? [String: String])?["material"], "steel")
            XCTAssertEqual(entry["hiddenQuantity"] as? Int, 1)
            let file = try XCTUnwrap(entry["drawing"] as? String)
            let pdf = try XCTUnwrap(PDFDocument(data: unzip(["-p", output.path, file])))
            XCTAssertEqual(pdf.pageCount, entry["pages"] as? Int)
            XCTAssertGreaterThanOrEqual(pdf.pageCount, 2)
            let bom = try XCTUnwrap(entry["bom"] as? String)
            let result = try XCTUnwrap(row.result)
            XCTAssertEqual(try unzip(["-p", output.path, bom]), try PartsListCSV.data(for: PartsList.build(from: result)))
            volumes.append(PartsList.build(from: result).totalVolumeMM3)
        }
        XCTAssertGreaterThan(try XCTUnwrap(volumes.first), try XCTUnwrap(volumes.last))
        let published = try Data(contentsOf: output)
        do {
            try await ConfigurationDrawingArchive.write(rows, to: output, replacingExisting: true) { _, layout in
                if layout.number == "I-25" { throw CancellationError() }
                return (Data("first".utf8), 1)
            }
            XCTFail("Published a partial set")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: output), published)
        XCTAssertNil(document.exportConfigurationDrawings(to: output, comparisonID: UUID(), replacingExisting: true))
    }

    @MainActor func testNativeConfigurationArchiveExportsVerifiedSTLsInWorldPositions() async throws {
        let source = repoRoot
            .appendingPathComponent("Examples/02 Counterbored Mounting Plate.maccad")
        let history = makeHistory()
        try await history.reopen(NativePackage.open(source))
        let (_, extra) = try await makeStock(in: history, size: Point2(8, 6), origin: Point2(150, 75), thickness: 4)
        let hidden = try bodyFor(extra.id, in: history)
        XCTAssertTrue(try history.setBodyVisibility(false, for: [hidden.id]))
        try await edit(history) { package in
            _ = try package.manifest.captureConfiguration(name: "Plate/Variant")
            let variant = try package.manifest.captureConfiguration(name: "Plate:Variant")
            let id = try XCTUnwrap(package.manifest.parameterIdentity(named: "bore_diameter"))
            try package.manifest.editConfiguration(variant.id, name: variant.name, overriding: [id: .init("0.25", unit: .inch)])
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: geometry)
        defer { document.cancelOperations() }
        let live = document.part
        document.beginProductConfigurations()
        document.compareProductConfigurations(document.productConfigurations.map(\.id))
        try await waitUntil(iterations: 1000) { !document.isWorking }
        let compared = try XCTUnwrap(document.productConfigurationComparison)
        XCTAssertTrue(compared.canExportSTLArchive)
        let output = try temporaryFolder().appendingPathComponent("Plate Variants.zip")
        await (try XCTUnwrap(document.exportConfigurationSTLArchive(to: output))).value
        XCTAssertNil(document.error); XCTAssertEqual(document.part.evaluationID, live.evaluationID)
        XCTAssertEqual(document.part.package.manifest, live.package.manifest)
        XCTAssertEqual(document.productConfigurationComparison?.id, compared.id)

        _ = try unzip(["-t", output.path])
        let files = try String(decoding: unzip(["-Z1", output.path]), as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(files.count, 5); XCTAssertEqual(Set(files).count, 5)
        XCTAssertTrue(files.contains("v01-Plate-Variant--p01-Mounting-Plate.stl"))
        XCTAssertTrue(files.contains("v02-Plate-Variant--p01-Mounting-Plate.stl"))
        let manifest = try JSONDecoder().decode(Archive.self, from: unzip(["-p", output.path, "manifest.json"]))
        XCTAssertEqual(manifest.units, "mm"); XCTAssertEqual(manifest.documentId, live.package.manifest.documentId)
        XCTAssertEqual(manifest.revision, live.package.manifest.revision)
        XCTAssertEqual(manifest.configurations.map(\.configurationId), compared.rows.map(\.id))
        XCTAssertEqual(manifest.configurations.map(\.name), ["Plate/Variant", "Plate:Variant"])
        for (variant, row) in zip(manifest.configurations, compared.rows) {
            XCTAssertEqual(variant.parts.count, row.bodies.count)
            XCTAssertTrue(variant.parts.contains { $0.bodyId == hidden.id }, "Hidden solids are included.")
            for (part, proof) in zip(variant.parts, row.bodies) {
                XCTAssertEqual(part.bodyId, proof.id); XCTAssertEqual(part.volumeMm3, proof.volume, accuracy: 1e-9)
                XCTAssertEqual(part.boundsMm.minimum, [proof.minimum.x, proof.minimum.y, proof.minimum.z])
                XCTAssertEqual(part.boundsMm.maximum, [proof.maximum.x, proof.maximum.y, proof.maximum.z])
                let stl = try unzip(["-p", output.path, part.filename]), stats = try inspectSTL(stl)
                XCTAssertEqual(stats.count, part.stlTriangleCount)
                XCTAssertEqual(stats.minimum, part.stlBoundsMm.minimum)
                XCTAssertEqual(stats.maximum, part.stlBoundsMm.maximum)
                XCTAssertEqual(part.stlVolumeMm3 / part.volumeMm3, 1, accuracy: 0.02)
            }
            let expectedDiameter = row.id == compared.rows[0].id ? 5.2 : 6.35
            let parameters = try XCTUnwrap(variant.parameters.first { $0.name == "bore_diameter" })
            XCTAssertEqual(parameters.value, expectedDiameter, accuracy: 1e-9)
        }
        let published = try Data(contentsOf: output)
        document.compareProductConfigurations(document.productConfigurations.map(\.id))
        try await waitUntil(iterations: 1000) { !document.isWorking }
        XCTAssertNotEqual(document.productConfigurationComparison?.id, compared.id)
        XCTAssertNil(document.exportConfigurationSTLArchive(to: output, comparisonID: compared.id, replacingExisting: true))
        XCTAssertEqual(try Data(contentsOf: output), published)
        document.cancelProductConfigurations()
        XCTAssertNil(document.exportConfigurationSTLArchive(to: output))
    }

    @MainActor func testArchiveRejectsFloat32ExtentDriftAndRetainsTheExistingDestination() async throws {
        let history = makeHistory(), width = 1 + 3.0 / 1024
        let (stock, _) = try await makeStock(in: history, size: Point2(width, 6), thickness: 4)
        try await setParameters([.init(name: "travel_x", kind: .length, formula: .init("0 mm", unit: .mm))], in: history)
        let placement = RigidTransform(rotation: .zero, translation: .zero)
        _ = try await add(.transform(placement), inputs: [.target(stock.version)],
                          expressions: [.init(field: .translation(0), formula: .init("travel_x", unit: .mm))], to: history)
        try await edit(history) { package in
            _ = try package.manifest.captureConfiguration(name: "Near")
            let far = try package.manifest.captureConfiguration(name: "Far")
            let id = try XCTUnwrap(package.manifest.parameterIdentity(named: "travel_x"))
            try package.manifest.editConfiguration(far.id, name: "Far", overriding: [id: .init("99900 mm", unit: .mm)])
        }
        let comparison = try await history.compareConfigurations(history.current.package.manifest.configurations.map(\.id))
        XCTAssertTrue(comparison.canExportSTLArchive)
        let far = try XCTUnwrap(comparison.rows.last?.result?.assembledBodies.first), folder = try temporaryFolder()
        let ordinary = folder.appendingPathComponent("Ordinary.stl")
        try await geometry.writeSTL([.init(solid: far.scene.solid, name: "Far")], to: ordinary)
        let rounded = try inspectSTL(Data(contentsOf: ordinary))
        XCTAssertEqual(rounded.count, 12)
        XCTAssertEqual(far.scene.properties.maximum.x - rounded.maximum[0], 3.0 / 1024, accuracy: 1e-7)
        let output = folder.appendingPathComponent("Variants.zip"), sentinel = Data("Existing archive".utf8)
        try sentinel.write(to: output)
        let initialNames = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        do {
            try await ConfigurationSTLArchive.write(comparison, to: output, using: geometry)
            XCTFail("A valid triangle mesh can still exceed the fabrication coordinate tolerance.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("Far"), error.localizedDescription)
            XCTAssertTrue(error.localizedDescription.contains("world position and dimensions"), error.localizedDescription)
        }
        XCTAssertEqual(try Data(contentsOf: output), sentinel)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), initialNames)

        let nearID = try XCTUnwrap(comparison.rows.first?.id)
        let near = try await history.compareConfigurations([nearID])
        do {
            try await ConfigurationSTLArchive.write(near, to: output, using: geometry, beforeReplacement: { throw CancellationError() })
            XCTFail("Cancel before publication must leave the destination intact.")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: output), sentinel)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), initialNames)
        try await ConfigurationSTLArchive.write(near, to: output, using: geometry)
        _ = try unzip(["-t", output.path])
    }

    func testVerifiedSTLAcceptsAnInwardCavityShell() async throws {
        let service = geometry, stock = try await service.box(width: 10, depth: 6, height: 4)
        let cavity = try await service.box(width: 2, depth: 2, height: 2)
        let tool = try await service.transform(cavity, by: .init(rotation: .zero, translation: SIMD3(4, 2, 1)))
        let shelled = try await service.cut(stock, with: [tool])
        let result = try await service.verifiedSTL(for: .init(version: BodyVersion(CADID(), CADID()), scene: try await service.scene(for: shelled)))
        XCTAssertEqual(result.triangleCount, 24); XCTAssertEqual(result.volume, 232, accuracy: 1e-7)
        XCTAssertEqual(try inspectSTL(result.bytes).maximum, [10, 6, 4])
    }

    func testStoredZIPBudgetsHeadersAndRefusesConflictingPaths() throws {
        let folder = try temporaryFolder(), output = folder.appendingPathComponent("Exact.zip")
        let data = Data([1, 4, 9]), path = "parts/one.stl"
        let exactSize = 22 + 30 + 46 + 2 * path.utf8.count + data.count
        let archive = try StoredZIPWriter(url: output, maximumBytes: exactSize)
        try archive.append(path: path, data: data)
        try archive.finish()
        XCTAssertEqual(try Data(contentsOf: output).count, exactSize)
        let plain = folder.appendingPathComponent("Plain.stl")
        try data.write(to: plain)
        let modes = try [output, plain].map {
            try XCTUnwrap(FileManager.default.attributesOfItem(atPath: $0.path)[.posixPermissions] as? NSNumber)
        }
        XCTAssertEqual(modes[0], modes[1])
        XCTAssertEqual(try unzip(["-p", output.path, path]), data)
        XCTAssertThrowsError(try StoredZIPWriter(url: output, maximumBytes: exactSize))
        let short = try StoredZIPWriter(url: folder.appendingPathComponent("Short.zip"), maximumBytes: exactSize - 1)
        XCTAssertThrowsError(try short.append(path: path, data: data))
        let conflict = try StoredZIPWriter(url: folder.appendingPathComponent("Conflict.zip"), maximumBytes: 4096)
        try conflict.append(path: path, data: data)
        XCTAssertThrowsError(try conflict.append(path: "PaRTS", data: data))
        let traversal = try StoredZIPWriter(url: folder.appendingPathComponent("Traversal.zip"), maximumBytes: 4096)
        XCTAssertThrowsError(try traversal.append(path: "../escape.stl", data: data))
    }

    private func unzip(_ arguments: [String]) throws -> Data {
        let pipe = Pipe(), process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = arguments
        process.standardOutput = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, String(decoding: output, as: UTF8.self))
        return output
    }

    private func inspectSTL(_ data: Data) throws -> (count: Int, minimum: [Double], maximum: [Double]) {
        try data.withUnsafeBytes { bytes in
            guard bytes.count >= 84 else { throw SketchError.invalid("Missing STL header.") }
            let count = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: 80, as: UInt32.self)))
            guard count > 0, bytes.count == 84 + 50 * count else { throw SketchError.invalid("The STL facet count does not match its byte length.") }
            var minimum = [Double](repeating: .infinity, count: 3), maximum = [Double](repeating: -.infinity, count: 3)
            for triangle in 0..<count {
                for vertex in 0..<3 {
                    for axis in 0..<3 {
                        let offset = 84 + 50 * triangle + 12 + 12 * vertex + 4 * axis
                        let bits = UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
                        let position = Double(Float(bitPattern: bits))
                        XCTAssertTrue(position.isFinite)
                        minimum[axis] = min(minimum[axis], position)
                        maximum[axis] = max(maximum[axis], position)
                    }
                }
            }
            return (count, minimum, maximum)
        }
    }

    private struct Archive: Decodable {
        let units: String
        let documentId: CADID
        let revision: UInt64
        let configurations: [Variant]

        struct Variant: Decodable {
            let configurationId: CADID
            let name: String
            let parameters: [Parameter]
            let parts: [Part]
        }

        struct Parameter: Decodable { let name: String; let value: Double }
        struct Bounds: Decodable { let minimum: [Double]; let maximum: [Double] }
        struct Part: Decodable {
            let bodyId: CADID
            let filename: String
            let volumeMm3: Double
            let boundsMm: Bounds
            let stlTriangleCount: Int
            let stlVolumeMm3: Double
            let stlBoundsMm: Bounds
        }
    }
}
