import AppKit
import ImageIO
import MacCadSketch
import XCTest
@testable import MacCad

final class StudioWorkspaceTests: XCTestCase {
    @MainActor func testStudioRetainsSettingsAcrossModelSwitchesAndResetsOnOpen() async throws {
        let service = geometry
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let source = examples.appendingPathComponent("03 Steel Bolt-Circle Flange.maccad")
        let document = try await openDocument(at: source, geometry: service)
        defer { document.cancelOperations() }
        let viewport = try DrawableViewport(document: document)
        viewport.frame.size = CGSize(width: 720, height: 510)
        viewport.drawableSize = viewport.frame.size
        document.blueprintSplit = 0.41
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.41)
        let uploads = viewport.meshUploadCount
        let baseline = document.part.package.manifest
        let geometryID = document.part.evaluationID
        let hadUndo = document.canUndo

        XCTAssertEqual(CommandSearch.Command.matching("Photo Studio", in: document).first, .studio)
        document.toggleStudio()
        document.studioSettings.lightRig = .warm
        document.studioSettings.exposure = 1.2
        document.studioSettings.backdrop = .sand
        document.studioSettings.showsGroundShadow = true
        document.studioSettings.showsAmbientOcclusion = true
        document.studioSettings.transparentPNG = true
        document.studioSettings.reflections = 55
        viewport.update(increasedContrast: false, light: false)
        XCTAssertEqual(viewport.meshUploadCount, uploads)
        let request = try document.imageExportRequest(for: .studio)
        guard case .solid(let snapshot) = request.content else { return XCTFail("Expected a native solid image.") }
        XCTAssertNil(snapshot.blueprintSplit)
        XCTAssertEqual(snapshot.studio, document.studioSettings)
        XCTAssertEqual(document.blueprintSplit, 0.41)

        let folder = try temporaryFolder()
        let output = folder.appendingPathComponent("Studio.png")
        await (try XCTUnwrap(document.exportImage(request, resolution: .viewport, to: output, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let bytes = try Data(contentsOf: output)
        let image = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(image, 0, nil)?.width, 720)
        document.studioSettings.reflections = 25
        XCTAssertNil(document.exportImage(request, resolution: .viewport, to: output, replacingExisting: true))
        XCTAssertEqual(try Data(contentsOf: output), bytes)

        let configured = document.studioSettings
        document.toggleStudio()
        XCTAssertNil(document.effectiveStudioSettings)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: document.blueprintSplit)
        XCTAssertEqual(viewport.meshUploadCount, uploads)
        document.toggleStudio()
        XCTAssertEqual(document.effectiveStudioSettings, configured)
        XCTAssertEqual(document.part.package.manifest, baseline)
        XCTAssertEqual(document.part.evaluationID, geometryID)
        XCTAssertEqual(document.canUndo, hadUndo)

        document.studioSettings.transparentPNG = false
        viewport.update(increasedContrast: false, light: false)
        let opaque = try document.imageExportRequest(for: .studio)
        let photo = folder.appendingPathComponent("Bolt Circle in Studio.png")
        await (try XCTUnwrap(document.exportImage(opaque, resolution: .hd, to: photo, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let attachment = XCTAttachment(contentsOfFile: photo)
        attachment.name = "Warm Workshop bolt circle with ambient occlusion"
        attachment.lifetime = .keepAlways
        add(attachment)

        await document.openCopy(document.part.package).value
        XCTAssertFalse(document.showsStudio)
        XCTAssertEqual(document.studioSettings, StudioSettings())
    }
}
