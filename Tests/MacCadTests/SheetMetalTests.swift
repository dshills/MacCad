import Foundation
import XCTest
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class SheetMetalTests: XCTestCase {
    @MainActor func testCommandPreviewAndUnfoldPreserveMetricStockInInchDocument() async throws {
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        document.setUnits(.inch)
        await document.waitUntilIdle()
        document.beginCommand(.sheetMetal)
        await document.previewCommand { $0.sheet.bends[1].angle = "-90" }
        XCTAssertTrue(document.canApplyPreview, document.error ?? "")
        XCTAssertTrue(document.part.bodies.isEmpty)
        await document.applyCommand { _ in }
        let folded = try document.firstBody()
        document.editFeature(folded.version.featureId)
        await document.applyCommand { $0.sheet.flat = true }
        let blank = try document.firstBody()
        XCTAssertEqual(folded.id, blank.id)
        XCTAssertEqual(blank.scene.properties.maximum.x, 90 + 2.63 * Double.pi, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.y, 60, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.z, 1.5, accuracy: 1e-6)
    }

    @MainActor func testRemovingBendInInchesPreservesSurvivingMetricFormulasAndUndo() async throws {
        let document = try makeDocument(geometry: geometry)
        defer { document.cancelOperations() }
        func dimensions(_ span: Int, _ angle: Int) throws -> [DocumentParameter] {
            try [.init(name: "span", kind: .length, formula: .init("\(span) mm", unit: .mm)),
                 .init(name: "fold", kind: .angle, formula: .init("\(angle) deg", unit: .mm)),
                 .init(name: "neutral", kind: .number, formula: .init("0.4", unit: .mm))]
        }
        document.applyParameters(try dimensions(30, 80), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        document.beginCommand(.sheetMetal)
        await document.applyCommand {
            $0.sheet.width = "span * 2"
            $0.sheet.radius = "span / 10"
            $0.sheet.kFactor = "neutral"
            $0.sheet.firstRun = "span"
            $0.sheet.bends[0].angle = "fold"
            $0.sheet.bends[0].run = "span / 2"
            $0.sheet.bends[1].angle = "-fold"
            $0.sheet.bends[1].run = "span + 2"
        }
        let body = try document.firstBody()
        document.setUnits(.inch)
        await document.waitUntilIdle()
        document.editFeature(body.version.featureId)
        await document.applyCommand {
            XCTAssertEqual($0.sheet.bends[1].run, "span + 2")
            $0.sheet.bends.removeFirst()
            $0.sheet.flat = true
        }
        let feature = try XCTUnwrap(document.part.package.manifest.features.first)
        XCTAssertEqual(feature.expressions.first { $0.field == .sheetRun(1) }?.formula.lengthUnit, .mm)
        XCTAssertEqual(feature.expressions.first { $0.field == .sheetBend(0) }?.formula.text, "-fold")
        XCTAssertEqual(feature.expressions.count, 6)
        document.applyParameters(try dimensions(40, 60), onReady: {}, onError: { XCTFail($0) })
        await document.waitUntilIdle()
        let blank = try document.firstBody()
        XCTAssertEqual(blank.id, body.id)
        XCTAssertEqual(blank.scene.properties.maximum.x, 82 + 4.6 * .pi / 3, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.y, 80, accuracy: 1e-6)
        document.undo()
        XCTAssertEqual(try document.firstBody().scene.properties.maximum.x, 62 + 3.6 * 80 * .pi / 180, accuracy: 1e-6)
    }

    @MainActor func testOpposingBendsUnfoldAndKeepBodyIdentity() async throws {
        let history = makeHistory()
        let p = try SheetMetalParameters(width: 25, thickness: 2, insideRadius: 3, kFactor: 0.4,
                                         runs: [12, 20, 8], bendDegrees: [90, -90])
        let (body, feature) = try await addBody(.sheetMetal(p), inputs: [], to: history)
        XCTAssertEqual(body.scene.properties.volume, 25 * 2 * (40 + 4 * Double.pi), accuracy: 1e-5)
        XCTAssertEqual(body.scene.properties.maximum.z, 30, accuracy: 1e-6)
        let saved = try JSONEncoder().encode(history.current.package.manifest)
        let reopened = try JSONDecoder().decode(PartManifest.self, from: saved)
        XCTAssertEqual(reopened.features.first?.parameters, .sheetMetal(p))
        var draft = SheetMetalDraft(p, unit: .mm)
        draft.flat = true
        let flat = try draft.parameters(thickness: 2, unit: .mm)
        try await edit(history, editing: feature.id) { package in
            package.manifest.features[0].parameters = .sheetMetal(flat)
        }
        let blank = try firstBody(in: history)
        XCTAssertEqual(blank.id, body.id)
        XCTAssertEqual(blank.scene.properties.volume, 25 * 2 * (40 + 3.8 * Double.pi), accuracy: 1e-5)
        XCTAssertEqual(blank.scene.properties.maximum.x, p.flatLength, accuracy: 1e-6)
        XCTAssertEqual(blank.scene.properties.maximum.z, 2, accuracy: 1e-6)
    }

    func testDXFSeparatesCutAndBendLayersAndUsesNeutralAxis() throws {
        let p = try SheetMetalParameters(width: 30, thickness: 2, insideRadius: 2, kFactor: 0.5,
                                         runs: [10, 40, 12], bendDegrees: [60, -120])
        let outline = try p.flatDXF(includeBends: false)
        XCTAssertEqual(try SketchDXF.decode(outline).entities.count, 4)
        let data = try p.flatDXF(includeBends: true)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("BEND_UP"))
        XCTAssertTrue(text.contains("BEND_DOWN"))
        let curves = try SketchDXF.decode(data).entities.map(\.curve)
        XCTAssertEqual(curves.count, 6)
        for (curve, x) in zip(curves.suffix(2), [10 + Double.pi / 2, 50 + 2 * Double.pi]) {
            guard case .line(let a, let b) = curve else { return XCTFail("Missing bend line") }
            XCTAssertEqual(a.x, x, accuracy: 1e-9)
            XCTAssertEqual(b.x, x, accuracy: 1e-9)
            XCTAssertEqual(b.y - a.y, 30)
        }
    }

    func testBendTableAgreesWithTangentRunsAndSignedDXFStations() throws {
        let sheet = try SheetMetalParameters(width: 40, thickness: 2, insideRadius: 3, kFactor: 0.5,
                                             runs: [12, 25, 4], bendDegrees: [45, -90])
        let stations = sheet.bendStations
        XCTAssertEqual(stations.map(\.direction), ["Up", "Down"])
        XCTAssertEqual(stations.map(\.degrees), [45, -90])
        XCTAssertEqual(stations[0].start, 12)
        XCTAssertEqual(stations[0].end, 12 + .pi, accuracy: 1e-9)
        XCTAssertEqual(stations[1].start - stations[0].end, 25, accuracy: 1e-9)
        XCTAssertEqual(stations[1].center, 37 + 2 * .pi, accuracy: 1e-9)
        XCTAssertEqual(sheet.flatLength - stations[1].end, 4, accuracy: 1e-9)
        let csv = String(decoding: sheet.bendCSV(), as: UTF8.self).components(separatedBy: "\r\n")
        XCTAssertEqual(csv.count, 4)
        XCTAssertEqual(csv[2].components(separatedBy: ",").count, 12)
        XCTAssertTrue(csv[2].hasPrefix("2,Down,-90.000000000,40.141592654,43.283185307,46.424777961,6.283185307,"))
    }

    func testRejectsDegenerateAndMiscountedBendsOnReadAndCreate() throws {
        for turn in [0.0, 180.0, -.infinity, .nan] {
            XCTAssertThrowsError(try SheetMetalParameters(width: 50, thickness: 2, insideRadius: 3, kFactor: 0.4,
                                                          runs: [20, 10], bendDegrees: [turn]))
        }
        let invalid = #"{"width":30,"thickness":2,"insideRadius":1,"kFactor":0.3,"runs":[2],"bendDegrees":[90],"flat":true}"#
        XCTAssertThrowsError(try JSONDecoder().decode(SheetMetalParameters.self, from: Data(invalid.utf8)))
    }
}
