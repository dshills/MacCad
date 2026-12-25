import XCTest
import MacCadCore
import MacCadSketch

final class FactoryProgramTests: XCTestCase {
    typealias Job = FactoryProgram
    let blank = CADID(), left = CADID(), right = CADID(), arm = CADID()
    var ids: Set<CADID> { [blank,left,right,arm] }
    var machine: RobotCell {
        .init(arm:.init(joints:[.init(name:"Ram",kind:.prismatic,pivot:.zero,axis:[0,0,1],lower:-50,upper:50)],
                        toolTip:.zero),links:[[arm]],
              slides:[.init(name:"Left",bodies:[left],parent:nil,axis:[1,0,0],lower:0,upper:20),
                      .init(name:"Right",bodies:[right],parent:nil,axis:[-1,0,0],lower:0,upper:20)],
              steps:[.init(name:"Move",seconds:2,values:[20],slides:[0,0])])
    }
    // MOD-111. A crest-only check misses this failure.
    func testThreadRootWallBudget() throws {
        var job = Job(body:blank,blank:.init(diameter:10,length:20,insideDiameter:7),origin:.zero,
                      operations:[.init(name:"Thread",station:"Turn",seconds:3,
                                        cut:.init(kind:.thread,start:[5,0,1],end:[5,0,16],pitch:1,depth:0.6))])
        job.blank.minimumWallMM = 1
        let schedule = try job.schedule(cell:nil,members:ids)
        let failure = try XCTUnwrap(job.issues(schedule).first { $0.code == "thinWall" })
        XCTAssertEqual(try XCTUnwrap(failure.availableMM),0.9,accuracy:1e-8)
        job.blank.minimumWallMM = 0.9
        XCTAssertFalse(job.issues(schedule).contains { $0.code == "thinWall" })
    }

    // MOD-111. A land turned below the bore has no wall left to measure.
    func testDestroyedLandFailsTheWallBudget() throws {
        var stock = FactoryStock(diameter:20,length:20)
        stock.minimumWallMM = 1
        let bore = FactoryStock.Cut(kind:.bore,start:[6,0,20],end:[6,0,0])
        let turn = FactoryStock.Cut(kind:.turn,start:[5,0,20],end:[5,0,10])
        let job = Job(body:blank,blank:stock,origin:.zero,operations:[
            .init(name:"Turn",station:"Lathe",seconds:1,cut:turn),
            .init(name:"Bore",station:"Lathe",seconds:1,cut:bore)])
        let failure = try XCTUnwrap(job.issues(job.schedule(cell:nil,members:ids)).first { $0.code == "thinWall" })
        XCTAssertEqual(failure.availableMM,0)
        let face = FactoryStock.Cut(kind:.face,start:[10,0,10],end:[0,0,10])
        XCTAssertEqual(try XCTUnwrap(stock.thinnestWall([bore,face])),4,accuracy:1e-9)
        XCTAssertEqual(try XCTUnwrap(stock.thinnestWall([turn,bore,face])),4,accuracy:1e-9)
        let parting = FactoryStock.Cut(kind:.groove,start:[5,0,3],end:[5,0,1])
        XCTAssertEqual(try XCTUnwrap(stock.thinnestWall([bore,parting])),4,accuracy:1e-9)
    }

    // MOD-107. The tool must reach the thread root, not just its crest.
    func testThreadDepthCountsTowardToolReach() throws {
        let job = Job(body:blank,blank:.init(diameter:60,length:50),origin:.zero,operations:[
            .init(name:"Thread",station:"Lathe",seconds:1,
                  cut:.init(kind:.thread,start:[30,0,40],end:[30,0,20],pitch:3,depth:2),
                  tool:.init(name:"Insert",reach:1,diameter:1))])
        let issue = try XCTUnwrap(job.issues(job.schedule(cell:nil,members:ids)).first { $0.code == "reach" })
        XCTAssertEqual(try XCTUnwrap(issue.neededMM),2,accuracy:1e-9)
    }

