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

extension FactoryCollisionTests {
    // MOD-110. Changing a physical interface must change the result, even with the same commanded motion.
    func testRequiredSupportAndSensorFollowSolids() async throws {
        let pad = try await cube([2,-0.5,0]), guide = try await cube([3,-0.5,0])
        let stock = try await cube(.zero), sensor = try await cube([4,-0.5,0])
        var op = FactoryProgram.Operation(name:"Seat",station:"Fixture",seconds:1,
            probe:.init(start:[99,0,0],direction:[-1,0,0],nominal:2,tolerance:0.01))
        op.probe?.sensor = sensor.id
        op.interfaces = [.init(kind:.support,first:pad.id,second:guide.id),
                         .init(kind:.grip,first:pad.id,normal:[1,0,0],engagement:0.9)]
        var job = FactoryProgram(body:stock.id,blank:.init(diameter:4,length:2),origin:.zero,operations:[op])
        let bodies = [pad,guide,stock,sensor]
        func check(_ bodies: [EvaluatedBody]) async throws -> FactoryProgram.Study {
            let schedule = try job.schedule(cell:nil,members:Set(bodies.map(\.id)))
            return try await job.measuredStudy(schedule,bodies:bodies,using:g)
        }
        let pass = try await check(bodies)
        XCTAssertTrue(pass.acceptable)
        XCTAssertEqual(pass.connections.count,2)
        let moved = try await cube([14,-0.5,0])
        let fail = try await check([pad,guide,stock,.init(version:sensor.version,scene:moved.scene)])
        XCTAssertFalse(fail.acceptable)
        XCTAssertEqual(try XCTUnwrap(fail.readings.first?.measuredMM),12,accuracy:1e-6)
        let offAxis = try await cube([2,0.01,0])
        let shifted = try await check([.init(version:pad.version,scene:offAxis.scene),guide,stock,sensor])
        XCTAssertFalse(shifted.acceptable)
        XCTAssertEqual(shifted.connections.last?.engagementMM,0)
        job.operations[0].interfaces?[0].second = sensor.id
        job.operations[0].interfaces?[1].engagement = 1.1
        let bad = try await check(bodies)
        XCTAssertEqual(bad.issues.map(\.code),["support","grip"])
    }
}

extension FactoryCollisionTests {
    // MOD-104. Axial counter-rotation cancels only beyond the second joint.
    func testInverseDatumBoundsRetainTheRealSpindleSweep() async throws {
        let moving = try await cube([50,0,0]), fixed = try await cube([50,1.01,0])
        let spindle = RobotKinematics.Joint(name:"Spindle",pivot:.zero,axis:[0,0,1],lower:0,upper:360)
        let slide = RobotKinematics.Joint(name:"Slide",kind:.prismatic,pivot:.zero,axis:[0,0,1],lower:0,upper:10)
        let datum = RobotKinematics.Joint(name:"Datum",pivot:[0,0,4],axis:[0,0,-1],lower:0,upper:360)
        var rig = RobotCell(arm:.init(joints:[spindle,slide,datum],toolTip:.zero), links:[[],[],[moving.id]],
                            steps:[.init(name:"Turn",seconds:1,values:[360,0,360],slides:[])])
        let bodies = [moving,fixed]
        let clear = try await Collision.check(bodies:bodies,cell:rig,budget:4,using:g)
        XCTAssertEqual(clear.status,.clear)
        rig.steps[0].values[2] = 0
        let hit = try await Collision.check(bodies:bodies,cell:rig,using:g)
        XCTAssertEqual(hit.status,.contact)
        rig.steps[0].values[2] = 360
        rig.links = [[moving.id],[],[]]
        let beforeDatum = try await Collision.check(bodies:bodies,cell:rig,using:g)
        XCTAssertEqual(beforeDatum.status,.contact)
    }
}

extension FactoryCollisionTests {
    // MOD-110. The pad is checked halfway through a parallel two-second pass.
    func testGripUsesPartialCutAtStationStop() async throws {
        let stock = try await cube(.zero), pad = try await cube([2,-0.5,0])
        let bodies = [stock,pad]
        var seat = FactoryProgram.Operation(name:"Check pad",station:"Fixture",seconds:1,parallel:true)
        seat.interfaces = [.init(kind:.grip,first:pad.id,normal:[1,0,0],engagement:0.9)]
        for reverse in [false,true] {
            let pass = FactoryProgram.Operation(name:"Turn",station:"Lathe",seconds:2,
                cut:.init(kind:.turn,start:[1,0,reverse ? 2 : 0],end:[1,0,reverse ? 0 : 2]),
                tool:.init(name:"Insert",reach:3,diameter:1))
            let job = FactoryProgram(body:stock.id,blank:.init(diameter:4,length:2),origin:.zero,operations:[pass,seat])
            let schedule = try job.schedule(cell:nil,members:Set(bodies.map(\.id)))
            let report = try await job.measuredStudy(schedule,bodies:bodies,using:g)
            XCTAssertEqual(report.acceptable,reverse)
            XCTAssertEqual(report.connections.first?.engagementMM, reverse ? 1 : 0)
        }
    }

