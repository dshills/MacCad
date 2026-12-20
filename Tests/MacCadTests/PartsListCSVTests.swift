import AppKit
import Foundation
@testable import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad

final class PartsListCSVTests: XCTestCase {
    @MainActor func testNestedPartsUseOneNumberingForMCPAndCSVAndFollowUndo() async throws {
        let (history, _, _) = try await makeStockHistory(thickness: 8)
        let (create, part) = try await history.prepareCreateComponent(name: "Slide")
        try history.commit(create)
        let (parent, assembly) = try await history.prepareCreateComponent(name: "Column")
        try history.commit(parent)
        var sketch = try Feature.rectSketch(Point2(0,0), Point2(10,10))
        sketch.componentID = part
        var solid = Feature.extrude(sketch.id, distance: 3)
        solid.componentID = part
        try await append([sketch, solid], to: history)
        let flat = PartsList.build(from: history.current)
        try history.commit(await history.prepareComponentHierarchy(part, parentID: assembly, mode: .rigid))
        let list = PartsList.build(from: history.current)
        XCTAssertEqual(list.totalVolumeMM3, flat.totalVolumeMM3)
        XCTAssertEqual(list.rows.map(\.item), [1, 2])
        XCTAssertEqual(list.rows.map(\.assemblyItem), ["1", "2.1.1"])
        XCTAssertEqual(list.rows.last?.assemblyPath, ["Column", "Slide"])
        XCTAssertEqual(list.rows.last?.componentID, part)
        let api = MacCadMCP(application: Application())
        let rows = try XCTUnwrap(api.partsListSummary(list)["rows"] as? [MacCadMCP.Object])
        XCTAssertEqual(rows.last?["assemblyItem"] as? String, "2.1.1")
        let csv = String(decoding: try PartsListCSV.data(for: list), as: UTF8.self)
        XCTAssertTrue(csv.contains("assembly_item,assembly_path,component_id"))
        XCTAssertTrue(csv.contains("2.1.1") && csv.contains("Column / Slide"))
        history.undo()
        XCTAssertEqual(try PartsListCSV.data(for: PartsList.build(from: history.current)), try PartsListCSV.data(for: flat))
    }


    func testExportsLargeAssemblyWithDistinctPartsAndMasses() throws {
        let count = GeometryService.maximumAssemblyBodyCount
        let rows = (1...count).map { index -> PartsList.Row in
            let id = CADID()
            return .init(design: BodyVersion(id, CADID()), item: index, assemblyItem: nil, assemblyPath: [],
                         componentID: nil, name: "Bearing cartridge \(index)", hiddenQuantity: 0,
                         unitVolumeMM3: 1234.56789, solidCount: 1, memberIDs: [id], densityKgM3: 7800,
                         unitMassKg: 0.009629629542, totalMassKg: 0.009629629542, missingDensityCount: 0,
                         hasMixedDensities: false)
        }
        let list = PartsList(documentID: CADID(), revision: 1, evaluationID: UUID(), rows: rows, totalQuantity: count,
                             hiddenQuantity: 0, totalVolumeMM3: 1234.56789 * Double(count),
                             totalMassKg: 0.009629629542 * Double(count), hasDensities: true,
                             missingDensityCount: 0, incompleteReasons: [])
        let csv = String(decoding: try PartsListCSV.data(for: list), as: UTF8.self)
        let lines = csv.components(separatedBy: "\r\n")
        XCTAssertEqual(lines.count, count + 2); XCTAssertTrue(csv.contains("Bearing cartridge \(count)"))
    }

