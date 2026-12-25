import Foundation
import MacCadCore
import MacCadSketch
import simd
import SwiftUI

/// Compare the imported version before any parent machining or occurrence placement to
/// each candidate in the source assembly frame. Ranking never writes an association.
struct InterfaceRepair: Identifiable {
    struct Solid: Identifiable {
        let id: CADID
        let name: String
        let size, center: SIMD3<Double>
        let volume, fill: Double
        let topology: SIMD3<Int>

        init(_ body: EvaluatedBody, name: String) {
            self.id = body.id; self.name = name
            let p = body.scene.properties
            size = p.maximum - p.minimum
            center = (p.minimum + p.maximum) * 0.5
            volume = p.volume
            fill = volume / max(1e-12, size.x * size.y * size.z)
            let mesh = body.scene.mesh
            topology = SIMD3(mesh.faceReferences.count, mesh.edgeReferences.count, mesh.vertexReferences.count)
        }

        var label: String {
            [size.x, size.y, size.z].map { Dimensions.formatMeasurement($0, fractionDigits: 2) }.joined(separator: " × ") + " mm"
        }
    }

    struct Slot: Identifiable {
        let solid: Solid
        let prior: CADID
        let preserved: Bool
        let dependencies: [String]
        let faceUsers, edgeUsers, vertexUsers: Int
        var id: CADID { solid.id }
    }

    struct Match: Identifiable {
        let candidate: Solid
        let sameName, sameIdentity: Bool
        let distance, volumeChange, score: Double
        var id: CADID { candidate.id }

        init(_ slot: Slot, _ body: Solid) {
            candidate = body
            let old = slot.solid
            sameIdentity = slot.preserved && slot.prior == body.id
            sameName = old.name.localizedCaseInsensitiveCompare(body.name) == .orderedSame
            volumeChange = (body.volume - old.volume) / max(1e-12, old.volume)
            distance = simd_distance(body.center, old.center)
            let dimension = simd_abs(body.size - old.size) / simd_max(simd_max(body.size, old.size), SIMD3(repeating: 1e-9))
            let sizeError = (dimension.x + dimension.y + dimension.z) / 3
            let volumeError = abs(body.volume - old.volume) / max(1e-12, old.volume, body.volume)
            let offset = distance / max(1e-9, simd_length(old.size), simd_length(body.size))
            // A resized block keeps its material fraction and incidence counts even when its volume doubles.
            let shape = abs(body.fill - old.fill) / max(1e-12, body.fill, old.fill)
            let topologyPenalty = body.topology == old.topology ? 0.0 : 0.09
            score = 0.39 * sizeError + 0.12 * volumeError + 0.15 * shape
                + 0.20 * min(1, offset) + topologyPenalty + (sameName ? 0 : 0.05)
        }
    }

    let id: CADID
    let slots: [Slot], candidates: [Solid]
    let sourceRevision, revision: UInt64
    let sourceBodies: [CADID: EvaluatedBody]
    let supports: [Support]
    let anchors: [Support: String]
    let acceptedBodies: [CADID: EvaluatedBody]
    let parentEvaluation, sourceEvaluation: UUID
    let suggestions: [CADID: CADID]
    var additions: Int { max(0, candidates.count - slots.count) }
    var removals: Int { max(0, slots.count - candidates.count) }

