import SwiftUI
import XCTest
@testable import MacCad

final class ScriptStudioTests: XCTestCase {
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
