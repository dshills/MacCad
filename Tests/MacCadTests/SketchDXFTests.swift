import Foundation
import MacCadSketch
import XCTest

final class SketchDXFTests: XCTestCase {
    func testEditableClosedPolylineRetainsBothBulgeSignsAndSharedEndpoints() throws {
        let data = dxf(["0", "LWPOLYLINE", "90", "4", "70", "129",
                        "10", "0", "20", "0",
                        "10", "20", "20", "0", "42", "1",
                        "10", "20", "20", "10",
                        "10", "0", "20", "10", "42", "-1",
                        "0", "CIRCLE", "10", "14", "20", "5", "40", "1"])
        let sketch = try SketchDXF.decode(data)
        XCTAssertEqual(sketch.entities.map(\.curve.kind), [.line, .arc, .line, .arc, .circle])
        XCTAssertEqual(sketch.constraints.count, 4)
        let connected = Set(sketch.constraints.flatMap(\.refs))
        XCTAssertEqual(connected.count, 8)
        XCTAssertFalse(connected.contains(SketchRef(sketch.entities[4].id, .center)))
        let solved = try SketchSolver().solve(sketch)
        XCTAssertTrue(solved.status.accepted)
        guard case .arc(let first, let firstRadius, _, let firstSweep) = solved.sketch.entities[1].curve,
              case .arc(let second, let secondRadius, _, let secondSweep) = solved.sketch.entities[3].curve else {
            return XCTFail("Expected two analytic arcs from the polyline.")
        }
        XCTAssertEqual(first.x, 20, accuracy: 1e-10); XCTAssertEqual(first.y, 5, accuracy: 1e-10)
        XCTAssertEqual(second.x, 0, accuracy: 1e-10); XCTAssertEqual(second.y, 5, accuracy: 1e-10)
        XCTAssertEqual(firstRadius, 5, accuracy: 1e-10); XCTAssertEqual(secondRadius, 5, accuracy: 1e-10)
        XCTAssertEqual(firstSweep, .pi, accuracy: 1e-10); XCTAssertEqual(secondSweep, -.pi, accuracy: 1e-10)
    }

    func testLegacyPolylineReadsVerticesBulgesAndClosureThenContinuesAtNextEntity() throws {
        let start = ["0", "POLYLINE", "66", "1", "70", "1", "10", "0", "20", "0", "30", "0"]
        let vertices = ["0", "VERTEX", "10", "0", "20", "0", "42", "-1",
                        "0", "VERTEX", "10", "10", "20", "0",
                        "0", "VERTEX", "10", "10", "20", "10"]
        let end = ["0", "SEQEND", "8", "0"]
        let tail = ["0", "CIRCLE", "10", "1", "20", "8", "40", "0.5"]
        let draft = try SketchDXF.decode(dxf(start + vertices + end + tail))
        XCTAssertEqual(draft.entities.map(\.curve.kind), [.arc, .line, .line, .circle])
        XCTAssertEqual(draft.constraints.count, 3)
        XCTAssertThrowsError(try SketchDXF.decode(dxf(start + vertices)))
        for invalid in [["70", "32"], ["30", "1"], ["40", "1"]] {
            XCTAssertThrowsError(try SketchDXF.decode(dxf(start + vertices + invalid + end)))
        }
    }

    func testUnitsOpenPolylinesAndSeparateLineRemainEditable() throws {
        let polyline = ["0", "LWPOLYLINE", "90", "3", "70", "0",
                        "10", "0", "20", "0",
                        "10", "2", "20", "0", "42", "-0.5",
                        "10", "4", "20", "0"]
        let line = ["0", "LINE", "10", "4", "20", "0", "11", "5", "21", "1"]
        let data = dxf(polyline + line, unitCodes: [1], newline: "\r\n")
        XCTAssertEqual(try SketchDXF.declaredUnit(in: data), .inch)
        let imported = try SketchDXF.decode(data)
        XCTAssertEqual(imported.entities.map(\.curve.kind), [.line, .arc, .line])
        XCTAssertEqual(imported.constraints.count, 2)
        let firstLine = try XCTUnwrap(imported.entities[0].curve.point(.end))
        let secondLine = try XCTUnwrap(imported.entities[2].curve.point(.end))
        XCTAssertEqual(firstLine.x, 50.8, accuracy: 1e-10); XCTAssertEqual(secondLine.x, 127, accuracy: 1e-10)
        XCTAssertEqual(secondLine.y, 25.4, accuracy: 1e-10)
        let overridden = try SketchDXF.decode(data, unit: .foot)
        XCTAssertEqual(try XCTUnwrap(overridden.entities[0].curve.point(.end)).x, 609.6, accuracy: 1e-10)
        for unusable in [[], [0], [100], [1, 1]] {
            let ambiguous = dxf(line, unitCodes: unusable)
            XCTAssertNil(try SketchDXF.declaredUnit(in: ambiguous))
            XCTAssertThrowsError(try SketchDXF.decode(ambiguous))
            XCTAssertEqual(try SketchDXF.decode(ambiguous, unit: .cm).entities[0].curve.point(.start), Point2(40, 0))
        }
    }

