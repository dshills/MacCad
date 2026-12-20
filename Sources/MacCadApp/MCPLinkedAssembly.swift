import Foundation
import simd
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static let peerSourceSchema = modelingObject(["document": string, "revision": integer], requiring: ["document", "revision"])

    static var assemblyLinkTools: [Tool] {
        [
            tool("list_assembly_links", "Inspect accepted placements, source revisions, open source handles and upstream document IDs. Never opens files.", readOnly: true),
            tool("edit_assembly_link", "Preview a linked assembly. insert needs an open source and unique name. refresh needs the original open source and updates all its occurrences unless featureID is supplied. refreshParents runs on the source with no featureID or source argument and starts a separate review in each changed open parent. Inspect and apply each returned plan independently. replace needs featureID and a compatible source. repairCandidates with featureID and source lists accepted bodies or, with bodyID, replacement candidates ranked by geometry and name. Inspect suggestedSourceBodyID, dependencies, retireCount and addedCount. Preview repair with distinct mapping [{localBodyID,sourceBodyID}] for all retained solids including surviving identities. Name unused local IDs in retire if the source shrank. Extra incoming solids get new IDs. Direct references recover by identity or unique exact geometry. Set autoMatch:true on repair to fill omitted mapping rows and propose reciprocal normalized topology matches for resized shapes. repairCandidates lists suggestedOrdinal, confidence and reason per support where available. Explicit choices take precedence. Check proposedReferences in preview before applying. For overrides use repairCandidates with sourceBodyID and topology (face, edge or vertex) then repair with supports [{featureID,input,face}] or substitute edge or vertex for face per input kind. detach needs featureID only and retains accepted solids. Use plan_status, review_changes, apply_plan or cancel_plan. Keep source open until Apply. Check impacts and clearance before applying. beginContext on the parent needs featureID and source. On the source, inspectContext until ready, edit normally with read-only neighbors, showContext with visible and optional focus, closeContext to restore the camera, then refreshParents. inspectContext with bodyID lists neighbor ordinals. Preview projectContext with bodyID, face or edge, plane and optional offsetMM, or extrudeToContext with bodyID, face, sketchID and optional clearanceMM. Capture source-local geometry without a reverse dependency. inspectContext lists references. Use refreshContext with the source featureID to preview remeasurement against the current parent.",
                 ["action": choice(["insert", "refresh", "refreshParents", "replace", "repairCandidates", "repair", "detach", "beginContext", "inspectContext", "showContext", "closeContext", "projectContext", "extrudeToContext", "refreshContext"]),
                  "autoMatch": boolean, "sourceBodyID": string, "topology": choice(["face", "edge", "vertex"]), "retire": array(string, min: 1, unique: true),
                  "supports": array(modelingObject(["featureID": string, "input": integer, "face": integer, "edge": integer, "vertex": integer], requiring: ["featureID", "input"]), min: 1),
                  "mapping": array(modelingObject(["localBodyID": string, "sourceBodyID": string], requiring: ["localBodyID", "sourceBodyID"]), min: 1),
                  "offset": integer, "limit": integer,
                  "visible": boolean, "focus": boolean, "bodyID": string, "face": integer, "edge": integer, "plane": choice(DatumPlane.self),
                  "offsetMM": number, "clearanceMM": number, "sketchID": string, "source": peerSourceSchema, "revision": integer,
                  "featureID": string, "name": string, "translationMM": xyz, "rotationDegrees": xyz, "minimumMM": number], requiring: ["action", "revision"]),
            tool("export_assembly_project", "Write a ZIP of the accepted native assembly and every linked open design, recursively. All source revisions must match. Use an absolute .zip path.",
                 ["path": string, "overwrite": boolean, "revision": integer], requiring: ["path", "revision"])
        ]
    }

    func openPeerSource(_ args: Arguments, missing: String, changed: String) throws -> (DocumentWindow, @MainActor () throws -> Void) {
        let peer = try args.sub("source"), window = try openWindow(for: peer.required("document"), message: missing)
        try requireRevision(peer, in: window.sceneDocument)
        let snapshot = window.sceneDocument.part
        return (window, { [weak application, weak window] in
            guard let application, let window, application.mcpWindows.contains(where: { $0 === window }),
                  window.sceneDocument.part.evaluationID == snapshot.evaluationID,
                  window.sceneDocument.part.package.manifest.revision == snapshot.package.manifest.revision else { throw MCPFailure(changed) }
        })
    }

    func assemblyLinkList(_ manifest: PartManifest) -> Object {
        let rows: [Object] = manifest.linkedAssemblies.compactMap { feature in
            guard let link = feature.assemblySource else { return nil }
            let peers = application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == link.documentID }
            let component = manifest.components.first { $0.id == feature.componentID }, single = peers.count == 1 ? peers.first : nil
            return Self.compact([
                "featureID": feature.id.description, "name": component?.name ?? feature.name,
                "componentID": feature.componentID?.description ?? "", "sourceID": link.documentID.description,
                "sourceRevision": link.revision, "sourceBodies": link.bodyIDs.map(\.description),
                "bodies": feature.outputs.map(\.bodyId.description), "upstream": link.upstream.map(\.description),
                "translationMM": vector(component?.placement?.translation ?? .zero),
                "rotationDegrees": vector((component?.placement?.rotation ?? .zero) * (180 / .pi)),
                "source": single.map { ["document": $0.automationID, "revision": $0.sceneDocument.part.package.manifest.revision] as Object },
                "status": single.map { $0.sceneDocument.part.package.manifest.revision == link.revision ? "current" : "changed" } ?? (peers.isEmpty ? "closed" : "ambiguous")
            ])
        }
        let parents: [Object] = assemblyParents(of: manifest).map { parent in
            let model = parent.sceneDocument.part.package.manifest
            let refs = model.features.compactMap(\.assemblySource).filter { $0.documentID == manifest.documentId }
            return ["document": parent.automationID, "revision": model.revision, "occurrences": refs.count, "changed": refs.contains { $0.revision != manifest.revision }]
        }
        return ["revision": manifest.revision, "items": rows, "upstream": manifest.upstreamDocuments.map(\.description), "parents": parents]
    }

    func assemblyParents(of model: PartManifest, changedOnly: Bool = false) -> [DocumentWindow] {
        application.mcpWindows.filter {
            $0.sceneDocument.part.package.manifest.features.contains {
                guard let ref = $0.assemblySource, ref.documentID == model.documentId else { return false }
                return !changedOnly || ref.revision != model.revision
            }
        }
    }

    private func previewParents(of source: SceneDocument, gap: Double) throws -> Object {
        let model = source.part.package.manifest
        guard let window = application.mcpWindows.first(where: { $0.sceneDocument === source }) else {
            throw MCPFailure("Open the linked source before refreshing its parents.")
        }
        let ref: Object = ["document": window.automationID, "revision": model.revision]
        var started: [(SceneDocument, UUID)] = [], plans: [Object] = []
        do {
            for parent in assemblyParents(of: model, changedOnly: true) {
                let doc = parent.sceneDocument
                var plan = try editAssemblyLink(.init(values: ["action": "refresh", "source": ref, "minimumMM": gap, "revision": doc.part.package.manifest.revision]), in: doc)
                if let id = doc.modelingPlan?.id { started.append((doc, id)) }
                plan["document"] = parent.automationID; plans.append(plan)
            }
        } catch {
            for (doc, id) in started { try? doc.cancelModelingPlan(id: id) }; throw error
        }
        return ["revision": model.revision, "plans": plans]
    }

    func editAssemblyLink(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let action: String = try args.required("action"), id: CADID? = try args.optional("featureID"), gap: Double = try args.optional("minimumMM") ?? 0
        guard gap.isFinite, gap >= 0 else { throw MCPFailure("Enter a nonnegative clearance in millimeters.") }
        if action != "insert", args.hasAny(["name", "translationMM", "rotationDegrees"]) {
            throw MCPFailure("Set the placement on insert or use Place Component afterwards.")
        }
        if (args.hasAny(["mapping", "supports", "retire", "autoMatch"]) && action != "repair") || (args.hasAny(["offset", "limit", "sourceBodyID"]) && action != "repairCandidates") {
            throw MCPFailure("Use mapping with repair and pagination with repairCandidates.")
        }
        if args.has("topology") && (action != "repairCandidates" || !args.has("sourceBodyID")) {
            throw MCPFailure("Select a source solid to list its topology.")
        }
        if action.hasSuffix("Context") { return try editContext(action, args, in: doc) }
        if action == "refreshParents" {
            guard id == nil, !args.has("source") else { throw MCPFailure("Run refreshParents on the open source without a feature ID or a second source.") }
            return try previewParents(of: doc, gap: gap)
        }
        var faceEdits: [InterfaceRepair.SupportEdit] = []
        var proposed: [Object] = []
        let edit: AssemblyLinkEdit, source: PartEvaluation?, validate: (@MainActor () throws -> Void)?
        if action == "detach" {
            guard let id, !args.has("source") else { throw MCPFailure("Detach accepts a linked feature ID without a source.") }
            (edit, source, validate) = (.detach(feature: id), nil, nil)
        } else {
            let (window, check) = try openPeerSource(args, missing: "Open the source and specify its current document handle.",
                                                     changed: "The source changed or closed. Preview the assembly again.")
            (source, validate) = (window.sceneDocument.part, check)
            switch action {
            case "insert":
                guard id == nil else { throw MCPFailure("An insertion creates a new linked feature.") }
                let angles: SIMD3<Double> = try args.optional("rotationDegrees") ?? .zero
                edit = .insert(name: try args.required("name"), placement: .init(translation: try args.optional("translationMM") ?? .zero, rotation: angles * (.pi / 180)))
            case "refresh": edit = .refresh(feature: id)
            case "repairCandidates", "repair":
                guard let id, let source else { throw MCPFailure("Choose a linked occurrence and its proposed source.") }
                let review = try InterfaceRepair(parent: doc.part, featureID: id, source: source)
                if action == "repairCandidates" { return try repairCandidates(review, args) }
                let auto: Bool = try args.optional("autoMatch") ?? false
                let supplied = auto && !args.has("mapping") ? [] : try args.array("mapping")
                guard !args.has("bodyID"), let pairs = supplied as? [Object] else {
                    throw MCPFailure("Provide the full mapping for this occurrence.")
                }
                var mapping: [CADID: CADID] = [:]
                for pair in pairs {
                    let row = Arguments(values: pair)
                    let local: CADID = try row.required("localBodyID"), incoming: CADID = try row.required("sourceBodyID")
                    guard mapping.updateValue(incoming, forKey: local) == nil else { throw MCPFailure("A local body appears twice.") }
                }
                let retired: [CADID] = try args.optional("retire") ?? []
                guard Set(retired).count == retired.count else { throw MCPFailure("Only retire each unused solid once.") }
                if auto {
                    let reserved = Set(mapping.values)
                    for (local, incoming) in review.preserved.merging(review.suggestions, uniquingKeysWith: { kept, _ in kept })
                        where mapping[local] == nil && !reserved.contains(incoming) && !retired.contains(local) {
                        mapping[local] = incoming
                    }
                }
                try review.validate(mapping, retiring: Set(retired))
                var seen = Set<InterfaceRepair.Support>()
                if args.has("supports") {
                    for item in try args.array("supports") {
                        guard let object = item as? Object else { throw MCPFailure("Choose a support input.") }
                        let row = Arguments(values: object)
                        let owner: CADID = try row.required("featureID"), index: Int = try row.required("input")
                        guard let support = review.supports.first(where: { $0.owner == owner && $0.input == index }),
                              seen.insert(support).inserted, let body = mapping[support.local].flatMap({ review.sourceBodies[$0] }) else {
                            throw MCPFailure("Choose a distinct topology input on this occurrence.")
                        }
                        let key = support.kind.rawValue
                        try row.requireKeys(["featureID", "input", key], "Select a \(key) for this input.")
                        faceEdits.append(.init(support: support, source: body, ordinal: try row.required(key) as UInt32))
                    }
                }
                let fits = auto ? review.proposals(mapping: mapping) : [:]
                for support in review.supports where !seen.contains(support) {
                    if let fit = fits[support], fit.confidence < 1, let incoming = mapping[support.local].flatMap({ review.sourceBodies[$0] }) {
                        proposed.append(["featureID": support.owner.description, "input": support.input,
                                         "sourceBodyID": incoming.id.description, "kind": support.kind.rawValue,
                                         "ordinal": Int(fit.ordinal), "confidence": fit.confidence, "reason": fit.reason])
                        faceEdits.append(.init(support: support, source: incoming, ordinal: fit.ordinal))
                        continue
                    }
                    guard let original = review.acceptedBodies[support.local] else { throw MCPFailure("Missing accepted solid.") }
                    faceEdits.append(.init(support: support, source: original, ordinal: nil))
                }
                edit = .replace(feature: id, sourceByLocal: mapping, retiring: Set(retired))
            case "replace": guard let id else { throw MCPFailure("Choose the occurrence to replace.") }; edit = .replace(feature: id)
            default: throw MCPFailure("Choose insert, refresh, replace or detach.")
            }
        }
        let geometry = doc.geometry, supportEdits = faceEdits, suggested = proposed
        try doc.beginModelingReview(label: "\(action.capitalized) Linked Assembly", commands: [],
                                    revision: doc.part.package.manifest.revision, sourceCheck: validate) { history, progress in
            let prior = history.current, before = prior.package
            var package = try await before.updatingAssembly(edit, source: source, using: geometry)
            if !supportEdits.isEmpty, let id {
                package = try await InterfaceRepair.repairingSupports(supportEdits, on: id, in: package, using: geometry)
            }
            guard package.manifest != before.manifest else { throw MCPFailure("The accepted source is already current.") }
            let previous = Dictionary(uniqueKeysWithValues: before.manifest.features.map { ($0.id, $0) })
            let changed = package.manifest.features.filter { previous[$0.id] != $0 }
            let candidate = try await history.prepare(package); try history.acceptModelingPlanStep(candidate)
            let after = history.current
            guard after.rebuildIssues.isEmpty else { throw MCPFailure("Resolve assembly references before applying this change.") }
            var impacted = Set(changed.map(\.id)), ids = Set<CADID>()
            // Reused, identically placed solids need no new machining or clearance review. Include dependents moved by the joint solver.
            let oldRecords = Self.bodyRecords(in: prior)
            for record in package.manifest.bodies {
                guard let version = after.active[record.id] else { continue }
                if prior.active[record.id] != version || oldRecords[record.id] != record ||
                    prior.assembledBody(version)?.scene.solid !== after.assembledBody(version)?.scene.solid {
                    ids.insert(record.id); impacted.insert(version.featureId)
                }
            }
            for f in package.manifest.features where f.inputs.contains(where: { $0.producer.map(impacted.contains) == true }) { impacted.insert(f.id) }
            let report = try await AssemblyInterference.check(bodies: after.assembledBodies, moving: ids, minimumClearance: gap, using: geometry)
            progress(1)
            let sortedIDs = ids.sorted().map(\.description)
            let was = Set(before.manifest.bodies.map(\.id)), now = Set(package.manifest.bodies.map(\.id))
            let added = now.subtracting(was).sorted().map(\.description), retired = was.subtracting(now).sorted().map(\.description)
            return [[
                "addedBodies": added, "retiredBodies": retired, "checkedReferences": supportEdits.count, "proposedReferences": suggested,
                "action": action, "featureIDs": changed.map(\.id.description), "affectedFeatures": impacted.sorted().map(\.description),
                "affectedBodies": sortedIDs, "shopSheets": package.manifest.shopDrawings.filter { ids.contains($0.bodyID) }.map(\.bodyID.description),
                "reviewAssemblyDrawing": (!ids.isEmpty || !retired.isEmpty) && package.manifest.assemblyDrawing != nil, "reviewManufacturing": sortedIDs, "minimumMM": gap,
                "clearanceComplete": report.issues.isEmpty, "clearancePassed": !report.hasViolation && report.issues.isEmpty,
                "overlaps": report.overlaps.map { ["a": $0.firstBodyID.description, "b": $0.secondBodyID.description, "volumeMM3": $0.volume] as Object },
                "shortfalls": report.shortfalls.map { ["a": $0.firstBodyID.description, "b": $0.secondBodyID.description, "gapMM": $0.distance] as Object }
            ]]
        }
        return planStatus(in: doc, compact: true)
    }

    func exportAssemblyProject(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let path = try args.path(extensions: ["zip"]), root = doc.part.package
        var projects = [root], visited = Set([root.manifest.documentId]), cursor = 0
        while cursor < projects.count {
            let m = projects[cursor].manifest; cursor += 1
            let refs = m.features.compactMap(\.assemblySource).map { ($0.documentID, $0.revision) } + m.dimensionLinks.map { ($0.sourceDocumentID, $0.sourceRevision) }
            for (id, rev) in refs {
                let peers = application.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == id }
                guard peers.count == 1, let peer = peers.first?.sceneDocument, !peer.editing, !peer.saving,
                      peer.part.package.manifest.revision == rev else {
                    throw MCPFailure("Open exactly one current copy of \(id) at revision \(rev) or refresh its links before packaging.")
                }
                if visited.insert(id).inserted { projects.append(peer.part.package) }
            }
        }
        let names = projects.enumerated().map { $0.offset == 0 ? "Assembly.maccad" : "Sources/\($0.element.manifest.documentId).maccad" }
        try await Self.writeProject(projects, names: names, to: path, overwrite: args.overwrite())
        return ["path": path.path, "documents": names, "revision": root.manifest.revision]
    }

    private nonisolated static func writeProject(_ projects: [PartPackage], names: [String], to url: URL, overwrite: Bool) async throws {
        var files = [String](), buffers = [Data]()
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for (name, project) in zip(names, projects) {
            try Task.checkCancellation()
            var manifest = project.manifest; manifest.payloads.removeAll { $0.purpose == .derivedBRep }; try manifest.validate()
            let data = try encoder.encode(manifest)
            guard data.count <= PartManifest.maximumManifestBytes else { throw MCPFailure("The manifest exceeds 32 MiB.") }
            files.append(name + "/manifest.json"); buffers.append(data)
            for payload in manifest.payloads {
                guard let bytes = project.geometry[payload.path], PayloadRecord(path: payload.path, bytes: bytes) == payload else {
                    throw MCPFailure("A required solid is missing or damaged.")
                }
                files.append(name + "/" + payload.path); buffers.append(bytes)
            }
        }
        let snapshots = buffers
        try await StudioArchive.write(to: url, replacingExisting: overwrite, files: files, validate: { try Task.checkCancellation() }, data: { snapshots[$0] })
    }
}

