import Foundation
import MacCadSketch

@MainActor
public final class PartHistory {
    public struct Candidate: Sendable {
        fileprivate let generation: UUID
        public let result: PartEvaluation
        public let downstreamProblems: [String]
    }

    public let sessionId = CADID()
    public private(set) var current: PartEvaluation
    private var past: [PartEvaluation] = []
    private var future: [PartEvaluation] = []
    private let evaluator: PartEvaluator
    private var generation = UUID()

    public init(evaluator: PartEvaluator) {
        self.evaluator = evaluator
        current = PartEvaluation(package: PartPackage(manifest: PartManifest(occt: evaluator.geometry.version)))
    }

    public var canUndo: Bool { !past.isEmpty && current.package.manifest.revision < UInt64.max }
    public var canRedo: Bool { !future.isEmpty && current.package.manifest.revision < UInt64.max }

    public func prepare(_ package: PartPackage, editing: CADID? = nil,
                        deletingOrSuppressing: CADID? = nil) async throws -> Candidate {
        let base = current
        let evaluating = generation
        try package.manifest.validate()
        let result = try await evaluator.evaluate(package)
        if let editing, let message = result.states[editing]?.message { throw SketchError.invalid(message) }
        var affected: Set<CADID> = []
        if let removed = deletingOrSuppressing { affected.insert(removed) }
        let problems = result.package.manifest.features.compactMap { feature -> String? in
            let depends = feature.inputs.contains { $0.producer.map(affected.contains) ?? false }
            if depends { affected.insert(feature.id) }
            let changed = result.states[feature.id] != base.states[feature.id]
            if depends, result.states[feature.id]?.message == nil {
                return "\(feature.name): refers to the selected feature."
            }
            guard let message = result.states[feature.id]?.message, depends || changed else { return nil }
            return "\(feature.name): \(message)"
        }
        return Candidate(generation: evaluating, result: result, downstreamProblems: problems)
    }

    public func prepareOpen(_ package: PartPackage) async throws -> PartEvaluation {
        try await evaluator.evaluate(package)
    }

    public func open(_ loaded: PartEvaluation) {
        current = loaded; past.removeAll(); future.removeAll(); generation = UUID()
    }

    public func reopen(_ loaded: PartEvaluation) throws {
        let floor = max(current.package.manifest.revision, loaded.package.manifest.revision)
        guard floor < UInt64.max else { throw SketchError.invalid("The document revision limit has been reached.") }
        var promoted = loaded
        promoted.setRevision(floor + 1)
        open(promoted)
    }

    public func reidentify(_ id: CADID) {
        current.reidentify(id)
        for index in past.indices { past[index].reidentify(id) }
        for index in future.indices { future[index].reidentify(id) }
        generation = UUID()
    }

    public func commit(_ candidate: Candidate) throws {
        guard candidate.generation == generation,
              candidate.result.package.manifest.documentId == current.package.manifest.documentId else {
            throw SketchError.invalid("The document changed before the operation completed.")
        }
        guard current.package.manifest.revision < UInt64.max else {
            throw SketchError.invalid("The document revision limit has been reached.")
        }
        try candidate.result.package.manifest.validate()
        past.append(current)
        if past.count > 100 { past.removeFirst() }
        future.removeAll()
        advance(to: candidate.result)
    }

    public func undo() {
        guard canUndo, let preceding = past.popLast() else { return }
        future.append(current)
        advance(to: preceding)
    }

    public func redo() {
        guard canRedo, let next = future.popLast() else { return }
        past.append(current)
        advance(to: next)
    }

    private func advance(to result: PartEvaluation) {
        let revision = current.package.manifest.revision + 1
        current = result
        current.setRevision(revision)
        generation = UUID()
    }
}
