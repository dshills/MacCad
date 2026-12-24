import Foundation
import MacCadSketch
import XCTest
@testable import MacCad
@testable import MacCadCore

final class EngineeringReviewTests: XCTestCase {
    // MOD-113. The process assumption may cancel a common shift, never the drawing limits.
    @MainActor func testSharedProcessAndIndependentUniformVariation() async throws {
        let x = SIMD3<Double>(1, 0, 0)
        func span(_ sign: StackAnalysis.Direction, _ model: StackAnalysis.Distribution? = nil) -> StackAnalysis.Span {
            let term = StackAnalysis.Term(body: CADID(), firstFace: "a", secondFace: "b", direction: sign,
                                          deviationsMM: [-0.03, 0.03], processGroup: model == nil ? "Fixture" : nil,
                                          distribution: model)
            return .init(term: term, name: "Race", firstMM: .zero, secondMM: x * 10, axis: x, lengthMM: 10)
        }
        let pair = [span(.add), span(.subtract)]
        var study = AxialToleranceStudy(terms: pair.map(\.term), targetMM: [-0.04, 0.04])
        let common = try await StackAnalysis.compute(study, spans: pair)
        XCTAssertFalse(common.worstCasePass)
        XCTAssertEqual(common.processCount, 1)
        XCTAssertEqual(common.independentSigmaMM, sqrt(2) * 0.01, accuracy: 1e-12)
        XCTAssertEqual(common.sigmaMM, 0)
        XCTAssertNil(common.normalCpk)
        XCTAssertEqual(common.simulatedYieldPercent, 100)
        study.terms[1].distribution = .uniform
        XCTAssertThrowsError(try study.validate())
        let mixed = pair + [span(.add, .uniform)]
        study.terms = mixed.map(\.term)
        let result = try await StackAnalysis.compute(study, spans: mixed)
        XCTAssertEqual(result.processCount, 2)
        XCTAssertEqual(result.sigmaMM, 0.03 / sqrt(3), accuracy: 1e-12)
        XCTAssertNil(result.normalCpk)
        XCTAssertEqual(result.contributors.first?.index, 3)
        XCTAssertEqual(try XCTUnwrap(result.contributors.first?.variancePercent), 100, accuracy: 1e-10)
    }

    @MainActor func testSavedStackUndoAndManifestRoundTrip() async throws {
        let (history, stock, _) = try await makeStockHistory(thickness: 10)
        let terms = ["base", "step"].map { name in
            AxialToleranceStudy.Term(body: stock.id, firstFace: name, secondFace: "upper",
                                     direction: .add, deviationsMM: [-0.02, 0.01])
        }
        let study = AxialToleranceStudy(terms: terms)
        XCTAssertThrowsError(try history.saveToleranceStudy(study, named: " "))
        XCTAssertTrue(try history.saveToleranceStudy(study, named: "Shim"))
        XCTAssertFalse(try history.saveToleranceStudy(study, named: "Shim"))
        let manifest = history.current.package.manifest
        let copy = try JSONDecoder().decode(PartManifest.self, from: JSONEncoder().encode(manifest))
        XCTAssertEqual(copy.toleranceStudies?["Shim"], study)
        XCTAssertEqual(history.current.active[stock.id], stock.version)
        history.undo()
        XCTAssertNil(history.current.package.manifest.toleranceStudies)
        history.redo()
        XCTAssertTrue(try history.saveToleranceStudy(nil, named: "Shim"))
        XCTAssertNil(history.current.package.manifest.toleranceStudies)
    }
}