extension MacCadMCP {
    func beginAssemblyContext(parent: SceneDocument, featureID: CADID, source: DocumentWindow) throws {
        let doc = source.sceneDocument, model = doc.part.package.manifest
        guard parent !== doc, parent.canReviewDesign, doc.canReviewDesign, parent.canDisplayAssemblyContext, doc.canDisplayAssemblyContext,
              parent.assemblyEditingContext == nil, doc.assemblyEditingContext == nil else {
            throw MCPFailure("Finish active edits and return both designs to Model before opening an assembly context.")
        }
        guard let owner = application.mcpWindows.first(where: { $0.sceneDocument === parent }),
              let feature = parent.part.package.manifest.linkedAssemblies.first(where: { $0.id == featureID }),
              let link = feature.assemblySource, link.documentID == model.documentId else {
            throw MCPFailure("Select a linked occurrence and its accepted source document.")
        }
        guard link.revision == model.revision else {
            throw MCPFailure("Refresh this occurrence to the open source revision first.")
        }
        let transform = try AssemblyEditingContext.placement(of: feature, in: parent.part).inverse
        let ids = Set(feature.outputs.map(\.bodyId))
        let neighbors = parent.visibleGeometry.filter { !ids.contains($0.id) }
        let context = AssemblyEditingContext(parent: owner, feature: feature, source: doc)
        doc.assemblyEditingContext = context
        doc.stopCameraTurn()
        var camera = parent.camera
        camera.rebase(by: transform)
        doc.camera = camera
        context.load(neighbors, by: transform, in: doc)
    }

