import CoreGraphics
import Foundation
import ImageIO
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class TimelineBuildStoryTests: XCTestCase {
    @MainActor func testNativeHoleProofAndDepthTestedImagesStopAtSelectedFeature() async throws {
        let fixture = try await makeFixture()
        let original = fixture.history.current.package.manifest
        let stockVolume = 40.0 * 24 * 8
        let story = try await TimelineBuildStory.build(part: fixture.history.current, featureID: fixture.hole.id)
        XCTAssertEqual(story.before.bodyCount, 1)
        XCTAssertEqual(story.before.solidCount, 1)
        XCTAssertEqual(story.after.bodyCount, 1, "Later stock must stay out of the story.")
        XCTAssertEqual(story.after.solidCount, 1)
        XCTAssertEqual(story.before.volume, stockVolume, accuracy: 1e-6)
        XCTAssertEqual(story.volumeChange, -72 * .pi, accuracy: 1e-6)
        XCTAssertEqual(story.changedCount, 1)
        XCTAssertEqual(story.addedCount, 0)
        XCTAssertEqual(story.removedCount, 0)
        XCTAssertEqual(fixture.history.current.package.manifest, original)

        let before = try Pixels(story.beforeImage), after = try Pixels(story.afterImage)
        XCTAssertEqual(try before.occupiedBounds(), try after.occupiedBounds())
        XCTAssertEqual(before.pixel(x: 54, y: 75), before.pixel(x: 75, y: 87))
        let hole = after.pixel(x: 54, y: 75), top = after.pixel(x: 75, y: 87)
        XCTAssertEqual(hole.w, 255, "The bore should show an interior wall at the isometric viewing angle.")
        XCTAssertLessThan(Double(hole.z), Double(top.z) * 0.78, "The bore center should show the shaded wall below the top plane.")
        XCTAssertGreaterThan(Int(top.z), Int(top.x) * 2, "The changed body should appear cyan.")

        try await setParameters([try boreParameter("8 mm")], in: fixture.history, checkDownstream: true)
        let edited = try await TimelineBuildStory.build(part: fixture.history.current, featureID: fixture.hole.id)
        XCTAssertEqual(edited.volumeChange, -128 * .pi, accuracy: 1e-6)
        XCTAssertNotEqual(edited.afterImage, story.afterImage)
    }

    @MainActor func testEmptyFrameAndRigidMoveUseOneScaleAndCorrectIsometricOrientation() async throws {
        let fixture = try await makeFixture()
        let part = fixture.history.current
        let created = try await TimelineBuildStory.build(part: part, featureID: fixture.extrusion.id)
        XCTAssertEqual(created.before, .init(bodyCount: 0, solidCount: 0, volume: 0))
        XCTAssertNil(created.beforeImage)
        XCTAssertNotNil(created.afterImage)
        XCTAssertEqual(created.addedCount, 1)

        let moved = try await TimelineBuildStory.build(part: part, featureID: fixture.move.id)
        XCTAssertEqual(moved.before.solidCount, 1)
        XCTAssertEqual(moved.after.solidCount, 1)
        XCTAssertEqual(moved.changedCount, 1)
        XCTAssertEqual(moved.volumeChange, 0, accuracy: 1e-6)
        let before = try Pixels(moved.beforeImage).occupiedBounds(), after = try Pixels(moved.afterImage).occupiedBounds()
        XCTAssertEqual(before.width, after.width, accuracy: 1)
        XCTAssertEqual(before.height, after.height, accuracy: 1)
        XCTAssertGreaterThan(after.minX - before.minX, 25, "+X should shift the native silhouette right.")
        XCTAssertGreaterThan(after.minY - before.minY, 14, "+X should shift the native silhouette down.")

        let stock = try XCTUnwrap(part.bodies(before: fixture.hole.id).first)
        let removed = try await PartLibraryThumbnail.renderStory(before: [stock.scene.mesh], after: [])
        XCTAssertNotNil(removed.before)
        XCTAssertNil(removed.after)
    }

    @MainActor func testNativeUnionReportsTheConsumedBodySeparatelyFromTheChangedStock() async throws {
        let history = makeHistory()
        let (stock, _) = try await makeStock(in: history, size: Point2(20, 12), thickness: 6)
        let (_, toolExtrusion) = try await makeStock(in: history, size: Point2(8, 5), origin: Point2(16, 2), thickness: 6)
        let tool = try bodyFor(toolExtrusion.id, in: history)
        let join = try await add(.boolean(.union), inputs: [.target(stock.version), .tool(tool.version)], to: history)
        let story = try await TimelineBuildStory.build(part: history.current, featureID: join.id)
        XCTAssertEqual(story.before.bodyCount, 2)
        XCTAssertEqual(story.before.solidCount, 2)
        XCTAssertEqual(story.after.bodyCount, 1)
        XCTAssertEqual(story.after.solidCount, 1)
        XCTAssertEqual(story.changedCount, 1)
        XCTAssertEqual(story.removedCount, 1)
        XCTAssertEqual(story.addedCount, 0)
        XCTAssertEqual(story.volumeChange, -4 * 5 * 6, accuracy: 1e-6)
    }

    @MainActor func testNativeSuppressionMissingStepAndCancellationAreExplicit() async throws {
        let fixture = try await makeFixture()
        let history = fixture.history
        try await edit(history, deletingOrSuppressing: fixture.hole.id) { package in
            let index = try XCTUnwrap(package.manifest.features.firstIndex { $0.id == fixture.hole.id })
            package.manifest.features[index].enabled = false
        }
        let suppressed = history.current
        do {
            _ = try await TimelineBuildStory.build(part: suppressed, featureID: fixture.hole.id)
            XCTFail("A suppressed step must report why it makes no change.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("suppressed")) }

        let diagnostic = try XCTUnwrap(suppressed.states[fixture.move.id]?.message)
        do {
            _ = try await TimelineBuildStory.build(part: suppressed, featureID: fixture.move.id)
            XCTFail("A blocked native step must not render an apparent success.")
        } catch { XCTAssertEqual(error.localizedDescription, diagnostic) }

        do {
            _ = try await TimelineBuildStory.build(part: suppressed, featureID: CADID())
            XCTFail("An absent feature must not use the current top-level model.")
        } catch { XCTAssertTrue(error.localizedDescription.contains("no longer")) }

        let featureID = fixture.extrusion.id
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await TimelineBuildStory.build(part: suppressed, featureID: featureID)
        }
        do {
            _ = try await cancelled.value
            XCTFail("An already cancelled preview must not return images.")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    private struct Fixture {
        let history: PartHistory
        let extrusion: Feature
        let hole: Feature
        let move: Feature
    }

    @MainActor private func makeFixture() async throws -> Fixture {
        let history = makeHistory()
        try await setParameters([try boreParameter("6 mm")], in: history)
        let (stock, extrusion) = try await makeStock(in: history, size: Point2(40, 24), thickness: 8)
        let face = try await stock.topFace(at: 8, geometry: geometry)
        let settings = try HoleParameters(frame: SketchFrame(.xy), center: Point2(9, 7), diameter: 6, depth: .throughAll)
        let formula = try ParameterFormula("bore_diameter", unit: .mm)
        let (drilled, hole) = try await addBody(.hole(settings), inputs: [.target(stock.version), .face(stock.version, face.key)],
                                               name: "Bore near the left corner", expressions: [.init(field: .diameter, formula: formula)],
                                               to: history)
        let move = try await add(.transform(.init(translation: SIMD3(18, 0, 0))), inputs: [.target(drilled.version)], to: history)
        _ = try await makeStock(in: history, size: Point2(4, 3), origin: Point2(-60, 11), thickness: 2)
        return Fixture(history: history, extrusion: extrusion, hole: hole, move: move)
    }

    private func boreParameter(_ formula: String) throws -> DocumentParameter {
        .init(name: "bore_diameter", kind: .length, formula: try ParameterFormula(formula, unit: .mm))
    }

    private struct Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init(_ data: Data?) throws {
            let png = try XCTUnwrap(data)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(png as CFData, nil))
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            width = image.width; height = image.height
            var storage = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let info = CGBitmapInfo.byteOrder32Big.union(CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue))
            try storage.withUnsafeMutableBytes { buffer in
                let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                                      bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                                      bitmapInfo: info.rawValue))
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            bytes = storage
        }

        func pixel(x: Int, y: Int) -> SIMD4<UInt8> {
            let index = (y * width + x) * 4
            return SIMD4(bytes[index], bytes[index + 1], bytes[index + 2], bytes[index + 3])
        }

        func occupiedBounds() throws -> CGRect {
            var left = width, right = -1, top = height, bottom = -1
            for y in 0..<height {
                for x in 0..<width where pixel(x: x, y: y).w > 0 {
                    left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                }
            }
            let bounds = left <= right && top <= bottom ? CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1) : nil
            return try XCTUnwrap(bounds, "Expected a rendered solid.")
        }
    }
}
