import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    func compareFeature(_ args: Arguments, in part: PartEvaluation) async throws -> MCPServer.ToolResult {
        let id: CADID = try args.required("featureID")
        let story = try await TimelineBuildStory.build(part: part, featureID: id, includingImages: args.optional("includeImages") ?? false)
        func summary(_ s: TimelineBuildStory.Summary) -> Object { ["bodyCount": s.bodyCount, "solidCount": s.solidCount, "volumeMM3": s.volume] }
        let frames: [(String, Data)] = [("before", story.beforeImage), ("after", story.afterImage)].compactMap { k, v in v.map { (k, $0) } }
        return .init(value: [
            "featureID": id.description, "revision": part.package.manifest.revision, "before": summary(story.before), "after": summary(story.after),
            "addedBodyIDs": story.added.map(\.description), "changedBodyIDs": story.changed.map(\.description),
            "removedBodyIDs": story.removed.map(\.description), "volumeChangeMM3": story.volumeChange, "imageFrames": frames.map(\.0)
        ], pngs: frames.map(\.1))
    }

    static var traceDependenciesTool: Tool {
        var rootProps: Object = Dictionary(uniqueKeysWithValues: ["feature", "body", "entity", "parameter", "parameterID", "drawing", "joint", "screwDrive", "configuration", "legacyParameter", "unboundParameter"].map { ($0, string) })
        rootProps["missingVersion"] = uniformObject(["body", "featureID"], type: string)
        return tool("trace_dependencies", "Trace inputs or affected outputs using the native Dependency Inspector. Supply one root selector. Use parameter for a name, drawing for a shop drawing's body ID or any returned selector to continue. A live entity traces its owning sketch. Pages report shortest distances and the preceding node in via.",
                    ["root": modelingObject(rootProps, requiring: []), "direction": choice(["inputs", "outputs"]), "offset": integer, "limit": intRange(1...100)],
                    requiring: ["root", "direction"], readOnly: true)
    }

    private func dependencyRoot(_ selector: Arguments, graph: DependencyGraph) throws -> DependencyNode.ID {
        guard selector.values.count == 1, let key = selector.values.keys.first else { throw MCPFailure("Supply exactly one dependency selector.") }
        switch key {
        case "feature": return .feature(try selector.required(key))
        case "entity": let id: CADID = try selector.required(key); return graph.sketch(containing: id) ?? .sketchEntity(id)
        case "body": return .body(try selector.required(key))
        case "parameter": return graph.parameter(named: try selector.required(key))
        case "parameterID": return .parameter(try selector.required(key))
        case "legacyParameter": return .legacyParameter(try selector.required(key))
        case "unboundParameter": return .unboundParameter(try selector.required(key))
        case "drawing": return .drawing(try selector.required(key))
        case "joint": return .joint(try selector.required(key))
        case "screwDrive": return .screwDrive(try selector.required(key))
        case "configuration": return .configuration(try selector.required(key))
        case "missingVersion": let v = try selector.sub(key); return .bodyVersion(try BodyVersion(v.required("body"), v.required("featureID")))
        default: throw MCPFailure("Choose a supported dependency selector.")
        }
    }

    private func dependencyNode(_ node: DependencyNode) -> Object {
        let selector: Object = switch node.id {
        case .feature(let id): ["feature": id.description]
        case .sketchEntity(let id): ["entity": id.description]
        case .body(let id): ["body": id.description]
        case .parameter(let id): ["parameterID": id.description]
        case .legacyParameter(let name): ["legacyParameter": name]
        case .unboundParameter(let name): ["unboundParameter": name]
        case .drawing(let id): ["drawing": id.description]
        case .joint(let id): ["joint": id.description]
        case .screwDrive(let id): ["screwDrive": id.description]
        case .configuration(let id): ["configuration": id.description]
        case .bodyVersion(let v): ["missingVersion": ["body": v.bodyId.description, "featureID": v.featureId.description]]
        }
        return Self.compact(["selector": selector, "kind": String(describing: node.kind), "title": node.title,
                             "status": String(describing: node.status), "detail": node.detail])
    }

    func traceDependencies(_ args: Arguments, in part: PartEvaluation) async throws -> Object {
        let direction: String = try args.required("direction"), offset: Int = try args.optional("offset") ?? 0
        let limit: Int = try args.optional("limit") ?? DependencyTrace.pageSize
        guard ["inputs", "outputs"].contains(direction), offset >= 0, (1...100).contains(limit) else {
            throw MCPFailure("Choose inputs or outputs, a nonnegative offset and a page size from 1 to 100.")
        }
        let selector = try args.sub("root"), graph = await Task.detached { DependencyGraph(part) }.value
        try Task.checkCancellation()
        let id = try dependencyRoot(selector, graph: graph)
        guard let root = graph.node(id) else { throw MCPFailure("The dependency root is unavailable in this model.") }
        let trace = await Task.detached { graph.trace(from: id, in: direction == "inputs" ? .inputs : .outputs) }.value
        try Task.checkCancellation()
        let entries: [Object] = trace.entries.dropFirst(offset).prefix(limit).map {
            dependencyNode($0.node).merging(["via": dependencyNode($0.via), "distance": $0.distance, "relationships": $0.relationships]) { _, v in v }
        }
        return ["root": dependencyNode(root), "direction": direction, "returnsToRoot": trace.returnsToRoot,
                "offset": offset, "limit": limit, "total": trace.entries.count, "items": entries, "revision": part.package.manifest.revision]
    }
}

