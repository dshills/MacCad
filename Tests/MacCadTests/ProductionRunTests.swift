import XCTest
import MacCadCore
import MacCadSketch
@testable import MacCad

// MOD-172 / SCOPE-03. Production evidence must be reproducible without a window.
final class ProductionRunTests: XCTestCase {
    private func fixture(_ config: ProductionRun.Settings = .init(), rows: [[Double]] = [],
                     clearance: ProductionRun.Clearance? = nil, shared: Bool = false) throws -> ProductionRun {
        let spans: [StackAnalysis.Span] = [0.015, 0.005].enumerated().map { i, width in
            let term = StackAnalysis.Term(body: CADID(), firstFace: "a", secondFace: "b",
                direction: i == 0 ? .add : .subtract, deviationsMM: [-width,width], processGroup: shared ? "fixture" : nil)
            return .init(term: term, name: "Spacer", firstMM: .zero, secondMM: [24,0,0], axis: [1,0,0], lengthMM: 24)
        }
        let study = AxialToleranceStudy(terms: spans.map(\.term), targetMM: [-0.01,0.01], stiffnessNPerMM: 2000)
        var options = config
        if options.processes.isEmpty { options.processes = [.init(), .init()] }
        return try ProductionRun(study: study, spans: spans, settings: options,
                                 columns: rows.isEmpty ? [] : [0,1], rows: rows, clearance: clearance)
    }

    func testNormalChainMatchesAnalyticalDistributionAndReplaysAnExactUnit() throws {
        let lot = try fixture()
        let r = try lot.simulate(lot.original, seed: 29)
        XCTAssertEqual(r.samples, 10000)
        XCTAssertEqual(r.sigmaMM, sqrt(0.00025)/3, accuracy: 0.00016)
        XCTAssertEqual(r.yieldPercent, 94.22, accuracy: 1)
        XCTAssertEqual(r.bins.reduce(0,+), r.samples)
        XCTAssertFalse(r.worstCasePass)
        let failure = try XCTUnwrap(r.examples.first { $0.outcome == .below })
        let again = try lot.simulate(lot.original, seed: 29, replay: failure.index)
        XCTAssertEqual(again.examples.first { $0.index == failure.index }?.deviationsMM, failure.deviationsMM)
        XCTAssertEqual(try XCTUnwrap(failure.peakPreloadN), -failure.coldMM * 2000, accuracy: 1e-9)
        XCTAssertThrowsError(try lot.simulate(lot.original, seed: 29, replay: 10001))
        let grouped = try fixture(shared: true)
        XCTAssertEqual(try grouped.simulate(grouped.original, seed: 29).sigmaMM, 0.01/3, accuracy: 0.00012)
    }

    func testPairedRowsConfidenceAndSeparateFailureModes() throws {
        var options = ProductionRun.Settings(processes: [.init(column: "a"),.init(column: "b")], precisionPP: 0.4)
        let rows = [[0.02,0.02],[-0.03,-0.03]]
        let lot = try fixture(options, rows: rows)
        let r = try lot.simulate(lot.original, seed: 1)
        XCTAssertEqual(r.precisionReached, true)
        XCTAssertLessThan(r.samples, 10000)
        XCTAssertEqual(r.passed, r.samples)
        XCTAssertLessThan(r.confidence95Percent.x, 100)
        XCTAssertEqual(r.confidence95Percent.y, 100)
        XCTAssertEqual(r.sigmaMM, 0)
        let motion = try fixture(options, rows: rows, clearance: .init(gapMM: 0.01, requiredMM: 0.02, overlap: false))
        XCTAssertEqual(try motion.simulate(motion.original, seed: 1).examples.first?.outcome, .clearance)
        options.processes[1].ppmPerC = 12
        options.temperatureChangeC = 50
        options.precisionPP = 0.001
        let warm = try fixture(options, rows: rows)
        let hot = try warm.simulate(warm.original, seed: 1)
        XCTAssertEqual(hot.precisionReached, false)
        XCTAssertEqual(hot.counts["thermal"], 10000)
        XCTAssertGreaterThan(hot.confidence95Percent.y, 0)
        XCTAssertThrowsError(try fixture(options, rows: rows, shared: true))
    }

    func testSearchRespectsLocksAndCostAndUsesFreshValidation() throws {
        let options = ProductionRun.Settings(processes: [.init(weight: 3), .init(locked: true)], optimize: true)
        let lot = try fixture(options)
        let plans = try lot.optimize()
        XCTAssertEqual(plans.count, 3)
        let best = try XCTUnwrap(plans.first)
        XCTAssertTrue(best.meetsTarget)
        XCTAssertLessThan(best.change.scale[0], 1)
        XCTAssertEqual(best.relativeCost, (3 / best.change.scale[0] + 1) / 4, accuracy: 1e-10)
        for plan in plans {
            XCTAssertNotEqual(plan.validationSeed, lot.study.seed)
            XCTAssertEqual(plan.proposedTerms[1], lot.study.terms[1])
            XCTAssertEqual(plan.meetsTarget, plan.validation.confidence95Percent.x >= 99)
        }
        var locked = options
        locked.processes[0].locked = true
        XCTAssertTrue(try fixture(locked).optimize().isEmpty)
    }

    func testThermalAndContactLimitsAndConservativeIntervals() throws {
        let gap = try fixture(clearance: .init(gapMM: 0, requiredMM: 0, overlap: false))
        XCTAssertEqual(gap.reading([0,0],gap.original).outcome, .clearance)
        let interval = ProductionRun.interval(passed: 1000, total: 1000, looks: 1)
        XCTAssertEqual(interval.x, 100 * pow(0.025, 0.001), accuracy: 1e-9)
        XCTAssertLessThan(ProductionRun.interval(passed: 1000, total: 1000, looks: 5).x, interval.x)
        let triangular = try fixture(.init(processes: [.init(triangular:true),.init(triangular:true)]))
        let r = try triangular.simulate(triangular.original, seed: 12)
        XCTAssertEqual(r.sigmaMM, sqrt(0.00025 / 6), accuracy: 0.0002)
        XCTAssertTrue(r.binLimitsMM.x >= -0.02 && r.binLimitsMM.y <= 0.02)
    }
}
