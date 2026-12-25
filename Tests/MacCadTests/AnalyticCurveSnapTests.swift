import MacCadSketch
import simd
import XCTest

final class AnalyticCurveSnapTests: XCTestCase {
    func testFiniteLineIntersectionsIncludeEndsAndExcludeParallelAndUnreachedPoints() {
        let horizontal = Curve.line(Point2(0, 0), Point2(8, 0)), crossing = Curve.line(Point2(3, -2), Point2(3, 6))
        let atEnd = Curve.line(Point2(8, 0), Point2(8, 5))
        XCTAssertEqual(horizontal.finiteSnapIntersections(with: crossing), [Point2(3, 0)])
        XCTAssertEqual(crossing.finiteSnapIntersections(with: horizontal), [Point2(3, 0)])
        XCTAssertEqual(horizontal.finiteSnapIntersections(with: atEnd), [Point2(8, 0)])
        XCTAssertTrue(horizontal.finiteSnapIntersections(with: .line(Point2(9, -2), Point2(9, 6))).isEmpty)
        XCTAssertTrue(horizontal.finiteSnapIntersections(with: .line(Point2(8.000001, -2), Point2(8.000001, 6))).isEmpty)
        XCTAssertTrue(horizontal.finiteSnapIntersections(with: .line(Point2(3, 2), Point2(3, 6))).isEmpty)
        XCTAssertTrue(horizontal.finiteSnapIntersections(with: .line(Point2(0, 1), Point2(8, 1))).isEmpty)
        XCTAssertTrue(horizontal.finiteSnapIntersections(with: .line(Point2(2, 0), Point2(10, 0))).isEmpty)
    }

    func testLineWithCircleOrArcKeepsOnlyFiniteContactsAcrossTheSignedSeam() {
        let circle = Curve.circle(center: .zero, radius: 5), diameter = Curve.line(Point2(-8, 0), Point2(8, 0))
        XCTAssertEqual(diameter.finiteSnapIntersections(with: circle), [Point2(-5, 0), Point2(5, 0)])
        XCTAssertEqual(circle.finiteSnapIntersections(with: diameter), diameter.finiteSnapIntersections(with: circle))
        XCTAssertEqual(circle.finiteSnapIntersections(with: .line(.zero, Point2(8, 0))), [Point2(5, 0)])
        XCTAssertEqual(circle.finiteSnapIntersections(with: .line(Point2(-8, 5), Point2(8, 5))), [Point2(0, 5)])
        XCTAssertTrue(circle.finiteSnapIntersections(with: .line(Point2(1, 0), Point2(2, 0))).isEmpty)

        let acrossSeam = Curve.arc(center: .zero, radius: 5, startAngle: 7 * .pi / 4, sweep: .pi / 2)
        let reverseSeam = Curve.arc(center: .zero, radius: 5, startAngle: .pi / 4, sweep: -.pi / 2)
        let endingAtSeam = Curve.arc(center: .zero, radius: 5, startAngle: .pi / 4, sweep: -.pi / 4)
        for span in [acrossSeam, reverseSeam, endingAtSeam] {
            XCTAssertEqual(diameter.finiteSnapIntersections(with: span), [Point2(5, 0)])
            XCTAssertEqual(span.finiteSnapIntersections(with: diameter), [Point2(5, 0)])
        }
        let opposite = Curve.arc(center: .zero, radius: 5, startAngle: 3 * .pi / 4, sweep: .pi / 2)
        XCTAssertEqual(opposite.finiteSnapIntersections(with: diameter), [Point2(-5, 0)])
        let justBeyond = 0.25 + 0.0000002
        let shortArc = Curve.arc(center: .zero, radius: 5, startAngle: -0.25, sweep: 0.5)
        let outside = Curve.line(.zero, 9 * Point2(cos(justBeyond), sin(justBeyond)))
        XCTAssertTrue(outside.finiteSnapIntersections(with: shortArc).isEmpty)
    }

    func testCircularPairsAreDeterministicAndFilterEachArcIndependently() {
        let circle = Curve.circle(center: .zero, radius: 5), other = Curve.circle(center: Point2(6, 0), radius: 5)
        let upper = Curve.arc(center: .zero, radius: 5, startAngle: 0, sweep: .pi)
        let rightUpper = Curve.arc(center: Point2(6, 0), radius: 5, startAngle: .pi, sweep: -.pi)
        let rightLower = Curve.arc(center: Point2(6, 0), radius: 5, startAngle: .pi, sweep: .pi)
        XCTAssertEqual(circle.finiteSnapIntersections(with: other), [Point2(3, -4), Point2(3, 4)])
        XCTAssertEqual(other.finiteSnapIntersections(with: circle), circle.finiteSnapIntersections(with: other))
        XCTAssertEqual(other.finiteSnapIntersections(with: upper), [Point2(3, 4)])
        XCTAssertEqual(upper.finiteSnapIntersections(with: rightUpper), [Point2(3, 4)])
        XCTAssertEqual(rightUpper.finiteSnapIntersections(with: upper), [Point2(3, 4)])
        XCTAssertTrue(upper.finiteSnapIntersections(with: rightLower).isEmpty)
        XCTAssertTrue(circle.finiteSnapIntersections(with: upper).isEmpty)
        XCTAssertTrue(circle.finiteSnapIntersections(with: .circle(center: .zero, radius: 3)).isEmpty)
        XCTAssertEqual(circle.finiteSnapIntersections(with: .circle(center: Point2(10, 0), radius: 5)), [Point2(5, 0)])
        XCTAssertEqual(circle.finiteSnapIntersections(with: .circle(center: Point2(3, 0), radius: 2)), [Point2(5, 0)])
    }

