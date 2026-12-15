import XCTest
import MacCadSketch
@testable import MacCadCore

final class RemovalPlannerTests: XCTestCase {
    func testAnIntermediateObstacleRequiresASeparatePullAndTouchingIsAllowed() async throws {
        let kernel = geometry
        let cube = try await kernel.box(width: 4, depth: 4, height: 4)
        let scene = try await kernel.scene(for: cube)
        func block(_ x: Double, _ y: Double) async throws -> EvaluatedBody {
            let shifted = try await kernel.translatedScene(of: scene, by: [x, y, 0])
            return EvaluatedBody(version: .init(CADID(), CADID()), scene: shifted)
        }
        let origin = try await block(0, 0), pin = try await block(18, 0)
        let wall = try await block(8, 4), handle = try await block(-4, 0)
        let bodies = [origin, pin, wall, handle]
        func check(_ removable: [CADID]) async throws -> RemovalPlanner.Plan {
            try await RemovalPlanner.plan(bodies: bodies, target: [origin.id, handle.id], removable: removable,
                                          directions: [.right], offset: 2, using: kernel)
        }
        let blocked = try await check([])
        XCTAssertEqual(blocked.status, .blocked)
        XCTAssertEqual(blocked.paths.first?.first?.blocked, [pin.id])
        XCTAssertEqual(blocked.steps.count, 0)
        let result = try await check([wall.id, pin.id])
        XCTAssertEqual(result.status, .clear)
        XCTAssertEqual(result.steps.map(\.bodies), [[pin.id], [origin.id, handle.id]])
        XCTAssertEqual(result.steps.last?.translation, [28, 0, 0])
        XCTAssertEqual(result.steps.first?.distance, 6)
    }

    func testPathSearchRejectsCyclesAndDoesNotPreferAnUnverifiedShortcut() {
        let a = CADID(), b = CADID(), c = CADID()
        func pull(_ part: CADID, _ blockers: Set<CADID> = [], unknown: Set<CADID> = []) -> RemovalPlanner.Pull {
            .init(bodies: [part], direction: .up, translation: [0, 0, 10], blocked: blockers, unknown: unknown)
        }
        let cycle = [[pull(a, [b]), pull(a, unknown: [c])], [pull(b, [c])], [pull(c, [b])]]
        XCTAssertNil(RemovalPlanner.search(cycle, [b, c], allowUnknown: false))
        XCTAssertEqual(RemovalPlanner.search(cycle, [b, c], allowUnknown: true)?.count, 1)
        let options = [[pull(a, [b]), pull(a, unknown: [CADID()])], [pull(b, [c])], [pull(c)]]
        let route = RemovalPlanner.search(options, [b, c], allowUnknown: false)
        XCTAssertEqual(route?.map(\.bodies), [[c], [b], [a]])
    }
}
