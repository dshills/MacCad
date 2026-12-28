import SwiftUI
import XCTest
@testable import MacCad

final class ScriptStudioTests: XCTestCase {
    // UI-42, MOD-170, SCR-02, SCR-06. Proposals never execute a script or change a solid.
    @MainActor func testFieldKitReviewRequiresExplicitPreviewAndApply() async throws {
        let (doc,_) = try await openExampleDocument("385 Bronica Field Kit")
        defer { doc.cancelOperations() }
        let original = doc.part.package.manifest
        let recipe = try XCTUnwrap(original.scriptRecipe)
        let kit = try XCTUnwrap(ScanStudio.FieldKit(recipe))
        XCTAssertNil(ScanStudio.FieldKit(source:recipe.source+"\n# other model", values:[:]))
        XCTAssertNil(ScanStudio.FieldKit(source:recipe.source, values:["gap":0.01]))
        let api = MacCadMCP(application:Application())
        var images: [Data] = []
        let answer = try await api.scanStudio(.init(values:[
            "action":"measureRim","revision":original.revision,"useKitValues":true,"clearanceMM":0.50
        ]),in:doc,pngs:&images)
        let values = try XCTUnwrap(answer["scriptValues"] as? [MacCadMCP.Object])
        XCTAssertNil(doc.mcpScriptStudio)
        let studio = ScriptStudio(document:doc)
        XCTAssertFalse(studio.previewOnOpen)
        XCTAssertFalse(studio.canApply)
        let preview = try await api.scriptStudio(.init(values:[
            "action":"preview","revision":original.revision,"values":values
        ]),in:doc).0
        XCTAssertEqual(doc.part.package.manifest.revision,original.revision)
        XCTAssertEqual(doc.part.package.manifest.scriptRecipe,recipe)
        let review = try XCTUnwrap(preview["reviewID"] as? String)
        let active = try XCTUnwrap(doc.mcpScriptStudio)
        for key in ScanStudio.FieldKit.Key.allCases {
            let control = try XCTUnwrap(active.controls.first { $0.name == key.rawValue })
            XCTAssertEqual(control.min,key.spec.limits.lowerBound)
            XCTAssertEqual(control.max,key.spec.limits.upperBound)
            XCTAssertEqual(control.value,key == .gap ? 0.5 : kit[key])
        }
        _ = try await api.scriptStudio(.init(values:[
            "action":"apply","revision":original.revision,"reviewID":review
        ]),in:doc)
        let updated = try XCTUnwrap(ScanStudio.FieldKit(doc.part.package.manifest.scriptRecipe))
        var request = ScanStudio()
        updated.load(into:&request)
        let study = try XCTUnwrap(original.scanStudy)
        let proposal = try request.fitPlan(XCTUnwrap(study.scan),study:study)
        XCTAssertEqual(proposal.openingMM.x,96.37,accuracy:1e-8)
        XCTAssertEqual(proposal.openingMM.y,82.08,accuracy:1e-8)
        XCTAssertEqual(proposal.clearance.samples,280)
        request.depthMM = 20
        XCTAssertThrowsError(try updated.proposed(request,plan:proposal))
        doc.undo()
        XCTAssertEqual(doc.part.package.manifest.scriptRecipe,recipe)
    }

    // SCR-02. A quoted or commented call must never override the real signature.
    func testVocabularyWithUnicodeAndCommentedCalls() {
        let source = "print('📐 # Gear(12)') # show(part)\nwidth = parameter('width', 40, 30, 80, 1)" as NSString
        let tokens = ScriptVocabulary.tokens.matches(in: source as String, range: NSRange(location: 0, length: source.length))
        XCTAssertEqual(tokens.map { source.substring(with: $0.range) }.filter { ScriptVocabulary.signatures[$0] != nil },
                       ["print", "parameter"])
        XCTAssertEqual(ScriptVocabulary.suggestions("boL"), ["BoltCircle"])
    }

    // SCR-02. Exercise the snippets through the same path as Preview.
    @MainActor func testTemplatesPreviewWithoutCommitting() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let studio = ScriptStudio(document: doc)
        for template in [ScriptVocabulary.gear, ScriptVocabulary.spacer] {
            studio.source = template
            studio.values.removeAll()
            studio.invalidate()
            await studio.preview()
            XCTAssertTrue(studio.canApply, studio.status)
            XCTAssertNotNil(studio.after, studio.status)
            XCTAssertFalse(studio.controls.isEmpty)
            XCTAssertTrue(doc.part.package.manifest.bodies.isEmpty)
        }
    }

    // SCR-02. Regenerate the guide from the actual native sheet offscreen.
    @MainActor func testNativeFabricaPreview() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MACCAD_SCRIPT_CAPTURE"] == "1", "Opt-in native guide capture.")
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let studio = ScriptStudio(document: doc)
        try studio.load("Fabrica")
        studio.previewOnOpen = true
        let size = CGSize(width: 1180, height: 765)
        let sheet = ScriptStudioSheet(document: doc, close: {}, studio: studio)
        let host = NSHostingView(rootView: sheet.frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)).environment(\.colorScheme, .dark))
        let origin = NSPoint(x: -23000, y: -23000)
        let panel = NSPanel(contentRect: CGRect(origin: origin, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        panel.contentView = host
        panel.appearance = NSAppearance(named: .darkAqua)
        panel.setFrameOrigin(origin)
        panel.orderBack(nil)
        defer { panel.close() }
        try await waitUntil(iterations: 10000) { studio.after != nil || studio.errorLine != nil }
        XCTAssertTrue(studio.canApply, studio.status)
        XCTAssertFalse(studio.controls.isEmpty)
        XCTAssertTrue(doc.part.package.manifest.bodies.isEmpty)
        try await Task.sleep(for: .milliseconds(300))
        host.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        try png.write(to: repoRoot.appendingPathComponent("docs/screenshots/fabrica-script-studio.png"), options: .atomic)
    }
}
