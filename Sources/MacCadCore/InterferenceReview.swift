import CryptoKit
import Foundation
import MacCadSketch
import simd

/// Persistent intent is distinct from the collision solver's physical result.
public struct InterferenceDecision: Codable, Equatable, Sendable {
    public struct Pair: Codable, Hashable, Sendable {
        public let first, second: CADID
        public init(_ a: CADID, _ b: CADID) { first = min(a, b); second = max(a, b) }
        public var ids: [CADID] { [first, second] }
    }

    public enum Intent: String, Codable, Sendable, CaseIterable {
        case pressFit, bonded, cosmetic, other
        public var label: String {
            switch self {
            case .pressFit: "Press fit"
            case .bonded: "Bonded joint"
            case .cosmetic: "Cosmetic detail"
            case .other: "Other intentional overlap"
            }
        }
    }

    public let pair: Pair, intent: Intent, reason: String, volume: Double
    let geometry: String

    static func validate(_ values: [Self]?) throws {
        guard let values else { return }
        guard values.count <= AssemblyInterference.assemblyProbeLimit, Set(values.map(\.pair)).count == values.count,
              values.allSatisfy({ d in
                  d.pair.first < d.pair.second && d.volume.isFinite && d.volume > 0 &&
                  d.geometry.utf8.count == 64 && d.geometry.allSatisfy { $0.isHexDigit } &&
                  d.reason.utf8.count <= 512 && !d.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
              }) else { throw SketchError.invalid("Use one approval per measured pair and a reason of up to 512 UTF-8 bytes.") }
    }

