import Foundation
import MacCadSketch
import simd
import XCTest
@testable import MacCad
@testable import MacCadCore

final class EngineeringReviewTests: XCTestCase {
    // MOD-125. The process assumption may cancel a common shift, never the drawing limits.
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

extension EngineeringReviewTests {
    // MOD-43 and MOD-127. use actual material spans and the current assembly, not nominal stock bounds.
    @MainActor func testBlindHoleFloorAndBlockedEntry() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, direction: .reverse, geometry: service)
        let point = SIMD3<Double>(18, 20, 0)
        let hole = try await addHole(on: stock, at: point, diameter: 4, depth: .blind(7.5), in: history, geometry: service)
        let settings = ManufacturingChecks.Settings.defaults(for: .cnc)
        let base = try await ManufacturingChecks.evaluate(history.current, settings: settings, using: service)
        let floor = try XCTUnwrap(base.findings.first { $0.kind == .thinFloor && $0.featureID == hole.id })
        XCTAssertEqual(try XCTUnwrap(floor.measuredValue), 0.5, accuracy: 1e-6)
        XCTAssertFalse(base.findings.contains { $0.kind == .obstructedEntry || $0.kind == .missingFastener })
        let (_, cover) = try await makeStock(in: history, size: Point2(10, 10), origin: Point2(13, 15), thickness: 2)
        let report = try await ManufacturingChecks.evaluate(history.current, settings: settings, using: service)
        let blocked = try XCTUnwrap(report.findings.first { $0.kind == .obstructedEntry })
        XCTAssertEqual(blocked.bodyIDs, [stock.id, try bodyFor(cover.id, in: history).id])
        XCTAssertEqual(blocked.positions, [1])
        XCTAssertEqual(blocked.pointsMM, [point])
        XCTAssertTrue(report.isComplete, report.incompleteReasons.joined(separator: ", "))
    }

    @MainActor func testClearanceSeatTracksMatchingSocketHeadBlank() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 12, geometry: service)
        let top = try await stock.topFace(at: 12, geometry: service)
        let preset = HolePreset(size: .m4, kind: .socketHeadClearance)
        let center = SIMD3<Double>(20, 20, 12) - top.frame.origin
        let hole = try HoleParameters(frame: top.frame,
            center: Point2(simd_dot(center, top.frame.xDirection), simd_dot(center, top.frame.yDirection)),
            diameter: preset.diameter, depth: .throughAll, entrance: try XCTUnwrap(preset.socketHeadEntrance), preset: preset)
        let cut = try await add(.hole(hole), inputs: [.target(stock.version), .face(stock.version, top.key)], to: history)
        let support = try bodyFor(cut.id, in: history)
        let empty = try await ManufacturingChecks.evaluate(history.current, settings: .defaults(for: .cnc), using: service)
        XCTAssertEqual(empty.findings.first { $0.kind == .missingFastener }?.positions, [1])
        let seat = try support.circularEdgeKey(radius: 3.75, z: 8)
        let bolt = try SocketHeadFastenerParameters(size: .m4, length: 10, seatAlignment: .init(referenceKind: .circularEdge))
        try await add(.socketHeadFastener(bolt), inputs: [.edge(support.version, seat)], to: history)
        let installed = try await ManufacturingChecks.evaluate(history.current, settings: .defaults(for: .cnc), using: service)
        XCTAssertFalse(installed.findings.contains { $0.kind == .missingFastener || $0.kind == .obstructedEntry })
    }

    @MainActor func testShellScreensIndependentFloor() async throws {
        let service = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: service)
        let cap = try await stock.topFace(at: 8, geometry: service)
        let shell = try await add(.shell(.init(thickness: 2, floorThickness: 0.7)),
                                  inputs: [.target(stock.version), .face(stock.version, cap.key)], to: history)
        let findings = try ManufacturingChecks.authoredScreen(history.current, minimumWall: 1)
        XCTAssertEqual(findings.first { $0.kind == .thinWall && $0.featureID == shell.id }?.measuredValue, 0.7)
        XCTAssertTrue(try ManufacturingChecks.authoredScreen(history.current, minimumWall: 0.7).isEmpty)
    }
}
