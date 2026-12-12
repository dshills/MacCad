import Foundation
import MacCadCore
import MacCadSketch
import simd

extension MacCadMCP {
    private static var placementFields: [String: ModelInputError.Field] {
        var fields: [String: ModelInputError.Field] = [:]
        for (i, axis) in ["X", "Y", "Z"].enumerated() {
            fields["translation" + axis] = .translation(i)
            fields["rotation" + axis] = .rotation(i)
            fields["pivot" + axis] = .pivot(i)
        }
        return fields
    }

    @MainActor enum BodyPlacementKind {
        case linked, move, scale

        var formulaFields: [String: ModelInputError.Field] {
            if self == .scale { return ["factor": .amount, "pivotX": .pivot(0), "pivotY": .pivot(1), "pivotZ": .pivot(2)] }
            return MacCadMCP.placementFields
        }

        func matches(_ parameters: Feature.Parameters) -> Bool {
            switch (self, parameters) {
            case (.linked, .bodyInstance), (.scale, .bodyScale): true
            case (.move, .transform(let transform)): transform.faceAlignment == nil
            default: false
            }
        }
    }

    static func bodyPlacementTool(_ kind: BodyPlacementKind) -> Tool {
        let xyz: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
        var fields: Object = ["revision": integer, "body": string, "featureID": string, "name": string, "replace": string,
                              "pivot": choice(["origin", "centroid", "custom"]), "pivotMM": xyz,
                              "formulas": modelingObject(kind.formulaFields.mapValues { _ in string }, requiring: [])]
        let common = " Pivot defaults to origin, or choose centroid or custom with pivotMM. Use replace for a complete placement replacement on the same input version. Review and apply or cancel the plan."
        if kind == .scale {
            fields["factor"] = number
            return tool("scale_body", "Preview uniform scaling of a solid, keeping its body ID. Factor must be positive and different from 1." + common,
                        fields, requiring: ["revision", "body", "factor"])
        }
        fields["translationMM"] = xyz
        fields["rotationDegrees"] = xyz
        if kind == .linked { fields["componentID"] = string }
        let description = kind == .linked ? "Preview a linked copy of an active body." : "Preview moving an active body in place, retaining its ID."
        return tool(kind == .linked ? "linked_instance" : "move_body",
                    description + " Rotate in XYZ order with rotationDegrees, then apply translationMM." + common,
                    fields, requiring: ["revision", "body"])
    }

