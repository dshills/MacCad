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

extension LearningHelpTests {
    // UI-40. A delayed sheet request must never jump to another document.
    @MainActor func testFieldFitRouteStaysOnItsOriginatingDocument() async throws {
        let app = try XCTUnwrap(NSApp.delegate as? Application)
        let owner = try app.mcpNewWindow()
        let window = try XCTUnwrap(owner.window)
        defer {
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            owner.close()
        }
        let unrelated = try makeDocument()
        app.performCenterRoute("Field Fit", for: unrelated)
        XCTAssertNil(window.attachedSheet)
        let doc = owner.sceneDocument
        let before = doc.part.evaluationID
        app.performCenterRoute("Field Fit", for: doc)
        let panel = try XCTUnwrap(window.attachedSheet)
        XCTAssertEqual(panel.title, "Scan Studio")
        app.performCenterRoute("Script Studio", for: doc)
        XCTAssertTrue(window.attachedSheet === panel)
        XCTAssertEqual(doc.part.evaluationID, before)
    }

    // UI-04, UI-05, UI-40. Exercise names must be discoverable, including while the palette is presented.
    @MainActor func testCenterCoversNativeMenusAndKeepsToolsInContext() async throws {
        typealias Command = CommandSearch.Command
        let app = try XCTUnwrap(NSApp.delegate as? Application)
        let (kit, _) = try await openExampleDocument("385 Bronica Field Kit")
        defer { kit.cancelOperations() }
        kit.showCommandSearch()
        XCTAssertTrue(kit.commandSearch)
        let commands = Command.matching("", in: kit)
        XCTAssertEqual(Set(commands).count, commands.count)
        let titles = Set(commands.map(\.title))
        for name in app.centerTitles { XCTAssertTrue(titles.contains(name), name) }
        for (query, tool) in [("script", Command.scriptStudio), ("Python", .scriptStudio),
                              ("scan", .scanStudio), ("field fit", .fieldFit), ("concept studio", .conceptStudio),
                              ("USDZ", .menu("Export USDZ")), ("gallery", .menu("Example Gallery")),
                              ("iPhone AR", .menu("Export for iPhone AR")), ("drawing verification", .menu("Verify Drawing")),
                              ("compare revisions", .menu("Design History")), ("engineering toolbox", .menu("Engineering Toolbox")),
                              ("parameters", .menu("Parameters")), ("photo references", .menu("Photo References"))] {
            XCTAssertEqual(Command.search(query, in: kit).defaultCommand, tool, query)
            XCTAssertNotNil(tool.menuPath, query)
        }
        XCTAssertEqual(Command.matching("script", in: kit), [.scriptStudio])
        XCTAssertEqual(Command.search("Field Fit", in: kit, area: .analyze).defaultCommand, .fieldFit)
        XCTAssertTrue(Command.search("Field Fit", in: kit, area: .present).rows.isEmpty)
        let areas = CommandArea.allCases.map { Command.search("", in: kit, area: $0).rows.map(\.command) }
        XCTAssertTrue(areas.allSatisfy { !$0.isEmpty })
        XCTAssertEqual(Set(areas.flatMap { $0 }), Set(commands))
        let blank = try makeDocument()
        blank.showCommandCenter(area: .design)
        XCTAssertEqual(blank.commandArea, .design)
        let blocked = Command.search("Concept Studio", in: blank)
        XCTAssertNil(blocked.defaultCommand)
        XCTAssertNotNil(blocked.rows.first?.prerequisite)
        Command.conceptStudio.run(in: blank)
        XCTAssertTrue(blank.commandSearch)
        XCTAssertTrue(blank.recentCommands.isEmpty)
    }

    func testStudioLessonsResolveExactNames() {
        for (name, article) in [("Field Fit","field-fit"), ("Script Studio","script-studio"), ("python","script-studio"),
                                ("Scan Studio","scan-studio"), ("Concept Studio","concept-studio"),
                                ("iPhone AR","review-export"), ("USDZ","review-export"), ("gallery","command-center")] {
            XCTAssertEqual(LearningHelp.search(name).first?.id, article, name)
        }
    }
}
