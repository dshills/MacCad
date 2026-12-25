import MacCadCore
import MacCadSketch
import XCTest
import simd
@testable import MacCad

final class PhotoTraceTests: XCTestCase {
    private func target() throws -> PhotoReference {
        let image = try PhotoImage(contentsOf: examplesDirectory.appendingPathComponent("references/359-galileo-plate.png"))
        return PhotoReference(name: "Galileo", image: image, plane: .xz,
                              calibration: .init(points: [[0,0],[1200,0]], widthMM: 120, origin: [-60,7,48]))
    }

    /// MOD-130. Use the same target people can download and repeat in the app.
    func testCalibratedPlateApertureHolesAndCrop() throws {
        let photo = try target(), loops = try PhotoTrace.detect(photo)
        XCTAssertEqual(loops.map(\.kind), ["roundedRectangle", "roundedRectangle", "circle", "circle", "circle", "circle"])
        let outer = try XCTUnwrap(loops.first), aperture = try XCTUnwrap(loops.dropFirst().first)
        XCTAssertEqual(outer.sizeMM.x, 96, accuracy: 0.01)
        XCTAssertEqual(outer.sizeMM.y, 76, accuracy: 0.01)
        XCTAssertEqual(try XCTUnwrap(outer.radiusMM), 8, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(aperture.radiusMM), 2, accuracy: 0.1)
        XCTAssertFalse(outer.hole)
        XCTAssertTrue(loops.dropFirst().allSatisfy { $0.hole && $0.errorMM < 0.1 })
        let options = PhotoTrace.Options(dark: false, minimumPixel: [150,130], maximumPixel: [245,220])
        let single = try PhotoTrace.detect(photo, options: options)
        XCTAssertEqual(single.count, 1)
        let hole = try XCTUnwrap(single.first)
        XCTAssertFalse(hole.hole)
        XCTAssertLessThan(simd_distance(hole.center, [-40,30]), 0.01)
        XCTAssertEqual(try XCTUnwrap(hole.radiusMM), 2, accuracy: 0.03)
        let clipped = PhotoTrace.Options(minimumPixel: [200,130], maximumPixel: [245,220])
        XCTAssertTrue(try PhotoTrace.detect(photo, options: clipped).isEmpty)
        XCTAssertThrowsError(try PhotoTrace.detect(photo, options: .init(threshold: .nan)))
    }

    /// MOD-130. A thin raster with an odd stride exercises both the copied
    /// border and the two possible outgoing edges at a diagonal contact.
    func testTouchingCornersAndClippedNoise() throws {
        let context = try XCTUnwrap(CGContext(data:nil,width:37,height:21,bitsPerComponent:8,bytesPerRow:37,
            space:CGColorSpaceCreateDeviceGray(),bitmapInfo:0))
        context.setFillColor(gray:1,alpha:1)
        context.fill(CGRect(x:0,y:0,width:37,height:21))
        context.setFillColor(gray:0,alpha:1)
        for (x,y,w,h) in [(0,2,4,6),(6,4,9,6),(15,10,8,8),(25,8,1,1),(34,6,3,8)] {
            context.fill(CGRect(x:x,y:y,width:w,height:h))
        }
        let loops = try PhotoTrace.detect(XCTUnwrap(context.makeImage()),options:.init(),map:{ $0 })
        XCTAssertEqual(loops.map(\.areaMM2),[64,54])
        XCTAssertEqual(loops.map(\.center),[[19,7],[10.5,14]])
    }