    // MOD-112. A repeated pose still contributes a hit at every requested time.
    func testStockContactReuseStopsWhenHardwareMoves() async throws {
        let stock = try await cube(.zero), pad = try await cube([1,-0.5,0])
        let job = FactoryProgram(body:stock.id,blank:.init(diameter:6,length:2),origin:.zero,
            operations:[.init(name:"Hold",station:"Fixture",seconds:1),
                        .init(name:"Withdraw",station:"Fixture",seconds:1,motion:0)])
        let schedule = try job.schedule(cell:rail(pad),members:[stock.id,pad.id])
        let result = try await job.stockContacts(schedule,bodies:[stock,pad],selected:[],
                                                from:0,to:2,samples:5,clearance:0,using:g)
        XCTAssertEqual(result.sampledSeconds,[0,0.5,1,1.5,2])
        XCTAssertEqual(result.hits.map(\.seconds),[0,0.5,1])
        XCTAssertEqual(result.probes,1)
    }

    // MOD-112. A part inside a rotated tube can be clear but within the requested gap.
    func testStockGapInsideRotatedBore() async throws {
        let stock = try await cube(.zero), insert = try await cube([12,0,0])
        let job = FactoryProgram(body:stock.id,blank:.init(diameter:6,length:5,insideDiameter:4),
            origin:[10,0,0],axis:[1,0,0],radial:[0,1,0],operations:[.init(name:"Hold",station:"Fixture",seconds:1)])
        let schedule = try job.schedule(cell:nil,members:[stock.id,insert.id])
        let gap = 2 - sqrt(2.0)
        let result = try await job.stockContacts(schedule,bodies:[stock,insert],selected:[insert.id],
                                                from:0,to:0,samples:1,clearance:gap,using:g)
        XCTAssertEqual(try XCTUnwrap(result.hits.first?.distanceMM),gap,accuracy:1e-6)
    }

    // MOD-112. A pass may divide the billet or a single turned band.
    func testStockContactsKeepBothSidesOfADividingSlot() async throws {
        let blank = try await cube(.zero), held = try await cube([3,-0.5,1]), inside = try await cube([-0.5,-0.5,1])
        let bodies = [blank,held,inside]
        for stock in [FactoryStock(width:10,depth:10,length:5),FactoryStock(diameter:10,length:5)] {
            var op = FactoryProgram.Operation(name:"Slot",station:"S",seconds:1)
            op.cut = .init(kind:.mill,start:[0,-10,0],end:[0,10,0],radius:1.2)
            let job = FactoryProgram(body:blank.id,blank:stock,origin:.zero,operations:[op])
            let schedule = try job.schedule(cell:nil,members:Set(bodies.map(\.id)))
            let result = try await job.stockContacts(schedule,bodies:bodies,selected:[],
                                                    from:1,to:1,samples:1,clearance:0,using:g)
            XCTAssertEqual(result.hits.map(\.body),[held.id])
            XCTAssertEqual(try XCTUnwrap(result.hits.first?.overlapMM3),1,accuracy:1e-5)
        }
    }

    // MOD-112. An intentionally exempt rigid pair must still be checked
    // against the changing material. Rewind restores the interference.
    func testRemainingStockTracksTheActualCut() async throws {
        let blank = try await cube(.zero), obstacle = try await cube([3,-0.5,1])
        let bodies = [blank,obstacle]
        let lathe = FactoryStock.Cut(kind:.turn,start:[2,0,5],end:[2,0,0])
        let mill = FactoryStock.Cut(kind:.mill,start:[1,0,0],end:[5,0,0],radius:1.2)
        for (stock,cut) in [(FactoryStock(diameter:10,length:5),lathe),
                            (FactoryStock(width:10,depth:10,length:5),mill)] {
            var op = FactoryProgram.Operation(name:"Pass",station:"S",seconds:1)
            op.cut = cut
            let job = FactoryProgram(body:blank.id,blank:stock,origin:.zero,operations:[op],
                                     contacts:[.init(first:blank.id,second:obstacle.id)])
            let schedule = try job.schedule(cell:nil,members:Set(bodies.map(\.id)))
            let result = try await job.stockContacts(schedule,bodies:bodies,selected:[obstacle.id],
                                                     from:0,to:1,samples:3,clearance:0,using:g)
            XCTAssertEqual(result.poses,3)
            XCTAssertEqual(result.hits.first?.seconds,0)
            XCTAssertEqual(try XCTUnwrap(result.hits.first?.overlapMM3),1,accuracy:1e-5)
            XCTAssertFalse(result.hits.contains { $0.seconds == 1 })
            let repeatStart = try await job.stockContacts(schedule,bodies:bodies,selected:[],
                                                         from:0,to:0,samples:1,clearance:0,using:g)
            XCTAssertEqual(repeatStart.hits.first?.body,obstacle.id)
        }
    }
}