    @MainActor func testPartsListOpensOneNativePanelWithoutEditingTheDocument() async throws {
        let service = geometry
        let (history, _, _) = try await makeStockHistory(thickness: 3, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let controller = makeDocumentWindow(document)
        defer { controller.close(); document.cancelOperations() }
        let baseline = document.part.package.manifest, previous = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.showPartsList()
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            !previous.contains(ObjectIdentifier($0)) && $0.contentViewController is NSHostingController<PartsListPanel>
        })
        defer { panel.close() }
        XCTAssertTrue(panel.isVisible); XCTAssertTrue(panel.title.hasPrefix("Parts List"))
        controller.showPartsList()
        XCTAssertEqual(NSApp.windows.filter { !previous.contains(ObjectIdentifier($0)) && $0 is NSPanel }.count, 1)
        XCTAssertEqual(document.part.package.manifest, baseline)
    }

    @MainActor func testUTF8CSVUsesNativeUnitsAndProtectsSpreadsheetText() async throws {
        let service = geometry
        let (history, body, _) = try await makeStockHistory(size: Point2(12, 8), thickness: 3, geometry: service)
        try await edit(history) { package in
            package.manifest.displayLengthUnit = .inch
            let index = try XCTUnwrap(package.manifest.bodies.firstIndex(where: { $0.id == body.id }))
            package.manifest.bodies[index].name = "=Support, \"Équerre\""
            package.manifest.bodies[index].visible = false
        }
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        XCTAssertEqual(CommandSearch.Command.matching("Parts List", in: document).first, .partsList)
        let list = PartsList.build(from: document.part)
        let url = try temporaryFolder().appendingPathComponent("Parts.csv")
        try await PartsListCSV.write(list, to: url, replacingExisting: false)
        let data = try Data(contentsOf: url)
        XCTAssertEqual(data, try PartsListCSV.data(for: list))
        let header = "item,part,quantity,hidden_quantity,unit_volume_mm3,solid_count_per_unit,source_body_id,source_feature_id\r\n"
        let number = String(try XCTUnwrap(list.rows.first).unitVolumeMM3)
        XCTAssertEqual(Double(number) ?? 0, 288, accuracy: 1e-8)
        let expected = "1,\"'=Support, \"\"Équerre\"\"\",1,1,\(number),1,\"\(body.id.description)\",\"\(body.version.featureId.description)\"\r\n"
        XCTAssertEqual(data, Data((header + expected).utf8)); XCTAssertEqual(document.unit, .inch)
    }

    @MainActor func testMassColumnsDistinguishMixedUniformAndMissingDensities() async throws {
        let (history, stock, _) = try await makeStockHistory(size: Point2(10, 10), thickness: 10)
        let link = try await add(.bodyInstance(.init(translation: SIMD3(30, 0, 0))), inputs: [.target(stock.version)], to: history)
        let copy = try bodyFor(link.id, in: history)
        _ = try history.setBodyVisibility(false, for: [copy.id])
        func export() throws -> Data { try PartsListCSV.data(for: PartsList.build(from: history.current)) }
        let original = try export()
        func massFields() throws -> [String] {
            let lines = String(decoding: try export(), as: UTF8.self).components(separatedBy: "\r\n")
            XCTAssertEqual(lines.count, 3)
            XCTAssertTrue(lines[0].hasSuffix(",density_kg_m3,unit_mass_kg,total_mass_kg,missing_density_count"))
            let fields = lines[1].components(separatedBy: ",")
            XCTAssertEqual(fields.count, 12)
            return Array(fields.suffix(4))
        }
        _ = try history.setBodyDensity(2700, for: [stock.id])
        XCTAssertEqual(try massFields(), ["", "", "", "1"])
        _ = try history.setBodyDensity(7800, for: [copy.id])
        let mixed = try massFields()
        XCTAssertEqual(Array(mixed.prefix(2)), ["", ""])
        XCTAssertEqual(try XCTUnwrap(Double(mixed[2])), 0.0105, accuracy: 1e-12); XCTAssertEqual(mixed[3], "0")
        _ = try history.setBodyDensity(2700, for: [copy.id])
        let uniform = try massFields()
        XCTAssertEqual(Double(uniform[0]), 2700)
        XCTAssertEqual(try XCTUnwrap(Double(uniform[1])), 0.0027, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(Double(uniform[2])), 0.0054, accuracy: 1e-12); XCTAssertEqual(uniform[3], "0")
        _ = try history.setBodyDensity(nil, for: [stock.id, copy.id])
        XCTAssertEqual(try export(), original)
    }

    @MainActor func testExportValidationAndCancellationKeepTheExistingCSV() async throws {
        struct StaleReport: Error {}
        let (history, _, _) = try await makeStockHistory(thickness: 3)
        let list = PartsList.build(from: history.current), root = try temporaryFolder()
        let url = root.appendingPathComponent("Parts.csv"), original = Data("keep this CSV\r\n".utf8)
        try original.write(to: url)
        do {
            try await PartsListCSV.write(list, to: url, replacingExisting: true) { throw StaleReport() }
            XCTFail("A stale Parts List should not publish")
        } catch is StaleReport {}
        let canceled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await PartsListCSV.write(list, to: url, replacingExisting: true)
        }
        do {
            try await canceled.value
            XCTFail("A canceled Parts List should not publish")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: url), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["Parts.csv"])
        XCTAssertThrowsError(try PartsListCSV.data(for: PartsList.build(from: makeHistory().current))) { error in
            XCTAssertEqual(error as? PartsListCSV.Failure, .empty)
        }
    }
}