    func previewContext(_ reference: ContextReference, body: CADID, in doc: SceneDocument,
                        context: AssemblyEditingContext, updating: Feature? = nil) throws -> Object {
        guard context === doc.assemblyEditingContext, context.task == nil, context.failure == nil,
              let neighbor = context.neighbors.first(where: { $0.id == body }) else {
            throw MCPFailure("Choose a loaded assembly neighbor.")
        }
        let geometry = doc.geometry
        let validate: @MainActor () throws -> Void = { [weak application, weak doc, weak context] in
            guard let doc, let context, doc.assemblyEditingContext === context, context.failure == nil,
                  let owner = context.parent, application?.mcpWindows.contains(where: { $0 === owner }) == true,
                  owner.sceneDocument.part.evaluationID == context.parentEvaluation else {
                throw MCPFailure("The parent changed. Reopen Edit in Context before using an assembly reference.")
            }
        }
        try validate()
        guard let parent = context.parent?.sceneDocument.part else { throw MCPFailure("The parent closed.") }
        let occurrence = context.featureID
        try doc.beginModelingReview(label: updating == nil ? "Use Assembly Reference" : "Refresh Assembly Reference", commands: [],
                                    revision: doc.part.package.manifest.revision, sourceCheck: validate) { history, progress in
            let feature = try await reference.anchoredFeature(using: neighbor, parent: parent, occurrence: occurrence,
                                                             in: history.current, geometry: geometry, updating: updating)
            var package = history.current.package
            if let updating {
                guard let index = package.manifest.features.firstIndex(of: updating) else { throw MCPFailure("Reference changed.") }
                package.manifest.features[index] = feature
            } else { package.manifest.features.append(feature) }
            let candidate = try await history.prepare(package, editing: feature.id)
            guard candidate.result.rebuildIssues.isEmpty else { throw MCPFailure("Cannot rebuild this assembly reference.") }
            try history.acceptModelingPlanStep(candidate)
            progress(1)
            return [["featureID": feature.id.description, "name": feature.name,
                     "neighbor": neighbor.id.description, "parentRevision": parent.package.manifest.revision, "refresh": "explicit"]]
        }
        return planStatus(in: doc, compact: true)
    }

