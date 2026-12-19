import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    enum SketchValidation { case closingEdge(CADID), pasted(Set<CADID>), resize(SketchRectangleChange) }

    private enum SavedSketchEdit: String, CaseIterable, Decodable {
        case fullyDefine, setDimension, setConstruction, addConstraint, removeConstraint, deleteEntities
        case projectFaceBoundary, replaceFaceBoundary, projectEdge, replaceEdge, detachProjections
        case rectangularPattern, circularPattern, detachPattern, removePattern
        case mirror, replaceMirrorAxis, detachMirror, removeMirror
        case offsetOutline, editOutline, detachOutline, removeOutline
        case translate, rotate, scale, filletCorner, chamferCorner
        case resizeRectangle, trim, extend, closeGap, addGeometry, addProfile, copyGeometry

        private static let fieldMap: [Self: Set<String>] = [
            .fullyDefine: ["inferRelations"], .setDimension: ["constraint", "field", "value", "formula"], .setConstruction: ["entity", "construction"],
            .addConstraint: ["definition"], .removeConstraint: ["constraint"], .closeGap: [],
            .deleteEntities: ["entities"], .detachProjections: ["entities"],
            .rectangularPattern: ["entities", "patternID", "layout"], .circularPattern: ["entities", "patternID", "layout"],
            .detachPattern: ["patternID"], .removePattern: ["patternID"], .addProfile: ["profile"], .addGeometry: ["geometry"],
            .copyGeometry: ["entities", "sourceSketch", "translationMM"], .resizeRectangle: ["entity", "widthMM", "heightMM"],
            .trim: ["entity", "nearMM"], .extend: ["entity", "endpoint"], .filletCorner: ["entities", "radius"],
            .chamferCorner: ["entities", "firstSetback", "secondSetback"], .translate: ["entities", "translationMM"],
            .rotate: ["entities", "pivotMM", "angleDegrees"], .scale: ["entities", "pivotMM", "factor"],
            .offsetOutline: ["entity", "distance", "outward", "linked"], .editOutline: ["outlineID", "distance", "outward"],
            .detachOutline: ["outlineID"], .removeOutline: ["outlineID"], .mirror: ["entities", "axis", "linked"],
            .replaceMirrorAxis: ["mirrorID", "axis"], .detachMirror: ["mirrorID"], .removeMirror: ["mirrorID"],
            .projectEdge: ["edge", "construction", "id"], .replaceEdge: ["edge", "entity"],
            .projectFaceBoundary: ["face", "construction"], .replaceFaceBoundary: ["face", "entities"]
        ]
        var fields: Set<String> { Self.fieldMap[self] ?? [] }
    }

    private enum SavedSketchDimension: String, CaseIterable, Decodable { case scalar, x, y }

    nonisolated static func sketchLayoutKey(_ field: SketchPatternDimension) -> String {
        field == .gridAngle ? "angleDegrees" : field.rawValue
    }

    static var sketchEditsTool: Tool {
        let layoutFields = Dictionary(uniqueKeysWithValues: SketchPatternDimension.allCases.map { (sketchLayoutKey($0), modelDimension) })
        let edit = modelingObject([
            "sourceSketch": string, "translationMM": xy, "pivotMM": xy, "angleDegrees": number, "factor": number,
            "edge": topologySelector, "id": string, "profile": precisionProfileDefinition,
            "geometry": array(sketchEntityDefinition, min: 1), "widthMM": number, "heightMM": number,
            "nearMM": xy, "endpoint": choice(["start", "end"]),
            "radius": modelDimension, "firstSetback": modelDimension, "secondSetback": modelDimension,
            "distance": modelDimension, "outward": boolean, "outlineID": string, "mirrorID": string, "axis": string,
            "linked": boolean, "patternID": string, "layout": modelingObject(layoutFields, requiring: []),
            "type": choice(SavedSketchEdit.self), "constraint": string, "field": choice(SavedSketchDimension.self),
            "value": number, "formula": string, "entity": string, "construction": boolean,
            "inferRelations": boolean, "face": faceSelector, "definition": sketchConstraintDefinition, "entities": uniqueStrings
        ], requiring: ["type"])
        return tool("edit_sketch_geometry", "Stage an edit to a solved sketch by stable identity. Use fullyDefine alone to close remaining freedom with editable dimensions and exact geometric relations (inferRelations defaults true). Preview via get_sketch list suggestions. Use addProfile with one profile as in create_sketch_geometry. Use copyGeometry alone with entities and translationMM [dx,dy] in local coordinates. Optional sourceSketch selects another solved sketch in this document. Inspect copy for new IDs, retained formulas and detached links. Use addGeometry with a geometry array of named curves or points. Reference new aliases or existing IDs in later addConstraint edits. Set a driving dimension or construction flag, add or remove a constraint, or delete entities with their dependent sketch geometry. Use projectEdge with alias id, edge {body,featureID,reference} from get_topology beforeFeatureID and optional construction. Use replaceEdge with entity and edge. Use projectFaceBoundary with face and optional construction, replaceFaceBoundary with face and linked entities, or detachProjections with linked entities. For rectangularPattern supply layout {columns,rows,columnSpacing,rowSpacing} with optional angleDegrees (−360 to 360). Positive angles turn the signed spacing directions counterclockwise from sketch +X while each copy retains the source orientation. Omit angleDegrees for zero on creation or to retain the current angle and binding on edits. Set 0 to clear the angle formula. For circularPattern use {instances,centerX,centerY,sweep}. Use numbers in mm and degrees or formula strings. Counts include the original. Select source entities for creation or patternID to replace a layout. detachPattern keeps copies and removePattern drops them. Use mirror with entities and a line axis, linked by default. Use mirrorID to replaceMirrorAxis, detachMirror or removeMirror. Use offsetOutline with a boundary entity, distance and outward flag, linked by default. Use outlineID to editOutline, detachOutline or removeOutline. To transform entities use translate with translationMM, rotate with angleDegrees or scale with factor. Rotation and scaling accept pivotMM in sketch coordinates, default [0,0]. Pick two meeting lines in entities. Use filletCorner with radius or chamferCorner with firstSetback and optional secondSetback. Use trim with entity and nearMM on a span, extend with entity and endpoint. Use resizeRectangle alone with widthMM and heightMM and an optional edge entity to disambiguate the rectangle. Use closeGap as the only edit to add the missing straight edge of one open line/arc chain. Check corners and spanEdits for released constraints before Apply.",
                    ["revision": integer, "sketch": string, "edits": array(edit, min: 1)], requiring: ["revision", "sketch", "edits"])
    }

    func sketchEdits(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws
        -> (feature: Feature, relationProfileBaseline: SketchDraft?, validation: SketchValidation?, receipt: Object) {
        let id: CADID = try args.required("sketch"), manifest = part.package.manifest
        guard let original = manifest.features.first(where: { $0.id == id }), original.enabled,
              case .sketch(let parameters) = original.parameters, let solved = part.sketches[id] else {
            throw MCPFailure("Choose an enabled sketch with a valid solution.")
        }
        guard let edits = try args.array("edits") as? [Object], !edits.isEmpty else { throw MCPFailure("Supply at least one sketch edit.") }
        func bindings(of feature: Feature) -> [SketchDimensionField: ParameterFormula] {
            Dictionary(uniqueKeysWithValues: feature.expressions.compactMap { if case .sketchDimension(let f) = $0.field { (f, $0.formula) } else { nil } })
        }
        func idMap(_ pairs: [CADID: CADID]) -> [String: String] {
            Dictionary(uniqueKeysWithValues: pairs.map { ($0.key.description, $0.value.description) })
        }
        func distinctEntities(_ change: Arguments, message: String) throws -> ([CADID], Set<CADID>) {
            let ids: [CADID] = try change.required("entities"), set = Set(ids)
            guard !ids.isEmpty, set.count == ids.count else { throw MCPFailure(message) }
            return (ids, set)
        }
        var inputs = original.inputs, worldIDs = parameters.worldProjectedEdgeIDs, projected = Set(inputs.projectedEntityIDs)
        func dropProjected(_ ids: Set<CADID>) {
            projected.subtract(ids)
            inputs.removeAll { if case .projectedEdge(_, _, let e) = $0 { ids.contains(e) } else { false } }
        }
        let priorFormulas = bindings(of: original), owner = manifest.componentOwner(ofFeature: id)
        var draft = solved.solution.sketch, formulas = priorFormulas, aliases: [String: CADID] = [:], relations: Set<CADID> = []
        var deletions: [SketchDeletion] = [], independentMirrors: [Object] = [], independentOutlines: [Object] = []
        var corners: [Object] = [], spanEdits: [Object] = [], profiles: [String: Object] = [:], added: [String: CADID] = [:]
        var defined: [SketchConstraint] = []
        var validation: SketchValidation?, resizeReceipt: Object?, copyReceipt: Object?

        for (index, object) in edits.enumerated() {
            try Task.checkCancellation()
            let change = Arguments(values: object)
            do {
                let type: SavedSketchEdit = try change.required("type")
                try change.requireKeys(type.fields.union(["type"]), "Unexpected fields for \(type.rawValue).")
                switch type {
                case .copyGeometry:
                    guard edits.count == 1 else { throw MCPFailure("Use copyGeometry as the only edit in this step.") }
                    let sourceID: CADID = try change.optional("sourceSketch") ?? id
                    guard let source = manifest.features.first(where: { $0.id == sourceID }), source.enabled,
                          let drawing = part.sketches[sourceID]?.solution.sketch else { throw MCPFailure("Choose a solved source sketch in this document.") }
                    let (_, selected) = try distinctEntities(change, message: "Select distinct sketch curves.")
                    let payload = try SketchClipboardPayload.capture(selected, from: drawing,
                        projected: Set(source.inputs.projectedEntityIDs), dimensionFormulas: bindings(of: source), in: manifest)
                    let delta = try point2(change, "translationMM")
                    let placed = try draft.pasting(payload.geometry, at: payload.geometry.anchor + delta,
                                                   checkingCoincidence: payload.dimensionFormulas.isEmpty)
                    let copied = try payload.formulas(for: placed, in: manifest)
                    formulas.merge(copied) { _, new in new }; draft = placed.draft; validation = .pasted(Set(placed.entityIDs.values))
                    copyReceipt = ["sourceSketch": sourceID.description, "translationMM": [delta.x, delta.y],
                                   "entityIDs": idMap(placed.entityIDs), "constraintIDs": idMap(placed.constraintIDs),
                                   "outlineIDs": idMap(placed.outlineIDs), "formulaCount": copied.count,
                                   "omittedConstraints": payload.omittedConstraints, "detachedOffsets": payload.detachedOffsets,
                                   "detachedProjections": payload.detachedProjections, "detachedPatterns": payload.detachedPatterns ?? 0,
                                   "detachedMirrors": payload.detachedMirrors ?? 0]
                case .addProfile:
                    for expr in try addPrecisionProfile(change.sub("profile"), in: manifest, to: &draft, profiles: &profiles) {
                        if case .sketchDimension(let f) = expr.field { formulas[f] = expr.formula }
                    }
                case .addGeometry:
                    guard let entities = try change.array("geometry") as? [Object], !entities.isEmpty else {
                        throw MCPFailure("Supply at least one point or curve in geometry.")
                    }
                    try appendSketchEntities(entities, to: &draft, entityIDs: &added)
                case .closeGap:
                    guard edits.count == 1 else { throw MCPFailure("Use closeGap in its own sketch edit step.") }
                    let source = draft
                    draft = try await Self.runDetached {
                        guard let proposal = source.closingEdgeProposal() else {
                            throw SketchError.invalid("Choose one open line or arc chain with a clear straight path between its ends.")
                        }
                        return try source.addingClosingEdge(proposal)
                    }
                    if let edge = draft.entities.last { validation = .closingEdge(edge.id) }
                case .resizeRectangle:
                    guard edits.count == 1 else { throw MCPFailure("Use resizeRectangle in its own sketch edit step.") }
                    let requested = try Point2(change.required("widthMM"), change.required("heightMM"))
                    let edge: CADID? = try change.optional("entity"), source = draft, unavailable = projected, existing = formulas
                    let (resize, updated) = try await Self.runDetached {
                        let rect = try SketchRectangleResize.find(in: source, selection: edge.map { [SketchRef($0, .entity)] } ?? [])
                        let resize = SketchRectangleChange(rectangle: rect, requested: requested)
                        return (resize, try resize.apply(to: source, projected: unavailable, formulas: existing))
                    }
                    draft = updated.draft; validation = .resize(resize)
                    for id in updated.changedLengths { formulas.removeValue(forKey: .scalar(id)) }
                    let prior = resize.rectangle.size
                    resizeReceipt = ["beforeMM": [prior.x, prior.y], "afterMM": [requested.x, requested.y],
                                     "edgeIDs": Self.sortedIDs(resize.rectangle.edgeIDs), "changedLengthIDs": Self.sortedIDs(updated.changedLengths)]
                case .rectangularPattern, .circularPattern, .detachPattern, .removePattern:
                    draft = try editingPattern(type, change, draft: draft, manifest: manifest, formulas: &formulas)
                case .mirror:
                    let (sources, selected) = try distinctEntities(change, message: "Choose distinct curves other than the mirror axis.")
                    let axis: CADID = try change.required("axis")
                    guard !selected.contains(axis) else { throw MCPFailure("Choose distinct curves other than the mirror axis.") }
                    if try change.optional("linked") ?? true {
                        draft = try draft.settingSketchMirror(.init(sourceIDs: sources, axisID: axis))
                    } else {
                        guard selected.isDisjoint(with: projected), selected.isDisjoint(with: draft.linkedGeneratedEntities) else {
                            throw MCPFailure("Make projected and linked curves independent before copying them.")
                        }
                        let reflection = try draft.mirror(selected, across: axis)
                        formulas = try reflection.dimensionFormulas(copying: formulas, from: draft,
                            parameters: manifest.parameterResolution().values, parameterIdentities: manifest.parameterIDsByName)
                        draft = reflection.draft
                        independentMirrors.append(["axis": axis.description, "entityIDs": idMap(reflection.entityIDs),
                                                   "constraintIDs": idMap(reflection.constraintIDs)])
                    }
                case .replaceMirrorAxis, .detachMirror, .removeMirror:
                    let id: CADID = try change.required("mirrorID")
                    guard let link = draft.mirrorLinks.first(where: { $0.id == id }) else { throw MCPFailure("Choose a current mirrorID in this sketch.") }
                    if type == .replaceMirrorAxis { draft = try draft.settingSketchMirror(.init(id: id, sourceIDs: link.sourceIDs, axisID: change.required("axis"))) }
                    else if type == .detachMirror { draft.makeSketchMirrorIndependent(id) }
                    else { draft = try draft.removingSketchMirror(id) }
                case .offsetOutline, .editOutline:
                    let outward: Bool = try change.required("outward"), parameters = try manifest.parameterResolution().values
                    let input = try sketchDimensionInput(change, "distance", in: manifest, parameters: parameters)
                    if type == .editOutline {
                        let id: CADID = try change.required("outlineID")
                        draft = try draft.editingOutlineOffset(id, distance: input.value, outward: outward).draft
                        formulas[.outlineOffset(id)] = input.formula
                    } else {
                        let seed: CADID = try change.required("entity")
                        if try change.optional("linked") ?? true {
                            draft = try draft.linkedOffsetOutline(from: seed, distance: input.value, outward: outward).draft
                            guard let link = draft.outlineOffsets.last else { throw MCPFailure("Could not link this outline.") }
                            formulas[.outlineOffset(link.id)] = input.formula
                        } else {
                            let offset = try draft.offsetOutline(from: seed, distance: input.value, outward: outward)
                            formulas = try offset.dimensionFormulas(copying: formulas, from: draft, distance: input.value,
                                distanceFormula: input.formula, outward: outward, parameters: parameters, parameterIdentities: manifest.parameterIDsByName)
                            draft = offset.draft
                            independentOutlines.append(["entity": seed.description, "copyIDs": Self.sortedIDs(offset.copiedIDs)])
                        }
                    }
                case .detachOutline:
                    let id: CADID = try change.required("outlineID")
                    guard draft.outlineOffsets.contains(where: { $0.id == id }) else { throw MCPFailure("Choose a current outlineID.") }
                    draft.makeOutlineOffsetIndependent(id); formulas[.outlineOffset(id)] = nil
                case .trim, .extend:
                    let entity: CADID = try change.required("entity")
                    guard !projected.contains(entity), !draft.linkedGeneratedEntities.contains(entity) else {
                        throw MCPFailure("Make this curve independent before trimming or extending it.")
                    }
                    let span = try await sketchSpanChange(change, entity: entity, draft: draft, formulas: formulas)
                    draft = span.draft; spanEdits.append(span.receipt)
                case .filletCorner, .chamferCorner:
                    let ids: [CADID] = try change.required("entities")
                    guard ids.count == 2, ids[0] != ids[1], projected.isDisjoint(with: ids), draft.linkedGeneratedEntities.isDisjoint(with: ids) else {
                        throw MCPFailure("Pick two different editable lines meeting at one corner.")
                    }
                    let released: [SketchConstraint], output: CADID, removed: [Curve]
                    var dimensions: [String: String] = [:]
                    if type == .filletCorner {
                        let radius = try sketchDimensionInput(change, "radius", in: manifest)
                        let c = try draft.filletCorner(between: ids[0], and: ids[1], radius: radius.value)
                        draft = c.draft; output = c.arcID; released = c.releasedConstraints; removed = c.removed
                        dimensions["radius"] = c.radiusConstraintID.description; formulas[.scalar(c.radiusConstraintID)] = radius.formula
                    } else {
                        let first = try sketchDimensionInput(change, "firstSetback", in: manifest)
                        let second = try change.has("secondSetback") ? sketchDimensionInput(change, "secondSetback", in: manifest) : nil
                        let c = try draft.chamferCorner(between: ids[0], and: ids[1], firstSetback: first.value, secondSetback: second?.value)
                        draft = c.draft; output = c.bevelID; released = c.releasedConstraints; removed = c.removed
                        dimensions["firstSetback"] = c.firstSetbackConstraintID.description; formulas[.scalar(c.firstSetbackConstraintID)] = first.formula
                        if let cid = c.secondSetbackConstraintID { dimensions["secondSetback"] = cid.description; formulas[.scalar(cid)] = second?.formula }
                    }
                    let spans = removed.compactMap { if case .line(let a, let b) = $0 { ["start": [a.x, a.y], "end": [b.x, b.y]] as Object } else { nil } }
                    corners.append(["type": type.rawValue, "entityID": output.description, "constraintIDs": dimensions,
                                    "sourceIDs": ids.map(\.description), "removedSpansMM": spans,
                                    "releasedConstraints": releasedSketchConstraints(released, formulas: formulas)])
                case .translate, .rotate, .scale:
                    let (_, selected) = try distinctEntities(change, message: "Select distinct sketch curves.")
                    let pivot = try change.has("pivotMM") ? point2(change, "pivotMM") : .zero
                    let transform: SketchTranslation = switch type {
                    case .translate: try draft.translating(selected, by: point2(change, "translationMM"), excludingProjected: projected)
                    case .rotate: try draft.rotating(selected, by: change.radians("angleDegrees"), around: pivot, excludingProjected: projected)
                    default: try draft.scaling(selected, by: change.required("factor"), around: pivot, excludingProjected: projected)
                    }
                    formulas = try transform.transportingSketchFormulas(formulas, from: draft,
                        parameters: manifest.parameterResolution().values, parameterIdentities: manifest.parameterIDsByName)
                    draft = transform.draft
                case .setDimension:
                    try setSketchDimension(change, on: &draft.constraints[try editableConstraint(change, in: draft, projected: projected)], formulas: &formulas)
                case .setConstruction: try setSketchConstruction(change, in: &draft)
                case .fullyDefine:
                    guard edits.count == 1 else { throw MCPFailure("Use fullyDefine as the only edit in this step.") }
                    let infer: Bool = try change.optional("inferRelations") ?? true, source = draft
                    defined = try await Self.runDetached { try SketchSolver().definition(source, inferRelations: infer).additions }
                    guard !defined.isEmpty else { throw MCPFailure("The sketch is already fully constrained.") }
                    draft.constraints += defined
                case .addConstraint:
                    let def = try change.sub("definition"), alias = try sketchAlias(def, availableIn: aliases, subject: "constraint")
                    let constraint = try addSavedSketchConstraint(def, to: &draft, added: added, projected: projected, formulas: &formulas)
                    aliases[alias] = constraint.id
                    if SceneDocument.stagedSketchRelationKinds.contains(constraint.kind) { relations.insert(constraint.id) }
                case .removeConstraint:
                    let removed = draft.constraints.remove(at: try editableConstraint(change, in: draft, projected: projected))
                    for field in SketchDimensionField.fields(of: removed) { formulas[field] = nil }
                case .projectEdge, .replaceEdge:
                    let (bodyID, writer, key) = try topologySelection(change.sub("edge"))
                    guard let body = part.bodies(before: id).first(where: { $0.id == bodyID && $0.version.featureId == writer }),
                          body.scene.mesh.edgeReferences.values.contains(key) else {
                        throw MCPFailure("Choose a persistent edge on the body version available before the edited sketch.")
                    }
                    let entity: CADID, replacing = type == .replaceEdge
                    if replacing {
                        entity = try change.required("entity")
                        guard projected.contains(entity) else { throw MCPFailure("Choose a linked edge in this sketch.") }
                    } else {
                        let alias = try sketchAlias(change, availableIn: added, subject: "entity")
                        entity = CADID(); added[alias] = entity
                    }
                    let projection = try await SketchBoundaryProjection.project(edge: key, on: body, frame: solved.frame,
                        owner: owner, evaluation: part, geometry: geometry, draft: draft, existing: inputs, entity: entity,
                        replacing: replacing, construction: change.optional("construction") ?? false)
                    let updated = SketchBoundaryProjection.merging(projection.links, into: inputs, replacing: replacing ? [entity] : [])
                    guard updated != inputs else { throw MCPFailure("Choose a different source edge.") }
                    inputs = updated; draft = projection.draft; projected.insert(entity); worldIDs.insert(entity)
                case .projectFaceBoundary, .replaceFaceBoundary:
                    let ids = type == .replaceFaceBoundary ? try linkedEntities(change, in: projected) : []
                    let face = try planarFace(change.sub("face"), in: part)
                    guard part.bodies(before: id).contains(where: { $0.version == face.body.version }) else {
                        throw MCPFailure("Choose a source body available before the edited sketch.")
                    }
                    let boundary = try await SketchBoundaryProjection.project(face: face.key, on: face.body, frame: solved.frame,
                        owner: owner, evaluation: part, geometry: geometry, draft: draft, existing: inputs, replacing: ids,
                        construction: change.optional("construction") ?? false)
                    draft = boundary.draft; inputs = SketchBoundaryProjection.merging(boundary.links, into: inputs, replacing: ids)
                    projected.formUnion(boundary.links.projectedEntityIDs); worldIDs.formUnion(boundary.links.projectedEntityIDs)
                case .detachProjections:
                    let ids = try linkedEntities(change, in: projected)
                    for id in ids { SketchProjection.makeIndependent(id, in: &draft) }
                    dropProjected(ids); worldIDs.subtract(ids)
                case .deleteEntities, .removeOutline:
                    let entities: [CADID]
                    if type == .removeOutline {
                        let id: CADID = try change.required("outlineID")
                        guard let link = draft.outlineOffsets.first(where: { $0.id == id }) else { throw MCPFailure("Choose a current outlineID.") }
                        entities = link.outputIDs
                    } else { entities = try change.required("entities") }
                    let selection = Set(entities)
                    guard !selection.isEmpty, selection.count == entities.count, selection.isSubset(of: Set(draft.entities.map(\.id))) else {
                        throw MCPFailure("Choose one or more distinct entities in the current sketch.")
                    }
                    let removal = draft.delete(selection); dropProjected(removal.entityIDs); deletions.append(removal)
                }
            } catch { throw MCPFailure("Sketch edit \(index + 1). \(error.localizedDescription)") }
        }
        let remaining = Set(draft.constraints.map(\.id))
        var baseline: SketchDraft?
        if !remaining.isDisjoint(with: relations) { var copy = draft; copy.constraints.removeAll { relations.contains($0.id) }; baseline = copy }
        guard draft != solved.solution.sketch || formulas != priorFormulas || inputs != original.inputs || worldIDs != parameters.worldProjectedEdgeIDs else {
            return (original, nil, nil, sketchEditReceipt(for: original))
        }
        let entities = Set(draft.entities.map(\.id))
        var feature = original; feature.inputs = inputs
        feature.parameters = .sketch(.init(frame: parameters.usesPlacedFaceSupport ? parameters.frame : solved.supportFrame,
                                           draft: draft, planeOffset: parameters.planeOffset, planeAngle: parameters.planeAngle,
                                           pathAngle: parameters.pathAngle, pathDistance: parameters.pathDistance,
                                           worldProjectedEdgeIDs: worldIDs.intersection(entities),
                                           usesPlacedFaceSupport: parameters.usesPlacedFaceSupport))
        feature.expressions = savedSketchExpressions(formulas, for: feature)
        var receipt = sketchEditReceipt(for: feature, constraintIDs: aliases.filter { remaining.contains($0.value) },
                                        deletions: deletions, independentMirrors: independentMirrors, independentOutlines: independentOutlines)
        if !defined.isEmpty { receipt["definedConstraintIDs"] = defined.map { $0.id.description } }
        if !profiles.isEmpty { receipt["profiles"] = profiles }
        if !added.isEmpty { receipt["entityIDs"] = added.filter { entities.contains($0.value) }.mapValues(\.description) }
        if !corners.isEmpty { receipt["corners"] = corners }
        if !spanEdits.isEmpty { receipt["spanEdits"] = spanEdits }
        receipt["rectangleResize"] = resizeReceipt; receipt["copy"] = copyReceipt
        return (feature, baseline, validation, receipt)
    }

    private static func sortedIDs(_ ids: some Collection<CADID>) -> [String] { ids.sorted().map(\.description) }

    private func sketchEditReceipt(for feature: Feature, constraintIDs: [String: CADID] = [:], deletions: [SketchDeletion] = [],
                                   independentMirrors: [Object] = [], independentOutlines: [Object] = []) -> Object {
        var result: Object = ["constraintIDs": constraintIDs.mapValues(\.description),
                              "projectedEntityIDs": feature.inputs.projectedEntityIDs.map(\.description)]
        if case .sketch(let parameters) = feature.parameters {
            let draft = parameters.draft
            result["patterns"] = sketchPatternEntries(draft, expressions: feature.expressions)
            result["mirrors"] = draft.mirrorLinks.map {
                ["mirrorID": $0.id.description, "axis": $0.axisID.description,
                 "sourceIDs": $0.sourceIDs.map(\.description), "copyIDs": $0.activeOutputIDs.map(\.description)] as Object
            }
            result["independentMirrors"] = independentMirrors
            result["outlines"] = draft.outlineOffsets.map {
                ["outlineID": $0.id.description, "entity": $0.seed.description, "distanceMM": $0.distance,
                 "outward": $0.outward, "sourceIDs": $0.sourceIDs.map(\.description), "copyIDs": $0.outputIDs.map(\.description)] as Object
            }
            result["independentOutlines"] = independentOutlines
        }
        if !deletions.isEmpty {
            result["deletions"] = deletions.map {
                ["entityIDs": Self.sortedIDs($0.entityIDs), "constraintIDs": Self.sortedIDs($0.constraintIDs),
                 "outlineIDs": Self.sortedIDs($0.outlineIDs), "patternIDs": Self.sortedIDs($0.patternIDs), "mirrorIDs": Self.sortedIDs($0.mirrorIDs)]
            }
        }
        return result
    }

    private func editingPattern(_ type: SavedSketchEdit, _ args: Arguments, draft: SketchDraft,
                                manifest: PartManifest, formulas: inout [SketchDimensionField: ParameterFormula]) throws -> SketchDraft {
        let prior: CADID? = try args.optional("patternID"), id = prior ?? CADID()
        let grid = draft.rectangularPatterns.first { $0.id == id }, orbit = draft.circularPatterns.first { $0.id == id }
        if type == .detachPattern || type == .removePattern {
            guard grid != nil || orbit != nil else { throw MCPFailure("Choose a current patternID in this sketch.") }
            for field in SketchPatternDimension.allCases { formulas[.pattern(id, field)] = nil }
            if type == .removePattern {
                return try draft.settingSketchPatterns(rectangular: draft.rectangularPatterns.filter { $0.id != id },
                                                       circular: draft.circularPatterns.filter { $0.id != id }, validatingPlacement: false)
            }
            var detached = draft
            if grid != nil { detached.makeRectangularPatternIndependent(id) } else { detached.makeCircularPatternIndependent(id) }
            return detached
        }
        let rectangular = type == .rectangularPattern, sources: [CADID]
        if prior != nil {
            guard !args.has("entities"), let existing = rectangular ? grid?.sourceIDs : orbit?.sourceIDs else {
                throw MCPFailure("Replace a pattern of the same kind by ID and omit entities.")
            }
            sources = existing
        } else { sources = try args.required("entities") }
        let fields = rectangular ? SketchPatternDimension.rectangularFields : SketchPatternDimension.circularFields
        let layout = try args.sub("layout"), required = fields.filter { $0 != .gridAngle }.map(Self.sketchLayoutKey)
        let supplied = Set(layout.values.keys)
        guard supplied.isSuperset(of: required), supplied.isSubset(of: fields.map(Self.sketchLayoutKey)) else {
            throw MCPFailure("Supply the layout with \(required.joined(separator: ", ")).")
        }
        let parameters = try manifest.parameterResolution().values
        func value(_ field: SketchPatternDimension) throws -> Double {
            let key = SketchDimensionField.pattern(id, field), name = Self.sketchLayoutKey(field)
            if field == .gridAngle, !layout.has(name) { return grid?.angle ?? 0 }
            if let source = layout.values[name] as? String {
                let formula = formulas[key]?.text == source ? formulas[key]! : try sketchFormula(source)
                formulas[key] = formula
                return try formula.evaluate(as: field.parameterKind, parameters: parameters, namesByID: manifest.parameterNamesByID)
            }
            formulas[key] = nil
            let number: Double = try layout.required(name)
            return field.parameterKind == .angle ? Self.rad(number) : number
        }
        func count(_ field: SketchPatternDimension) throws -> Int {
            guard let count = Dimensions.wholeCount(try value(field)) else { throw MCPFailure("Use whole numbers for sketch pattern counts.") }
            return count
        }
        if rectangular {
            return try draft.settingRectangularPattern(.init(id: id, sourceIDs: sources, columns: count(.columns), rows: count(.rows),
                columnSpacing: value(.columnSpacing), rowSpacing: value(.rowSpacing), angle: value(.gridAngle)))
        }
        return try draft.settingCircularPattern(.init(id: id, sourceIDs: sources, count: count(.instances),
            center: Point2(value(.centerX), value(.centerY)), sweep: value(.sweep)))
    }

    private func linkedEntities(_ args: Arguments, in projected: Set<CADID>) throws -> Set<CADID> {
        let entities: [CADID] = try args.required("entities"), ids = Set(entities)
        guard !ids.isEmpty, ids.count == entities.count, ids.isSubset(of: projected) else {
            throw MCPFailure("Choose distinct projected entity IDs from this sketch.")
        }
        return ids
    }

    private func editableConstraint(_ args: Arguments, in draft: SketchDraft, projected: Set<CADID>) throws -> Int {
        let id: CADID = try args.required("constraint")
        guard let index = draft.constraints.firstIndex(where: { $0.id == id }) else {
            throw MCPFailure("There is no constraint with ID \(id) in the current sketch.")
        }
        let c = draft.constraints[index]
        guard c.kind != .lockCurve, !c.anchorsProjectedCurve(in: projected) else {
            throw MCPFailure("The projected edge controls this constraint. Make the projection independent before editing its anchor.")
        }
        return index
    }

    private func setSketchDimension(_ args: Arguments, on constraint: inout SketchConstraint,
                                    formulas: inout [SketchDimensionField: ParameterFormula]) throws {
        let field: SavedSketchDimension = try args.required("field")
        let amount: Double? = try args.optional("value"), source: String? = try args.optional("formula")
        guard amount != nil || source != nil else { throw MCPFailure("Supply a value, formula, or both for the driving dimension.") }
        let formula = try source.map(sketchFormula)
        let edit: SketchDimensionEdit = switch (field, constraint.value) {
        case (.scalar, .scalar(let prior)): .scalar(amount.map { constraint.kind == .angle ? Self.rad($0) : $0 } ?? prior, formula: formula)
        case (.x, .point(let prior)): .point(x: amount ?? prior.x, y: nil, xFormula: formula)
        case (.y, .point(let prior)): .point(x: nil, y: amount ?? prior.y, yFormula: formula)
        default: throw MCPFailure("Choose a scalar driving dimension or a Fix Point coordinate that matches this constraint.")
        }
        constraint.value = edit.applying(to: constraint.value)
        for field in edit.fields(of: constraint.id) { formulas[field] = edit.formula(for: field) }
    }

    private func setSketchConstruction(_ args: Arguments, in draft: inout SketchDraft) throws {
        let id: CADID = try args.required("entity"), construction: Bool = try args.required("construction")
        guard let index = draft.entities.firstIndex(where: { $0.id == id }), draft.entities[index].curve.isProfileEdge else {
            throw MCPFailure("Choose a current sketch curve to set its construction flag.")
        }
        guard !draft.linkedGeneratedEntities.contains(id) else {
            throw MCPFailure("Edit the linked operation or make its output independent before changing this construction flag.")
        }
        draft.entities[index].construction = construction
    }

    func addSavedSketchConstraint(_ args: Arguments, to draft: inout SketchDraft, added: [String: CADID],
                                          projected: Set<CADID>, formulas: inout [SketchDimensionField: ParameterFormula]) throws -> SketchConstraint {
        let kind: SketchConstraint.Kind = try args.required("type")
        let refs = try args.array("references").map {
            try sketchReference($0) { ref in let key: String = try ref.required("entity"); return try added[key] ?? ref.required("entity") }
        }
        let entities = Set(draft.entities.map(\.id))
        guard refs.compactMap(\.entityId).allSatisfy(entities.contains),
              refs.contains(where: { $0.entityId.map { !projected.contains($0) } == true }),
              let choice = draft.constraintChoices(for: refs).first(where: { $0.kind == kind }) else {
            throw MCPFailure("Choose compatible \(kind.title) references including an editable entity and a relation that is not already applied.")
        }
        let id = CADID(), dimension = try sketchConstraintValue(args, choice: choice, id: id, in: draft.coordinateSpace)
        let constraint = SketchConstraint(choice.kind, choice.references, dimension.value, id: id)
        draft.constraints.append(constraint)
        for expr in dimension.expressions { if case .sketchDimension(let f) = expr.field { formulas[f] = expr.formula } }
        return constraint
    }

    private func savedSketchExpressions(_ formulas: [SketchDimensionField: ParameterFormula], for feature: Feature) -> [FeatureExpression] {
        let active = feature.parameters.expressionFields.map(\.0), allowed = Set(active)
        var pending = formulas
        var expressions = feature.expressions.compactMap { expr -> FeatureExpression? in
            guard case .sketchDimension(let field) = expr.field else { return expr }
            return allowed.contains(expr.field) ? pending.removeValue(forKey: field).map { .init(field: expr.field, formula: $0) } : nil
        }
        for case .sketchDimension(let dim) in active {
            if let formula = pending.removeValue(forKey: dim) { expressions.append(.init(field: .sketchDimension(dim), formula: formula)) }
        }
        return expressions
    }
}
