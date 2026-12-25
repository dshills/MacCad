import Foundation
import PDFKit
import MacCadSketch
import XCTest
@testable import MacCad

final class StockSimulationTests: XCTestCase {
    func testFacingAndTaperPlaybackUsePhysicalVolumeAndDetectChuck() throws {
        let shape = TurningProfile([Point2(0,10),Point2(20,5),Point2(20,0),Point2(0,0)]), volume = Double.pi*20*175/3
        let tooling = TurningSetup.sample(shape), raw = try TurningSetup.plan(shape,volume:volume,tooling:tooling)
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
        XCTAssertEqual(halfway.cutFraction,0.5,accuracy:1e-9); XCTAssertGreaterThan(tool.xMM,10)
        XCTAssertEqual(try sim.state(at:1).remainingMM3,volume,accuracy:1e-7)
        XCTAssertEqual(try sim.state(at:1).excessMM3,0); XCTAssertThrowsError(try sim.state(at:1.01))
        XCTAssertThrowsError(try sim.state(at:.nan)); XCTAssertThrowsError(try StockSimulation(.lathe(raw),grip:21))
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
        let sim = try StockSimulation(.mill(raw)), first = sim.steps[0]
        XCTAssertEqual(first.contacts.map(\.object),["Holder"])
        XCTAssertEqual(first.contacts.first?.station,2)
        // 2 mm radial overlap, 1 mm axial overlap. Axial separation is the smaller correction.
        XCTAssertEqual(first.contacts.first?.clearanceMM,-1)
        let mid = try sim.state(at:(first.endSeconds/2 + 4)/sim.cycleSeconds)
        XCTAssertEqual(mid.station,2); XCTAssertEqual(mid.removedMM3,drill.removedMM3/2,accuracy:1e-7)
        XCTAssertEqual(mid.tool?.depthMM,0)
        XCTAssertEqual(try sim.state(at:1).remainingMM3,60_000-raw.removalMM3,accuracy:1e-8)
        let flip = try StockSimulation(.mill(raw),sequence:[1,3,2])
        XCTAssertEqual(flip.estimate.setupCount,3)
        XCTAssertEqual(flip.estimate.batchCost-sim.estimate.batchCost,22.5,accuracy:1e-7)
        XCTAssertEqual(try flip.state(at:1).excessMM3,0); XCTAssertEqual(try flip.state(at:1).tool?.depthMM,2)
        XCTAssertThrowsError(try StockSimulation(.mill(raw),sequence:[2,1,3]))
        XCTAssertThrowsError(try StockSimulation(.mill(raw),sequence:[1,1,3]))
        XCTAssertThrowsError(try StockSimulation(.mill(raw),grip:0))
        XCTAssertThrowsError(try StockSimulation(.mill(raw),noseRadiusMM:0))
        let plan = ManufacturingPlan(flip)
        XCTAssertEqual(plan.suggestedSequence,[1,2,3]); XCTAssertEqual(plan.features.map(\.id),[1,3,2])
        let recess = try XCTUnwrap(plan.features.last)
        XCTAssertEqual(recess.requiredReachMM,5,accuracy:1e-9); XCTAssertEqual(recess.reachMarginMM,10,accuracy:1e-9)
        let actualTip = try XCTUnwrap(flip.state(at:1).tool?.tipDepthMM)
        XCTAssertEqual(actualTip,5,accuracy:1e-9)
        // At y=6 and depth 2, the rim of an Ø16, 90° sink is outside
        // the plate. A cylindrical envelope would falsely flag this jaw.
        var clamped = m
        clamped.jawHeightMM = 10
        let sinkTool = MillCutter(machine:clamped,sink:true,diameter:10,pilot:6)
        XCTAssertEqual(sinkTool.margins(offset:6,thickness:10,depth:2).cutter,1,accuracy:1e-9)
        XCTAssertLessThan(sinkTool.margins(offset:4,thickness:10,depth:2).cutter,0)
        XCTAssertEqual(plan.inspection.first?.instrument,"Bore gauge")
    }

    @MainActor func testAutoSizedSpindleReportsInspectionAndExportsDimensionedPacket() throws {
        let shape = TurningProfile([Point2(0,10),Point2(7,10),Point2(7,8),Point2(11,8),Point2(11,10),Point2(25,10),Point2(25,0),Point2(0,0)])
        let volume = Double.pi * (21*100+4*64), sample = TurningSetup.sample(shape)
        let tools = try BlankSelection.lathe(sample,for:shape,pitch:5)
        XCTAssertEqual(tools.stockDiameterMM,25); XCTAssertEqual(tools.stockLengthMM,30)
        XCTAssertThrowsError(try BlankSelection.lathe(sample,for:shape,pitch:0))
        XCTAssertEqual(try BlankSelection.round(584.2,pitch:25.4),584.2,accuracy:1e-9)
        XCTAssertEqual(try BlankSelection.round(584.3,pitch:25.4),609.6,accuracy:1e-9)
        let reading = TurningSetup.Reading(dimension:"station_1",actualMM:7.1,lowerMM:-0.02,upperMM:0.02)
        let report = try TurningSetup.plan(shape,volume:volume,tooling:tools,readings:[reading])
        let setup = StockSimulation.Setup.lathe(report)
        XCTAssertThrowsError(try StockSimulation(setup,noseRadiusMM:2))
        let sim = try StockSimulation(setup,sequence:setup.suggestedSequence,noseRadiusMM:0.6)
        let plan = ManufacturingPlan(sim)
        XCTAssertEqual(plan.utilizationPercent,volume/(Double.pi*12.5*12.5*30)*100,accuracy:1e-9)
        let residual = try XCTUnwrap(sim.steps.first { $0.operation == "Groove" }?.grooveResidualMM3)
        XCTAssertGreaterThan(residual,0)
        let sharp = try StockSimulation(setup,noseRadiusMM:0)
        XCTAssertNil(sharp.steps.first { $0.operation == "Groove" }?.grooveResidualMM3)
        let station = try XCTUnwrap(plan.inspection.first { $0.dimension == "station_1" })
        XCTAssertEqual(station.results.first?.passed,false); XCTAssertEqual(station.nominalMM,7)
        let packet = SetupPacket(sim,plan:plan), pdf = try XCTUnwrap(PDFDocument(data:packet.pdf()))
        XCTAssertEqual(pdf.pageCount,packet.pages.count)
        let text = try XCTUnwrap(pdf.string)
        XCTAssertTrue(text.contains("Setup drawing"))
        XCTAssertTrue(text.contains("Groove"))
        // PDFKit can put underscores and monospaced numbers on separate lines.
        XCTAssertTrue(text.filter { !$0.isWhitespace }.contains("station_1"))
        XCTAssertTrue(text.contains("Fail"))
    }
}
