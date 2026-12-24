import XCTest
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class InterferenceReviewTests: XCTestCase {
    // MOD-123. Approval is scoped to geometry, survives persistence, and never masks a physical hit.
    @MainActor func testReviewDecisionsAndAffectedPairs() async throws {
        let kernel = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: kernel)
        func instance(_ x: Double) async throws -> CADID {
            let f = try await add(.bodyInstance(.init(translation: [x, 0, 0])),
                                  inputs: [.target(stock.version)], to: history)
            return try bodyFor(f.id, in: history).id
        }
        let far = try await instance(100), base = history.current
        do {
            _ = try await InterferenceDecision.updating(.init(stock.id, far), intent: .bonded, reason: "invalid", in: base, using: kernel)
            XCTFail("A clear pair cannot be waived")
        } catch { XCTAssertFalse(error.localizedDescription.isEmpty) }
        let near = try await instance(59)
        let pair = InterferenceDecision.Pair(near, stock.id)
        let diff = try await InterferenceReview.compare(base, history.current, onlyAffected: true, using: kernel)
        XCTAssertEqual(Set(diff.added.map(\.id)), [pair, .init(far, near)])
        XCTAssertTrue(diff.affected.contains(near))
        let whole = try await InterferenceReview.compare(base, history.current, onlyAffected: false, using: kernel)
        XCTAssertEqual(whole.added.map(\.id), diff.added.map(\.id))
        let approval = try await InterferenceDecision.updating(pair, intent: .pressFit, reason: "  Test fit  ",
                                                               in: history.current, using: kernel)
        XCTAssertEqual(approval.first?.reason, "Test fit")
        XCTAssertThrowsError(try history.saveInterferenceDecisions(approval + approval))
        XCTAssertTrue(try history.saveInterferenceDecisions(approval))
        let json = try JSONEncoder().encode(history.current.package.manifest)
        let decoded = try JSONDecoder().decode(PartManifest.self, from: json)
        XCTAssertEqual(decoded.interferenceDecisions, approval)
        let review = try await InterferenceReview.inspect(history.current, using: kernel)
        XCTAssertEqual(review.outstanding.map(\.id), [.init(far, near)])
        XCTAssertEqual(review.findings.last?.id, pair)
        XCTAssertFalse(review.reviewed)
        let subset = try await InterferenceReview.inspect(history.current, ids: [stock.id], using: kernel)
        XCTAssertTrue(subset.reviewed)
        XCTAssertEqual(subset.findings.count, 1)
        XCTAssertEqual(subset.findings.first?.kind, .local)
        XCTAssertEqual(history.current.assembledSurvey?.report.overlaps.count, 2)
        let decisions = try await InterferenceDecision.updating(.init(stock.id, near), intent: nil, reason: "",
                                                                 in: history.current, using: kernel)
        XCTAssertTrue(try history.saveInterferenceDecisions(decisions))
        XCTAssertNil(history.current.package.manifest.interferenceDecisions)
        history.undo()
        XCTAssertEqual(history.current.package.manifest.interferenceDecisions, approval)
        let reverse = try await InterferenceReview.compare(history.current, base, onlyAffected: true, using: kernel)
        XCTAssertEqual(reverse.resolved.map(\.id), diff.added.map(\.id))
        let unchanged = try await InterferenceReview.compare(base, base, onlyAffected: true, using: kernel)
        XCTAssertTrue(unchanged.affected.isEmpty)
        XCTAssertEqual(unchanged.after.probes, 0)
    }
}