    init(parent: PartEvaluation, featureID: CADID, source: PartEvaluation) throws {
        let manifest = parent.package.manifest, incoming = source.package.manifest
        guard let feature = manifest.linkedAssemblies.first(where: { $0.id == featureID }),
              case .importSTEP(_, let parts) = feature.parameters, let link = feature.assemblySource,
              parts.count == link.bodyIDs.count, !parts.isEmpty else { throw MCPFailure("Select a linked occurrence.") }
        guard source.rebuildIssues.isEmpty, incoming.documentId != manifest.documentId,
              !incoming.upstreamDocuments.contains(manifest.documentId) else {
            throw MCPFailure("Choose a rebuilt source that does not depend on this assembly.")
        }
        let bodies = source.assembledBodies
        guard bodies.count == source.active.count, !bodies.isEmpty else {
            throw MCPFailure("Resolve the proposed source and its assembly poses first.")
        }
        parentEvaluation = parent.evaluationID; sourceEvaluation = source.evaluationID
        id = featureID; revision = manifest.revision; sourceRevision = incoming.revision
        sourceBodies = Dictionary(uniqueKeysWithValues: bodies.map { ($0.id, $0) })
        var direct: [Support] = [], saved = [Support: String]()
        var dependencies: [CADID: [String]] = [:]
        for user in manifest.features {
            var used = Set<CADID>()
            for (i, input) in user.inputs.enumerated() {
                guard let version = input.bodyVersion, version.featureId == featureID else { continue }
                if used.insert(version.bodyId).inserted { dependencies[version.bodyId, default: []].append(user.name) }
                let kind: Support.Kind, key: String
                switch input {
                case .face(_, let ref): kind = .face; key = ref
                case .edge(_, let ref), .projectedEdge(_, let ref, _): kind = .edge; key = ref
                case .vertex(_, let ref): kind = .vertex; key = ref
                default: continue
                }
                let support = Support(owner: user.id, local: version.bodyId, input: i, title: user.name, kind: kind)
                direct.append(support)
                saved[support] = key
            }
        }
        for drawing in manifest.shopDrawings { dependencies[drawing.bodyID, default: []].append("Shop drawing") }
        for entry in manifest.manufacturingDefinitions { dependencies[entry.bodyID, default: []].append("3D PMI · " + entry.name) }
        supports = direct; anchors = saved
        let names = Dictionary(uniqueKeysWithValues: incoming.bodies.map { ($0.id, $0.name) })
        candidates = bodies.map { Solid($0, name: names[$0.id] ?? $0.id.description) }
        let ids = Set(bodies.map(\.id))
        var faces: [CADID: Int] = [:], edges: [CADID: Int] = [:], vertices: [CADID: Int] = [:]
        for input in manifest.features.flatMap(\.inputs) where input.producer == featureID {
            switch input {
            case .vertex(let v, _): vertices[v.bodyId, default: 0] += 1
            case .face(let v, _): faces[v.bodyId, default: 0] += 1
            case .edge(let v, _), .projectedEdge(let v, _, _): edges[v.bodyId, default: 0] += 1
            default: break
            }
        }
        var acceptedByID: [CADID: EvaluatedBody] = [:]
        slots = try zip(parts, link.bodyIDs).map { part, oldID in
            guard let accepted = parent.versions[BodyVersion(part.bodyId, featureID)] else {
                throw MCPFailure("Enable the linked feature to inspect its accepted geometry.")
            }
            acceptedByID[part.bodyId] = accepted
            return Slot(solid: Solid(accepted, name: part.instanceNames.last ?? part.bodyId.description), prior: oldID,
                        preserved: link.documentID == incoming.documentId && ids.contains(oldID),
                        dependencies: dependencies[part.bodyId] ?? [],
                        faceUsers: faces[part.bodyId] ?? 0, edgeUsers: edges[part.bodyId] ?? 0, vertexUsers: vertices[part.bodyId] ?? 0)
        }
        acceptedBodies = acceptedByID
        suggestions = Self.suggest(slots, candidates)
    }

    /// Only suggest reciprocal first choices with a clear lead in both directions.
    /// Do not force an assignment to break a tie between repeated parts.
    private static func suggest(_ slots: [Slot], _ candidates: [Solid]) -> [CADID: CADID] {
        struct Ranking {
            var first: CADID?
            var best = Double.infinity, next = Double.infinity
            mutating func record(_ id: CADID, score: Double) {
                if score < best { next = best; best = score; first = id }
                else { next = min(score, next) }
            }
            var clear: CADID? { best <= 0.18 && next - best >= 0.015 ? first : nil }
        }
        let reserved = Set(slots.filter(\.preserved).map(\.prior))
        let options = candidates.filter { !reserved.contains($0.id) }
        let lost = slots.filter { !$0.preserved }
        guard lost.count * options.count <= 250_000 else { return [:] }
        var local = [CADID: Ranking](), incoming = [CADID: Ranking]()
        for slot in lost {
            for body in options {
                let score = Match(slot, body).score
                local[slot.id, default: Ranking()].record(body.id, score: score)
                incoming[body.id, default: Ranking()].record(slot.id, score: score)
            }
        }
        var result = [CADID: CADID]()
        for slot in lost {
            if let match = local[slot.id]?.clear, incoming[match]?.clear == slot.id { result[slot.id] = match }
        }
        return result
    }

