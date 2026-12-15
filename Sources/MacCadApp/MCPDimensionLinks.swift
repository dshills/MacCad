import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var dimensionLinkTools: [Tool] {
        let source = modelingObject(["document": string, "revision": integer], requiring: ["document", "revision"])
        let pair = modelingObject(["target": string, "source": string, "factor": number, "offset": number], requiring: ["target", "source"])
        return [
            tool("list_dimension_links", "Inspect saved cross-document dimensions and their dependent features. Reports closed or ambiguous sources, missing parameters, name changes and proposed values. Open sources separately. Never reads another file.",
                 readOnly: true),
            tool("edit_dimension_links", "Preview a group of linked dimensions as one undoable edit. link or relink uses an open source document and bindings with parameter names. Target = source × factor + offset in mm, degrees or unitless numbers. refresh reads the original IDs from the specified open source, optionally restricted by targets. detach keeps the accepted values and requires targets only. Review plan_status and apply_plan or cancel_plan. Keep source unchanged until Apply.",
                 ["revision": integer, "action": choice(["link", "refresh", "relink", "detach"]), "source": source,
                  "bindings": ["type": "array", "items": pair, "minItems": 1, "maxItems": 64] as Object,
                  "targets": ["type": "array", "items": string, "minItems": 1, "maxItems": 64] as Object],
                 requiring: ["revision", "action"])
        ]
    }

    func listDimensionLinks(_ manifest: PartManifest) throws -> Object {
        let usage = try manifest.parameterUsage()
        let items = try manifest.dimensionLinks.map { link -> Object in
            guard let name = manifest.parameterName(for: link.targetID) else { throw MCPFailure("A link has no target.") }
            var row: Object = ["target": name, "targetID": link.targetID.description,
                               "sourceDocumentID": link.sourceDocumentID.description, "sourceParameterID": link.sourceParameterID.description,
                               "source": link.sourceName, "sourceRevision": link.sourceRevision, "sourceValue": link.sourceValue,
                               "value": link.value, "factor": link.factor, "offset": link.offset, "kind": link.kind.rawValue,
                               "dependentParameters": usage[name]?.parameters ?? [],
                               "dependentFeatures": usage[name]?.features.map { ["id": $0.id.description, "name": $0.name] } ?? []]
            let peers = application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == link.sourceDocumentID }
            guard peers.count == 1, let peer = peers.first else {
                row["status"] = peers.isEmpty ? "closed" : "ambiguous"
                return row
            }
            let source = peer.sceneDocument.part.package.manifest
            row["document"] = peer.automationID
            row["revision"] = source.revision
            guard let current = source.parameterName(for: link.sourceParameterID) else {
                row["status"] = "missing"
                row["suggestions"] = (source.parameters ?? []).filter { $0.kind == link.kind }.map(\.name)
                return row
            }
            row["currentName"] = current
            guard let proposed = try? DimensionLink(target: link.targetID, source: source, parameter: link.sourceParameterID,
                                                    factor: link.factor, offset: link.offset),
                  proposed.kind == link.kind, proposed.value.isFinite, !proposed.upstream.contains(manifest.documentId),
                  peer.sceneDocument.part.rebuildIssues.isEmpty else {
                row["status"] = "incompatible"
                return row
            }
            row["proposedValue"] = proposed.value
            row["status"] = proposed.value != link.value ? "changed" : current != link.sourceName ? "renamed" : "current"
            return row
        }
        return ["revision": manifest.revision, "items": items]
    }

    func editDimensionLinks(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let manifest = doc.part.package.manifest
        let action: String = try args.required("action")
        let names: [String]? = try args.optional("targets")
        let targets = try (names ?? []).map { name -> CADID in
            guard let id = manifest.parameterIdentity(named: name), manifest.dimensionLink(for: id) != nil else {
                throw MCPFailure("Choose a linked target from list_dimension_links.")
            }
            return id
        }
        guard Set(targets).count == targets.count else { throw MCPFailure("Use each link once.") }
        var updated = [DimensionLink]()
        var validate: (@MainActor () throws -> Void)?
        if action == "detach" {
            guard !targets.isEmpty, args.values["source"] == nil, args.values["bindings"] == nil else {
                throw MCPFailure("Detach needs just the target names.")
            }
        } else {
            let selection = try Arguments(values: args.object("source"))
            let handle: String = try selection.required("document")
            guard let window = application.mcpWindows.first(where: { $0.automationID == handle }) else {
                throw MCPFailure("Open the source document and use its current handle.")
            }
            let peer = window.sceneDocument
            try requireRevision(selection, in: peer)
            let source = peer.part.package.manifest
            guard source.documentId != manifest.documentId, peer.part.rebuildIssues.isEmpty else {
                throw MCPFailure("Choose a different, fully rebuilt source document.")
            }
            let snapshot = peer.part.evaluationID
            validate = { [weak application, weak window] in
                guard let application, let window, application.mcpWindows.contains(where: { $0 === window }),
                      window.sceneDocument.part.evaluationID == snapshot,
                      window.sceneDocument.part.package.manifest.revision == source.revision else {
                    throw MCPFailure("The source changed or closed. Review the updated dimensions and preview again.")
                }
            }
            switch action {
            case "refresh":
                guard args.values["bindings"] == nil else { throw MCPFailure("Use relink to replace a source.") }
                let links = manifest.dimensionLinks.filter {
                    $0.sourceDocumentID == source.documentId && (names == nil || targets.contains($0.targetID))
                }
                guard !links.isEmpty, names == nil || links.count == targets.count else {
                    throw MCPFailure("Choose links to this source. Use relink if the source document was replaced.")
                }
                updated = try links.map {
                    try DimensionLink(target: $0.targetID, source: source, parameter: $0.sourceParameterID, factor: $0.factor, offset: $0.offset)
                }
            case "link", "relink":
                guard names == nil else { throw MCPFailure("Provide bindings instead of targets to link dimensions.") }
                for item in try args.array("bindings") {
                    guard let object = item as? Object else { throw MCPFailure("Choose source and target parameters.") }
                    let binding = Arguments(values: object)
                    guard let to = try manifest.parameterIdentity(named: binding.required("target")),
                          let from = try source.parameterIdentity(named: binding.required("source")) else {
                        throw MCPFailure("Choose current parameter names from list_parameters.")
                    }
                    let prior = manifest.dimensionLink(for: to)
                    guard (prior == nil) == (action == "link") else {
                        throw MCPFailure("Use link for an independent dimension and relink for a linked dimension.")
                    }
                    updated.append(try DimensionLink(target: to, source: source, parameter: from,
                                                     factor: binding.optional("factor") ?? prior?.factor ?? 1,
                                                     offset: binding.optional("offset") ?? prior?.offset ?? 0))
                }
            default: throw MCPFailure("Choose link, refresh, relink or detach.")
            }
        }
        var proposed = manifest
        try proposed.updateDimensionLinks(updated, detaching: action == "detach" ? Set(targets) : [])
        let old = try manifest.parameterValues(), new = try proposed.parameterValues()
        let changes: [Object] = try (updated.map(\.targetID) + (action == "detach" ? targets : [])).map { id in
            guard let name = manifest.parameterName(for: id), let a = old[name], let b = new[name] else {
                throw MCPFailure("A linked dimension is unavailable.")
            }
            return ["target": name, "kind": a.kind.rawValue, "from": DimensionLink.display(a), "to": DimensionLink.display(b)]
        }
        if proposed == manifest { return ["status": "unchanged", "changes": changes, "revision": manifest.revision] }
        let values = try JSONSerialization.jsonObject(with: JSONEncoder().encode(proposed.parameters ?? []))
        let step: Object = ["command": "maccad_set_parameters", "arguments": ["parameters": values]]
        let plan = try MacCadModelingPlan(label: "Linked Dimensions", objects: [step])
        try doc.beginModelingPlan(plan, revision: manifest.revision, sourceCheck: validate) { history, progress in
            var package = history.current.package
            package.manifest = proposed
            let candidate = try await history.prepareParameterEdit(package)
            try history.acceptModelingPlanStep(candidate)
            guard history.current.rebuildIssues.isEmpty else { throw MCPFailure("Linked dimensions broke a dependent feature.") }
            progress(1)
            return [["action": action, "changes": changes, "links": proposed.dimensionLinks.count]]
        }
        var report = planStatus(in: doc, compact: true)
        report["changes"] = changes
        return report
    }
}
