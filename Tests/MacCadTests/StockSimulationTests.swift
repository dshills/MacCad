import Foundation
import MacCadSketch
import XCTest
@testable import MacCad

final class StockSimulationTests: XCTestCase {
    func testFacingAndTaperPlaybackUsePhysicalVolumeAndDetectChuck() throws {
        let shape = TurningProfile([Point2(0,10),Point2(20,5),Point2(20,0),Point2(0,0)])
        let volume = Double.pi*20*175/3
        let tooling = TurningSetup.sample(shape)
        let raw = try TurningSetup.plan(shape,volume:volume,tooling:tooling)
        let sim = try StockSimulation(.lathe(raw),grip:4)
        XCTAssertEqual(sim.steps.map(\.operation),["Face ends","Turn taper"])
        let face = sim.steps[0], taper = sim.steps[1]
        XCTAssertEqual(face.removedMM3,Double.pi*121*4,accuracy:1e-8)
        XCTAssertEqual(taper.contacts.first?.obstacle,"Chuck jaws")
        XCTAssertEqual(try sim.state(at:0).remainingMM3,raw.stockVolumeMM3)
        let halfway = try sim.state(at:(taper.startSeconds+8+taper.endSeconds)/(2*sim.cycleSeconds))
        let tool = try XCTUnwrap(halfway.tool)
        let expected = Double.pi*tool.xMM*(121-(100+10*tool.yMM+tool.yMM*tool.yMM)/3)
        XCTAssertEqual(halfway.removedMM3,face.removedMM3+expected,accuracy:1e-5)
        XCTAssertEqual(halfway.cutFraction,0.5,accuracy:1e-9)
        XCTAssertGreaterThan(tool.xMM,10)
        XCTAssertEqual(try sim.state(at:1).remainingMM3,volume,accuracy:1e-7)
        XCTAssertEqual(try sim.state(at:1).excessMM3,0)
        XCTAssertThrowsError(try sim.state(at:1.01))
        XCTAssertThrowsError(try sim.state(at:.nan))
        XCTAssertThrowsError(try StockSimulation(.lathe(raw),grip:21))
        XCTAssertThrowsError(try StockSimulation(.lathe(raw),sequence:[0,1]))
        XCTAssertThrowsError(try StockSimulation(.lathe(TurningSetup.plan(shape,volume:volume+1,tooling:tooling))))
    }

    func testMillSequenceRecomputesCostAndReportsLimitingStation() throws {
        let m = MillSetup.Machine(travelXMM:200,travelYMM:150,travelZMM:100,stockXMM:100,stockYMM:60,stockZMM:10,
                                  cutterMM:4,fluteMM:12,reachMM:15,holderMM:20,sinkMM:16,angleDegrees:90,
                                  jawHeightMM:16,jawWidthMM:5)
        let a = MillSetup.Station(x:30,y:30), b = MillSetup.Station(x:30,y:9)
        let drill = MillSetup.Operation(id:1,group:1,side:"Top",kind:"Through bore",diameterMM:6,depthMM:10,
                                       removedMM3:180 * .pi,centers:[a,b],warnings:[])
        let sink = MillSetup.Operation(id:2,group:1,side:"Top",kind:"Countersink",diameterMM:10,depthMM:2,
                                      removedMM3:88 * .pi/3,centers:[a,b],warnings:[])
        let blind = MillSetup.Operation(id:3,group:2,side:"Bottom",kind:"Blind pocket",diameterMM:8,depthMM:4,
                                       removedMM3:64 * .pi,centers:[.init(x:70,y:40)],warnings:[])
        let raw = MillSetup.Report(machine:m,widthMM:100,heightMM:60,thicknessMM:10,stockVolumeMM3:60_000,
                                   removalMM3:drill.removedMM3+sink.removedMM3+blind.removedMM3,
                                   setups:["Top","Bottom"],warnings:[],operations:[drill,sink,blind],
                                   dimensions:["group_1_diameter":6],inspection:[],scope:"Fixture")
        let sim = try StockSimulation(.mill(raw))
        let first = sim.steps[0]
        XCTAssertEqual(first.contacts.map(\.object),["Holder"])
        XCTAssertEqual(first.contacts.first?.station,2)
        // 2 mm radial overlap, 1 mm axial overlap. Axial separation is the smaller correction.
        XCTAssertEqual(first.contacts.first?.clearanceMM,-1)
        let mid = try sim.state(at:(first.endSeconds/2 + 4)/sim.cycleSeconds)
        XCTAssertEqual(mid.station,2)
        XCTAssertEqual(mid.removedMM3,drill.removedMM3/2,accuracy:1e-7)
        XCTAssertEqual(mid.tool?.depthMM,0)
        XCTAssertEqual(try sim.state(at:1).remainingMM3,60_000-raw.removalMM3,accuracy:1e-8)
        let flip = try StockSimulation(.mill(raw),sequence:[1,3,2])
        XCTAssertEqual(flip.estimate.setupCount,3)
        XCTAssertEqual(flip.estimate.batchCost-sim.estimate.batchCost,22.5,accuracy:1e-7)
        XCTAssertEqual(try flip.state(at:1).excessMM3,0)
        XCTAssertEqual(try flip.state(at:1).tool?.depthMM,2)
        XCTAssertThrowsError(try StockSimulation(.mill(raw),sequence:[2,1,3]))
        XCTAssertThrowsError(try StockSimulation(.mill(raw),sequence:[1,1,3]))
        XCTAssertThrowsError(try StockSimulation(.mill(raw),grip:0))
    }
}
