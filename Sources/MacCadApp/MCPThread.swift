import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let threadDimensions: [String: ModelInputError.Field] = [
        "nominalDiameter": .threadDiameter, "pitch": .threadPitch, "length": .threadLength, "startOffset": .threadStartOffset
    ]

    static var threadRimsTool: Tool {
        let wall = modelingObject(["body": string, "featureID": string, "reference": string],
                                  requiring: ["body", "featureID", "reference"])
        return tool("get_thread_rims", "List the native start rims of a cylindrical wall. Pass wall as an authored face selector from get_topology. For a saved thread pass its ID as beforeFeatureID. Centers and directions are in authored coordinates. Size matches are based on stock diameter only.",
                    ["wall": wall, "beforeFeatureID": string], requiring: ["wall"], readOnly: true)
    }

    static var threadTool: Tool {
        let support = modelingObject(["body": string, "featureID": string, "wall": string, "rim": string],
                                     requiring: ["body", "featureID", "wall", "rim"])
        return tool("thread", "Preview a modeled internal or external thread. Use a selector from get_thread_rims, length in mm, and either a catalog size or custom nominalDiameter and pitch. Catalog or left-hand threads use entry relief. Supply startOffset (even zero) to enable relief on custom right-hand threads. Pass replace with a thread feature ID to edit at that history step.",
                    ["revision": integer, "support": support, "name": string, "replace": string,
                     "length": number, "size": choice(HolePreset.Size.allCases.map(\.rawValue)),
                     "nominalDiameter": number, "pitch": number, "hand": choice(ThreadParameters.Hand.allCases.map(\.rawValue)),
                     "startOffset": number, "formulas": modelingObject(threadDimensions.mapValues { _ in string }, requiring: [])],
                    requiring: ["revision", "support", "length"])
    }

    private func threadStock(_ selection: Arguments, before anchor: CADID?, in part: PartEvaluation) throws -> EvaluatedBody {
        let id: CADID = try selection.required("body"), producer: CADID = try selection.required("featureID")
        if let anchor, !part.package.manifest.features.contains(where: { $0.id == anchor }) {
            throw MCPFailure("Choose an existing feature as the history boundary.")
        }
        let stock = anchor.map { part.bodies(before: $0) } ?? part.bodies
        guard let body = stock.first(where: { $0.id == id && $0.version.featureId == producer }) else {
            throw MCPFailure("The body version is unavailable at this step. Refresh its thread rims.")
        }
        return body
    }

    func threadRims(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Object {
        let wall = Arguments(values: try args.object("wall"))
        let body = try threadStock(wall, before: args.optional("beforeFeatureID"), in: part)
        let key: String = try wall.required("reference")
        let mesh = body.scene.mesh
        guard mesh.cylindricalFaceKeys.contains(where: { mesh.faceReferences[$0] == key }) else {
            throw MCPFailure("Choose a cylindrical wall on the selected body.")
        }
        let solid = body.scene.solid
        let ordinals = try await geometry.threadRims(solid, wall: key)
        var items: [Object] = []
        for ordinal in ordinals.sorted() {
            try Task.checkCancellation()
            guard let rim = mesh.edgeReferences[ordinal] else { continue }
            let support = try await geometry.threadSupport(solid, wall: key, start: rim)
            let selector = ["body": body.id.description, "featureID": body.version.featureId.description, "wall": key, "rim": rim]
            let matches = HolePreset.Size.allCases.filter { size in
                let diameter = support.isInternal ? HolePreset(size: size, kind: .tapDrill).diameter : size.nominalDiameter
                return abs(diameter - support.stockDiameter) < 1e-6
            }
            items.append(["selector": selector, "centerMM": vector(support.startCenter), "inward": vector(support.inward),
                          "isInternal": support.isInternal, "stockDiameterMM": support.stockDiameter,
                          "availableLengthMM": support.availableLength, "matchingSizes": matches.map(\.rawValue)])
        }
        return ["items": items, "total": items.count]
    }

    func threadFeature(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let selection = Arguments(values: try args.object("support"))
        let replaceID: CADID? = try args.optional("replace")
        let body = try threadStock(selection, before: replaceID, in: part)
        let wall: String = try selection.required("wall"), rim: String = try selection.required("rim")
        let hand: ThreadParameters.Hand = try args.optional("hand") ?? .right
        let offset: Double? = try args.optional("startOffset")
        let length: Double = try args.required("length")
        let parameters: ThreadParameters
        if let size: HolePreset.Size = try args.optional("size") {
            guard args.values["nominalDiameter"] == nil, args.values["pitch"] == nil else {
                throw MCPFailure("Choose a catalog size or custom dimensions.")
            }
            parameters = try .init(size: size, length: length, hand: hand, startOffset: offset ?? 0)
        } else {
            parameters = try .init(nominalDiameter: args.required("nominalDiameter"), pitch: args.required("pitch"),
                                   length: length, hand: hand, startOffset: offset ?? (hand == .left ? 0 : nil))
        }
        let definition = Feature.Parameters.thread(parameters)
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let active = Set(definition.expressionFields.map(\.0))
        let expressions = try formulas.sorted { $0.key < $1.key }.map { key, value -> FeatureExpression in
            guard let field = Self.threadDimensions[key], active.contains(field) else {
                throw MCPFailure("The \(key) formula needs an editable thread dimension.")
            }
            return .init(field: field, formula: try ParameterFormula(value, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        }
        var feature: Feature
        if let replaceID {
            guard let prior = part.package.manifest.features.first(where: { $0.id == replaceID }),
                  prior.enabled, case .thread = prior.parameters, case .target(let target)? = prior.inputs.first,
                  target.bodyId == body.id else { throw MCPFailure("Choose an enabled Thread on this body.") }
            guard prior.expressions.isEmpty || args.values["formulas"] != nil else {
                throw MCPFailure("Resend the formulas to keep or pass an empty formulas object to clear them.")
            }
            feature = prior
        } else {
            feature = Feature(definition, inputs: [], componentID: part.package.manifest.componentOwner(ofBody: body.id))
        }
        feature.inputs = [.target(body.version), .face(body.version, wall), .edge(body.version, rim)]
        feature.parameters = definition
        feature.expressions = expressions
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }
}
