import Foundation
import CryptoKit
import MacCadCore
import MacCadSketch

/// The approved payload is immutable. Apply never reopens an artist-writable file.
struct MacPolyReview: Sendable {
    struct Change: Decodable, Sendable {
        let id: UUID
        let finish: MacPolyLink.Finish?
        let positions: [Double]?
    }
    struct Return: Decodable, Sendable {
        let version: Int, linkID: UUID, revision: UUID, edits: [Change]
    }
    let token = UUID()
    let snapshot: UUID, sha: String
    let appearances: [CADID: BodyAppearancePreset]
    let fit: MacPolySculpt.Fit?
    let names: [String]

    init(_ value: Return, sha: String, from source: MacPolyLink.Snapshot, part: PartEvaluation, tolerance: Double) throws {
        guard value.version == 1, value.linkID == source.linkID, value.revision == source.revision,
              part.evaluationID == source.evaluation else {
            throw MCPFailure("This return belongs to another link or revision. Refresh in MacPoly and send it again.")
        }
        guard (0.0001...1).contains(tolerance), !value.edits.isEmpty, value.edits.count <= source.inputs.count,
              Set(value.edits.map(\.id)).count == value.edits.count else {
            throw MCPFailure("Return one edit per body and use a fit tolerance from 0.0001 to 1 mm.")
        }
        let inputs = Dictionary(uniqueKeysWithValues: source.inputs.map { ($0.id.description, $0) })
        var finishes = [CADID: BodyAppearancePreset](), sculpt: MacPolySculpt.Fit?
        var titles = [String]()
        for change in value.edits {
            guard let input = inputs[change.id.uuidString.lowercased()], change.finish != nil || change.positions != nil else {
                throw MCPFailure("Only return finishes or sculpt positions on parts from this link.")
            }
            titles.append(input.name)
            if let finish = change.finish { finishes[input.id] = try finish.appearance() }
            if let points = change.positions {
                guard input.id == source.target, source.mask != nil else {
                    throw MCPFailure("The geometry of \(input.name) is protected. Only the selected sculpt surface can move.")
                }
                sculpt = try MacPolySculpt.fit(body: input.id, in: part, positions: input.positions(),
                    indices: input.mesh.indices.map(Int.init), changed: points, toleranceMM: tolerance)
            }
        }
        self.sha = sha; snapshot = value.revision; appearances = finishes; fit = sculpt; names = titles
    }
}

extension MacPolySession {
    private func current(_ doc: SceneDocument) throws -> MacPolyLink.Snapshot {
        guard !busy, let snapshot = published?.snapshot, snapshot.evaluation == doc.part.evaluationID else {
            throw MCPFailure("Wait for the current model to reach MacPoly, then review a matching return.")
        }
        return snapshot
    }

    func inspect(_ url: URL, document: SceneDocument, tolerance: Double) async throws -> MacPolyReview {
        discardReview()
        let snapshot = try current(document), part = document.part
        let proposal = try await Task.detached(priority: .userInitiated) {
            let bytes = try Self.read(url, limit: MacPolyLink.limit)
            let returned = try JSONDecoder().decode(MacPolyReview.Return.self, from: bytes)
            let sha = SHA256.hash(data:bytes).map { String(format:"%02x", $0) }.joined()
            return try MacPolyReview(returned, sha:sha, from: snapshot, part: part, tolerance: tolerance)
        }.value
        previewPart = try await rebuild(proposal, document, preview: true)
        review = proposal
        return proposal
    }

    func apply(_ token: UUID, document: SceneDocument) async throws {
        guard let proposal = review, proposal.token == token else {
            throw MCPFailure("Review this return again before applying it.")
        }
        _ = try await rebuild(proposal, document, preview: false)
        receipt = (proposal.snapshot, proposal.sha)
        discardReview()
    }

    private func rebuild(_ proposal: MacPolyReview, _ doc: SceneDocument, preview: Bool) async throws -> PartEvaluation {
        guard try current(doc).revision == proposal.snapshot else { throw MCPFailure("The link was refreshed. Review again.") }
        var package = doc.part.package
        for i in package.manifest.bodies.indices {
            if let finish = proposal.appearances[package.manifest.bodies[i].id] {
                package.manifest.bodies[i].appearance = finish
            }
        }
        if let fit = proposal.fit {
            guard let i = package.manifest.features.firstIndex(where: { $0.id == fit.featureID }) else {
                throw MCPFailure("The sculpt feature is no longer available.")
            }
            package.manifest.features[i].parameters = .spatial(.surface(fit.design))
        }
        return try await doc.evaluateMCPModel(at: package.manifest.revision, selection: proposal.fit?.featureID, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: proposal.fit?.featureID)
            guard try self.current(doc).revision == proposal.snapshot, preview || self.review?.token == proposal.token,
                  candidate.result.rebuildIssues.isEmpty else { throw MCPFailure("The model changed or could not rebuild. Review again.") }
            return candidate
        }
    }
}
