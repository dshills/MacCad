import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var draftWallsTool: Tool {
        tool("get_draft_walls", "Find planar and cylindrical walls eligible for Draft Faces on a neutral planar face. Use beforeFeatureID to inspect an earlier solid. The returned neutral and wall references can feed draft_faces.",
             ["neutral": faceSelector, "beforeFeatureID": string], requiring: ["neutral"], readOnly: true)
    }

    static var draftFacesTool: Tool {
        tool("draft_faces", "Preview a signed taper about a neutral planar face. Supply allWalls true or a list of persistent wall references. Positive angleDegrees narrows the body. Set replace to edit an earlier draft on its saved input. Resend any angleFormula to keep it. Apply or cancel the plan.",
             ["revision": integer, "neutral": faceSelector, "allWalls": boolean, "walls": strings,
              "angleDegrees": number, "angleFormula": string, "replace": string, "name": string],
             requiring: ["revision", "neutral", "angleDegrees"])
    }

    private struct DraftWall {
        let reference: String
        let cylindrical: Bool
    }

    private func draftSupport(_ args: Arguments, before anchor: CADID?, in part: PartEvaluation,
                              geometry: GeometryService) async throws -> (ResolvedFace, [DraftWall]) {
        let stock: PartEvaluation
        if let anchor {
            guard let prefix = part.historyPrefix(before: anchor) else {
                throw MCPFailure("Choose an existing history step for Draft Faces.")
            }
            stock = prefix
        } else {
            stock = part
        }
        let neutral = try planarFace(Arguments(values: args.object("neutral")), in: stock)
        let scene = neutral.body.scene
        let ordinals = try await geometry.draftWallOrdinals(of: scene.solid, neutral: neutral.key)
        let candidates = try ordinals.sorted().map { ordinal -> DraftWall in
            guard let key = scene.mesh.faceReferences[ordinal] else {
                throw MCPFailure("A wall has no persistent reference. Choose another neutral face.")
            }
            return DraftWall(reference: key, cylindrical: scene.mesh.cylindricalFaceKeys.contains(ordinal))
        }
        return (neutral, candidates)
    }

    func draftWalls(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let (neutral, candidates) = try await draftSupport(args, before: args.optional("beforeFeatureID"), in: part, geometry: geometry)
        let selector = ["body": neutral.body.id.description, "featureID": neutral.body.version.featureId.description,
                        "reference": neutral.key]
        let items = candidates.map { ["reference": $0.reference, "surface": $0.cylindrical ? "cylindrical" : "planar"] }
        return ["neutral": selector, "items": items, "total": items.count]
    }

    func draftFaces(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let replaceID: CADID? = try args.optional("replace")
        let (neutral, candidates) = try await draftSupport(args, before: replaceID, in: part, geometry: geometry)
        let eligible = candidates.map(\.reference)
        let all: Bool = try args.optional("allWalls") ?? false
        let selected: [String]? = try args.optional("walls")
        guard all != (selected != nil) else {
            throw MCPFailure("Choose allWalls true or provide wall references.")
        }
        let walls = selected ?? eligible
        guard !walls.isEmpty, Set(walls).count == walls.count, Set(walls).isSubset(of: Set(eligible)) else {
            throw MCPFailure("Choose distinct eligible walls from get_draft_walls.")
        }
        let degrees: Double = try args.required("angleDegrees")
        let parameters = try DraftParameters(angle: degrees * (.pi / 180))
        let formula: String? = try args.optional("angleFormula")
        let expressions: [FeatureExpression] = try formula.map {
            [.init(field: .amount, formula: try ParameterFormula($0, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))]
        } ?? []
        let target = neutral.body.version
        let inputs: [FeatureInput] = [.target(target), neutral.input] + walls.map { .face(target, $0) }
        let name: String? = try args.optional("name")
        if let replaceID {
            guard var feature = part.package.manifest.features.first(where: { $0.id == replaceID }),
                  feature.enabled, case .draft = feature.parameters, feature.inputs.first == .target(target) else {
                throw MCPFailure("Choose an active Draft Faces feature on its saved input body.")
            }
            feature.parameters = .draft(parameters)
            feature.inputs = inputs
            feature.expressions = expressions
            if let name { feature.name = name }
            return feature
        }
        return Feature(.draft(parameters), inputs: inputs, name: name, expressions: expressions,
                       componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }
}
