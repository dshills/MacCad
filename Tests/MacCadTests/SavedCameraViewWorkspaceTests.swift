import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class SavedCameraViewWorkspaceTests: XCTestCase {
    // UI-01, UI-04, UI-07, UI-41. A project, body and face each suggest different
    // actions. Browsing must never change the model or execute the recipe.
    @MainActor func testWorkspaceSuggestionsFollowSelectionAndAvoidEditing() async throws {
        let (kit, _) = try await openExampleDocument("385 Bronica Field Kit")
        defer { kit.cancelOperations() }
        let evaluation = kit.part.evaluationID
        XCTAssertEqual(Array(kit.workspaceSuggestions.prefix(2)), [.scriptStudio, .fieldFit])
        let gauge = try XCTUnwrap(kit.exportScope().visibleBodies.first { $0.label == "Test gauge" })
        kit.selectBody(gauge.id)
        XCTAssertEqual(kit.workspaceSuggestions.first, .printStudio)
        XCTAssertEqual(kit.exportScope().initialSelection, [gauge.id])
        kit.selectCurrent(nil)
        XCTAssertEqual(kit.workspaceSuggestions.first, .scriptStudio)
        XCTAssertEqual(kit.part.evaluationID, evaluation)
        XCTAssertTrue(kit.recentCommands.isEmpty)

        let (history, _, feature) = try await makeStockHistory(thickness: 8)
        let doc = try await openDocument(copyOf: history.current.package)
        defer { doc.cancelOperations() }
        doc.selectFeature(feature.id)
        XCTAssertEqual(doc.workspaceSuggestions.first, .edit)
        let plate = try doc.firstBody()
        let top = try await plate.planarFace(normal: SIMD3(0, 0, 1), geometry: geometry)
        doc.selectFace(plate, key: top)
        XCTAssertEqual(doc.workspaceSuggestions.first, .faceSketch)
        let hole = try XCTUnwrap(doc.workspaceSuggestions.first { $0 == .modeling(.hole) })
        hole.run(in: doc)
        await doc.waitUntilIdle()
        XCTAssertEqual(doc.command?.kind, .hole)
        XCTAssertTrue(doc.workspaceSuggestions.isEmpty)
        doc.cancelCommand()
    }

    @MainActor func testWorkspaceRecallsFramingAfterNativeReopenWithoutChangingHistory() async throws {
        let service = geometry
        let (history, _, _) = try await makeStockHistory(size: Point2(42, 19), origin: Point2(1200, -900),
                                                        thickness: 7, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        document.setProjection(.perspective, animated: false)
        document.camera.orbit(horizontal: 79, vertical: -26)
        let viewport = CGSize(width: 930, height: 520)
        document.camera.pan(horizontal: 37, vertical: -48, viewport: viewport)
        document.camera.zoom(0.28, anchoredAt: CGPoint(x: 735, y: 98), in: viewport)
        let expected = document.camera, evaluation = document.part.evaluationID
        let features = document.part.package.manifest.features
        try document.saveCameraView(named: "Tool access")
        let view = try XCTUnwrap(document.part.package.manifest.savedCameraViews.first)
        XCTAssertEqual(document.part.evaluationID, evaluation)
        XCTAssertEqual(document.part.package.manifest.features, features)
        XCTAssertEqual(CommandSearch.Command.matching("Saved Views", in: document).first, .savedViews)

        let (reopened, _) = try await saveAndReopenDocument(document, named: "Views.maccad", geometry: service)
        defer { reopened.cancelOperations() }
        let revision = reopened.part.package.manifest.revision
        reopened.blueprintSplit = 0.65
        reopened.viewportSection = ViewportSection(offset: -890, keepPositive: true)
        let section = reopened.viewportSection
        reopened.orient(.bottom, animated: true)
        reopened.recallCameraView(view.id)
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(reopened.camera, expected)
        let actualMatrix = reopened.camera.matrix(aspect: Float(viewport.width / viewport.height), relativeTo: expected.center)
        let expectedMatrix = expected.matrix(aspect: Float(viewport.width / viewport.height), relativeTo: expected.center)
        XCTAssertEqual(actualMatrix, expectedMatrix); XCTAssertEqual(reopened.blueprintSplit, 0.65)
        XCTAssertEqual(reopened.viewportSection, section)
        XCTAssertEqual(reopened.part.package.manifest.revision, revision)
        XCTAssertEqual(reopened.part.package.manifest.features, features)
    }
}
