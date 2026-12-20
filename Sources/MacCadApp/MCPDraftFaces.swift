import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var draftWallsTool: Tool {
        tool("get_draft_walls", "Find planar and cylindrical walls eligible for Draft Faces on a neutral planar face. Use beforeFeatureID to inspect an earlier solid. The returned neutral and wall references can feed draft_faces.",
             ["neutral": faceSelector, "beforeFeatureID": string], requiring: ["neutral"], readOnly: true)
    }

    static var draftFacesTool: Tool {
        tool("draft_faces", "Preview a signed taper about a neutral planar face. Supply allWalls true or a list of persistent wall references. Positive angleDegrees narrows the body. Optional partingDepth (mm inward from neutral) fixes that section and tapers both ends away from it. Set replace to edit an earlier draft on its saved input. Resend formulas and parting depth to keep them. Apply or cancel the plan.",
             ["revision": integer, "neutral": faceSelector, "allWalls": boolean, "walls": strings,
              "angleDegrees": number, "angleFormula": string, "partingDepth": number, "partingDepthFormula": string,
              "replace": string, "name": string],
             requiring: ["revision", "neutral", "angleDegrees"])
    }

    private func draftSupport(_ args: Arguments, before anchor: CADID?, in part: PartEvaluation,
                              geometry: GeometryService) async throws -> (ResolvedFace, [(reference: String, cylindrical: Bool)]) {
        let stock: PartEvaluation = if let anchor {
            if let prefix = part.historyPrefix(before: anchor) { prefix }
            else { throw MCPFailure("Choose an existing history step for Draft Faces.") }
        } else { part }
        let neutral = try planarFace(args.sub("neutral"), in: stock), scene = neutral.body.scene
        let candidates = try await geometry.draftWallOrdinals(of: scene.solid, neutral: neutral.key).sorted().map { ordinal in
            guard let key = scene.mesh.faceReferences[ordinal] else {
                throw MCPFailure("A wall has no persistent reference. Choose another neutral face.")
            }
            return (key, scene.mesh.cylindricalFaceKeys.contains(ordinal))
        }
        return (neutral, candidates)
    }

    func draftWalls(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let (neutral, candidates) = try await draftSupport(args, before: args.optional("beforeFeatureID"), in: part, geometry: geometry)
        let selector = ["body": neutral.body.id.description, "featureID": neutral.body.version.featureId.description, "reference": neutral.key]
        let items = candidates.map { ["reference": $0.reference, "surface": $0.cylindrical ? "cylindrical" : "planar"] }
        return ["neutral": selector, "items": items, "total": items.count]
    }

    func draftFaces(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let replaceID: CADID? = try args.optional("replace")
        let (neutral, candidates) = try await draftSupport(args, before: replaceID, in: part, geometry: geometry)
        let eligible = candidates.map(\.reference), all: Bool = try args.optional("allWalls") ?? false
        let selected: [String]? = try args.optional("walls")
        guard all != (selected != nil) else { throw MCPFailure("Choose allWalls true or provide wall references.") }
        let walls = selected ?? eligible
        guard !walls.isEmpty, Set(walls).count == walls.count, Set(walls).isSubset(of: Set(eligible)) else {
            throw MCPFailure("Choose distinct eligible walls from get_draft_walls.")
        }
        let parameters = try DraftParameters(angle: args.radians("angleDegrees"), partingDepth: args.optional("partingDepth"))
        let target = neutral.body.version
        let depthFormula = try optionalExpression(args, "partingDepthFormula", field: .startOffset)
        guard parameters.partingDepth != nil || depthFormula.isEmpty else {
            throw MCPFailure("Supply partingDepth when using partingDepthFormula.")
        }
        var prior: Feature?
        if let replaceID {
            guard let feature = part.package.manifest.features.first(where: { $0.id == replaceID }),
                  feature.enabled, case .draft = feature.parameters, feature.inputs.first == .target(target) else {
                throw MCPFailure("Choose an active Draft Faces feature on its saved input body.")
            }
            prior = feature
        }
        return try updatedFeature(prior, .draft(parameters), inputs: [.target(target), neutral.input] + walls.map { .face(target, $0) },
                                  expressions: optionalExpression(args, "angleFormula") + depthFormula, args: args,
                                  componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }
}