    private func editContext(_ action: String, _ args: Arguments, in doc: SceneDocument) throws -> Object {
        if action == "beginContext" {
            let (source, _) = try openPeerSource(args, missing: "Open the accepted source first.", changed: "Source changed.")
            try beginAssemblyContext(parent: doc, featureID: args.required("featureID"), source: source)
            return ["revision": doc.part.package.manifest.revision, "source": ["document": source.automationID,
                    "revision": source.sceneDocument.part.package.manifest.revision] as Object, "status": "loading"]
        }
        let model = doc.part.package.manifest
        guard let context = doc.assemblyEditingContext else { throw MCPFailure("Begin an assembly context from a linked occurrence first.") }
        if action == "closeContext" {
            guard doc.canReviewDesign else { throw MCPFailure("Finish editing the source first.") }
            doc.finishAssemblyContext()
            return ["revision": model.revision, "status": "closed"]
        }
        guard let owner = context.parent, application.mcpWindows.contains(where: { $0 === owner }),
              context.parentEvaluation == owner.sceneDocument.part.evaluationID, context.sourceID == model.documentId else {
            throw MCPFailure("Assembly context changed. Use closeContext and start again.")
        }
        if let failure = context.failure { throw MCPFailure(failure) }
        if action == "refreshContext" {
            return try refreshContext(args.required("featureID"), in: doc, context: context)
        }
        if action == "projectContext" || action == "extrudeToContext" {
            let reference: ContextReference
            if action == "projectContext" {
                reference = try .project(plane: args.required("plane"), face: args.optional("face"),
                                         edge: args.optional("edge"), offset: args.optional("offsetMM") ?? 0)
            } else {
                reference = try .extrude(sketch: args.required("sketchID"), face: args.required("face"),
                                         clearance: args.optional("clearanceMM") ?? 0)
            }
            return try previewContext(reference, body: args.required("bodyID"), in: doc, context: context)
        }
        if action == "inspectContext", let id: CADID = try args.optional("bodyID") {
            guard let body = context.neighbors.first(where: { $0.id == id }) else { throw MCPFailure("Choose a loaded neighbor.") }
            let mesh = body.scene.mesh
            return ["revision": model.revision, "status": "ready", "bodyID": id.description,
                    "planarFaces": mesh.planarFaceKeys.filter { mesh.faceReferences[$0] != nil }.sorted().map(Int.init),
                    "projectableEdges": mesh.edges.filter { $0.isProjectable && mesh.edgeReferences[$0.key] != nil }.map { Int($0.key) }]
        }
        if action == "showContext" {
            context.visible = try args.required("visible")
            if try args.optional("focus") ?? false { doc.focusAssemblyContext() }
            doc.assemblyEditingContext = context
        } else if action != "inspectContext" { throw MCPFailure("Unknown assembly context action.") }
        let names = Dictionary(uniqueKeysWithValues: owner.sceneDocument.part.package.manifest.bodies.map { ($0.id, $0.name) })
        let neighbors: [Object] = context.neighbors.map {
            ["bodyID": $0.id.description, "name": names[$0.id] ?? "", "faces": $0.scene.mesh.faceReferences.count,
             "edges": $0.scene.mesh.edgeReferences.count]
        }
        let references: [Object] = context.references(in: doc).compactMap { item in
            guard let anchor = item.contextAnchor else { return nil }
            return ["featureID": item.id.description, "kind": anchor.kind.rawValue, "bodyID": anchor.neighbor.description,
                    "parentRevision": anchor.parentRevision]
        }
        return ["revision": model.revision, "name": context.name, "parent": owner.automationID,
                "references": references, "parentRevision": owner.sceneDocument.part.package.manifest.revision,
                "featureID": context.featureID.description, "status": context.task == nil ? "ready" : "loading",
                "visible": context.visible && doc.canDisplayAssemblyContext, "neighbors": neighbors]
    }
}