    func testScaledExportPreservesAnalyticArcSegmentsAndInnerCircle() throws {
        let profile = [Curve.line(Point2(0, 0), Point2(20, 0)),
                       .arc(center: Point2(20, 5), radius: 5, startAngle: -.pi / 2, sweep: .pi),
                       .line(Point2(20, 10), Point2(0, 10)),
                       .arc(center: Point2(0, 5), radius: 5, startAngle: .pi / 2, sweep: -.pi),
                       .circle(center: Point2(14, 5), radius: 1)]
        let data = try SketchDXF.encode(profile, unit: .inch)
        XCTAssertEqual(try SketchDXF.declaredUnit(in: data), .inch)
        let imported = try SketchDXF.decode(data)
        XCTAssertEqual(imported.constraints.count, 4)
        for (index, entity) in imported.entities.enumerated() {
            let input = profile[index], curve = entity.curve
            XCTAssertEqual(curve.kind, input.kind)
            for role in [SketchRef.Role.start, .end, .center] {
                let reversed = index == 3 && role == .start ? .end : index == 3 && role == .end ? .start : role
                guard let original = input.point(reversed) else { continue }
                let actual = try XCTUnwrap(curve.point(role))
                XCTAssertEqual(actual.x, original.x, accuracy: 1e-10)
                XCTAssertEqual(actual.y, original.y, accuracy: 1e-10)
            }
            if let radius = input.radius { XCTAssertEqual(try XCTUnwrap(curve.radius), radius, accuracy: 1e-10) }
            if case .arc(_, _, _, let sweep) = curve { XCTAssertEqual(sweep, .pi, accuracy: 1e-10) }
        }
        let seam = dxf(["0", "ARC", "10", "5", "20", "5", "40", "2", "50", "350", "51", "20"])
        guard case .arc(_, _, _, let sweep) = try SketchDXF.decode(seam).entities[0].curve else {
            return XCTFail("Expected a counterclockwise arc crossing 0°.")
        }
        XCTAssertEqual(sweep, .pi / 6, accuracy: 1e-10)
        let shifted = dxf(["0", "ARC", "10", "5", "20", "5", "40", "2", "50", "-90", "51", "720"])
        guard case .arc(_, _, let start, let span) = try SketchDXF.decode(shifted).entities[0].curve else {
            return XCTFail("Expected a valid arc from equivalent angles outside the first full turn.")
        }
        XCTAssertEqual(start, 3 * .pi / 2, accuracy: 1e-10); XCTAssertEqual(span, .pi / 2, accuracy: 1e-10)
        let fullTurn = dxf(["0", "ARC", "10", "5", "20", "5", "40", "2", "50", "-90", "51", "270"])
        XCTAssertThrowsError(try SketchDXF.decode(fullTurn))
    }

    func testUnsupportedMalformedNonplanarAndOversizedFilesFailBeforeImport() throws {
        let line = ["0", "LINE", "10", "0", "20", "0", "11", "5", "21", "1"]
        let polyline = ["0", "LWPOLYLINE", "90", "2", "10", "0", "20", "0", "10", "5", "20", "1"]
        for invalid in [line + ["31", "1"], line + ["410", "Sheet1"], line + ["230", "-1"],
                        line + ["10", "2"], line + ["39", "nan"], polyline + ["43", "1"],
                        ["0", "TEXT", "1", "Annotation"], ["0", "ARC", "10", "0", "20", "0", "40", "2", "50", "0", "51", "360"],
                        ["0", "CIRCLE", "10", "99999", "20", "0", "40", "2"]] {
            XCTAssertThrowsError(try SketchDXF.decode(dxf(invalid)))
        }
        XCTAssertThrowsError(try SketchDXF.decode(Data([65, 0, 66])))
        XCTAssertThrowsError(try SketchDXF.decode(Data(repeating: 32, count: SketchDXF.maximumFileSize + 1)))
        XCTAssertThrowsError(try SketchDXF.decode(dxf(line).dropLast(6)))
        let vertexCount = SketchDXF.maximumCurveCount + 2
        let tooManyVertices = ["0", "LWPOLYLINE", "90", String(vertexCount)] +
            (0..<vertexCount).flatMap { ["10", String($0), "20", "0"] }
        XCTAssertThrowsError(try SketchDXF.decode(dxf(tooManyVertices)))
        let spline = Curve.spline(start: .zero, control1: Point2(1, 2), control2: Point2(2, 2), end: Point2(3, 0))
        XCTAssertThrowsError(try SketchDXF.encode([spline], unit: .mm)) {
            XCTAssertTrue($0.localizedDescription.contains("spline"))
        }
    }

    private func dxf(_ entities: [String], unitCodes: [Int] = [4], newline: String = "\n") -> Data {
        let units = unitCodes.flatMap { ["9", "$INSUNITS", "70", String($0)] }
        let lines = ["0", "SECTION", "2", "HEADER"] + units +
            ["0", "ENDSEC", "0", "SECTION", "2", "ENTITIES"] + entities + ["0", "ENDSEC", "0", "EOF", ""]
        return Data(lines.joined(separator: newline).utf8)
    }
}
