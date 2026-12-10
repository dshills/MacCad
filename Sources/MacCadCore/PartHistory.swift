import Foundation
import MacCadSketch

@MainActor
public final class PartHistory {
    public struct DownstreamProblem: Identifiable, Sendable {
        public let id: CADID
        public let name: String
        public let state: FeatureState
        public var message: String { state.message ?? "Depends on the selected feature." }
    }

    public struct Candidate: Sendable {
        fileprivate let generation: UUID
        public let result: PartEvaluation
        public let downstreamProblems: [DownstreamProblem]
        /// The existing consumer redirected to the newly inserted body version.
        public let insertionContinuation: CADID?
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
        try await prepare(package, editing: editing, deletingOrSuppressing: deletingOrSuppressing, reviewingOrder: false)
    }

    public func prepareParameterEdit(_ package: PartPackage) async throws -> Candidate {
        try await prepare(package, editing: nil, deletingOrSuppressing: nil, reviewingOrder: false,
                          validatingParameterSketches: true)
    }

    public func prepareMove(_ featureID: CADID, to index: Int) async throws -> Candidate {
        var package = current.package
        guard package.manifest.featureMoveBounds(for: featureID)?.currentIndex != index else {
            throw SketchError.invalid("Choose a different position in the feature history.")
        }
        try package.manifest.moveFeature(featureID, to: index)
        return try await prepare(package, editing: nil, deletingOrSuppressing: nil, reviewingOrder: true)
    }

    public func prepareInsertion(_ feature: Feature, before anchor: CADID, continuingBody: Bool) async throws -> Candidate {
        var package = current.package
        guard let boundary = package.manifest.features.firstIndex(where: { $0.id == anchor }) else {
            throw SketchError.invalid("Choose a feature to insert before.")
        }
        guard !package.manifest.features.contains(where: { $0.id == feature.id }) else {
            throw SketchError.invalid("An inserted feature needs a new identity.")
        }
        var continuation: CADID?
        if continuingBody, feature.enabled, let version = insertionTarget(of: feature),
           let consumer = current.consumer(of: version),
           let index = package.manifest.features[boundary...].firstIndex(where: { $0.id == consumer }) {
            let replacement = BodyVersion(version.bodyId, feature.id)
            package.manifest.features[index].inputs = package.manifest.features[index].inputs.map { input in
                switch input {
                case .target(let source) where source == version: .target(replacement)
                case .tool(let source) where source == version: .tool(replacement)
                case .face(let source, let key) where source == version: .face(replacement, key)
                case .edge(let source, let key) where source == version: .edge(replacement, key)
                case .vertex(let source, let key) where source == version: .vertex(replacement, key)
                case .projectedEdge(let source, let key, let id) where source == version: .projectedEdge(replacement, key, id)
                default: input
                }
            }
            continuation = consumer
        }
        package.manifest.features.insert(feature, at: boundary)
        for output in feature.outputs where output.disposition == .create {
            package.manifest.bodies.append(BodyRecord(id: output.bodyId, name: "Body \(package.manifest.bodies.count + 1)"))
        }
        return try await prepare(package, editing: feature.id, deletingOrSuppressing: nil,
                                 reviewingOrder: true, insertionContinuation: continuation)
    }

    private func insertionTarget(of feature: Feature) -> BodyVersion? {
        switch feature.parameters {
        case .extrude(let parameters) where parameters.mode != .newBody: break
        case .revolve(let parameters) where parameters.mode != .newBody: break
        case .sweep(let parameters) where parameters.mode != .newBody: break
        case .bodyPattern(let parameters) where parameters.result == .joinSource: break
        case .bodyMirror(let parameters) where parameters.result == .joinSource: break
        case .hole, .shell, .draft, .boolean, .transform, .bodySplit, .fillet, .variableFillet, .chamfer,
             .twoDistanceChamfer, .distanceAngleChamfer: break
        default: return nil
        }
        return feature.inputs.compactMap { input -> BodyVersion? in
            if case .target(let version) = input { return version }
            return nil
        }.first
    }

