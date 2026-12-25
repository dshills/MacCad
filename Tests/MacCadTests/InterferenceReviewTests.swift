import XCTest
import SwiftUI
import MacCadSketch
@testable import MacCad
@testable import MacCadCore

final class InterferenceReviewTests: XCTestCase {
    // MOD-123. The kernel can round the same overlap differently after a reopen.
    @MainActor func testApprovalSurvivesVolumeRounding() async throws {
        let kernel = geometry
        let (history, stock, _) = try await makeStockHistory(thickness: 8, geometry: kernel)
        let copy = try await add(.bodyInstance(.init(translation: [59, 0, 0])), inputs: [.target(stock.version)], to: history)
        let pair = InterferenceDecision.Pair(stock.id, try bodyFor(copy.id, in: history).id)
        let saved = try await InterferenceDecision.updating(pair, intent: .bonded, reason: "Glued", in: history.current, using: kernel)
        let decision = try XCTUnwrap(saved.first)
        for (volume, approved) in [(decision.volume.nextUp, true), (decision.volume * 1.001, false)] {
            let changed = InterferenceDecision(pair: pair, intent: .bonded, reason: "Glued", volume: volume, geometry: decision.geometry)
            XCTAssertTrue(try history.saveInterferenceDecisions([changed]))
            let review = try await InterferenceReview.inspect(history.current, using: kernel)
            XCTAssertEqual(review.findings.map(\.approved), [approved])
        }
    }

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
        XCTAssertEqual(subset.probes, 0, "Use a complete survey of this exact pose")
        // Mirror the instance. The contact moves to the other side without changing volume or IDs.
        var mirrored = history.current.package
        let version = try XCTUnwrap(history.current.active[near])
        let index = try XCTUnwrap(mirrored.manifest.features.firstIndex { $0.id == version.featureId })
        mirrored.manifest.features[index].parameters = .bodyInstance(.init(translation: [-59, 0, 0]))
        let proposal = try await history.prepare(mirrored, editing: version.featureId)
        let opposite = try await InterferenceReview.inspect(proposal.result, using: kernel)
        let moved = try XCTUnwrap(opposite.findings.first)
        XCTAssertEqual(moved.volume, approval[0].volume, accuracy: 1e-8)
        XCTAssertTrue(moved.needsReview)
        XCTAssertFalse(moved.approved)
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

        if let path = ProcessInfo.processInfo.environment["MACCAD_REVIEW_SHOT"] {
            let url = try copyExample("357 Falco Pro II")
            let file = url.appendingPathComponent("manifest.json")
            var manifest = try JSONDecoder().decode(PartManifest.self, from: Data(contentsOf: file))
            let axis = DesignStudy.Axis(name: "pack_width", values: [40])
            manifest = try DesignStudy.adjusted(manifest, axes: [axis], values: [40])
            try JSONEncoder().encode(manifest).write(to: file)
            let doc = try await openDocument(at: url)
            defer { doc.cancelOperations() }
            let scan = try await InterferenceReview.inspect(doc.part, using: doc.geometry)
            XCTAssertEqual(scan.outstanding.count, 2)
            let sheet = EngineeringReviewSheet(document: doc, client: MacCadMCP(application: Application()), close: {})
            try await captureHiddenPanel(sheet.frame(width: 1000, height: 720), size: CGSize(width: 1000, height: 720), delay: .seconds(5), toPath: path)
        }
    }
}