    /// MOD-130. Asymmetric geometry catches a flipped pixel origin. Fitting must not close an
    /// outline at a crop boundary or lose its position when the image is cropped.
    func testRasterFreeformAndPosition() throws {
        let raster = try XCTUnwrap(CGContext(data: nil, width: 500, height: 400, bitsPerComponent: 8, bytesPerRow: 500,
                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        raster.setFillColor(gray: 0.92, alpha: 1)
        raster.fill(CGRect(x: 0, y: 0, width: 500, height: 400))
        raster.setFillColor(gray: 0.23, alpha: 1)
        raster.fillEllipse(in: CGRect(x: 40, y: 240, width: 260, height: 110))
        let image = try XCTUnwrap(raster.makeImage())
        let options = PhotoTrace.Options(toleranceMM: 0.2, smooth: true)
        let loop = try XCTUnwrap(PhotoTrace.detect(image, options: options, map: { $0 / 10 }).first)
        XCTAssertLessThan(simd_distance(loop.center,[17,10.5]), 0.1)
        XCTAssertGreaterThan(loop.arcCount + loop.splineCount, 0)
        XCTAssertLessThanOrEqual(loop.errorMM, options.toleranceMM)
        XCTAssertTrue(try PhotoTrace.detect(image, options: .init(minimumAreaMM2: 300), map: { $0 / 10 }).isEmpty)
    }

    /// MOD-130. Rotated scans must recover the part dimensions, not an axis-aligned box.
    func testRotatedPlateWithSensorNoise() throws {
        let raster = try XCTUnwrap(CGContext(data: nil, width: 640, height: 640, bitsPerComponent: 8, bytesPerRow: 640,
                                           space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        raster.setFillColor(gray: 0.95, alpha: 1)
        raster.fill(CGRect(x: 0, y: 0, width: 640, height: 640))
        raster.translateBy(x: 320, y: 320)
        raster.rotate(by: 23 * .pi / 180)
        raster.addPath(CGPath(roundedRect: CGRect(x: -200, y: -120, width: 400, height: 240),
                              cornerWidth: 60, cornerHeight: 60, transform: nil))
        raster.setFillColor(gray: 0.2, alpha: 1)
        raster.fillPath()
        raster.flush()
        let bytes = try XCTUnwrap(raster.data).assumingMemoryBound(to: UInt8.self)
        for i in stride(from: 70, to: 640 * 640, by: 101) { bytes[i] = 255 - bytes[i] }
        let image = try XCTUnwrap(raster.makeImage())
        let loops = try PhotoTrace.detect(image, options: .init(toleranceMM: 0.25)) { Point2($0.x/10, 64-$0.y/10) }
        XCTAssertEqual(loops.count, 1)
        let loop = try XCTUnwrap(loops.first)
        XCTAssertEqual(loop.kind, "roundedRectangle")
        XCTAssertLessThan(simd_distance(loop.sizeMM, [40,24]), 0.1)
        XCTAssertEqual(loop.angleDegrees, 23, accuracy: 0.1)
        XCTAssertEqual(try XCTUnwrap(loop.radiusMM), 6, accuracy: 0.1)
    }

    /// MOD-133. The two offsets stay editable. Evaluate the actual cut, then undo the whole
    /// transaction together and verify a failed selection did not add a partial sketch.
    @MainActor func testFittedShellPreviewVolumePersistenceAndUndo() async throws {
        let photo = try target(), loops = try PhotoTrace.detect(photo)
        let hole = try XCTUnwrap(loops.first { $0.kind == "circle" })
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        let initial = doc.part.package.manifest.revision
        let design = PhotoTrace.Design(mode: .caseShell, clearanceMM: 0.3, wallMM: 2, depthMM: 5, floorMM: 1.5)
        XCTAssertThrowsError(try PhotoTrace.stock(loops, reference: photo, design: design))
        let preview = try await PhotoTrace.create([hole], reference: photo, design: design, in: doc, revision: initial, preview: true)
        XCTAssertEqual(preview.count, 3)
        XCTAssertEqual(doc.part.package.manifest.revision, initial)
        XCTAssertTrue(doc.part.package.manifest.features.isEmpty)
        let built = try await PhotoTrace.create([hole], reference: photo, design: design, in: doc, revision: initial, preview: false)
        guard case .sketch(let sketch)? = built.first?.parameters else { return XCTFail("Missing source sketch") }
        XCTAssertEqual(sketch.planeOffset, -7)
        XCTAssertEqual(sketch.outlineOffsets.map(\.distance), [0.3,2])
        let inner = try XCTUnwrap(hole.radiusMM) + 0.3, outer = inner + 2
        let expected = Double.pi * (6.5 * outer * outer - 5 * inner * inner)
        XCTAssertEqual(try doc.firstBody().scene.properties.volume, expected, accuracy: 1e-5)
        let (reopened, _) = try await saveAndReopenDocument(doc)
        defer { reopened.cancelOperations() }
        XCTAssertEqual(try reopened.firstBody().scene.properties.volume, expected, accuracy: 1e-5)
        doc.undo()
        XCTAssertTrue(doc.part.package.manifest.features.isEmpty)
    }
}