    func ranked(for slot: Slot) -> [Match] {
        candidates.map { Match(slot, $0) }.sorted { a, b in
            if a.sameIdentity != b.sameIdentity { return a.sameIdentity }
            if a.score != b.score { return a.score < b.score }
            return a.id < b.id
        }
    }

    var preserved: [CADID: CADID] {
        Dictionary(uniqueKeysWithValues: slots.filter(\.preserved).map { ($0.id, $0.prior) })
    }

    func validate(_ mapping: [CADID: CADID], retiring: Set<CADID> = []) throws {
        guard retiring.count == removals, Set(mapping.keys).isDisjoint(with: retiring),
              Set(mapping.keys).union(retiring) == Set(slots.map(\.id)),
              Set(mapping.values).count == mapping.count, Set(mapping.values).isSubset(of: Set(candidates.map(\.id))) else {
            throw MCPFailure("Match every retained solid to a distinct replacement. Explicitly retire \(removals) unused solids.")
        }
        if let blocked = slots.first(where: { retiring.contains($0.id) && !$0.dependencies.isEmpty }) {
            throw MCPFailure("‘\(blocked.solid.name)’ is used by \(blocked.dependencies.joined(separator: ", ")). Reassign these references first.")
        }
        guard preserved.allSatisfy({ mapping[$0.key] == $0.value }) else {
            throw MCPFailure("Keep existing source identities. Map only the lost references.")
        }
    }
}

extension MacCadMCP {
    func repairCandidates(_ review: InterfaceRepair, _ args: Arguments) throws -> Object {
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 25
        guard offset >= 0, (1...100).contains(limit) else { throw MCPFailure("Use a nonnegative offset and a page size from 1 to 100.") }
        func solid(_ value: InterfaceRepair.Solid) -> Object {
            ["name": value.name, "dimensionsMM": vector(value.size), "boundsCenterMM": vector(value.center), "volumeMM3": value.volume]
        }
        let rows: [Object]
        if let source: CADID = try args.optional("sourceBodyID") {
            guard review.sourceBodies[source] != nil, !args.has("bodyID") else { throw MCPFailure("Choose a source body for support faces.") }
            let kind = try args.choice("topology", as: InterfaceRepair.Support.Kind.self) ?? .face
            rows = review.choices(kind, on: source).map { choice in
                var row: Object = [kind.rawValue: Int(choice.id), "centerMM": vector(choice.center), "title": choice.title]
                if let n = choice.normal { row["normal"] = vector(n) }
                return row
            }
        } else if let local: CADID = try args.optional("bodyID") {
            guard let slot = review.slots.first(where: { $0.id == local }) else { throw MCPFailure("Select an accepted body in this occurrence.") }
            rows = review.ranked(for: slot).map { match in
                var row = solid(match.candidate)
                row["sourceBodyID"] = match.id.description
                row["preserved"] = match.sameIdentity
                row["nameMatches"] = match.sameName
                row["score"] = match.score
                row["confidence"] = match.sameIdentity ? 1 : max(0, 1 - match.score)
                row["matchingTopologyCounts"] = match.candidate.topology == slot.solid.topology
                row["centerDistanceMM"] = match.distance
                row["volumeChangePercent"] = 100 * match.volumeChange
                return row
            }
        } else {
            let mapping = review.preserved.merging(review.suggestions) { kept, _ in kept }
            let proposals = review.proposals(mapping: mapping)
            rows = review.slots.map { slot in
                var row = solid(slot.solid)
                row["localBodyID"] = slot.id.description
                row["priorSourceBodyID"] = slot.prior.description
                row["preserved"] = slot.preserved
                row["faceInputs"] = slot.faceUsers
                row["vertexInputs"] = slot.vertexUsers
                row["dependencies"] = slot.dependencies
                row["suggestedSourceBodyID"] = review.suggestions[slot.id]?.description
                row["supports"] = review.supports.filter { $0.local == slot.id }.map {
                    Self.compact(["featureID": $0.owner.description, "name": $0.title, "input": $0.input, "kind": $0.kind.rawValue,
                                  "suggestedOrdinal": proposals[$0].map { Int($0.ordinal) }, "confidence": proposals[$0]?.confidence,
                                  "reason": proposals[$0]?.reason])
                }
                row["edgeInputs"] = slot.edgeUsers
                return row
            }
        }
        return ["revision": review.revision, "sourceRevision": review.sourceRevision,
                "addedCount": review.additions, "retireCount": review.removals,
                "featureID": review.id.description, "offset": offset, "total": rows.count,
                "items": Array(rows.dropFirst(offset).prefix(limit))]
    }
}

