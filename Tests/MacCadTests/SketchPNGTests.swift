import CoreGraphics
import Foundation
import ImageIO
import MacCadSketch
import UniformTypeIdentifiers
import XCTest
@testable import MacCad
@testable import MacCadCore

final class SketchPNGTests: XCTestCase {
    @MainActor func testAuthoredCurvesAndVisibleAnnotationsReachAnOpaquePNG() async throws {
        let line = SketchEntity(.line(Point2(-42, -27), Point2(-2, -27)))
        let upright = SketchEntity(.line(Point2(-42, -27), Point2(-42, 1)))
        let circle = SketchEntity(.circle(center: Point2(36, 14), radius: 8))
        let arc = SketchEntity(.arc(center: Point2(15, 35), radius: 11, startAngle: .pi / 3, sweep: -1.5 * .pi))
        let spline = SketchEntity(.spline(start: Point2(-25, 18), control1: Point2(-28, 44), control2: Point2(-3, 44), end: Point2(1, 20)))
        let connector = SketchEntity(.line(Point2(11, -19), Point2(43, -19)), construction: true)
        let length = SketchConstraint(.length, [SketchRef(line.id, .entity)], .scalar(40))
        let radius = SketchConstraint(.radius, [SketchRef(circle.id, .entity)], .scalar(8))
        let angle = SketchConstraint(.angle, [SketchRef(line.id, .entity), SketchRef(upright.id, .entity)], .scalar(.pi / 2))
        let relation = SketchConstraint(.horizontal, [SketchRef(connector.id, .entity)])
        let projectionLock = SketchConstraint(.fixPoint, [SketchRef(connector.id, .start)], .point(Point2(11, -19)))
        let draft = SketchDraft(entities: [line, upright, circle, arc, spline, connector],
                                constraints: [length, radius, angle, relation, projectionLock])
        let source = SketchPNG.Source(draft: draft, unit: .cm, projectedEntities: [connector.id])

        let output = try await SketchPNG.render(source, width: 900, height: 640)
        XCTAssertEqual(output.entityCount, 6)
        XCTAssertEqual(output.width, 900)
        XCTAssertEqual(output.height, 640)
        XCTAssertEqual(output.unplacedAnnotationCount, 0)
        XCTAssertEqual(output.annotations.first { $0.id == length.id }?.label, "4 cm")
        XCTAssertEqual(output.annotations.first { $0.id == radius.id }?.label, "R0.8 cm")
        XCTAssertEqual(output.annotations.first { $0.id == angle.id }?.label, "90°")
        XCTAssertEqual(output.annotations.first { $0.id == relation.id }?.label, "H")
        XCTAssertFalse(output.annotations.contains { $0.id == projectionLock.id })
        XCTAssertEqual(source.draft, draft)

        let image = try decode(output.data)
        XCTAssertEqual(image.width, output.width)
        XCTAssertEqual(image.height, output.height)
        let annotatedPixels = try rgba(image)
        XCTAssertEqual(Array(annotatedPixels.prefix(4)), [255, 255, 255, 255])
        var unannotated = draft
        unannotated.constraints = []
        let clean = try await SketchPNG.render(.init(draft: unannotated, unit: .cm, projectedEntities: [connector.id]),
                                               width: 900, height: 640)
        let plainPixels = try rgba(decode(clean.data))
        let colorChanges = stride(from: 0, to: annotatedPixels.count, by: 4).count {
            annotatedPixels[$0] != plainPixels[$0] || annotatedPixels[$0 + 1] != plainPixels[$0 + 1]
                || annotatedPixels[$0 + 2] != plainPixels[$0 + 2]
        }
        XCTAssertGreaterThan(colorChanges, 200)
        XCTAssertGreaterThan(stride(from: 0, to: plainPixels.count, by: 4).count { plainPixels[$0] < 170 }, 800)
    }

    @MainActor func testFitsDistantConstructionOnlyGeometryAndKeepsItsDashes() async throws {
        let guide = SketchEntity(.line(Point2(84_000, -72_000), Point2(84_010, -72_000)), construction: true)
        let output = try await SketchPNG.render(.init(draft: SketchDraft(entities: [guide]), unit: .mm), width: 600, height: 420)
        let pixels = try rgba(decode(output.data))
        let y = output.height / 2
        let dark = (0..<output.width).map { x in
            (y - 1...y + 1).contains { pixels[4 * ($0 * output.width + x)] < 190 }
        }
        XCTAssertEqual(dark.first, false)
        XCTAssertEqual(dark.last, false)
        XCTAssertGreaterThan(dark.count { $0 }, 100)
        XCTAssertGreaterThan(zip(dark, dark.dropFirst()).count { $0 != $1 }, 30)
        XCTAssertTrue(output.annotations.isEmpty)
    }

    @MainActor func testCrowdedDimensionsUseTheFooterAndReportWhichLabelsDidNotFit() async throws {
        let span = SketchEntity(.line(Point2(-200, -50), Point2(200, 50)))
        let short = (0..<7).map { index in
            SketchEntity(.line(Point2(0, Double(index)), Point2(0.04 + Double(index) * 0.01, Double(index))))
        }
        let measurements = short.enumerated().map { index, curve in
            SketchConstraint(.length, [SketchRef(curve.id, .entity)], .scalar(0.04 + Double(index) * 0.01))
        }
        let source = SketchPNG.Source(draft: SketchDraft(entities: [span] + short, constraints: measurements), unit: .mm)
        let output = try await SketchPNG.render(source, width: 360, height: 270)
        XCTAssertFalse(output.annotations.isEmpty)
        XCTAssertFalse(output.omittedAnnotations.isEmpty)
        let shown = Set(output.annotations.map(\.id)), omitted = Set(output.omittedAnnotations.map(\.id))
        XCTAssertTrue(shown.isDisjoint(with: omitted))
        XCTAssertEqual(shown.union(omitted), Set(measurements.map(\.id)))
        XCTAssertEqual(output.annotations.first?.label, "0.04 mm")

        let image = try decode(output.data)
        let footer = try XCTUnwrap(image.cropping(to: CGRect(x: 0, y: 200, width: 360, height: 70)))
        let pixels = try rgba(footer)
        XCTAssertGreaterThan(stride(from: 0, to: pixels.count, by: 4).count { pixels[$0] < 160 }, 150)
    }

    @MainActor func testRejectsUnboundedInvalidAndCanceledExports() async throws {
        let empty = SketchPNG.Source(draft: SketchDraft(), unit: .mm)
        let line = SketchEntity(.line(.zero, Point2(10, 0)))
        let source = SketchPNG.Source(draft: SketchDraft(entities: [line]), unit: .mm)
        let duplicate = SketchPNG.Source(draft: SketchDraft(entities: [line, line]), unit: .mm)
        for (fixture, width, reason) in [(empty, 800, "curves"), (source, 4097, "4096"), (duplicate, 800, "drawn")] {
            do {
                _ = try await SketchPNG.render(fixture, width: width, height: 640)
                XCTFail("Invalid sketch image request was accepted.")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains(reason))
            }
        }
        let canceled = Task { try await SketchPNG.render(source) }
        canceled.cancel()
        do {
            _ = try await canceled.value
            XCTFail("The canceled image request returned output.")
        } catch is CancellationError {}
    }

    private func decode(_ data: Data) throws -> CGImage {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        XCTAssertEqual(CGImageSourceGetType(source) as String?, UTType.png.identifier)
        return try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    }

    private func rgba(_ image: CGImage) throws -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: image.width * image.height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            let context = try XCTUnwrap(CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                                  bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                                  bitmapInfo: bitmapInfo))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return pixels
    }
}
