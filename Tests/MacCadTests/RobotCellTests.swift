import XCTest
import MacCadSketch
import MacCadCore

final class RobotCellTests: XCTestCase {
    let arm = CADID(), shuttle = CADID(), blank = CADID()
    var rig: RobotCell {
        RobotCell(arm: .init(joints: [.init(name: "Wrist", pivot: .zero, axis: [0,0,1], lower: -180, upper: 180)],
                             toolTip: [10,0,0]), links: [[arm]],
                  slides: [.init(name: "Belt", bodies: [shuttle], parent: nil, axis: [1,0,0], lower: 0, upper: 50)],
                  loads: [.init(name: "Blank", bodies: [blank], center: [10,0,0], pickupTolerance: 0.01)],
                  steps: [
                    .init(name: "Grip", seconds: 1, values: [0], slides: [0], waitFor: "ready", emit: "held", load: 0, carrier: 0),
                    .init(name: "Transfer", seconds: 1, values: [90], slides: [15], waitFor: "held", load: 0, carrier: 1),
                    .init(name: "Unload", seconds: 1, values: [0], slides: [40], load: 0, carrier: -1),
                    .init(name: "Return", seconds: 1, values: [-90], slides: [0])])
    }

    // MOD-100/101. The conveyor has moved before receiving the rotating workpiece.
    func testSignalsAndReverseHandoff() throws {
        let cell = try JSONDecoder().decode(RobotCell.self, from: JSONEncoder().encode(rig))
        XCTAssertEqual(cell,rig)
        try cell.validate(members: [arm,shuttle,blank])
        let paused = try cell.frame(at: 4)
        XCTAssertEqual(paused.seconds,0)
        XCTAssertEqual(paused.waiting,"ready")
        let end = try cell.frame(at: 4, signals: ["ready"])
        XCTAssertEqual(end.carriers,[-1])
        XCTAssertEqual(end.centers[0].x,25,accuracy:1e-8)
        XCTAssertEqual(end.centers[0].y,10,accuracy:1e-8)
        XCTAssertEqual(end.workpieces[0].point([11,0,0]).y,11,accuracy:1e-8)
        let transfer = try cell.frame(at: 2, signals: ["ready"])
        XCTAssertEqual(transfer.carriers,[1])
        XCTAssertEqual(transfer.centers[0].x,0,accuracy:1e-8)
        XCTAssertEqual(transfer.centers[0].y,10,accuracy:1e-8)
        XCTAssertEqual(try cell.frame(at: 1, signals: ["ready"]).carriers,[0])
        XCTAssertEqual(cell.motion(end).keys.count,3)
    }

    func testRejectsMissedGripDuplicateLinkAndOvertravel() throws {
        let ids: Set<CADID> = [arm,shuttle,blank]
        var bad = rig
        bad.steps[0].values = [40]
        XCTAssertThrowsError(try bad.validate(members:ids))
        bad = rig; bad.links = [[blank]]
        XCTAssertThrowsError(try bad.validate(members:ids))
        bad = rig; bad.steps[2].slides = [51]
        XCTAssertThrowsError(try bad.validate(members:ids))
        bad = rig; bad.steps[1].carrier = 2
        XCTAssertThrowsError(try bad.validate(members:ids))
        XCTAssertThrowsError(try bad.frame(at:4,signals:["ready"]))
    }

    func testTouchCountsAsBlockedAtZeroMargin() throws {
        var cell = rig
        cell.obstacles = [.init(name:"Stop", minimum:[10,-1,-1], maximum:[12,1,1])]
        XCTAssertEqual(try cell.study(samples:4,signals:[],margin:0).firstViolationSeconds,0)
    }

    // MOD-99/102. Moving anchors and swept keepouts use the same replay coordinates.
    func testSampledContactAndRouteFollowLink() throws {
        var cell = rig
        cell.obstacles = [.init(name: "Post",minimum: [-1,8,-1],maximum:[1,11,1])]
        cell.routes = [.init(name: "Line",route: .init(anchors: [[10,0,0],[40,0,0]],radiusMM: 1,bendRadiusMM: 3),parents:[0,-1])]
        try cell.validate(members:[arm,shuttle,blank])
        let report = try cell.study(samples:5,signals:["ready"],margin:1)
        XCTAssertEqual(report.firstViolationSeconds,2)
        XCTAssertGreaterThan(report.services[0].recommendedLengthMM,40)
        XCTAssertEqual(try cell.study(samples:5,signals:[],margin:1).waiting,"ready")
    }
}
