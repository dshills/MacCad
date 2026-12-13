import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let solidTarget: Object = [
        "revision": integer, "target": string, "featureID": string, "name": string
    ]

    static var booleanTool: Tool {
        var fields = solidTarget
        fields["operation"] = choice(BooleanOperation.allCases.map(\.rawValue))
        fields["tools"] = ["type": "array", "items": string, "minItems": 1,
                           "maxItems": Feature.booleanToolLimit, "uniqueItems": true] as Object
        fields["keepTools"] = boolean
        return tool("boolean", "Preview union, cut or intersect with ordered tool body IDs. The target keeps its ID. Tools are consumed unless keepTools is true. Apply or cancel the plan.",
                    fields, requiring: ["revision", "target", "operation", "tools"])
    }

    private static var supportFields: Object {
        var fields = solidTarget
        fields["plane"] = choice(DatumPlane.allCases.map(\.rawValue))
        fields["face"] = faceSelector
        return fields
    }

    static var splitBodyTool: Tool {
        var fields = supportFields
        fields["sketch"] = string
        fields["offset"] = number
        fields["offsetFormula"] = string
        fields["result"] = choice(BodySplitParameters.Result.allCases.map(\.rawValue))
        return tool("split_body", "Preview Split Body using exactly one datum plane, planar face or earlier sketch ID. Offset is signed along the normal in mm, default zero. Result defaults to both. Apply or cancel the plan.",
                    fields, requiring: ["revision", "target"])
    }

    static let patternFields: [String: ModelInputError.Field] = [
        "columns": .columns, "rows": .rows, "columnSpacing": .columnSpacing, "rowSpacing": .rowSpacing,
        "gridAngle": .gridAngle,
        "instances": .instances, "patternCenterX": .patternCenterX, "patternCenterY": .patternCenterY, "sweep": .sweep
    ]

    // The same stored angle drives a total circular sweep or a per-copy helical step.
    private static let helicalPatternFields: [String: ModelInputError.Field] = [
        "instances": .instances, "patternCenterX": .patternCenterX, "patternCenterY": .patternCenterY,
        "angleStepDegrees": .sweep, "axialStep": .axialStep
    ]

    private static let bodyPatternFormulas = modelingObject(
        patternFields.merging(helicalPatternFields, uniquingKeysWith: { current, _ in current }).mapValues { _ in string },
        requiring: [])

    private static let profileFields = patternFields.merging(["thinWallThickness": .thinWallThickness],
                                                            uniquingKeysWith: { _, value in value })

    static let revolveFields = profileFields.merging(["reverseAngle": .reverseAngle],
                                                    uniquingKeysWith: { _, value in value })

    static let extrusionFields: [String: ModelInputError.Field] = profileFields.merging([
        "startOffset": .startOffset, "endOffset": .endOffset,
        "reverseDepth": .reverseDistance, "draftAngle": .extrudeDraftAngle
    ], uniquingKeysWith: { _, value in value })

    static var fittedPartTool: Tool {
        let formulas = modelingObject(["clearance": string, "thickness": string], requiring: [])
        return tool("fitted_part", "Preview an open enclosure, L bracket or adapter sleeve around the local rectangular bounds of a source body. Clearance and thickness in mm. By default the new part follows the source. Use followsSource false to hold its pose. Use replace with a fitted feature ID to revise the fit.",
                    ["revision": integer, "source": string, "featureID": string, "replace": string,
                     "kind": choice(FittedPartKind.allCases.map(\.rawValue)), "name": string,
                     "clearance": number, "thickness": number, "followsSource": boolean, "formulas": formulas],
                    requiring: ["revision", "source", "kind", "clearance", "thickness"])
    }

    func fittedPart(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let source: CADID = try args.required("source")
        let expected: CADID? = try args.optional("featureID")
        let replaceID: CADID? = try args.optional("replace")
        let manifest = part.package.manifest
        let stock = replaceID.map { part.bodies(before: $0) } ?? part.bodies
        guard let body = stock.first(where: { $0.id == source }), expected == nil || expected == body.version.featureId else {
            throw MCPFailure("Choose a source version available at the fitted part's history step.")
        }
        let owner = manifest.componentOwner(ofBody: source)
        var prior: Feature?
        var saved: FittedPartParameters?
        if let replaceID {
            guard let feature = manifest.features.first(where: { $0.id == replaceID }), feature.enabled,
                  case .fittedPart(let fit) = feature.parameters,
                  manifest.componentOwner(ofFeature: feature.id) == owner else {
                throw MCPFailure("Choose a fitted feature and earlier stock in the same component.")
            }
            guard feature.expressions.isEmpty || args.values["formulas"] != nil else {
                throw MCPFailure("Include the fit formulas to keep, or explicitly pass an empty formulas object.")
            }
            prior = feature
            saved = fit
        }
        let follows: Bool = try args.optional("followsSource") ?? saved?.followsSource ?? true
        let fixed: FittedPartPlacement?
        if follows {
            fixed = nil
        } else if let placement = saved?.fixedPlacement {
            fixed = placement
        } else {
            let pose = replaceID.flatMap { part.fittedPartPlacement(for: $0) } ?? part.resolvedPlacement(for: body.version)
            let component = manifest.componentPlacement(owner).rigidPose
            fixed = FittedPartPlacement(component.inverse.composed(with: pose))
        }
        let fit = try FittedPartParameters(kind: args.required("kind"), clearance: args.required("clearance"),
                                           thickness: args.required("thickness"), followsSource: follows, fixedPlacement: fixed)
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let expressions = try formulas.sorted { $0.key < $1.key }.map { key, value -> FeatureExpression in
            let field: ModelInputError.Field = key == "clearance" ? .fitClearance : .amount
            return .init(field: field, formula: try ParameterFormula(value, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        }
        var feature = prior ?? Feature(.fittedPart(fit), inputs: [], componentID: owner)
        feature.inputs = [.target(body.version)]
        feature.parameters = .fittedPart(fit)
        feature.expressions = expressions
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }

    static var repeatFeatureTool: Tool {
        let formulas = modelingObject(["count": string, "spacing": string, "gridAngle": string, "centerX": string,
                                       "centerY": string, "sweep": string], requiring: [])
        return tool("repeat_feature", "Preview an associative repeat of a single-center Hole or fixed-depth Extrude Cut or single-stock Join. Source is the feature ID. Count includes the source. For linearX or linearY use signed spacing in mm and optionally angleDegrees or formulas.gridAngle relative to the chosen source-plane axis. For circular use center and sweepDegrees. Optionally replace a saved repeat by ID with a complete new layout. Review changes before Apply.",
                    ["revision": integer, "source": string, "replace": string, "name": string,
                     "arrangement": choice(FeatureRepeatParameters.Arrangement.allCases.map(\.rawValue)),
                     "count": integer, "spacing": number, "angleDegrees": gridAngleDegrees,
                     "center": ["type": "array", "items": number, "minItems": 2, "maxItems": 2],
                     "sweepDegrees": number, "formulas": formulas],
                    requiring: ["revision", "source", "arrangement", "count"])
    }

    func featureRepeat(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let sourceID: CADID = try args.required("source")
        let replaceID: CADID? = try args.optional("replace")
        let manifest = part.package.manifest
        guard let source = manifest.features.first(where: { $0.id == sourceID }), let mode = source.repeatSourceMode else {
            throw MCPFailure("Choose a single-center Hole or a fixed-depth Extrude Cut or single-stock Join.")
        }
        let targets = try part.repeatTargetVersions(source: sourceID, mode: mode, before: replaceID)
        let arrangement: FeatureRepeatParameters.Arrangement = try args.required("arrangement")
        let count: Int = try args.required("count")
        let fields: [String: ModelInputError.Field]
        let parameters: FeatureRepeatParameters
        switch arrangement {
        case .linearX, .linearY:
            guard args.values["center"] == nil, args.values["sweepDegrees"] == nil else {
                throw MCPFailure("Use spacing and an optional angleDegrees with a linear repeat.")
            }
            let degrees: Double = try args.optional("angleDegrees") ?? 0
            parameters = try .init(mode: mode, arrangement: arrangement, count: count, spacing: args.required("spacing"),
                                   gridAngle: degrees * (.pi / 180))
            fields = ["count": arrangement == .linearX ? .columns : .rows,
                      "spacing": arrangement == .linearX ? .columnSpacing : .rowSpacing,
                      "gridAngle": .gridAngle]
        case .circular:
            guard args.values["spacing"] == nil, args.values["angleDegrees"] == nil else {
                throw MCPFailure("A circular repeat takes a center and sweepDegrees.")
            }
            let degrees: Double = try args.required("sweepDegrees")
            parameters = try .init(mode: mode, arrangement: arrangement, count: count,
                                   center: point2(args, "center"), sweep: degrees * .pi / 180)
            fields = ["count": .instances, "centerX": .patternCenterX, "centerY": .patternCenterY, "sweep": .sweep]
        }
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let expressions = try formulas.sorted { $0.key < $1.key }.map { name, value -> FeatureExpression in
            guard let field = fields[name] else { throw MCPFailure("The \(name) formula does not apply to this repeat.") }
            return .init(field: field, formula: try ParameterFormula(value, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))
        }
        let inputs: [FeatureInput] = [.featureSource(sourceID)] + targets.map(FeatureInput.target)
        let name: String? = try args.optional("name")
        if let replaceID {
            guard var existing = manifest.features.first(where: { $0.id == replaceID }), existing.enabled,
                  case .repeatFeature(let saved) = existing.parameters, saved.mode == mode,
                  existing.repeatTargets.map(\.bodyId) == targets.map(\.bodyId) else {
                throw MCPFailure("Replace an enabled repeat of the same mode on the same stock.")
            }
            guard existing.expressions.isEmpty || args.values["formulas"] != nil else {
                throw MCPFailure("Include the formulas to retain or pass an empty formulas object to remove all repeat formulas.")
            }
            existing.inputs = inputs
            existing.parameters = .repeatFeature(parameters)
            existing.expressions = expressions
            if let name { existing.name = name }
            return existing
        }
        return Feature(.repeatFeature(parameters), inputs: inputs, name: name, expressions: expressions,
                       componentID: manifest.componentOwner(ofFeature: sourceID))
    }

    static var bodyMirrorTool: Tool {
        var fields = supportFields
        fields["offset"] = number
        fields["offsetFormula"] = string
        fields["result"] = choice(BodyCopyResult.allCases.map(\.rawValue))
        fields["replace"] = string
        return tool("body_mirror", "Preview Mirror Body across one datum plane or planar face. Signed offset in mm along its normal. Default newBody, or joinSource for connected halves. Use replace to redefine the plane and offset on the original source and result. Apply or cancel the plan.",
                    fields, requiring: ["revision", "target"])
    }

    static var editBodyPatternTool: Tool {
        tool("edit_body_pattern", "Preview a change to a saved Body Pattern by featureID, keeping its original source and support. Change keepOrientation on circles or helices, or result for any layout. Use omittedPositions with one-based row/column or instance addresses to skip copies, or [] to restore all. A replacement pattern resets omissions and dimension formulas. Without pattern, formulas update only the named dimensions. Use angleStepDegrees and axialStep formulas for per-copy helical steps, sweep for a circle's total angle. Bind a rectangular grid angle with formulas.gridAngle. A rectangular replacement turns off keepOrientation.",
             ["revision": integer, "featureID": string, "pattern": bodyPatternSelector, "keepOrientation": boolean, "omittedPositions": patternOmissions,
              "result": choice(BodyCopyResult.allCases.map(\.rawValue)),
              "formulas": bodyPatternFormulas], requiring: ["revision", "featureID"])
    }

    static var bodyPatternTool: Tool {
        var fields = supportFields
        fields["pattern"] = bodyPatternSelector
        fields["keepOrientation"] = boolean
        fields["omittedPositions"] = patternOmissions
        fields["result"] = choice(BodyCopyResult.allCases.map(\.rawValue))
        fields["formulas"] = bodyPatternFormulas
        return tool("body_pattern", "Preview a rectangular, circular or helical pattern of a solid on one datum plane or planar face. Counts include the source. Use omittedPositions with one-based row/column or instance addresses. Keep the source and at least one copy. Use pattern.angleDegrees or formulas.gridAngle to rotate a rectangular grid without turning the copies. A circle takes center, count and total sweepDegrees. A helix takes center, count, signed angleStepDegrees and signed axialStep in mm along the support normal per position. Use those same step names in formulas. Set keepOrientation true on circles or helices to orbit the source bounds center without rotating copies. Default newBody, or joinSource for overlapping copies.",
                    fields, requiring: ["revision", "target", "pattern"])
    }

    static var pointPatternTool: Tool {
        let count = BodyPointPatternParameters.countRange
        var fields = solidTarget
        fields["sketch"] = string
        fields["centers"] = ["type": "array", "items": string, "uniqueItems": true,
                             "minItems": count.lowerBound, "maxItems": count.upperBound] as Object
        fields["result"] = choice(BodyCopyResult.allCases.map(\.rawValue))
        fields["replace"] = string
        return tool("point_pattern", "Preview a linked body pattern at ordered sketch centers. Supply target, sketch and centers with 2–100 distinct point, circle or arc entity IDs. The first is the datum for the stationary source. Later centers translate copies by their displacement from the first, preserving orientation and offset. Default newBody returns copyBodyIDs in center order after the first. Use joinSource for connected copies. To edit, supply replace with the pattern feature ID. Keep the source and supply centers when changing sketches. Omitted fields retain their values.",
                    fields, requiring: ["revision"])
    }

    static var pathPatternTool: Tool {
        let position: Object = ["type": "integer", "minimum": 2, "maximum": CutPattern.maximumInstances]
        var fields = solidTarget
        fields["sketch"] = string
        fields["entity"] = string
        fields["connected"] = boolean
        fields["count"] = position
        fields["pitch"] = ["type": "number", "minimum": SketchParameters.pathDistanceRange.lowerBound] as Object
        fields["endPitch"] = ["type": ["number", "null"], "minimum": SketchParameters.pathDistanceRange.lowerBound] as Object
        fields["fit"] = boolean
        fields["keepOrientation"] = boolean
        fields["reverse"] = boolean
        fields["result"] = choice(BodyCopyResult.allCases.map(\.rawValue))
        fields["omittedInstances"] = ["type": "array", "items": position, "uniqueItems": true,
                                      "maxItems": CutPattern.maximumInstances - 1] as Object
        fields["formulas"] = modelingObject(["count": string, "pitch": string, "endPitch": string], requiring: [])
        fields["replace"] = string
        return tool("path_pattern", "Preview copies along a sketch line, arc, cubic spline or circle. Supply target, sketch, count (2–100 including the stationary source) and entity if multiple curves qualify. Set connected true to trace 2–16 unbranched segments. Default fit distributes positions along the path. Supply pitch in mm for fixed spacing. Add endPitch for linearly varying intervals from pitch to endPitch (count ≥ 3). Leave at least 0.001 mm before a closed seam. Bind count, pitch or endPitch in formulas. Set keepOrientation for translation only or reverse for backward travel. Skipped one-based positions in omittedInstances still consume distance. Default newBody, or joinSource for overlapping copies. To edit, supply replace with the pattern feature ID. Omitted fields retain values. Use endPitch null for fixed spacing, fit true to clear both pitches, connected true to retrace or false for one curve. Numeric values replace their own formulas unless resupplied.",
                    fields, requiring: ["revision"])
    }

    private func solidTarget(_ args: Arguments, in part: PartEvaluation) throws -> BodyVersion {
        let target = try activeBody(args.required("target"), in: part, authored: true).version
        if let expected: CADID = try args.optional("featureID"), expected != target.featureId {
            throw MCPFailure("The target body has changed. Read its current feature version.")
        }
        return target
    }

    func booleanFeature(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let target = try solidTarget(args, in: part)
        let ids: [CADID] = try args.required("tools")
        guard (1...Feature.booleanToolLimit).contains(ids.count), Set(ids).count == ids.count,
              !ids.contains(target.bodyId) else {
            throw MCPFailure("Choose distinct tool bodies other than the target.")
        }
        let tools = try ids.map { try activeBody($0, in: part, authored: true).version }
        return try Feature(.boolean(args.required("operation"), keepTool: args.optional("keepTools") ?? false),
                           inputs: [.target(target)] + tools.map(FeatureInput.tool), name: args.optional("name"),
                           componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    func splitBody(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let target = try solidTarget(args, in: part)
        guard ["plane", "face", "sketch"].filter({ args.values[$0] != nil }).count == 1 else {
            throw MCPFailure("Choose exactly one datum plane, planar face or sketch for Split Body.")
        }
        let support: FeatureInput
        if let plane: DatumPlane = try args.optional("plane") {
            support = .datum(plane)
        } else if let sketch: CADID = try args.optional("sketch") {
            guard part.sketches[sketch] != nil else { throw MCPFailure("Choose an earlier solved sketch.") }
            support = .profile(sketch)
        } else {
            support = try planarFace(Arguments(values: args.object("face")), in: part).input
        }
        let parameters = try BodySplitParameters(offset: args.optional("offset") ?? 0, result: args.optional("result") ?? .both)
        let formula: String? = try args.optional("offsetFormula")
        let expressions: [FeatureExpression] = try formula.map {
            [.init(field: .amount, formula: try ParameterFormula($0, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))]
        } ?? []
        return try Feature(.bodySplit(parameters), inputs: [.target(target), support], name: args.optional("name"),
                           expressions: expressions, componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    func bodyMirror(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let source: PartEvaluation
        var saved: Feature?
        if let id: CADID = try args.optional("replace") {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
                  feature.enabled, case .bodyMirror = feature.parameters,
                  let prefix = part.historyPrefix(before: id) else {
                throw MCPFailure("Choose an active Mirror Body feature to replace.")
            }
            source = prefix
            saved = feature
        } else {
            source = part
        }
        let target = try solidTarget(args, in: source)
        guard (args.values["plane"] != nil) != (args.values["face"] != nil) else {
            throw MCPFailure("Choose exactly one datum plane or planar face for Mirror Body.")
        }
        let support: FeatureInput
        if let plane: DatumPlane = try args.optional("plane") {
            support = .datum(plane)
        } else {
            support = try planarFace(Arguments(values: args.object("face")), in: source).input
        }
        let inputs: [FeatureInput] = [.target(target), support]
        let name: String? = try args.optional("name")
        let result: BodyCopyResult? = try args.optional("result")
        let offset: Double = try args.optional("offset") ?? 0
        let formula: String? = try args.optional("offsetFormula")
        let expressions: [FeatureExpression] = try formula.map {
            [.init(field: .amount, formula: try ParameterFormula($0, unit: .mm, locale: Locale(identifier: "en_US_POSIX")))]
        } ?? []
        if var feature = saved, case .bodyMirror(let original) = feature.parameters {
            guard feature.inputs.first == .target(target), result == nil || result == original.result else {
                throw MCPFailure("Keep the original mirror source and result mode.")
            }
            guard feature.expressions.isEmpty || formula != nil || args.values["offset"] != nil else {
                throw MCPFailure("Resend the mirror offset formula or specify a numeric offset to remove it.")
            }
            feature.parameters = .bodyMirror(try .init(offset: offset, result: original.result))
            feature.inputs = inputs
            feature.expressions = expressions
            if let name { feature.name = name }
            return feature
        }
        return Feature(.bodyMirror(try .init(offset: offset, result: result ?? .newBody)), inputs: inputs,
                       name: name, expressions: expressions, componentID: source.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    func bodyPattern(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let target = try solidTarget(args, in: part)
        guard (args.values["plane"] != nil) != (args.values["face"] != nil) else {
            throw MCPFailure("Choose exactly one datum plane or planar face for Body Pattern.")
        }
        guard let (pattern, axialStep) = try patternLayout(args, forBodies: true) else {
            throw MCPFailure("Choose a rectangular, circular or helical body pattern.")
        }
        let result: BodyCopyResult = try args.optional("result") ?? .newBody
        let fixed: Bool = try args.optional("keepOrientation") ?? false
        let omitted = try bodyPatternOmissions(args) ?? []
        var inputs: [FeatureInput] = [.target(target)]
        let parameters: Feature.Parameters
        if let plane: DatumPlane = try args.optional("plane") {
            parameters = .bodyPattern(try .init(plane: plane, pattern: pattern, result: result, keepOrientation: fixed,
                                                axialStep: axialStep, omittedPositions: omitted))
        } else {
            let face = try planarFace(Arguments(values: args.object("face")), in: part)
            let frame = try await geometry.patternFaceFrame(of: face.key, on: face.body.scene.solid)
            parameters = .bodyPattern(try .init(faceFrame: frame, pattern: pattern, result: result, keepOrientation: fixed,
                                                axialStep: axialStep, omittedPositions: omitted))
            inputs.append(face.input)
        }
        return try Feature(parameters, inputs: inputs, name: args.optional("name"),
                           expressions: dimensionExpressions(args, parameters: parameters,
                                                             fields: axialStep == nil ? Self.patternFields : Self.helicalPatternFields),
                           componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    private func bodyPatternOmissions(_ args: Arguments) throws -> Set<HolePatternPosition>? {
        guard let positions: [HolePatternPosition] = try args.optional("omittedPositions") else { return nil }
        let result = Set(positions)
        guard result.count == positions.count else { throw MCPFailure("Omit each body pattern position at most once.") }
        return result
    }

    private func sketchPatternSource<Layout>(_ args: Arguments, in part: PartEvaluation, label: String,
                                             parameters: (Feature.Parameters) -> Layout?) throws
        -> (BodyVersion, CADID, SketchDraft, (feature: Feature, parameters: Layout, sketch: CADID)?) {
        let source: PartEvaluation, target: BodyVersion
        let saved: (feature: Feature, parameters: Layout, sketch: CADID)?
        if let id: CADID = try args.optional("replace") {
            guard let feature = part.package.manifest.features.first(where: { $0.id == id }), feature.enabled,
                  let prior = parameters(feature.parameters),
                  case .target(let original)? = feature.inputs.first, case .profile(let sketch)? = feature.inputs.last,
                  let prefix = part.historyPrefix(before: id), prefix.active[original.bodyId] == original else {
                throw MCPFailure("Choose an enabled \(label) with an available source body.")
            }
            let requested: CADID? = try args.optional("target"), version: CADID? = try args.optional("featureID")
            guard requested == nil || requested == original.bodyId, version == nil || version == original.featureId else {
                throw MCPFailure("Keep the original \(label) source and feature version.")
            }
            source = prefix
            target = original
            saved = (feature, prior, sketch)
        } else {
            source = part
            target = try solidTarget(args, in: source)
            saved = nil
        }

        guard let sketch: CADID = try args.optional("sketch") ?? saved?.sketch,
              let layout = source.sketches[sketch] else {
            throw MCPFailure("Choose an earlier solved sketch for \(label).")
        }
        return (target, sketch, layout.solution.sketch, saved)
    }

    func pointPattern(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let (target, sketch, draft, saved) = try sketchPatternSource(args, in: part, label: "Sketch Point Pattern") {
            parameters -> BodyPointPatternParameters? in
            guard case .pointPattern(let p) = parameters else { return nil }
            return p
        }
        guard let centers: [CADID] = try args.optional("centers") ?? (saved?.sketch == sketch ? saved?.parameters.centers : nil) else {
            throw MCPFailure("Supply ordered point, circle or arc entity IDs from the selected sketch.")
        }
        let layout = try BodyPointPatternParameters(centers: centers, result: args.optional("result") ?? saved?.parameters.result ?? .newBody)
        _ = try layout.stationPoints(in: draft)
        let inputs: [FeatureInput] = [.target(target), .profile(sketch)]
        var feature = saved?.feature ?? Feature(.pointPattern(layout), inputs: inputs,
            componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
        feature.parameters = .pointPattern(layout)
        feature.inputs = inputs
        if layout.result == .newBody { feature.outputs.removeAll { $0.disposition == .update } }
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }

    func pathPattern(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let (target, sketch, draft, saved) = try sketchPatternSource(args, in: part, label: "Path Pattern") {
            parameters -> BodyPathPatternParameters? in
            guard case .pathPattern(let p) = parameters else { return nil }
            return p
        }
        let curves = draft.entities.filter(BodyPathPatternParameters.supports)
        let selected: CADID? = try args.optional("entity") ?? (saved?.sketch == sketch ? saved?.parameters.entity : nil)
        let entity: CADID
        if let selected {
            guard curves.contains(where: { $0.id == selected }) else {
                throw MCPFailure("Choose a profile line, arc, cubic spline or circle in the path sketch.")
            }
            entity = selected
        } else {
            guard curves.count == 1, let curve = curves.first else {
                throw MCPFailure("Supply entity to choose one profile line, arc, cubic spline or circle.")
            }
            entity = curve.id
        }

        let prior = saved?.parameters
        let continuation: [CADID]
        if let connected: Bool = try args.optional("connected") {
            continuation = connected ? try BodyPathPatternParameters.connectedContinuation(in: draft, startingAt: entity) : []
        } else if let saved, !saved.parameters.continuation.isEmpty {
            guard saved.sketch == sketch, saved.parameters.entity == entity else {
                throw MCPFailure("Set connected to true to trace the new path or false to use just that curve.")
            }
            continuation = saved.parameters.continuation
        } else {
            continuation = []
        }
        guard let count: Int = try args.optional("count") ?? prior?.count else {
            throw MCPFailure("Enter a count including the source.")
        }
        let fit: Bool? = try args.optional("fit")
        let requestedPitch: Double? = try args.optional("pitch")
        let requestedEndPitch: Double? = try args.nullable("endPitch")
        guard fit != true || (requestedPitch == nil && requestedEndPitch == nil) else {
            throw MCPFailure("Choose fit or explicit pitch values.")
        }
        let pitch = fit == true ? nil : requestedPitch ?? prior?.pitch
        let endPitch = fit == true ? nil : (args.values["endPitch"] == nil ? prior?.endPitch : requestedEndPitch)
        guard fit != false || pitch != nil else { throw MCPFailure("Supply pitch to set the spacing.") }
        let positions: [Int]? = try args.optional("omittedInstances")
        let omitted = positions.map(Set.init) ?? prior?.omittedInstances ?? []
        if let positions, positions.count != omitted.count { throw MCPFailure("Omit each path position at most once.") }
        let layout = try BodyPathPatternParameters(entity: entity, count: count,
            reverse: args.optional("reverse") ?? prior?.reverse ?? false,
            keepOrientation: args.optional("keepOrientation") ?? prior?.keepOrientation ?? false,
            result: args.optional("result") ?? prior?.result ?? .newBody, omittedInstances: omitted,
            continuation: continuation, pitch: pitch, endPitch: endPitch)
        let parameters = Feature.Parameters.pathPattern(layout)
        let inputs: [FeatureInput] = [.target(target), .profile(sketch)]
        var feature = saved?.feature ?? Feature(parameters, inputs: inputs,
            componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
        feature.parameters = parameters
        feature.inputs = inputs
        if layout.result == .newBody { feature.outputs.removeAll { $0.disposition == .update } }
        let bindings = try dimensionExpressions(args, parameters: parameters,
            fields: ["count": .instances, "pitch": .pathDistance, "endPitch": .pathEndPitch])
        let clear = args.values["formulas"] != nil && bindings.isEmpty
        var replaced = Set(bindings.map(\.field))
        if args.values["count"] != nil { replaced.insert(.instances) }
        if requestedPitch != nil || pitch == nil { replaced.insert(.pathDistance) }
        if requestedEndPitch != nil || endPitch == nil { replaced.insert(.pathEndPitch) }
        feature.expressions.removeAll { clear || replaced.contains($0.field) }
        feature.expressions += bindings
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }

    func dimensionExpressions(_ args: Arguments, parameters: Feature.Parameters,
                              fields: [String: ModelInputError.Field]) throws -> [FeatureExpression] {
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let active = Set(parameters.expressionFields.map(\.0))
        return try formulas.sorted { $0.key < $1.key }.map { name, value in
            guard let field = fields[name], active.contains(field) else {
                throw MCPFailure("The formula for \(name) requires an enabled dimension.")
            }
            return .init(field: field, formula: try sketchFormula(value))
        }
    }

    func replacingBodyPattern(_ args: Arguments, in part: PartEvaluation) throws -> (PartPackage, CADID) {
        var package = part.package
        let id: CADID = try args.required("featureID")
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id && $0.enabled }),
              case .bodyPattern(let prior) = package.manifest.features[index].parameters else {
            throw MCPFailure("Choose an enabled Body Pattern feature.")
        }
        var feature = package.manifest.features[index]
        let replacement = try patternLayout(args, forBodies: true)
        let (pattern, axialStep) = replacement ?? (prior.pattern, prior.axialStep)
        let omitted = try bodyPatternOmissions(args) ?? (replacement == nil ? prior.omittedPositions : [])
        let result: BodyCopyResult = try args.optional("result") ?? prior.result
        let parallel: Bool = if let fixed: Bool = try args.optional("keepOrientation") { fixed }
            else if case .circular = pattern { prior.keepOrientation }
            else { false }
        if let plane = prior.plane {
            feature.parameters = .bodyPattern(try .init(plane: plane, pattern: pattern, result: result, keepOrientation: parallel,
                                                        axialStep: axialStep, omittedPositions: omitted))
        } else if let frame = prior.faceFrame {
            feature.parameters = .bodyPattern(try .init(faceFrame: frame, pattern: pattern, result: result, keepOrientation: parallel,
                                                        axialStep: axialStep, omittedPositions: omitted))
        } else { throw MCPFailure("Repair the pattern plane before editing the layout.") }

        let updates = try dimensionExpressions(args, parameters: feature.parameters,
                                               fields: axialStep == nil ? Self.patternFields : Self.helicalPatternFields)
        let changed = Set(updates.map(\.field))
        feature.expressions.removeAll { replacement != nil || changed.contains($0.field) }
        feature.expressions += updates
        // Keep historical copies for later layout changes. A source update
        // is only valid while the feature is in Join Source mode.
        if result == .newBody { feature.outputs.removeAll { $0.disposition == .update } }
        guard feature != package.manifest.features[index] else { throw MCPFailure("Choose a change to this pattern.") }
        package.manifest.features[index] = feature
        return (package, id)
    }
}
