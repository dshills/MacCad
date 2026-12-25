import Foundation
import MacCadSketch

/// A placed occurrence keeps an accepted, self-contained solid snapshot. The
/// external design is resolved by document identity only on explicit refresh.
public struct LinkedAssemblySource: Codable, Sendable, Equatable {
    public let documentID: CADID; public let revision: UInt64; public let bodyIDs, upstream: [CADID]

    func validate(_ feature: Feature, in destination: CADID) throws {
        guard case .importSTEP(_, let parts) = feature.parameters,
              feature.componentID != nil, !bodyIDs.isEmpty,
              parts.count == bodyIDs.count, Set(bodyIDs).count == bodyIDs.count,
              documentID != destination, !upstream.contains(destination), !upstream.contains(documentID),
              upstream.count <= 64, Set(upstream).sorted() == upstream else {
            throw SketchError.invalid("Invalid or circular assembly link. Check its source, solids and upstream designs.")
        }
    }
}

extension PartManifest {
    public var linkedAssemblies: [Feature] { features.filter { $0.assemblySource != nil } }
    public var upstreamDocuments: [CADID] {
        var ids = Set(dimensionLinks.flatMap { [$0.sourceDocumentID] + $0.upstream })
        for link in features.compactMap(\.assemblySource) {
            ids.insert(link.documentID)
            ids.formUnion(link.upstream)
        }
        return ids.sorted()
    }
}

public enum AssemblyLinkEdit: Sendable {
    case insert(name: String, placement: ComponentPlacement), refresh(feature: CADID?), replace(feature: CADID, sourceByLocal: [CADID: CADID]? = nil, retiring: Set<CADID> = []), detach(feature: CADID)
}