    // MOD-107. Chuck jaws surround the blank.
    func testChuckZoneCoversEveryDirection() throws {
        let jaws = [CADID(),CADID(),CADID()]
        var cell = machine
        cell.slides = jaws.indices.map { i -> RobotCell.Slide in
            let a = Double(i)*2 * .pi/3
            return .init(name:"Jaw \(i)",bodies:[jaws[i]],parent:nil,axis:[-cos(a),-sin(a),0],lower:0,upper:20)
        }
        cell.steps[0].slides = [0,0,0]
        for p in [Job.Point(18,0,30),Job.Point(0,18,30)] {
            let job = Job(body:blank,blank:.init(diameter:40,length:30),origin:.zero,
                fixture:.init(kind:.chuck,slides:[0,1,2],opening:60,engagement:10,minimumGrip:6),operations:[
                    .init(name:"Hold",station:"Chuck",seconds:1,clamp:true),
                    .init(name:"Drill",station:"Mill",seconds:1,cut:.init(kind:.drill,start:p,end:[p.x,p.y,2],radius:4),
                          tool:.init(name:"Drill",reach:40,diameter:8))])
            let schedule = try job.schedule(cell:cell,members:ids.union(jaws))
            XCTAssertEqual(job.issues(schedule).map(\.code),["jaw"])
        }
    }

    // MOD-106. Consecutive gauges can share stock, but never across a cut.
    func testRepeatedReadingsFollowTheCurrentStock() throws {
        let gauge = Job.Operation(name:"Gauge",station:"Gauge",seconds:1,
                                  probe:.init(start:[1,2,30],direction:[0,0,-1],nominal:5,tolerance:0.01))
        let mill = Job.Operation(name:"Pocket",station:"Mill",seconds:1,
                                 cut:.init(kind:.mill,start:[0,0,25],end:[0,0,15],radius:4))
        let job = Job(body:blank,blank:.init(width:60,depth:40,length:25),origin:.zero,operations:[gauge,gauge,mill,gauge,gauge])
        let values = try job.readings(job.schedule(cell:nil,members:ids),until:5,resolution:32).compactMap(\.measuredMM)
        XCTAssertEqual(values.count,4)
        for (value,expected) in zip(values,[5.0,5,15,15]) { XCTAssertEqual(value,expected,accuracy:1e-7) }
    }

    // MOD-107/109. Corners of the bounding box and the pilot are air.
    func testCutterSweepMustIntersectTheActualBlank() throws {
        func misses(_ stock: FactoryStock, _ a: Job.Point, _ b: Job.Point) throws -> Bool {
            let op = Job.Operation(name:"Slot",station:"Mill",seconds:1,
                cut:.init(kind:.mill,start:a,end:b,radius:1),tool:.init(name:"Mill",reach:10,diameter:2))
            let job = Job(body:blank,blank:stock,origin:.zero,operations:[op])
            return try job.issues(job.schedule(cell:nil,members:ids)).contains { $0.code == "miss" }
        }
        let tube = FactoryStock(diameter:10,length:5,insideDiameter:4)
        XCTAssertTrue(try misses(tube,[4.5,4.5,6],[4.5,4.5,1]))
        XCTAssertTrue(try misses(tube,[-0.5,0,2],[0.5,0,2]))
        XCTAssertFalse(try misses(tube,[-7,0,2],[7,0,2]))
        XCTAssertFalse(try misses(tube,[0,0,2],[1.5,0,2]))
        let block = FactoryStock(width:10,depth:10,length:5)
        XCTAssertTrue(try misses(block,[4,8,2],[8,4,2]))
        XCTAssertFalse(try misses(block,[3,8,2],[8,3,2]))
        XCTAssertFalse(try misses(block,[-10,0,2],[10,0,2]))
    }

