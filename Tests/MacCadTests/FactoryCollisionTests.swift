import Foundation
import MacCadCore
import MacCadSketch
import XCTest

/// MOD-104. One-millimeter OCCT solids make both swept and boundary contacts observable.
final class FactoryCollisionTests: XCTestCase {
    private typealias P = SIMD3<Double>
    private typealias Collision = FactoryCollision
    private let g = GeometryService(resources: Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/OCCT"))
    private func cube(_ corner: P) async throws -> EvaluatedBody {
        let unit = try await g.box(width: 1, depth: 1, height: 1)
        let placed = try await g.transform(unit, by: .init(translation: corner))
        return EvaluatedBody(version: .init(CADID(), CADID()), scene: try await g.scene(for: placed))
    }

    private func rail(_ body: EvaluatedBody) -> RobotCell {
        let x = RobotKinematics.Joint(name: "Feed", kind: .prismatic, pivot: .zero,
                                      axis: [1,0,0], lower: 0, upper: 20)
        return RobotCell(arm: .init(joints: [x], toolTip: .zero), links: [[body.id]],
                         steps: [.init(name: "Advance", seconds: 1, values: [20], slides: [])])
    }

    func testEarlyCrossingBeatsLaterContactAndHonorsFilters() async throws {
        let moving = try await cube(.zero), first = try await cube([6,0,0]), later = try await cube([20,0,0])
        let bodies = [later, first, moving], cell = rail(moving)
        let result = try await Collision.check(bodies: bodies, cell: cell, using: g)
        XCTAssertEqual(result.status, .contact)
        let hit = try XCTUnwrap(result.hit)
        XCTAssertEqual(Set([hit.first, hit.second]), [moving.id, first.id])
        XCTAssertTrue(hit.hasWitness)
        // At the first touch, 20 * (3t² − 2t³) = 5.
        XCTAssertEqual(hit.seconds, 0.326352, accuracy: 0.0001)
        XCTAssertEqual(result.timeToleranceSeconds, 0.0001)
        XCTAssertLessThanOrEqual(hit.seconds-result.clearThroughSeconds, result.timeToleranceSeconds)
        var slow = cell
        slow.steps[0].seconds = 30
        let cycle = try await Collision.check(bodies: bodies, cell: slow, using: g)
        XCTAssertEqual(cycle.timeToleranceSeconds, 0.001)
        let arrival = try XCTUnwrap(cycle.hit)
        XCTAssertEqual(arrival.seconds, 30 * 0.326352, accuracy: 0.001)
        XCTAssertLessThanOrEqual(arrival.seconds-cycle.clearThroughSeconds, cycle.timeToleranceSeconds)
        let allowed = Collision.Pair(first: first.id, second: moving.id)
        let next = try await Collision.check(bodies: bodies, cell: cell, allowed: [allowed], using: g)
        XCTAssertEqual(next.status, .contact)
        XCTAssertGreaterThan(try XCTUnwrap(next.hit).seconds, 0.8)
        let early = try await Collision.check(bodies: bodies, cell: cell, selected: [later.id], to: 0.5, using: g)
        XCTAssertEqual(early.status, .clear)
        let only = try await Collision.check(bodies: bodies, cell: cell, pairs: [allowed], from: 0.7, using: g)
        XCTAssertEqual(only.status, .clear)
        let exhausted = try await Collision.check(bodies: bodies, cell: cell, budget: 1, using: g)
        XCTAssertEqual(exhausted.status, .unresolved)
        XCTAssertEqual(exhausted.probes, 1)
    }

    func testMovingDoorMeetsHeldWorkpieceAndSignalStopsCoverage() async throws {
        let robot = try await cube([0,0,10]), load = try await cube(.zero), door = try await cube([11,0,0])
        let bodies = [robot,load,door]
        var cell = rail(robot)
        cell.loads = [.init(name: "Billet", bodies: [load.id], center: [0.5,0.5,0.5])]
        cell.slides = [.init(name: "Door", bodies: [door.id], parent: nil, axis: [-1,0,0], lower: 0, upper: 5)]
        cell.steps = [.init(name: "Clamp", seconds: 1, values: [0], slides: [0], load: 0, carrier: 0),
                      .init(name: "Transfer", seconds: 1, values: [5], slides: [5], waitFor: "go")]
        let blocked = try await Collision.check(bodies: bodies, cell: cell, using: g)
        XCTAssertEqual(blocked.status, .unresolved)
        XCTAssertEqual(blocked.clearThroughSeconds, 1)
        let result = try await Collision.check(bodies: bodies, cell: cell, signals: ["go"], using: g)
        XCTAssertEqual(result.status, .contact)
        let hit = try XCTUnwrap(result.hit)
        XCTAssertEqual(Set([hit.first, hit.second]), [door.id, load.id])
        // Zero gap uses a 1e-6 mm tolerance, just before the eased endpoint.
        XCTAssertEqual(hit.seconds, 2, accuracy: 0.0002)
        XCTAssertLessThanOrEqual(hit.gapMM, 1e-6)
        let gap = try await Collision.check(bodies: bodies, cell: cell, signals: ["go"], clearanceMM: 5, using: g)
        XCTAssertEqual(try XCTUnwrap(gap.hit).seconds, 1.5, accuracy: 0.0001)
    }

    func testPoseContactsRequireExplicitExceptions() async throws {
        let moving = try await cube(.zero), stop = try await cube([1,0,0]), clamp = try await cube([0,0,0.75])
        let bodies = [moving, stop, clamp], cell = rail(moving)
        let initial = try await Collision.contacts(bodies: bodies, cell: cell, using: g)
        XCTAssertEqual(initial.hits.count, 2)
        XCTAssertEqual(initial.hits.map(\.overlapMM3).max() ?? 0, 0.25, accuracy: 1e-6)
        let filtered = try await Collision.contacts(bodies: bodies, cell: cell,
                                                   allowed: [.init(first: stop.id, second: moving.id)], using: g)
        XCTAssertEqual(filtered.hits.count, 1)
        XCTAssertEqual(try XCTUnwrap(filtered.hits.first).overlapMM3, 0.25, accuracy: 1e-6)
        let limited = try await Collision.contacts(bodies: bodies, cell: cell, budget: 1, using: g)
        XCTAssertEqual(limited.hits.count, 1)
        XCTAssertTrue(limited.reason != nil)
    }

    func testRotarySweepAndCommonCarrierExclusion() async throws {
        let tool = try await cube([10,0,0]), attached = try await cube([10,0,0]), stop = try await cube([-1,10,0])
        let bodies = [tool, attached, stop]
        let rotary = RobotKinematics.Joint(name: "Swing", pivot: .zero, axis: [0,0,1], lower: 0, upper: 360)
        let cell = RobotCell(arm: .init(joints: [rotary], toolTip: [10,0,0]), links: [[tool.id, attached.id]],
                             steps: [.init(name: "Rotate", seconds: 2, values: [360], slides: [])])
        let result = try await Collision.check(bodies: bodies, cell: cell, using: g)
        XCTAssertEqual(result.status, .contact)
        let hit = try XCTUnwrap(result.hit)
        XCTAssertTrue([hit.first,hit.second].contains(stop.id))
        XCTAssertTrue((0.4...0.7).contains(hit.seconds))
        let explicit = try await Collision.check(bodies: bodies, cell: cell,
                                                pairs: [.init(first: tool.id, second: attached.id)], to: 0, using: g)
        XCTAssertEqual(try XCTUnwrap(explicit.hit).overlapMM3, 1, accuracy: 1e-6)
    }
}