extension PartPackage {
    /// Resolve in a private value before PartHistory validates references and
    /// replays dependent operations. No filesystem access, even during replay.
    public func updatingAssembly(_ edit: AssemblyLinkEdit, source: PartEvaluation?,
                                 using geometryService: GeometryService) async throws -> PartPackage {
        var result = self
        let targetID = manifest.documentId
        func index(_ id: CADID) throws -> Int {
            guard let i = manifest.features.firstIndex(where: { $0.id == id && $0.assemblySource != nil }) else {
                throw SketchError.invalid("Choose a linked occurrence from this assembly.")
            }
            return i
        }
        if case .detach(let feature) = edit {
            result.manifest.features[try index(feature)].assemblySource = nil
            return result
        }
        guard let source, source.rebuildIssues.isEmpty, !source.active.isEmpty else {
            throw SketchError.invalid("Choose a rebuilt source with at least one solid.")
        }
        let upstream = source.package.manifest
        guard upstream.documentId != targetID, !upstream.upstreamDocuments.contains(targetID) else {
            throw SketchError.invalid("This source already depends on the receiving document. Linking it would create a cycle.")
        }
        let incoming = source.assembledBodies
        guard incoming.count == source.active.count else { throw SketchError.invalid("Resolve missing assembly poses before linking.") }
        let sourceRecords = Dictionary(uniqueKeysWithValues: upstream.bodies.map { ($0.id, $0) })
        let originalRecords = Dictionary(uniqueKeysWithValues: manifest.bodies.enumerated().map { ($1.id, $0) })
        let targets: [Int]
        var replacing = false, sourceByLocal: [CADID: CADID]?
        var retired = Set<CADID>()
        switch edit {
        case .detach: return result
        case .insert(let name, let placement):
            try placement.validate()
            let title = try PartComponent.validatedName(name)
            if result.manifest.components.isEmpty { result.manifest.components = [PartComponent(name: PartComponent.rootName)] }
            let component = PartComponent(name: title, placement: placement == .identity ? nil : placement)
            result.manifest.components.append(component)
            targets = [result.manifest.features.count]
            result.manifest.features.append(Feature(.importSTEP(title, []), inputs: [], name: title, componentID: component.id))
        case .refresh(let feature):
            targets = try feature.map { [try index($0)] } ?? manifest.features.indices.filter {
                manifest.features[$0].assemblySource?.documentID == upstream.documentId
            }
            guard !targets.isEmpty, targets.allSatisfy({ manifest.features[$0].assemblySource?.documentID == upstream.documentId }) else {
                throw SketchError.invalid("Refresh needs the original source. Choose Replace to change documents.")
            }
        case .replace(let feature, let mapping, let retire):
            let i = try index(feature)
            targets = [i]
            replacing = true
            guard let link = manifest.features[i].assemblySource, case .importSTEP(_, let old) = manifest.features[i].parameters else {
                throw SketchError.invalid("Missing linked solids.")
            }
            let incomingIDs = Set(incoming.map(\.id))
            if let mapping {
                guard mapping.count == min(old.count, incoming.count),
                      Set(mapping.keys).isDisjoint(with: retire),
                      Set(mapping.keys).union(retire) == Set(old.map(\.bodyId)),
                      Set(mapping.values).count == mapping.count, Set(mapping.values).isSubset(of: incomingIDs) else {
                    throw SketchError.invalid("Choose exactly one distinct replacement for each accepted solid.")
                }
                if link.documentID == upstream.documentId {
                    guard zip(old, link.bodyIDs).allSatisfy({ !incomingIDs.contains($1) || mapping[$0.bodyId] == $1 }) else {
                        throw SketchError.invalid("Repair cannot redirect an existing source identity.")
                    }
                }
                sourceByLocal = mapping
                retired = retire
            } else if !retire.isEmpty || (link.documentID == upstream.documentId && Set(link.bodyIDs) != incomingIDs) {
                throw SketchError.invalid("Use Repair References to review changed source identities.")
            }
        }

        // A repeated occurrence shares exact B-rep bytes, including after a
        // refresh. Preserve payload paths and evaluated geometry when unchanged.
        var byDigest: [String: String] = [:]
        for payload in manifest.payloads where payload.purpose == .importedBRep {
            byDigest[payload.sha256] = payload.path
        }
        var paths: [CADID: String] = [:]
        for body in incoming {
            try Task.checkCancellation()
            let bytes = try await geometryService.encodeBRep(body.scene.solid)
            let record = PayloadRecord(path: "geometry/\(CADID()).brep", bytes: bytes)
            if let existing = byDigest[record.sha256], result.geometry[existing] == bytes {
                paths[body.id] = existing
            } else {
                byDigest[record.sha256] = record.path
                paths[body.id] = record.path
                result.geometry[record.path] = bytes
                result.manifest.payloads.append(record)
            }
        }
        for i in targets {
            try Task.checkCancellation()
            var feature = result.manifest.features[i]
            guard case .importSTEP(let label, let old) = feature.parameters else { throw SketchError.invalid("Missing linked solids.") }
            let prior = feature.assemblySource?.bodyIDs ?? []
            var localBySource = Dictionary(uniqueKeysWithValues: zip(prior, old))
            if replacing {
                // A single solid is unambiguous. For multi-solid replacements
                // use only a complete one-to-one match, never array position.
                if let sourceByLocal {
                    localBySource = [:]
                    for part in old {
                        if let sourceID = sourceByLocal[part.bodyId] { localBySource[sourceID] = part }
                    }
                } else if incoming.count != old.count {
                    throw SketchError.invalid("Use Repair References to review added or retired solids.")
                } else if old.count == 1 {
                    localBySource = [incoming[0].id: old[0]]
                } else if Set(prior) != Set(incoming.map(\.id)) || upstream.documentId != feature.assemblySource?.documentID {
                    let groups = Dictionary(grouping: old, by: { $0.instanceNames.last ?? "" })
                    localBySource = [:]
                    for body in incoming {
                        guard let name = sourceRecords[body.id].map({ ImportedPart.instanceName($0.name) }), let matches = groups[name], matches.count == 1 else {
                            throw SketchError.invalid("Use distinct matching solid names or choose Repair References to map each solid.")
                        }
                        localBySource[body.id] = matches[0]
                    }
                    guard Set(localBySource.values.map(\.bodyId)).count == old.count else {
                        throw SketchError.invalid("Replacement has ambiguous solid names.")
                    }
                }
            } else if !Set(prior).isSubset(of: Set(incoming.map(\.id))) {
                throw SketchError.invalid("The source lost a solid. Restore it, replace the occurrence explicitly or detach the accepted version.")
            }
            var records = [ImportedPart](), outputs = [FeatureOutput]()
            var purchaseGroups = [String:String]()
            for body in incoming {
                guard let sourceRecord = sourceRecords[body.id], let path = paths[body.id] else { throw SketchError.invalid("A source solid is unavailable.") }
                let previous = localBySource[body.id]
                let local = previous?.bodyId ?? CADID()
                let part = ImportedPart(bodyId: local, partKey: local.description, payload: local,
                                        instancePath: [feature.id.description, local.description],
                                        instanceNames: [label, sourceRecord.name], rgba: body.rgba)
                    .assigningBodyID(local, payloadPath: path)
                records.append(part)
                outputs.append(FeatureOutput(local, .create, Provenance.imported(partKey: part.partKey, instancePath: part.instancePath, slot: part.bodySlot)))
                if let position = originalRecords[local] {
                    var record = result.manifest.bodies[position]
                    if ImportedPart.instanceName(record.name) == previous?.instanceNames.last { record.name = sourceRecord.name }
                    record.appearance = sourceRecord.appearance
                    record.densityKgM3 = sourceRecord.densityKgM3
                    record.procurement = sourceRecord.procurement?.copied(remapping: &purchaseGroups)
                    result.manifest.bodies[position] = record
                } else {
                    result.manifest.bodies.append(BodyRecord(id: local, name: sourceRecord.name, visible: sourceRecord.visible,
                                                              appearance: sourceRecord.appearance, densityKgM3: sourceRecord.densityKgM3,
                                                              procurement: sourceRecord.procurement?.copied(remapping: &purchaseGroups)))
                }
            }
            feature.parameters = .importSTEP(label, records)
            feature.outputs = outputs
            feature.assemblySource = LinkedAssemblySource(documentID: upstream.documentId, revision: upstream.revision,
                                                         bodyIDs: incoming.map(\.id), upstream: upstream.upstreamDocuments)
            result.manifest.features[i] = feature
        }
        if !retired.isEmpty {
            result.manifest.bodies.removeAll { retired.contains($0.id) }
            // The manifest deliberately permits stale drawings and dormant references.
            // Even those must never be orphaned by a supplier update. Check all saved
            // roles, including suppressed features and configuration overrides.
            let encoded = try JSONEncoder().encode(result.manifest)
            for id in retired {
                try Task.checkCancellation()
                if encoded.range(of: Data(id.description.utf8)) != nil {
                    let title = originalRecords[id].map { manifest.bodies[$0].name } ?? id.description
                    throw SketchError.invalid("‘\(title)’ is still referenced. Reassign its uses before retiring this solid.")
                }
            }
        }
        let used = Set(result.manifest.features.flatMap { feature -> [String] in
            if case .importSTEP(_, let solids) = feature.parameters { return solids.map(\.payloadPath) }
            return []
        })
        result.manifest.payloads.removeAll { $0.purpose == .importedBRep && !used.contains($0.path) }
        result.geometry = result.geometry.filter { used.contains($0.key) }
        try Task.checkCancellation()
        return result
    }
}

