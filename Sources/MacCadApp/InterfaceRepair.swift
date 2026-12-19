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
        let volume: Double

        init(_ body: EvaluatedBody, name: String) {
            self.id = body.id; self.name = name
            let p = body.scene.properties
            size = p.maximum - p.minimum
            center = (p.minimum + p.maximum) * 0.5
            volume = p.volume
        }

        var label: String {
            [size.x, size.y, size.z].map { Dimensions.formatMeasurement($0, fractionDigits: 2) }.joined(separator: " × ") + " mm"
        }
    }

    struct Slot: Identifiable {
        let solid: Solid
        let prior: CADID
        let preserved: Bool
        let faceUsers, edgeUsers: Int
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
            score = 0.45 * sizeError + 0.3 * volumeError + 0.2 * min(1, offset) + (sameName ? 0 : 0.05)
        }
    }

    let id: CADID
    let slots: [Slot], candidates: [Solid]
    let sourceRevision, revision: UInt64
    let sourceBodies: [CADID: EvaluatedBody]
    let supports: [Support]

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
        guard bodies.count == source.active.count, bodies.count == parts.count else {
            throw MCPFailure("Repair needs \(parts.count) replacement solids. The source supplies \(bodies.count).")
        }
        id = featureID; revision = manifest.revision; sourceRevision = incoming.revision
        sourceBodies = Dictionary(uniqueKeysWithValues: bodies.map { ($0.id, $0) })
        var direct: [Support] = []
        for user in manifest.features {
            switch user.parameters {
            case .hole, .sketch:
                for (i, input) in user.inputs.enumerated() {
                    guard case .face(let version, _) = input, version.featureId == featureID else { continue }
                    direct.append(Support(owner: user.id, local: version.bodyId, input: i, title: user.name))
                }
            default: break
            }
        }
        supports = direct
        let names = Dictionary(uniqueKeysWithValues: incoming.bodies.map { ($0.id, $0.name) })
        candidates = bodies.map { Solid($0, name: names[$0.id] ?? $0.id.description) }
        let ids = Set(bodies.map(\.id))
        var faces: [CADID: Int] = [:], edges: [CADID: Int] = [:]
        for input in manifest.features.flatMap(\.inputs) where input.producer == featureID {
            switch input {
            case .face(let v, _): faces[v.bodyId, default: 0] += 1
            case .edge(let v, _), .projectedEdge(let v, _, _): edges[v.bodyId, default: 0] += 1
            default: break
            }
        }
        slots = try zip(parts, link.bodyIDs).map { part, oldID in
            guard let accepted = parent.versions[BodyVersion(part.bodyId, featureID)] else {
                throw MCPFailure("Enable the linked feature to inspect its accepted geometry.")
            }
            return Slot(solid: Solid(accepted, name: part.instanceNames.last ?? part.bodyId.description), prior: oldID,
                        preserved: link.documentID == incoming.documentId && ids.contains(oldID),
                        faceUsers: faces[part.bodyId] ?? 0, edgeUsers: edges[part.bodyId] ?? 0)
        }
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

    func validate(_ mapping: [CADID: CADID]) throws {
        guard mapping.count == slots.count, Set(mapping.keys) == Set(slots.map(\.id)),
              Set(mapping.values) == Set(candidates.map(\.id)) else {
            throw MCPFailure("Match every accepted solid to a different replacement.")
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
            rows = review.planes(on: source).map { ["face": Int($0.id), "centerMM": vector($0.center), "normal": vector($0.normal)] }
        } else if let local: CADID = try args.optional("bodyID") {
            guard let slot = review.slots.first(where: { $0.id == local }) else { throw MCPFailure("Select an accepted body in this occurrence.") }
            rows = review.ranked(for: slot).map { match in
                var row = solid(match.candidate)
                row["sourceBodyID"] = match.id.description
                row["preserved"] = match.sameIdentity
                row["nameMatches"] = match.sameName
                row["score"] = match.score
                row["centerDistanceMM"] = match.distance
                row["volumeChangePercent"] = 100 * match.volumeChange
                return row
            }
        } else {
            rows = review.slots.map { slot in
                var row = solid(slot.solid)
                row["localBodyID"] = slot.id.description
                row["priorSourceBodyID"] = slot.prior.description
                row["preserved"] = slot.preserved
                row["faceInputs"] = slot.faceUsers
                row["supports"] = review.supports.filter { $0.local == slot.id }.map {
                    ["featureID": $0.owner.description, "name": $0.title, "input": $0.input] as Object
                }
                row["edgeInputs"] = slot.edgeUsers
                return row
            }
        }
        return ["revision": review.revision, "sourceRevision": review.sourceRevision,
                "featureID": review.id.description, "offset": offset, "total": rows.count,
                "items": Array(rows.dropFirst(offset).prefix(limit))]
    }
}

struct InterfaceRepairSheet: View {
    let review: InterfaceRepair
    let preview: ([CADID: CADID], [InterfaceRepair.Support: UInt32]) -> Void
    @Environment(\.dismiss) private var dismiss
    @CurrentWorkspaceStyle private var style
    @State private var active: CADID?
    @State private var mapping: [CADID: CADID]
    @State private var search = ""
    @State private var faces: [InterfaceRepair.Support: UInt32] = [:]