    func testRoundedCenterDistanceKeepsTheSingleContactOfTangentCircles() throws {
        let pairs: [(Point2, Double, Point2, Double, Point2)] = [
            (.zero, 0.7, Point2(0.8, 0), 0.1, Point2(0.7, 0)),
            (Point2(12.3, 4), 0.7, Point2(13.1, 4), 0.1, Point2(13, 4)),
            (.zero, 0.8, Point2(0.7, 0), 0.1, Point2(0.8, 0)),
            (.zero, 0.1, Point2(-0.7, 0), 0.8, Point2(0.1, 0))
        ]
        for (center, radius, otherCenter, otherRadius, contact) in pairs {
            let first = Curve.circle(center: center, radius: radius), second = Curve.circle(center: otherCenter, radius: otherRadius)
            for points in [first.finiteSnapIntersections(with: second), second.finiteSnapIntersections(with: first)] {
                XCTAssertEqual(points.count, 1)
                let point = try XCTUnwrap(points.first)
                XCTAssertEqual(point.x, contact.x, accuracy: 1e-12); XCTAssertEqual(point.y, contact.y, accuracy: 1e-12)
            }
        }
        XCTAssertTrue(Curve.circle(center: .zero, radius: 0.7)
            .finiteSnapIntersections(with: .circle(center: Point2(0.8 + 1e-9, 0), radius: 0.1)).isEmpty)
    }

    func testExternalTangentsStayOnTheCircleAndOnTheSignedArc() throws {
        let circle = Curve.circle(center: .zero, radius: 5), anchor = Point2(10, 0)
        let contacts = circle.externalTangentSnapPoints(from: anchor)
        XCTAssertEqual(contacts.count, 2)
        let first = try XCTUnwrap(contacts.first), last = try XCTUnwrap(contacts.last)
        XCTAssertEqual(first.x, 2.5, accuracy: 1e-12); XCTAssertEqual(last.x, 2.5, accuracy: 1e-12)
        XCTAssertEqual(first.y, -sqrt(18.75), accuracy: 1e-12); XCTAssertEqual(last.y, sqrt(18.75), accuracy: 1e-12)
        for contact in contacts {
            XCTAssertEqual(simd_length(contact), 5, accuracy: 1e-12)
            XCTAssertEqual(simd_dot(anchor - contact, contact), 0, accuracy: 1e-12)
        }
        let upper = Curve.arc(center: .zero, radius: 5, startAngle: 2 * .pi - 0.25, sweep: 1.5)
        let lower = Curve.arc(center: .zero, radius: 5, startAngle: 0.25, sweep: -1.5)
        let endpoint = Curve.arc(center: .zero, radius: 5, startAngle: 0, sweep: .pi / 3)
        XCTAssertEqual(upper.externalTangentSnapPoints(from: anchor), [last])
        XCTAssertEqual(lower.externalTangentSnapPoints(from: anchor), [first])
        XCTAssertEqual(endpoint.externalTangentSnapPoints(from: anchor), [last])
        XCTAssertTrue(circle.externalTangentSnapPoints(from: Point2(2, 3)).isEmpty)
        XCTAssertTrue(circle.externalTangentSnapPoints(from: Point2(3, 4)).isEmpty)
        XCTAssertTrue(circle.externalTangentSnapPoints(from: Point2(.infinity, 0)).isEmpty)
    }

    func testInvalidSnapSourcesAreRejectedAndPlanarFaceCoordinatesRemainUsable() {
        let radius = Curve.circle(center: .zero, radius: 5)
        let invalid: [Curve] = [
            .point(.zero), .line(.zero, .zero), .line(.zero, Point2(0.0001, 0)), .line(.zero, Point2(.infinity, 0)),
            .circle(center: Point2(.nan, 0), radius: 5), .circle(center: .zero, radius: -5),
            .arc(center: .zero, radius: 5, startAngle: .nan, sweep: .pi),
            .arc(center: .zero, radius: 5, startAngle: 0, sweep: 0),
            .spline(start: .zero, control1: Point2(5, 0), control2: Point2(6, 3), end: Point2(10, 0))
        ]
        for curve in invalid {
            XCTAssertFalse(curve.supportsAnalyticSnap)
            XCTAssertTrue(curve.finiteSnapIntersections(with: radius).isEmpty)
            XCTAssertTrue(radius.finiteSnapIntersections(with: curve).isEmpty)
            XCTAssertTrue(curve.externalTangentSnapPoints(from: Point2(10, 0)).isEmpty)
        }

        let edge = SketchCoordinateSpace.planarFace.coordinateLimit
        let first = Curve.circle(center: Point2(edge - 1, 0), radius: 5)
        let second = Curve.circle(center: Point2(edge - 1, 6), radius: 5)
        XCTAssertTrue(first.supportsAnalyticSnap)
        XCTAssertEqual(first.finiteSnapIntersections(with: second), [Point2(edge - 5, 3)])
        XCTAssertFalse(Curve.circle(center: Point2(edge + 1, 0), radius: 5).supportsAnalyticSnap)
    }
}