extension FeatureInput {
    /// Repair one direct assembly input without changing its local body version or sketch entity.
    /// Ordinals are only for the explicitly selected source. They never cross the B-rep round trip.
    public func transferredReference(from source: SolidScene, to target: SolidScene,
                                     ordinal: UInt32? = nil, using geometry: GeometryService) async throws -> FeatureInput {
        guard let (kind, saved) = reference, let version = bodyVersion else {
            throw SketchError.invalid("Choose a face, edge or vertex input.")
        }
        let old: String?
        switch kind {
        case .face:
            if let ordinal {
                old = source.mesh.planarFaceKeys.contains(ordinal) ? source.mesh.faceReferences[ordinal] : nil
            } else {
                if target.mesh.faceReferences.values.contains(target.mesh.preferredFaceReference(saved)) { return self }
                old = saved
            }
        case .edge:
            if let ordinal { old = source.mesh.edgeReferences[ordinal] }
            else {
                if target.mesh.edgeReferences.values.contains(target.mesh.preferredEdgeReference(saved)) { return self }
                old = saved
            }
        case .vertex:
            if let ordinal { old = source.mesh.vertexReferences[ordinal] }
            else {
                if target.mesh.vertexReferences.values.contains(saved) { return self }
                old = saved
            }
        }
        guard let old else { throw SketchError.invalid("Choose an available planar support, edge or vertex on the mapped solid.") }
        let key = try await IndependentReference.matching(kind, key: old, from: source, to: target, using: geometry)
        switch self {
        case .face: return .face(version, key)
        case .edge: return .edge(version, key)
        case .vertex: return .vertex(version, key)
        case .projectedEdge(_, _, let entity): return .projectedEdge(version, key, entity)
        default: return self
        }
    }
}
