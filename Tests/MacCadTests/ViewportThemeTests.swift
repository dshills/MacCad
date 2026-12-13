import AppKit
import MetalKit
import XCTest
@testable import MacCad

final class ViewportThemeTests: XCTestCase {
    @MainActor func testRecoloringTheModelKeepsGeometryAndOutputAppearance() async throws {
        let source = fixtures.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Examples/03 Steel Bolt-Circle Flange.maccad")
        let document = try await openDocument(at: source, geometry: geometry)
        defer { document.cancelOperations() }
        let body = try XCTUnwrap(document.visibleGeometry.first)
        document.selectBody(body.id)
        let viewport = try DrawableViewport(document: document)
        viewport.frame.size = CGSize(width: 640, height: 480)
        viewport.drawableSize = viewport.frame.size
        viewport.update(increasedContrast: false, light: false)
        let baseline = viewport.clearColor
        let uploads = viewport.meshUploadCount
        let manifest = document.part.package.manifest
        let camera = document.camera
        let selection = viewport.highlightedBodyIndices

        // Switching between two dark themes must repaint even without a scheme change.
        for theme in [WorkspaceTheme.titanium, .midnight, .parchment, .highContrast] {
            viewport.update(increasedContrast: false, light: false, theme: theme)
            let clear = viewport.clearColor
            XCTAssertEqual(SIMD3(Float(clear.red), Float(clear.green), Float(clear.blue)),
                           WorkspaceStyle(theme: theme, light: false).paperRGB)
            XCTAssertEqual(viewport.highlightedBodyIndices, selection)
            XCTAssertFalse(try viewport.pngSnapshot().light)
            XCTAssertFalse(try viewport.pngSnapshot(selected: body).light)
        }
        document.blueprintSplit = 0.5
        viewport.update(increasedContrast: false, light: false, theme: .parchment, blueprintSplit: 0.5)
        XCTAssertEqual(viewport.clearColor.red, baseline.red)
        XCTAssertEqual(try viewport.pngSnapshot().blueprintSplit, 0.5)
        document.toggleStudio()
        viewport.update(increasedContrast: false, light: false, theme: .parchment)
        XCTAssertEqual(viewport.clearColor.red, baseline.red)
        XCTAssertEqual(try viewport.pngSnapshot().studio, document.studioSettings)
        XCTAssertEqual(viewport.meshUploadCount, uploads)
        XCTAssertEqual(document.part.package.manifest, manifest)
        XCTAssertEqual(document.camera, camera)
    }
}