/// Footprints walk every display triangle. Keep them while the sheet redraws for typing or selection.
private final class RepairReferences {
    private struct Key: Hashable { let source: CADID, kind: InterfaceRepair.Support.Kind }
    private var fits: [[CADID: CADID]: [InterfaceRepair.Support: InterfaceRepair.Proposal]] = [:]
    private var rows: [Key: [InterfaceRepair.Choice]] = [:]

    func proposals(_ mapping: [CADID: CADID], in review: InterfaceRepair) -> [InterfaceRepair.Support: InterfaceRepair.Proposal] {
        if let saved = fits[mapping] { return saved }
        let result = review.proposals(mapping: mapping)
        fits[mapping] = result
        return result
    }

    func choices(_ kind: InterfaceRepair.Support.Kind, on source: CADID, in review: InterfaceRepair) -> [InterfaceRepair.Choice] {
        let key = Key(source: source, kind: kind)
        if let saved = rows[key] { return saved }
        let result = review.choices(kind, on: source)
        rows[key] = result
        return result
    }
}

struct InterfaceRepairSheet: View {
    let review: InterfaceRepair
    let preview: ([CADID: CADID], [InterfaceRepair.Support: UInt32], Set<CADID>) -> Void
    @Environment(\.dismiss) private var dismiss
    @CurrentWorkspaceStyle private var style
    @State private var active: CADID?
    @State private var mapping: [CADID: CADID]
    @State private var retiring = Set<CADID>()
    @State private var search = ""
    @State private var faces: [InterfaceRepair.Support: UInt32] = [:]
    @State private var references = RepairReferences()

    init(review: InterfaceRepair, preview: @escaping ([CADID: CADID], [InterfaceRepair.Support: UInt32], Set<CADID>) -> Void) {
        self.review = review; self.preview = preview
        _mapping = State(initialValue: review.preserved)
        _active = State(initialValue: (review.slots.first { !$0.preserved } ?? review.slots.first)?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Repair References", systemImage: "link").font(.title2.weight(.semibold))
                Spacer()
                Button("Match Suggested", systemImage: "wand.and.stars") {
                    let taken = Set(mapping.values)
                    for (local, source) in review.suggestions where mapping[local] == nil && !taken.contains(source) && !retiring.contains(local) {
                        mapping[local] = source
                    }
                    for (input, fit) in review.proposals(mapping: mapping) where faces[input] == nil && fit.confidence < 1 {
                        faces[input] = fit.ordinal
                    }
                }.disabled(review.suggestions.isEmpty && review.supports.isEmpty)
                Text("\(mapping.count) of \(review.slots.count - review.removals) matched").monospacedDigit().foregroundStyle(style.linear)
            }
            if review.removals > 0 {
                Label("Retire \(review.removals) unused solids. \(retiring.count) selected. Referenced solids must stay linked.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(style.count)
            } else if review.additions > 0 {
                Label("\(review.additions) extra source solids will be added with new IDs. Review them before applying.", systemImage: "plus.circle")
                    .foregroundStyle(style.linear)
            } else {
                Text("Review geometric suggestions. Original IDs stay locked. Preview checks each support against the new solid.")
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading) {
                    Text("Accepted solids").font(.headline)
                    List(review.slots, selection: $active) { slot in
                        HStack {
                            Image(systemName: slot.preserved ? "lock" : retiring.contains(slot.id) ? "minus.circle" : mapping[slot.id] == nil ? "circle" : "checkmark.circle.fill")
                                .foregroundStyle(mapping[slot.id] == nil ? style.secondary : style.valid)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(slot.solid.name).lineLimit(2)
                                Text(slot.solid.label).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }.padding(.vertical, 5).tag(slot.id)
                    }.listStyle(.inset)
                }.frame(width: 224)
                if let slot = review.slots.first(where: { $0.id == active }) {
                    matches(slot)
                } else { Text("Select an accepted solid.").frame(maxWidth: .infinity) }
            }.frame(height: 330)
            Divider()
            HStack {
                Text("Preview rebuilds dependent features and checks clearance.").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Preview Repair") { preview(mapping, faces, retiring) }
                    .disabled(retiring.count != review.removals || mapping.count + retiring.count != review.slots.count)
                    .keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width: 774).background(style.window)
            .onChange(of: active) { _, _ in search = "" }
    }

