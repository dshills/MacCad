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
