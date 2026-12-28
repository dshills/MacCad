import Foundation
import MacCadPersistence
import XCTest
@testable import MacCad

final class LearningGalleryTests: XCTestCase {
    @MainActor func testMCPDiscoveryAndFilteringUseTheOfflineCollections() async throws {
        let api = MacCadMCP(application: Application(documentRecoveryRoot: try temporaryFolder()))
        let result = try await api.call("maccad_examples", ["action": "list", "collection": "machine-tools", "limit": 2])
        let options = try XCTUnwrap(result.value["collections"] as? [[String: String]])
        XCTAssertEqual(options.compactMap { $0["id"] }, LearningGallery.shared.collections.map(\.id))
        let rows = try XCTUnwrap(result.value["examples"] as? [MacCadMCP.Object])
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.allSatisfy { $0["collection"] as? String == "machine-tools" })
        XCTAssertEqual(result.value["total"] as? Int, LearningGallery.shared.search("", collection: "machine-tools").count)
        XCTAssertTrue(try XCTUnwrap(result.value["featured"] as? [Int]).contains(339))
        // MOD-122. The packaged gallery must expose Banco through the same offline MCP route.
        let cabinet = try await api.call("maccad_examples", ["action": "read", "example": 356, "image": true])
        XCTAssertFalse(cabinet.value.isEmpty)
        let drone = try await api.call("maccad_examples", ["action": "list", "query": "folding drone", "collection": "transport"])
        // MOD-128. Check the actual models so unrelated results cannot mask a missing airframe.
        let hits = try XCTUnwrap(drone.value["examples"] as? [MacCadMCP.Object])
        XCTAssertEqual(drone.value["total"] as? Int, hits.count)
        XCTAssertEqual(Set(hits.compactMap { $0["id"] as? Int }), [338, 355, 357])
        let latest = try await api.call("maccad_examples", ["action": "read", "example": 357, "image": true])
        XCTAssertEqual(latest.pngs.count, 1)
        let entry = try XCTUnwrap(latest.value["example"] as? MacCadMCP.Object)
        XCTAssertTrue(try XCTUnwrap(entry["exercise"] as? String).contains("pack_width"))
        XCTAssertEqual(drone.value["featured"] as? [Int], [338])
        // MOD-170. Both Bronica projects remain discoverable offline, and
        // the Field Kit includes its printable gauge exercise and preview.
        let bronica = try await api.call("maccad_examples", ["action": "list", "query": "Bronica", "collection": "products"])
        let projects = try XCTUnwrap(bronica.value["examples"] as? [MacCadMCP.Object])
        XCTAssertEqual(Set(projects.compactMap { $0["id"] as? Int }), [362, 385])
        let kit = try await api.call("maccad_examples", ["action": "read", "example": 385, "image": true])
        XCTAssertEqual(kit.pngs.count, 1)
        let kitEntry = try XCTUnwrap(kit.value["example"] as? MacCadMCP.Object)
        XCTAssertTrue(try XCTUnwrap(kitEntry["exercise"] as? String).contains("gauge"))
        // MOD-167. Verify the linked camera lesson and offline preview in the shipped catalog.
        let camera = try await api.call("maccad_examples", ["action": "read", "example": 358, "image": true])
        XCTAssertEqual(camera.pngs.count, 1)
        let lesson = try XCTUnwrap(camera.value["example"] as? MacCadMCP.Object)
        XCTAssertTrue(try XCTUnwrap(lesson["exercise"] as? String).contains("shade_depth"))
    }

    func testOfflineGalleryResourcesAndCombinedSearch() throws {
        let gallery = LearningGallery.shared
        XCTAssertTrue(Set(1...385).isSubset(of: Set(gallery.examples.map(\.id))))
        XCTAssertEqual(gallery.search("Galileo", tag: "Photo references").map(\.id), [359])
        XCTAssertEqual(Set(gallery.search("", tag: "3D printing").map(\.id)), Set(298...307).union([361,363,365,367]))
        XCTAssertEqual(Set(gallery.search("Officina", tag: "Physics Playground").map(\.id)), [367,368])
        XCTAssertEqual(Set(gallery.search("Tempesta").map(\.id)), [363,364,365,366])
        XCTAssertEqual(gallery.search("electric superbike", collection:"transport").map(\.id), [366])
        XCTAssertEqual(gallery.search("prism finder", tag:"Scan Studio", collection:"products").map(\.id), [362])
        XCTAssertEqual(gallery.search("Forma", tag:"Scan Studio", collection:"products").map(\.id), [360,361])
        XCTAssertEqual(gallery.search("fit coupon", tag:"3D printing").map(\.id), [361])
        XCTAssertEqual(Set(gallery.search("", tag: "Toymaker").map(\.id)), Set(308...318))
        XCTAssertEqual(Set(gallery.search("", tag: "Inventor").map(\.id)), Set(319...325))
        XCTAssertEqual(Set(gallery.search("", tag: "Precision Art").map(\.id)), Set(326...331))
        XCTAssertEqual(Set(gallery.search("", tag: "Mechanical Music").map(\.id)), Set(332...337))
        XCTAssertEqual(Set(gallery.collections.map(\.id)), Set(gallery.examples.map(\.collection)))
        XCTAssertFalse(gallery.featured.isEmpty)
        XCTAssertEqual(gallery.featured.compactMap(gallery.example).map(\.id), gallery.featured)
        XCTAssertEqual(gallery.search("Torricelli", difficulty: "advanced", collection: "machine-tools").map(\.id), [339])
        XCTAssertTrue(gallery.search("Torricelli", collection: "transport").isEmpty)
        XCTAssertEqual(gallery.search("", collection: "robotics").map(\.id), Array(340...346))
        XCTAssertEqual(gallery.search("", collection: "factory").map(\.id), Array(347...354))
        XCTAssertEqual(gallery.search("volta robotics").map(\.id), [346])
        XCTAssertEqual(gallery.search("#339").map(\.id), [339])
        XCTAssertEqual(gallery.search("001").map(\.id), [1])
        XCTAssertEqual(gallery.search("metal lathe", collection: "machine-tools").map(\.id), [339])
        XCTAssertEqual(Set(gallery.search("CÁMERA Argento").map(\.id)), [296,354,358,370,376])
        XCTAssertEqual(gallery.search("MacPoly", collection: "products").map(\.id), [358])
        for item in gallery.examples {
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: gallery.thumbnailURL(item).path), item.fileName)
            XCTAssertFalse(try gallery.manifestData(item).isEmpty, item.fileName)
            XCTAssertFalse(item.exercise.isEmpty, item.fileName)
            XCTAssertTrue(LearningGallery.difficulties.contains(item.difficulty), item.fileName)
        }
        XCTAssertEqual(gallery.search("Rivoli", tag: "Shell").map(\.id), [285])
        XCTAssertEqual(gallery.search("Sonora", tag: "Sheet metal").map(\.id), [284])
        XCTAssertEqual(gallery.search("Universal Dividing", tag: "Motion").map(\.id), [283])
        XCTAssertEqual(gallery.search("Astronomical", tag: "Configurations").map(\.id), [282, 295])
        XCTAssertEqual(gallery.search("Portofino", tag: "Shape Study").map(\.id), [278])
        XCTAssertEqual(gallery.search("Levante", tag: "Sculpt").map(\.id), [280])
        let cars = gallery.search("grand maranello", difficulty: "advanced", tag: "suspension")
        XCTAssertEqual(cars.map(\.id), [273]); XCTAssertTrue(try XCTUnwrap(cars.first).exercise.contains("500 N"))
        XCTAssertTrue(gallery.search("Maranello", difficulty: "Beginner").isEmpty)
        XCTAssertEqual(gallery.search("denebola gears").map(\.id), [213])
        XCTAssertTrue(gallery.search("", tag: "Sheet metal").count > 1)
    }

    func testGalleryCopiesAreIndependentAndIncludeTransitiveLinks() async throws {
        let gallery = LearningGallery.shared
        let directory = try TestScratch.directory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        // MOD-168. The offline exercise must supply the independent reference.
        let mount = try XCTUnwrap(gallery.example(383))
        let saved = try gallery.makeCopy(mount, in: directory).deletingLastPathComponent()
        for path in ["drawings/383-observatory-base.pdf", "exchange/383-motor.elab"] {
            let expected = examplesDirectory.appendingPathComponent(path)
            XCTAssertEqual(try Data(contentsOf: saved.appendingPathComponent(expected.lastPathComponent)),
                           try Data(contentsOf: expected))
        }
        let regent = try XCTUnwrap(gallery.example(247)), copy = try gallery.makeCopy(regent, in: directory)
        let package = try await NativePackage.open(copy)
        XCTAssertEqual(package.manifest.bodies.count, regent.bodyCount)
        for id in [245, 246] {
            let upstream = try XCTUnwrap(gallery.example(id))
            let source = copy.deletingLastPathComponent().appendingPathComponent(upstream.fileName)
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: source.appendingPathComponent("manifest.json").path))
        }
        let plate = try XCTUnwrap(gallery.example(1)), first = try gallery.makeCopy(plate, in: directory)
        let second = try gallery.makeCopy(plate, in: directory)
        try Data("edited".utf8).write(to: first.appendingPathComponent("manifest.json"))
        let original = try gallery.manifestData(plate)
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent("manifest.json")), original)
    }
}

extension LearningGalleryTests {
    @MainActor func testExerciseLinksOpenTheirNamedToolsAndReportFinishedParts() async throws {
        let catalog = LearningGallery.shared
        for (id, tool) in [(361,"Scan Studio"), (383,"Concept Studio"), (384,"Script Studio"), (385,"Script Studio")] {
            let item = try XCTUnwrap(catalog.example(id))
            XCTAssertEqual(item.exerciseTool, tool, item.title)
            XCTAssertNotNil(CommandSearch.Command.menu(tool).menuPath)
        }
        let kit = try XCTUnwrap(catalog.example(385))
        let count = try await catalog.finishedCount(kit)
        XCTAssertEqual(count, 2)
        XCTAssertGreaterThan(kit.bodyCount, 2)
    }
}