    private func matches(_ slot: InterfaceRepair.Slot) -> some View {
        let ranked = review.ranked(for: slot)
        let used = Set(mapping.values)
        let ambiguous = ranked.count > 1 && abs(ranked[0].score - ranked[1].score) < 1e-6 && !slot.preserved
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Source solids").font(.headline)
                Spacer()
                TextField("Filter by name or ID", text: $search).frame(width: 174)
            }
            HStack {
                Text("\(slot.faceUsers) faces  ·  \(slot.edgeUsers) edges  ·  \(slot.vertexUsers) vertices  ·  \(volume(slot.solid))")
                    .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                if review.removals > 0 && !slot.preserved {
                    Spacer()
                    Button(retiring.contains(slot.id) ? "Keep Solid" : "Retire Solid") {
                        if retiring.remove(slot.id) == nil {
                            mapping[slot.id] = nil
                            faces = faces.filter { $0.key.local != slot.id }
                            retiring.insert(slot.id)
                        }
                    }.disabled(!slot.dependencies.isEmpty || (retiring.count >= review.removals && !retiring.contains(slot.id)))
                }
            }
            if !slot.dependencies.isEmpty {
                let names = slot.dependencies.joined(separator: ", ")
                Label(names, systemImage: "arrow.triangle.branch").lineLimit(1).help(names).font(.callout)
            }
            if let source = mapping[slot.id], review.supports.contains(where: { $0.local == slot.id }) {
                let fits = references.proposals([slot.id: source], in: review)
                Menu("Linked references · \(faces.keys.filter { $0.local == slot.id }.count) changed") {
                    ForEach(review.supports.filter { $0.local == slot.id }) { support in
                        Menu("\(support.title) · \(support.kind.rawValue.capitalized) · Input \(support.input + 1)") {
                            if let fit = fits[support] {
                                Button("Use #\(fit.ordinal) · \(fit.label)") { faces[support] = fit.ordinal }
                            } else { Text("No clear match. Choose a reference.") }
                            Button("Require exact recovery") { faces[support] = nil }
                            ForEach(references.choices(support.kind, on: source, in: review)) { plane in
                                Button((faces[support] == plane.id ? "✓  " : "") + plane.title) { faces[support] = plane.id }
                            }
                        }
                    }
                }
            }
            if ambiguous { Label("Several solids match equally well. Check IDs and centers.", systemImage: "exclamationmark.triangle").foregroundStyle(style.count) }
            ScrollView {
                LazyVStack(spacing: 7) {
                    ForEach(ranked.filter { search.isEmpty || $0.candidate.name.localizedCaseInsensitiveContains(search) || $0.id.description.contains(search) }) { match in
                        let picked = mapping[slot.id] == match.id
                        Button {
                            faces = faces.filter { $0.key.local != slot.id }
                            mapping[slot.id] = picked ? nil : match.id
                        } label: {
                            HStack(spacing: 12) {
                                overlay(slot.solid, match.candidate).frame(width: 82, height: 66)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(match.candidate.name).fontWeight(.medium)
                                    Text(match.candidate.label + "  ·  " + volume(match.candidate))
                                    Text("Center Δ \(number(match.distance)) mm  ·  Volume Δ \(number(100 * match.volumeChange))%")
                                    Text(String(match.id.description.prefix(8)) + (match.sameIdentity ? "  ·  Original ID" : used.contains(match.id) && !picked ? "  ·  Already used" : review.suggestions[slot.id] == match.id ? "  ·  Suggested \(Int(((1 - match.score) * 100).rounded()))%" : ""))
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                }.font(.callout.monospacedDigit())
                                Spacer()
                                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(picked ? style.valid : style.secondary)
                            }
                            .padding(9).background(picked ? style.linear.opacity(0.12) : style.ledger, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(match.id.description)
                            .disabled(slot.preserved || retiring.contains(slot.id) || (used.contains(match.id) && !picked))
                    }
                }
            }
            HStack {
                Label("Accepted XY bounds", systemImage: "square.dashed").foregroundStyle(style.ink)
                Label("Candidate", systemImage: "square.fill").foregroundStyle(style.linear)
            }.font(.caption)
        }
    }

    private func number(_ value: Double) -> String { Dimensions.formatMeasurement(value, fractionDigits: 2) }
    private func volume(_ solid: InterfaceRepair.Solid) -> String { number(solid.volume) + " mm³" }

    private func overlay(_ old: InterfaceRepair.Solid, _ new: InterfaceRepair.Solid) -> some View {
        Canvas { context, size in
            let lower = simd_min(old.center - old.size / 2, new.center - new.size / 2)
            let upper = simd_max(old.center + old.size / 2, new.center + new.size / 2)
            let span = upper - lower, mid = (upper + lower) / 2
            let scale = min((size.width - 12) / max(0.001, span.x), (size.height - 12) / max(0.001, span.y))
            func path(_ solid: InterfaceRepair.Solid) -> Path {
                let offset = (solid.center - mid) * scale, extents = solid.size * scale
                return Path(CGRect(x: (size.width - extents.x) / 2 + offset.x, y: (size.height - extents.y) / 2 - offset.y,
                                   width: extents.x, height: extents.y))
            }
            context.fill(path(new), with: .color(style.linear.opacity(0.32)))
            context.stroke(path(new), with: .color(style.linear), lineWidth: 2)
            context.stroke(path(old), with: .color(style.ink), style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
        }.background(style.paper, in: RoundedRectangle(cornerRadius: 6))
    }
}

