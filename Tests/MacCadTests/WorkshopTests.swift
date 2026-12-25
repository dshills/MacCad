import XCTest
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class WorkshopTests: XCTestCase {
    // MOD-145, MOD-120. A hidden purchased occurrence still counts, but only once per procurement group.
    @MainActor func testStockAndGroupedHardwareFollowUndoAndRoundTrip() async throws {
        let (history, first, _) = try await makeStockHistory(size: Point2(25, 40), thickness: 100)
        let instance = try await add(.bodyInstance(.init(translation: SIMD3(80,0,0))), inputs: [.target(first.version)], to: history)
        let second = try bodyFor(instance.id, in: history)
        let pair = Set([first.id, second.id])
        _ = try history.setBodyVisibility(false, for: [second.id])
        _ = try history.setBodyDensity(1_000, for: pair)
        var order = PartProcurement(code: "B", source: .cut)
        order.lengthAxis = .z; order.unitPrice = 4.5; order.material = "6061"
        _ = try history.setProcurement(order, for: pair)

        var shop = WorkshopProfile(name: "Machinist")
        shop.stock = [.init(code: "B", quantity: 1, sizeMM: SIMD3(202,25,40))]
        shop.hardware = [.init(code: "A", quantity: 1)]
        shop.materials = ["6061"]; shop.tools = ["Mill"]
        shop.kerfMM = 2; shop.toleranceMM = 0.05
        var brief = WorkshopBrief(title: "Slide")
        brief.maxMassGrams = 201; brief.requiredTools = ["mill"]; brief.toleranceMM = 0.1
        brief.budgetUSD = 9; brief.profile = shop
        XCTAssertTrue(try history.saveWorkshop(brief))
        XCTAssertFalse(try history.saveWorkshop(brief))
        let reopened = try await roundTrip(history)
        XCTAssertEqual(reopened.package.manifest.workshop, brief)
        let report = WorkshopReport(part: reopened)
        XCTAssertEqual(report.state, .pass, "\(report.checks)")
        XCTAssertEqual(try XCTUnwrap(report.massGrams), 200, accuracy: 1e-6)
        XCTAssertEqual(report.costUSD, 9)
        brief.profile?.kerfMM = 3
        XCTAssertTrue(try history.saveWorkshop(brief))
        XCTAssertEqual(WorkshopReport(part: history.current).state, .fail)
        history.undo()
        XCTAssertEqual(WorkshopReport(part: history.current).state, .pass)

        var buy = PartProcurement(code: "A", source: .buy)
        buy.group = "pair"; buy.unitPrice = 6
        _ = try history.setProcurement(buy, for: pair)
        XCTAssertEqual(WorkshopReport(part: history.current).state, .pass)
        // Omitting the group preserves it. Split the hidden occurrence into its own purchase.
        buy.group = "second"
        _ = try history.setProcurement(buy, for: [second.id])
        let issues = WorkshopReport(part: history.current).checks.filter { $0.state == .fail }
        XCTAssertEqual(Set(issues.map(\.title)), ["Hardware", "Parts budget"])
        XCTAssertEqual(Set(try XCTUnwrap(issues.first { $0.title == "Hardware" }).bodyIDs), pair)
    }

    @MainActor func testBriefPreviewUsesBuildVolumeAndScopedRevision() async throws {
        let (history, _, _) = try await makeStockHistory(size: Point2(60, 40), thickness: 12)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let client = MacCadMCP(application: Application(documentRecoveryRoot: try temporaryFolder()))
        let rev = doc.part.package.manifest.revision
        let profile: MCPServer.Object = ["name": "Home", "printerMM": [12, 60, 40], "flowMM3S": 8]
        var brief: MCPServer.Object = ["title": "Bracket", "profile": profile, "printMadeParts": true,
                                       "budgetUSD": 10, "maxMassGrams": 100]
        func check(_ fields: MCPServer.Object) async throws -> MCPServer.Object {
            let result = try await client.workshopRequest("maccad_check_buildability", .init(values: fields), in: doc)
            return try XCTUnwrap(result["buildability"] as? MCPServer.Object)
        }
        let dry = try await check(["revision": rev, "brief": brief])
        XCTAssertEqual(dry["state"] as? String, "review")
        XCTAssertEqual(try XCTUnwrap(dry["printHours"] as? Double), 1, accuracy: 1e-6)
        XCTAssertNil(dry["costUSD"]); XCTAssertNil(dry["massGrams"])
        XCTAssertNil(doc.part.package.manifest.workshop)
        brief["envelopeMM"] = [12, 60, 40] // Assembled XYZ is fixed even though the part fits on the printer rotated.
        let args = MacCadMCP.Arguments(values: ["revision": rev, "brief": brief, "action": "replace"])
        let tool = try XCTUnwrap(MacCadMCP.workshopTools.first { $0.name == "maccad_set_design_brief" })
        XCTAssertTrue(tool.accepts(args.values, excluding: ["document"]))
        _ = try await client.workshopRequest("maccad_set_design_brief", args, in: doc)
        let read = try MacCadMCP.designBrief(.init(values: ["workshop": true]), part: doc.part)
        XCTAssertEqual((read["buildability"] as? MCPServer.Object)?["state"] as? String, "fail")
        XCTAssertNil(try MacCadMCP.designBrief(.init(values: [:]), part: doc.part)["workshop"])
        do {
            _ = try await check(["revision": rev])
            XCTFail("An inspection with a stale revision should fail")
        } catch is MCPFailure { }
        doc.undo()
        XCTAssertNil(doc.part.package.manifest.workshop)
    }

    @MainActor func testWorkshopPresetsRequireExplicitReplacementAndRejectInvalidLimits() throws {
        let suite = "WorkshopTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = WorkshopLibrary(defaults: defaults)
        var shop = WorkshopProfile(name: "Fabrication")
        try store.save(shop, overwrite: false)
        shop.name = "fabrication"; shop.hardware = []
        XCTAssertThrowsError(try store.save(shop, overwrite: false))
        try store.save(shop, overwrite: true)
        XCTAssertEqual(try store.named("Fabrication").hardware, [])
        shop.hardware = [.init(code: "M4", quantity: 1), .init(code: "m4", quantity: 2)]
        XCTAssertThrowsError(try store.save(shop, overwrite: true))
        XCTAssertEqual(try store.profiles().count, 1)
        try store.remove(shop.name)
        XCTAssertTrue(try store.profiles().isEmpty)
        for raw in [#"{"name":"P","stock":[{"code":"A","quantity":1}]}"#,
                    #"{"name":"P","printerMM":[60,0,20]}"#, #"{"name":"P","flowMM3S":0}"#,
                    #"{"name":"P","unknown":2}"#] {
            XCTAssertThrowsError(try JSONDecoder().decode(WorkshopProfile.self, from: Data(raw.utf8)))
        }
    }
}
