import XCTest
import simd
import PDFKit
@testable import MacCad
import MacCadCore
import MacCadSketch

final class TubePatternTests: XCTestCase {
    private func piece(_ member: FrameMember, _ points: [SIMD3<Double>]) throws -> FramePiece {
        .init(featureID:CADID(), bodyID:CADID(), source:CADID(), name:"Sample <1>", member:member,
              cut:try member.cut(on:points))
    }

    func testOutsideSeamAndUnrolledPointsLieOnRailAndMiter() throws {
        let points: [SIMD3<Double>] = [[0,0,0],[252,0,0],[40,50,0],[252,0,60]]
        var member = FrameMember(from:1,to:2,profile:.circle,width:14,wall:1.5,rollDegrees:29)
        member.startSaddle = 3; member.startStock = 24; member.endMiter = 4
        let pattern = try TubePattern(piece(member,points)), cut = pattern.piece.cut
        let x = SIMD3<Double>(1,0,0), rail = simd_normalize(points[2])
        XCTAssertEqual(pattern.circumference,14 * .pi,accuracy:1e-7)
        XCTAssertEqual(pattern.samples.first?.start,pattern.samples.last?.start)
        XCTAssertEqual(pattern.samples.first?.end,pattern.samples.last?.end)
        for sample in pattern.samples {
            let theta = 29 * .pi / 180 - sample.wrap / 7
            let delta = 7 * SIMD3<Double>(0,cos(theta),sin(theta))
            let start = cut.start.centerMM + x * (sample.start - cut.start.extensionMM) + delta
            let end = cut.start.centerMM + x * (sample.end - cut.start.extensionMM) + delta
            XCTAssertEqual(simd_length(simd_cross(start,rail)),12,accuracy:1e-6)
            XCTAssertEqual(simd_dot(end-points[1],cut.end.inwardNormal),0,accuracy:1e-6)
            XCTAssertTrue(sample.start >= -1e-7 && sample.end <= cut.blankMM+1e-7 && sample.start < sample.end)
        }
        let pdf = try XCTUnwrap(PDFDocument(data:pattern.pdf(on:.a4)))
        XCTAssertEqual(pdf.pageCount,1)
        let bounds = try XCTUnwrap(pdf.page(at:0)).bounds(for:.mediaBox)
        XCTAssertEqual(bounds.width*25.4/72,297,accuracy:0.001)
    }

    func testMultiSheetWrapAndRectangleRejection() throws {
        let points: [SIMD3<Double>] = [[0,0,0],[560,0,0]]
        let pattern = try TubePattern(piece(.init(profile:.circle,width:60),points))
        let layout = try TubePattern.Layout(pattern,paper:.a4)
        XCTAssertEqual(layout.columns,3)
        XCTAssertEqual(layout.rows,2)
        let pdf = try XCTUnwrap(PDFDocument(data:pattern.pdf(on:.a4)))
        XCTAssertEqual(pdf.pageCount,6)
        XCTAssertTrue(pdf.page(at:5)?.string?.contains("3 / 3") == true)
        XCTAssertThrowsError(try TubePattern(piece(.init(),points)))
    }
}