    init(review: InterfaceRepair, preview: @escaping ([CADID: CADID], [InterfaceRepair.Support: UInt32]) -> Void) {
        self.review = review; self.preview = preview
        _mapping = State(initialValue: review.preserved)
        _active = State(initialValue: (review.slots.first { !$0.preserved } ?? review.slots.first)?.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Repair References", systemImage: "link").font(.title2.weight(.semibold))
                Spacer()
                Text("\(mapping.count) of \(review.slots.count) matched").monospacedDigit().foregroundStyle(style.linear)
            }
            Text("Select an accepted solid and choose its new source. Matching geometry is a suggestion. Existing source identities stay linked.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(alignment: .top, spacing: 16) {
                VStack(alignment: .leading) {
                    Text("Accepted solids").font(.headline)
                    List(review.slots, selection: $active) { slot in
                        HStack {
                            Image(systemName: slot.preserved ? "lock" : mapping[slot.id] == nil ? "circle" : "checkmark.circle.fill")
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
                Button("Preview Repair") { preview(mapping, faces) }
                    .disabled(mapping.count != review.slots.count || (mapping == review.preserved && faces.isEmpty))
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
            Text("\(slot.faceUsers) direct face inputs  ·  \(slot.edgeUsers) edge inputs  ·  \(volume(slot.solid)) accepted")
                .font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            if let source = mapping[slot.id], review.supports.contains(where: { $0.local == slot.id }) {
                let planes = review.planes(on: source)
                Menu("Planar supports · \(faces.keys.filter { $0.local == slot.id }.count) changed") {
                    ForEach(review.supports.filter { $0.local == slot.id }) { support in
                        Menu("\(support.title) · Input \(support.input + 1)") {
                            Button("Keep existing reference") { faces[support] = nil }
                            ForEach(planes) { plane in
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
                                    Text(String(match.id.description.prefix(8)) + (match.sameIdentity ? "  ·  Original ID" : used.contains(match.id) && !picked ? "  ·  Already used" : ""))
                                        .font(.caption.monospaced()).foregroundStyle(.secondary)
                                }.font(.callout.monospacedDigit())
                                Spacer()
                                Image(systemName: picked ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(picked ? style.valid : style.secondary)
                            }
                            .padding(9).background(picked ? style.linear.opacity(0.12) : style.ledger, in: RoundedRectangle(cornerRadius: 8))
                            .contentShape(Rectangle())
                        }.buttonStyle(.plain).help(match.id.description)
                            .disabled(slot.preserved || (used.contains(match.id) && !picked))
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
        let title: String
        var id: Self { self }
    }
    struct Plane: Identifiable {
        let id: UInt32
        let center, normal: SIMD3<Double>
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
        var planes: [UInt32: (SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = [:]
        for (i, face) in mesh.faceKeys.enumerated() where mesh.planarFaceKeys.contains(face) && mesh.faceReferences[face] != nil {
            for j in 0..<3 {
                let v = mesh.vertices[Int(mesh.indices[3 * i + j])], p = mesh.worldPoint(v.position)
                let (lower, upper, n) = planes[face] ?? (p, p, SIMD3<Double>(v.normal))
                planes[face] = (simd_min(lower, p), simd_max(upper, p), n)
            }
        }
        return planes.map { Plane(id: $0.key, center: ($0.value.0 + $0.value.1) / 2, normal: $0.value.2) }.sorted { $0.id < $1.id }
    }

    struct FaceEdit: Sendable {
        let support: Support, source: EvaluatedBody, ordinal: UInt32
    }

    static func repairingFaces(_ edits: [FaceEdit], on link: CADID, in package: PartPackage, using geometry: GeometryService) async throws -> PartPackage {
        guard let feature = package.manifest.linkedAssemblies.first(where: { $0.id == link }),
              case .importSTEP(_, let parts) = feature.parameters, let references = feature.assemblySource else {
            throw MCPFailure("The assembly link is unavailable.")
        }
        var result = package, scenes = [CADID: SolidScene]()
        for edit in edits {
            let slot = edit.support, mesh = edit.source.scene.mesh
            guard let owner = result.manifest.features.firstIndex(where: { $0.id == slot.owner }),
                  result.manifest.features[owner].inputs.indices.contains(slot.input),
                  case .face(let version, _) = result.manifest.features[owner].inputs[slot.input],
                  version == BodyVersion(slot.local, link),
                  let index = parts.firstIndex(where: { $0.bodyId == slot.local }),
                  references.bodyIDs[index] == edit.source.id,
                  let data = package.geometry[parts[index].payloadPath],
                  mesh.planarFaceKeys.contains(edit.ordinal), let sourceKey = mesh.faceReferences[edit.ordinal] else {
                throw MCPFailure("Select a planar support on the mapped solid.")
            }
            if scenes[slot.local] == nil {
                let solid = try await geometry.decodeBRep(data, requiringSingleSolid: true)
                scenes[slot.local] = try await geometry.scene(for: solid)
            }
            guard let scene = scenes[slot.local], scene.mesh.planarFaceKeys.contains(edit.ordinal),
                  let key = scene.mesh.faceReferences[edit.ordinal] else { throw MCPFailure("The selected support did not survive import.") }
            let requested = try await geometry.planarFaceCentroid(of: sourceKey, on: edit.source.scene.solid)
            let imported = try await geometry.planarFaceCentroid(of: key, on: scene.solid)
            guard simd_distance(requested.centroid, imported.centroid) < 1e-5,
                  simd_distance(requested.normal, imported.normal) < 1e-6 else {
                throw MCPFailure("The imported face no longer matches the selected support.")
            }
            result.manifest.features[owner].inputs[slot.input] = .face(version, key)
        }
        return result
    }
}