    private func prepare(_ package: PartPackage, editing: CADID?, deletingOrSuppressing: CADID?,
                         reviewingOrder: Bool, insertionContinuation: CADID? = nil,
                         validatingParameterSketches: Bool = false) async throws -> Candidate {
        let base = current
        let evaluating = generation
        var package = package
        try package.manifest.resolveParameters()
        try package.manifest.validateResolved()
        let originals = Dictionary(uniqueKeysWithValues: base.package.manifest.features.map { ($0.id, $0.parameters) })
        var changed = Set(package.manifest.features.compactMap { feature -> CADID? in
            guard let old = originals[feature.id], old != feature.parameters else { return nil }
            return feature.id
        })
        if let editing, let index = package.manifest.features.firstIndex(where: { $0.id == editing }) {
            let previous = base.package.manifest.features.first { $0.id == editing }
            package.manifest.features[index].preserveLegacyTangentEdges(from: previous)
            changed.insert(editing)
        }
        // Insertion redirects a specific version and replays the saved reference keys as authored.
        if insertionContinuation == nil, !changed.isEmpty {
            try await preserveReferences(in: &package, after: changed, basedOn: base)
        }
        let result = try await evaluator.evaluate(package, reusing: base)
        if let editing, let failure = result.geometryFailures[editing] { throw failure }
        if let editing, let message = result.states[editing]?.message { throw SketchError.invalid(message) }
        if validatingParameterSketches {
            for feature in package.manifest.features where changed.contains(feature.id) {
                if case .sketch = feature.parameters, case .failed(let reason)? = result.states[feature.id] {
                    throw SketchError.invalid("Could not solve \(feature.name) with these parameter values. \(reason)")
                }
            }
        }
        var affected: Set<CADID> = []
        if let removed = deletingOrSuppressing { affected.insert(removed) }
        let problems = result.package.manifest.features.compactMap { feature -> DownstreamProblem? in
            let depends = feature.inputs.contains { $0.producer.map(affected.contains) ?? false }
            if depends { affected.insert(feature.id) }
            guard let state = result.states[feature.id] else { return nil }
            let previous = base.states[feature.id]
            let changedFailure = if reviewingOrder {
                state != previous || result.blockingReference(for: feature.id) != base.blockingReference(for: feature.id)
            } else {
                state.title != previous?.title
            }
            let newlyFailed = state.message != nil && changedFailure
            guard depends || newlyFailed else { return nil }
            return DownstreamProblem(id: feature.id, name: feature.name, state: state)
        }
        return Candidate(generation: evaluating, result: result, downstreamProblems: problems,
                         insertionContinuation: insertionContinuation)
    }

    private struct LegacyCutReferences: OptionSet, Sendable {
        let rawValue: Int
        static let edges = Self(rawValue: 1)
        static let faces = Self(rawValue: 2)
    }

    private func preserveReferences(in package: inout PartPackage, after changed: Set<CADID>,
                                    basedOn base: PartEvaluation) async throws {
        let previousCuts = Dictionary(uniqueKeysWithValues: base.package.manifest.features.compactMap {
            feature -> (CADID, LegacyCutReferences)? in
            switch feature.parameters {
            case .extrude(let parameters) where parameters.mode == .cut: (feature.id, [.edges, .faces])
            case .hole(let parameters):
                (feature.id, parameters.coincidentCircularPattern == nil ? .edges : [.edges, .faces])
            default: nil
            }
        })
        func cutReferences(_ feature: Feature) -> LegacyCutReferences {
            guard let prior = previousCuts[feature.id] else { return [] }
            switch feature.parameters {
            case .extrude(let parameters) where parameters.mode == .cut: return prior
            case .hole: return prior
            default: return []
            }
        }
        var affected: Set<CADID> = []
        var fromCut: [CADID: LegacyCutReferences] = [:]
        for index in package.manifest.features.indices {
            var feature = package.manifest.features[index]
            let producers = feature.inputs.compactMap(\.producer)
            guard changed.contains(feature.id) || producers.contains(where: affected.contains) else { continue }
            affected.insert(feature.id)
            fromCut[feature.id] = producers.reduce(cutReferences(feature)) { kinds, producer in
                kinds.union(fromCut[producer] ?? [])
            }
            for inputIndex in feature.inputs.indices {
                let input = feature.inputs[inputIndex]
                let version: BodyVersion, key: String, isFace: Bool
                switch input {
                case .face(let body, let reference): (version, key, isFace) = (body, reference, true)
                case .edge(let body, let reference), .projectedEdge(let body, let reference, _):
                    (version, key, isFace) = (body, reference, false)
                default: continue
                }
                guard affected.contains(version.featureId), let solid = base.versions[version]?.scene.solid else { continue }
                let stable: String?
                if isFace, let lineage = try await evaluator.geometry.faceLineageReference(solid, key: key) {
                    stable = lineage
                } else if fromCut[version.featureId]?.contains(isFace ? .faces : .edges) == true {
                    stable = try await evaluator.geometry.stableReference(solid, key: key, isFace: isFace)
                } else {
                    continue
                }
                guard let stable, stable != key else { continue }
                feature.inputs[inputIndex] = switch input {
                case .projectedEdge(_, _, let entity): .projectedEdge(version, stable, entity)
                default: isFace ? .face(version, stable) : .edge(version, stable)
                }
            }
            package.manifest.features[index] = feature
        }
    }

    public func prepareOpen(_ package: PartPackage) async throws -> PartEvaluation {
        try await evaluator.evaluate(package, reusing: nil, validatingRequiredImports: true)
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

    /// An in-flight review can survive Save a Copy because it still edits the same content.
    public func reidentify(_ id: CADID, preserving candidate: Candidate?) -> Candidate? {
        let previousGeneration = generation
        current.reidentify(id)
        for index in past.indices { past[index].reidentify(id) }
        for index in future.indices { future[index].reidentify(id) }
        generation = UUID()
        guard let candidate, candidate.generation == previousGeneration else { return nil }
        var result = candidate.result
        result.reidentify(id)
        return Candidate(generation: generation, result: result, downstreamProblems: candidate.downstreamProblems,
                         insertionContinuation: candidate.insertionContinuation)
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