    var vise: Job {
        .init(body:blank,blank:.init(width:60,depth:40,length:25),origin:.zero,
              fixture:.init(kind:.viseX,slides:[0,1],opening:80,engagement:8,minimumGrip:6),
              operations:[.init(name:"Seat",station:"Vise",seconds:1,emit:"held",clamp:true),
                          .init(name:"Ram",station:"Slide",seconds:2,motion:0,parallel:true),
                          .init(name:"Probe",station:"Gauge",seconds:1,waitFor:"held",
                                probe:.init(start:[0,0,30],direction:[0,0,-1],nominal:5,tolerance:0.01))])
    }
    // MOD-105/106. Unequal-duration simultaneous axes and a gated probe.
    func testSynchronizedGripAndInspection() throws {
        var p = vise
        let schedule = try p.schedule(cell:machine,members:ids)
        XCTAssertEqual(schedule.seconds,3)
        XCTAssertEqual(schedule.serialSeconds,4)
        XCTAssertEqual(schedule.grip?.travelMM,10)
        XCTAssertEqual(schedule.active(at:0.2),[0,1])
        XCTAssertNil(schedule.gate(inputs:[]).waiting)
        let pose = try schedule.machine.frame(at:1)
        XCTAssertEqual(pose.pose.tip.z,10)
        XCTAssertEqual(pose.slides,[10,10])
        for t in [0.25, 0.8, 1.3, 1.9] {
            let partway = try p.fractions(schedule,at:t)
            let frame = try schedule.machine.frame(at:t)
            XCTAssertEqual(partway[1]*20,frame.pose.tip.z,accuracy:1e-8)
        }
        XCTAssertTrue(try p.study(schedule).acceptable)
        p.blank.width = 50
        p.operations[0].waitFor = "door"
        let changed = try p.schedule(cell:machine,members:ids)
        XCTAssertEqual(changed.grip?.travelMM,15)
        XCTAssertEqual(changed.gate(inputs:[]).waiting,"door")
        XCTAssertNil(changed.gate(inputs:["door"]).waiting)
        p.blank.width = 39
        XCTAssertThrowsError(try p.schedule(cell:machine,members:ids))
        p = vise; p.operations[1].waitFor = "held"
        XCTAssertThrowsError(try p.schedule(cell:machine,members:ids))
        p = vise; p.operations[1].clamp = false
        XCTAssertThrowsError(try p.schedule(cell:machine,members:ids))
    }

    // MOD-107/108. An invalid faster alternative must not win.
    func testStudyRejectsUnreachableFeatureAndChangedSize() throws {
        var a = vise
        a.operations.append(.init(name:"Pocket",station:"Mill",seconds:2,
                                  cut:.init(kind:.mill,start:[0,0,25],end:[0,0,14],radius:4),
                                  tool:.init(name:"End mill",reach:15,diameter:8,cornerRadius:4,accessWidth:10)))
        var b = a
        b.operations[3].seconds = 1
        b.operations[3].tool = .init(name:"Bad mill",reach:9,diameter:8,cornerRadius:3,accessWidth:6)
        b.finishedSize = [60,40,25]; b.allowance = 1
        var c = a
        c.operations[3].seconds = 1.5
        var d = a
        d.operations[0].motion = 999
        let ranked = try Job.compare([a,b,c,d],cell:machine,members:ids,goal:.time)
        XCTAssertEqual(ranked.map(\.index),[2,0,1,3])
        let first = try XCTUnwrap(ranked[0].study)
        XCTAssertGreaterThan(first.wasteMM3,500)
        XCTAssertTrue(first.acceptable)
        XCTAssertEqual(Set(try XCTUnwrap(ranked[2].study).issues.map(\.code)),["access","reach","corner","allowance"])
        XCTAssertNotNil(ranked[3].failure)
        c.operations[2].probe?.nominal = 3
        XCTAssertFalse(try c.study(c.schedule(cell:machine,members:ids)).acceptable)
    }
}