/// Every row identifies one authored input, including unavailable bodies. Batches
/// expand shared references against this immutable snapshot, never their own edits.
struct ReferenceAudit {
    typealias Kind = InterfaceRepair.Support.Kind
    struct ID: Hashable { let feature: CADID, input: Int }
    struct Anchor: Hashable {
        let version: BodyVersion, kind: Kind, key: String
    }
    struct Row: Identifiable {
        let id: ID, anchor: Anchor, name: String, bodyName: String
        let issue: String?
        var title: String { "\(name) · \(anchor.kind.rawValue.capitalized) \(id.input + 1)" }
    }
    struct Target: Hashable {
        let version: BodyVersion, ordinal: UInt32
    }
    let part: PartEvaluation
    let rows: [Row]
    let shared: [Anchor: [ID]]
    let names: [CADID: String]

    init(_ part: PartEvaluation) {
        self.part = part
        let manifest = part.package.manifest
        let names = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0.name) })
        self.names = names
        var rows = [Row](), uses = [Anchor: [ID]]()
        for feature in manifest.features where feature.enabled {
            for (i, input) in feature.inputs.enumerated() {
                guard let version = input.bodyVersion else { continue }
                let kind: Kind, key: String
                switch input {
                case .face(_, let saved): kind = .face; key = saved
                case .edge(_, let saved), .projectedEdge(_, let saved, _): kind = .edge; key = saved
                case .vertex(_, let saved): kind = .vertex; key = saved
                default: continue
                }
                let id = ID(feature: feature.id, input: i)
                let anchor = Anchor(version: version, kind: kind, key: key)
                let issue = part.versions[version] == nil ? "Source unavailable" : part.states[feature.id]?.message
                rows.append(Row(id: id, anchor: anchor, name: feature.name, bodyName: names[version.bodyId] ?? "Missing solid", issue: issue))
                uses[anchor, default: []].append(id)
            }
        }
        self.rows = rows
        shared = uses
    }

    func bodies(_ row: Row) -> [EvaluatedBody] {
        let model = part.package.manifest
        let owners = model.componentOwnership
        let owner = owners.features[row.id.feature]
        return part.bodies(before: row.id.feature).filter { owners.bodies[$0.id] == owner }
    }

    func targets(_ row: Row, on body: EvaluatedBody) -> [InterfaceRepair.Choice] {
        InterfaceRepair.choices(row.anchor.kind, in: body.scene.mesh)
    }

    func suggestion(_ row: Row, on body: EvaluatedBody, previous: PartEvaluation?) -> InterfaceRepair.Proposal? {
        let version = row.anchor.version, kind = row.anchor.kind
        let destination = InterfaceRepair.Footprints(kind, body.scene)
        for candidate in [part.versions[version], previous?.versions[version]] {
            guard let candidate else { continue }
            let origin = InterfaceRepair.Footprints(kind, candidate.scene)
            if let fit = origin.propose(row.anchor.key, to: destination) {
                if body.version == version && fit.confidence == 1 { return nil }
                return fit
            }
        }
        return nil
    }

    func proposal(_ replacements: [ID: Target]) throws -> PartPackage {
        guard (1...256).contains(replacements.count) else { throw MCPFailure("Choose between one and 256 inputs for review.") }
        var result = part.package
        let indices = Dictionary(uniqueKeysWithValues: result.manifest.features.enumerated().map { ($1.id, $0) })
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var history: [CADID: Set<BodyVersion>] = [:]
        for (id, target) in replacements {
            guard let row = byID[id], let index = indices[id.feature], let body = part.versions[target.version] else {
                throw MCPFailure("Reload the reference list and choose an available input and body.")
            }
            if history[id.feature] == nil { history[id.feature] = Set(bodies(row).map(\.version)) }
            guard history[id.feature]?.contains(target.version) == true else {
                throw MCPFailure("‘\(row.name)’ needs an earlier solid from its own component.")
            }
            let input = result.manifest.features[index].inputs[id.input]
            let version = target.version, ordinal = target.ordinal, mesh = body.scene.mesh
            let selected: String?
            switch row.anchor.kind {
            case .face: selected = mesh.planarFaceKeys.contains(ordinal) ? mesh.faceReferences[ordinal] : nil
            case .edge: selected = mesh.edgeReferences[ordinal]
            case .vertex: selected = mesh.vertexReferences[ordinal]
            }
            guard let selected else { throw MCPFailure("Choose a valid \(row.anchor.kind.rawValue) for ‘\(row.name)’.") }
            let updated: FeatureInput
            switch input {
            case .face: updated = .face(version, selected)
            case .edge: updated = .edge(version, selected)
            case .projectedEdge(_, _, let entity): updated = .projectedEdge(version, selected, entity)
            case .vertex: updated = .vertex(version, selected)
            default: throw MCPFailure("Choose a topology input for ‘\(row.name)’.")
            }
            guard updated != input else { throw MCPFailure("Choose a different \(row.anchor.kind.rawValue) for ‘\(row.name)’.") }
            result.manifest.features[index].inputs[id.input] = updated
        }
        return result
    }

    @MainActor func preview(_ replacements: [ID: Target], in doc: SceneDocument) throws {
        guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("The model changed. Reload the reference list.") }
        let package = try proposal(replacements)
        let owners = Set(replacements.keys.map(\.feature))
        try doc.beginModelingReview(label: "Repair \(replacements.count) References", commands: [],
                                    revision: part.package.manifest.revision) { history, progress in
            let candidate = try await history.prepare(package)
            try history.acceptModelingPlanStep(candidate)
            var affected = owners
            for f in package.manifest.features where f.inputs.contains(where: { $0.producer.map(affected.contains) == true }) {
                affected.insert(f.id)
            }
            progress(1)
            return [["inputCount": replacements.count, "featureIDs": owners.sorted().map(\.description),
                     "affectedFeatures": affected.sorted().map(\.description)]]
        }
    }
}