/// Neighbor ordinals are scoped to this parent evaluation. Freeze the measured
/// source-local geometry to keep the assembly dependency graph acyclic.
enum ContextReference {
    case project(plane: DatumPlane, face: UInt32?, edge: UInt32?, offset: Double)
    case extrude(sketch: CADID, face: UInt32, clearance: Double)

    func feature(using body: EvaluatedBody, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let mesh = body.scene.mesh, solid = body.scene.solid
        func parallelPlane(_ face: UInt32, normal: SIMD3<Double>) async throws -> (String, SIMD3<Double>) {
            guard let key = mesh.faceReferences[face], mesh.planarFaceKeys.contains(face) else {
                throw MCPFailure("Choose a persistent planar face on a neighbor.")
            }
            let support = try await geometry.plane(ofFace: key, on: solid, meshOrdinal: face)
            guard simd_length(simd_cross(normal, support.normal)) <= sin(SketchSolver.angularTolerance) else {
                throw MCPFailure("Choose a neighbor face parallel to the sketch.")
            }
            return (key, support.origin)
        }

        switch self {
        case let .project(plane, face, edge, offset):
            let frame = SketchFrame(plane)
            let edges: [UInt32]
            switch (face, edge) {
            case (let face?, nil):
                let (key, _) = try await parallelPlane(face, normal: frame.normal)
                edges = try await geometry.projectionBoundaryEdges(ofFace: key, on: solid)
            case (nil, let edge?): edges = [edge]
            default: throw MCPFailure("Choose exactly one face or edge from the context.")
            }
            guard !edges.isEmpty, Set(edges).count == edges.count, offset.isFinite else {
                throw MCPFailure("Choose an unambiguous boundary and a finite sketch offset.")
            }
            var draft = SketchDraft()
            for ordinal in edges {
                try Task.checkCancellation()
                guard let key = mesh.edgeReferences[ordinal] else { throw MCPFailure("This edge has no persistent reference.") }
                let edge = try await geometry.projectionGeometry(ofEdge: key, on: solid, meshOrdinal: ordinal)
                let curve = try SketchProjection.curve(edge, in: frame, coordinateSpace: draft.coordinateSpace)
                try SketchProjection.add(curve, id: CADID(), to: &draft, construction: false)
            }
            return Feature(.sketch(.init(frame: frame, draft: draft, planeOffset: offset)), inputs: [.datum(plane)],
                           name: "Context \(face != nil ? "Boundary" : "Edge")")
        case let .extrude(id, face, clearance):
            guard let frame = part.sketches[id]?.frame, let sketch = part.package.manifest.features.first(where: { $0.id == id }) else {
                throw MCPFailure("Choose a solved source sketch.")
            }
            let pose = part.package.manifest.componentPlacement(sketch.componentID).rigidPose
            let normal = pose.rotation.act(frame.normal)
            let (_, point) = try await parallelPlane(face, normal: normal)
            let travel = simd_dot(point - pose.point(frame.origin), normal)
            guard clearance.isFinite, clearance >= 0, abs(travel) - clearance >= 0.001 else {
                throw MCPFailure("Allow at least 0.001 mm of travel after subtracting nonnegative clearance.")
            }
            return Feature(.extrude(.init(distance: abs(travel) - clearance, direction: travel > 0 ? .normal : .reverse)),
                           inputs: [.profile(id)], name: "Extrude to Context", componentID: sketch.componentID)
        }
    }
}
