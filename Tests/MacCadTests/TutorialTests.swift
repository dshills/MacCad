import XCTest
@testable import MacCad
import MacCadSketch

final class TutorialTests: XCTestCase {
    @MainActor
    func testFirstPartTutorialUsesTheEditableDocumentAndNativeInspectionViews() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }

        func perform(_ step: TutorialStep, _ expected: TutorialAction, file: StaticString = #filePath, line: UInt = #line) throws {
            let action = try XCTUnwrap(step.action(in: document), file: file, line: line)
            XCTAssertEqual(action, expected, file: file, line: line)
            action.perform(in: document)
        }

        XCTAssertFalse(TutorialStep.sketch.isComplete(in: document))
        try perform(.sketch, .startSketch)
        XCTAssertTrue(TutorialStep.sketch.isComplete(in: document))
        try perform(.outline, .addRectangle)
        try await waitUntil { TutorialStep.outline.isComplete(in: document) && !document.isSolvingSketchDraft }
        try perform(.opening, .addCircle)
        try await waitUntil { TutorialStep.opening.isComplete(in: document) && !document.isSolvingSketchDraft }

        document.undo()
        XCTAssertFalse(TutorialStep.opening.isComplete(in: document))
        document.redo()
        XCTAssertTrue(TutorialStep.opening.isComplete(in: document))

        try perform(.extrude, .finishSketch)
        try await waitUntil { document.sketch == nil && !document.isWorking }
        try perform(.extrude, .previewExtrusion)
        try await waitUntil { document.canApplyPreview }
        XCTAssertTrue(document.part.bodies.isEmpty)
        try perform(.extrude, .applyExtrusion)
        XCTAssertTrue(TutorialStep.extrude.isComplete(in: document))

        let expectedVolume = (60 * 40 - Double.pi * 25) * 8
        XCTAssertEqual(try document.firstBody().scene.properties.volume, expectedVolume, accuracy: 1e-6)
        XCTAssertEqual(document.part.package.manifest.features.count, 2)
        let committed = document.part.package.manifest

        try perform(.blueprint, .showBlueprint)
        XCTAssertTrue(TutorialStep.blueprint.isComplete(in: document))
        try perform(.section, .showSection)
        XCTAssertEqual(document.viewportSection?.axis, .z)
        XCTAssertEqual(document.viewportSection?.offset, 4)
        XCTAssertTrue(TutorialStep.section.isComplete(in: document))
        XCTAssertEqual(document.part.package.manifest, committed)

        let reopened = try await saveAndReopenDocument(document, named: "Tutorial Plate.maccad").document
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, expectedVolume, accuracy: 1e-6)
        XCTAssertTrue(TutorialStep.outline.isComplete(in: reopened))
        XCTAssertTrue(TutorialStep.opening.isComplete(in: reopened))
        XCTAssertNil(reopened.viewportSection)
    }
}
