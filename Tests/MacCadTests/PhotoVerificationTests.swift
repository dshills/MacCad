import CoreGraphics
import MacCadCore
import MacCadSketch
import XCTest
@testable import MacCad

final class PhotoVerificationTests: XCTestCase {
    // MOD-130/134. Distinguish crop, calibration, geometric inputs and resolution.
    @MainActor func testPhotoAnalysisReuseAndInvalidation() async throws {
        let image = try PhotoImage(contentsOf: examplesDirectory.appendingPathComponent("references/359-galileo-plate.png"))
        var ref = PhotoReference(name:"Plate",image:image,calibration:.init(points:[[0,0],[1200,0]],widthMM:120))
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        try doc.savePhotos([ref],[])
        let analysis = doc.photoAnalysis
        let crop = PhotoTrace.Options(dark:false,minimumPixel:[150,130],maximumPixel:[245,220])
        let first = try await analysis.trace(ref,options:crop)
        let repeatTrace = try await analysis.trace(ref,options:crop)
        XCTAssertEqual(first.id,repeatTrace.id)
        XCTAssertEqual(first.loops.count,1)
        let clipped = PhotoTrace.Options(dark:false,minimumPixel:[200,130],maximumPixel:[245,220])
        let other = try await analysis.trace(ref,options:clipped)
        XCTAssertTrue(other.loops.isEmpty)
        ref.calibration.widthMM = 60
        try doc.savePhotos([ref],[])
        XCTAssertFalse(analysis === doc.photoAnalysis)
        let scaled = try await doc.photoAnalysis.trace(ref,options:crop)
        XCTAssertEqual(scaled.loops.first?.sizeMM.x, first.loops.first.map { $0.sizeMM.x/2 })
        let after = doc.photoAnalysis
        doc.undo()
        XCTAssertFalse(after === doc.photoAnalysis)
    }

    /// MOD-134. An isolated off-axis bore checks position, orientation and the projected
    /// mesh origin. A translated target must lose area on one side and gain it on the other.
    @MainActor func testTranslatedContourAndTiledPrintScale() async throws {
        let image = try PhotoImage(contentsOf: examplesDirectory.appendingPathComponent("references/359-galileo-plate.png"))
        var photo = PhotoReference(name: "Adapter", image: image, plane: .yz,
            calibration: .init(points: [[0,0],[1200,0]], widthMM: 120, origin: [5,-60,48]))
        let loops = try PhotoTrace.detect(photo)
        let hole = try XCTUnwrap(loops.first { $0.center.x < -30 && $0.center.y > 25 })
        let doc = try makeDocument()
        defer { doc.cancelOperations() }
        _ = try await PhotoTrace.create([hole], reference: photo, design: .init(mode: .plate),
            in: doc, revision: doc.part.package.manifest.revision, preview: false)
        let body = try doc.firstBody()
        let meshes = try PhotoVerification.meshes(doc, selection: [body.id])
        XCTAssertThrowsError(try PhotoVerification.meshes(doc, selection: [body.id, body.id]))
        XCTAssertThrowsError(try PhotoVerification.compare(reference: photo, loops: [hole], meshes: meshes, resolution: 20))
        let analysis = doc.photoAnalysis
        let trace = try await analysis.trace(photo,options:.init())
        let original = try await analysis.compare(trace, indices: [hole.index], meshes: meshes, resolution: 300)
        let fine = try await analysis.compare(trace, indices: [hole.index], meshes: meshes, resolution: 600)
        XCTAssertEqual(fine.summary.stepMM * 2, original.summary.stepMM, accuracy: 1e-8)
        XCTAssertGreaterThan(original.summary.overlapFraction, 0.98)
        XCTAssertLessThan(original.summary.maximumEdgeErrorMM, 0.08)
        photo.calibration.origin.y += 1
        let moved = try XCTUnwrap(PhotoTrace.detect(photo).first { $0.index == hole.index })
        XCTAssertEqual(moved.center.x, hole.center.x+1, accuracy: 1e-8)
        XCTAssertEqual(moved.center.y, hole.center.y, accuracy: 1e-8)
        // A row-wrap error can make diametrically separated bores look adjacent.
        let opposite = try XCTUnwrap(loops.first { $0.center.x > 30 && $0.center.y > 25 })
        let far = try await analysis.compare(trace, indices: [opposite.index], meshes: meshes, resolution: 600)
        XCTAssertEqual(far.summary.maximumEdgeErrorMM, 80, accuracy: 0.2)
        // The body sits above the lower bore. A mirrored grid would print it upside down.
        let below = try XCTUnwrap(loops.first { $0.center.x < -30 && $0.center.y < -25 })
        let upright = try await analysis.compare(trace, indices: [below.index], meshes: meshes, resolution: 600)
        XCTAssertFalse(upright.strokes.isEmpty)
        XCTAssertTrue(upright.strokes.allSatisfy { $0.a.y > 25 && $0.b.y > 25 })
        XCTAssertTrue(upright.differences.contains(where: \.extra))
        XCTAssertTrue(upright.differences.allSatisfy { $0.extra == ($0.start.y > 0) })
        let result = try PhotoVerification.compare(reference: photo, loops: [moved], meshes: meshes, resolution: 300)
        XCTAssertEqual(result.summary.maximumEdgeErrorMM, 1, accuracy: 0.08)
        XCTAssertEqual(result.summary.extraMM2, 4, accuracy: 0.15)
        XCTAssertEqual(result.summary.missingMM2, 4, accuracy: 0.15)
        let left = result.differences.filter(\.extra)
        let right = result.differences.filter { !$0.extra }
        XCTAssertEqual(left.reduce(0) { $0+$1.width } * result.summary.stepMM, result.summary.extraMM2, accuracy: 1e-6)
        XCTAssertEqual(right.reduce(0) { $0+$1.width } * result.summary.stepMM, result.summary.missingMM2, accuracy: 1e-6)
        XCTAssertLessThan(try XCTUnwrap(left.map { $0.start.x }.min()), try XCTUnwrap(right.map { $0.start.x }.min()))
        XCTAssertEqual(try result.overlay(photo, loops: [moved], tolerance: 0.2).height, 960)
        XCTAssertThrowsError(try result.overlay(photo, loops: [moved], tolerance: -1))

        func pdf(_ proof: PhotoVerification) throws -> CGPDFDocument {
            let data = try proof.template()
            let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
            return try XCTUnwrap(CGPDFDocument(provider))
        }
        let sheet = try pdf(result)
        XCTAssertEqual(sheet.numberOfPages, 1)
        let page = try XCTUnwrap(sheet.page(at: 1))
        XCTAssertEqual(page.getBoxRect(.mediaBox).width * 25.4 / 72, 210, accuracy: 0.01)
        let tiles = PhotoVerification(summary: result.summary, strokes: result.strokes, low: [0,0], high: [349,469], differences: [])
        XCTAssertEqual(try pdf(tiles).numberOfPages, 4)
        let oversized = PhotoVerification(summary: result.summary, strokes: [], low: [0,0], high: [2000,3000], differences: [])
        XCTAssertThrowsError(try oversized.template())
    }
}
