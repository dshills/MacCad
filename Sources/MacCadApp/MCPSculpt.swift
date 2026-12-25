import Foundation
import MacCadCore
import MacCadSketch
import simd

struct SculptEditorItem: Identifiable { let id = UUID(); var featureID: CADID? }

struct SculptDraft: Equatable {
    var id = CADID(), editing = false, design = SculptDesign(), source: BodyVersion?

    @MainActor
    init(featureID: CADID?, in part: PartEvaluation) throws {
        guard let featureID else { return }
        guard let f = part.package.manifest.features.first(where: { $0.id == featureID && $0.enabled }),
              case .spatial(.sculpt(let saved)) = f.parameters else { throw MCPFailure("Choose an enabled Sculpt feature.") }
        design = saved; id = featureID; editing = true
        if case .target(let v)? = f.inputs.first { source = v }
    }

    mutating func use(_ cage: SculptDesign.Cage) { design.seed = .custom; design.center = nil; design.size = nil; design.cage = cage }

    struct CageEdit {
        let before, after: SculptDraft

        /// Restore only what this edit changed, keeping later modifiers and settings.
        func undo(in current: SculptDraft) -> SculptDraft {
            var draft = current
            func restore<Value: Equatable>(_ key: WritableKeyPath<SculptDraft, Value>) {
                if before[keyPath: key] != after[keyPath: key] { draft[keyPath: key] = before[keyPath: key] }
            }
            restore(\.source); restore(\.design.seed); restore(\.design.size); restore(\.design.center)
            restore(\.design.divisions); restore(\.design.sharpness); restore(\.design.cage)
            restore(\.design.operations); restore(\.design.pocket)
            return draft
        }
    }

    mutating func fit(_ ids: [CADID], in part: PartEvaluation, gap: Double, stock: Double) throws {
        let selected = Set(ids)
        let targets = part.bodies.filter { selected.contains($0.id) }
        guard !editing, !ids.isEmpty, selected.count == ids.count, targets.count == ids.count else {
            throw MCPFailure("Choose distinct current bodies for a new cover.")
        }
        let bounds = targets.map { $0.scene.properties }
        let low = bounds.reduce(bounds[0].minimum) { simd_min($0,$1.minimum) }
        let high = bounds.reduce(bounds[0].maximum) { simd_max($0,$1.maximum) }
        design = try .cover(low: low, high: high, gap: gap, stock: stock)
        source = nil
    }

    @MainActor
    func run(in doc: SceneDocument, revision: UInt64, preview: Bool) async throws -> EvaluatedBody {
        guard doc.canStartFeature, !doc.isExporting else { throw MCPFailure("Finish the current operation first.") }
        let inputs = source.map { [FeatureInput.target($0)] } ?? []; try design.validate(inputs: inputs)
        let parameters = Feature.Parameters.spatial(.sculpt(design)); var package = doc.part.package
        if editing {
            guard let i = package.manifest.features.firstIndex(where: { $0.id == id }),
                  package.manifest.features[i].inputs == inputs else { throw MCPFailure("Create a new Sculpt to change the source body.") }
            package.manifest.features[i].parameters = parameters
        } else {
            package.manifest.features.append(Feature(parameters, inputs: inputs, id: id, componentID: doc.activeComponentID ?? package.manifest.components.first?.id))
        }
        let result = try await doc.evaluateMCPModel(at: revision, selection: id, preview: preview) { history in
            let candidate = try await history.prepare(package, editing: id)
            guard candidate.result.versions.keys.contains(where: { $0.featureId == id }) else {
                throw MCPFailure("The sculpt did not form a solid. Reduce the displacement or check the cage.")
            }
            return candidate
        }
        guard let value = result.versions.first(where: { $0.key.featureId == id })?.value else { throw MCPFailure("Missing sculpt result.") }
        return value
    }
}