    // Includes assembled position and shape, even when a parameter edit preserves both feature IDs.
    // Retessellation may conservatively request review. It never changes the physical report.
    static func stamp(_ pair: Pair, in part: PartEvaluation) throws -> String {
        var hash = SHA256()
        for id in pair.ids {
            guard let version = part.active[id], let body = part.assembledBody(version) else {
                throw SketchError.invalid("Choose two active bodies.")
            }
            let mesh = body.scene.mesh, p = body.scene.properties
            hash.update(data: Data(version.featureId.description.utf8))
            var values = [p.volume, Double(mesh.vertices.count), Double(mesh.indices.count)]
            for v in [mesh.origin, p.minimum, p.maximum] { values += [v.x, v.y, v.z] }
            values.withUnsafeBytes { hash.update(bufferPointer: $0) }
            mesh.indices.withUnsafeBytes { hash.update(bufferPointer: $0) }
            values.removeAll(keepingCapacity: true)
            for vertex in mesh.vertices {
                let v = vertex.position
                values.append(v.x); values.append(v.y); values.append(v.z)
                if values.count >= 3072 {
                    values.withUnsafeBytes { hash.update(bufferPointer: $0) }
                    values.removeAll(keepingCapacity: true)
                }
            }
            values.withUnsafeBytes { hash.update(bufferPointer: $0) }
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func updating(_ pair: Pair, intent: Intent?, reason: String, in part: PartEvaluation,
                                using geometry: GeometryService) async throws -> [Self] {
        let current = part.package.manifest.interferenceDecisions ?? []
        var result = current.filter { $0.pair != pair }
        guard let intent else {
            guard result.count < current.count else { throw SketchError.invalid("That pair has no approval.") }
            return result
        }
        guard pair.first != pair.second, part.rebuildIssues.isEmpty,
              let a = part.active[pair.first].flatMap(part.assembledBody),
              let b = part.active[pair.second].flatMap(part.assembledBody) else {
            throw SketchError.invalid("Choose two distinct active bodies after a clean rebuild.")
        }
        // Measure in the survey's body order. The kernel can round a swapped pair differently.
        let swapped = part.assembledBodies.first { $0.id == a.id || $0.id == b.id }?.id == b.id
        let solids = swapped ? (b.scene.solid, a.scene.solid) : (a.scene.solid, b.scene.solid)
        let readings = try await geometry.overlapVolumes([solids])
        guard let volume = try readings.first?.get(), volume > 0 else {
            throw SketchError.invalid("Only measured positive overlaps can be approved.")
        }
        result.append(Self(pair: pair, intent: intent, reason: reason.trimmingCharacters(in: .whitespacesAndNewlines),
                           volume: volume, geometry: try stamp(pair, in: part)))
        try validate(result)
        return result
    }
}

public struct InterferenceReview: Sendable {
    public typealias Pair = InterferenceDecision.Pair
    public enum Kind: String, Sendable {
        case enclosed, substantial, local, small
        public var advice: String {
            switch self {
            case .enclosed: "Check for duplicate solids or a missing pocket. Inspect the smaller body in section."
            case .substantial: "Check placement and joint offsets. Move the parts apart or cut a mating recess."
            case .local: "Inspect the mating faces. Check bore, shaft and seat dimensions before adjusting clearance."
            case .small: "Inspect the contact at high magnification. Check the intended fit and manufacturing tolerances."
            }
        }
    }
    public struct Finding: Identifiable, Sendable {
        public let id: Pair, volume: Double, fraction: Double, kind: Kind
        public let decision: InterferenceDecision?, approved: Bool
        public var needsReview: Bool { decision != nil && !approved }
    }
    public let findings: [Finding], issues: [AssemblyInterference.Issue], probes: Int
    public var outstanding: [Finding] { findings.filter { !$0.approved } }
    public var complete: Bool { issues.isEmpty }
    public var reviewed: Bool { complete && !findings.contains { !$0.approved } }

    public static func inspect(_ part: PartEvaluation, ids: Set<CADID>? = nil, motorFraction: Double? = nil,
                               using geometry: GeometryService) async throws -> Self {
        try Task.checkCancellation()
        let scan: AssemblyInterference.Survey
        if let ids, !ids.isEmpty, ids.count < part.active.count, ids.allSatisfy({ part.active[$0] != nil }),
           motorFraction == nil, let saved = part.assembledSurvey, saved.report.isComplete {
            // The complete survey belongs to these exact immutable assembled solids. Restricting it
            // to the edited neighborhood avoids probing the old pose again during a live drag.
            let hits = saved.report.overlaps.filter { ids.contains($0.firstBodyID) || ids.contains($0.secondBodyID) }
            scan = .init(report: .init(overlaps: hits), probes: 0)
        } else {
            scan = try await AssemblyInterference.survey(in: part, involving: ids ?? Set(part.active.keys),
                                                        motorFraction: motorFraction, using: geometry)
        }
        let decisions = Dictionary(uniqueKeysWithValues: (part.package.manifest.interferenceDecisions ?? []).map { ($0.pair, $0) })
        var rows = [Finding]()
        for hit in scan.report.overlaps {
            try Task.checkCancellation()
            let pair = Pair(hit.firstBodyID, hit.secondBodyID)
            guard let a = part.active[pair.first].flatMap(part.assembledBody),
                  let b = part.active[pair.second].flatMap(part.assembledBody) else {
                throw SketchError.invalid("An interference member is no longer active.")
            }
            let share = hit.volume / min(a.scene.properties.volume, b.scene.properties.volume)
            let kind: Kind = share >= 0.999999 ? .enclosed : share >= 0.25 ? .substantial : share < 0.001 ? .small : .local
            let decision = decisions[pair]
            var approved = false
            if let decision, motorFraction == nil, abs(decision.volume - hit.volume) <= 1e-9 * hit.volume {
                approved = try decision.geometry == InterferenceDecision.stamp(pair, in: part)
            }
            rows.append(Finding(id: pair, volume: hit.volume, fraction: share, kind: kind, decision: decision, approved: approved))
        }
        rows.sort {
            if $0.approved != $1.approved { return !$0.approved }
            if $0.needsReview != $1.needsReview { return $0.needsReview }
            if $0.volume != $1.volume { return $0.volume > $1.volume }
            return ($0.id.first, $0.id.second) < ($1.id.first, $1.id.second)
        }
        return Self(findings: rows, issues: scan.report.issues, probes: scan.probes)
    }
}

extension InterferenceReview {
    public struct Change: Sendable {
        public let affected: Set<CADID>, before: InterferenceReview, after: InterferenceReview
        public var added: [Finding] { difference(after, before) }
        public var resolved: [Finding] { difference(before, after) }
        private func difference(_ a: InterferenceReview, _ b: InterferenceReview) -> [Finding] {
            guard a.complete, b.complete else { return [] }
            let keys = Set(b.findings.map(\.id))
            return a.findings.filter { !keys.contains($0.id) }
        }
    }

    /// Reuse is safe only for the very same immutable solid in assembly coordinates.
    /// Includes indirect dependents, new parts, consumed bodies and hidden occurrences.
    public static func affected(in candidate: PartEvaluation, since base: PartEvaluation) -> Set<CADID> {
        var ids = Set(base.active.keys).union(candidate.active.keys)
        for (id, version) in base.active {
            if let other = candidate.active[id], let a = base.assembledBody(version),
               let b = candidate.assembledBody(other), a.scene.solid === b.scene.solid { ids.remove(id) }
        }
        return ids
    }

    public static func compare(_ base: PartEvaluation, _ candidate: PartEvaluation, onlyAffected: Bool,
                               using geometry: GeometryService) async throws -> Change {
        let affected = affected(in: candidate, since: base)
        func run(_ part: PartEvaluation) async throws -> Self {
            let selected = onlyAffected ? affected.intersection(part.active.keys) : Set(part.active.keys)
            guard part.rebuildIssues.isEmpty, part.assembledBodies.count == part.active.count else {
                throw SketchError.invalid("Resolve rebuild and assembly issues before comparing changes.")
            }
            if selected.isEmpty || part.active.count < 2 {
                return Self(findings: [], issues: [], probes: 0)
            }
            return try await inspect(part, ids: selected, using: geometry)
        }
        return try await Change(affected: affected, before: run(base), after: run(candidate))
    }
}
