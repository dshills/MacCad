import AppKit
import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI
import XCTest
@testable import MacCad

final class PartsListCSVTests: XCTestCase {
    @MainActor func testPartsListOpensOneNativePanelWithoutEditingTheDocument() async throws {
        let service = geometry
        let (history, _, _) = try await makeStockHistory(thickness: 3, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        let controller = DocumentWindow(document: document, openSTEP: {}, exportToFile: { _, _, _ in }, save: { nil })
        defer { controller.close(); document.cancelOperations() }
        let baseline = document.part.package.manifest
        let previous = Set(NSApp.windows.map(ObjectIdentifier.init))
        controller.showPartsList()
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? NSPanel }.first {
            !previous.contains(ObjectIdentifier($0)) && $0.contentViewController is NSHostingController<PartsListPanel>
        })
        defer { panel.close() }
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(panel.title.hasPrefix("Parts List"))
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
        let csv = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(csv.hasPrefix("item,part,quantity,hidden_quantity,unit_volume_mm3,solid_count_per_unit,source_body_id,source_feature_id\r\n"))
        let number = String(try XCTUnwrap(list.rows.first).unitVolumeMM3)
        XCTAssertEqual(Double(number) ?? 0, 288, accuracy: 1e-8)
        let expected = "1,\"'=Support, \"\"Équerre\"\"\",1,1,\(number),1,\"\(body.id.description)\",\"\(body.version.featureId.description)\"\r\n"
        XCTAssertTrue(csv.hasSuffix(expected))
        XCTAssertEqual(document.unit, .inch)
    }

    @MainActor func testExportValidationAndCancellationKeepTheExistingCSV() async throws {
        struct StaleReport: Error {}
        let (history, _, _) = try await makeStockHistory(thickness: 3)
        let list = PartsList.build(from: history.current)
        let root = try temporaryFolder()
        let url = root.appendingPathComponent("Parts.csv")
        let original = Data("keep this CSV\r\n".utf8)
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
