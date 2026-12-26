import AppKit
import XCTest
@testable import MacCad

final class LearningHelpTests: XCTestCase {
    func testTaskSearchRanksIntentAndSupportsIncompleteWords() {
        for (query, expected) in [
            ("How do I hollow out a solid?", "shell"), ("BOLT CIRC", "hole"), ("round corners", "round"),
            ("How do I cut holes in a plate?", "hole"), ("change color", "appearance"),
            ("see inside", "section"), ("3D sketch", "spatial"), ("play a drive", "motion"),
            ("shape study", "portofino"), ("G2", "seabird"), ("sculpt", "levante"), ("reverse engineer", "brezza"),
            ("linkage study", "leonardo"), ("ornithopter", "leonardo"),
            ("sketch on face", "pick-face"), ("engrave text", "pick-face"),
            ("MacPoly Live Link", "macpoly"), ("headless", "mcp"),
            ("shop drawing pdf", "drawing"), ("keyboard shortcuts", "shortcuts")
        ] {
            XCTAssertEqual(LearningHelp.search(query).first?.id, expected, query)
        }
        XCTAssertTrue(LearningHelp.search("unknownxyz").isEmpty)
        XCTAssertEqual(LearningHelp.search("  "), LearningHelp.articles)
    }

    func testRecoveryExplainsTheMissingPickOrTheFailedOperation() throws {
        let hole = try XCTUnwrap(LearningHelp.article("hole"))
        XCTAssertEqual(LearningHelp.suggestion(hole, for: "Select a planar face to place the hole."), hole.steps.first)
        let extrude = try XCTUnwrap(LearningHelp.article("extrude"))
        XCTAssertEqual(LearningHelp.suggestion(extrude, for: "The cut is empty."), extrude.recovery.last)
    }

    func testEveryTopicCanOpenOfflineAndEveryToolHasHelp() throws {
        XCTAssertEqual(Set(LearningHelp.articles.map(\.id)).count, LearningHelp.articles.count)
        for kind in ModelCommand.Kind.allCases {
            let article = try XCTUnwrap(LearningHelp.article(LearningHelp.topic(for: kind)), kind.rawValue)
            XCTAssertFalse(article.recovery.isEmpty, kind.rawValue)
            XCTAssertEqual(LearningHelp.search(kind.rawValue).first?.id, article.id, kind.rawValue)
        }
        for article in LearningHelp.articles {
            let url = try XCTUnwrap(Bundle.main.url(forResource: article.illustration, withExtension: nil, subdirectory: "HelpMedia"), article.id)
            XCTAssertNotNil(NSImage(contentsOf: url), article.id)
            if let number = article.example { XCTAssertNotNil(LearningGallery.shared.example(number), article.id) }
        }
    }

    @MainActor func testContextReflectsEditingWithoutChangingTheDraft() throws {
        let document = try makeDocument()
        XCTAssertEqual(LearningHelp.context(document).id, "workspace")
        document.linkageOpen = true
        XCTAssertEqual(LearningHelp.context(document).id, "leonardo")
        document.linkageOpen = false
        document.beginSketch()
        XCTAssertEqual(LearningHelp.context(document).id, "sketch"); XCTAssertNotNil(document.sketch)
    }
}
