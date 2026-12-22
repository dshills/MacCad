import XCTest
import simd
@testable import MacCadCore

final class RobotKinematicsTests: XCTestCase {
    private typealias Arm = RobotKinematics
    private let x = Arm.Point(1, 0, 0), y = Arm.Point(0, 1, 0), z = Arm.Point(0, 0, 1)

    private var planar: Arm {
        Arm(joints: [
            .init(name: "Base", pivot: .zero, axis: z, lower: -180, upper: 180),
            .init(name: "Elbow", pivot: x * 100, axis: z, lower: -165, upper: 165)
        ], toolTip: x * 200)
    }

    // MOD-97. Home-frame anchors remain rigid when a slide follows a moving shoulder.
    func testNestedSlideAndTravel() throws {
        var arm = planar
        arm.joints[1] = .init(name: "Slide", kind: .prismatic, pivot: x * 100, axis: x * 2, lower: 0, upper: 40)
        let decoded = try JSONDecoder().decode(Arm.self, from: JSONEncoder().encode(arm))
        let p = try decoded.forward([90, 40])
        XCTAssertLessThan(simd_distance(p.tip, y * 240), 1e-10)
        XCTAssertLessThan(simd_distance(p.pivots[1], y * 140), 1e-10)
        XCTAssertEqual(p.atLimits, ["Slide"])
        XCTAssertFalse(p.singular)
        XCTAssertLessThan(simd_distance(p.frames[0].point(arm.toolTip), y * 200), 1e-10)
        XCTAssertLessThan(simd_distance(p.frames[1].inversePoint(p.tip), arm.toolTip), 1e-10)
        XCTAssertThrowsError(try arm.forward([90, 41]))
        XCTAssertThrowsError(try arm.forward([.nan, 12]))
        XCTAssertThrowsError(try arm.forward([0]))
        arm.joints[1].axis = .zero
        XCTAssertThrowsError(try arm.validate())
    }

    // MOD-97. A radial target has zero first-order correction at full extension.
    func testEscapesDeadCenterAndKeepsElbowBranch() throws {
        let arm = planar, target = x * 170
        XCTAssertTrue(try arm.forward([0, 0]).singular)
        for seed in [[0.0, 0], [10, -30], [-10, 30]] {
            let solved = try arm.inverse(point: target, seed: seed)
            XCTAssertFalse(solved.singular)
            XCTAssertLessThan(simd_distance(solved.tip, target), 1e-5)
            if seed[1] != 0 { XCTAssertEqual(solved.values[1].sign, seed[1].sign) }
        }
        XCTAssertThrowsError(try arm.inverse(point: x * 201, seed: [0, 0]))
        XCTAssertThrowsError(try arm.inverse(point: x * 200, orientation: [90, 0, 0], seed: [0, 0]))
        XCTAssertThrowsError(try arm.inverse(point: target, seed: [0, 166]))
    }

    // MOD-97. Distinguish a structural plane or a fixed wrist center from lost mobility.
    func testSingularityUsesTheArmsAttainableRank() throws {
        var arm = planar
        arm.joints.append(.init(name: "Wrist", pivot: x * 200, axis: z, lower: -180, upper: 180))
        arm.toolTip = x * 240
        XCTAssertFalse(try arm.forward([0, 90, 30]).singular)
        // A bent wrist still has XY movement here but loses one independent twist.
        XCTAssertTrue(try arm.forward([0, 0, 30]).singular)
        arm.joints.append(.init(name: "Spin", pivot: x * 240, axis: z, lower: -180, upper: 180))
        XCTAssertFalse(try arm.forward([0, 90, 30, 0]).singular)
        let wrist = Arm(joints: [z, y, x].enumerated().map { i, axis in
            .init(name: "Axis \(i)", pivot: .zero, axis: axis, lower: -180, upper: 180)
        }, toolTip: .zero)
        XCTAssertFalse(try wrist.forward([0, 0, 0]).singular)
        XCTAssertTrue(try wrist.forward([0, 90, 0]).singular)
    }

    // MOD-97. Solve a noncommuting wrist rotation and an Euler pole from the zero pose.
    func testSixAxisOrientationAndReach() throws {
        let arm = Arm(joints: [
            .init(name: "Turn", pivot: .zero, axis: z, lower: -180, upper: 180),
            .init(name: "Lift", pivot: [0,0,200], axis: y, lower: -110, upper: 135),
            .init(name: "Reach", pivot: [300,0,200], axis: y, lower: -150, upper: 150),
            .init(name: "Roll", pivot: [600,0,200], axis: x, lower: -190, upper: 190),
            .init(name: "Tilt", pivot: [600,0,200], axis: y, lower: -130, upper: 130),
            .init(name: "Spin", pivot: [600,0,200], axis: x, lower: -360, upper: 360)
        ], toolTip: [700,0,200])
        let home = [Double](repeating: 0, count: 6)
        XCTAssertTrue(try arm.forward(home).singular)
        for values in [[42.0, 52, -89, 104, 45, 90], [15, 30, -40, 0, 100, 5]] {
            let target = try arm.forward(values)
            XCTAssertFalse(target.singular)
            let solved = try arm.inverse(point: target.tip, orientation: target.orientation, seed: home)
            XCTAssertLessThan(simd_distance(solved.tip, target.tip), 1e-5)
            XCTAssertEqual(abs(simd_dot(solved.frames[5].rotation, target.frames[5].rotation)), 1, accuracy: 1e-10)
        }
        let cloud = try arm.reach(samples: 32)
        XCTAssertEqual(cloud.count, 32)
        XCTAssertEqual(cloud, try arm.reach(samples: 32))
        XCTAssertEqual(cloud[0], arm.toolTip)
        XCTAssertGreaterThan(Set(cloud).count, 28)
        XCTAssertThrowsError(try arm.reach(samples: 4097))
    }