extension InterfaceRepair {
    struct Support: Hashable, Sendable, Identifiable {
        let owner: CADID, local: CADID, input: Int
        enum Kind: String, Sendable { case face, edge, vertex }
        let title: String, kind: Kind
        var id: Self { self }
    }
    struct Plane: Identifiable {
        let id: UInt32
        let center, normal, extent: SIMD3<Double>
        var title: String {
            let axes = ["X", "Y", "Z"]
            let axis = (0..<3).max { abs(normal[$0]) < abs(normal[$1]) } ?? 2
            let side = normal[axis] >= 0 ? "+" : "−"
            let coordinates = [center.x, center.y, center.z].map { Dimensions.formatMeasurement($0, fractionDigits: 2) }.joined(separator: ", ")
            return "#\(id)   \(side)\(axes[axis])   [\(coordinates)] mm"
        }
    }

    /// One row per source face. Mesh bounds are only a guide. The chosen face must
    /// pass the exact B-rep check below before changing any dependent feature input.
    func planes(on source: CADID) -> [Plane] {
        guard let mesh = sourceBodies[source]?.scene.mesh else { return [] }
        return Self.planes(in: mesh)
    }
    private static func planes(in mesh: DisplayMesh) -> [Plane] {
        var planes: [UInt32: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = [:]
        for (i, face) in mesh.faceKeys.enumerated() where mesh.planarFaceKeys.contains(face) && mesh.faceReferences[face] != nil {
            for j in 0..<3 {
                let v = mesh.vertices[Int(mesh.indices[3 * i + j])], p = mesh.worldPoint(v.position)
                let (lower, upper, n) = planes[face] ?? (p, p, SIMD3<Double>(v.normal))
                planes[face] = (simd_min(lower, p), simd_max(upper, p), n)
            }
        }
        return planes.map { Plane(id: $0.key, center: ($0.value.0 + $0.value.1) / 2, normal: $0.value.2, extent: $0.value.1 - $0.value.0) }.sorted { $0.id < $1.id }
    }

    struct Choice: Identifiable {
        let id: UInt32, title: String, center: SIMD3<Double>
        var normal: SIMD3<Double>?
        var extent: SIMD3<Double> = .zero
        var curve: String?
    }

    func choices(_ kind: Support.Kind, on source: CADID) -> [Choice] {
        guard let mesh = sourceBodies[source]?.scene.mesh else { return [] }
        return Self.choices(kind, in: mesh)
    }

    static func choices(_ kind: Support.Kind, in mesh: DisplayMesh) -> [Choice] {
        func point(_ p: SIMD3<Double>) -> String {
            [p.x, p.y, p.z].map { Dimensions.formatMeasurement($0, fractionDigits: 3) }.joined(separator: ", ")
        }
        switch kind {
        case .face: return planes(in: mesh).map { Choice(id: $0.id, title: $0.title, center: $0.center, normal: $0.normal, extent: $0.extent) }
        case .vertex:
            return mesh.vertexReferences.keys.sorted().compactMap { id in
                guard mesh.corners.indices.contains(Int(id) - 1) else { return nil }
                let p = mesh.worldPoint(mesh.corners[Int(id) - 1])
                return Choice(id: id, title: "#\(id)   [\(point(p))] mm", center: p)
            }
        case .edge:
            return mesh.edges.compactMap { edge in
                guard mesh.edgeReferences[edge.key] != nil, let first = edge.points.first else { return nil }
                var lower = mesh.edgePoints[first], upper = lower
                for i in edge.points { lower = simd_min(lower, mesh.edgePoints[i]); upper = simd_max(upper, mesh.edgePoints[i]) }
                let center = mesh.worldPoint((lower + upper) * 0.5)
                let type = edge.isStraight ? "Line" : edge.isCircular ? "Arc" : "Curve"
                return Choice(id: edge.key, title: "#\(edge.key)   \(type)   [\(point(center))] mm", center: center, extent: upper - lower, curve: type)
            }.sorted { $0.id < $1.id }
        }
    }

    /// The footprint is normalized in the authored solid frame. Ordinals never carry
    /// meaning between revisions. A proposal has to win on both sides of the match.
    struct Proposal {
        let ordinal: UInt32
        let confidence: Double
        let reason: String
        var label: String { "\(Int((100 * confidence).rounded()))% · \(reason)" }
    }

    struct Footprints {
        let scene: SolidScene
        let rows: [Choice]
        let keys: [UInt32: String]
        let kind: Support.Kind

        init(_ kind: Support.Kind, _ scene: SolidScene) {
            self.kind = kind; self.scene = scene
            let mesh = scene.mesh
            keys = switch kind {
            case .face: mesh.faceReferences
            case .edge: mesh.edgeReferences
            case .vertex: mesh.vertexReferences
            }
            rows = keys.count <= 2048 ? choices(kind, in: mesh) : []
        }

        func reference(_ key: String) -> String {
            switch kind {
            case .face: scene.mesh.preferredFaceReference(key)
            case .edge: scene.mesh.preferredEdgeReference(key)
            case .vertex: key
            }
        }

        private func best(_ source: Choice, from old: Footprints) -> (Choice, Double)? {
            let bounds = scene.properties, prior = old.scene.properties
            let size = bounds.maximum - bounds.minimum, previous = prior.maximum - prior.minimum
            guard size.min() > 1e-8, previous.min() > 1e-8 else { return nil }
            let relative = (source.center - prior.minimum) / previous
            var best: Choice?, distance = Double.infinity, next = Double.infinity
            for row in rows where source.curve == row.curve && row.curve != "Curve" {
                if let a = source.normal, let b = row.normal, simd_dot(a, b) < 0.99999 { continue }
                let dc = simd_distance(relative, (row.center - bounds.minimum) / size)
                let ds = simd_distance(source.extent / previous, row.extent / size)
                let cost = dc + 0.5 * ds
                if cost < distance { next = distance; distance = cost; best = row }
                else { next = min(cost, next) }
            }
            guard let best, distance <= 0.06, next - distance >= 0.025 else { return nil }
            return (best, distance)
        }

        func propose(_ key: String, to target: Footprints) -> Proposal? {
            let ref = reference(key)
            let matches = rows.filter { keys[$0.id] == ref }
            guard matches.count == 1, let source = matches.first, kind == target.kind else { return nil }
            if let hit = target.rows.first(where: { target.keys[$0.id] == target.reference(key) }) {
                return Proposal(ordinal: hit.id, confidence: 1, reason: "Saved reference")
            }
            guard let (winner, distance) = target.best(source, from: self),
                  best(winner, from: target)?.0.id == source.id else { return nil }
            let reason = switch kind {
            case .face: "Normal and relative bounds"
            case .edge: "Curve and relative bounds"
            case .vertex: "Relative position"
            }
            return Proposal(ordinal: winner.id, confidence: 0.98 - 3 * distance, reason: reason)
        }
    }

    func proposals(mapping: [CADID: CADID]) -> [Support: Proposal] {
        var result = [Support: Proposal]()
        let grouped = Dictionary(grouping: supports, by: \.local)
        for (local, group) in grouped {
            guard let original = acceptedBodies[local], let target = mapping[local].flatMap({ sourceBodies[$0] }) else { continue }
            for (kind, inputs) in Dictionary(grouping: group, by: \.kind) {
                let old = Footprints(kind, original.scene), new = Footprints(kind, target.scene)
                for (key, shared) in Dictionary(grouping: inputs, by: { anchors[$0] }) {
                    guard let key, let match = old.propose(key, to: new) else { continue }
                    for input in shared { result[input] = match }
                }
            }
        }
        return result
    }

    struct SupportEdit: Sendable {
        let support: Support, source: EvaluatedBody, ordinal: UInt32?
    }

    /// Explicit picks are made on the incoming design. Otherwise transplant the old
    /// reference only if its identity survives or exact evidence gives one answer.
    static func repairingSupports(_ edits: [SupportEdit], on link: CADID, in package: PartPackage,
                                  using geometry: GeometryService) async throws -> PartPackage {
        guard let feature = package.manifest.linkedAssemblies.first(where: { $0.id == link }),
              case .importSTEP(_, let parts) = feature.parameters, let references = feature.assemblySource else {
            throw MCPFailure("The assembly link is unavailable.")
        }
        var result = package, scenes = [CADID: SolidScene]()
        let owners = Dictionary(uniqueKeysWithValues: result.manifest.features.enumerated().map { ($1.id, $0) })
        let indices = Dictionary(uniqueKeysWithValues: parts.enumerated().map { ($1.bodyId, $0) })
        for edit in edits {
            try Task.checkCancellation()
            let slot = edit.support
            guard let owner = owners[slot.owner],
                  result.manifest.features[owner].inputs.indices.contains(slot.input),
                  let index = indices[slot.local],
                  edit.ordinal == nil ? slot.local == edit.source.id : references.bodyIDs[index] == edit.source.id,
                  let data = package.geometry[parts[index].payloadPath] else {
                throw MCPFailure("Choose an input on the mapped solid.")
            }
            let input = result.manifest.features[owner].inputs[slot.input]
            guard input.bodyVersion == BodyVersion(slot.local, link) else { throw MCPFailure("The selected input changed.") }
            let scene: SolidScene
            if let cached = scenes[slot.local] { scene = cached }
            else {
                let solid = try await geometry.decodeBRep(data, requiringSingleSolid: true)
                scene = try await geometry.scene(for: solid)
                scenes[slot.local] = scene
            }
            do {
                result.manifest.features[owner].inputs[slot.input] = try await input.transferredReference(
                    from: edit.source.scene, to: scene, ordinal: edit.ordinal, using: geometry)
            } catch is CancellationError { throw CancellationError() }
            catch {
                let kind = slot.kind == .face ? "planar support" : slot.kind.rawValue
                throw MCPFailure("‘\(slot.title)’ needs a unique \(kind) for input \(slot.input + 1). Select a replacement in Repair References.")
            }
        }
        return result
    }
}
