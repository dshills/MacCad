import XCTest
@testable import MacCad

final class DriveEngineeringTests: XCTestCase {
    private typealias Engine = DriveEngineering

    func testNautilusReductionPowerBacklashAndDifferential() throws {
        var study = Engine.Study()
        study.differential = true
        study.inputs.leftSpeedFraction = 0
        let report = try study.run(), drive = report.drive
        XCTAssertEqual(drive.ratio, 9.6, accuracy: 1e-10); XCTAssertEqual(drive.outputRPM, 125, accuracy: 1e-10)
        XCTAssertEqual(drive.outputNm, 104.0560128, accuracy: 1e-8); XCTAssertEqual(drive.stages[1].planetTeeth, 20)
        XCTAssertEqual(drive.stages[1].tangentialN * 4 * 0.045, drive.stages[0].outputNm, accuracy: 1e-10)
        XCTAssertEqual(drive.stages.reduce(0.0) { $0 + $1.lossW }, drive.lossW, accuracy: 1e-10)
        let upper = 0.06 / (32 * 2 * 0.85), carrier = upper / 4 + 4 * 0.06 / (4.5 * 80)
        let lower = carrier / 1.8 + 0.06 / (36 * 2 * 0.85)
        XCTAssertEqual(drive.outputBacklashDegrees, lower * 180 / .pi, accuracy: 1e-10)
        let diff = try XCTUnwrap(drive.differential)
        XCTAssertEqual(diff.leftRPM, 0); XCTAssertEqual(diff.rightRPM, 250, accuracy: 1e-10)
        XCTAssertEqual(diff.leftPowerW + diff.rightPowerW + diff.lossW + drive.lossW, drive.inputPowerW, accuracy: 1e-8)
        XCTAssertTrue(report.result.violations.isEmpty); XCTAssertEqual(report.result.remainingPreloadN, 0)
        study.inputs.preloadN = 1000
        let retained = try study.run()
        XCTAssertGreaterThan(retained.result.remainingPreloadN, 100)
        XCTAssertEqual(retained.supportB.axialN - retained.supportA.axialN, 1200 + drive.stages[2].axialN, accuracy: 1e-8)
    }

    func testSimpleBeamClosedFormAndReversedThrust() throws {
        var study = Engine.Study()
        study.stages = [.init(kind:.spur, driverTeeth:30, drivenTeeth:30, moduleMM:2, efficiency:1, lashMM:0)]
        study.inputs.spanMM = 100
        study.inputs.gearMM = 50
        study.inputs.couplingMM = 100
        study.inputs.thrustN = 0
        study.inputs.preloadN = 0
        let report = try study.run(), force = 400 / cos(20 * Double.pi / 180)
        let moment = Double.pi * (pow(40.0,4) - pow(14.0,4)) / 64, bend = force * 1_000_000 / (48 * 200_000 * moment)
        XCTAssertEqual(report.result.peakStationMM, 50)
        XCTAssertEqual(report.result.peakDeflectionMM, bend, accuracy: 1e-12)
        XCTAssertEqual(report.supportA.radialN, force / 2, accuracy: 1e-9)
        XCTAssertEqual(report.supportB.radialN, force / 2, accuracy: 1e-9)
        let life = pow(35_500 / (force / 2), 3) * 1e6 / (60 * 1200)
        XCTAssertEqual(try XCTUnwrap(report.result.lifeHours), life, accuracy: life * 1e-10)
        study.inputs.gearMM = -40
        study.inputs.thrustN = -500
        study.inputs.preloadN = 100
        let overhung = try study.run()
        XCTAssertEqual(overhung.supportA.radialN, force * 1.4, accuracy: 1e-9)
        XCTAssertEqual(overhung.supportB.radialN, force * 0.4, accuracy: 1e-9)
        XCTAssertEqual(overhung.supportA.axialN, 500); XCTAssertEqual(overhung.supportB.axialN, 0)
        for s in overhung.trace where s.xMM == 0 || s.xMM == 100 { XCTAssertEqual(s.deflectionMM, 0, accuracy: 1e-12) }
    }

    func testSearchFiltersBeforeRankingAndRejectsInvalidInputs() throws {
        var study = Engine.Study()
        var grid = Engine.Search(bearings:["6208","7208BW"], materials:[.steel], insideMM:[0,14],
                                 preloadN:[250,1000], objective:.mass)
        study.limits.minRemainingPreloadN = 100
        let options = try Engine.optimize(study, search:grid)
        XCTAssertEqual(options.evaluated, 8); XCTAssertEqual(options.rejectedBy["Retained preload"], 4)
        XCTAssertEqual(options.feasible, 4)
        // The equally sized 6208 has lower life for the same material, mass, yield and price.
        XCTAssertEqual(options.alternatives.map(\.bearing), ["7208BW","7208BW"])
        XCTAssertEqual(options.alternatives.map(\.insideMM), [14,0])
        grid.objective = .stiffness
        XCTAssertEqual(try Engine.optimize(study, search:grid).alternatives.first?.insideMM, 0)
        study.limits.maxDeflectionMM = 0
        XCTAssertEqual(try Engine.optimize(study, search:grid).feasible, 0)
        grid.preloadN = [1000,1000]
        XCTAssertThrowsError(try Engine.optimize(study, search:grid))
        study.stages[1].planets = 3
        XCTAssertThrowsError(try study.run())
        study.stages = [.sample(.worm)]
        XCTAssertEqual(try study.run().drive.outputRPM, 60)
        study.inputs.insideMM = 40
        XCTAssertThrowsError(try study.run())
    }

