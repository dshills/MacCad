import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    private static var placementFields: [String: ModelInputError.Field] {
        Dictionary(uniqueKeysWithValues: ["X", "Y", "Z"].enumerated().flatMap { i, a in
            [("translation" + a, .translation(i)), ("rotation" + a, .rotation(i)), ("pivot" + a, .pivot(i))]
        })
    }

    @MainActor enum BodyPlacementKind {
        case linked, move, scale
        var formulaFields: [String: ModelInputError.Field] {
            self == .scale ? ["factor": .amount, "pivotX": .pivot(0), "pivotY": .pivot(1), "pivotZ": .pivot(2)] : MacCadMCP.placementFields
        }
        func matches(_ parameters: Feature.Parameters) -> Bool {
            switch (self, parameters) {
            case (.linked, .bodyInstance), (.scale, .bodyScale): true
            case (.move, .transform(let t)): t.faceAlignment == nil
            default: false
            }
        }
    }

    static var moveBodiesTool: Tool {
        tool("move_bodies", "Preview one rigid move for at least two distinct active body versions. Rotate around the world origin or shared pivotMM in X, Y, Z order, then translate in world mm. See groupMoveRestrictedIDs in get_model. Apply creates one editable placement per body and one Undo.",
             ["revision": integer, "targets": array(uniformObject(["body", "featureID"], type: string), min: 2),
              "translationMM": xyz, "rotationDegrees": xyz, "pivotMM": xyz], requiring: ["revision", "targets"])
    }

    func moveBodies(_ args: Arguments, history: PartHistory) async throws -> Object {
        let targets = try args.array("targets").map { item -> BodyVersion in
            guard let object = item as? Object else { throw MCPFailure("Select a body ID and its feature version.") }
            let s = Arguments(values: object)
            return try BodyVersion(s.required("body"), s.required("featureID"))
        }
        let pivot: SIMD3<Double>? = try args.optional("pivotMM"), degrees: SIMD3<Double> = try args.optional("rotationDegrees") ?? .zero
        let transform = RigidTransform(rotation: degrees * (.pi / 180), translation: try args.optional("translationMM") ?? .zero, pivot: pivot.map(RigidTransform.Pivot.custom))
        let candidate = try await history.prepareBodyGroupMove(targets, transform: transform)
        try Task.checkCancellation(); try history.acceptModelingPlanStep(candidate)
        let bodies = try targets.map { try activeBody($0.bodyId, in: history.current, authored: false) }
        return ["moves": zip(targets, bodies).map { ["bodyID": $0.bodyId.description, "inputFeatureID": $0.featureId.description, "featureID": $1.version.featureId.description] as Object },
                "bodies": bodies.map(Self.bodySummary), "pivotMM": vector(pivot ?? .zero)]
    }

    static var alignBodyTool: Tool {
        tool("align_body", "Preview a persistent alignment of two distinct bodies. For planarFace select faces or caps. For circularEdge pass two rim selectors from get_topology. Gap in mm is signed along the fixed normal. Twist is in degrees. The default relation is opposed. Use replace to redefine an alignment at its original history step.",
             ["revision": integer, "kind": choice(["planarFace", "circularEdge"]), "moving": faceSelector, "fixed": faceSelector,
              "relation": choice(["opposed", "same"]), "gapMM": number, "twistDegrees": number,
              "formulas": formulaObject(["gap", "twist"]), "replace": string, "name": string],
             requiring: ["revision", "kind", "moving", "fixed"])
    }

    func alignBody(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let kind: RigidTransform.FaceAlignment.ReferenceKind = try args.required("kind")
        var stock = part, saved: Feature?
        if let id: CADID = try args.optional("replace") {
            guard let f = part.package.manifest.features.first(where: { $0.id == id }), f.enabled,
                  case .transform(let pose) = f.parameters, pose.faceAlignment != nil, let prefix = part.historyPrefix(before: id) else {
                throw MCPFailure("Choose a saved face or rim alignment to replace.")
            }
            guard f.expressions.isEmpty || args.has("formulas") else {
                throw MCPFailure("Resend the alignment formulas to keep or explicitly supply an empty formulas object.")
            }
            saved = f; stock = prefix
        }
        func support(_ role: String) throws -> (BodyVersion, FeatureInput) {
            let selector = try args.sub(role)
            if kind == .planarFace { let f = try planarFace(selector, in: stock); return (f.body.version, f.input) }
            let body = try activeBody(selector.required("body"), in: stock, authored: true), mesh = body.scene.mesh
            let expected: CADID? = try selector.optional("featureID"), key = try mesh.preferredEdgeReference(selector.required("reference"))
            guard !selector.has("cap"), expected == nil || expected == body.version.featureId,
                  mesh.circularEdges.contains(where: { mesh.edgeReferences[$0.key] == key }) else {
                throw MCPFailure("Choose a circular edge at the \(role) body's current version.")
            }
            return (body.version, .edge(body.version, key))
        }
        let (target, moving) = try support("moving"), (other, fixed) = try support("fixed")
        guard target.bodyId != other.bodyId else { throw MCPFailure("Align two different bodies.") }
        let pose = RigidTransform(faceAlignment: try .init(gap: args.optional("gapMM") ?? 0, twist: args.optionalRadians("twistDegrees") ?? 0,
                                                           normalRelation: args.optional("relation") ?? .opposed, referenceKind: kind))
        let formulas = try parseFormulas(args, fields: ["gap": .alignmentGap, "twist": .alignmentTwist]) { "Choose gap or twist for \($0)." }
        let inputs: [FeatureInput] = [.target(target), moving, fixed], name: String? = try args.optional("name")
        if var feature = saved {
            guard feature.inputs.first == .target(target) else { throw MCPFailure("Keep the original moving body.") }
            feature.inputs = inputs; feature.parameters = .transform(pose); feature.expressions = formulas
            if let name { feature.name = name }
            return feature
        }
        return Feature(.transform(pose), inputs: inputs, name: name, expressions: formulas,
                       componentID: stock.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    static func bodyPlacementTool(_ kind: BodyPlacementKind) -> Tool {
        var fields: Object = ["revision": integer, "body": string, "featureID": string, "name": string, "replace": string,
                              "pivot": choice(["origin", "centroid", "custom"]), "pivotMM": xyz, "formulas": formulaObject(kind.formulaFields)]
        let common = " Pivot defaults to origin, or choose centroid or custom with pivotMM. Use replace for a complete placement replacement on the same input version. Review and apply or cancel the plan."
        if kind == .scale {
            fields["factor"] = number
            return tool("scale_body", "Preview uniform scaling of a solid, keeping its body ID. Factor must be positive and different from 1." + common,
                        fields, requiring: ["revision", "body", "factor"])
        }
        fields["translationMM"] = xyz; fields["rotationDegrees"] = xyz; if kind == .linked { fields["componentID"] = string }
        let intro = kind == .linked ? "Preview a linked copy of an active body." : "Preview moving an active body in place, retaining its ID."
        return tool(kind == .linked ? "linked_instance" : "move_body",
                    intro + " Rotate in XYZ order with rotationDegrees, then apply translationMM." + common, fields, requiring: ["revision", "body"])
    }

    func bodyPlacement(_ kind: BodyPlacementKind, _ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let bodyID: CADID = try args.required("body"), replaceID: CADID? = try args.optional("replace")
        let expected: CADID? = try args.optional("featureID"), pivotName: String = try args.optional("pivot") ?? "origin"
        guard (pivotName == "custom") == args.has("pivotMM") else {
            throw MCPFailure("A custom pivot requires pivotMM. Omit pivotMM for the origin or centroid.")
        }
        let pivot: RigidTransform.Pivot? = switch pivotName {
        case "centroid": .bodyCentroid; case "custom": .custom(try args.required("pivotMM")); case "origin": nil
        default: throw MCPFailure("Choose origin, centroid or custom.")
        }
        let parameters: Feature.Parameters
        if kind == .scale {
            parameters = try .bodyScale(.init(factor: args.required("factor"), pivot: pivot))
        } else {
            let degrees: SIMD3<Double> = try args.optional("rotationDegrees") ?? .zero
            let t = RigidTransform(rotation: degrees * (.pi / 180), translation: try args.optional("translationMM") ?? .zero, pivot: pivot)
            parameters = kind == .linked ? .bodyInstance(t) : .transform(t)
        }
        let expressions = try parseFormulas(args, fields: kind.formulaFields, active: Set(parameters.expressionFields.map(\.0))) {
            "Choose an active placement dimension for \($0)."
        }
        let name: String? = try args.optional("name")
        if let replaceID {
            guard !args.has("componentID"), var feature = part.package.manifest.features.first(where: { $0.id == replaceID }),
                  kind.matches(feature.parameters), feature.enabled, case .target(let source)? = feature.inputs.first,
                  bodyID == source.bodyId, expected == nil || expected == source.featureId else {
                throw MCPFailure("Choose a matching feature on its saved source version and omit componentID.")
            }
            guard feature.expressions.isEmpty || args.has("formulas") else {
                throw MCPFailure("Resend the formulas to keep or explicitly pass an empty formulas object.")
            }
            feature.parameters = parameters; feature.expressions = expressions; if let name { feature.name = name }
            return feature
        }
        let body = try activeBody(bodyID, in: part, authored: true)
        guard expected == nil || expected == body.version.featureId else { throw MCPFailure("The source body version has changed. Refresh the model.") }
        let owner = try componentOwner(args, in: part, fallback: part.package.manifest.componentOwner(ofBody: bodyID))
        return Feature(parameters, inputs: [.target(body.version)], name: name, expressions: expressions, componentID: owner)
    }

    static var nestComponentTool: Tool {
        tool("nest_component", "Preview changing a named component's parent or mode. Supply parentID from list_components or root to return to world. World placements stay fixed. Flexible allows child movement and internal joints. Rigid moves a branch through one incoming mate. Apply or cancel the returned plan.",
             ["revision": integer, "componentID": string, "parentID": string, "mode": choice(["rigid", "flexible"])],
             requiring: ["revision", "componentID"])
    }

    static var placeComponentTool: Tool {
        tool("place_component", "Preview a component and all descendants in world (default) or parent space. Rotate around the authored origin in X, Y, Z order, then translate in that frame in millimeters. Supply one or both XYZ triples. An omitted triple stays unchanged. Apply or cancel the returned plan.",
             ["revision": integer, "componentID": string, "space": choice(["world", "parent"]), "translationMM": xyz, "rotationDegrees": xyz], requiring: ["revision", "componentID"])
    }

    static var alignComponentTool: Tool {
        tool("align_component", "Preview a static placement using two maccad_get_topology item selectors of the same kind on different components. Planar faces oppose with optional signed gapMM. Straight edges match at their midpoints. Use flip to match face normals or reverse edge direction. Vertices coincide without rotating. Apply or cancel the returned plan.",
             ["revision": integer, "componentID": string, "kind": choice(["face", "edge", "vertex"]),
              "source": topologySelector, "destination": topologySelector, "gapMM": number, "flip": boolean],
             requiring: ["revision", "componentID", "kind", "source", "destination"])
    }

    private func alignedComponent(_ owner: CADID?, args: Arguments, history: PartHistory) async throws -> PartHistory.Candidate {
        let part = history.current, kind: String = try args.required("kind")
        let geometry: ComponentAlignmentReference.Kind = switch kind {
        case "face": .face; case "edge": .edge; case "vertex": .point
        default: throw MCPFailure("Choose face, edge or vertex for alignment.")
        }
        guard geometry == .face || !args.has("gapMM") else { throw MCPFailure("Only planar faces accept a gap.") }
        guard geometry != .point || !args.has("flip") else { throw MCPFailure("Vertex alignment preserves rotation. Omit flip.") }
        func reference(_ role: String) throws -> ComponentAlignmentReference {
            let s = try args.sub(role), body = try activeBody(s.required("body"), in: part, authored: false)
            let producer: CADID = try s.required("featureID"), key: String = try s.required("reference")
            guard producer == body.version.featureId, try refs(kind, of: body.scene.mesh).values.contains(key) else {
                throw MCPFailure("Choose a current \(role) \(kind) selector from maccad_get_topology.")
            }
            return ComponentAlignmentReference(version: body.version, key: key, kind: geometry)
        }
        return try await history.prepareComponentAlignment(owner, moving: reference("source"), fixed: reference("destination"),
            from: part.package.manifest.componentPlacement(owner), gap: args.optional("gapMM") ?? 0, flip: args.optional("flip") ?? false).candidate
    }

    // The implicit root uses the same handle as native component insertion until it gets a saved ID.
    private func componentRecords(_ manifest: PartManifest) -> [PartComponent] {
        manifest.components.isEmpty ? [PartComponent(id: manifest.documentId, name: PartComponent.rootName)] : manifest.components
    }

    func componentOwner(_ args: Arguments, in part: PartEvaluation, fallback: CADID? = nil) throws -> CADID? {
        guard args.has("componentID") else { return fallback }
        if args.values["componentID"] as? String == "root" { return nil }
        let manifest = part.package.manifest, id: CADID = try args.required("componentID")
        if id == (manifest.components.first?.id ?? manifest.documentId) { return nil }
        guard manifest.components.contains(where: { $0.id == id }) else {
            throw MCPFailure("Choose a component from maccad_list_components in this document.")
        }
        return id
    }

    private func componentSummary(_ record: PartComponent, root: Bool, bodies: [CADID],
                                  tree: ComponentHierarchy, depth: Int) -> Object {
        let p = record.placement ?? .identity
        let local = root ? p : tree.localPlacement(record.id)
        return ["id": record.id.description, "name": record.name, "root": root,
                "depth": depth, "parentID": record.parentID?.description ?? "root",
                "childIDs": (tree.children[record.id] ?? []).map(\.description),
                "localTranslationMM": vector(local.translation), "localRotationDegrees": vector(local.rotation * (180 / .pi)),
                "mode": (record.mode ?? .flexible).rawValue, "translationMM": vector(p.translation),
                "rotationDegrees": vector(p.rotation * (180 / .pi)), "bodyIDs": bodies.sorted().map(\.description)]
    }

    func componentList(in part: PartEvaluation) -> Object {
        let m = part.package.manifest, owners = m.componentOwnership.bodies
        let groups = Dictionary(grouping: part.active.keys) { owners[$0] }
        let tree = m.componentHierarchy, depths = Dictionary(uniqueKeysWithValues: tree.ordered.map { ($0.component.id, $0.depth) })
        let rows = componentRecords(m).enumerated().map { i, item in
            componentSummary(item, root: i == 0, bodies: groups[i == 0 ? nil : item.id] ?? [], tree: tree, depth: depths[item.id] ?? 0)
        }
        return ["revision": m.revision, "components": rows]
    }

    func componentStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory) async throws -> Object {
        let candidate: PartHistory.Candidate, owner: CADID?
        if command == .createComponent {
            (candidate, owner) = try await history.prepareCreateComponent(name: args.required("name"))
        } else {
            owner = try componentOwner(args, in: history.current)
            switch command {
            case .renameComponent: candidate = try await history.prepareRenameComponent(owner, name: args.required("name"))
            case .alignComponent: candidate = try await alignedComponent(owner, args: args, history: history)
            case .nestComponent:
                guard let owner, let record = history.current.package.manifest.components.first(where: { $0.id == owner }) else {
                    throw MCPFailure("Choose a named component other than Root.")
                }
                let parent: CADID?
                if args.values["parentID"] as? String == "root" { parent = nil }
                else { parent = try args.optional("parentID") ?? record.parentID }
                let mode: PartComponent.Mode = try args.optional("mode") ?? record.mode ?? .flexible
                candidate = try await history.prepareComponentHierarchy(owner, parentID: parent, mode: mode)
            case .placeComponent:
                let manifest = history.current.package.manifest, space: String = try args.optional("space") ?? "world"
                guard space == "world" || space == "parent" else { throw MCPFailure("Choose world or parent space.") }
                let local = space == "parent" ? owner : nil
                let prev = local.map { manifest.componentHierarchy.localPlacement($0) } ?? manifest.componentPlacement(owner)
                let t: SIMD3<Double>? = try args.optional("translationMM"), d: SIMD3<Double>? = try args.optional("rotationDegrees")
                guard t != nil || d != nil else { throw MCPFailure("Supply translationMM or rotationDegrees.") }
                let next = ComponentPlacement(translation: t ?? prev.translation, rotation: d.map { $0 * (.pi / 180) } ?? prev.rotation)
                if d != nil || local == nil { try next.validate() }
                let placement = local.map { manifest.componentHierarchy.worldPlacement($0, local: next) } ?? next
                candidate = try await history.prepareComponentPlacement(owner, placement: placement)
            default: throw MCPFailure("Choose a component edit.")
            }
        }
        try Task.checkCancellation(); try history.acceptModelingPlanStep(candidate)
        let part = history.current, manifest = part.package.manifest
        guard let record = manifest.components.first(where: { $0.id == (owner ?? manifest.components.first?.id) }) else {
            throw MCPFailure("The component is unavailable after rebuilding the plan.")
        }
        let owners = manifest.componentOwnership.bodies
        let tree = manifest.componentHierarchy, branch = tree.branch(owner)
        let bodies = part.assembledBodies.filter { branch.contains(owners[$0.id]) }
        let direct = bodies.filter { owners[$0.id] == owner }
        let depth = tree.ordered.first { $0.component.id == owner }?.depth ?? 0
        return componentSummary(record, root: owner == nil, bodies: direct.map(\.id), tree: tree, depth: depth)
            .merging(Self.compact(["bodies": (command == .placeComponent || command == .alignComponent) ? bodies.map(Self.bodySummary) : nil])) { _, v in v }
    }
}
