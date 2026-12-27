import XCTest
import MacCadSketch
@testable import MacCadCore
@testable import MacCad

final class RemovalPlannerTests: XCTestCase {
    // MOD-33. Compare the blocker predicate with measured solid intersections.
    // Even overlapping bounds and a center inside the stock can be a clear bore.
    func testRemovalBlockersMatchMeasuredVolumeAcrossBoreAndContact() async throws {
        let kernel = geometry
        let stock = try await kernel.box(width: 20, depth: 20, height: 10)
        let circle = try SketchDraft.circle(center: Point2(10, 10), radius: 5, positioned: true)
        let tools = try await kernel.extrude(circle, frame: SketchFrame(.xy), start: -1, distance: 12)
        let plate = try await kernel.cut(stock, with: [XCTUnwrap(tools.first?.solid)])
        let cube = try await kernel.box(width: 2, depth: 2, height: 2)
        for (x, blocked) in [(9.0, false), (13, true), (17, true), (19.99995, true), (20, false), (21, false)] {
            let part = try await kernel.transform(cube, by: .init(translation: [x, 9, 4]))
            let volume = try await kernel.overlapVolume(between: plate, and: part)
            let forward = try await kernel.hasOverlap(between: plate, and: part)
            let reverse = try await kernel.hasOverlap(between: part, and: plate)
            XCTAssertEqual(volume > 0, blocked, "x = \(x)")
            XCTAssertEqual(forward, volume > 0, "x = \(x)")
            XCTAssertEqual(reverse, forward, "x = \(x)")
        }
    }

    @MainActor private func captureServiceEditor(at path: String) async throws {
        let (document, _) = try await openExampleDocument("357 Falco Pro II")
        defer { document.cancelOperations() }
        let groups = try XCTUnwrap(document.part.package.manifest.explodedView?.groups)
        let target = try XCTUnwrap(groups.first { $0.name == "Battery cartridge" }?.bodyIDs)
        let latch = try XCTUnwrap(groups.first { $0.name == "Pack latch" }?.bodyIDs)
        let plan = try await RemovalPlanner.service(in: document.part, target: target, steps: [
            .init(bodyIDs: latch, direction: .up), .init(direction: .back)
        ], using: document.geometry)
        XCTAssertEqual(plan.status, .clear)
        let editor = ServiceRouteSheet(document: document, initial: target, suggested: plan.steps)
        try await captureHiddenPanel(editor, size: CGSize(width: 1040, height: 695), delay: .seconds(5), toPath: path)
    }

    // MOD-33. A dogleg needs the translated solid at the bend. A target must
    // stay in the scene until it actually clears the outer boundary.
    @MainActor func testServiceRouteChecksEveryLegAndReversesTheInstalledGroup() async throws {
        let kernel = geometry, shape = try await kernel.box(width: 2, depth: 2, height: 2)
        let scene = try await kernel.scene(for: shape)
        func cube(_ x: Double, _ y: Double) async throws -> EvaluatedBody {
            let shifted = try await kernel.translatedScene(of: scene, by: [x, y, 0])
            return EvaluatedBody(version: .init(CADID(), CADID()), scene: shifted)
        }
        let pack = try await cube(0, 0), wall = try await cube(8, 0)
        let latch = try await cube(6, 4), pin = try await cube(6, 6)
        let bodies = [wall, pack, pin, latch]
        func route(_ steps: [RemovalPlanner.ServiceStep]) async throws -> RemovalPlanner.Plan {
            try await RemovalPlanner.service(bodies: bodies, target: [pack.id], steps: steps, using: kernel)
        }
        let exit = RemovalPlanner.ServiceStep(direction: .right)
        let lift = RemovalPlanner.ServiceStep(direction: .back, distanceMM: 4)
        let release = RemovalPlanner.ServiceStep(bodyIDs: [latch.id, pin.id], direction: .up)
        let direct = try await route([exit])
        XCTAssertEqual(direct.status, .blocked)
        XCTAssertEqual(direct.serviceSteps?.last?.blocked, [wall.id])
        let blocked = try await route([lift, exit])
        XCTAssertEqual(blocked.status, .blocked)
        XCTAssertEqual(blocked.serviceSteps?.count, 2)
        XCTAssertEqual(blocked.serviceSteps?.last?.blocked, [latch.id])
        XCTAssertTrue(blocked.steps.isEmpty)
        let stop = try XCTUnwrap(blocked.serviceStop)
        let low = try XCTUnwrap(stop.clearThrough), high = try XCTUnwrap(stop.hitBy)
        XCTAssertLessThanOrEqual(low, 4)
        XCTAssertGreaterThanOrEqual(high, 4)
        XCTAssertLessThanOrEqual(high - low, RemovalPlanner.serviceResolutionMM)
        XCTAssertEqual(stop.lastProbe.startOffset, [0, 4, 0])
        let plan = try await route([release, lift, exit])
        XCTAssertEqual(plan.status, .clear)
        XCTAssertEqual(plan.steps.map(\.exits), [true, false, true])
        XCTAssertEqual(plan.steps.last?.endOffset, [12, 4, 0])
        let install = RemovalMovie(steps: plan.steps, sequence: .install, records: [:])
        XCTAssertEqual(install.frame(at: 0).travel, [12, 4, 0])
        XCTAssertEqual(install.frame(at: 0).absent, [latch.id, pin.id])
        XCTAssertEqual(install.frame(at: 1.0 / 3).travel, [0, 4, 0])
        XCTAssertTrue(install.frame(at: 1).absent.isEmpty)
        if let path = ProcessInfo.processInfo.environment["MACCAD_SERVICE_SHOT"] {
            try await captureServiceEditor(at: path)
        }
        for bad in [[lift, release, exit], [release, release, exit], [lift]] {
            do { _ = try await route(bad); XCTFail("An incomplete route cannot verify.") }
            catch let error as GeometryFailure { XCTAssertEqual(error.kind, .invalidInput) }
        }
    }