extension MacCadMCP {
    func batchReferences(_ args: Arguments, action: String, in doc: SceneDocument,
                         offset: Int, limit: Int) throws -> Object {
        try requireRevision(args, in: doc)
        let audit = ReferenceAudit(doc.part)
        let revision = audit.part.package.manifest.revision
        func page<T>(_ rows: [T], describe: (T) -> Object) -> Object {
            ["revision": revision, "total": rows.count, "offset": offset, "limit": limit,
             "items": rows.dropFirst(offset).prefix(limit).map(describe)]
        }
        if action == "audit" {
            let feature: CADID? = try args.optional("featureID")
            let rows = audit.rows.filter { feature == nil || $0.id.feature == feature }
            return page(rows) { row in
                Self.compact(["featureID": row.id.feature.description, "name": row.name, "input": row.id.input,
                              "kind": row.anchor.kind.rawValue, "reference": row.anchor.key,
                              "bodyID": row.anchor.version.bodyId.description, "bodyName": row.bodyName,
                              "producerID": row.anchor.version.featureId.description,
                              "sharedCount": audit.shared[row.anchor]?.count, "featureIssue": row.issue])
            }
        }
        let indexed = Dictionary(uniqueKeysWithValues: audit.rows.map { ($0.id, $0) })
        func lookup(_ args: Arguments) throws -> ReferenceAudit.Row {
            let id = ReferenceAudit.ID(feature: try args.required("featureID"), input: try args.required("input"))
            guard let row = indexed[id] else { throw MCPFailure("Choose an enabled feature input from audit.") }
            return row
        }
        if action == "targets" {
            let row = try lookup(args)
            let bodies = audit.bodies(row)
            guard let bodyID: CADID = try args.optional("bodyID") else {
                return page(bodies) { body in
                    ["bodyID": body.id.description, "producerID": body.version.featureId.description,
                     "name": audit.names[body.id] ?? body.id.description]
                }
            }
            guard let body = bodies.first(where: { $0.id == bodyID }) else { throw MCPFailure("Choose an earlier body in the same component.") }
            let fit = audit.suggestion(row, on: body, previous: doc.previousEvaluation)
            var response = page(audit.targets(row, on: body)) { choice in
                Self.compact(["ordinal": Int(choice.id), "kind": row.anchor.kind.rawValue, "title": choice.title,
                              "centerMM": vector(choice.center), "normal": choice.normal.map(vector)])
            }
            if let fit {
                response["suggestedOrdinal"] = Int(fit.ordinal)
                response["confidence"] = fit.confidence
                response["reason"] = fit.reason
            }
            return response
        }
        var changes = [ReferenceAudit.ID: ReferenceAudit.Target]()
        let list = try args.array("changes")
        guard (1...256).contains(list.count) else { throw MCPFailure("Supply 1–256 changes.") }
        for item in list {
            guard let object = item as? Object else { throw MCPFailure("Supply a reference change.") }
            let args = Arguments(values: object)
            let row = try lookup(args)
            let version = BodyVersion(try args.required("bodyID"), try args.required("producerID"))
            let target = ReferenceAudit.Target(version: version, ordinal: try args.required("ordinal"))
            let all: Bool = try args.optional("shared") ?? false
            for id in (all ? audit.shared[row.anchor] ?? [] : [row.id]) {
                guard changes.updateValue(target, forKey: id) == nil else { throw MCPFailure("A reference appears in more than one change.") }
            }
        }
        try audit.preview(changes, in: doc)
        return planStatus(in: doc, compact: true)
    }
}
