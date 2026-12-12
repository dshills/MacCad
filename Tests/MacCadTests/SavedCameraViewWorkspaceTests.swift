import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad

final class SavedCameraViewWorkspaceTests: XCTestCase {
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
        let expected = document.camera
        let evaluation = document.part.evaluationID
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
        XCTAssertEqual(actualMatrix, expectedMatrix)
        XCTAssertEqual(reopened.blueprintSplit, 0.65)
        XCTAssertEqual(reopened.viewportSection, section)
        XCTAssertEqual(reopened.part.package.manifest.revision, revision)
        XCTAssertEqual(reopened.part.package.manifest.features, features)
    }
}
