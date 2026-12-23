import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let solidTarget: Object = ["revision": integer, "target": string, "featureID": string, "name": string]
    private static let supportFields = solidTarget.merging(["plane": choice(DatumPlane.self), "face": faceSelector]) { $1 }

    static var booleanTool: Tool {
        tool("boolean", "Preview union, cut or intersect with ordered tool body IDs. Set partition true for exact cell selection and internal seam removal, useful for overlapping tools. Default uses direct operations with cell recovery on kernel failure. The target keeps its ID. Tools are consumed unless keepTools is true. Apply or cancel the plan.",
             solidTarget.merging(["operation": choice(BooleanOperation.self),
                                  "tools": array(string, min: 1, max: Feature.booleanToolLimit, unique: true), "keepTools": boolean, "partition": boolean]) { $1 },
             requiring: ["revision", "target", "operation", "tools"])
    }

    static var splitBodyTool: Tool {
        tool("split_body", "Preview Split Body using exactly one datum plane, planar face or earlier sketch ID. Offset is signed along the normal in mm, default zero. Result defaults to both. Apply or cancel the plan.",
             supportFields.merging(["sketch": string, "offset": number, "offsetFormula": string, "result": choice(BodySplitParameters.Result.self)]) { $1 },
             requiring: ["revision", "target"])
    }

    static let patternFields: [String: ModelInputError.Field] = [
        "columns": .columns, "rows": .rows, "columnSpacing": .columnSpacing, "rowSpacing": .rowSpacing,
        "gridAngle": .gridAngle, "instances": .instances, "patternCenterX": .patternCenterX,
        "patternCenterY": .patternCenterY, "sweep": .sweep
    ]

    // The same stored angle drives a total circular sweep or a per-copy helical step.
    private static let helicalPatternFields: [String: ModelInputError.Field] = [
        "instances": .instances, "patternCenterX": .patternCenterX, "patternCenterY": .patternCenterY,
        "angleStepDegrees": .sweep, "axialStep": .axialStep
    ]

    private static let bodyPatternFormulas = formulaObject(patternFields.merging(helicalPatternFields) { cur, _ in cur })
    private static let profileFields = patternFields.merging(["thinWallThickness": .thinWallThickness]) { $1 }
    static let revolveFields = profileFields.merging(["reverseAngle": .reverseAngle]) { $1 }
    static let extrusionFields: [String: ModelInputError.Field] = profileFields.merging([
        "startOffset": .startOffset, "endOffset": .endOffset, "reverseDepth": .reverseDistance, "draftAngle": .extrudeDraftAngle
    ]) { $1 }

    static var fittedPartTool: Tool {
        tool("fitted_part", "Preview an open enclosure, L bracket or adapter sleeve around the local rectangular bounds of a source body. Clearance and thickness in mm. By default the new part follows the source. Use followsSource false to hold its pose. Use replace with a fitted feature ID to revise the fit.",
             ["revision": integer, "source": string, "featureID": string, "replace": string,
              "kind": choice(FittedPartKind.self), "name": string, "clearance": number, "thickness": number,
              "followsSource": boolean, "formulas": formulaObject(["clearance", "thickness"])],
             requiring: ["revision", "source", "kind", "clearance", "thickness"])
    }

    func updatedFeature(_ existing: Feature?, _ parameters: Feature.Parameters, inputs: [FeatureInput],
                        expressions: [FeatureExpression] = [], args: Arguments, componentID: CADID?) throws -> Feature {
        var feature = existing ?? Feature(parameters, inputs: inputs, componentID: componentID)
        feature.parameters = parameters; feature.inputs = inputs; feature.expressions = expressions
        if let name: String = try args.optional("name") { feature.name = name }
        return feature
    }

    func replaceContext(_ args: Arguments, in part: PartEvaluation, message: String,
                        match: (Feature.Parameters) -> Bool) throws -> (source: PartEvaluation, saved: Feature?) {
        guard let id: CADID = try args.optional("replace") else { return (part, nil) }
        guard let feature = part.package.manifest.features.first(where: { $0.id == id }),
              feature.enabled, match(feature.parameters), let prefix = part.historyPrefix(before: id) else { throw MCPFailure(message) }
        return (prefix, feature)
    }

    func optionalExpression(_ args: Arguments, _ key: String, field: ModelInputError.Field = .amount) throws -> [FeatureExpression] {
        try (args.optional(key) as String?).map { [.init(field: field, formula: try sketchFormula($0))] } ?? []
    }

    func fittedPart(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let source: CADID = try args.required("source"), expected: CADID? = try args.optional("featureID")
        let replaceID: CADID? = try args.optional("replace"), manifest = part.package.manifest
        let stock = replaceID.map { part.bodies(before: $0) } ?? part.bodies
        guard let body = stock.first(where: { $0.id == source }), expected == nil || expected == body.version.featureId else {
            throw MCPFailure("Choose a source version available at the fitted part's history step.")
        }
        let owner = manifest.componentOwner(ofBody: source)
        var prior: Feature?, saved: FittedPartParameters?
        if let replaceID {
            guard let feature = manifest.features.first(where: { $0.id == replaceID }), feature.enabled,
                  case .fittedPart(let fit) = feature.parameters, manifest.componentOwner(ofFeature: feature.id) == owner else {
                throw MCPFailure("Choose a fitted feature and earlier stock in the same component.")
            }
            guard feature.expressions.isEmpty || args.has("formulas") else {
                throw MCPFailure("Include the fit formulas to keep, or explicitly pass an empty formulas object.")
            }
            prior = feature; saved = fit
        }
        let follows: Bool = try args.optional("followsSource") ?? saved?.followsSource ?? true
        let fixed: FittedPartPlacement? = follows ? nil : saved?.fixedPlacement ?? FittedPartPlacement(
            manifest.componentPlacement(owner).rigidPose.inverse.composed(
                with: replaceID.flatMap { part.fittedPartPlacement(for: $0) } ?? part.resolvedPlacement(for: body.version)))
        let fit = try FittedPartParameters(kind: args.required("kind"), clearance: args.required("clearance"),
                                           thickness: args.required("thickness"), followsSource: follows, fixedPlacement: fixed)
        let formulas: [String: String] = try args.optional("formulas") ?? [:]
        let expressions = try formulas.sorted { $0.key < $1.key }.map {
            FeatureExpression(field: $0.key == "clearance" ? .fitClearance : .amount, formula: try sketchFormula($0.value))
        }
        return try updatedFeature(prior, .fittedPart(fit), inputs: [.target(body.version)],
                                  expressions: expressions, args: args, componentID: owner)
    }

    static var repeatFeatureTool: Tool {
        tool("repeat_feature", "Preview an associative repeat of a single-center Hole or fixed-depth Extrude Cut or single-stock Join. Source is the feature ID. Count includes the source. For linearX or linearY use signed spacing in mm and optionally angleDegrees or formulas.gridAngle relative to the chosen source-plane axis. For circular use center and sweepDegrees. Optionally replace a saved repeat by ID with a complete new layout. Review changes before Apply.",
             ["revision": integer, "source": string, "replace": string, "name": string,
              "arrangement": choice(FeatureRepeatParameters.Arrangement.self), "count": integer, "spacing": number,
              "angleDegrees": gridAngleDegrees, "center": xy, "sweepDegrees": number,
              "formulas": formulaObject(["count", "spacing", "gridAngle", "centerX", "centerY", "sweep"])],
             requiring: ["revision", "source", "arrangement", "count"])
    }

    func featureRepeat(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let sourceID: CADID = try args.required("source"), replaceID: CADID? = try args.optional("replace"), manifest = part.package.manifest
        guard let source = manifest.features.first(where: { $0.id == sourceID }), let mode = source.repeatSourceMode else {
            throw MCPFailure("Choose a single-center Hole or a fixed-depth Extrude Cut or single-stock Join.")
        }
        let targets = try part.repeatTargetVersions(source: sourceID, mode: mode, before: replaceID)
        let arrangement: FeatureRepeatParameters.Arrangement = try args.required("arrangement"), count: Int = try args.required("count")
        let fields: [String: ModelInputError.Field], parameters: FeatureRepeatParameters
        switch arrangement {
        case .linearX, .linearY:
            guard !args.hasAny(["center", "sweepDegrees"]) else { throw MCPFailure("Use spacing and an optional angleDegrees with a linear repeat.") }
            parameters = try .init(mode: mode, arrangement: arrangement, count: count, spacing: args.required("spacing"),
                                   gridAngle: args.optionalRadians("angleDegrees") ?? 0)
            fields = ["count": arrangement == .linearX ? .columns : .rows,
                      "spacing": arrangement == .linearX ? .columnSpacing : .rowSpacing, "gridAngle": .gridAngle]
        case .circular:
            guard !args.hasAny(["spacing", "angleDegrees"]) else { throw MCPFailure("A circular repeat takes a center and sweepDegrees.") }
            parameters = try .init(mode: mode, arrangement: arrangement, count: count,
                                   center: point2(args, "center"), sweep: args.radians("sweepDegrees"))
            fields = ["count": .instances, "centerX": .patternCenterX, "centerY": .patternCenterY, "sweep": .sweep]
        }
        let expressions = try parseFormulas(args, fields: fields) { "The \($0) formula does not apply to this repeat." }
        var existing: Feature?
        if let replaceID {
            guard let prior = manifest.features.first(where: { $0.id == replaceID }), prior.enabled,
                  case .repeatFeature(let saved) = prior.parameters, saved.mode == mode,
                  prior.repeatTargets.map(\.bodyId) == targets.map(\.bodyId) else {
                throw MCPFailure("Replace an enabled repeat of the same mode on the same stock.")
            }
            guard prior.expressions.isEmpty || args.has("formulas") else {
                throw MCPFailure("Include the formulas to retain or pass an empty formulas object to remove all repeat formulas.")
            }
            existing = prior
        }
        return try updatedFeature(existing, .repeatFeature(parameters), inputs: [.featureSource(sourceID)] + targets.map(FeatureInput.target),
                                  expressions: expressions, args: args, componentID: manifest.componentOwner(ofFeature: sourceID))
    }

    static var bodyMirrorTool: Tool {
        tool("body_mirror", "Preview Mirror Body across one datum plane or planar face. Signed offset in mm along its normal. Default newBody, or joinSource for connected halves. Use replace to redefine the plane and offset on the original source and result. Apply or cancel the plan.",
             supportFields.merging(["offset": number, "offsetFormula": string, "result": choice(BodyCopyResult.self), "replace": string]) { $1 },
             requiring: ["revision", "target"])
    }

    static var editBodyPatternTool: Tool {
        tool("edit_body_pattern", "Preview a change to a saved Body Pattern by featureID, keeping its original source and support. Change keepOrientation on circles or helices, or result for any layout. Use omittedPositions with one-based row/column or instance addresses to skip copies, or [] to restore all. A replacement pattern resets omissions and dimension formulas. Without pattern, formulas update only the named dimensions. Use angleStepDegrees and axialStep formulas for per-copy helical steps, sweep for a circle's total angle. Bind a rectangular grid angle with formulas.gridAngle. A rectangular replacement turns off keepOrientation.",
             ["revision": integer, "featureID": string, "pattern": bodyPatternSelector, "keepOrientation": boolean,
              "omittedPositions": patternOmissions, "result": choice(BodyCopyResult.self), "formulas": bodyPatternFormulas],
             requiring: ["revision", "featureID"])
    }

    static var bodyPatternTool: Tool {
        tool("body_pattern", "Preview a rectangular, circular or helical pattern of a solid on one datum plane or planar face. Counts include the source. Use samePurchase only when new bodies belong to the same grouped purchase as the source, such as balls inside one bearing. Use omittedPositions with one-based row/column or instance addresses. Keep the source and at least one copy. Use pattern.angleDegrees or formulas.gridAngle to rotate a rectangular grid without turning the copies. A circle takes center, count and total sweepDegrees. A helix takes center, count, signed angleStepDegrees and signed axialStep in mm along the support normal per position. Use those same step names in formulas. Set keepOrientation true on circles or helices to orbit the source bounds center without rotating copies. Default newBody, or joinSource for overlapping copies.",
             supportFields.merging(["samePurchase": boolean, "pattern": bodyPatternSelector, "keepOrientation": boolean, "omittedPositions": patternOmissions,
                                    "result": choice(BodyCopyResult.self), "formulas": bodyPatternFormulas]) { $1 },
             requiring: ["revision", "target", "pattern"])
    }

    static var pointPatternTool: Tool {
        let count = BodyPointPatternParameters.countRange
        return tool("point_pattern", "Preview a linked body pattern at ordered sketch centers. Supply target, sketch and centers with 2–100 distinct point, circle or arc entity IDs. The first is the datum for the stationary source. Later centers translate copies by their displacement from the first, preserving orientation and offset. Default newBody returns copyBodyIDs in center order after the first. Use joinSource for connected copies. On creation, use samePurchase only for components within one grouped purchase. To edit, supply replace with the pattern feature ID. Keep the source and supply centers when changing sketches. Omitted fields retain their values.",
                    solidTarget.merging(["samePurchase": boolean, "sketch": string, "centers": array(string, min: count.lowerBound, max: count.upperBound, unique: true),
                                         "result": choice(BodyCopyResult.self), "replace": string]) { $1 },
                    requiring: ["revision"])
    }

    static var pathPatternTool: Tool {
        let position = intRange(2...CutPattern.maximumInstances), minPitch = SketchParameters.pathDistanceRange.lowerBound
        return tool("path_pattern", "Preview copies along a sketch line, arc, cubic spline or circle. Supply target, sketch, count (2–100 including the stationary source) and entity if multiple curves qualify. Set connected true to trace 2–16 unbranched segments. Default fit distributes positions along the path. Supply pitch in mm for fixed spacing. Add endPitch for linearly varying intervals from pitch to endPitch (count ≥ 3). Leave at least 0.001 mm before a closed seam. Bind count, pitch or endPitch in formulas. Set keepOrientation for translation only or reverse for backward travel. Skipped one-based positions in omittedInstances still consume distance. Default newBody, or joinSource for overlapping copies. To edit, supply replace with the pattern feature ID. Omitted fields retain values. Use endPitch null for fixed spacing, fit true to clear both pitches, connected true to retrace or false for one curve. Numeric values replace their own formulas unless resupplied.",
                    solidTarget.merging([
                        "sketch": string, "entity": string, "connected": boolean, "count": position, "pitch": numMin(minPitch),
                        "endPitch": ["type": ["number", "null"], "minimum": minPitch] as Object, "fit": boolean,
                        "keepOrientation": boolean, "reverse": boolean, "result": choice(BodyCopyResult.self),
                        "omittedInstances": array(position, max: CutPattern.maximumInstances - 1, unique: true),
                        "formulas": formulaObject(["count", "pitch", "endPitch"]), "replace": string
                    ]) { $1 },
                    requiring: ["revision"])
    }

    private func solidTarget(_ args: Arguments, in part: PartEvaluation) throws -> BodyVersion {
        let target = try activeBody(args.required("target"), in: part, authored: true).version
        if let expected: CADID = try args.optional("featureID"), expected != target.featureId {
            throw MCPFailure("The target body has changed. Read its current feature version.")
        }
        return target
    }

    func booleanFeature(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let target = try solidTarget(args, in: part), ids: [CADID] = try args.required("tools")
        guard (1...Feature.booleanToolLimit).contains(ids.count), Set(ids).count == ids.count, !ids.contains(target.bodyId) else {
            throw MCPFailure("Choose distinct tool bodies other than the target.")
        }
        let tools = try ids.map { try activeBody($0, in: part, authored: true).version }
        return try Feature(.boolean(args.required("operation"), keepTool: args.optional("keepTools") ?? false,
                                    partition: args.optional("partition") ?? false),
                           inputs: [.target(target)] + tools.map(FeatureInput.tool), name: args.optional("name"),
                           componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    func splitBody(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let target = try solidTarget(args, in: part)
        guard ["plane", "face", "sketch"].filter(args.has).count == 1 else {
            throw MCPFailure("Choose exactly one datum plane, planar face or sketch for Split Body.")
        }
        let support: FeatureInput
        if let plane: DatumPlane = try args.optional("plane") { support = .datum(plane) }
        else if let sketch: CADID = try args.optional("sketch") {
            guard part.sketches[sketch] != nil else { throw MCPFailure("Choose an earlier solved sketch.") }
            support = .profile(sketch)
        } else { support = try planarFace(args.sub("face"), in: part).input }
        let parameters = try BodySplitParameters(offset: args.optional("offset") ?? 0, result: args.optional("result") ?? .both)
        return try Feature(.bodySplit(parameters), inputs: [.target(target), support], name: args.optional("name"),
                           expressions: optionalExpression(args, "offsetFormula"),
                           componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    func bodyMirror(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let (source, saved) = try replaceContext(args, in: part, message: "Choose an active Mirror Body feature to replace.") {
            if case .bodyMirror = $0 { true } else { false }
        }
        let target = try solidTarget(args, in: source)
        guard args.has("plane") != args.has("face") else { throw MCPFailure("Choose exactly one datum plane or planar face for Mirror Body.") }
        let support: FeatureInput = if let plane: DatumPlane = try args.optional("plane") { .datum(plane) }
            else { try planarFace(args.sub("face"), in: source).input }
        let result: BodyCopyResult? = try args.optional("result"), offset: Double = try args.optional("offset") ?? 0
        let expressions = try optionalExpression(args, "offsetFormula")
        var resolvedResult = result ?? .newBody
        if let feature = saved, case .bodyMirror(let original) = feature.parameters {
            guard feature.inputs.first == .target(target), result == nil || result == original.result else {
                throw MCPFailure("Keep the original mirror source and result mode.")
            }
            guard feature.expressions.isEmpty || !expressions.isEmpty || args.has("offset") else {
                throw MCPFailure("Resend the mirror offset formula or specify a numeric offset to remove it.")
            }
            resolvedResult = original.result
        }
        return try updatedFeature(saved, .bodyMirror(try .init(offset: offset, result: resolvedResult)),
                                  inputs: [.target(target), support], expressions: expressions, args: args,
                                  componentID: source.package.manifest.componentOwner(ofFeature: target.featureId))
    }

    private func bodyPatternParameters(plane: DatumPlane?, faceFrame: SketchFrame?, pattern: CutPattern, result: BodyCopyResult,
                                       keepOrientation: Bool, axialStep: Double?, omitted: Set<HolePatternPosition>, samePurchase: Bool) throws -> Feature.Parameters {
        if let plane {
            return .bodyPattern(try .init(plane: plane, pattern: pattern, result: result, keepOrientation: keepOrientation,
                                          axialStep: axialStep, omittedPositions: omitted, samePurchase: samePurchase))
        }
        if let faceFrame {
            return .bodyPattern(try .init(faceFrame: faceFrame, pattern: pattern, result: result, keepOrientation: keepOrientation,
                                          axialStep: axialStep, omittedPositions: omitted, samePurchase: samePurchase))
        }
        throw MCPFailure("Repair the pattern plane before editing the layout.")
    }

    private func sharedPurchase(_ args: Arguments, target: BodyVersion, in part: PartEvaluation) throws -> Bool {
        guard try args.optional("samePurchase") ?? false else { return false }
        let mode: BodyCopyResult = try args.optional("result") ?? .newBody
        guard mode == .newBody, part.package.manifest.bodies.first(where: { $0.id == target.bodyId })?.procurement?.group != nil else {
            throw MCPFailure("Same purchase requires a grouped purchased body and a new-body pattern.")
        }
        return true
    }

    func bodyPattern(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws -> Feature {
        let target = try solidTarget(args, in: part)
        guard args.has("plane") != args.has("face") else { throw MCPFailure("Choose exactly one datum plane or planar face for Body Pattern.") }
        guard let (pattern, axialStep) = try patternLayout(args, forBodies: true) else {
            throw MCPFailure("Choose a rectangular, circular or helical body pattern.")
        }
        let plane: DatumPlane? = try args.optional("plane")
        var inputs: [FeatureInput] = [.target(target)], faceFrame: SketchFrame?
        if plane == nil {
            let face = try planarFace(args.sub("face"), in: part)
            faceFrame = try await geometry.patternFaceFrame(of: face.key, on: face.body.scene.solid)
            inputs.append(face.input)
        }
        let samePurchase = try sharedPurchase(args, target: target, in: part)
        let parameters = try bodyPatternParameters(plane: plane, faceFrame: faceFrame, pattern: pattern,
            result: args.optional("result") ?? .newBody, keepOrientation: args.optional("keepOrientation") ?? false,
            axialStep: axialStep, omitted: bodyPatternOmissions(args) ?? [], samePurchase: samePurchase)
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
        let source: PartEvaluation, target: BodyVersion, saved: (feature: Feature, parameters: Layout, sketch: CADID)?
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
            source = prefix; target = original; saved = (feature, prior, sketch)
        } else { source = part; target = try solidTarget(args, in: source); saved = nil }
        guard let sketch: CADID = try args.optional("sketch") ?? saved?.sketch, let layout = source.sketches[sketch] else {
            throw MCPFailure("Choose an earlier solved sketch for \(label).")
        }
        return (target, sketch, layout.solution.sketch, saved)
    }

    private func finalizePattern(_ saved: Feature?, _ parameters: Feature.Parameters, target: BodyVersion, sketch: CADID,
                                 result: BodyCopyResult, expressions: [FeatureExpression] = [], args: Arguments,
                                 in part: PartEvaluation) throws -> Feature {
        var feature = try updatedFeature(saved, parameters, inputs: [.target(target), .profile(sketch)], expressions: expressions,
                                         args: args, componentID: part.package.manifest.componentOwner(ofFeature: target.featureId))
        if result == .newBody { feature.outputs.removeAll { $0.disposition == .update } }
        return feature
    }

    func pointPattern(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let (target, sketch, draft, saved) = try sketchPatternSource(args, in: part, label: "Sketch Point Pattern") {
            if case .pointPattern(let p) = $0 { p } else { nil }
        }
        guard let centers: [CADID] = try args.optional("centers") ?? (saved?.sketch == sketch ? saved?.parameters.centers : nil) else {
            throw MCPFailure("Supply ordered point, circle or arc entity IDs from the selected sketch.")
        }
        if saved != nil && args.has("samePurchase") { throw MCPFailure("Set samePurchase only when creating a pattern.") }
        let layout = try BodyPointPatternParameters(centers: centers, result: args.optional("result") ?? saved?.parameters.result ?? .newBody,
                                                   samePurchase: saved?.parameters.samePurchase ?? sharedPurchase(args, target: target, in: part))
        _ = try layout.stationPoints(in: draft)
        return try finalizePattern(saved?.feature, .pointPattern(layout), target: target, sketch: sketch, result: layout.result,
                                   expressions: saved?.feature.expressions ?? [], args: args, in: part)
    }

    func pathPattern(_ args: Arguments, in part: PartEvaluation) throws -> Feature {
        let (target, sketch, draft, saved) = try sketchPatternSource(args, in: part, label: "Path Pattern") {
            if case .pathPattern(let p) = $0 { p } else { nil }
        }
        let curves = draft.entities.filter(BodyPathPatternParameters.supports), entity: CADID
        if let selected: CADID = try args.optional("entity") ?? (saved?.sketch == sketch ? saved?.parameters.entity : nil) {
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
        let prior = saved?.parameters, continuation: [CADID]
        if let connected: Bool = try args.optional("connected") {
            continuation = connected ? try BodyPathPatternParameters.connectedContinuation(in: draft, startingAt: entity) : []
        } else if let saved, !saved.parameters.continuation.isEmpty {
            guard saved.sketch == sketch, saved.parameters.entity == entity else {
                throw MCPFailure("Set connected to true to trace the new path or false to use just that curve.")
            }
            continuation = saved.parameters.continuation
        } else { continuation = [] }
        guard let count: Int = try args.optional("count") ?? prior?.count else { throw MCPFailure("Enter a count including the source.") }
        let fit: Bool? = try args.optional("fit"), requestedPitch: Double? = try args.optional("pitch"), requestedEndPitch: Double? = try args.nullable("endPitch")
        guard fit != true || (requestedPitch == nil && requestedEndPitch == nil) else { throw MCPFailure("Choose fit or explicit pitch values.") }
        let pitch = fit == true ? nil : requestedPitch ?? prior?.pitch
        let endPitch = fit == true ? nil : (args.has("endPitch") ? requestedEndPitch : prior?.endPitch)
        guard fit != false || pitch != nil else { throw MCPFailure("Supply pitch to set the spacing.") }
        let positions: [Int]? = try args.optional("omittedInstances"), omitted = positions.map(Set.init) ?? prior?.omittedInstances ?? []
        if let positions, positions.count != omitted.count { throw MCPFailure("Omit each path position at most once.") }
        let layout = try BodyPathPatternParameters(entity: entity, count: count,
            reverse: args.optional("reverse") ?? prior?.reverse ?? false, keepOrientation: args.optional("keepOrientation") ?? prior?.keepOrientation ?? false,
            result: args.optional("result") ?? prior?.result ?? .newBody, omittedInstances: omitted, continuation: continuation, pitch: pitch, endPitch: endPitch)
        let parameters = Feature.Parameters.pathPattern(layout)
        let bindings = try dimensionExpressions(args, parameters: parameters, fields: ["count": .instances, "pitch": .pathDistance, "endPitch": .pathEndPitch])
        var expressions = saved?.feature.expressions ?? [], replaced = Set(bindings.map(\.field))
        if args.has("count") { replaced.insert(.instances) }
        if requestedPitch != nil || pitch == nil { replaced.insert(.pathDistance) }
        if requestedEndPitch != nil || endPitch == nil { replaced.insert(.pathEndPitch) }
        expressions.removeAll { (args.has("formulas") && bindings.isEmpty) || replaced.contains($0.field) }
        return try finalizePattern(saved?.feature, parameters, target: target, sketch: sketch, result: layout.result,
                                   expressions: expressions + bindings, args: args, in: part)
    }

    func dimensionExpressions(_ args: Arguments, parameters: Feature.Parameters,
                              fields: [String: ModelInputError.Field]) throws -> [FeatureExpression] {
        try parseFormulas(args, fields: fields, active: Set(parameters.expressionFields.map(\.0))) {
            "The formula for \($0) requires an enabled dimension."
        }
    }

    func replacingBodyPattern(_ args: Arguments, in part: PartEvaluation) throws -> (PartPackage, CADID) {
        var package = part.package, id: CADID = try args.required("featureID")
        guard let index = package.manifest.features.firstIndex(where: { $0.id == id && $0.enabled }),
              case .bodyPattern(let prior) = package.manifest.features[index].parameters else {
            throw MCPFailure("Choose an enabled Body Pattern feature.")
        }
        var feature = package.manifest.features[index]
        let replacement = try patternLayout(args, forBodies: true), (pattern, axialStep) = replacement ?? (prior.pattern, prior.axialStep)
        let result: BodyCopyResult = try args.optional("result") ?? prior.result
        let parallel: Bool = if let fixed: Bool = try args.optional("keepOrientation") { fixed }
            else if case .circular = pattern { prior.keepOrientation } else { false }
        feature.parameters = try bodyPatternParameters(plane: prior.plane, faceFrame: prior.faceFrame, pattern: pattern, result: result,
            keepOrientation: parallel, axialStep: axialStep, omitted: bodyPatternOmissions(args) ?? (replacement == nil ? prior.omittedPositions : []),
            samePurchase: prior.samePurchase)
        let updates = try dimensionExpressions(args, parameters: feature.parameters,
                                               fields: axialStep == nil ? Self.patternFields : Self.helicalPatternFields)
        let changed = Set(updates.map(\.field))
        feature.expressions.removeAll { replacement != nil || changed.contains($0.field) }
        feature.expressions += updates
        if result == .newBody { feature.outputs.removeAll { $0.disposition == .update } }
        guard feature != package.manifest.features[index] else { throw MCPFailure("Choose a change to this pattern.") }
        package.manifest.features[index] = feature
        return (package, id)
    }
}
