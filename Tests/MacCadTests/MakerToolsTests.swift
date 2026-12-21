import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

/// MOD-68 · native print details, seams and fit gauges.
final class MakerToolsTests: XCTestCase {
    @MainActor func testThreadCouponExportsCoaxialPrintSolids() async throws {
        let pair = try await geometry.threadCoupon(clearance: 0.25)
        for (solid, diameter, length) in [(pair.male, 12.0, 24.0), (pair.female, 20.0, 20.0)] {
            let p = try await geometry.properties(of: solid)
            XCTAssertEqual(p.minimum.x, -diameter / 2, accuracy: 0.0001)
            XCTAssertEqual(p.maximum.y, diameter / 2, accuracy: 0.0001)
            XCTAssertEqual(p.minimum.z, 0, accuracy: 0.0001)
            XCTAssertEqual(p.maximum.z, length, accuracy: 0.0001)
            let mesh = try await geometry.verifiedSTL(for: solid)
            XCTAssertGreaterThan(mesh.triangleCount, 100)
        }
        do {
            _ = try await geometry.threadCoupon(clearance: 0.41)
            XCTFail("Accepted out-of-range thread fit.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("10%")) }
    }

    func testFitUsesRotationsAndReservesPinLength() throws {
        var settings = MakerTools()
        let id = CADID()
        settings.bed = .init(100, 80, 120)
        XCTAssertTrue(try settings.propose(minimum:.zero, maximum:.init(118, 70, 90), target:id).recipe.steps.isEmpty)
        // Two 120 mm pieces cannot hold 238 mm of material plus a 5 mm locator.
        let fit = try settings.propose(minimum:.zero, maximum:.init(238, 70, 90), target:id)
        XCTAssertEqual(fit.partCount, 3)
        XCTAssertEqual(fit.axis, .x)
        settings.joint = .plain
        XCTAssertEqual(try settings.propose(minimum:.zero, maximum:.init(238,70,90), target:id).partCount, 2)
        XCTAssertThrowsError(try settings.propose(minimum:.zero, maximum:.init(238,140,90), target:id))
        settings.margin = 45
        XCTAssertThrowsError(try settings.propose(minimum:.zero, maximum:.init(2,2,2), target:id))
    }

    @MainActor func testSplitAcrossNegativeYIsAReversibleCheckedPlan() async throws {
        let (history, stock, _) = try await makeStockHistory(size:Point2(42,390), origin:Point2(6,-240), thickness:16)
        let doc = try await openDocument(copyOf:history.current.package)
        defer { doc.cancelOperations() }
        let server = MacCadMCP(application:Application())
        let baseline = doc.part.package.manifest
        var fields: MacCadMCP.Object = ["kind":"split", "body":stock.id.description,"revision":baseline.revision,
                                        "action":"suggest", "sizeMM":4.0,"lengthMM":6.0,"clearanceMM":0.2]
        let layout = try await server.makerTools(.init(values:fields), in:doc)
        XCTAssertEqual(layout["pieces"] as? Int,3)
        XCTAssertEqual(layout["axis"] as? String,"y")
        let seams = try XCTUnwrap(layout["seamsMM"] as? [Double])
        XCTAssertEqual(seams.first ?? 0,22,accuracy:0.00001)
        let guide = try XCTUnwrap(layout["assemblySVG"] as? String)
        XCTAssertTrue(guide.contains("Y = 22 mm"))
        XCTAssertTrue(guide.contains(stock.id.description))
        XCTAssertNil(doc.modelingPlan)
        fields["action"] = "preview"
        _ = try await server.makerTools(.init(values:fields), in:doc)
        try await waitUntil(iterations:600) { doc.modelingPlan?.phase != .preparing }
        let status = try XCTUnwrap(doc.modelingPlan)
        XCTAssertEqual(status.phase,.ready,status.issue ?? "")
        XCTAssertEqual(doc.part.package.manifest,baseline)
        try doc.applyModelingPlan(id:status.id)
        let finished = doc.part.bodies
        XCTAssertEqual(finished.count,3)
        for part in finished {
            let bounds = part.scene.properties
            XCTAssertEqual(bounds.maximum.y - bounds.minimum.y,134,accuracy:0.00001)
        }
        let expected = 42.0*390*16 + 2*(6*4*6 - 6.4*4.4*6.2)
        XCTAssertEqual(finished.reduce(0) { $0 + $1.scene.properties.volume },expected,accuracy:0.0001)
        let reopened = try await openDocument(copyOf:doc.part.package)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(reopened.part.active,doc.part.active)
        XCTAssertTrue(reopened.part.rebuildIssues.isEmpty)
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.features,baseline.features)
        XCTAssertEqual(doc.part.bodies.count,1)
        do {
            _ = try await server.makerTools(.init(values:fields), in:doc)
            XCTFail("Stale preview was accepted")
        } catch { XCTAssertTrue(error.localizedDescription.contains("revision")) }
        await assertDiscardRecovery(doc)
    }

    @MainActor func testMakerDetailsAndPartialPocketRejection() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness:12)
        let doc = try await openDocument(copyOf:history.current.package)
        defer { doc.cancelOperations() }
        let server = MacCadMCP(application:Application())
        let baseline = doc.part.package.manifest
        for kind in MakerTools.Kind.allCases where kind != .split {
            let fields: MacCadMCP.Object = ["kind":kind.rawValue,"body":stock.id.description,
                                            "revision":baseline.revision,"action":"preview"]
            _ = try await server.makerTools(.init(values:fields), in:doc)
            try await waitUntil(iterations:600) { doc.modelingPlan?.phase != .preparing }
            let plan = try XCTUnwrap(doc.modelingPlan)
            guard plan.phase == .ready else { XCTFail("\(kind) · \(plan.issue ?? "no result")"); continue }
            let preview = try XCTUnwrap(doc.confirmation?.result.bodies.first)
            let added = [.pin,.dovetail,.snap,.hinge,.bearing].contains(kind)
            XCTAssertEqual(preview.scene.properties.volume > stock.scene.properties.volume,added,kind.rawValue)
            try doc.cancelModelingPlan(id:plan.id)
        }
        _ = try await server.makerTools(.init(values:["kind":"magnet","body":stock.id.description,
                                                     "uMM":29,"revision":baseline.revision,"action":"preview"]), in:doc)
        try await waitUntil(iterations:600) { doc.modelingPlan?.phase != .preparing }
        XCTAssertEqual(doc.modelingPlan?.phase,.failed)
        XCTAssertEqual(doc.part.package.manifest,baseline)
        XCTAssertFalse(doc.canUndo)
    }
}
