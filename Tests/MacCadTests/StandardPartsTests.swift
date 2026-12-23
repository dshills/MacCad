import AppKit
import SwiftUI
import XCTest
@testable import MacCad
import MacCadCore

/// MOD-117, MOD-118, MOD-120, MOD-121. Catalog contracts and native model previews.
final class StandardPartsTests: XCTestCase {
    func testCatalogAndStockVariants() throws {
        let parts = StandardPart.all
        XCTAssertEqual(Set(parts.map(\.code)).count, parts.count)
        XCTAssertEqual(Set(parts.map(\.category)), Set(StandardPart.Category.allCases))
        for item in parts {
            for level in item.levels {
                let recipe = try item.recipe(detail:level, inputs:[:], frame:.init(center:[10,20,30], axis:[1,0,0]), prefix:"test")
                _ = try MacCadModelingPlan(label:item.name,objects:recipe.steps)
                XCTAssertLessThanOrEqual(recipe.steps.count + (recipe.definitions.isEmpty ? 0 : 1), MacCadModelingPlan.maximumModeledEdits,item.code)
            }
        }
    }
}

extension StandardPartsTests {
    @MainActor func testStandardPartsPreviewAndCatalog() async throws {
        let app = Application(documentRecoveryRoot: try temporaryFolder())
        let client = MacCadMCP(application:app), host = StandardPartsHost(app)
        let query = try client.standardParts(.init(values:["query":"M6 washer"]))
        let found = try XCTUnwrap(query["items"] as? [MacCadMCP.Object])
        XCTAssertTrue(found.contains { $0["code"] as? String == "WASHER-M6" })
        let t40 = try XCTUnwrap(StandardPart.all.first { $0.code == "T40" })
        let evaluated = try await host.build(t40,detail:.detailed,inputs:["lengthMM":725])
        let stock = try XCTUnwrap(evaluated.bodies.first)
        XCTAssertEqual(stock.scene.properties.maximum.z - stock.scene.properties.minimum.z, 725, accuracy:1e-4)
        XCTAssertLessThan(stock.scene.properties.volume, 40 * 40 * 725)
        XCTAssertEqual(stock.scene.properties.solidCount, 1)
        let socket = try XCTUnwrap(StandardPart.all.first { $0.code == "SHCS-M6" })
        let threaded = try await host.build(socket, detail:.manufacturing,inputs:["lengthMM":18])
        XCTAssertTrue(threaded.package.manifest.features.contains { if case .thread = $0.parameters { true } else { false } })
        XCTAssertTrue(threaded.rebuildIssues.isEmpty)
        let brass = try await host.build(socket, detail:.detailed, inputs:["lengthMM":18], finish:.brass)
        let bolt = try XCTUnwrap(brass.package.manifest.bodies.first)
        XCTAssertEqual(bolt.appearance, .turnedBrass)
        XCTAssertEqual(bolt.densityKgM3, 8500)
        XCTAssertEqual(bolt.procurement?.material,"Brass")
        XCTAssertEqual(bolt.procurement?.code,"SHCS-M6")
        XCTAssertTrue(bolt.procurement?.description?.contains("lengthMM=18") == true)
        let bearing = try XCTUnwrap(StandardPart.all.first { $0.code == "6205" })
        let chain = try XCTUnwrap(StandardPart.all.first { $0.code == "RCH" })
        for item in [bearing, chain] {
            let assembly = try await host.build(item, detail:.detailed, inputs:[:])
            let parts = ProcurementList(part:assembly)
            XCTAssertEqual(parts.unassignedQuantity,0,item.code)
            XCTAssertEqual(parts.rows.count,1,item.code)
            XCTAssertEqual(parts.rows.first?.quantity,1,item.code)
            XCTAssertGreaterThan(parts.rows.first?.memberIDs.count ?? 0,3,item.code)
        }
        XCTAssertThrowsError(try bearing.recipe(detail:.detailed,inputs:[:],frame:.init(center:.zero, axis:[0,0,1]),
                                                 prefix:"bearing",finish:.brass))
        if let path = ProcessInfo.processInfo.environment["MACCAD_STANDARD_CAPTURE"] {
            let doc = try makeDocument()
            defer { doc.cancelOperations() }
            let panel = PartLibraryWindow(store: app.componentLibrary, client: client, capture: { _,_ in throw CancellationError() },
                captureComponent:{ _,_ in throw CancellationError() },insert:{ _,_ in false })
            let window = try XCTUnwrap(panel.window)
            panel.setTarget(doc)
            window.appearance = NSAppearance(named:.darkAqua)
            window.ignoresMouseEvents = true; window.alphaValue = 0; window.orderBack(nil)
            defer { window.orderOut(nil); panel.clearTarget(doc) }
            try await Task.sleep(for:.seconds(4))
            try XCTUnwrap(window.contentView).writePNG(toPath:path+"/standard-parts.png")
        }
    }

    @MainActor func testStandardPartPersistentShelf() throws {
        let suite = "StandardPartsTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let store = StandardPartsShelf(defaults:defaults)
        let one = try XCTUnwrap(StandardPart.all.first), two = try XCTUnwrap(StandardPart.all.last)
        store.favorite(one,value:true)
        store.remember(one); store.remember(two); store.remember(one)
        let reloaded = StandardPartsShelf(defaults:defaults)
        XCTAssertEqual(reloaded.items("favorites").map(\.code),[one.code])
        XCTAssertEqual(reloaded.items("recent").map(\.code),[one.code,two.code])
        reloaded.remember(nil)
        XCTAssertEqual(reloaded.recent,[])
    }
}
