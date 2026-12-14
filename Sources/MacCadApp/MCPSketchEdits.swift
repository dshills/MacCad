import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    enum SketchValidation {
        case closingEdge(CADID)
        case pasted(Set<CADID>)
        case resize(SketchRectangleChange)
    }

    private enum SavedSketchEdit: String, CaseIterable, Decodable {
        case setDimension, setConstruction, addConstraint, removeConstraint, deleteEntities
        case projectFaceBoundary, replaceFaceBoundary, projectEdge, replaceEdge, detachProjections
        case rectangularPattern, circularPattern, detachPattern, removePattern
        case mirror, replaceMirrorAxis, detachMirror, removeMirror
        case offsetOutline, editOutline, detachOutline, removeOutline
        case translate, rotate, scale
        case filletCorner, chamferCorner
        case resizeRectangle, trim, extend, closeGap, addGeometry, addProfile, copyGeometry

        var fields: Set<String> {
            switch self {
            case .setDimension: ["constraint", "field", "value", "formula"]
            case .setConstruction: ["entity", "construction"]
            case .addConstraint: ["definition"]
            case .removeConstraint: ["constraint"]
            case .deleteEntities, .detachProjections: ["entities"]
            case .rectangularPattern, .circularPattern: ["entities", "patternID", "layout"]
            case .detachPattern, .removePattern: ["patternID"]
            case .addProfile: ["profile"]
            case .addGeometry: ["geometry"]
            case .copyGeometry: ["entities", "sourceSketch", "translationMM"]
            case .resizeRectangle: ["entity", "widthMM", "heightMM"]
            case .closeGap: []
            case .trim: ["entity", "nearMM"]
            case .extend: ["entity", "endpoint"]
            case .filletCorner: ["entities", "radius"]
            case .chamferCorner: ["entities", "firstSetback", "secondSetback"]
            case .translate: ["entities", "translationMM"]
            case .rotate: ["entities", "pivotMM", "angleDegrees"]
            case .scale: ["entities", "pivotMM", "factor"]
            case .offsetOutline: ["entity", "distance", "outward", "linked"]
            case .editOutline: ["outlineID", "distance", "outward"]
            case .detachOutline, .removeOutline: ["outlineID"]
            case .mirror: ["entities", "axis", "linked"]
            case .replaceMirrorAxis: ["mirrorID", "axis"]
            case .detachMirror, .removeMirror: ["mirrorID"]
            case .projectEdge: ["edge", "construction", "id"]
            case .replaceEdge: ["edge", "entity"]
            case .projectFaceBoundary: ["face", "construction"]
            case .replaceFaceBoundary: ["face", "entities"]
            }
        }
    }

    private enum SavedSketchDimension: String, CaseIterable, Decodable {
        case scalar, x, y
    }

    nonisolated static func sketchLayoutKey(_ field: SketchPatternDimension) -> String {
        field == .gridAngle ? "angleDegrees" : field.rawValue
    }

    static var sketchEditsTool: Tool {
        let dimension: Object = ["type": ["number", "string"]]
        let fields = Dictionary(uniqueKeysWithValues: SketchPatternDimension.allCases.map { (sketchLayoutKey($0), dimension) })
        let pair: Object = ["type": "array", "items": number, "minItems": 2, "maxItems": 2]
        let edit = modelingObject([
            "sourceSketch": string, "translationMM": pair, "pivotMM": pair, "angleDegrees": number, "factor": number,
            "edge": topologySelector, "id": string,
            "profile": precisionProfileDefinition,
            "geometry": ["type": "array", "items": sketchEntityDefinition, "minItems": 1],
            "widthMM": number, "heightMM": number,
            "nearMM": pair, "endpoint": choice(["start", "end"]),
            "radius": dimension, "firstSetback": dimension, "secondSetback": dimension,
            "distance": dimension, "outward": boolean, "outlineID": string,
            "mirrorID": string, "axis": string, "linked": boolean,
            "patternID": string, "layout": modelingObject(fields, requiring: []),
            "type": choice(SavedSketchEdit.allCases.map(\.rawValue)), "constraint": string,
            "field": choice(SavedSketchDimension.allCases.map(\.rawValue)), "value": number, "formula": string,
            "entity": string, "construction": boolean, "face": faceSelector, "definition": sketchConstraintDefinition,
            "entities": ["type": "array", "items": string, "minItems": 1, "uniqueItems": true]
        ], requiring: ["type"])
        return tool("edit_sketch_geometry", "Stage an edit to a solved sketch by stable identity. Use addProfile with one profile as in create_sketch_geometry. Use copyGeometry alone with entities and translationMM [dx,dy] in local coordinates. Optional sourceSketch selects another solved sketch in this document. Inspect copy for new IDs, retained formulas and detached links. Use addGeometry with a geometry array of named curves or points. Reference new aliases or existing IDs in later addConstraint edits. Set a driving dimension or construction flag, add or remove a constraint, or delete entities with their dependent sketch geometry. Use projectEdge with alias id, edge {body,featureID,reference} from get_topology beforeFeatureID and optional construction. Use replaceEdge with entity and edge. Use projectFaceBoundary with face and optional construction, replaceFaceBoundary with face and linked entities, or detachProjections with linked entities. For rectangularPattern supply layout {columns,rows,columnSpacing,rowSpacing} with optional angleDegrees (−360 to 360). Positive angles turn the signed spacing directions counterclockwise from sketch +X while each copy retains the source orientation. Omit angleDegrees for zero on creation or to retain the current angle and binding on edits. Set 0 to clear the angle formula. For circularPattern use {instances,centerX,centerY,sweep}. Use numbers in mm and degrees or formula strings. Counts include the original. Select source entities for creation or patternID to replace a layout. detachPattern keeps copies and removePattern drops them. Use mirror with entities and a line axis, linked by default. Use mirrorID to replaceMirrorAxis, detachMirror or removeMirror. Use offsetOutline with a boundary entity, distance and outward flag, linked by default. Use outlineID to editOutline, detachOutline or removeOutline. To transform entities use translate with translationMM, rotate with angleDegrees or scale with factor. Rotation and scaling accept pivotMM in sketch coordinates, default [0,0]. Pick two meeting lines in entities. Use filletCorner with radius or chamferCorner with firstSetback and optional secondSetback. Use trim with entity and nearMM on a span, extend with entity and endpoint. Use resizeRectangle alone with widthMM and heightMM and an optional edge entity to disambiguate the rectangle. Use closeGap as the only edit to add the missing straight edge of one open line/arc chain. Check corners and spanEdits for released constraints before Apply.",
                    ["revision": integer, "sketch": string, "edits": ["type": "array", "items": edit, "minItems": 1]],
                    requiring: ["revision", "sketch", "edits"])
    }

    func sketchEdits(_ args: Arguments, in part: PartEvaluation, geometry: GeometryService) async throws
        -> (feature: Feature, relationProfileBaseline: SketchDraft?, validation: SketchValidation?, receipt: Object) {
        let id: CADID = try args.required("sketch")
        guard let original = part.package.manifest.features.first(where: { $0.id == id }), original.enabled,
              case .sketch(let parameters) = original.parameters, let solved = part.sketches[id] else {
            throw MCPFailure("Choose an enabled sketch with a valid solution.")
        }
        guard let edits = try args.array("edits") as? [Object], !edits.isEmpty else {
            throw MCPFailure("Supply at least one sketch edit.")
        }
        var inputs = original.inputs, worldIDs = parameters.worldProjectedEdgeIDs
        var projected = Set(inputs.projectedEntityIDs)
        func bindings(of feature: Feature) -> [SketchDimensionField: ParameterFormula] {
            Dictionary(uniqueKeysWithValues: feature.expressions.compactMap { expression in
                if case .sketchDimension(let field) = expression.field { return (field, expression.formula) }
                return nil
            })
        }
        let priorFormulas = bindings(of: original)
        var draft = solved.solution.sketch, formulas = priorFormulas
        var aliases: [String: CADID] = [:], relations: Set<CADID> = [], deletions: [SketchDeletion] = []
        var independentMirrors: [Object] = [], independentOutlines: [Object] = [], corners: [Object] = []
        var profiles: [String: Object] = [:]
        var added: [String: CADID] = [:]
        var validation: SketchValidation?
        var resizeReceipt: Object?, copyReceipt: Object?
        var spanEdits: [Object] = []
        for (index, object) in edits.enumerated() {
            try Task.checkCancellation()
            let change = Arguments(values: object)
            do {
                let type: SavedSketchEdit = try change.required("type")
                guard Set(object.keys).isSubset(of: type.fields.union(["type"])) else {
                    throw MCPFailure("Unexpected fields for \(type.rawValue).")
                }
                switch type {
                case .copyGeometry:
                    guard edits.count == 1 else { throw MCPFailure("Use copyGeometry as the only edit in this step.") }
                    let sourceID: CADID = try change.optional("sourceSketch") ?? id
                    let manifest = part.package.manifest
                    guard let source = manifest.features.first(where: { $0.id == sourceID }), source.enabled,
                          let drawing = part.sketches[sourceID]?.solution.sketch else {
                        throw MCPFailure("Choose a solved source sketch in this document.")
                    }
                    let ids: [CADID] = try change.required("entities")
                    let selected = Set(ids)
                    guard !ids.isEmpty, selected.count == ids.count else { throw MCPFailure("Select distinct sketch curves.") }
                    let payload = try SketchClipboardPayload.capture(selected, from: drawing,
                        projected: Set(source.inputs.projectedEntityIDs), dimensionFormulas: bindings(of: source), in: manifest)
                    let delta = try point2(change, "translationMM")
                    let placed = try draft.pasting(payload.geometry, at: payload.geometry.anchor + delta,
                                                   checkingCoincidence: payload.dimensionFormulas.isEmpty)
                    let copied = try payload.formulas(for: placed, in: manifest)
                    formulas.merge(copied) { _, new in new }
                    draft = placed.draft
                    validation = .pasted(Set(placed.entityIDs.values))
                    func identityMap(_ ids: [CADID: CADID]) -> [String: String] {
                        Dictionary(uniqueKeysWithValues: ids.map { ($0.key.description, $0.value.description) })
                    }
                    copyReceipt = ["sourceSketch": sourceID.description, "translationMM": [delta.x, delta.y],
                                   "entityIDs": identityMap(placed.entityIDs), "constraintIDs": identityMap(placed.constraintIDs),
                                   "outlineIDs": identityMap(placed.outlineIDs), "formulaCount": copied.count,
                                   "omittedConstraints": payload.omittedConstraints, "detachedOffsets": payload.detachedOffsets,
                                   "detachedProjections": payload.detachedProjections, "detachedPatterns": payload.detachedPatterns ?? 0,
                                   "detachedMirrors": payload.detachedMirrors ?? 0]
                case .addProfile:
                    let inputs = Arguments(values: try change.object("profile"))
                    let expressions = try addPrecisionProfile(inputs, in: part.package.manifest, to: &draft, profiles: &profiles)
                    for expression in expressions {
                        if case .sketchDimension(let field) = expression.field { formulas[field] = expression.formula }
                    }
                case .addGeometry:
                    guard let entities = try change.array("geometry") as? [Object], !entities.isEmpty else {
                        throw MCPFailure("Supply at least one point or curve in geometry.")
                    }
                    try appendSketchEntities(entities, to: &draft, entityIDs: &added)
                case .closeGap:
                    guard edits.count == 1 else { throw MCPFailure("Use closeGap in its own sketch edit step.") }
                    let source = draft
                    let worker = Task.detached(priority: .userInitiated) {
                        guard let proposal = source.closingEdgeProposal() else {
                            throw SketchError.invalid("Choose one open line or arc chain with a clear straight path between its ends.")
                        }
                        return try source.addingClosingEdge(proposal)
                    }
                    draft = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    if let edge = draft.entities.last { validation = .closingEdge(edge.id) }
                case .resizeRectangle:
                    guard edits.count == 1 else { throw MCPFailure("Use resizeRectangle in its own sketch edit step.") }
                    let requested = try Point2(change.required("widthMM"), change.required("heightMM"))
                    let edge: CADID? = try change.optional("entity")
                    let source = draft, unavailable = projected, existing = formulas
                    let worker = Task.detached(priority: .userInitiated) {
                        let selection = edge.map { [SketchRef($0, .entity)] } ?? []
                        let rectangle = try SketchRectangleResize.find(in: source, selection: selection)
                        let resize = SketchRectangleChange(rectangle: rectangle, requested: requested)
                        let result = try resize.apply(to: source, projected: unavailable, formulas: existing)
                        return (resize, result)
                    }
                    let (resize, updated) = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
                    draft = updated.draft
                    for id in updated.changedLengths { formulas.removeValue(forKey: .scalar(id)) }
                    validation = .resize(resize)
                    let prior = resize.rectangle.size
                    resizeReceipt = ["beforeMM": [prior.x, prior.y], "afterMM": [requested.x, requested.y],
                                     "edgeIDs": resize.rectangle.edgeIDs.sorted().map(\.description),
                                     "changedLengthIDs": updated.changedLengths.sorted().map(\.description)]
                case .rectangularPattern, .circularPattern, .detachPattern, .removePattern:
                    draft = try editingPattern(type, change, draft: draft, manifest: part.package.manifest, formulas: &formulas)
                case .mirror:
                    let sources: [CADID] = try change.required("entities")
                    let axis: CADID = try change.required("axis")
                    let selected = Set(sources)
                    guard !selected.isEmpty, !selected.contains(axis), selected.count == sources.count else {
                        throw MCPFailure("Choose distinct curves other than the mirror axis.")
                    }
                    if try change.optional("linked") ?? true {
                        draft = try draft.settingSketchMirror(.init(sourceIDs: sources, axisID: axis))
                    } else {
                        guard selected.isDisjoint(with: projected), selected.isDisjoint(with: draft.linkedGeneratedEntities) else {
                            throw MCPFailure("Make projected and linked curves independent before copying them.")
                        }
                        let reflection = try draft.mirror(selected, across: axis)
                        let manifest = part.package.manifest
                        formulas = try reflection.dimensionFormulas(copying: formulas, from: draft,
                            parameters: manifest.parameterResolution().values, parameterIdentities: manifest.parameterIDsByName)
                        draft = reflection.draft
                        func mapping(_ pairs: [CADID: CADID]) -> [String: String] {
                            Dictionary(uniqueKeysWithValues: pairs.map { ($0.key.description, $0.value.description) })
                        }
                        independentMirrors.append(["axis": axis.description, "entityIDs": mapping(reflection.entityIDs),
                                                   "constraintIDs": mapping(reflection.constraintIDs)])
                    }
                case .replaceMirrorAxis, .detachMirror, .removeMirror:
                    let id: CADID = try change.required("mirrorID")
                    guard let link = draft.mirrorLinks.first(where: { $0.id == id }) else {
                        throw MCPFailure("Choose a current mirrorID in this sketch.")
                    }
                    if type == .replaceMirrorAxis {
                        draft = try draft.settingSketchMirror(.init(id: id, sourceIDs: link.sourceIDs, axisID: change.required("axis")))
                    } else if type == .detachMirror {
                        draft.makeSketchMirrorIndependent(id)
                    } else {
                        draft = try draft.removingSketchMirror(id)
                    }
                case .offsetOutline, .editOutline:
                    let outward: Bool = try change.required("outward")
                    let manifest = part.package.manifest
                    let parameters = try manifest.parameterResolution().values
                    let formula = try (change.values["distance"] as? String).map(sketchFormula)
                    let distance: Double = try formula?.evaluate(as: .length, parameters: parameters, namesByID: manifest.parameterNamesByID)
                        ?? change.required("distance")
                    if type == .editOutline {
                        let id: CADID = try change.required("outlineID")
                        draft = try draft.editingOutlineOffset(id, distance: distance, outward: outward).draft
                        formulas[.outlineOffset(id)] = formula
                    } else {
                        let seed: CADID = try change.required("entity")
                        if try change.optional("linked") ?? true {
                            draft = try draft.linkedOffsetOutline(from: seed, distance: distance, outward: outward).draft
                            guard let link = draft.outlineOffsets.last else { throw MCPFailure("Could not link this outline.") }
                            formulas[.outlineOffset(link.id)] = formula
                        } else {
                            let offset = try draft.offsetOutline(from: seed, distance: distance, outward: outward)
                            formulas = try offset.dimensionFormulas(copying: formulas, from: draft, distance: distance,
                                distanceFormula: formula, outward: outward, parameters: parameters, parameterIdentities: manifest.parameterIDsByName)
                            draft = offset.draft
                            independentOutlines.append(["entity": seed.description, "copyIDs": offset.copiedIDs.sorted().map(\.description)])
                        }
                    }
                case .detachOutline:
                    let id: CADID = try change.required("outlineID")
                    guard draft.outlineOffsets.contains(where: { $0.id == id }) else { throw MCPFailure("Choose a current outlineID.") }
                    draft.makeOutlineOffsetIndependent(id)
                    formulas[.outlineOffset(id)] = nil
                case .trim, .extend:
                    let entity: CADID = try change.required("entity")
                    guard !projected.contains(entity), !draft.linkedGeneratedEntities.contains(entity) else {
                        throw MCPFailure("Make this curve independent before trimming or extending it.")
                    }
                    let span = try await sketchSpanChange(change, entity: entity, draft: draft, formulas: formulas)
                    draft = span.draft
                    spanEdits.append(span.receipt)
                case .filletCorner, .chamferCorner:
                    let ids: [CADID] = try change.required("entities")
                    guard ids.count == 2, ids[0] != ids[1], projected.isDisjoint(with: ids),
                          draft.linkedGeneratedEntities.isDisjoint(with: ids) else {
                        throw MCPFailure("Pick two different editable lines meeting at one corner.")
                    }
                    let manifest = part.package.manifest
                    func length(_ field: String) throws -> SketchDimensionInput {
                        guard let text = change.values[field] as? String else {
                            return .init(value: try change.required(field))
                        }
                        let formula = try sketchFormula(text)
                        let value = try formula.evaluate(as: .length, parameters: manifest.parameterResolution().values,
                                                         namesByID: manifest.parameterNamesByID)
                        return .init(value: value, formula: formula)
                    }
                    let released: [SketchConstraint], output: CADID, removed: [Curve]
                    var dimensions: [String: String] = [:]
                    if type == .filletCorner {
                        let radius = try length("radius")
                        let corner = try draft.filletCorner(between: ids[0], and: ids[1], radius: radius.value)
                        draft = corner.draft; output = corner.arcID; released = corner.releasedConstraints; removed = corner.removed
                        dimensions["radius"] = corner.radiusConstraintID.description
                        formulas[.scalar(corner.radiusConstraintID)] = radius.formula
                    } else {
                        let first = try length("firstSetback")
                        let second = try object["secondSetback"] == nil ? nil : length("secondSetback")
                        let corner = try draft.chamferCorner(between: ids[0], and: ids[1], firstSetback: first.value, secondSetback: second?.value)
                        draft = corner.draft; output = corner.bevelID; released = corner.releasedConstraints; removed = corner.removed
                        dimensions["firstSetback"] = corner.firstSetbackConstraintID.description
                        formulas[.scalar(corner.firstSetbackConstraintID)] = first.formula
                        if let id = corner.secondSetbackConstraintID {
                            dimensions["secondSetback"] = id.description
                            formulas[.scalar(id)] = second?.formula
                        }
                    }
                    let losses = releasedSketchConstraints(released, formulas: formulas)
                    let spans = removed.compactMap { curve -> Object? in
                        guard case .line(let start, let end) = curve else { return nil }
                        return ["start": [start.x, start.y], "end": [end.x, end.y]]
                    }
                    corners.append(["type": type.rawValue, "entityID": output.description, "constraintIDs": dimensions,
                                    "sourceIDs": ids.map(\.description), "removedSpansMM": spans, "releasedConstraints": losses])
                case .translate, .rotate, .scale:
                    let entities: [CADID] = try change.required("entities")
                    let selected = Set(entities)
                    guard !selected.isEmpty, selected.count == entities.count else { throw MCPFailure("Select distinct sketch curves.") }
                    let pivot = try object["pivotMM"] == nil ? Point2.zero : point2(change, "pivotMM")
                    let transform: SketchTranslation
                    if type == .translate {
                        transform = try draft.translating(selected, by: point2(change, "translationMM"), excludingProjected: projected)
                    } else if type == .rotate {
                        let degrees: Double = try change.required("angleDegrees")
                        transform = try draft.rotating(selected, by: degrees * (.pi / 180), around: pivot, excludingProjected: projected)
                    } else {
                        transform = try draft.scaling(selected, by: change.required("factor"), around: pivot, excludingProjected: projected)
                    }
                    let manifest = part.package.manifest
                    formulas = try transform.transportingSketchFormulas(formulas, from: draft,
                        parameters: manifest.parameterResolution().values, parameterIdentities: manifest.parameterIDsByName)
                    draft = transform.draft
                case .setDimension:
                    let index = try editableConstraint(change, in: draft, projected: projected)
                    try setSketchDimension(change, on: &draft.constraints[index], formulas: &formulas)
                case .setConstruction:
                    try setSketchConstruction(change, in: &draft)
                case .addConstraint:
                    let definition = Arguments(values: try change.object("definition"))
                    let alias = try sketchAlias(definition, availableIn: aliases, subject: "constraint")
                    let constraint = try addSavedSketchConstraint(definition, to: &draft, added: added, projected: projected, formulas: &formulas)
                    aliases[alias] = constraint.id
                    if SceneDocument.stagedSketchRelationKinds.contains(constraint.kind) { relations.insert(constraint.id) }
                case .removeConstraint:
                    let index = try editableConstraint(change, in: draft, projected: projected)
                    let removed = draft.constraints.remove(at: index)
                    for field in SketchDimensionField.fields(of: removed) { formulas[field] = nil }
                case .projectEdge, .replaceEdge:
                    let source = Arguments(values: try change.object("edge"))
                    let bodyID: CADID = try source.required("body"), writer: CADID = try source.required("featureID")
                    let key: String = try source.required("reference")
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
                        entity = CADID()
                        added[alias] = entity
                    }
                    let projection = try await SketchBoundaryProjection.project(edge: key, on: body, frame: solved.frame,
                        owner: part.package.manifest.componentOwner(ofFeature: id), evaluation: part, geometry: geometry,
                        draft: draft, existing: inputs, entity: entity, replacing: replacing,
                        construction: change.optional("construction") ?? false)
                    let updated = SketchBoundaryProjection.merging(projection.links, into: inputs, replacing: replacing ? [entity] : [])
                    guard updated != inputs else { throw MCPFailure("Choose a different source edge.") }
                    inputs = updated
                    draft = projection.draft
                    projected.insert(entity)
                    worldIDs.insert(entity)
                case .projectFaceBoundary, .replaceFaceBoundary:
                    let ids = type == .replaceFaceBoundary ? try linkedEntities(change, in: projected) : []
                    let face = try planarFace(Arguments(values: change.object("face")), in: part)
                    guard part.bodies(before: id).contains(where: { $0.version == face.body.version }) else {
                        throw MCPFailure("Choose a source body available before the edited sketch.")
                    }
                    let owner = part.package.manifest.componentOwner(ofFeature: id)
                    let boundary = try await SketchBoundaryProjection.project(face: face.key, on: face.body, frame: solved.frame,
                        owner: owner, evaluation: part, geometry: geometry, draft: draft, existing: inputs, replacing: ids,
                        construction: change.optional("construction") ?? false)
                    draft = boundary.draft
                    inputs = SketchBoundaryProjection.merging(boundary.links, into: inputs, replacing: ids)
                    projected.formUnion(boundary.links.projectedEntityIDs)
                    worldIDs.formUnion(boundary.links.projectedEntityIDs)
                case .detachProjections:
                    let ids = try linkedEntities(change, in: projected)
                    for id in ids { SketchProjection.makeIndependent(id, in: &draft) }
                    inputs.removeAll { if case .projectedEdge(_, _, let id) = $0 { ids.contains(id) } else { false } }
                    projected.subtract(ids)
                    worldIDs.subtract(ids)
                case .deleteEntities, .removeOutline:
                    let entities: [CADID]
                    if type == .removeOutline {
                        let id: CADID = try change.required("outlineID")
                        guard let link = draft.outlineOffsets.first(where: { $0.id == id }) else { throw MCPFailure("Choose a current outlineID.") }
                        entities = link.outputIDs
                    } else {
                        entities = try change.required("entities")
                    }
                    let selection = Set(entities)
                    guard !selection.isEmpty, selection.count == entities.count,
                          selection.isSubset(of: Set(draft.entities.map(\.id))) else {
                        throw MCPFailure("Choose one or more distinct entities in the current sketch.")
                    }
                    let removal = draft.delete(selection)
                    projected.subtract(removal.entityIDs)
                    inputs.removeAll { if case .projectedEdge(_, _, let id) = $0 { removal.entityIDs.contains(id) } else { false } }
                    deletions.append(removal)
                }
            } catch {
                throw MCPFailure("Sketch edit \(index + 1). \(error.localizedDescription)")
            }
        }
        let remainingConstraints = Set(draft.constraints.map(\.id))
        let baseline: SketchDraft? = if remainingConstraints.isDisjoint(with: relations) {
            nil
        } else {
            draftWithoutRelations(draft, dropping: relations)
        }
        guard draft != solved.solution.sketch || formulas != priorFormulas || inputs != original.inputs || worldIDs != parameters.worldProjectedEdgeIDs else {
            return (original, nil, nil, sketchEditReceipt(for: original))
        }
        let entities = Set(draft.entities.map(\.id))
        var feature = original
        feature.inputs = inputs
        feature.parameters = .sketch(.init(frame: parameters.usesPlacedFaceSupport ? parameters.frame : solved.supportFrame,
                                           draft: draft, planeOffset: parameters.planeOffset, planeAngle: parameters.planeAngle,
                                           pathAngle: parameters.pathAngle, pathDistance: parameters.pathDistance,
                                           worldProjectedEdgeIDs: worldIDs.intersection(entities),
                                           usesPlacedFaceSupport: parameters.usesPlacedFaceSupport))
        feature.expressions = savedSketchExpressions(formulas, for: feature)
        var receipt = sketchEditReceipt(for: feature, constraintIDs: aliases.filter { remainingConstraints.contains($0.value) },
                                        deletions: deletions, independentMirrors: independentMirrors, independentOutlines: independentOutlines)
        if !profiles.isEmpty { receipt["profiles"] = profiles }
        if !added.isEmpty { receipt["entityIDs"] = added.filter { entities.contains($0.value) }.mapValues(\.description) }
        if !corners.isEmpty { receipt["corners"] = corners }
        if !spanEdits.isEmpty { receipt["spanEdits"] = spanEdits }
        receipt["rectangleResize"] = resizeReceipt
        receipt["copy"] = copyReceipt
        return (feature, baseline, validation, receipt)
    }

    private func sketchEditReceipt(for feature: Feature, constraintIDs: [String: CADID] = [:], deletions: [SketchDeletion] = [],
                                   independentMirrors: [Object] = [], independentOutlines: [Object] = []) -> Object {
        var result: Object = [:]
        result["constraintIDs"] = constraintIDs.mapValues(\.description)
        result["projectedEntityIDs"] = feature.inputs.projectedEntityIDs.map(\.description)
        if case .sketch(let parameters) = feature.parameters {
            let draft = parameters.draft
            result["patterns"] = sketchPatternEntries(draft, expressions: feature.expressions)
            result["mirrors"] = draft.mirrorLinks.map { link -> Object in
                ["mirrorID": link.id.description, "axis": link.axisID.description,
                 "sourceIDs": link.sourceIDs.map(\.description), "copyIDs": link.activeOutputIDs.map(\.description)]
            }
            result["independentMirrors"] = independentMirrors
            result["outlines"] = draft.outlineOffsets.map { link -> Object in
                ["outlineID": link.id.description, "entity": link.seed.description, "distanceMM": link.distance,
                 "outward": link.outward, "sourceIDs": link.sourceIDs.map(\.description), "copyIDs": link.outputIDs.map(\.description)]
            }
            result["independentOutlines"] = independentOutlines
        }
        if !deletions.isEmpty {
            result["deletions"] = deletions.map { deletion in
                ["entityIDs": deletion.entityIDs.sorted().map(\.description),
                 "constraintIDs": deletion.constraintIDs.sorted().map(\.description),
                 "outlineIDs": deletion.outlineIDs.sorted().map(\.description),
                 "patternIDs": deletion.patternIDs.sorted().map(\.description),
                 "mirrorIDs": deletion.mirrorIDs.sorted().map(\.description)]
            }
        }
        return result
    }

    private func editingPattern(_ type: SavedSketchEdit, _ args: Arguments, draft: SketchDraft,
                                manifest: PartManifest, formulas: inout [SketchDimensionField: ParameterFormula]) throws -> SketchDraft {
        let prior: CADID? = try args.optional("patternID")
        let id = prior ?? CADID()
        let grid = draft.rectangularPatterns.first { $0.id == id }
        let orbit = draft.circularPatterns.first { $0.id == id }
        if type == .detachPattern || type == .removePattern {
            guard grid != nil || orbit != nil else { throw MCPFailure("Choose a current patternID in this sketch.") }
            for field in SketchPatternDimension.allCases { formulas[.pattern(id, field)] = nil }
            if type == .removePattern {
                return try draft.settingSketchPatterns(rectangular: draft.rectangularPatterns.filter { $0.id != id },
                                                       circular: draft.circularPatterns.filter { $0.id != id }, validatingPlacement: false)
            }
            var detached = draft
            if grid != nil { detached.makeRectangularPatternIndependent(id) }
            else { detached.makeCircularPatternIndependent(id) }
            return detached
        }
        let rectangular = type == .rectangularPattern
        let sources: [CADID]
        if prior != nil {
            guard args.values["entities"] == nil, let existing = rectangular ? grid?.sourceIDs : orbit?.sourceIDs else {
                throw MCPFailure("Replace a pattern of the same kind by ID and omit entities.")
            }
            sources = existing
        } else {
            sources = try args.required("entities")
        }
        let fields = rectangular ? SketchPatternDimension.rectangularFields : SketchPatternDimension.circularFields
        let layout = Arguments(values: try args.object("layout"))
        let required = fields.filter { $0 != .gridAngle }.map(Self.sketchLayoutKey)
        let supplied = Set(layout.values.keys)
        guard supplied.isSuperset(of: required), supplied.isSubset(of: fields.map(Self.sketchLayoutKey)) else {
            throw MCPFailure("Supply the layout with \(required.joined(separator: ", ")).")
        }
        let parameters = try manifest.parameterResolution().values
        func value(_ field: SketchPatternDimension) throws -> Double {
            let key = SketchDimensionField.pattern(id, field)
            let name = Self.sketchLayoutKey(field)
            if field == .gridAngle, layout.values[name] == nil {
                // Legacy four-field layout edits retain both the solved angle and its binding.
                return grid?.angle ?? 0
            }
            if let source = layout.values[name] as? String {
                // A layout read from get_sketch can contain text authored in another
                // unit system or bound to a parameter that has since been renamed.
                let formula: ParameterFormula
                if let saved = formulas[key], saved.text == source { formula = saved }
                else { formula = try sketchFormula(source) }
                formulas[key] = formula
                return try formula.evaluate(as: field.parameterKind, parameters: parameters, namesByID: manifest.parameterNamesByID)
            }
            formulas[key] = nil
            let number: Double = try layout.required(name)
            return field.parameterKind == .angle ? number * (.pi / 180) : number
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
        let entities: [CADID] = try args.required("entities")
        let ids = Set(entities)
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
        let constraint = draft.constraints[index]
        guard constraint.kind != .lockCurve, !constraint.anchorsProjectedCurve(in: projected) else {
            throw MCPFailure("The projected edge controls this constraint. Make the projection independent before editing its anchor.")
        }
        return index
    }

    private func setSketchDimension(_ args: Arguments, on constraint: inout SketchConstraint,
                                    formulas: inout [SketchDimensionField: ParameterFormula]) throws {
        let field: SavedSketchDimension = try args.required("field")
        let amount: Double? = try args.optional("value")
        let source: String? = try args.optional("formula")
        guard amount != nil || source != nil else { throw MCPFailure("Supply a value, formula, or both for the driving dimension.") }
        let formula = try source.map(sketchFormula)
        let edit: SketchDimensionEdit
        switch (field, constraint.value) {
        case (.scalar, .scalar(let prior)):
            let value = amount.map { constraint.kind == .angle ? $0 * (.pi / 180) : $0 } ?? prior
            edit = .scalar(value, formula: formula)
        case (.x, .point(let prior)):
            edit = .point(x: amount ?? prior.x, y: nil, xFormula: formula)
        case (.y, .point(let prior)):
            edit = .point(x: nil, y: amount ?? prior.y, yFormula: formula)
        default: throw MCPFailure("Choose a scalar driving dimension or a Fix Point coordinate that matches this constraint.")
        }
        constraint.value = edit.applying(to: constraint.value)
        for field in edit.fields(of: constraint.id) { formulas[field] = edit.formula(for: field) }
    }

    private func setSketchConstruction(_ args: Arguments, in draft: inout SketchDraft) throws {
        let id: CADID = try args.required("entity")
        let construction: Bool = try args.required("construction")
        guard let index = draft.entities.firstIndex(where: { $0.id == id }), draft.entities[index].curve.isProfileEdge else {
            throw MCPFailure("Choose a current sketch curve to set its construction flag.")
        }
        guard !draft.linkedGeneratedEntities.contains(id) else {
            throw MCPFailure("Edit the linked operation or make its output independent before changing this construction flag.")
        }
        draft.entities[index].construction = construction
    }

    private func addSavedSketchConstraint(_ args: Arguments, to draft: inout SketchDraft, added: [String: CADID],
                                          projected: Set<CADID>, formulas: inout [SketchDimensionField: ParameterFormula]) throws -> SketchConstraint {
        let kind: SketchConstraint.Kind = try args.required("type")
        let refs = try args.array("references").map { value in
            try sketchReference(value) { reference in
                let key: String = try reference.required("entity")
                if let id = added[key] { return id }
                return try reference.required("entity")
            }
        }
        let entities = Set(draft.entities.map(\.id))
        guard refs.compactMap(\.entityId).allSatisfy(entities.contains),
              refs.contains(where: { $0.entityId.map { !projected.contains($0) } == true }),
              let choice = draft.constraintChoices(for: refs).first(where: { $0.kind == kind }) else {
            throw MCPFailure("Choose compatible \(kind.title) references including an editable entity and a relation that is not already applied.")
        }
        let id = CADID()
        let dimension = try sketchConstraintValue(args, choice: choice, id: id, in: draft.coordinateSpace)
        let constraint = SketchConstraint(choice.kind, choice.references, dimension.value, id: id)
        draft.constraints.append(constraint)
        for expression in dimension.expressions {
            if case .sketchDimension(let field) = expression.field { formulas[field] = expression.formula }
        }
        return constraint
    }

    private func draftWithoutRelations(_ draft: SketchDraft, dropping relations: Set<CADID>) -> SketchDraft {
        var baseline = draft
        baseline.constraints.removeAll { relations.contains($0.id) }
        return baseline
    }

    private func savedSketchExpressions(_ formulas: [SketchDimensionField: ParameterFormula], for feature: Feature) -> [FeatureExpression] {
        let active = feature.parameters.expressionFields.map(\.0)
        let allowed = Set(active)
        var pending = formulas
        var expressions = feature.expressions.compactMap { expression -> FeatureExpression? in
            guard case .sketchDimension(let field) = expression.field else { return expression }
            guard allowed.contains(expression.field), let formula = pending.removeValue(forKey: field) else { return nil }
            return .init(field: expression.field, formula: formula)
        }
        for field in active {
            if case .sketchDimension(let dimension) = field, let formula = pending.removeValue(forKey: dimension) {
                expressions.append(.init(field: field, formula: formula))
            }
        }
        return expressions
    }
}
