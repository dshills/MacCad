import XCTest
import SwiftUI
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

/// MOD-119. Exercise the same proposal and native preview path used by the sheet and MCP.
final class FastenerPlacementTests: XCTestCase {
    @MainActor func testLinkedStacksUseBothRimsAndUndoTogether() async throws {
        let (history, stock, extrusion) = try await makeStockHistory(thickness: 12)
        _ = try await addHole(on: stock, at: [15,20,12], diameter: 6.6, in: history)
        _ = try await addHole(on: firstBody(in: history), at: [45,20,12], diameter: 6.6, in: history)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let before = doc.part.package.manifest
        let api = MacCadMCP(application: Application())
        let plate = try firstBody(in: doc.part)
        let rim = try XCTUnwrap(FastenerPlacement.rims(of: plate).first { $0.center.z > 11 })
        let args: MacCadMCP.Object = ["revision":before.revision, "seat":rim.selector, "matching":true,
                                     "washer":true, "nut":true]
        let report = try await api.placeFasteners(.init(values: args), in: doc)
        XCTAssertEqual(report["size"] as? String, "m6")
        XCTAssertEqual(report["count"] as? Int, 2)
        XCTAssertEqual(report["suggestedLengthMM"] as? Double, 22)
        XCTAssertEqual(try XCTUnwrap(report["radialClearanceMM"] as? Double), 0.3, accuracy: 1e-6)
        XCTAssertNil(doc.modelingPlan)
        if let path = ProcessInfo.processInfo.environment["MACCAD_STANDARD_CAPTURE"] {
            let panel = NSHostingView(rootView: FastenerPlacementSheet(document: doc, client: api, close: {}))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 630),
                                  styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = panel
            window.appearance = NSAppearance(named: .darkAqua)
            window.ignoresMouseEvents = true; window.alphaValue = 0; window.orderBack(nil)
            defer { window.orderOut(nil) }
            try await Task.sleep(for: .seconds(1))
            try panel.writePNG(toPath: path + "/place-fasteners.png")
        }
        var request = args; request["preview"] = true
        _ = try await api.placeFasteners(.init(values: request), in: doc)
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let review = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(review.phase, .ready, review.issue ?? "")
        XCTAssertEqual(doc.part.package.manifest, before)
        try doc.applyModelingPlan(id: review.id)
        XCTAssertEqual(doc.part.bodies.count, 7)
        let purchases = doc.part.package.manifest.bodies.compactMap(\.procurement)
        XCTAssertEqual(purchases.map(\.code).sorted(), ["NUT-M6","NUT-M6","SHCS-M6","SHCS-M6","WASHER-M6","WASHER-M6"])
        XCTAssertTrue(purchases.allSatisfy { $0.source == .buy && $0.group == nil })
        XCTAssertEqual(purchases.filter { $0.description?.hasSuffix("lengthMM=22.0") == true }.count, 2)
        let plateID = plate.id
        let hardware = doc.part.bodies.filter { $0.id != plateID }
        XCTAssertEqual(hardware.filter { abs($0.scene.properties.minimum.z + 5) < 1e-5 }.count, 2)
        XCTAssertEqual(hardware.filter { abs($0.scene.properties.minimum.z - 12) < 1e-5 }.count, 2)
        XCTAssertEqual(hardware.filter { abs($0.scene.properties.maximum.z - 19.6) < 1e-5 }.count, 2)
        var taller = doc.part.package
        let index = try XCTUnwrap(taller.manifest.features.firstIndex { $0.id == extrusion.id })
        taller.manifest.features[index].parameters = .extrude(.init(distance: 13))
        let rebuilt = try await history.prepareOpen(taller)
        XCTAssertTrue(rebuilt.rebuildIssues.isEmpty)
        XCTAssertEqual(rebuilt.bodies.filter { abs($0.scene.properties.maximum.z - 20.6) < 1e-5 }.count, 2)
        XCTAssertEqual(rebuilt.bodies.filter { abs($0.scene.properties.minimum.z + 5) < 1e-5 }.count, 2)
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.features, before.features)
        XCTAssertEqual(doc.part.active, [plateID:plate.version])
    }

    @MainActor func testTouchingPlatesUseLastExitAndSupportExtraGrip() async throws {
        let (history, upper, _) = try await makeStockHistory(thickness: 12)
        _ = try await addHole(on: upper, at: [30,20,12], diameter: 6.6, in: history)
        let front = try firstBody(in: history)
        let (_, extrusion) = try await makeStock(in: history, thickness: 5, direction: .reverse)
        let rear = try await addHole(on: bodyFor(extrusion.id, in: history), at: [30,20,0], diameter: 6.6, in: history)
        let rim = try XCTUnwrap(FastenerPlacement.rims(of: front).first { $0.center.z > 11 })
        let seats = try await FastenerPlacement.survey(rim, matching: false, part: history.current, geometry: geometry)
        let seat = try XCTUnwrap(seats.first)
        XCTAssertEqual(seat.grip, 17, accuracy: 1e-6)
        XCTAssertEqual(seat.plates, 2)
        XCTAssertEqual(seat.last.back.version.featureId, rear.id)
        let stack = try FastenerPlacement(seats: seats, size: .m6, grip: 18, length: nil, washer: false, nut: true)
        XCTAssertEqual(stack.length, 25)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        try stack.preview(in: doc, client: MacCadMCP(application: Application()), revision: doc.part.package.manifest.revision)
        try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
        let review = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(review.phase, .ready, review.issue ?? "")
        try doc.applyModelingPlan(id: review.id)
        let nut = try XCTUnwrap(doc.part.bodies.first { abs($0.scene.properties.minimum.z + 11) < 1e-6 })
        XCTAssertEqual(nut.scene.properties.maximum.z, -6, accuracy: 1e-6)
    }

    @MainActor func testCounterboreUsesFloorAndBlindBoreIsRejected() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 18)
        _ = try await addHole(on: stock, at: [15,20,18], diameter: 6.6,
                              entrance: .counterbore(diameter: 10.6, depth: 6), in: history)
        _ = try await addHole(on: firstBody(in: history), at: [42,20,18], diameter: 6.6, depth: .blind(8), in: history)
        let rims = FastenerPlacement.rims(of: try firstBody(in: history))
        let floor = try XCTUnwrap(rims.first { abs($0.center.z - 12) < 1e-6 && $0.diameter < 7 })
        let seats = try await FastenerPlacement.survey(floor, matching: false, part: history.current, geometry: geometry)
        XCTAssertEqual(seats[0].grip,12,accuracy: 1e-6)
        XCTAssertThrowsError(try FastenerPlacement(seats: seats, size: .m8, grip: nil, length: nil, washer: false, nut: false))
        XCTAssertThrowsError(try FastenerPlacement(seats: seats, size: .m6, grip: 10, length: 18, washer: false, nut: false))
        XCTAssertThrowsError(try FastenerPlacement(seats: seats, size: .m6, grip: nil, length: 12, washer: true, nut: true))
        let blind = try XCTUnwrap(rims.first { $0.center.x > 40 && $0.center.z > 17 })
        do {
            _ = try await FastenerPlacement.survey(blind, matching: false, part: history.current, geometry: geometry)
            XCTFail("A blind bottom cannot seat a nut")
        } catch { XCTAssertTrue(error.localizedDescription.lowercased().contains("through")) }
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let client = MacCadMCP(application: Application())
        let revision = doc.part.package.manifest.revision
        for washer in [true, false] {
            let stack = try FastenerPlacement(seats: seats, size: .m6, grip: nil, length: nil, washer: washer, nut: true)
            try stack.preview(in: doc, client: client, revision: revision)
            try await waitUntil(iterations: 600) { doc.modelingPlan?.phase != .preparing }
            let review = try XCTUnwrap(doc.modelingPlan)
            if washer {
                XCTAssertEqual(review.phase, .failed)
                XCTAssertTrue(review.issue?.contains("overlap") == true, review.issue ?? "")
            } else {
                XCTAssertEqual(review.phase, .ready, review.issue ?? "")
                try doc.cancelModelingPlan(id: review.id)
            }
            XCTAssertEqual(doc.part.bodies.count, 1)
        }
    }
}
