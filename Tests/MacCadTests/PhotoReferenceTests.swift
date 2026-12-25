import CoreGraphics
import Foundation
import ImageIO
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class PhotoReferenceTests: XCTestCase {
    private func plate() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 200, height: 150, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.fill(CGRect(x: 20, y: 40, width: 160, height: 90))
        let data = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(output, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        return data as Data
    }

    // MOD-129
    func testJPEGMayCarryATrailerButMustBeComplete() throws {
        let data = NSMutableData()
        let output = try XCTUnwrap(CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(output, try PhotoImage(data: plate()).cgImage(), nil)
        XCTAssertTrue(CGImageDestinationFinalize(output))
        let jpeg = data as Data, trailer = Data("SEFH motion clip SEFT".utf8)
        XCTAssertEqual(try PhotoImage(data: jpeg + trailer).width, 200)
        XCTAssertThrowsError(try PhotoImage(data: jpeg.dropLast(20)))
        XCTAssertThrowsError(try PhotoImage(data: jpeg.dropLast(20) + trailer))
    }

    private func reference(_ plane: PhotoPlane = .xy) throws -> PhotoReference {
        try PhotoReference(name: "Plate", image: PhotoImage(data: plate()), plane: plane,
                           calibration: .init(points: [[0,100],[100,100]], widthMM: 100))
    }

    // MOD-129
    func testRotatedScaleAndPerspectivePinsRoundTripInPlacedSketch() throws {
        var photo = try reference(.xz)
        photo.calibration = .init(points: [[10,10],[10,110]], widthMM: 50, origin: [7,9,11])
        let rotated = try photo.mapping()
        XCTAssertEqual(simd_distance(rotated.world([30,60]), [32,9,21]), 0, accuracy: 1e-9)
        photo.calibration = .init(points: [[20,20],[160,20],[180,120],[0,120]], widthMM: 70,
                                  heightMM: 50, origin: [7,9,11])
        let map = try photo.mapping()
        // Intersection of diagonals in the original trapezoid.
        XCTAssertEqual(simd_distance(map.world([90,63.75]), [42,9,-14]), 0, accuracy: 1e-9)
        for pixel in photo.calibration.points + [[43,57]] {
            XCTAssertEqual(simd_distance(map.pixel(map.millimeters(pixel)), pixel), 0, accuracy: 1e-9)
        }
        // The rectangle converges above the pins, inside the photo.
        photo.calibration.points = [[90,80],[110,80],[180,140],[20,140]]
        let perspective = try photo.mapping()
        XCTAssertThrowsError(try perspective.checkedWorld([100,10]))
        XCTAssertThrowsError(try photo.align(pixel:[100,10],to:.zero))
        XCTAssertEqual(try perspective.checkedWorld([90,80]).y,9)
        photo.calibration.points.swapAt(0,1)
        XCTAssertThrowsError(try photo.mapping())
        photo.calibration = .init(points: [[50,80],[50,80]], widthMM: 12)
        XCTAssertThrowsError(try photo.mapping())
        photo.calibration.points[1] = [201,80]
        XCTAssertThrowsError(try photo.mapping())
    }

    // MOD-129
    @MainActor func testPhotoUnderlayRectifiesPerspectiveAndFollowsSketchFrame() async throws {
        var photo = try reference()
        photo.calibration = .init(points: [[20,20],[160,20],[180,120],[0,120]], widthMM: 70,
                                  heightMM: 50, origin: [7,9,11])
        XCTAssertNil(PhotoSketchPlacement(photo, in: SketchFrame(.xy)))
        XCTAssertNil(PhotoSketchPlacement(photo, in: SketchFrame(.xz)))
        let face = SketchFrame(origin: [5,7,11], xDirection: [0,1,0], yDirection: [1,0,0])
        let placement = try XCTUnwrap(PhotoSketchPlacement(photo, in: face))
        let paper = Paper(size: CGSize(width: 800, height: 600), center: [3,8], zoom: 1.5)
        let center = CGPoint(x: 0.5, y: 0.5).applying(placement.transform(in: paper))
        let expected = paper.screen([-23,37])
        XCTAssertEqual(center.x, expected.x, accuracy: 1e-8)
        XCTAssertEqual(center.y, expected.y, accuracy: 1e-8)
        let bitmap = try await PhotoSketchRasterizer.shared.bitmap(photo, pixelBudget: 100_000)
        XCTAssertGreaterThan(bitmap.width, 100)
        XCTAssertGreaterThan(bitmap.height, 50)
        // The plate meets the upper edge but stops 10 px above the lower one.
        let pixels = try XCTUnwrap(CGContext(data: nil, width: 10, height: 10, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        pixels.draw(bitmap, in: CGRect(x: 0, y: 0, width: 10, height: 10))
        let samples = try XCTUnwrap(pixels.data).assumingMemoryBound(to: UInt8.self)
        XCTAssertLessThan(samples[pixels.bytesPerRow + 5], 32)
        XCTAssertGreaterThan(samples[9 * pixels.bytesPerRow + 5], 200)
        photo.visible = false
        XCTAssertNil(PhotoSketchPlacement(photo, in: face))
    }

    // MOD-129, MOD-132
    @MainActor func testSnapshotMergeAndComparisonIncludePhotosFromBothBranches() async throws {
        let history = makeHistory(), base = history.current.package
        let front = try reference(), side = try reference(.xz)
        let width = PhotoMeasurement(name: "Width", source: .known, valueMM: 80, uncertaintyMM: 0)
        let pitch = PhotoMeasurement(name: "Pitch", source: .caliper, valueMM: 20, uncertaintyMM: 0.1)
        var live = base, branch = base
        try live.manifest.setPhotoReferences([front], measurements: [width])
        try branch.manifest.setPhotoReferences([side], measurements: [pitch])
        let merged = try DesignBranch.merge(base: base, live: live, branch: branch)
        XCTAssertEqual(Set(merged.manifest.photoReferences.map(\.id)), [front.id, side.id])
        XCTAssertEqual(Set(merged.manifest.photoMeasurements.map(\.id)), [width.id, pitch.id])

        var local = live, remote = live, first = width, second = width
        first.valueMM = 81; second.valueMM = 82
        try local.manifest.setPhotoReferences([front], measurements: [first])
        try remote.manifest.setPhotoReferences([front], measurements: [second])
        XCTAssertThrowsError(try DesignBranch.merge(base: live, live: local, branch: remote))

        XCTAssertTrue(try history.savePhotoReferences([front], measurements: [width]))
        let review = try await DesignComparison.compare(base, with: history.current, using: geometry, includeImages: false)
        XCTAssertEqual(review.report.sections, ["Reference photos"])
    }

    // MOD-129, MOD-132
    @MainActor func testNativeSaveKeepsPhotoAndPicksAfterOriginalDisappears() async throws {
        let directory = try temporaryFolder(), source = directory.appendingPathComponent("plate.png")
        try plate().write(to: source)
        let photo = try PhotoReference(name: "Plate", image: PhotoImage(contentsOf: source),
            calibration: .init(points: [[0,100],[100,100]], widthMM: 100))
        try FileManager.default.removeItem(at: source)
        let pick = PhotoMeasurement(name: "Pitch", source: .photo, uncertaintyMM: 0.1,
                                    referenceID: photo.id, points: [[10,10],[20,10]])
        let history = makeHistory(), initial = history.current
        XCTAssertTrue(try history.savePhotoReferences([photo], measurements: [pick]))
        XCTAssertFalse(try history.savePhotoReferences([photo], measurements: [pick]))
        XCTAssertThrowsError(try history.savePhotoReferences([], measurements: [pick]))
        XCTAssertEqual(history.current.evaluationID, initial.evaluationID)
        XCTAssertEqual(history.current.package.manifest.revision, initial.package.manifest.revision + 1)
        let reopened = try await roundTrip(history, in: directory)
        XCTAssertEqual(reopened.package.manifest.photoReferences, [photo])
        XCTAssertEqual(reopened.package.manifest.photoMeasurements, [pick])
        let image = try XCTUnwrap(reopened.package.manifest.photoReferences.first).image
        XCTAssertEqual(try image.cgImage().width, 200)
        XCTAssertEqual(image.height, 150)
        history.undo()
        XCTAssertTrue(history.current.package.manifest.photoReferences.isEmpty)
        XCTAssertTrue(history.current.package.manifest.photoMeasurements.isEmpty)
        history.redo()
        XCTAssertEqual(history.current.package.manifest.photoMeasurements, [pick])
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(image)) as? [String:Any])
        fields["width"] = 201
        XCTAssertThrowsError(try JSONDecoder().decode(PhotoImage.self, from: JSONSerialization.data(withJSONObject: fields)))
        XCTAssertThrowsError(try PhotoImage(data: image.data.dropLast(20)))
        XCTAssertThrowsError(try PhotoImage(data: Data("not a photo".utf8)))
    }

    // MOD-131
    func testOnlyCommonAxesContributeToResidualsAndAlignmentPreservesScale() throws {
        var top = try reference(), front = try reference(.xz)
        top.calibration.origin.z = 42
        front.calibration.origin.y = -99
        let fit = try PhotoLandmark.fit([(top,[10,90]), (front,[12,95])])
        XCTAssertEqual(simd_distance(fit.point, [11,10,5]), 0, accuracy: 1e-9)
        XCTAssertEqual(fit.maxErrorMM, 1, accuracy: 1e-9)
        XCTAssertEqual(fit.rmsMM, 1, accuracy: 1e-9)
        XCTAssertEqual(fit.spreadMM, 2, accuracy: 1e-9)
        try front.align(pixel: [12,95], to: [10,10,5])
        XCTAssertEqual(simd_distance(try front.mapping().world([17,94]), [15,10,6]), 0, accuracy: 1e-9)
        let side = try reference(.yz)
        let three = try PhotoLandmark.fit([(top,[10,90]), (front,[12,95]), (side,[10,95])])
        XCTAssertEqual(three.maxErrorMM, 0, accuracy: 1e-9)
        XCTAssertNoThrow(try PhotoLandmark.validate([fit,three],maximumErrorMM:1.01))
        XCTAssertThrowsError(try PhotoLandmark.validate([fit,three],maximumErrorMM:0.99))
        XCTAssertThrowsError(try PhotoLandmark.validate([three],maximumErrorMM:.infinity))
        XCTAssertThrowsError(try PhotoLandmark.fit([(top,[10,90]), (try reference(),[11,89])]))
        XCTAssertThrowsError(try PhotoLandmark.fit([(top,[10,90]), (side,[-1,89])]))
    }

    // MOD-131
    @MainActor func testWirePreviewCommitAndRevisionGate() async throws {
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let points: [SIMD3<Double>] = [[5,5,2],[25,10,7],[15,35,8]]
        _ = try await PhotoWire.create(points, closed: true, in: doc, revision: 0, preview: true)
        XCTAssertTrue(doc.part.package.manifest.features.isEmpty)
        let id = try await PhotoWire.create(points, closed: true, in: doc, revision: 0, preview: false)
        let feature = try XCTUnwrap(doc.part.package.manifest.features.first)
        XCTAssertEqual(feature.id, id)
        guard case .spatial(.path(let sketch)) = feature.parameters else { return XCTFail("Expected editable 3D sketch") }
        XCTAssertFalse(sketch.smooth)
        XCTAssertTrue(sketch.closed)
        XCTAssertEqual(try sketch.solved(), points)
        do {
            _ = try await PhotoWire.create(points, closed: false, in: doc, revision: 0, preview: false)
            XCTFail("Accepted a stale revision")
        } catch {}
        XCTAssertEqual(doc.part.package.manifest.features.count, 1)
    }

    // MOD-132
    func testRecalibrationRechecksAgreementWithoutChangingObservedDimensions() throws {
        var photo = try reference()
        var estimate = PhotoMeasurement(name: "Pitch", source: .photo, uncertaintyMM: 0.2,
                                        referenceID: photo.id, points: [[10,10],[20,10]])
        let reading = PhotoMeasurement(name: "pitch", source: .caliper, valueMM: 10.1, uncertaintyMM: 0.01)
        let initial = try PhotoMeasurement.resolve([estimate,reading], references: [photo])
        XCTAssertTrue(initial[0].estimated)
        XCTAssertTrue(initial[1].preferred)
        photo.calibration.widthMM = 90
        let changed = try PhotoMeasurement.resolve([estimate,reading], references: [photo])
        XCTAssertEqual(changed[0].valueMM, 9, accuracy: 1e-9)
        XCTAssertEqual(changed[1].valueMM, 10.1)
        XCTAssertTrue(changed.allSatisfy { $0.conflict && !$0.preferred })
        estimate.uncertaintyMM = 0
        XCTAssertThrowsError(try PhotoMeasurement.resolve([estimate], references: [photo]))
    }
}