    // MOD-98. Cover a corner projection, a deep intersection and a moving slide.
    func testCapsuleClearanceWitnesses() throws {
        let arm = Arm(joints: [.init(name: "Slide", kind: .prismatic, pivot: .zero, axis: z,
                                      lower: -100, upper: 100, radius: 2)], toolTip: x * 100)
        let box = Arm.Obstacle(name: "Table", minimum: [10,-5,-5], maximum: [30,5,5])
        XCTAssertNil(try arm.clearance([0], obstacles: []))
        let center = try XCTUnwrap(arm.clearance([0], obstacles: [box]))
        XCTAssertEqual(center.distance, -7, accuracy: 1e-9)
        let corner = Arm.Obstacle(name: "Chuck", minimum: [103,-3,16], maximum: [105,3,20])
        let hit = try XCTUnwrap(arm.clearance([12], obstacles: [box, corner]))
        XCTAssertEqual(hit.joint, 0)
        XCTAssertEqual(hit.obstacle, "Chuck")
        XCTAssertEqual(hit.distance, 3, accuracy: 1e-9)
        XCTAssertEqual(simd_distance(hit.onLink, hit.onObstacle), hit.distance, accuracy: 1e-9)
        XCTAssertThrowsError(try arm.plan(from: [0], to: [10], obstacles: [box]))
        XCTAssertThrowsError(try arm.clearance([0], obstacles: [.init(name: "Bad", minimum: x, maximum: .zero)]))
    }

    // MOD-102. A collision on one link must not mask another link's closest obstacle.
    func testPerLinkClearanceResetsTheBroadPhase() throws {
        var arm = planar
        arm.joints[0].radius = 3
        arm.joints[1].radius = 4
        let positions = [0.0, 90]
        let boxes: [Arm.Obstacle] = [
            .init(name: "Post", minimum: [45,-2,-2], maximum: [55,2,2]),
            .init(name: "Fence", minimum: [110,45,-2], maximum: [120,55,2])
        ]
        let gaps = try arm.clearances(positions, obstacles: boxes)
        XCTAssertEqual(gaps.map(\.joint), [0, 1])
        XCTAssertEqual(gaps.map(\.obstacle), ["Post", "Fence"])
        XCTAssertEqual(gaps.first, try arm.clearance(positions, obstacles: boxes))
        XCTAssertEqual(try XCTUnwrap(gaps.first).distance, -5, accuracy: 1e-8)
        XCTAssertEqual(try XCTUnwrap(gaps.last).distance, 6, accuracy: 1e-8)
        XCTAssertTrue(try arm.clearances(positions, obstacles: []).isEmpty)
        XCTAssertThrowsError(try arm.clearances([], obstacles: []))
    }

    // MOD-98. Even a one-interval display path must detect a narrow interior collision.
    func testThinObstacleBetweenOutputSamples() throws {
        let arm = Arm(joints: [planar.joints[0]], toolTip: x * 100)
        let angle = 13.02 * Double.pi / 180
        let p = Arm.Point(cos(angle), sin(angle), 0) * 90
        let e = Arm.Point(repeating: 0.005)
        let pin = Arm.Obstacle(name: "Pin", minimum: p - e, maximum: p + e)
        for v in [0.0, 45, 90] {
            XCTAssertGreaterThan(try XCTUnwrap(arm.clearance([v], obstacles: [pin])).distance, 0)
        }
        XCTAssertThrowsError(try arm.plan(from: [0], to: [90], obstacles: [pin], samples: 1))
        let free = try arm.plan(from: [0], to: [-90], obstacles: [pin], samples: 1)
        XCTAssertFalse(free.detour)
        XCTAssertEqual(free.poses.count, 2)
        XCTAssertEqual(try free.values(at: 0.5), [-45])
    }

    // MOD-98. A direct transfer through a fixture must retract, cross and re-approach.
    func testDetourAndUniformPlayback() throws {
        let arm = Arm(joints: [
            .init(name: "Traverse", kind: .prismatic, pivot: [0,-80,0], axis: x, lower: -50, upper: 50, radius: 1),
            .init(name: "Extend", kind: .prismatic, pivot: .zero, axis: y, lower: -50, upper: 30, radius: 2)
        ], toolTip: .zero)
        let box = Arm.Obstacle(name: "Fixture", minimum: [-10,-10,-5], maximum: [10,10,5])
        let path = try arm.plan(from: [-40, 0], to: [40, 0], obstacles: [box], clearance: 3, samples: 5)
        XCTAssertTrue(path.detour)
        XCTAssertEqual(path.closestObstacle, "Fixture")
        XCTAssertGreaterThan(try XCTUnwrap(path.minimumClearance), 3)
        XCTAssertEqual(path.poses.count, 5 * (path.waypoints.count - 1) + 1)
        XCTAssertEqual(try path.values(at: -1), [-40, 0])
        XCTAssertEqual(try path.values(at: 2), [40, 0])
        XCTAssertThrowsError(try path.values(at: .nan))
        for i in 0...200 {
            let q = try path.values(at: Double(i) / 200)
            let p = try arm.forward(q).tip
            let dx = max(abs(p.x) - 10, 0), dy = max(abs(p.y) - 10, 0)
            XCTAssertGreaterThan(hypot(dx, dy), 5)
        }
        XCTAssertThrowsError(try arm.plan(from: [-40,0], to: [40,0], obstacles: [box], clearance: 29))
    }
}
