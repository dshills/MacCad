import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var projectTools: [Tool] {
        let change = modelingObject(["designID": string, "parameter": string, "formula": formulaSchema,
                                     "configurationID": string], requiring: [])
        let changes = array(change, min: 1, max: 64)
        let variant = modelingObject(["name": string, "changes": changes], requiring: ["name", "changes"])
        let variable = modelingObject(["designID": string, "parameter": string, "formulas": array(formulaSchema, min: 1, max: 12)],
                                      requiring: ["parameter", "formulas"])
        let grid = modelingObject(["bodies": strings, "name": string, "columns": integer, "rows": integer,
                                   "columnMM": number, "rowMM": number, "centerMM": coordinates],
                                  requiring: ["bodies","name","columns","rows","columnMM","rowMM"])
        let options: Object = ["grid": grid, "refinements": integer,
            "axes": array(variable, min: 1, max: 6), "objective": choice(["volume", "fewestChanges", "mass"]),
            "action": choice(["inspect", "resolve", "history", "adopt", "material", "performance", "simplify", "fullDetail", "array", "regress", "preview", "drill", "rank", "optimize", "apply", "cancel", "rollback", "checkpoint", "issue", "restore"]),
            "designID": string, "folder": string, "body": string, "minimumSizeMM": number, "every": integer, "revision": integer, "stack": stackSchema, "changes": changes, "alternatives": array(variant, min: 1, max: 12),
            "proposalID": string, "minimumMM": number, "images": boolean, "branch": string, "path": string
        ]
        return [
            Tool("maccad_open_project", "Open a .maccadproject. mode all (default) opens sources first. lightweight rebuilds the root plus optional source designIDs. catalog reads only the checkpoint index. Use project resolve for deferred designs.",
                 ["path": string, "designIDs": strings, "mode": choice(["all", "lightweight", "catalog"])], requiring: ["path"]),
            tool("project", "Inspect a root and all open linked sources. Regress takes one parameter change on the root or a named designID. Test the baseline and target against rebuilds, saved requirements and optional minimumMM. On failure sample toward the baseline, then use refinements (0–8, default 4) to propose a passing edit for review. Check targetPassed even if ready is true. Resolve one deferred designID or all. Simplify and performance accept every to keep one in N shared components per array plus the seed, after the minimumSizeMM cutoff. Performance reports largest meshes and estimates the effect of minimumSizeMM on visible bodies (longest bounding-box side). Simplify isolates those retained bodies. fullDetail exits isolation. Array stages shared components for grid bodies in the root, up to 10,000 positions including seed. Set columns, rows, columnMM and rowMM in world XY. Supply centerMM for a single ring of columns around Z. Preview shared parameter formulas (omit designID), targeted formulas or configurations. Drill uses stack with root body IDs, pointMM on the drill line, axis toward tool and diameterMM. Checks saved requirements and optional root minimumMM. Rank alternatives by passing checks then least assembled root volume. Optimize evaluates a grid of axes (parameter, optional designID, formulas) up to 64 combinations. Objectives volume (default), fewestChanges (root bodies), or mass (requires complete saved densities). Review ranking and selected changes before applying. Preview, rank, restore and rollback only stage proposals. Review the graph and optional images, then apply by proposalID before any member changes. Cancel discards a proposal. Checkpoint writes a new absolute .maccadproject directory. Issue writes a new checkpoint and a Workshop folder with revision-indexed parts lists and saved assembly PDF and shop PDF/DXF drawings. History scans immediate checkpoints in an absolute folder for designID, including consumers in closed projects. Adopt stages one designID from a checkpoint path with current dependencies. Restore compares a complete checkpoint. See delta for affected sheets and parts-list differences. Material takes proposalID, designID and body for verified added, removed and retained material in a changed member. Set images true for a comparison sheet. Save separately after applying.",
                 options, requiring: ["action", "revision"])
        ]
    }

    func openProject(_ args: Arguments) async throws -> Object {
        let path = try args.path(extensions: ["maccadproject"])
        let mode: String = try args.optional("mode") ?? "all"
        let chosen: [CADID] = try args.optional("designIDs") ?? []
        guard (!args.has("designIDs") || mode == "lightweight"), Set(chosen).count == chosen.count else {
            throw MCPFailure("Supply distinct source designIDs with lightweight mode.")
        }
        if mode == "catalog" { return ["project": try json(await ProjectArchive.catalog(path))] }
        guard ["all","lightweight"].contains(mode) else { throw MCPFailure("Choose all, lightweight or catalog.") }
        let (index, root) = try await ProjectArchive.open(path, in: application, lightweight: mode == "lightweight", resolving: Set(chosen))
        if mode == "lightweight" {
            let selected = Set(chosen + [index.rootID])
            let windows = application.mcpWindows.filter { selected.contains($0.sceneDocument.part.package.manifest.documentId) }
            return ["project": try json(index), "document": root.automationID,
                    "deferred": index.members.filter { !selected.contains($0.designID) }.map { $0.designID.description },
                    "members": try graphRows(windows.map(EngineeringProject.Member.init))]
        }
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
                    "whereUsed": consumers.map(\.description), "allConsumers": node.downstream(in: nodes).map { $0.id.description }, "dependencies": edges, "occurrences": occurrences,
                    "dimensions": try json(manifest.dimensionLinks), "parameters": try json(manifest.parameters ?? []),
                    "configurations": try json(manifest.configurations), "hasChecks": manifest.designRequirements != nil,
                    "drawingCount": manifest.shopDrawings.count + (manifest.assemblyDrawing == nil ? 0 : 1)]
        }
    }

    struct ProjectVariant: Decodable {
        let name: String
        let changes: [EngineeringProject.Edit]
    }

    struct ProjectAxis: Codable {
        let designID: CADID?
        let parameter: String
        let formulas: [ParameterFormula]
    }

    static func expandGrid(_ axes: [ProjectAxis]) throws -> [ProjectVariant] {
        guard (1...6).contains(axes.count) else { throw MCPFailure("Choose one to six parameter axes.") }
        var grid = [ProjectVariant(name: "", changes: [])]
        for (i, axis) in axes.enumerated() {
            guard !axis.parameter.isEmpty, (1...12).contains(axis.formulas.count), axis.formulas.count * grid.count <= 64 else {
                throw MCPFailure("Use 1–12 formulas per axis with up to 64 combinations.")
            }
            guard !axes.prefix(i).contains(where: {
                $0.parameter == axis.parameter && ($0.designID == nil || axis.designID == nil || $0.designID == axis.designID)
            }) else { throw MCPFailure("Set each target parameter on just one axis.") }
            grid = grid.flatMap { prefix in
                axis.formulas.map { formula in
                    let name = [prefix.name, "\(axis.parameter) = \(formula.text)"].filter { !$0.isEmpty }.joined(separator: " · ")
                    return ProjectVariant(name: name, changes: prefix.changes + [
                        .init(designID: axis.designID, parameter: axis.parameter, formula: formula)])
                }
            }
        }
        return grid
    }

    func rankProject(_ variants: [ProjectVariant], nodes: [EngineeringProject.Member], minimum: Double?,
                     objective: String = "volume") async throws
        -> (rows: [Object], best: ProjectVariant?) {
        guard ["volume", "fewestChanges", "mass"].contains(objective) else { throw MCPFailure("Unknown project objective.") }
        var scores = [(Double, Int, Object)]()
        for (index, variant) in variants.enumerated() {
            try Task.checkCancellation()
            do {
                let plan = try await application.engineeringProject.preview(nodes, in: application, changes: variant.changes, minimumMM: minimum)
                let changed = plan.impacts.last?.comparison.report.changes.count ?? 0
                var issues = plan.issues
                var score = objective == "fewestChanges" ? Double(changed) : plan.volume
                if objective == "mass", let root = nodes.last {
                    var result = root.original
                    if let candidate = plan.updates[root.id] { result = try root.window.sceneDocument.projectHistory.projectResult(candidate) }
                    let bom = PartsList.build(from: result)
                    if let mass = bom.totalMassKg, bom.isComplete { score = mass }
                    else { issues.append("Assign a density to every root body to optimize mass.") }
                }
                if plan.updates.isEmpty { issues.append("No change from the current project.") }
                let ready = plan.ready && issues.isEmpty && score.isFinite
                var row: Object = ["name": variant.name, "index": index, "ready": ready, "volumeMM3": plan.volume,
                                   "issues": issues, "changedDesigns": plan.updates.count, "changedRootBodies": changed,
                                   "reviewSheetCount": plan.impacts.reduce(0) { $0 + $1.delta.reviewSheets.count }]
                if ready { row["score"] = score }
                scores.append((ready ? score : .infinity, index, row))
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
        case "checkpoint", "issue": allowed.formUnion(["branch", "path"])
        case "regress": allowed.formUnion(["changes","refinements","minimumMM","images"])
        case "array": allowed.formUnion(["grid","minimumMM","images"])
        case "preview", "drill", "rank", "optimize", "rollback", "restore":
            allowed.formUnion(["images", "minimumMM"])
            if action == "drill" { allowed.insert("stack") }
            if action == "optimize" { allowed.formUnion(["axes","objective"]) }
            if action == "rank" { allowed.insert("alternatives") }
            if action == "preview" { allowed.insert("changes") }
            if action == "restore" { allowed.insert("path") }
        case "material": allowed.formUnion(["proposalID", "designID", "body", "images"])
        case "history": allowed.formUnion(["designID", "folder"])
        case "adopt": allowed.formUnion(["designID", "path", "images", "minimumMM"])
        case "resolve": allowed.insert("designID")
        case "performance", "simplify": allowed.formUnion(["minimumSizeMM","every"])
        case "inspect", "fullDetail": break
        default: throw MCPFailure("Unknown project action.")
        }
        try args.requireKeys(allowed, "Remove unrelated project arguments.")
        if action == "material" {
            let (doc, source) = try service.proposed(args.required("proposalID"), root: doc, design: args.required("designID"), in: application)
            let (report, frames) = try await materialReport(args.required("body"), in: doc, before: doc.part, source: source,
                                                            image: args.optional("images") ?? false)
            pngs += frames
            return report
        }
        if action == "history" {
            let folder: String = try args.required("folder")
            guard folder.hasPrefix("/"), !folder.contains("\0") else { throw MCPFailure("Choose an absolute local folder.") }
            let design: CADID = try args.required("designID")
            let found = try await ProjectArchive.history(in: URL(fileURLWithPath: folder), containing: design)
            return ["history": try json(found.rows), "invalid": found.invalid]
        }
        if action == "resolve" {
            guard let archive = service.archives[doc.projectHistory.sessionId],
                  archive.index.rootID == doc.part.package.manifest.documentId else {
                throw MCPFailure("Open a project checkpoint first.")
            }
            let design: CADID? = try args.optional("designID")
            let ids = design.map { [$0] } ?? archive.missing(in: application).map(\.designID)
            let opened = try await archive.load(Set(ids), in: application)
            return ["resolved": try graphRows(opened.map(EngineeringProject.Member.init)),
                    "deferred": archive.missing(in: application).map { $0.designID.description }]
        }
        if ["performance", "simplify", "fullDetail"].contains(action) {
            let size: Double? = try args.optional("minimumSizeMM")
            if action == "fullDetail" { doc.exitBodyIsolation() }
            let display = try ProjectDisplay(doc.part, minimumSizeMM: size ?? 0, every: args.optional("every") ?? 1)
            if action == "simplify" {
                guard size != nil else { throw MCPFailure("Specify minimumSizeMM.") }
                try display.simplify(doc)
            }
            return ["display": try json(display), "isolated": doc.showsBodyIsolation]
        }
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
        if action == "issue" {
            let path = try args.path(extensions: ["maccadproject"])
            let issue = try await ProjectArchive.issue(nodes, to: path, branch: args.optional("branch") ?? "main", in: application)
            return ["path": path.path, "issue": try json(issue)]
        }
        if action == "checkpoint" {
            let path = try args.path(extensions: ["maccadproject"])
            let archive = try await ProjectArchive.write(nodes, to: path, branch: args.optional("branch") ?? "main", in: application)
            return ["path": path.path, "project": try json(archive)]
        }
        let minimum: Double? = try args.optional("minimumMM")
        let images: Bool = try args.optional("images") ?? false
        var changes: [EngineeringProject.Edit] = try args.optional("changes") ?? []
        var response = Object(), restoring: [CADID: PartPackage]?
        if action == "regress" {
            guard changes.count == 1 else { throw MCPFailure("Supply one target change.") }
            let search = try await service.regress(nodes, in: application, change: changes[0], minimumMM: minimum,
                                                   refinements: args.optional("refinements") ?? 4)
            response["regression"] = try json(search)
            response["targetPassed"] = search.targetPassed
            guard let edit = search.selected else { response["ready"] = false; return response }
            changes = [edit]
            response["changes"] = try json(changes)
        }
        if action == "restore" {
            let (archive, parts) = try await ProjectArchive.read(args.path(extensions: ["maccadproject"]))
            guard archive.rootID == doc.part.package.manifest.documentId else { throw MCPFailure("Select a checkpoint of this assembly.") }
            response["project"] = try json(archive)
            restoring = parts
        }
        if action == "rollback" { restoring = try service.prior(nodes) }
        if action == "rank" || action == "optimize" {
            let variants: [ProjectVariant] = try action == "rank" ? args.required("alternatives") : Self.expandGrid(args.required("axes"))
            let objective: String = try args.optional("objective") ?? "volume"
            response["objective"] = objective
            let ranking = try await rankProject(variants, nodes: nodes, minimum: minimum, objective: objective)
            response["ranking"] = ranking.rows
            guard let winner = ranking.best else { response["ready"] = false; return response }
            changes = winner.changes
            response["selected"] = winner.name
            response["changes"] = try json(winner.changes)
        }
        var adopting = [CADID: PartPackage]()
        if action == "adopt" {
            adopting = try await ProjectArchive.adopting(args.required("designID"), from: args.path(extensions: ["maccadproject"]), into: nodes)
        }
        var drilling = action == "drill" ? try await stackPackages(args.sub("stack"), in: doc) : [:]
        if action == "array" {
            let grid: ComponentArray = try args.required("grid")
            drilling[doc.part.package.manifest.documentId] = try grid.package(in: doc.part)
        }
        let plan = try await service.preview(nodes, in: application, changes: changes, restoring: restoring, adopting: adopting, drilling: drilling,
                                             minimumMM: minimum, images: images)
        var impacts = [Object]()
        for member in plan.impacts {
            let first = pngs.count
            if images && !member.comparison.frames.isEmpty { pngs += try await member.comparison.pngs() }
            impacts.append(["designID": member.id.description, "name": member.name,
                            "changed": plan.updates[member.id] != nil, "comparison": try json(member.comparison.report),
                            "checks": member.checks, "delta": try json(member.delta), "drawingCount": member.drawingCount, "images": Array(first..<pngs.count)])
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
