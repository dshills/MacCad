import XCTest
@testable import MacCad

final class LearningTourTests: XCTestCase {
    @MainActor
    func testDismissAndResumeWithoutReplayingCommandsOrLosingDraft() throws {
        let suite = "LearningTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tours = LearningTours(defaults: defaults)
        let plate = try makeDocument(), other = try makeDocument()
        defer { plate.cancelOperations(); other.cancelOperations() }

        tours.start(.firstPart, in: plate)
        XCTAssertThrowsError(try tours.control("next", in: plate))
        XCTAssertThrowsError(try tours.control("back", in: plate))
        try tours.control("perform", in: plate)
        let sketch = try XCTUnwrap(plate.sketch?.id)
        try tours.control("next", in: plate)
        XCTAssertEqual(tours.status(in: plate)["step"] as? Int, 2)
        try tours.control("pause", in: plate)
        XCTAssertFalse(tours.isActive(in: plate))
        XCTAssertNil(tours.target(in: plate))
        XCTAssertThrowsError(try tours.control("perform", in: plate))
        XCTAssertFalse(tours.dismiss(in: other))
        XCTAssertTrue(tours.dismiss(in: plate))
        XCTAssertFalse(tours.dismiss(in: plate))
        XCTAssertTrue(tours.canResume(.firstPart, in: plate))
        try tours.control("resume", in: plate)
        XCTAssertEqual(plate.sketch?.id, sketch)
        XCTAssertEqual(tours.target(in: plate), "Precision")
        try tours.control("skip", in: plate)
        try tours.control("back", in: plate)
        tours.remove(in: plate)
        XCTAssertNil(tours.sessionTour(in: plate))

        let reopened = LearningTours(defaults: defaults)
        reopened.start(.firstPart, in: other, resume: true)
        XCTAssertEqual(reopened.savedStep(for: .firstPart), 1)
        XCTAssertNil(other.sketch)
        XCTAssertEqual(reopened.status(in: other)["actionTitle"] as? String, TutorialAction.startSketch.title)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(reopened.status(in: other)))
        try reopened.control("restart", in: other)
        for _ in LearningTour.firstPart.steps { try reopened.control("skip", in: other) }
        XCTAssertNil(reopened.savedStep(for: .firstPart))
        XCTAssertFalse(reopened.canResume(.firstPart, in: other))
    }

    @MainActor
    func testSkippingTheOpeningAllowsExtrudingTheUsersProfile() async throws {
        let document = try makeDocument()
        defer { document.cancelOperations() }
        TutorialAction.startSketch.perform(in: document)
        TutorialAction.addRectangle.perform(in: document)
        try await waitUntil { TutorialStep.outline.isComplete(in: document) && !document.isSolvingSketchDraft }
        let extrude = LearningTour.firstPart.steps[TutorialStep.extrude.rawValue]
        let offer = try XCTUnwrap(extrude.offer(in: document))
        XCTAssertEqual(offer.title, TutorialAction.finishSketch.title)
        XCTAssertFalse(TutorialStep.opening.isComplete(in: document))
    }

    func testTourActionTargetsExistInBundledExamples() throws {
        let gallery = LearningGallery.shared
        for tour in LearningTour.allCases {
            guard let id = tour.exampleNumber else { continue }
            let item = try XCTUnwrap(gallery.example(id))
            let data = try Data(contentsOf: gallery.modelURL(item).appendingPathComponent("manifest.json"))
            let model = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            func includes(_ key: String, _ name: String) -> Bool {
                (model[key] as? [[String: Any]])?.contains { $0["name"] as? String == name } == true
            }
            for step in tour.steps {
                switch step.action {
                case .view(let name): XCTAssertTrue(includes("savedCameraViews", name), step.title)
                case .body(let name): XCTAssertTrue(includes("bodies", name), step.title)
                case .feature(let name): XCTAssertTrue(includes("features", name), step.title)
                case .runLinkage:
                    let graph = try XCTUnwrap(model["mechanism"] as? [String: Any])
                    let study = try XCTUnwrap(graph["study"] as? [String: Any])
                    XCTAssertEqual(study["steps"] as? Int, 120)
                    XCTAssertEqual(study["rpm"] as? Int, 15)
                    let drives = try XCTUnwrap(study["drivers"] as? [[String: Any]])
                    XCTAssertEqual(drives.compactMap { $0["ratio"] as? Int }, [1,-3,1,1,3,-3,-3,1])
                    let cams = drives.compactMap { $0["cam"] as? [String:Int] }
                    XCTAssertEqual(cams.compactMap { $0["liftDegrees"] }, [-25,25,8])
                case .parameters where tour == .leonardo: XCTAssertTrue(includes("parameters","wing_span"))
                case .cycle, .bump: XCTAssertNotNil(model["suspension"], step.title)
                case .play, .pose, .motor: XCTAssertNotNil(model["motorDrive"], step.title)
                default: break
                }
            }
        }
    }
}
