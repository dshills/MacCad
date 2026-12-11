import AppKit
import ImageIO
import MacCadSketch
import XCTest
@testable import MacCad

final class ImageExportWorkflowTests: XCTestCase {
    @MainActor func testSelectedPartAndCurrentViewportExportPreserveTheLiveScene() async throws {
        let service = geometry
        let examples = fixtures.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Examples")
        let source = examples.appendingPathComponent("03 Steel Bolt-Circle Flange.maccad")
        let document = try await openDocument(at: source, geometry: service)
        defer { document.cancelOperations() }
        let body = try XCTUnwrap(document.part.bodies.first)
        let viewport = try DrawableViewport(document: document)
        viewport.frame.size = CGSize(width: 760, height: 520)
        viewport.drawableSize = viewport.frame.size
        document.selectBody(body.id)
        viewport.update(increasedContrast: false, light: false)
        let manifest = document.part.package.manifest
        let camera = document.camera
        let directory = try temporaryFolder()
        let selected = try document.imageExportRequest(for: .selectedPart)
        let output = directory.appendingPathComponent("Part.png")
        await (try XCTUnwrap(document.exportImage(selected, resolution: .viewport, to: output, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(image, 0, nil)?.width, 760)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(image, 0, nil)?.height, 520)
        XCTAssertEqual(document.part.package.manifest, manifest)
        XCTAssertEqual(document.camera, camera)
        XCTAssertEqual(document.selectedBody, body.id)

        let published = try Data(contentsOf: output)
        let view = try document.imageExportRequest(for: .viewport)
        document.blueprintSplit = 0.37
        XCTAssertNil(document.exportImage(view, resolution: .viewport, to: output, replacingExisting: true))
        XCTAssertNotNil(document.error)
        XCTAssertEqual(try Data(contentsOf: output), published)
        viewport.update(increasedContrast: false, light: false, blueprintSplit: 0.37)
        let compared = try document.imageExportRequest(for: .viewport)
        let comparison = directory.appendingPathComponent("Bolt Circle Blueprint.png")
        await (try XCTUnwrap(document.exportImage(compared, resolution: .hd, to: comparison, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let splitImage = try XCTUnwrap(CGImageSourceCreateWithURL(comparison as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(splitImage, 0, nil)?.width, 1920)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(splitImage, 0, nil)?.height, 1080)
        for (url, name) in [(output, "Isolated bolt circle"), (comparison, "Bolt circle Blueprint")] {
            let attachment = XCTAttachment(contentsOfFile: url)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }

    @MainActor func testSolvedSketchExportGoesThroughTheCoordinatedImageCommand() async throws {
        let service = geometry
        let (history, _, _) = try await makeStockHistory(size: Point2(10, 8), thickness: 3, dimensioned: true, geometry: service)
        let document = try await openDocument(copyOf: history.current.package, geometry: service)
        defer { document.cancelOperations() }
        let sketch = try XCTUnwrap(document.part.package.manifest.features.first)
        document.selectFeature(sketch.id)
        let request = try document.imageExportRequest(for: .sketch)
        let output = try temporaryFolder().appendingPathComponent("Sketch.png")
        let manifest = document.part.package.manifest
        await (try XCTUnwrap(document.exportImage(request, resolution: .viewport, to: output, replacingExisting: false))).value
        XCTAssertNil(document.error)
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(output as CFURL, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(image, 0, nil)?.width, 1800)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(image, 0, nil)?.height, 1320)
        XCTAssertEqual(document.selectedFeature, sketch.id)
        XCTAssertEqual(document.part.package.manifest, manifest)
        let attachment = XCTAttachment(contentsOfFile: output)
        attachment.name = "Annotated sketch"
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