    func testAnIntermediateObstacleRequiresASeparatePullAndTouchingIsAllowed() async throws {
        let kernel = geometry, cube = try await kernel.box(width: 4, depth: 4, height: 4)
        let scene = try await kernel.scene(for: cube)
        func block(_ x: Double, _ y: Double) async throws -> EvaluatedBody {
            let shifted = try await kernel.translatedScene(of: scene, by: [x, y, 0])
            return EvaluatedBody(version: .init(CADID(), CADID()), scene: shifted)
        }
        let origin = try await block(0, 0), pin = try await block(18, 0)
        let wall = try await block(8, 4), handle = try await block(-4, 0), bodies = [origin, pin, wall, handle]
        func check(_ removable: [CADID]) async throws -> RemovalPlanner.Plan {
            try await RemovalPlanner.plan(bodies: bodies, target: [origin.id, handle.id], removable: removable,
                                          directions: [.right], offset: 2, using: kernel)
        }
        let blocked = try await check([])
        XCTAssertEqual(blocked.status, .blocked); XCTAssertEqual(blocked.paths.first?.first?.blocked, [pin.id])
        XCTAssertEqual(blocked.steps.count, 0)
        let result = try await check([wall.id, pin.id])
        XCTAssertEqual(result.status, .clear)
        XCTAssertEqual(result.steps.map(\.bodies), [[pin.id], [origin.id, handle.id]])
        XCTAssertEqual(result.steps.last?.translation, [28, 0, 0]); XCTAssertEqual(result.steps.first?.distance, 6)
        let found = try await RemovalPlanner.plan(bodies: bodies, target: [origin.id, handle.id], removable: [],
                                                  discoverUpTo: 1, directions: [.right], offset: 2, using: kernel)
        XCTAssertEqual(found.steps.map(\.bodies), result.steps.map(\.bodies))
        XCTAssertEqual(found.candidatesTested, 1); XCTAssertFalse(found.searchLimited)
        let fixed = try await RemovalPlanner.plan(bodies: bodies, target: [origin.id], removable: [],
                                                  discoverUpTo: 2, fixed: [pin.id], directions: [.right], offset: 2, using: kernel)
        XCTAssertEqual(fixed.status, .blocked); XCTAssertEqual(fixed.candidatesTested, 0)
    }

    func testFirstObstructionUsesAPrefixDespiteClearEndpoints() async throws {
        let kernel = geometry, block = try await kernel.box(width: 2, depth: 2, height: 2)
        let scene = try await kernel.scene(for: block)
        func cube(_ x: Double) async throws -> EvaluatedBody {
            let shifted = try await kernel.translatedScene(of: scene, by: [x, 0, 0])
            return EvaluatedBody(version: .init(CADID(), CADID()), scene: shifted)
        }
        let moving = try await cube(0), early = try await cube(-3), late = try await cube(-89)
        let bodies = [late, moving, early]
        func trace(_ aside: [CADID]) async throws -> RemovalPlanner.Trace {
            try await RemovalPlanner.trace(bodies: bodies, bodyID: moving.id, direction: .left,
                                           setAside: aside, resolution: 0.001, using: kernel)
        }
        let hit = try await trace([])
        XCTAssertEqual(hit.lastProbe.blocked, [early.id])
        let a = try XCTUnwrap(hit.clearThrough), b = try XCTUnwrap(hit.hitBy)
        XCTAssertTrue(a <= 1 && b >= 1 && b - a <= 0.001)
        let second = try await trace([early.id])
        XCTAssertEqual(second.lastProbe.blocked, [late.id])
        XCTAssertEqual(try XCTUnwrap(second.hitBy), 87, accuracy: 0.001)
        let clear = try await trace([early.id, late.id])
        XCTAssertEqual(clear.status, .clear); XCTAssertNil(clear.hitBy)
        let overlapping = try await cube(1)
        let start = try await RemovalPlanner.trace(bodies: [moving, overlapping], bodyID: moving.id, direction: .left,
                                                   setAside: [], resolution: 0.01, using: kernel)
        XCTAssertNil(start.clearThrough); XCTAssertEqual(start.hitBy, 0)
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

    func testInstallationReversesEachPullAndRestoresSetAsideParts() {
        let a = CADID(), b = CADID(), c = CADID()
        let steps: [RemovalPlanner.Pull] = [
            .init(bodies: [a], direction: .up, translation: [0, 0, 10]),
            .init(bodies: [b, c], direction: .left, translation: [-40, 0, 0])
        ]
        let movie = RemovalMovie(steps: steps, sequence: .roundTrip, records: [:])
        XCTAssertEqual(movie.frame(at: 0).travel, .zero); XCTAssertEqual(movie.frame(at: 0.25).absent, [a])
        XCTAssertEqual(movie.frame(at: 0.5).moving, [b, c]); XCTAssertEqual(movie.frame(at: 0.5).travel, [-40, 0, 0])
        XCTAssertTrue(movie.frame(at: 0.5).installing); XCTAssertEqual(movie.frame(at: 1).travel, .zero)
        XCTAssertTrue(movie.frame(at: 1).absent.isEmpty)
        let installing = RemovalMovie(steps: steps, sequence: .install, records: [:])
        for time in [0.125, 0.375] {
            let outward = movie.frame(at: time), inward = installing.frame(at: 1 - time * 2)
            XCTAssertEqual(outward.absent, inward.absent); XCTAssertEqual(outward.moving, inward.moving)
            XCTAssertEqual(outward.travel, inward.travel)
        }
    }
}
