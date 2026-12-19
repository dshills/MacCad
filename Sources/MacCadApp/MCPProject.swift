import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var projectTools: [Tool] {
        let change = modelingObject(["designID": string, "parameter": string, "formula": formulaSchema,
                                     "configurationID": string], requiring: [])
        let changes = array(change, min: 1, max: 64)
        let variant = modelingObject(["name": string, "changes": changes], requiring: ["name", "changes"])
        let options: Object = [
            "action": choice(["inspect", "preview", "drill", "rank", "apply", "cancel", "rollback", "checkpoint", "restore"]),
            "revision": integer, "stack": stackSchema, "changes": changes, "alternatives": array(variant, min: 1, max: 12),
            "proposalID": string, "minimumMM": number, "images": boolean, "branch": string, "path": string
        ]
        return [
            Tool("maccad_open_project", "Open all members of a local .maccadproject directory, sources first. Close duplicate designs first.",
                 ["path": string], requiring: ["path"]),
            tool("project", "Inspect a root and all open linked sources. Preview shared parameter formulas (omit designID), targeted formulas or configurations. Drill uses stack with root body IDs, pointMM on the drill line, axis toward tool and diameterMM. Checks saved requirements and optional root minimumMM. Rank alternatives by passing checks then least assembled root volume. Preview, rank, restore and rollback only stage proposals. Review the graph and optional images, then apply by proposalID before any member changes. Cancel discards a proposal. Checkpoint writes a new absolute .maccadproject directory. Restore compares that checkpoint. Save separately after applying.",
                 options, requiring: ["action", "revision"])
        ]
    }

    func openProject(_ args: Arguments) async throws -> Object {
        let (index, root) = try await ProjectArchive.open(args.path(extensions: ["maccadproject"]), in: application)
        let nodes = try EngineeringProject.graph(root.sceneDocument, in: application)
        return ["project": try json(index), "document": root.automationID, "members": try graphRows(nodes)]
    }

    func graphRows(_ nodes: [EngineeringProject.Member]) throws -> [Object] {
        try nodes.map { node in
            let manifest = node.manifest
            let consumers = nodes.filter { $0.sources.contains(node.id) }.map(\.id)
            let edges: [Object] = manifest.features.compactMap { feature in
                let parents = feature.inputs.compactMap(\.producer)
                if parents.isEmpty { return nil }
                return ["featureID": feature.id.description, "dependsOn": parents.map(\.description)]
            }
            let occurrences: [Object] = manifest.linkedAssemblies.compactMap { feature in
                guard let source = feature.assemblySource else { return nil }
                return ["featureID": feature.id.description, "designID": source.documentID.description,
                        "acceptedRevision": source.revision]
            }
            return ["document": node.window.automationID, "designID": node.id.description, "name": node.name,
                    "revision": node.stamp.revision, "sources": node.sources.map(\.description),
                    "whereUsed": consumers.map(\.description), "dependencies": edges, "occurrences": occurrences,
                    "dimensions": try json(manifest.dimensionLinks), "parameters": try json(manifest.parameters ?? []),
                    "configurations": try json(manifest.configurations), "hasChecks": manifest.designRequirements != nil,
                    "drawingCount": manifest.shopDrawings.count + (manifest.assemblyDrawing == nil ? 0 : 1)]
        }
    }

    struct ProjectVariant: Decodable {
        let name: String
        let changes: [EngineeringProject.Edit]
    }

    func rankProject(_ variants: [ProjectVariant], nodes: [EngineeringProject.Member], minimum: Double?) async throws
        -> (rows: [Object], best: ProjectVariant?) {
        var scores = [(Double, Int, Object)]()
        for (index, variant) in variants.enumerated() {
            try Task.checkCancellation()
            do {
                let plan = try await application.engineeringProject.preview(nodes, in: application, changes: variant.changes, minimumMM: minimum)
                scores.append((plan.ready ? plan.volume : .infinity, index, [
                    "name": variant.name, "index": index, "ready": plan.ready, "volumeMM3": plan.volume,
                    "issues": plan.issues, "changedDesigns": plan.updates.count
                ]))
            } catch {
                try Task.checkCancellation()
                scores.append((.infinity, index, ["name": variant.name, "index": index, "ready": false,
                                                  "issues": [error.localizedDescription], "code": "rebuildFailed"]))
            }
        }
        try EngineeringProject.validate(nodes.map(\.stamp), in: application)
        scores.sort { ($0.0, $0.1) < ($1.0, $1.1) }
        let best = scores.first.flatMap { $0.0.isFinite ? variants[$0.1] : nil }
        return (scores.map(\.2), best)
    }

    func project(_ args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        try requireRevision(args, in: doc)
        let service = application.engineeringProject
        let action: String = try args.required("action")
        var allowed: Set<String> = ["document", "revision", "action"]
        switch action {
        case "apply", "cancel": allowed.insert("proposalID")
        case "checkpoint": allowed.formUnion(["branch", "path"])
        case "preview", "drill", "rank", "rollback", "restore":
            allowed.formUnion(["images", "minimumMM"])
            if action == "drill" { allowed.insert("stack") }
            if action == "rank" { allowed.insert("alternatives") }
            if action == "preview" { allowed.insert("changes") }
            if action == "restore" { allowed.insert("path") }
        case "inspect": break
        default: throw MCPFailure("Unknown project action.")
        }
        try args.requireKeys(allowed, "Remove unrelated project arguments.")
        if action == "cancel" {
            service.cancel(try args.required("proposalID"))
            return ["cancelled": true]
        }
        if action == "apply" {
            let updated = try service.apply(args.required("proposalID"), root: doc, in: application)
            return ["applied": true, "revision": doc.part.package.manifest.revision, "members": try graphRows(updated)]
        }
        let nodes = try EngineeringProject.graph(doc, in: application)
        if action == "inspect" { return ["members": try graphRows(nodes)] }
        if action == "checkpoint" {
            let path = try args.path(extensions: ["maccadproject"])
            let archive = try await ProjectArchive.write(nodes, to: path, branch: args.optional("branch") ?? "main", in: application)
            return ["path": path.path, "project": try json(archive)]
        }
        let minimum: Double? = try args.optional("minimumMM")
        let images: Bool = try args.optional("images") ?? false
        var changes: [EngineeringProject.Edit] = try args.optional("changes") ?? []
        var response = Object(), restoring: [CADID: PartPackage]?
        if action == "restore" {
            let (archive, parts) = try await ProjectArchive.read(args.path(extensions: ["maccadproject"]))
            guard archive.rootID == doc.part.package.manifest.documentId else { throw MCPFailure("Select a checkpoint of this assembly.") }
            response["project"] = try json(archive)
            restoring = parts
        }
        if action == "rollback" { restoring = try service.prior(nodes) }
        if action == "rank" {
            let ranking = try await rankProject(args.required("alternatives"), nodes: nodes, minimum: minimum)
            response["ranking"] = ranking.rows
            guard let winner = ranking.best else { response["ready"] = false; return response }
            changes = winner.changes
            response["selected"] = winner.name
        }
        let drilling = action == "drill" ? try await stackPackages(args.sub("stack"), in: doc) : [:]
        let plan = try await service.preview(nodes, in: application, changes: changes, restoring: restoring, drilling: drilling,
                                             minimumMM: minimum, images: images)
        var impacts = [Object]()
        for member in plan.impacts {
            let first = pngs.count
            if images && !member.comparison.frames.isEmpty { pngs += try await member.comparison.pngs() }
            impacts.append(["designID": member.id.description, "name": member.name,
                            "changed": plan.updates[member.id] != nil, "comparison": try json(member.comparison.report),
                            "checks": member.checks, "drawingCount": member.drawingCount, "images": Array(first..<pngs.count)])
        }
        try EngineeringProject.validate(plan.stamps, in: application)
        response["members"] = impacts
        response["ready"] = plan.ready
        response["issues"] = plan.issues
        if plan.ready {
            service.stage(plan)
            response["proposalID"] = plan.id.description
        }
        return response
    }
}