extension MacCadMCP {
    static let sculptTool: Tool = {
        let edge = array(integer, min: 2, max: 2), axis = choice(SculptDesign.Axis.self)
        let operation = modelingObject(["kind": choice(SculptDesign.Operation.Kind.self), "axis": axis, "amount": number, "start": number,
                                        "end": number, "path": array(xyz, min: 2, max: 128), "offsets": array(xyz, min: 27, max: 27)],
                                       requiring: ["kind", "axis", "amount"])
        let cage = modelingObject(["vertices": array(xyz, min: 4, max: 512), "faces": array(array(integer, min: 3, max: 32), min: 4, max: 512),
                                   "creases": array(edge, min: 0, max: 1024)], requiring: ["vertices", "faces"])
        let design = modelingObject(["seed": choice(SculptDesign.Seed.self), "size": xyz, "center": xyz, "divisions": integer,
                                     "sharpness": number, "cage": cage, "operations": array(operation, min: 0, max: 12),
                                     "pocket": modelingObject(["low":xyz, "high":xyz], requiring:["low","high"])], requiring: ["seed"])
        let move = modelingObject(["vertices": array(integer, min: 1, max: 512), "deltaMM": xyz, "normalMM": number, "radius": number, "mirror": axis],
                                  requiring: ["vertices"])
        let fit = modelingObject(["bodies": array(string,min:1,max:4096), "gapMM":number, "stockMM":number], requiring:["bodies","gapMM","stockMM"])
        return tool("sculpt", """
            Create, inspect or edit a subdivision solid or a faceted deformation of a source solid.
            Supply design or an existing featureID. Dimensions in component XYZ mm. divisions 0–3,
            sharpness 0 smooth to 1 angular. Custom closed cage faces and crease edges index vertices
            from zero. Optional loop splits opposite edges, refine subdivides the cage, move displaces
            vertices (select both edge endpoints or all face corners), in that order. Optional mirror
            axis reflects the move about cage center. Returns controls and zero-based edges.
            Move with deltaMM or normalMM (signed distance along one vertex, edge or face normal).
            Instead of design, fit a new open-bottom cover around a snapshot of the named bodies.
            gapMM pads their bounds. stockMM adds nominal outside stock, not a minimum thickness.
            Pocket stays fixed while sculpting. inspectBends returns preview face centers' maximum
            adjacent normal turn in radians/mm in face order, not exact surface curvature.
            Modifier amount is degrees for bend/twist or fractional gain for taper/bulge/stretch.
            Use amount 0 for path (XYZ centerline) and lattice (27 XYZ offsets, X fastest).
            start/end inside 0–1 protect outer stations. seed body requires sourceBodyID on creation,
            produces a new linked faceted solid, 4096 triangles max. Use preview:true before applying.
            """, ["revision": integer, "featureID": string, "sourceBodyID": string, "design": design,
                  "loop": edge, "refine": boolean, "move": move, "fit":fit, "inspectBends":boolean, "preview": boolean], requiring: ["revision"])
    }()

    func sculpt(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let revision = doc.part.package.manifest.revision
        let id: CADID? = try args.optional("featureID"), source: CADID? = try args.optional("sourceBodyID"), design: SculptDesign? = try args.optional("design")
        struct Fit: Decodable { let bodies:[CADID], gapMM:Double, stockMM:Double }
        let fit: Fit? = try args.optional("fit")
        let inspect: Bool = try args.optional("inspectBends") ?? false
        guard id != nil || design != nil || fit != nil else { throw MCPFailure("Supply a sculpt design, fit or an existing featureID.") }
        var draft = try SculptDraft(featureID: id, in: doc.part)
        if let fit {
            guard design == nil, source == nil else { throw MCPFailure("Fit supplies its own cage and pocket.") }
            try draft.fit(fit.bodies, in:doc.part, gap:fit.gapMM, stock:fit.stockMM)
        }
        if let design { draft.design = design }
        if let source {
            guard id == nil, let body = doc.part.bodies.first(where: { $0.version.bodyId == source }) else { throw MCPFailure("Select a current body for a new Sculpt.") }
            draft.source = body.version
        }
        struct Move: Decodable { let vertices: [Int], deltaMM: SIMD3<Double>?, normalMM: Double?, radius: Double?, mirror: SculptDesign.Axis? }
        let loop: [Int]? = try args.optional("loop"), move: Move? = try args.optional("move")
        let refine: Bool = try args.optional("refine") ?? false, preview: Bool = try args.optional("preview") ?? false
        if let loop { guard loop.count == 2 else { throw MCPFailure("Choose two edge vertices.") }; draft.use(try draft.design.editableControls().loop(loop[0], loop[1])) }
        if refine { draft.use(try draft.design.editableControls().refined(sharpness: draft.design.sharpness ?? 0)) }
        if let move {
            let cage = try draft.design.editableControls()
            let delta: SIMD3<Double>
            switch (move.deltaMM,move.normalMM) {
            case (.some(let vector),nil): delta = vector
            case (nil,.some(let distance)): delta = try cage.direction(of:move.vertices) * distance
            default: throw MCPFailure("Specify either deltaMM or normalMM.")
            }
            draft.use(try cage.moving(move.vertices, by:delta, radius: move.radius ?? 0, mirror: move.mirror))
        }
        let mesh = draft.source.flatMap { doc.part.versions[$0]?.scene.mesh }
        let bends = inspect ? try draft.design.resolved(source: mesh).bending() : nil
        let body: EvaluatedBody
        if design == nil, loop == nil, !refine, move == nil, fit == nil {
            guard let current = doc.part.versions.first(where: { $0.key.featureId == draft.id })?.value else { throw MCPFailure("Missing sculpt.") }
            body = current
        } else { body = try await draft.run(in: doc, revision: revision, preview: preview) }
        let cage = draft.source == nil ? try draft.design.editableControls() : nil
        return Self.compact([
            "revision": doc.part.package.manifest.revision, "featureID": draft.id.description, "preview": preview,
            "bodyID": body.version.bodyId.description, "design": try json(draft.design), "volumeMM3": body.scene.properties.volume,
            "sourceBodyID": draft.source?.bodyId.description, "controls": try cage.map { try json($0) }, "edges": cage?.edgePairs,
            "bendRadiansPerMM": bends, "maxBendRadiansPerMM": bends?.max()
        ])
    }
}
