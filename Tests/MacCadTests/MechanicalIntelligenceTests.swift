import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore
@testable import MacCadPersistence

final class MechanicalIntelligenceTests: XCTestCase {
    @MainActor func testEngravingPreviewEditReopenAndUndo() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 5)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        let face = try await stock.planarFace(normal: .init(0, 0, 1), geometry: doc.geometry)
        var mark = Engraving(version: stock.version, face: face, label: .init(text: "R-08"))
        let source = doc.part.package.manifest
        let (_, _, amount) = try await mark.run(in: doc, revision: source.revision, preview: true)
        XCTAssertEqual(source, doc.part.package.manifest)
        let (sketch, cut, _) = try await mark.run(in: doc, revision: source.revision, preview: false)
        let after = try XCTUnwrap(doc.part.bodies.first)
        XCTAssertEqual(stock.scene.properties.volume - after.scene.properties.volume, amount, accuracy: 0.00001)
        let reopened = try await openDocument(copyOf: doc.part.package)
        defer { reopened.cancelOperations() }
        mark = try XCTUnwrap(Engraving.existing(cut, in: reopened.part))
        let revision = reopened.part.package.manifest.revision
        mark.label.offsetX = 100
        do {
            _ = try await mark.run(in: reopened, revision: revision, preview: false)
            XCTFail("Off-face text must fail")
        } catch { XCTAssertEqual(reopened.part.package.manifest.revision, revision) }
        mark.label = .init(text: "A2", angle: 30)
        let (again, edited, _) = try await mark.run(in: reopened, revision: revision, preview: false)
        XCTAssertEqual(again, sketch)
        XCTAssertEqual(edited, cut)
        XCTAssertEqual(Engraving.existing(cut, in: reopened.part)?.label.text, "A2")
        reopened.undo()
        XCTAssertEqual(Engraving.existing(cut, in: reopened.part)?.label.text, "R-08")
        mark.label.font = "Absent-MacCad-Test-Font"
        XCTAssertThrowsError(try Engraving.outline(mark.label, center: .zero))
    }

    func testFailedStudioBatchLeavesExistingDestinationIntact() async throws {
        let target = try temporaryFolder().appendingPathComponent("proofs.zip")
        let original = Data("prior export".utf8)
        try original.write(to: target)
        do {
            try await StudioArchive.write(to: target, replacingExisting: true, files: ["one.png", "two.png"], validate: {}) {
                guard $0 == 0 else { throw CancellationError() }
                return Data([1])
            }
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(try Data(contentsOf: target), original)
    }
}
