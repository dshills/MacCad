import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    func compareFeature(_ args: Arguments, in part: PartEvaluation) async throws -> MCPServer.ToolResult {
        let id: CADID = try args.required("featureID")
        let render: Bool = try args.optional("includeImages") ?? false
        let story = try await TimelineBuildStory.build(part: part, featureID: id, includingImages: render)
        func summary(_ state: TimelineBuildStory.Summary) -> Object {
            ["bodyCount": state.bodyCount, "solidCount": state.solidCount, "volumeMM3": state.volume]
        }
        var pngs = [Data](), frames = [String]()
        if let data = story.beforeImage { pngs.append(data); frames.append("before") }
        if let data = story.afterImage { pngs.append(data); frames.append("after") }
        let value: Object = ["featureID": id.description, "revision": part.package.manifest.revision,
                             "before": summary(story.before), "after": summary(story.after),
                             "addedBodyIDs": story.added.map(\.description), "changedBodyIDs": story.changed.map(\.description),
                             "removedBodyIDs": story.removed.map(\.description), "volumeChangeMM3": story.volumeChange,
                             "imageFrames": frames]
        return .init(value: value, pngs: pngs)
    }

    static var traceDependenciesTool: Tool {
        let root = modelingObject([
            "feature": string, "body": string, "entity": string, "parameter": string, "parameterID": string,
            "drawing": string, "joint": string, "screwDrive": string, "configuration": string,
            "missingVersion": modelingObject(["body": string, "featureID": string], requiring: ["body", "featureID"]),
            "legacyParameter": string, "unboundParameter": string
        ], requiring: [])
        return tool("trace_dependencies", "Trace inputs or affected outputs using the native Dependency Inspector. Supply one root selector. Use parameter for a name, drawing for a shop drawing's body ID or any returned selector to continue. A live entity traces its owning sketch. Pages report shortest distances and the preceding node in via.",
                    ["root": root, "direction": choice(["inputs", "outputs"]), "offset": integer,
                     "limit": ["type": "integer", "minimum": 1, "maximum": 100]],
                    requiring: ["root", "direction"], readOnly: true)
    }

    private func dependencyRoot(_ selector: Arguments, graph: DependencyGraph) throws -> DependencyNode.ID {
        guard selector.values.count == 1, let key = selector.values.keys.first else {
            throw MCPFailure("Supply exactly one dependency selector.")
        }
        switch key {
        case "feature": return .feature(try selector.required(key))
        case "entity":
            let id: CADID = try selector.required(key)
            return graph.sketch(containing: id) ?? .sketchEntity(id)
        case "body": return .body(try selector.required(key))
        case "parameter": return graph.parameter(named: try selector.required(key))
        case "parameterID": return .parameter(try selector.required(key))
        case "legacyParameter": return .legacyParameter(try selector.required(key))
        case "unboundParameter": return .unboundParameter(try selector.required(key))
        case "drawing": return .drawing(try selector.required(key))
        case "joint": return .joint(try selector.required(key))
        case "screwDrive": return .screwDrive(try selector.required(key))
        case "configuration": return .configuration(try selector.required(key))
        case "missingVersion":
            let v = Arguments(values: try selector.object(key))
            return .bodyVersion(try BodyVersion(v.required("body"), v.required("featureID")))
        default: throw MCPFailure("Choose a supported dependency selector.")
        }
    }

    private func dependencyNode(_ node: DependencyNode) -> Object {
        let selector: Object
        switch node.id {
        case .feature(let id): selector = ["feature": id.description]
        case .sketchEntity(let id): selector = ["entity": id.description]
        case .body(let id): selector = ["body": id.description]
        case .parameter(let id): selector = ["parameterID": id.description]
        case .legacyParameter(let name): selector = ["legacyParameter": name]
        case .unboundParameter(let name): selector = ["unboundParameter": name]
        case .drawing(let id): selector = ["drawing": id.description]
        case .joint(let id): selector = ["joint": id.description]
        case .screwDrive(let id): selector = ["screwDrive": id.description]
        case .configuration(let id): selector = ["configuration": id.description]
        case .bodyVersion(let v):
            selector = ["missingVersion": ["body": v.bodyId.description, "featureID": v.featureId.description]]
        }
        var result: Object = ["selector": selector, "kind": String(describing: node.kind), "title": node.title,
                              "status": String(describing: node.status)]
        result["detail"] = node.detail
        return result
    }

    func traceDependencies(_ args: Arguments, in part: PartEvaluation) async throws -> Object {
        let direction: String = try args.required("direction")
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? DependencyTrace.pageSize
        guard ["inputs", "outputs"].contains(direction), offset >= 0, (1...100).contains(limit) else {
            throw MCPFailure("Choose inputs or outputs, a nonnegative offset and a page size from 1 to 100.")
        }
        let selector = Arguments(values: try args.object("root"))
        let graph = await Task.detached { DependencyGraph(part) }.value
        try Task.checkCancellation()
        let id = try dependencyRoot(selector, graph: graph)
        guard let root = graph.node(id) else { throw MCPFailure("The dependency root is unavailable in this model.") }
        let trace = await Task.detached { graph.trace(from: id, in: direction == "inputs" ? .inputs : .outputs) }.value
        try Task.checkCancellation()
        let entries = trace.entries.dropFirst(offset).prefix(limit).map { entry -> Object in
            var item = dependencyNode(entry.node)
            item["via"] = dependencyNode(entry.via)
            item["distance"] = entry.distance
            item["relationships"] = entry.relationships
            return item
        }
        return ["root": dependencyNode(root), "direction": direction, "returnsToRoot": trace.returnsToRoot,
                "offset": offset, "limit": limit, "total": trace.entries.count, "items": entries,
                "revision": part.package.manifest.revision]
    }
}