    func bodyPlacement(_ kind: BodyPlacementKind, _ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let bodyID: CADID = try args.required("body")
        let replaceID: CADID? = try args.optional("replace")
        let expected: CADID? = try args.optional("featureID")
        let pivotName: String = try args.optional("pivot") ?? "origin"
        guard (pivotName == "custom") == (args.values["pivotMM"] != nil) else {
            throw MCPFailure("A custom pivot requires pivotMM. Omit pivotMM for the origin or centroid.")
        }
        let pivot: RigidTransform.Pivot?
        switch pivotName {
        case "centroid": pivot = .bodyCentroid
        case "custom": pivot = .custom(try args.required("pivotMM"))
        case "origin": pivot = nil
        default: throw MCPFailure("Choose origin, centroid or custom.")
        }
        let parameters: Feature.Parameters
        switch kind {
        case .scale:
            parameters = try .bodyScale(.init(factor: args.required("factor"), pivot: pivot))
        case .linked, .move:
            let degrees: SIMD3<Double> = try args.optional("rotationDegrees") ?? .zero
            let translation: SIMD3<Double> = try args.optional("translationMM") ?? .zero
            let transform = RigidTransform(rotation: degrees * (Double.pi / 180), translation: translation, pivot: pivot)
            parameters = kind == .linked ? .bodyInstance(transform) : .transform(transform)
        }
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let fields = kind.formulaFields, active = Set(parameters.expressionFields.map(\.0))
        let expressions = try formulas.sorted { $0.key < $1.key }.map { name, source -> FeatureExpression in
            guard let field = fields[name], active.contains(field) else {
                throw MCPFailure("Choose an active placement dimension for \(name).")
            }
            return .init(field: field, formula: try ParameterFormula(source, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        }
        let name: String? = try args.optional("name")
        if let replaceID {
            guard args.values["componentID"] == nil,
                  var feature = part.package.manifest.features.first(where: { $0.id == replaceID }),
                  kind.matches(feature.parameters), feature.enabled, case .target(let source)? = feature.inputs.first,
                  bodyID == source.bodyId, expected == nil || expected == source.featureId else {
                throw MCPFailure("Choose a matching feature on its saved source version and omit componentID.")
            }
            guard feature.expressions.isEmpty || args.values["formulas"] != nil else {
                throw MCPFailure("Resend the formulas to keep or explicitly pass an empty formulas object.")
            }
            feature.parameters = parameters
            feature.expressions = expressions
            if let name { feature.name = name }
            return feature
        }
        let body = try activeBody(bodyID, in: part, authored: true)
        guard expected == nil || expected == body.version.featureId else {
            throw MCPFailure("The source body version has changed. Refresh the model.")
        }
        let owner = try componentOwner(args, in: part, fallback: part.package.manifest.componentOwner(ofBody: bodyID))
        return Feature(parameters, inputs: [.target(body.version)], name: name, expressions: expressions, componentID: owner)
    }

    static var placeComponentTool: Tool {
        let xyz: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
        return tool("place_component", "Preview an absolute component placement. Rotate around the authored origin in X, Y, Z order, then translate in world millimeters. Supply one or both XYZ triples. An omitted triple stays unchanged. Apply or cancel the returned plan.",
                    ["revision": integer, "componentID": string, "translationMM": xyz, "rotationDegrees": xyz],
                    requiring: ["revision", "componentID"])
    }

    static var alignComponentTool: Tool {
        let selector = modelingObject(["body": string, "featureID": string, "reference": string],
                                      requiring: ["body", "featureID", "reference"])
        return tool("align_component", "Preview a static placement using two maccad_get_topology item selectors of the same kind on different components. Planar faces oppose with optional signed gapMM. Straight edges match at their midpoints. Use flip to match face normals or reverse edge direction. Vertices coincide without rotating. Apply or cancel the returned plan.",
                    ["revision": integer, "componentID": string, "kind": choice(["face", "edge", "vertex"]),
                     "source": selector, "destination": selector, "gapMM": number, "flip": boolean],
                    requiring: ["revision", "componentID", "kind", "source", "destination"])
    }

    private func alignedComponent(_ owner: CADID?, args: Arguments, history: PartHistory) async throws -> PartHistory.Candidate {
        let part = history.current
        let kind: String = try args.required("kind")
        let geometry: ComponentAlignmentReference.Kind
        switch kind {
        case "face": geometry = .face
        case "edge": geometry = .edge
        case "vertex": geometry = .point
        default: throw MCPFailure("Choose face, edge or vertex for alignment.")
        }
        guard geometry == .face || args.values["gapMM"] == nil else {
            throw MCPFailure("Only planar faces accept a gap.")
        }
        guard geometry != .point || args.values["flip"] == nil else {
            throw MCPFailure("Vertex alignment preserves rotation. Omit flip.")
        }
        func reference(_ role: String) throws -> ComponentAlignmentReference {
            let selector = Arguments(values: try args.object(role))
            let body = try activeBody(selector.required("body"), in: part, authored: false)
            let producer: CADID = try selector.required("featureID")
            let key: String = try selector.required("reference")
            guard producer == body.version.featureId, try refs(kind, of: body.scene.mesh).values.contains(key) else {
                throw MCPFailure("Choose a current \(role) \(kind) selector from maccad_get_topology.")
            }
            return ComponentAlignmentReference(version: body.version, key: key, kind: geometry)
        }
        let aligned = try await history.prepareComponentAlignment(
            owner, moving: reference("source"), fixed: reference("destination"),
            from: part.package.manifest.componentPlacement(owner),
            gap: args.optional("gapMM") ?? 0, flip: args.optional("flip") ?? false)
        return aligned.candidate
    }

    // The implicit root uses the same handle as native component insertion until it gets a saved ID.
    private func componentRecords(_ manifest: PartManifest) -> [PartComponent] {
        manifest.components.isEmpty ? [PartComponent(id: manifest.documentId, name: PartComponent.rootName)] : manifest.components
    }

    func componentOwner(_ args: Arguments, in part: PartEvaluation, fallback: CADID? = nil) throws -> CADID? {
        guard args.values["componentID"] != nil else { return fallback }
        let manifest = part.package.manifest
        if args.values["componentID"] as? String == "root" { return nil }
        let id: CADID = try args.required("componentID")
        if id == (manifest.components.first?.id ?? manifest.documentId) { return nil }
        guard manifest.components.contains(where: { $0.id == id }) else {
            throw MCPFailure("Choose a component from maccad_list_components in this document.")
        }
        return id
    }

    private func componentSummary(_ record: PartComponent, root: Bool, bodies: [CADID]) -> Object {
        let placement = record.placement ?? .identity
        let t = placement.translation, r = placement.rotation * (180 / Double.pi)
        return ["id": record.id.description, "name": record.name, "root": root,
                "translationMM": [t.x, t.y, t.z], "rotationDegrees": [r.x, r.y, r.z],
                "bodyIDs": bodies.sorted().map(\.description)]
    }

    func componentList(in part: PartEvaluation) -> Object {
        let manifest = part.package.manifest
        let ownership = manifest.componentOwnership.bodies
        let groups = Dictionary(grouping: part.active.keys) { ownership[$0] }
        let records = componentRecords(manifest).enumerated().map { index, component in
            componentSummary(component, root: index == 0, bodies: groups[index == 0 ? nil : component.id] ?? [])
        }
        return ["revision": manifest.revision, "components": records]
    }

    func componentStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory) async throws -> Object {
        let candidate: PartHistory.Candidate
        let owner: CADID?
        switch command {
        case .createComponent:
            let created = try await history.prepareCreateComponent(name: args.required("name"))
            candidate = created.0
            owner = created.1
        case .renameComponent:
            owner = try componentOwner(args, in: history.current)
            candidate = try await history.prepareRenameComponent(owner, name: args.required("name"))
        case .alignComponent:
            owner = try componentOwner(args, in: history.current)
            candidate = try await alignedComponent(owner, args: args, history: history)
        case .placeComponent:
            owner = try componentOwner(args, in: history.current)
            let previous = history.current.package.manifest.componentPlacement(owner)
            let translation: SIMD3<Double>? = try args.optional("translationMM")
            let degrees: SIMD3<Double>? = try args.optional("rotationDegrees")
            guard translation != nil || degrees != nil else { throw MCPFailure("Supply translationMM or rotationDegrees.") }
            let placement = ComponentPlacement(translation: translation ?? previous.translation,
                                               rotation: degrees.map { $0 * (Double.pi / 180) } ?? previous.rotation)
            candidate = try await history.prepareComponentPlacement(owner, placement: placement)
        default: throw MCPFailure("Choose a component edit.")
        }
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        let part = history.current, manifest = part.package.manifest
        guard let record = manifest.components.first(where: { $0.id == (owner ?? manifest.components.first?.id) }) else {
            throw MCPFailure("The component is unavailable after rebuilding the plan.")
        }
        let ownership = manifest.componentOwnership.bodies
        let bodies = part.assembledBodies.filter { ownership[$0.id] == owner }
        var result = componentSummary(record, root: owner == nil, bodies: bodies.map(\.id))
        if command == .placeComponent || command == .alignComponent {
            result["bodies"] = bodies.map(Self.bodySummary)
        }
        return result
    }
}
