import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var dimensionLinkTools: [Tool] {
        let geometry = modelingObject(["body": string, "other": string, "edge": string, "axis": choice(AssemblyDimension.Axis.self),
                                       "measure": choice(AssemblyDimension.Measure.self)], requiring: ["body", "axis", "measure"])
        let pair = modelingObject(["target": string, "source": string, "geometry": geometry, "factor": number, "offset": number], requiring: ["target"])
        let projection = modelingObject(["body": string, "edge": string, "plane": choice(DatumPlane.self), "prefix": string,
                                         "profile": choice(AssemblyProjection.Profile.self), "clearanceMM": number, "offsetMM": number],
                                        requiring: ["body", "plane", "prefix", "profile"])
        return [
            tool("list_dimension_links", "Inspect saved cross-document dimensions and their dependent features. Reports closed or ambiguous sources, missing parameters, name changes and proposed values. Open sources separately. Never reads another file.", readOnly: true),
            tool("edit_dimension_links", "Preview a group of linked dimensions as one undoable edit. link or relink uses an open source document. Each binding needs a target parameter and either source parameter name or geometry. Measure saved assembly bounding boxes in mm by get_model body ID and world axis. One body: size, minimum, center, maximum, diameter (outer shaft rim normal to axis). For center, diameter or a circle projection, edge optionally names one full circular reference from get_topology, including a bore. With other: span of both, signed gap (negative overlaps), center pitch, signed center offset to other or radialPitch between centers perpendicular to axis. project uses source + projection to add a constrained rectangular envelope or circular shaft sketch. prefix names the linked dimensions and editable clearanceMM per side. offsetMM follows sketch normal. Target = source × factor + offset in mm, degrees or unitless numbers. refresh reads original IDs, optionally restricted by targets. detach keeps accepted values and requires targets only. Use plan_status, apply_plan or cancel_plan. Keep source unchanged until Apply.",
                 ["revision": integer, "action": choice(["link", "refresh", "relink", "detach", "project"]), "source": peerSourceSchema,
                  "projection": projection, "bindings": array(pair, min: 1, max: 64), "targets": array(string, min: 1, max: 64)], requiring: ["revision", "action"])
        ]
    }

    func listDimensionLinks(_ manifest: PartManifest) throws -> Object {
        let usage = try manifest.parameterUsage()
        let items = try manifest.dimensionLinks.map { link -> Object in
            guard let name = manifest.parameterName(for: link.targetID) else { throw MCPFailure("A link has no target.") }
            var row: Object = [
                "target": name, "targetID": link.targetID.description, "sourceDocumentID": link.sourceDocumentID.description,
                "sourceRevision": link.sourceRevision,
                "sourceValue": link.sourceValue, "value": link.value, "factor": link.factor, "offset": link.offset, "kind": link.kind.rawValue,
                "dependentParameters": usage[name]?.parameters ?? [],
                "dependentFeatures": usage[name]?.features.map { ["id": $0.id.description, "name": $0.name] } ?? []
            ]
            if let geometry = link.geometry {
                row["geometry"] = try json(geometry)
            } else {
                row["sourceParameterID"] = link.sourceParameterID?.description
                row["source"] = link.sourceName
            }
            let peers = application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == link.sourceDocumentID }
            guard peers.count == 1, let peer = peers.first else { row["status"] = peers.isEmpty ? "closed" : "ambiguous"; return row }
            let source = peer.sceneDocument.part.package.manifest
            row["document"] = peer.automationID; row["revision"] = source.revision
            let part = peer.sceneDocument.part
            if let geometry = link.geometry {
                guard part.active[geometry.body] != nil, geometry.other.map({ part.active[$0] != nil }) ?? true else {
                    row["status"] = "missing"; return row
                }
                let labels = peer.sceneDocument.bodyDisplayNames
                row["bodyName"] = labels.label(for: geometry.body)
                if let second = geometry.other { row["otherName"] = labels.label(for: second) }
            } else if let id = link.sourceParameterID {
                guard let current = source.parameterName(for: id) else {
                    row["status"] = "missing"; row["suggestions"] = (source.parameters ?? []).filter { $0.kind == link.kind }.map(\.name); return row
                }
                row["currentName"] = current
            }
            guard let proposed = try? link.refreshed(from: part),
                  proposed.kind == link.kind, proposed.value.isFinite, !proposed.upstream.contains(manifest.documentId),
                  part.rebuildIssues.isEmpty else { row["status"] = "incompatible"; return row }
            row["proposedValue"] = proposed.value
            row["proposedSourceValue"] = proposed.sourceValue
            row["status"] = proposed.value != link.value ? "changed" : proposed.sourceName != link.sourceName ? "renamed" : "current"
            return row
        }
        return ["revision": manifest.revision, "items": items]
    }

    func editDimensionLinks(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let manifest = doc.part.package.manifest, action: String = try args.required("action"), names: [String]? = try args.optional("targets")
        guard (action == "project") == args.has("projection") else {
            throw MCPFailure("Use projection only with the project action.")
        }
        let targets = try (names ?? []).map { name -> CADID in
            guard let id = manifest.parameterIdentity(named: name), manifest.dimensionLink(for: id) != nil else {
                throw MCPFailure("Choose a linked target from list_dimension_links.")
            }
            return id
        }
        guard Set(targets).count == targets.count else { throw MCPFailure("Use each link once.") }
        var updated = [DimensionLink](), validate: (@MainActor () throws -> Void)?
        if action == "detach" {
            guard !targets.isEmpty, !args.hasAny(["source", "bindings"]) else { throw MCPFailure("Detach needs just the target names.") }
        } else {
            let (window, check) = try openPeerSource(args, missing: "Open the source document and use its current handle.",
                                                     changed: "The source changed or closed. Review the updated dimensions and preview again.")
            let peer = window.sceneDocument, source = peer.part.package.manifest
            guard source.documentId != manifest.documentId, peer.part.rebuildIssues.isEmpty else {
                throw MCPFailure("Choose a different, fully rebuilt source document.")
            }
            // A formerly independent upstream file may have acquired a new link
            // after the source saved its ancestry. Recheck the open graph on Apply.
            let origin = source.documentId, destination = manifest.documentId
            validate = { [weak application] in
                try check()
                guard let application else { throw MCPFailure("The source is closed.") }
                let opened = Dictionary(grouping: application.mcpWindows.map { $0.sceneDocument.part.package.manifest },
                                        by: \.documentId)
                var visited = Set<CADID>(), pending = [origin]
                while let id = pending.popLast() {
                    guard id != destination else { throw MCPFailure("This would create a circular document link.") }
                    guard visited.insert(id).inserted else { continue }
                    for m in opened[id] ?? [] { pending += m.upstreamDocuments }
                }
            }
            try validate?()
            switch action {
            case "project":
                guard !args.hasAny(["bindings", "targets"]) else {
                    throw MCPFailure("Project needs just a source and projection.")
                }
                let request = try args.sub("projection")
                let profile = try AssemblyProjection(source: peer.part, body: request.required("body"),
                                                     profile: request.required("profile"), plane: request.required("plane"),
                                                     prefix: request.required("prefix"), clearance: request.optional("clearanceMM") ?? 0,
                                                     offset: request.optional("offsetMM") ?? 0, edge: request.optional("edge"))
                let (proposed, sketch, drivers) = try profile.inserting(in: manifest)
                let report: Object = ["action": action, "featureID": sketch.id.description, "name": sketch.name,
                                      "targets": drivers.compactMap { proposed.parameterName(for: $0.targetID) },
                                      "plane": profile.plane.rawValue, "profile": profile.profile.rawValue,
                                      "centerMM": [profile.center.x, profile.center.y], "sizeMM": [profile.size.x, profile.size.y]]
                try doc.beginModelingReview(label: "Project \(sketch.name)", commands: [.createSketchGeometry],
                                            revision: manifest.revision, sourceCheck: validate) { history, progress in
                    var package = history.current.package; package.manifest = proposed
                    let candidate = try await history.prepareParameterEdit(package)
                    try history.acceptModelingPlanStep(candidate)
                    guard history.current.rebuildIssues.isEmpty else { throw MCPFailure("The projected sketch failed to rebuild.") }
                    progress(1)
                    return [report]
                }
                return planStatus(in: doc, compact: true).merging(["projection": report]) { _, v in v }
            case "refresh":
                guard !args.has("bindings") else { throw MCPFailure("Use relink to replace a source.") }
                let links = manifest.dimensionLinks.filter { $0.sourceDocumentID == source.documentId && (names == nil || targets.contains($0.targetID)) }
                guard !links.isEmpty, names == nil || links.count == targets.count else {
                    throw MCPFailure("Choose links to this source. Use relink if the source document was replaced.")
                }
                updated = try links.map { try $0.refreshed(from: peer.part) }
            case "link", "relink":
                guard names == nil else { throw MCPFailure("Provide bindings instead of targets to link dimensions.") }
                for item in try args.array("bindings") {
                    guard let object = item as? Object else { throw MCPFailure("Choose source and target parameters.") }
                    let b = Arguments(values: object)
                    guard let to = try manifest.parameterIdentity(named: b.required("target")),
                          b.has("geometry") != b.has("source") else {
                        throw MCPFailure("Choose a target parameter and either source or geometry.")
                    }
                    let prior = manifest.dimensionLink(for: to)
                    guard (prior == nil) == (action == "link") else { throw MCPFailure("Use link for an independent dimension and relink for a linked dimension.") }
                    let factor = try b.optional("factor") ?? prior?.factor ?? 1, offset = try b.optional("offset") ?? prior?.offset ?? 0
                    if let geometry: AssemblyDimension = try b.optional("geometry") {
                        updated.append(try .init(target: to, source: peer.part, geometry: geometry, factor: factor, offset: offset))
                    } else {
                        guard let from = try source.parameterIdentity(named: b.required("source")) else {
                            throw MCPFailure("Choose a current source parameter from list_parameters.")
                        }
                        updated.append(try .init(target: to, source: source, parameter: from, factor: factor, offset: offset))
                    }
                }
            default: throw MCPFailure("Choose link, refresh, relink, project or detach.")
            }
        }
        var proposed = manifest
        try proposed.updateDimensionLinks(updated, detaching: action == "detach" ? Set(targets) : [])
        let old = try manifest.parameterValues(), new = try proposed.parameterValues()
        let changes: [Object] = try (updated.map(\.targetID) + (action == "detach" ? targets : [])).map { id in
            guard let name = manifest.parameterName(for: id), let a = old[name], let b = new[name] else { throw MCPFailure("A linked dimension is unavailable.") }
            return ["target": name, "kind": a.kind.rawValue, "from": DimensionLink.display(a), "to": DimensionLink.display(b)]
        }
        if proposed == manifest { return ["status": "unchanged", "changes": changes, "revision": manifest.revision] }
        let plan = try MacCadModelingPlan(label: "Linked Dimensions",
                                          objects: [Self.planStep("set_parameters", ["parameters": try json(proposed.parameters ?? [])])])
        try doc.beginModelingPlan(plan, revision: manifest.revision, sourceCheck: validate) { history, progress in
            var package = history.current.package; package.manifest = proposed
            let candidate = try await history.prepareParameterEdit(package); try history.acceptModelingPlanStep(candidate)
            guard history.current.rebuildIssues.isEmpty else { throw MCPFailure("Linked dimensions broke a dependent feature.") }
            progress(1)
            return [["action": action, "changes": changes, "links": proposed.dimensionLinks.count]]
        }
        return planStatus(in: doc, compact: true).merging(["changes": changes]) { _, v in v }
    }
}
