import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static var assemblyLinkTools: [Tool] {
        let xyz: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
        let peer = modelingObject(["document": string, "revision": integer], requiring: ["document", "revision"])
        return [
            tool("list_assembly_links", "Inspect accepted placements, source revisions, open source handles and upstream document IDs. Never opens files.", readOnly: true),
            tool("edit_assembly_link", "Preview a linked assembly. insert needs an open source and unique name. refresh needs the original open source and updates all its occurrences unless featureID is supplied. replace needs featureID and a compatible source. detach needs featureID only and retains accepted solids. Use plan_status, review_changes, apply_plan or cancel_plan. Keep source open until Apply. Check impacts and clearance before applying.",
                 ["action": choice(["insert", "refresh", "replace", "detach"]), "source": peer, "revision": integer,
                  "featureID": string, "name": string, "translationMM": xyz, "rotationDegrees": xyz, "minimumMM": number],
                 requiring: ["action", "revision"]),
            tool("export_assembly_project", "Write a ZIP of the accepted native assembly and every linked open design, recursively. All source revisions must match. Use an absolute .zip path.",
                 ["path": string, "overwrite": boolean, "revision": integer], requiring: ["path", "revision"])
        ]
    }

    func assemblyLinkList(_ manifest: PartManifest) -> Object {
        let rows: [Object] = manifest.linkedAssemblies.compactMap { feature in
            guard let link = feature.assemblySource else { return nil }
            let peers = application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == link.documentID }
            let component = manifest.components.first { $0.id == feature.componentID }
            var row: Object = ["featureID": feature.id.description, "name": component?.name ?? feature.name,
                               "componentID": feature.componentID?.description ?? "", "sourceID": link.documentID.description,
                               "sourceRevision": link.revision, "sourceBodies": link.bodyIDs.map(\.description),
                               "bodies": feature.outputs.map { $0.bodyId.description }, "upstream": link.upstream.map(\.description),
                               "translationMM": vector(component?.placement?.translation ?? .zero),
                               "rotationDegrees": vector((component?.placement?.rotation ?? .zero) * (180 / Double.pi))]
            if peers.count == 1, let peer = peers.first {
                let revision = peer.sceneDocument.part.package.manifest.revision
                row["source"] = ["document": peer.automationID, "revision": revision] as Object
                row["status"] = revision == link.revision ? "current" : "changed"
            } else {
                row["status"] = peers.isEmpty ? "closed" : "ambiguous"
            }
            return row
        }
        return ["revision": manifest.revision, "items": rows, "upstream": manifest.upstreamDocuments.map(\.description)]
    }

    func editAssemblyLink(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let action: String = try args.required("action")
        let id: CADID? = try args.optional("featureID")
        let gap: Double = try args.optional("minimumMM") ?? 0
        guard gap.isFinite, gap >= 0 else { throw MCPFailure("Enter a nonnegative clearance in millimeters.") }
        let revision = doc.part.package.manifest.revision
        let edit: AssemblyLinkEdit
        let source: PartEvaluation?
        var validate: (@MainActor () throws -> Void)?
        if action != "insert", ["name","translationMM","rotationDegrees"].contains(where: { args.values[$0] != nil }) {
            throw MCPFailure("Set the placement on insert or use Place Component afterwards.")
        }
        if action == "detach" {
            guard let id, args.values["source"] == nil else { throw MCPFailure("Detach accepts a linked feature ID without a source.") }
            edit = .detach(feature: id)
            source = nil
        } else {
            let peer = try Arguments(values: args.object("source"))
            let handle: String = try peer.required("document")
            guard let window = application.mcpWindows.first(where: { $0.automationID == handle }) else {
                throw MCPFailure("Open the source and specify its current document handle.")
            }
            try requireRevision(peer, in: window.sceneDocument)
            let snapshot = window.sceneDocument.part
            source = snapshot
            validate = { [weak application, weak window] in
                guard let window, let application, application.mcpWindows.contains(where: { $0 === window }),
                      window.sceneDocument.part.evaluationID == snapshot.evaluationID,
                      window.sceneDocument.part.package.manifest.revision == snapshot.package.manifest.revision else {
                    throw MCPFailure("The source changed or closed. Preview the assembly again.")
                }
            }
            switch action {
            case "insert":
                guard id == nil else { throw MCPFailure("An insertion creates a new linked feature.") }
                let xyz: SIMD3<Double> = try args.optional("translationMM") ?? .zero
                let angles: SIMD3<Double> = try args.optional("rotationDegrees") ?? .zero
                edit = .insert(name: try args.required("name"), placement: .init(translation: xyz, rotation: angles * (.pi / 180)))
            case "refresh": edit = .refresh(feature: id)
            case "replace":
                guard let id else { throw MCPFailure("Choose the occurrence to replace.") }
                edit = .replace(feature: id)
            default: throw MCPFailure("Choose insert, refresh, replace or detach.")
            }
        }

        let geometry = doc.geometry
        try doc.beginModelingReview(label: "\(action.capitalized) Linked Assembly", commands: [], revision: revision, sourceCheck: validate) { history, progress in
            let before = history.current.package
            let package = try await before.updatingAssembly(edit, source: source, using: geometry)
            guard package.manifest != before.manifest else { throw MCPFailure("The accepted source is already current.") }
            let previous = Dictionary(uniqueKeysWithValues: before.manifest.features.map { ($0.id,$0) })
            let changed = package.manifest.features.filter { previous[$0.id] != $0 }
            let candidate = try await history.prepare(package)
            try history.acceptModelingPlanStep(candidate)
            let after = history.current
            guard after.rebuildIssues.isEmpty else { throw MCPFailure("Resolve assembly references before applying this change.") }
            var impacted = Set(changed.map(\.id))
            var ids = Set(changed.flatMap { $0.outputs.map(\.bodyId) })
            for feature in package.manifest.features where feature.inputs.contains(where: { $0.producer.map(impacted.contains) == true }) {
                impacted.insert(feature.id)
                ids.formUnion(feature.outputs.map(\.bodyId))
            }
            let checked = ids.intersection(after.active.keys)
            let report = try await AssemblyInterference.check(bodies: after.assembledBodies, moving: checked,
                                                              minimumClearance: gap, using: geometry)
            progress(1)
            return [["action": action, "featureIDs": changed.map { $0.id.description },
                     "affectedFeatures": impacted.sorted().map(\.description), "affectedBodies": ids.sorted().map(\.description),
                     "shopSheets": package.manifest.shopDrawings.filter { ids.contains($0.bodyID) }.map { $0.bodyID.description },
                     "reviewAssemblyDrawing": package.manifest.assemblyDrawing != nil,
                     "reviewManufacturing": checked.sorted().map(\.description), "minimumMM": gap,
                     "clearanceComplete": report.issues.isEmpty, "clearancePassed": !report.hasViolation && report.issues.isEmpty,
                     "overlaps": report.overlaps.map { ["a": $0.firstBodyID.description, "b": $0.secondBodyID.description, "volumeMM3": $0.volume] as Object },
                     "shortfalls": report.shortfalls.map { ["a": $0.firstBodyID.description, "b": $0.secondBodyID.description, "gapMM": $0.distance] as Object }]]
        }
        return planStatus(in: doc, compact: true)
    }

    func exportAssemblyProject(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let path = try args.path(extensions: ["zip"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        let root = doc.part.package
        var projects = [root], visited = Set([root.manifest.documentId])
        var cursor = 0
        while cursor < projects.count {
            let manifest = projects[cursor].manifest
            cursor += 1
            var references = manifest.features.compactMap(\.assemblySource).map { ($0.documentID, $0.revision) }
            references += manifest.dimensionLinks.map { ($0.sourceDocumentID, $0.sourceRevision) }
            for (id, revision) in references {
                let peers = application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == id }
                guard peers.count == 1, let peer = peers.first?.sceneDocument, !peer.editing, !peer.saving,
                      peer.part.package.manifest.revision == revision else {
                    throw MCPFailure("Open exactly one current copy of \(id) at revision \(revision) or refresh its links before packaging.")
                }
                if visited.insert(id).inserted { projects.append(peer.part.package) }
            }
        }
        let names = projects.enumerated().map { $0.offset == 0 ? "Assembly.maccad" : "Sources/\($0.element.manifest.documentId).maccad" }
        try await Self.writeProject(projects, names: names, to: path, overwrite: overwrite)
        return ["path": path.path, "documents": names, "revision": root.manifest.revision]
    }

    private nonisolated static func writeProject(_ projects: [PartPackage], names: [String], to url: URL, overwrite: Bool) async throws {
        var files = [String](), buffers = [Data]()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for (name, project) in zip(names, projects) {
            try Task.checkCancellation()
            var manifest = project.manifest
            manifest.payloads.removeAll { $0.purpose == .derivedBRep }
            try manifest.validate()
            let data = try encoder.encode(manifest)
            guard data.count <= PartManifest.maximumManifestBytes else { throw MCPFailure("The manifest exceeds 32 MiB.") }
            files.append(name + "/manifest.json")
            buffers.append(data)
            for payload in manifest.payloads {
                guard let bytes = project.geometry[payload.path], PayloadRecord(path: payload.path, bytes: bytes) == payload else {
                    throw MCPFailure("A required solid is missing or damaged.")
                }
                files.append(name + "/" + payload.path)
                buffers.append(bytes)
            }
        }
        let snapshots = buffers
        try await StudioArchive.write(to: url, replacingExisting: overwrite, files: files,
                                      validate: { try Task.checkCancellation() }, data: { snapshots[$0] })
    }
}
