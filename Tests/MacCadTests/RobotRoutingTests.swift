import Foundation
import simd
import XCTest
@testable import MacCadCore

/// MOD-99. Robot Cell routes are in assembly coordinates, with one cut length per sweep.
final class RobotRoutingTests: XCTestCase {
    typealias Line = RobotRouting

    func testDragChainAvoidsDriveAndIncludesServiceLoop() throws {
        // 343. The tail and tip travel in the same plane as the drive housing.
        let drive = Line.Obstacle(name: "Drive", minimum: [-35,-24,10], maximum: [35,24,70])
        let line = Line(anchors: [[-110,0,50], [110,0,50]], obstacles: [drive], slackMM: 6)
        let path = try line.solve()
        XCTAssertTrue(path.feasible, path.warnings.joined())
        XCTAssertEqual(path.minimumBendRadiusMM, 12)
        XCTAssertEqual(path.lengthMM, path.requiredMM + 6, accuracy: 1e-6)
        XCTAssertGreaterThan(path.requiredMM, 220)
        XCTAssertGreaterThan(try XCTUnwrap(path.minimumClearanceMM), 1)
        XCTAssertGreaterThan(try XCTUnwrap(path.points.map(\.z).max()), 73)
        for (a,b) in zip(path.points,path.points.dropFirst()) {
            for i in 0...8 {
                let p = a + (b-a) * (Double(i) / 8)
                let closest = simd_clamp(p, drive.minimum, drive.maximum)
                XCTAssertGreaterThanOrEqual(simd_distance(p, closest), line.radiusMM + line.clearanceMM)
            }
        }
    }

    func testHosePassesThroughClampAndFlagsTightBend() throws {
        var line = Line(kind: .hose, anchors: [.zero, [100,0,0], [100,100,0]], slackMM: 10)
        let route = try line.solve()
        XCTAssertTrue(route.feasible)
        for p in line.anchors {
            XCTAssertTrue(route.points.contains { simd_distance($0, p) < 1e-6 })
        }
        XCTAssertEqual(route.lengthMM, route.requiredMM+10, accuracy: 1e-6)
        line.anchors = [.zero, [5,0,0], [5,5,0]]
        let tight = try line.solve()
        XCTAssertFalse(tight.feasible)
        XCTAssertTrue(tight.warnings.contains { $0.contains("Bend radius") })
        line.anchors = [.zero, [80,0,0], .zero]
        XCTAssertFalse(try line.solve().feasible)
    }

    func testSweepKeepsOneLengthAndFindsFirstShortfall() throws {
        let lines = [100.0, 125, 185, 90].map { Line(anchors: [.zero, [$0,0,0]], slackMM: 8) }
        let result = try Line.sweep(lines)
        XCTAssertEqual(result.recommendedLengthMM, 193, accuracy: 1e-6)
        XCTAssertTrue(result.feasible)
        for pose in result.reports {
            XCTAssertEqual(pose.lengthMM, 193, accuracy: 1e-6)
            XCTAssertGreaterThanOrEqual(try XCTUnwrap(pose.minimumBendRadiusMM), 12)
        }
        let installed = lines.map { route in var copy = route; copy.lengthMM = 130; return copy }
        let check = try Line.sweep(installed)
        XCTAssertEqual(check.firstFailure, 1)
        XCTAssertTrue(check.reports[1].warnings.joined().contains("slack"))
        XCTAssertTrue(check.reports[2].warnings.joined().contains("too short"))
        XCTAssertTrue(check.reports[3].feasible)
        XCTAssertThrowsError(try Line.sweep([lines[0],installed[1]]))
    }

    func testMovingClampsCanCoincideAndRecoverWithoutAbortingSweep() throws {
        let home = Line(anchors:[.zero,[50,0,0],[120,0,0]])
        let contact = Line(anchors:[.zero,.zero,[120,0,0]])
        let collapsed = Line(anchors:[.zero,.zero,.zero])
        XCTAssertThrowsError(try contact.solve())
        let result = try Line.sweep([home,contact,collapsed,home])
        XCTAssertEqual(result.firstFailure, 1)
        XCTAssertEqual(result.reports.map(\.feasible), [true,false,false,true])
        XCTAssertEqual(result.recommendedLengthMM, 120)
        XCTAssertEqual(result.reports[1].requiredMM, 120)
        XCTAssertEqual(result.reports[2].requiredMM, 0)
        XCTAssertTrue(try contact.solvePose().warnings.joined().contains("Anchors 1 and 2 coincide"))
        XCTAssertNoThrow(try JSONEncoder().encode(collapsed.solvePose()))
        XCTAssertThrowsError(try Line(anchors:[.zero,[.infinity,0,0]]).solvePose())
    }

    func testClearanceBetweenAnchorsAndInvalidInputs() throws {
        let input = #"{"anchors":[[0,0,0],[120,0,0]]}"#
        var line = try JSONDecoder().decode(Line.self, from: Data(input.utf8))
        XCTAssertEqual(try line.solve().requiredMM, 120)
        line.obstacles = [.init(name: "Edge", minimum: [11,6,-3], maximum: [11.1,8,3])]
        XCTAssertEqual(try line.solve().minimumClearanceMM, 4)
        let home = line
        line.obstacles[0].minimum = [0,0,-3]
        let check = try Line.sweep([home,line])
        XCTAssertEqual(check.firstFailure, 1)
        XCTAssertTrue(check.reports[1].warnings.joined().contains("Edge"))
        line.obstacles[0].minimum = [50,0,0]
        XCTAssertThrowsError(try line.solve())
        line = home
        line.slackMM = .infinity
        XCTAssertThrowsError(try line.solve())
        line = home
        line.anchors[0] = line.anchors[1]
        XCTAssertThrowsError(try line.solve())
        XCTAssertThrowsError(try Line.sweep([]))
    }
}