    @MainActor func testMCPStudyAndComparison() throws {
        typealias Object = MacCadMCP.Object
        let api = MacCadMCP(application: Application())
        var images: [Data] = []
        let example = try api.driveEngineering(.init(values:["action":"example"]),pngs:&images)
        let request: Object = ["action":"optimize", "stages":try XCTUnwrap(example["stages"]),
                               "inputs":["preloadN":1000], "limits":["minRemainingPreloadN":100],
                               "grid":["bearings":["7208BW"],"materials":["steel"],"insideMM":[14],
                                       "preloadN":[250,1000]] as Object, "image":true]
        XCTAssertTrue(MacCadMCP.driveEngineeringTool.accepts(request))
        let reply = try api.driveEngineering(.init(values:request),pngs:&images)
        XCTAssertEqual(images.first?.prefix(4), Data([137,80,78,71]))
        let comparison = try XCTUnwrap(reply["search"] as? Object)
        XCTAssertEqual(comparison["evaluated"] as? Int, 2)
        let options = try XCTUnwrap(comparison["alternatives"] as? [Object])
        XCTAssertEqual(options.count, 1); XCTAssertEqual(options.first?["preloadN"] as? Double, 1000)
        XCTAssertThrowsError(try api.driveEngineering(.init(values:["action":"analyze", "bearing":"6204",
                                                  "inputs":["shaftMM":40]]),pngs:&images))
        XCTAssertThrowsError(try api.driveEngineering(.init(values:["action":"analyze",
                                                  "bindings":["insideMM":"bore"]]),pngs:&images))
    }
}

extension DriveEngineeringTests {
    func testIndexSpacesWrapAndCloseExactly() throws {
        var start = 1
        for i in 0..<37 {
            let plan = try Engine.IndexPlan(divisions: 37, circles: [37, 15, 74], step: i)
            XCTAssertEqual([plan.turns,plan.holes,plan.circle,plan.sectorPins], [1,3,37,4])
            XCTAssertEqual(plan.startHole, start)
            XCTAssertEqual(plan.endHole, (start + 2) % 37 + 1)
            XCTAssertEqual(plan.alternatives.map(\.holes), [6])
            XCTAssertEqual(plan.angleDegrees, Double(i) * 360 / 37)
            XCTAssertNil(plan.differential)
            start = plan.endHole
        }
        XCTAssertEqual(start, 1)
        let whole = try Engine.IndexPlan(divisions: 8, step: 7)
        XCTAssertEqual(whole.turns, 5)
        XCTAssertEqual(whole.holes, 0)
        XCTAssertEqual(whole.startHole, whole.endHole)
        XCTAssertEqual(whole.nextAngleDegrees, 360)
        XCTAssertThrowsError(try Engine.IndexPlan(divisions: 37, step: 37))
        XCTAssertThrowsError(try Engine.IndexPlan(divisions: 37, wormRatio: 0))
        XCTAssertThrowsError(try Engine.IndexPlan(divisions: 37, circles: []))
    }

    func testDifferentialIndexingIdentityAndFiniteStock() throws {
        for (n, inventory, direction) in [(63,[40,64],1), (65,[40,64],-1), (127,[24,48,40,64],1)] {
            let plan = try Engine.IndexPlan(divisions: n, circles: [16], changeGears: inventory)
            let train = try XCTUnwrap(plan.differential)
            let ratio = train.changes.reduce(Double(direction)) { $0 * Double($1.driver) / Double($1.driven) }
            XCTAssertEqual(ratio, train.plateTurnsPerWorkTurn, accuracy: 1e-12)
            let advance = Double(plan.turns) + Double(plan.holes) / Double(plan.circle)
            XCTAssertEqual(Double(n) * advance + ratio, 40, accuracy: 1e-12)
            XCTAssertEqual(train.changes.count, inventory.count / 2)
        }
        XCTAssertThrowsError(try Engine.IndexPlan(divisions: 127, circles: [16], changeGears: [24,48,40]))
    }

    @MainActor func testIndexMCPReportsAnglesAndRendersSector() throws {
        let api = MacCadMCP(application: Application())
        var images: [Data] = []
        let args: MacCadMCP.Object = ["action":"index", "step":12, "divisions":37, "circles":[37], "image":true]
        XCTAssertTrue(MacCadMCP.driveEngineeringTool.accepts(args))
        let plan = try api.driveEngineering(.init(values: args), pngs: &images)
        XCTAssertEqual(plan["startHole"] as? Int, 37)
        XCTAssertEqual(plan["endHole"] as? Int, 3)
        XCTAssertEqual(plan["sectorPins"] as? Int, 4)
        XCTAssertEqual(images.first?.prefix(4), Data([137,80,78,71]))
        XCTAssertThrowsError(try api.driveEngineering(.init(values:["action":"index", "divisions":17, "grid":[:]]),pngs:&images))
        XCTAssertThrowsError(try api.driveEngineering(.init(values:["action":"analyze", "divisions":17]),pngs:&images))
    }
}
