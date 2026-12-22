import Foundation
import MacCadPersistence
import XCTest
@testable import MacCad

final class LearningGalleryTests: XCTestCase {
    func testOfflineGalleryResourcesAndCombinedSearch() throws {
        let gallery = LearningGallery.shared
        XCTAssertTrue(Set(1...337).isSubset(of: Set(gallery.examples.map(\.id))))
        XCTAssertEqual(Set(gallery.search("", tag: "3D printing").map(\.id)), Set(298...307))
        XCTAssertEqual(Set(gallery.search("", tag: "Toymaker").map(\.id)), Set(308...318))
        XCTAssertEqual(Set(gallery.search("", tag: "Inventor").map(\.id)), Set(319...325))
        XCTAssertEqual(Set(gallery.search("", tag: "Precision Art").map(\.id)), Set(326...331))
        XCTAssertEqual(Set(gallery.search("", tag: "Mechanical Music").map(\.id)), Set(332...337))
        for item in gallery.examples {
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: gallery.thumbnailURL(item).path), item.fileName)
            XCTAssertTrue(FileManager.default.isReadableFile(atPath: gallery.modelURL(item).appendingPathComponent("manifest.json").path), item.fileName)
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
        let original = try Data(contentsOf: gallery.modelURL(plate).appendingPathComponent("manifest.json"))
        XCTAssertEqual(try Data(contentsOf: second.appendingPathComponent("manifest.json")), original)
    }
}
