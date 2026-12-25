import CoreGraphics
import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct SurfaceEdit: Identifiable {
    var id = CADID()
    var design: SurfaceDesign
    var editing = false
    var mutual: (id:CADID,design:SurfaceDesign)?
    var driven: [ModelInputError.Field] = []

    static func existing(_ id: CADID, in part: PartEvaluation) -> Self? {
        guard let feature = part.package.manifest.features.first(where: { $0.id == id && $0.enabled }),
              case .spatial(.surface(let design)) = feature.parameters else { return nil }
        return Self(id: id, design: design, editing: true, driven: feature.expressions.map(\.field))
    }
}

extension SurfaceEdit {
    static var starter: SurfaceEdit {
        let left = SurfaceDesign.Patch(heights: [0,12,12,0, 4,26,26,4, 8,34,34,8, 10,36,36,10])
        let right = SurfaceDesign.Patch(heights: [10,36,36,10, 8,24,24,8, 5,19,19,5, 0,8,8,0])
        return SurfaceEdit(design: .init(patches: [left,right]))
    }

    /// Both faces share one seam, so the second follows edits made to the first after Trim both.
    func resolvedMutual() throws -> (id: CADID, design: SurfaceDesign)? {
        guard let mutual, let region = mutual.design.region else { return self.mutual }
        var cutter = design
        cutter.region = nil; cutter.trimSource = nil
        return (mutual.id, try mutual.design.trimmed(by: cutter, keepUV: region.keepUV))
    }

    @MainActor
    func run(in document: SceneDocument, revision: UInt64, preview: Bool) async throws -> EvaluatedBody {
        guard document.canStartFeature, !document.isExporting else { throw MCPFailure("Finish the current operation first.") }
        try design.validate()
        let mutual = try resolvedMutual()
        var package = document.part.package
        let parameters = Feature.Parameters.spatial(.surface(design))
        let links = design.surfaceSources.map(FeatureInput.featureSource)
        if let mutual {
            guard let second=package.manifest.features.firstIndex(where:{$0.id == mutual.id}) else {
                throw MCPFailure("The second surface is no longer available.")
            }
            package.manifest.features[second].parameters = .spatial(.surface(mutual.design))
        }
        if editing {
            guard Self.existing(id, in: document.part) != nil,
                  let i = package.manifest.features.firstIndex(where: { $0.id == id }) else {
                throw MCPFailure("Choose an enabled Surface feature.")
            }
            let feature=package.manifest.features[i]
            if !feature.expressions.isEmpty, case .spatial(.surface(let old))=feature.parameters,
               old.cage?.rows != design.cage?.rows || old.cage?.columns != design.cage?.columns || old.matches != design.matches {
                throw MCPFailure("Detach the parameter drives in Shape Study before changing the cage dimensions or linked rim.")
            }
            package.manifest.features[i].parameters = parameters
            package.manifest.features[i].inputs = links
        } else {
            let owner = document.activeComponentID ?? package.manifest.components.first?.id
            package.manifest.features.append(Feature(parameters, inputs:links, id:id, componentID:owner))
        }
        let result = try await document.evaluateMCPModel(at: revision, selection:id, preview:preview) { history in
            let candidate = try await history.prepare(package, editing:id)
            guard candidate.result.states[id] == .valid,
                  candidate.result.versions.keys.contains(where: { $0.featureId == id }) else {
                throw MCPFailure(candidate.result.states[id]?.message ?? "Could not build the surface. Check the span boundaries and depth.")
            }
            if let mutual, candidate.result.states[mutual.id] != .valid {
                throw MCPFailure("The other keep point did not produce a valid face.")
            }
            return candidate
        }
        guard let body = result.versions.first(where: { $0.key.featureId == id })?.value else {
            throw MCPFailure("Could not retrieve the surface result.")
        }
        return body
    }
}

private extension SurfaceDesign.Cage {
    mutating func setWeight(_ weight: Double, at index: Int) {
        if weights == nil { weights = Array(repeating: 1, count: poles.count) }
        weights?[index] = weight
    }
}

extension SurfaceDesign.Edge {
    var title: String {
        switch self {
        case .uStart: "U start"; case .uEnd: "U end"; case .vStart: "V start"; case .vEnd: "V end"
        }
    }
}

private extension SurfaceDesign.Field {
    var title: String {
        switch self {
        case .bend: "Bend · |κ|max /mm"; case .gaussian: "Gaussian · /mm²"
        case .slope: "Inclination · °"; case .lift: "Height · mm"
        }
    }
}

private extension SurfaceDesign.Border {
    var title: String { self == .free ? "Off" : rawValue.capitalized }
}

extension MacCadMCP {
    static let surfaceTool: Tool = {
        @MainActor func vector(_ count: Int) -> Object {
            ["type":"array", "items": number, "minItems":count, "maxItems":count]
        }
        let offsets: Object = ["type":"array","minItems":16,"maxItems":16,"items":vector(2)]
        let wing = modelingObject(["sweepMM":number,"riseMM":number,"tipScale":number,
                                   "twistDegrees":number,"symmetric":boolean],
                                  requiring:["sweepMM","riseMM","tipScale","twistDegrees","symmetric"])
        let pole = modelingObject(["weight":number,"patch":integer,"column":integer,"row":integer,"deltaMM":vector(3)],
                                  requiring:["patch","column","row","deltaMM"])
        let patch = modelingObject(["heights":vector(16), "fill":boolean,"offsets":offsets], requiring:["heights"])
        let patches: Object = ["type":"array","maxItems":64,"items":patch]
        let list: Object = ["type":"array","items":number,"maxItems":1024]
        let points: Object = ["type":"array","items":vector(3),"minItems":1,"maxItems":1024]
        let cage=modelingObject(["columns":integer,"degreeU":integer,"degreeV":integer,"poles":points,
                                 "weights":list,"knotsU":list,"knotsV":list],
                                requiring:["columns","degreeU","degreeV","poles"])
        let knot=modelingObject(["axis":choice(["U","V"]),"value":number],requiring:["axis","value"])
        let extend=modelingObject(["edge":choice(SurfaceDesign.Edge.allCases.map(\.rawValue)),
                                   "fraction":number],requiring:["edge","fraction"])
        let region=modelingObject(["cutter":cage,"trimU":vector(2),"trimV":vector(2),"keepUV":vector(2)],
                                  requiring:["cutter","trimU","trimV","keepUV"])
        let rim=choice(SurfaceDesign.Edge.allCases.map(\.rawValue))
        let match=modelingObject(["featureID":string,"edge":rim,"sourceEdge":rim,"reverse":boolean,
                                  "continuity":choice(["G0","G1","G2"])],requiring:["featureID","edge","sourceEdge","continuity"])
        let curves:Object = ["type":"array","items":points,"minItems":2,"maxItems":16]
        let sheets:Object = ["type":"array","items":string,"minItems":2,"maxItems":128]
        let fair = modelingObject(["hold":choice(SurfaceDesign.Continuity.self),
                                   "direction":choice(SurfaceDesign.FairDirection.self),
                                   "iterations":intRange(1...32), "maxDeviationMM":range(0.001...1000)],
                                  requiring:["hold","direction","iterations","maxDeviationMM"])
        let join=modelingObject(["featureID":string,"kind":choice(SurfaceDesign.Join.allCases.map(\.rawValue)),
                                 "reach":number,"endReach":number,"fromEdge":rim,"toEdge":rim,
                                 "reverse":boolean],requiring:["featureID","kind"])
        let seams: Object = ["type":"array", "maxItems":7, "items":choice(["G0","G1","G2"])]
        let design = modelingObject(["match":match,"otherMatches":array(match,min:1,max:3),"trimSource":string,"cage":cage,"region":region,"origin":vector(3),"axisU":vector(3),"axisV":vector(3),"width":number,"height":number,
                                     "depth":number,"patches":patches,"wing":wing,"continuity":choice(["G0","G1","G2"]),
                                     "trimU":vector(2),"trimV":vector(2),"endDepths":vector(3),
                                     "rows":integer,"seamsU":seams,"seamsV":seams], requiring:[])
        let sculpt = modelingObject(["liftMM":number, "spreadMM":vector(2),
                                     "border":choice(SurfaceDesign.Border.allCases.map(\.rawValue)),
                                     "mirrorU":boolean,"mirrorV":boolean], requiring:["liftMM","spreadMM"])
        return tool("surface", """
            Depth 0 creates a zero-thickness NURBS sheet. Supply network (2–16 arrays of 2–16 XYZ
            stations, V fastest) or boundary (four Bézier control arrays for U start/end then V
            start/end, opposite counts equal) instead of design. Both default to sheets. Use depthMM
            to thicken. Supply sew alone with 2–128 sheet feature IDs to form one associative solid.
            On a cage, match drives edge from an earlier featureID's sourceEdge with G0, G1 or G2
            continuity and optional reverse. inspectRim uses the same fields but only reports deviation.
            Use matches instead of match to set 1–4 linked rims together. All links replace previous
            rules. Use each target edge once. Overlapping pole constraints must agree. Auto-refines
            knots and elevates single-span degrees. Read seamReports for all links. clearMatch
            detaches all links. smooth (0–1) relaxes interior poles. Alternatively fair an untrimmed
            NURBS cage to reduce sampled normal curvature changes along U, V or both. Set fair.hold
            to G0/G1/G2 for 1/2/3 fixed bands at every rim, iterations 1–32 and maxDeviationMM
            0.001–1000 to bound motion of each pole and the front skin. Existing stronger links
            and Shape Study parameter-driven coordinates hold.
            The fairing report includes beforeRMSPerMM, afterRMSPerMM, sampledDeviationMM,
            maxPoleMoveMM and movedPoles. Preview before applying. With trimBy and keepUV, add
            linkTrim:true for an upstream live cutter or otherKeepUV for a simultaneous snapshot
            trim on both existing faces. Use clearRegion to undo a region trim on one feature.
            Create a NURBS wall using design.cage instead of patches. Supply degreeU, degreeV (1–7),
            columns and poles in component XYZ mm, V fastest. 2–32 poles per axis, optional positive
            weights and clamped expanded knotsU, knotsV (default open uniform). depth is offset opposite
            the local normal. Set zebra to 3D or Plan for analytic reflection values (contour at 0.5).
            Trim within 0–1. Set pole.patch=1 for component XYZ deltaMM and optional
            weight. insertKnot splits locally on U or V. extend continues an untrimmed NURBS edge
            (uStart, uEnd, vStart, vEnd) by fraction 0.001–1 of its terminal knot span. Old geometry
            is retained in a renormalized domain. projectMM projects a point array onto the trimmed
            front. intersect returns sampled intersection edges with another NURBS surface feature ID.
            trimBy takes a cutter feature ID (NURBS without region or one bicubic patch). Supply keepUV
            [u,v] strictly inside the region to retain. The cutter is copied into design.region.
            Use keepUV alone to reselect or clearRegion:true to restore the rectangular trim.
            Intersect and project use retained faces. Comb, probe, map and zebra use the support surface.
            join creates a snapshot between fromEdge and toEdge (uStart,uEnd,vStart,vEnd, default uEnd
            and uStart). Match rim degrees. Set reverse:true to reverse the second rim. Choose stitch
            for matching tangent rims, tangent or curvature for a bridge over a gap. Reach and optional
            endReach are 0.001–10 (default 0.4, endReach defaults to reach). Use preview first.
            Stitch a rectangular grid of bicubic patches into one solid. Supply design to create,
            featureID and design to replace, or featureID alone to inspect. Use subdivide (U or V)
            to split each span exactly before building, including on an existing feature. Preview first.
            Supply up to 8 rows (default 1) and 8 columns of patches, U increasing first. Heights are
            four U columns of four V heights in mm. Fill blends four borders. continuity defaults to G2.
            Optional patch offsets are 16 local [U,V] mm in heights order. Optional wing tapers, sweeps,
            raises and twists the tip chord around its midpoint. Use symmetric true for both ends of U.
            Supply wing alone to replace this modifier on featureID, or clearWing:true to remove it.
            pole moves one independent control by local deltaMM [U,V,normal], after optional subdivision.
            Use 1-based patch, column, row. resolvedPolesMM gives 16 local XYZ coordinates per patch.
            seamsU and seamsV override each internal join along its axis. G0/G1/G2 drive 1/2/3 controls.
            Trim in normalized U and V or extend beyond [0,1]. Perpendicular unit axes default to X,Y.
            Depth follows negative U cross V. Optional endDepths [10,01,11] specify the three other
            corners (depth at 00). Returns resolved heights, U section at atV, V crossSection at atU
            and exact position, normal and curvature probe at that point (trimmed midpoint by default).
            sculpt adds a smooth displacement at atU/atV after subdivision. Specify signed liftMM,
            spreadMM [U,V] and border (free/position/tangent, default position). Optional mirrorU,
            mirrorV reflect this displacement only. Fill becomes explicit. Inspect with map (bend,
            gaussian, slope, lift) and intervals (2–24 per patch axis, default 8). analysis.values
            contains one grid per patch, U fastest. Sampled peaks and join scans use 1-based indices.
            """, ["revision":integer, "design":design, "featureID":string, "preview":boolean,
                  "wing":wing,"clearWing":boolean,"pole":pole,"sculpt":sculpt,"map":choice(SurfaceDesign.Field.allCases.map(\.rawValue)),"intervals":integer,
                  "zebra":choice(["3D","Plan"]),"insertKnot":knot,"extend":extend,"join":join,"projectMM":points,"intersect":string,
                  "boundary":curves,"network":curves,"depthMM":number,"sew":sheets,"smooth":number,"fair":fair,
                  "match":match,"matches":array(match,min:1,max:4),"inspectRim":match,"clearMatch":boolean,"linkTrim":boolean,"otherKeepUV":vector(2),
                  "trimBy":string,"keepUV":vector(2),"clearRegion":boolean,
                  "atV":number,"atU":number,"steps":integer,"subdivide":choice(["U","V"])], requiring:["revision"])
    }()

    func surface(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in:doc)
        let revision = doc.part.package.manifest.revision
        var design: SurfaceDesign? = try args.optional("design")
        let boundary:[[SIMD3<Double>]]? = try args.optional("boundary")
        let network:[[SIMD3<Double>]]? = try args.optional("network")
        let sheets:[CADID]? = try args.optional("sew")
        if [design != nil,boundary != nil,network != nil,sheets != nil].filter({$0}).count > 1 {
            throw MCPFailure("Choose one of design, network, boundary or sew.")
        }
        if let boundary { design=try .boundary(boundary) }
        if let network { design=try .network(network) }
        if let sheets {
            guard args.values.keys.allSatisfy({["revision","document","sew","preview"].contains($0)}),
                  let first=sheets.first, let panel=SurfaceEdit.existing(first,in:doc.part)?.design else {
                throw MCPFailure("Supply sew with sheet feature IDs only.")
            }
            let edit=SurfaceEdit(design:try panel.sewing(sheets))
            let preview=try args.optional("preview") ?? false
            let body=try await edit.run(in:doc,revision:revision,preview:preview)
            return ["revision":doc.part.package.manifest.revision,"preview":preview,"featureID":edit.id.description,
                    "bodyID":body.version.bodyId.description,"volumeMM3":body.scene.properties.volume,
                    "sew":sheets.map(\.description),"sheet":false]
        }
        var edit: SurfaceEdit
        if let id: CADID = try args.optional("featureID") {
            guard let existing = SurfaceEdit.existing(id, in:doc.part) else { throw MCPFailure("Choose an enabled Surface feature ID.") }
            edit = existing
            if let design {
                guard existing.design.sew == nil else { throw MCPFailure("Edit the source sheets of this closed solid.") }
                edit.design = design
            }
        } else if let design {
            edit = SurfaceEdit(design:design)
        } else { throw MCPFailure("Supply design or featureID.") }
        if let ids=edit.design.sew {
            guard args.values.keys.allSatisfy({["revision","document","featureID"].contains($0)}),
                  let body=doc.part.versions.first(where:{$0.key.featureId == edit.id})?.value else {
                throw MCPFailure("Edit the source sheets of this closed solid.")
            }
            return ["revision":revision,"featureID":edit.id.description,"bodyID":body.version.bodyId.description,
                    "volumeMM3":body.scene.properties.volume,"sew":ids.map(\.description),"sheet":false]
        }
        func other(_ id:CADID) throws -> SurfaceDesign {
            let p=doc.part
            guard id != edit.id, let feature=p.package.manifest.features.first(where:{$0.id==id}), p.states[id] == .valid,
                  let target=SurfaceEdit.existing(id,in:p), target.design.sew == nil else {
                throw MCPFailure("Choose a different, valid NURBS surface feature.")
            }
            let root=p.package.manifest.components.first?.id
            let first=edit.editing ? p.package.manifest.features.first(where:{$0.id==edit.id})?.componentID : doc.activeComponentID
            guard (feature.componentID ?? root) == (first ?? root) else {
                throw MCPFailure("Use NURBS surfaces in the same component.")
            }
            return target.design
        }
        struct Join: Decodable { let featureID: CADID; let kind: SurfaceDesign.Join; let reach, endReach: Double?; let fromEdge, toEdge: SurfaceDesign.Edge?; let reverse: Bool? }
        struct ExtensionRequest: Decodable { let edge: SurfaceDesign.Edge; let fraction: Double }
        struct Knot: Decodable { let axis: String; let value: Double }
        struct Pole: Decodable { let patch, column, row: Int; let deltaMM: SIMD3<Double>; let weight: Double? }
        struct Brush: Decodable { let liftMM: Double; let spreadMM: SIMD2<Double>; let border: SurfaceDesign.Border?; let mirrorU, mirrorV: Bool? }
        let join: Join? = try args.optional("join"), cutter: CADID? = try args.optional("trimBy")
        let keep: SIMD2<Double>? = try args.optional("keepUV"), otherSeed: SIMD2<Double>? = try args.optional("otherKeepUV")
        let clearRegion = try args.optional("clearRegion") ?? false, linked = try args.optional("linkTrim") ?? false
        if linked || otherSeed != nil {
            guard cutter != nil, keep != nil, !(linked && otherSeed != nil) else {
                throw MCPFailure("Use trimBy and keepUV with either linkTrim or otherKeepUV.")
            }
        }
        let changingRegion = cutter != nil || keep != nil || clearRegion
        if changingRegion {
            guard join == nil, !clearRegion || (cutter == nil && keep == nil) else {
                throw MCPFailure("Choose only one of trim, clearRegion or join.")
            }
            if clearRegion {
                guard edit.design.region != nil else { throw MCPFailure("This surface has no region trim.") }
                edit.design.region = nil; edit.design.trimSource = nil
            } else if let cutter, let keep {
                let tool = try other(cutter)
                if let otherSeed {
                    guard edit.editing, edit.design.region == nil, tool.region == nil,
                          edit.design.match == nil, tool.match == nil,
                          args.values.keys.allSatisfy({ ["revision", "document", "featureID", "trimBy", "keepUV", "otherKeepUV", "preview"].contains($0) }) else {
                        throw MCPFailure("Mutually trim two existing unmatched and untrimmed NURBS faces without additional edits.")
                    }
                    edit.mutual = (cutter, try tool.trimmed(by: edit.design, keepUV: otherSeed))
                }
                edit.design = try edit.design.trimmed(by: tool, keepUV: keep)
                edit.design.trimSource = linked ? cutter : nil
            } else if cutter == nil, let keep, edit.design.region != nil {
                edit.design.region?.keepUV = keep; try edit.design.validate()
            } else {
                throw MCPFailure("Supply trimBy and keepUV, or keepUV alone on a region trim.")
            }
        }
        if let join {
            let root = doc.part.package.manifest.components.first?.id
            guard design == nil, (doc.part.package.manifest.features.first(where: { $0.id == edit.id })?.componentID ?? root) == (doc.activeComponentID ?? root) else {
                throw MCPFailure("To join, choose a source feature in the active component without a replacement design.")
            }
            edit = SurfaceEdit(design: try edit.design.joined(to: other(join.featureID), using: join.kind, reach: join.reach ?? 0.4,
                                                              endReach: join.endReach, from: join.fromEdge ?? .uEnd,
                                                              to: join.toEdge ?? .uStart, reverse: join.reverse ?? false))
        }
        let extend: ExtensionRequest? = try args.optional("extend")
        if let extend { edit.design = try edit.design.extending(extend.edge, fraction: extend.fraction) }
        let knot: Knot? = try args.optional("insertKnot")
        if let knot {
            guard let cage = edit.design.cage, ["U", "V"].contains(knot.axis) else { throw MCPFailure("Insert a U or V knot on a NURBS surface.") }
            edit.design.cage = try cage.inserting(knot.value, alongU: knot.axis == "U")
        }
        let wing: SurfaceDesign.Wing? = try args.optional("wing"), clear: Bool = try args.optional("clearWing") ?? false
        guard design?.wing == nil || (wing == nil && !clear), wing == nil || !clear else { throw MCPFailure("Supply only one wing setting or clearWing.") }
        if clear || wing != nil { edit.design.wing = wing }
        let subdivide: String? = try args.optional("subdivide")
        if let subdivide {
            guard ["U", "V"].contains(subdivide) else { throw MCPFailure("Choose U or V for subdivision.") }
            edit.design = try edit.design.subdividing(alongU: subdivide == "U")
        }
        let pole: Pole? = try args.optional("pole")
        if let pole {
            guard pole.patch >= 1, pole.column >= 1, pole.row >= 1 else { throw MCPFailure("Use 1-based patch, column and row numbers.") }
            try edit.design.movePole(patch: pole.patch - 1, column: pole.column - 1, row: pole.row - 1, by: pole.deltaMM)
            if let weight = pole.weight {
                guard var c = edit.design.cage else { throw MCPFailure("Weights require a NURBS cage.") }
                c.setWeight(weight, at: (pole.column - 1) * c.rows + pole.row - 1); edit.design.cage = c
            }
        }
        let smooth: Double? = try args.optional("smooth"), depth: Double? = try args.optional("depthMM")
        let fair: SurfaceDesign.Fairing? = try args.optional("fair")
        if fair != nil && smooth != nil { throw MCPFailure("Choose fair or smooth for one surface edit.") }
        let rule: SurfaceDesign.RimMatch? = try args.optional("match"), inspect: SurfaceDesign.RimMatch? = try args.optional("inspectRim")
        let detach = try args.optional("clearMatch") ?? false
        let rules: [SurfaceDesign.RimMatch]? = try args.optional("matches")
        guard [detach,rule != nil,rules != nil].filter({$0}).count <= 1, rules?.isEmpty != true else {
            throw MCPFailure("Choose match, matches with 1–4 rims, or clearMatch.")
        }
        if let depth { edit.design.depth = depth }
        if let smooth { edit.design = try edit.design.smoothed(strength: smooth) }
        if detach { edit.design.matches = [] }
        if let rule { edit.design.matches = [rule] }
        if let rules { edit.design.matches = rules }
        edit.design = try edit.design.resolvingSurfaces(other)
        let quiltEdit = smooth != nil || depth != nil || rule != nil || rules != nil || detach
        let u = try args.optional("atU") ?? (edit.design.trimU.x + edit.design.trimU.y) / 2
        let v = try args.optional("atV") ?? (edit.design.trimV.x + edit.design.trimV.y) / 2
        let brush: Brush? = try args.optional("sculpt")
        if let brush {
            edit.design = try edit.design.sculpted(atU: u, atV: v, liftMM: brush.liftMM, spreadMM: brush.spreadMM,
                                                   border: brush.border ?? .position, mirrorU: brush.mirrorU ?? false, mirrorV: brush.mirrorV ?? false)
        }
        if brush != nil && !edit.design.matches.isEmpty { edit.design = try edit.design.resolvingSurfaces(other) }
        var fairing: SurfaceDesign.FairingReport?
        if let fair {
            if !edit.driven.isEmpty && (design != nil || pole != nil || knot != nil || extend != nil) {
                throw MCPFailure("Finish edits to the parameter-driven cage before fairing it.")
            }
            let result = try await edit.design.fairingPreview(fair, driven: edit.driven)
            try requireRevision(args, in:doc)
            edit.design = result.design
            fairing = result.report
        }
        func report(_ rim: SurfaceDesign.RimMatch) throws -> SurfaceDesign.SeamReport {
            try edit.design.seamReport(to: other(rim.featureID), by: rim)
        }
        let reports = try edit.design.matches.map(report)
        let check = try inspect.map(report) ?? reports.first
        let field: SurfaceDesign.Field? = try args.optional("map"), intervals: Int? = try args.optional("intervals")
        if intervals != nil && field == nil { throw MCPFailure("Choose a map for the analysis intervals.") }
        let analysis = try field.map { try edit.design.analysis(field: $0, intervals: intervals ?? 8) }
        let steps = try args.optional("steps") ?? 32, preview = try args.optional("preview") ?? false
        let section = try edit.design.section(atV: v, steps: steps), crossSection = try edit.design.section(atU: u, steps: steps)
        let probe = try edit.design.probe(atU: u, atV: v)
        let projection: [SIMD3<Double>]? = try args.optional("projectMM"), intersect: CADID? = try args.optional("intersect")
        let projected = try projection.map { try edit.design.projecting($0) }
        let curves = try intersect.map { try edit.design.intersections(with: other($0), steps: steps) }
        let stripes: String? = try args.optional("zebra")
        let reflections = try stripes.map { view in
            guard ["3D", "Plan"].contains(view) else { throw MCPFailure("Choose 3D or Plan.") }
            return try edit.design.zebraGrid(intervals: 72, plan: view == "Plan").bands
        }
        let mutated = quiltEdit || changingRegion || join != nil || extend != nil || knot != nil || design != nil || subdivide != nil || brush != nil || wing != nil || clear || pole != nil || (fairing?.movedPoles ?? 0) > 0
        let body: EvaluatedBody
        if !mutated {
            guard let existing = doc.part.versions.first(where: { $0.key.featureId == edit.id })?.value else { throw MCPFailure("The Surface is unavailable.") }
            body = existing
        } else {
            body = try await edit.run(in: doc, revision: revision, preview: preview)
        }
        var response: Object = [
            "revision": doc.part.package.manifest.revision, "preview": preview, "featureID": edit.id.description,
            "bodyID": body.version.bodyId.description, "volumeMM3": body.scene.properties.volume,
            "resolvedPolesMM": try json(edit.design.localPoles()), "design": try json(edit.design),
            "resolvedHeights": edit.design.controlHeights(), "section": try json(section),
            "crossSection": try json(crossSection), "probe": try json(probe), "sheet": edit.design.depth == 0
        ]
        if let check { response["seamReport"] = try json(check) }
        if let fairing { response["fairing"] = try json(fairing) }
        if !reports.isEmpty {
            response["matches"] = try json(edit.design.matches)
            response["seamReports"] = try json(reports)
        }
        if let mutual = edit.mutual { response["alsoTrimmed"] = mutual.id.description }
        if edit.design.region != nil { response["analysisDomain"] = "supportSurface" }
        if let analysis { response["analysis"] = try json(analysis) }
        if let reflections { response["zebraValues"] = reflections }
        if let projected { response["projected"] = try json(projected) }
        if let curves { response["intersectionCurvesMM"] = try json(curves) }
        return response
    }
}

struct SurfaceEditor: View {
    private enum Tool { case poles, freeform, map }
    private struct UIState {
        var patch = 0, pole = 0, direction = 2, intervals = 8
        var uStation = 0.5, vStation = 0.5, lift = 2.0, knot = 0.5, fraction = 0.25, reach = 0.4, endReach = 0.4
        var alongU = true, plan = false, fitPatch = false, mirrorU = false, mirrorV = false
        var matchReach = true, reverseRim = false, zebra = false, linkTrim = false
        var spread = SIMD2<Double>(12, 12), secondPoint = SIMD2<Double>(0.25, 0.25)
        var project = SIMD3<Double>(45, 30, 40)
        var edge = SurfaceDesign.Edge.uEnd, fromRim = SurfaceDesign.Edge.uEnd, toRim = SurfaceDesign.Edge.uStart
        var storedPanel: SurfaceDesign?, storedCage: SurfaceDesign?
    }
    @ObservedObject var document: SceneDocument
    @Environment(\.dismiss) var dismiss
    @State private var item: SurfaceEdit
    @State private var revision: UInt64
    @State private var ui = UIState()
    @State private var tool = Tool.poles
    @State private var report: SurfaceDesign.Analysis?
    @State private var mapField = SurfaceDesign.Field.bend
    @State private var border = SurfaceDesign.Border.position
    @State private var strokes = [SurfaceDesign]()
    @State private var preview: DisplayMesh?
    @State private var message = ""
    @State private var task: Task<Void, Never>?
    @State private var reference: CADID?
    @State private var curves = [[SIMD3<Double>]]()
    @State private var join = SurfaceDesign.Join.curvature
    private var mapping: Bool { tool == .map }
    private var isNURBS: Bool { item.design.cage != nil }
    private var poleRows: Int { item.design.cage?.rows ?? 4 }

    private func perform(_ work: () throws -> Void) {
        do { try work() } catch { message = error.localizedDescription }
    }

    private func changeMode() {
        if isNURBS {
            ui.storedCage = item.design; item.design = ui.storedPanel ?? SurfaceEdit.starter.design; tool = .poles
        } else {
            ui.storedPanel = item.design
            let poles = (0..<4).flatMap { i in (0..<4).map { j in
                SIMD3<Double>(Double(i) * 40, Double(j) * 26, [0.0, 28, 34, 6][i] + [0.0, 5, 5, 0][j])
            }}
            item.design = ui.storedCage ?? .init(cage: .init(degreeU: 3, degreeV: 3, columns: 4, poles: poles), depth: 3)
            tool = .freeform
        }
        ui.patch = 0; ui.pole = 0; ui.direction = 2; ui.zebra = false
    }

    private func setWeight(_ weight: Double) {
        guard var cage = item.design.cage, cage.poles.indices.contains(ui.pole) else { return }
        cage.setWeight(weight, at: ui.pole)
        var p = item.design; p.cage = cage
        perform { try p.validate(); item.design = p }
    }

    private var nurbsSources: [Feature] {
        let p = document.part, root = p.package.manifest.components.first?.id
        return p.package.manifest.features.filter { f in
            guard f.id != item.id, (f.componentID ?? root) == (document.activeComponentID ?? root),
                  p.states[f.id] == .valid, case .spatial(.surface(let other)) = f.parameters else { return false }
            return other.sew == nil && (other.cage != nil || other.patches.count == 1)
        }
    }

    private func insertKnot(_ u: Bool) {
        perform {
            guard let c = item.design.cage else { return }
            let i = ui.pole / c.rows, j = ui.pole % c.rows
            let updated = try c.inserting(ui.knot, alongU: u)
            item.design.cage = updated; ui.pole = i * updated.rows + j
        }
    }

    private func viewPicker(width: CGFloat) -> some View {
        Picker("View", selection: $ui.plan) { Text("3D").tag(false); Text("Plan").tag(true) }
            .labelsHidden().pickerStyle(.segmented).frame(width: width)
    }

    private var patchPicker: some View {
        Picker("Patch", selection: $ui.patch) {
            ForEach(item.design.patches.indices, id: \.self) { i in
                Text("U \(i % item.design.columns + 1)  ·  V \(i / item.design.columns + 1)").tag(i)
            }
        }
    }

    private var nurbsInspector: some View {
        ScrollView {
            if let c = item.design.cage {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text("\(c.columns) × \(c.rows) poles    ·    Degree \(c.degreeU) × \(c.degreeV)").font(.headline)
                        Spacer()
                        Toggle("Zebra", isOn: $ui.zebra).toggleStyle(.button)
                        viewPicker(width: 100)
                    }
                    Picker("Drag", selection: $ui.direction) {
                        Text("X").tag(0); Text("Y").tag(1); Text("Z").tag(2).disabled(ui.plan); Text("XY").tag(3)
                    }.pickerStyle(.segmented)
                    .onChange(of: ui.direction) { _, d in if d == 3 { ui.plan = true } }
                    .onChange(of: ui.plan) { _, on in if on && ui.direction == 2 { ui.direction = 3 } else if !on && ui.direction == 3 { ui.direction = 2 } }
                    HStack {
                        Picker("Column", selection: .map($ui.pole, get: { $0 / c.rows }, set: { $0 = $1 * c.rows + $0 % c.rows })) {
                            ForEach(0..<c.columns, id: \.self) { Text(String($0 + 1)).tag($0) }
                        }
                        Picker("Row", selection: .map($ui.pole, get: { $0 % c.rows }, set: { $0 = ($0 / c.rows) * c.rows + $1 })) {
                            ForEach(0..<c.rows, id: \.self) { Text(String($0 + 1)).tag($0) }
                        }
                    }
                    HStack {
                        ForEach(0..<3, id: \.self) { i in
                            let name = ["X", "Y", "Z"][i]
                            VStack(alignment: .leading) { Text(name).font(.caption); field(name, coordinate(i)) }
                        }
                        VStack(alignment: .leading) {
                            Text("Weight").font(.caption)
                            field("Weight", Binding(get: { c.poles.indices.contains(ui.pole) ? c.weights?[ui.pole] ?? 1 : 1 }, set: { setWeight($0) }))
                        }
                    }
                    Divider()
                    SurfaceQuiltControls(item: $item, message: $message, pole: $ui.pole, task: $task, sources: nurbsSources)
                    HStack { Text("Trim U"); field("U start", $item.design.trimU.x); field("U end", $item.design.trimU.y) }
                    HStack { Text("Trim V"); field("V start", $item.design.trimV.x); field("V end", $item.design.trimV.y) }
                    HStack {
                        Text("Insert knot"); field("Knot", $ui.knot)
                        Button("+ U") { insertKnot(true) }; Button("+ V") { insertKnot(false) }
                    }
                    Text("A knot adds control points without reshaping the wall.").font(.caption).foregroundStyle(.secondary)
                    Divider()
                    HStack {
                        CasePicker("Extend", selection: $ui.edge, label: \.title)
                        field("Span fraction", $ui.fraction).frame(width: 60)
                        Button("Grow") { perform { item.design = try item.design.extending(ui.edge, fraction: ui.fraction) } }
                    }
                    Text("Enter a fraction of the end span, up to 1.").font(.caption).foregroundStyle(.secondary)
                    Divider()
                    nurbsQueries
                }.padding(.trailing, 6)
            }
        }
    }

    @ViewBuilder private var nurbsQueries: some View {
        Text("Project XYZ onto the trimmed face").bold()
        HStack {
            field("X", $ui.project.x); field("Y", $ui.project.y); field("Z", $ui.project.z)
            Button("Project") {
                perform {
                    let p = try item.design.projecting([ui.project])[0]
                    probeBinding(true).wrappedValue = p.atU; probeBinding(false).wrappedValue = p.atV
                    preview = nil; curves = [[ui.project, p.positionMM]]
                    message = String(format: "Closest point  (%.3f, %.3f, %.3f)    ·    Gap %.3f mm",
                                     p.positionMM.x, p.positionMM.y, p.positionMM.z, simd_distance(ui.project, p.positionMM))
                }
            }
        }
        if let region = item.design.region {
            Divider()
            Label("Kept region", systemImage: "scissors").bold()
            Text(String(format: "U %.3f   V %.3f   ·   ", region.keepUV.x, region.keepUV.y) + (item.design.trimSource == nil ? "Snapshot" : "Linked cutter"))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            HStack {
                Button("Keep at probe") { item.design.region?.keepUV = [atU, atV] }
                Button("Remove trim") { item.design.region = nil; item.design.trimSource = nil; item.mutual = nil }
            }
            Text("Preview shows the retained solid. The cage, comb, probe and zebra show the underlying surface.").font(.caption)
        }
        if !nurbsSources.isEmpty {
            Divider()
            Picker("Other face", selection: $reference) {
                Text("Select a surface").tag(CADID?.none)
                ForEach(nurbsSources, id: \.id) { Text("\($0.name) · \($0.id.description.prefix(6))").tag(Optional($0.id)) }
            }
            if let id = reference, let f = nurbsSources.first(where: { $0.id == id }),
               case .spatial(.surface(let target)) = f.parameters {
                HStack {
                    Button("Intersect") {
                        perform {
                            curves = try item.design.intersections(with: target, steps: 64)
                            preview = nil; message = "\(curves.count) intersection edge(s) in pink"
                        }
                    }
                    Button(item.design.region == nil ? "Trim at probe" : "Replace trim") {
                        perform {
                            item.design = try item.design.trimmed(by: target, keepUV: [atU, atV])
                            item.design.trimSource = ui.linkTrim ? id : nil; item.mutual = nil
                        }
                    }.disabled(target.region != nil)
                }
                Toggle("Link upstream cutter", isOn: $ui.linkTrim)
                Text("Set U and V below the model inside the region to keep.").font(.caption)
                if item.editing && target.cage != nil && !ui.linkTrim && item.design.region == nil && target.region == nil && item.design.match == nil && target.match == nil {
                    HStack {
                        Text("Other UV"); field("Other U", $ui.secondPoint.x); field("Other V", $ui.secondPoint.y)
                        Button("Trim both") {
                            perform {
                                let second = try target.trimmed(by: item.design, keepUV: ui.secondPoint)
                                item.design = try item.design.trimmed(by: target, keepUV: [atU, atV])
                                item.mutual = (id, second)
                            }
                        }
                    }
                }
                if target.cage != nil && item.design.region == nil && target.region == nil { rimControls(target) }
            }
        }
    }

    @ViewBuilder private func rimControls(_ target: SurfaceDesign) -> some View {
        Divider()
        CasePicker("Join", selection: $join) { $0.rawValue.capitalized }.pickerStyle(.segmented).labelsHidden()
        HStack {
            CasePicker("From", selection: $ui.fromRim, label: \.title)
            CasePicker("To", selection: $ui.toRim, label: \.title)
        }
        Toggle("Reverse second rim", isOn: $ui.reverseRim)
        if let reference {
            SurfaceRimControls(item: $item, message: $message, id: reference, target: target, sources: nurbsSources, edge: ui.fromRim, sourceEdge: ui.toRim, reverse: ui.reverseRim)
        }
        if join != .stitch {
            HStack {
                Text("Reach"); field("Start reach", $ui.reach)
                if !ui.matchReach { field("End reach", $ui.endReach) }
                Toggle("Equal", isOn: $ui.matchReach)
            }
        }
        Button("New from rims") {
            perform {
                let merged = try item.design.joined(to: target, using: join, reach: ui.reach,
                                                    endReach: ui.matchReach ? nil : ui.endReach,
                                                    from: ui.fromRim, to: ui.toRim, reverse: ui.reverseRim)
                item = SurfaceEdit(design: merged); ui.storedCage = merged; ui.pole = 0; ui.patch = 0; reference = nil
            }
        }
        Text("Apply creates a separate surface. Disable Equal to tune each end of the blend.").font(.caption)
    }

    init(document: SceneDocument, item: SurfaceEdit) {
        self.document = document
        _item = State(initialValue: item)
        _tool = State(initialValue: item.design.cage == nil ? .poles : .freeform)
        var initial = UIState(); initial.alongU = item.design.columns > 1 || item.design.rows == 1
        _ui = State(initialValue: initial)
        _revision = State(initialValue: document.part.package.manifest.revision)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Surface", systemImage: "point.3.filled.connected.trianglepath.dotted").font(.title2.bold())
                Spacer()
                if !item.editing && item.design.sew == nil {
                    Button(isNURBS ? "Bézier grid" : "NURBS cage", action: changeMode).disabled(task != nil)
                }
                if let ids = item.design.sew {
                    Text("\(ids.count) sheets   →   1 solid").foregroundStyle(.secondary)
                } else {
                    Picker("Surface tools", selection: $tool) {
                        if !isNURBS { Text("Poles").tag(Tool.poles) }
                        Text("Freeform").tag(Tool.freeform)
                        Text(isNURBS ? "Inspect" : "Map & Sculpt").tag(Tool.map)
                    }.labelsHidden().pickerStyle(.segmented).frame(width: 300).disabled(task != nil)
                    Text(isNURBS ? "NURBS   ·   mm" : "Bicubic Bézier   ·   mm").foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 9) {
                    if let preview {
                        ReferencePlot(lines: InspectionLine.outline(preview), overlay: [])
                            .overlay(alignment: .topLeading) { Button("Back to editing") { self.preview = nil }.padding(8) }
                    } else if item.design.sew != nil {
                        Label("Preview to check closure", systemImage: "cube.transparent").foregroundStyle(.secondary).frame(maxHeight: .infinity)
                    } else if mapping {
                        if let report { SurfaceMap(design: item.design, report: report, u: $ui.uStation, v: $ui.vStation) }
                        else { Text("Check the surface dimensions and U/V limits.").frame(maxHeight: .infinity) }
                    } else {
                        SurfaceNet(item: $item, patch: ui.patch, atU: atU, atV: atV, alongU: ui.alongU,
                                   freeform: tool == .freeform, plan: tool == .freeform && ui.plan,
                                   fitPatch: !isNURBS && tool == .freeform && ui.fitPatch,
                                   curves: curves, zebra: ui.zebra && isNURBS,
                                   direction: tool == .freeform ? ui.direction : 2, selected: $ui.pole, message: $message)
                    }
                    if item.design.sew == nil {
                        HStack {
                            Picker("Comb", selection: $ui.alongU) { Text("U").tag(true); Text("V").tag(false) }
                                .pickerStyle(.segmented).frame(width: 135)
                            station("U", $ui.uStation, atU); station("V", $ui.vStation, atV)
                        }
                        comb.frame(height: 110)
                        Text(inspection).font(.caption.monospacedDigit()).lineLimit(3).frame(minHeight: 46, alignment: .top)
                    }
                }.frame(width: 462)
                Group {
                    if let ids = item.design.sew {
                        ScrollView { VStack(alignment: .leading, spacing: 12) {
                            Label("Sew to solid", systemImage: "cube").font(.headline)
                            Text("Preview the closed shell. To adjust a seam, edit its original sheet.")
                            ForEach(ids, id: \.self) { id in
                                let name = document.part.package.manifest.features.first { $0.id == id }?.name ?? "Missing sheet"
                                Text("\(name)  ·  \(id.description.prefix(8))")
                            }
                        } }
                    } else if mapping { mapInspector }
                    else if isNURBS { nurbsInspector }
                    else if tool == .freeform { freeformInspector }
                    else { inspector }
                }.frame(width: 326)
            }.disabled(task != nil).frame(height: 510)
            let hint = item.design.sew != nil ? "Original sheets remain linked to the solid."
                : isNURBS ? (mapping ? "Click to probe the NURBS parameter map." : "Drag orange poles in component space. Depth follows the negative normal.")
                : mapping ? "Click the map to probe. Sculpt moves both skins along the frame normal."
                : "Drag an orange pole. Cyan poles follow the fill or a seam."
            EditorStatusFooter(busy: task != nil, status: message.isEmpty ? hint : message,
                               confirmDisabled: preview == nil,
                               onCancel: { task?.cancel(); dismiss() }, onPreview: { run(true) }, onConfirm: { run(false) })
        }
        .padding(20)
        // Commit the two columns' width before the footer measures wrapped text.
        .frame(width: 846)
        .onChange(of: item.design) { _, _ in
            curves = []
            if !mapping { strokes.removeAll() }
            preview = nil; message = ""; refreshMap()
        }
        .onChange(of: tool) { _, _ in preview = nil; message = ""; refreshMap() }
        .onChange(of: mapField) { _, _ in preview = nil; refreshMap() }
        .onChange(of: ui.intervals) { _, _ in preview = nil; refreshMap() }
        .onDisappear { task?.cancel() }
    }

    private func station(_ axis: String, _ fraction: Binding<Double>, _ value: Double) -> some View {
        HStack(spacing: 4) {
            Text("\(axis) \(value.formatted(.number.precision(.fractionLength(3))))").font(.caption.monospacedDigit())
            Slider(value: fraction).accessibilityLabel("Probe " + axis).accessibilityValue(value.formatted())
        }
    }
    private var atU: Double { let t = item.design.trimU; return (1 - ui.uStation) * t.x + ui.uStation * t.y }
    private var atV: Double { let t = item.design.trimV; return (1 - ui.vStation) * t.x + ui.vStation * t.y }
    private var section: SurfaceDesign.Section? { ui.alongU ? (try? item.design.section(atV: atV)) : (try? item.design.section(atU: atU)) }
    private var selectedSpan: Int { ui.alongU ? ui.patch % item.design.columns : ui.patch / item.design.columns }
    private var inspection: String {
        guard let section, let probe = try? item.design.probe(atU: atU, atV: atV) else { return "Check the surface dimensions and U/V limits." }
        let maxK = section.spans.joined().map { abs($0.curvaturePerMM) }.max() ?? 0
        var text = String(format: "Peak |κ| %.5f /mm", maxK)
        if !section.seams.isEmpty {
            let e = section.seams[max(0, min(selectedSpan - 1, section.seams.count - 1))]
            text += String(format: "   Join %d   Δθ %.2f°   ΔN %.2f°   Δκ %.5f /mm", e.afterPatch, e.turnDegrees, e.normalTurnDegrees, e.curvatureJumpPerMM)
        }
        let n = probe.normal
        text += String(format: "\nNormal (%.3f, %.3f, %.3f)    Depth %.3f mm\nκ₁ %.5f    κ₂ %.5f /mm    Gaussian %.6g /mm²",
                       n.x, n.y, n.z, probe.depthMM, probe.minimumCurvaturePerMM, probe.maximumCurvaturePerMM, probe.gaussianPerMM2)
        return text
    }

    private var comb: some View {
        let spans = section?.spans ?? []
        return Canvas { ctx, size in
            let samples = spans.flatMap { $0 }
            guard let first = samples.first, let last = samples.last else { return }
            let mid = ((samples.map(\.liftMM).min() ?? 0) + (samples.map(\.liftMM).max() ?? 0))/2
            let sy = samples.map { abs($0.liftMM-mid) }.max() ?? 0
            let scale = min((size.width-84)/(last.alongMM-first.alongMM), 23/max(sy,0.01))
            let k = 31/max(1e-7,samples.map { abs($0.curvaturePerMM) }.max() ?? 0)
            for span in spans {
                var teeth = Path(), trace = Path(), tips = Path()
                for (j,p) in span.enumerated() {
                    let x = size.width/2 + (p.alongMM-(first.alongMM+last.alongMM)/2)*scale
                    let y = size.height/2 - (p.liftMM-mid)*scale
                    let h = k*p.curvaturePerMM/hypot(1,p.slope)
                    let foot = CGPoint(x:x,y:y), tip = CGPoint(x:x-h*p.slope,y:y-h)
                    teeth.move(to:foot); teeth.addLine(to:tip)
                    if j == 0 { trace.move(to:foot); tips.move(to:tip) }
                    else { trace.addLine(to:foot); tips.addLine(to:tip) }
                }
                ctx.stroke(teeth,with:.color(.cyan.opacity(0.53)),lineWidth:0.8)
                ctx.stroke(tips,with:.color(.cyan),lineWidth:1.4)
                ctx.stroke(trace,with:.color(.orange),lineWidth:1.9)
            }
        }.background(Color.black.opacity(0.84),in:RoundedRectangle(cornerRadius:10))
    }

    private func field(_ label: String, _ binding: Binding<Double>) -> some View {
        TextField(label,value:binding,format:.number.precision(.fractionLength(0...7)))
            .textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(label)
    }

    private var mapInspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                CasePicker("Map", selection: $mapField, label: \.title)
                Picker("Intervals per patch", selection: $ui.intervals) {
                    ForEach([4, 8, 16, 24], id: \.self) { Text(String($0)).tag($0) }
                }.pickerStyle(.segmented)
                if let report {
                    HStack { jump("Min", report.minimum); jump("Max", report.maximum); Spacer() }
                    let bend = report.maximumBendPerMM
                    if bend.value > 1e-12 {
                        Button(String(format: "Tightest sampled radius   %.4g mm", 1 / bend.value)) { go(to: bend) }.buttonStyle(.link)
                    }
                }
                Divider()
                if isNURBS {
                    Text("Probe the NURBS surface").bold()
                    HStack { Text("U"); field("Probe U", probeBinding(true)); Text("V"); field("Probe V", probeBinding(false)) }
                    Text("The comb shows signed normal curvature along the selected section. Height is component Z.").font(.caption)
                } else {
                    sculptInspector
                }
                if let report, !report.joins.isEmpty {
                    Divider()
                    Text("Peak join differences").bold()
                    Text("Normal angle and principal curvature. Select any value to locate it.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(report.joins.indices, id: \.self) { i in
                        let j = report.joins[i]
                        HStack {
                            Text("\(j.axis)\(j.afterSpan) · \(j.continuity.rawValue)")
                            Spacer()
                            jump("°", j.normalTurnDegrees); jump("/mm", j.principalJumpPerMM)
                        }
                    }
                }
            }.padding(.trailing, 6)
        }
    }

    @ViewBuilder private var sculptInspector: some View {
        Text("Sculpt at probe").bold()
        HStack(spacing: 5) {
            VStack(alignment: .leading) { Text("U"); field("Probe U", probeBinding(true)) }
            VStack(alignment: .leading) { Text("V"); field("Probe V", probeBinding(false)) }
            VStack(alignment: .leading) { Text("Lift · mm"); field("Lift", $ui.lift) }
        }
        HStack { Text("Spread · mm"); field("U spread", $ui.spread.x); field("V spread", $ui.spread.y) }
        CasePicker("Lock edges", selection: $border, label: \.title).pickerStyle(.segmented)
        HStack { Toggle("Mirror U", isOn: $ui.mirrorU); Toggle("Mirror V", isOn: $ui.mirrorV) }
        HStack {
            Button("Sculpt") {
                perform {
                    let next = try item.design.sculpted(atU: atU, atV: atV, liftMM: ui.lift, spreadMM: ui.spread,
                                                        border: border, mirrorU: ui.mirrorU, mirrorV: ui.mirrorV)
                    strokes.append(item.design); item.design = next
                }
            }.disabled(report == nil)
            Button("Undo stroke") { if let previous = strokes.popLast() { item.design = previous } }.disabled(strokes.isEmpty)
        }
        Text("Sculpt turns fills into editable heights. Split spans for finer control.").font(.caption).foregroundStyle(.secondary)
    }

    private func probeBinding(_ axis: Bool) -> Binding<Double> {
        Binding(get: { axis ? atU : atV }, set: { x in
            let limits = axis ? item.design.trimU : item.design.trimV
            guard limits.y > limits.x, x.isFinite else { return }
            let fraction = min(1, max(0, (x - limits.x) / (limits.y - limits.x)))
            if axis { ui.uStation = fraction } else { ui.vStation = fraction }
        })
    }

    private func go(to point: SurfaceDesign.Peak) {
        ui.patch = point.patch - 1
        probeBinding(true).wrappedValue = point.atU; probeBinding(false).wrappedValue = point.atV
        preview = nil; message = String(format: "Patch %d   ·   U %.5g   V %.5g", point.patch, point.atU, point.atV)
    }

    private func jump(_ label: String, _ point: SurfaceDesign.Peak) -> some View {
        Button(label + "  " + String(format: "%.4g", abs(point.value) < 1e-12 ? 0 : point.value)) { go(to: point) }
            .monospacedDigit().help(String(format: "Go to U %.6g, V %.6g, patch %d", point.atU, point.atV, point.patch))
    }

    private func refreshMap() {
        guard mapping else { report = nil; return }
        do { report = try item.design.analysis(field: mapField, intervals: ui.intervals) }
        catch { report = nil; message = error.localizedDescription }
    }

    private var selectedPole: SIMD3<Double> {
        let controls = item.design.localPoles()
        return controls.indices.contains(ui.patch) && controls[ui.patch].indices.contains(ui.pole) ? controls[ui.patch][ui.pole] : .zero
    }

    private func coordinate(_ axis: Int) -> Binding<Double> {
        Binding(get: { selectedPole[axis] }, set: { value in
            var d = SIMD3<Double>.zero; d[axis] = value - selectedPole[axis]
            perform { try item.design.movePole(patch: ui.patch, column: ui.pole / poleRows, row: ui.pole % poleRows, by: d) }
        })
    }

    private func wingValue<T>(_ key: WritableKeyPath<SurfaceDesign.Wing, T>) -> Binding<T> {
        Binding(get: { (item.design.wing ?? .init())[keyPath: key] }, set: { item.design.wing?[keyPath: key] = $0 })
    }

    private var freeformInspector: some View {
        let locked = item.design.isDriven(patch: ui.patch, column: ui.pole / 4, row: ui.pole % 4)
        return ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Control cage").font(.headline)
                    Spacer()
                    Toggle("Fit patch", isOn: $ui.fitPatch).toggleStyle(.button)
                        .help("Fit the current cage for precise pole editing")
                    viewPicker(width: 115)
                }
                Picker("Drag", selection: $ui.direction) {
                    Text("Span").tag(0); Text("Chord").tag(1); Text("Lift").tag(2); Text("Plane").tag(3)
                }.pickerStyle(.segmented)
                .onChange(of: ui.direction) { _, v in if v == 2 { ui.plan = false } else if v == 3 { ui.plan = true } }
                .onChange(of: ui.plan) { _, v in if v && ui.direction == 2 { ui.direction = 3 } else if !v && ui.direction == 3 { ui.direction = 2 } }
                patchPicker
                Picker("Pole", selection: $ui.pole) {
                    ForEach(0..<16, id: \.self) { i in
                        let driven = item.design.isDriven(patch: ui.patch, column: i / 4, row: i % 4)
                        Text("Column \(i / 4 + 1)  ·  Row \(i % 4 + 1)" + (driven ? "  ·  Driven" : "")).tag(i)
                    }
                }
                HStack {
                    ForEach(0..<3, id: \.self) { axis in
                        let label = ["Span U", "Chord V", "Lift"][axis]
                        VStack(alignment: .leading, spacing: 3) { Text(label).font(.caption); field(label, coordinate(axis)) }
                    }
                }.disabled(locked)
                Text(locked ? "This pole follows a seam or a boundary fill." : "Local coordinates include the wing deformation.")
                    .font(.caption).foregroundStyle(.secondary)
                Divider()
                Toggle("Wing planform", isOn: .toggle($item.design.wing, default: .init())).font(.headline)
                if item.design.wing != nil {
                    Toggle("Symmetric tips", isOn: wingValue(\.symmetric))
                    Grid(alignment: .leading, verticalSpacing: 6) {
                        GridRow { Text("Sweep"); field("Sweep mm", wingValue(\.sweepMM)); Text("Rise"); field("Rise mm", wingValue(\.riseMM)) }
                        GridRow { Text("Tip scale"); field("Tip chord scale", wingValue(\.tipScale)); Text("Twist °"); field("Twist degrees", wingValue(\.twistDegrees)) }
                    }
                    Text("Sweep follows V. Twist rotates the tip chord about U at mid-chord. Use Plan to inspect taper.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("Taper, sweep, raise and twist the chord at one or both ends.").font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.trailing, 6)
        }
    }

    private var inspector: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                Text("Width  /  height  /  depth").bold()
                HStack { field("Width", $item.design.width); field("Height", $item.design.height); field("Depth", $item.design.depth) }
                depthFields
                Divider()
                axisControls(true); axisControls(false)
                patchPicker
                seamControls(true); seamControls(false)
                Toggle("Fill from four boundary curves", isOn: $item.design.patches[ui.patch].fill)
                controls
                Divider()
                Text("Trim or extend").bold()
                HStack {
                    Text("U"); field("U start", $item.design.trimU.x); field("U end", $item.design.trimU.y)
                    Text("V"); field("V start", $item.design.trimV.x); field("V end", $item.design.trimV.y)
                }
                Text("0 to 1 keeps the whole span. Move either limit outwards to extend. Depth follows the negative frame normal.").foregroundStyle(.secondary).font(.caption)
                DisclosureGroup("Working frame") {
                    frameFields("Origin", $item.design.origin); frameFields("Axis U", $item.design.axisU); frameFields("Axis V", $item.design.axisV)
                }
            }.padding(.trailing, 6)
        }
    }

    @ViewBuilder private var depthFields: some View {
        Toggle("Vary corner depths", isOn: .toggle($item.design.endDepths, default: SIMD3(repeating: item.design.depth)))
        if item.design.endDepths != nil {
            HStack {
                ForEach(0..<3, id: \.self) { i in
                    let name = ["U end", "V end", "U + V end"][i]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(name).font(.caption)
                        field(name, .map($item.design.endDepths, get: { $0?[i] ?? item.design.depth }, set: { $0?[i] = $1 }))
                    }
                }
            }
        }
    }

    private func axisControls(_ axis: Bool) -> some View {
        let size = axis ? item.design.columns : item.design.rows
        return HStack {
            Text((axis ? "U columns" : "V rows") + "   \(size)").monospacedDigit()
            Spacer()
            Button("Split all") {
                perform {
                    let u = ui.patch % item.design.columns, v = ui.patch / item.design.columns
                    item.design = try item.design.subdividing(alongU: axis)
                    ui.patch = axis ? v * item.design.columns + 2 * u : 2 * v * item.design.columns + u
                    ui.alongU = axis
                }
            }.disabled(size > 4).help("Bisect every span without moving the surface. Fill becomes explicit heights.")
            Button { resize(axis, adding: false) } label: { Image(systemName: "minus") }
                .disabled(size == 1).help("Remove the last strip")
            Button { resize(axis, adding: true) } label: { Image(systemName: "plus") }
                .disabled(size == 8).help("Append a copy of the last strip")
        }
    }

    private func resize(_ axis: Bool, adding: Bool) {
        var u = ui.patch % item.design.columns, v = ui.patch / item.design.columns
        item.design.resize(alongU: axis, adding: adding)
        if axis { u = item.design.columns - 1 } else { v = item.design.rows - 1 }
        ui.patch = v * item.design.columns + u; ui.alongU = axis
    }

    @ViewBuilder private func seamControls(_ axis: Bool) -> some View {
        if (axis ? item.design.columns : item.design.rows) > 1 {
            let join = max(0, (axis ? ui.patch % item.design.columns : ui.patch / item.design.columns) - 1)
            CasePicker("\(axis ? "U" : "V") join \(join + 1)", selection: Binding(
                get: { item.design.seam(alongU: axis, after: join) },
                set: { item.design.setSeam($0, alongU: axis, after: join); ui.alongU = axis }
            ), label: \.rawValue).pickerStyle(.segmented).help("Position, tangent or curvature across the whole join.")
        }
    }

    private func frameFields(_ key: String, _ value: Binding<SIMD3<Double>>) -> some View {
        HStack { Text(key); field(key + " X", value.x); field(key + " Y", value.y); field(key + " Z", value.z) }
    }

    private var controls: some View {
        let resolved = item.design.controlHeights()[ui.patch]
        return Grid(horizontalSpacing: 4, verticalSpacing: 3) {
            ForEach(0..<4, id: \.self) { reversed in
                GridRow {
                    ForEach(0..<4, id: \.self) { i in
                        let j = 3 - reversed, index = 4 * i + j
                        if item.design.isDriven(patch: ui.patch, column: i, row: j) {
                            Text(resolved[index].formatted(.number.precision(.fractionLength(0...3))))
                                .foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: .infinity)
                        } else {
                            field("U \(i + 1) V \(j + 1)", $item.design.patches[ui.patch].heights[index])
                        }
                    }
                }
            }
        }.id(ui.patch)
    }

    private func run(_ checking: Bool) {
        task = Task { @MainActor in
            defer { task = nil }
            do {
                let body = try await item.run(in: document, revision:revision, preview:checking)
                if !checking { dismiss(); return }
                preview = body.scene.mesh
                message = body.scene.properties.solidCount == 0 ? "Surface sheet · zero thickness" : "Stitched solid · \(body.scene.properties.volume.formatted(.number.precision(.fractionLength(0...3)))) mm³"
            } catch { preview = nil; message = error.localizedDescription }
        }
    }
}

/// Local U/V preview. Keep projection scale fixed while dragging so raising
/// the highest pole cannot make the control point run away from the cursor.
private final class SurfaceNetCache {
    private var key: (design: SurfaceDesign, zebra: Bool, plan: Bool)?
    private var cached: Result<(grid: [[SIMD3<Double>]], bands: [[Double]]), Error>?

    func evaluate(_ design: SurfaceDesign, zebra: Bool, plan: Bool) -> Result<(grid: [[SIMD3<Double>]], bands: [[Double]]), Error> {
        if let key, let cached, key.design == design, key.zebra == zebra, key.plan == plan { return cached }
        let result: Result<(grid: [[SIMD3<Double>]], bands: [[Double]]), Error> = Result {
            if zebra {
                let r = try design.zebraGrid(intervals: 72, plan: plan)
                return (r.points, r.bands)
            } else if design.cage != nil {
                return (try design.lattice(intervalsU: 18, intervalsV: 16), [])
            } else {
                return (try design.lattice(), [])
            }
        }
        key = (design, zebra, plan)
        cached = result
        return result
    }
}

private struct SurfaceNet: View {
    @Binding var item: SurfaceEdit
    let patch: Int
    let atU, atV: Double
    let alongU: Bool
    let freeform,plan,fitPatch: Bool
    let curves:[[SIMD3<Double>]]
    let zebra:Bool
    let direction: Int
    @Binding var selected: Int
    @Binding var message: String
    @State private var drag: (index:Int,design:SurfaceDesign,projection:Projection)?
    @State private var cache = SurfaceNetCache()

    private struct Projection {
        let size: CGSize; let mid: SIMD2<Double>; let scale: Double
        func point(_ p: SIMD2<Double>) -> CGPoint { let a = (p - mid) * scale; return CGPoint(x: size.width / 2 + a.x, y: size.height / 2 - a.y) }
    }
    private struct Knot { let point: SIMD2<Double>; let movable: Bool }
    /// Clip the reflected-light field at its half level. Paint the interior
    /// strips without antialiasing to avoid hairlines along shared edges,
    /// then smooth only the contour crossing each cell.
    private static func stripes(_ ctx: inout GraphicsContext, _ xy: [[SIMD2<Double>]], _ values: [[Double]], _ projection: Projection) {
        let white = Color(red: 0.88, green: 0.95, blue: 1), flat = FillStyle(antialiased: false)
        for i in (1..<xy.count).reversed() {
            var fill = Path(), bands = Path(), border = Path()
            fill.addLines((xy[i] + xy[i - 1].reversed()).map(projection.point))
            ctx.fill(fill, with: .color(Color(red: 0.10, green: 0.18, blue: 0.28)), style: flat)
            for j in 1..<xy[i].count {
                let corners = [(i - 1, j - 1), (i - 1, j), (i, j), (i, j - 1)]
                var started = false, cross: CGPoint?
                for k in 0..<4 {
                    let (a, b) = corners[k], (c, d) = corners[(k + 1) % 4], p = xy[a][b], t = values[a][b], u = values[c][d]
                    func add(_ coord: SIMD2<Double>) {
                        if started { bands.addLine(to: projection.point(coord)) }
                        else { bands.move(to: projection.point(coord)); started = true }
                    }
                    if t >= 0.5 { add(p) }
                    if (u >= 0.5) != (t >= 0.5) {
                        let cut = p + (xy[c][d] - p) * ((0.5 - t) / (u - t))
                        add(cut)
                        let q = projection.point(cut)
                        if let anchor = cross { border.move(to: anchor); border.addLine(to: q); cross = nil } else { cross = q }
                    }
                }
                if started { bands.closeSubpath() }
            }
            ctx.fill(bands, with: .color(white), style: flat)
            ctx.stroke(border, with: .color(white), lineWidth: 0.55)
        }
    }
    private nonisolated func project(_ point: SIMD3<Double>) -> SIMD2<Double> {
        plan ? [point.x, point.y] : [point.x + 0.52 * point.y, point.z + 0.40 * point.y - 0.19 * point.x]
    }
    private func net(size: CGSize) -> some View {
        let p = item.design, m = p.cage?.rows ?? 4, n = p.cage?.columns ?? 4
        let grid: [[SIMD3<Double>]], bands: [[Double]]
        switch cache.evaluate(p, zebra: zebra, plan: plan) {
        case .success(let evaluated): grid = evaluated.grid; bands = evaluated.bands
        case .failure(let error): return AnyView(Text(error.localizedDescription).foregroundStyle(.secondary))
        }
        let poles = p.localPoles()[patch]
        let knots = poles.indices.map { Knot(point: project(poles[$0]), movable: !p.isDriven(patch: patch, column: $0 / m, row: $0 % m)) }
        func sectionPoints(_ value: Double, alongU: Bool) -> [SIMD2<Double>] {
            let s = alongU ? (try? p.section(atV: value, steps: 10)) : (try? p.section(atU: value, steps: 10))
            return s?.spans.joined().map { project($0.localMM) } ?? []
        }
        let rows = grid.map { $0.map(project) }, slices = rows[0].indices.map { i in rows.map { $0[i] } }
        let cut = sectionPoints(atV, alongU: true), cross = sectionPoints(atU, alongU: false), probe = try? p.probe(atU: atU, atV: atV)
        let all = (fitPatch ? [] : rows.flatMap { $0 }) + knots.map(\.point)
        let low = all.reduce(knots[0].point, simd_min), high = all.reduce(knots[0].point, simd_max)
        let factor = min((size.width - 40) / max(0.01, high.x - low.x), (size.height - 48) / max(0.01, high.y - low.y))
        let projection = drag?.projection ?? Projection(size: size, mid: (high + low) / 2, scale: max(0.00001, factor))
        let coords = knots.map { projection.point($0.point) }
        let links = (0..<n).map { i in (0..<m).map { i * m + $0 } } + (0..<m).map { j in (0..<n).map { $0 * m + j } }
        let scene = Canvas { ctx, _ in
            func path(_ points: [SIMD2<Double>]) -> Path { var l = Path(); l.addLines(points.map(projection.point)); return l }
            if zebra {
                Self.stripes(&ctx, rows, bands, projection)
            } else {
                for (i, line) in rows.enumerated().reversed() where i > 0 {
                    ctx.fill(path(line + rows[i - 1].reversed()), with: .color(.blue.opacity(0.23 + 0.27 * Double(i) / Double(rows.count))))
                }
                for line in rows + slices { ctx.stroke(path(line), with: .color(.cyan.opacity(0.58)), lineWidth: 0.9) }
                for i in 1..<p.rows { ctx.stroke(path(rows[i * 8]), with: .color(.white), lineWidth: 1.3) }
                for i in 1..<p.columns where i * 10 < slices.count { ctx.stroke(path(slices[i * 10]), with: .color(.white), lineWidth: 1.3) }
            }
            for line in curves { ctx.stroke(path(line.map(project)), with: .color(.pink), lineWidth: 2.8) }
            ctx.stroke(path(cut), with: .color(alongU ? .mint : .yellow), lineWidth: alongU ? 2.6 : 1.4)
            ctx.stroke(path(cross), with: .color(alongU ? .yellow : .mint), lineWidth: alongU ? 1.4 : 2.6)
            if let probe {
                let axisN = simd_cross(p.axisU, p.axisV)
                func frameProj(_ v: SIMD3<Double>) -> SIMD2<Double> { project([simd_dot(v, p.axisU), simd_dot(v, p.axisV), simd_dot(v, axisN)]) }
                let a = frameProj(probe.positionMM - p.origin)
                ctx.stroke(path([a, a + frameProj(probe.normal) * (32 / projection.scale)]), with: .color(.pink), lineWidth: 2)
                let q = projection.point(a)
                ctx.fill(Path(ellipseIn: CGRect(x: q.x - 4, y: q.y - 4, width: 8, height: 8)), with: .color(.white))
            }
            if !zebra {
                for indices in links {
                    var wire = Path(); wire.addLines(indices.map { coords[$0] })
                    ctx.stroke(wire, with: .color(.white.opacity(0.42)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                }
            }
            for (i, knot) in knots.enumerated() {
                let active = freeform && i == selected, r: Double = active ? 7 : (knot.movable ? 5 : 3), point = coords[i]
                let dot = Path(ellipseIn: CGRect(x: point.x - r, y: point.y - r, width: r * 2, height: r * 2))
                ctx.fill(dot, with: .color(knot.movable ? .orange : .cyan))
                ctx.stroke(dot, with: .color(active ? .white : .black.opacity(0.6)), lineWidth: active ? 2 : 1)
            }
        }
        .background(Color(red: 0.045, green: 0.08, blue: 0.14)).clipShape(RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { value in
            if drag == nil {
                let dist = { (i: Int) in hypot(value.startLocation.x - coords[i].x, value.startLocation.y - coords[i].y) }
                guard let i = knots.indices.filter({ knots[$0].movable }).min(by: { dist($0) < dist($1) }), dist(i) < 12 else { return }
                selected = i; drag = (i, p, projection)
            }
            if let drag {
                let move = SIMD2<Double>(value.translation.width, -value.translation.height) / drag.projection.scale
                var delta = SIMD3<Double>.zero
                if plan && direction == 3 { delta = [move.x, move.y, 0] }
                else {
                    let axis = min(direction, 2); var unit = SIMD3<Double>.zero; unit[axis] = 1
                    let vector = project(unit)
                    delta[axis] = simd_dot(move, vector) / max(simd_length_squared(vector), 1e-9)
                }
                do {
                    var design = drag.design
                    try design.movePole(patch: patch, column: drag.index / m, row: drag.index % m, by: delta)
                    item.design = design; message = ""
                } catch { message = error.localizedDescription }
            }
        }.onEnded { _ in drag = nil })
        return AnyView(scene)
    }

    var body: some View { GeometryReader { net(size:$0.size) } }
}

private final class SurfaceMapBitmapCache {
    private struct Key: Equatable {
        let columns, rows, intervals: Int
        let trimU, trimV: SIMD2<Double>
        let field: SurfaceDesign.Field
        let minVal, maxVal: Double
        let values: [[Double]]
        let pixelWidth, pixelHeight: Int
    }
    private var key: Key?
    private var image: CGImage?

    func image(for design: SurfaceDesign, report: SurfaceDesign.Analysis, box: CGRect, domain: SIMD2<Double>) -> CGImage? {
        let pw = max(1, min(1024, Int((box.width * 2).rounded(.up))))
        let ph = max(1, min(1024, Int((box.height * 2).rounded(.up))))
        let next = Key(columns: design.columns, rows: design.rows, intervals: report.intervals,
                       trimU: design.trimU, trimV: design.trimV, field: report.field,
                       minVal: domain.x, maxVal: domain.y, values: report.values,
                       pixelWidth: pw, pixelHeight: ph)
        if key == next, let image { return image }
        let built = Self.rasterize(design: design, report: report, domain: domain, width: pw, height: ph)
        key = next
        image = built
        return built
    }

    static func rampRGB(_ t: Double, gaussian: Bool) -> SIMD3<Double> {
        let cold = SIMD3<Double>(0.14, 0.78, 1), warm = SIMD3<Double>(1, 0.56, 0.18), mid = SIMD3<Double>(0.10, 0.15, 0.25)
        let c = min(1, max(0, t))
        return gaussian
            ? mid + abs(2 * c - 1) * ((c < 0.5 ? cold : warm) - mid)
            : (c < 0.5 ? mid + 2 * c * (cold - mid) : cold + (2 * c - 1) * (warm - cold))
    }

    static func patchBounds(index k: Int, design: SurfaceDesign) -> (Double, Double, Double, Double) {
        let col = k % design.columns, row = k / design.columns
        return (col == 0 ? design.trimU.x : Double(col) / Double(design.columns),
                col + 1 == design.columns ? design.trimU.y : Double(col + 1) / Double(design.columns),
                row == 0 ? design.trimV.x : Double(row) / Double(design.rows),
                row + 1 == design.rows ? design.trimV.y : Double(row + 1) / Double(design.rows))
    }

    private static func rasterize(design: SurfaceDesign, report: SurfaceDesign.Analysis,
                                  domain: SIMD2<Double>, width: Int, height: Int) -> CGImage? {
        guard width > 0, height > 0 else { return nil }
        let n = report.intervals, du = design.trimU.y - design.trimU.x, dv = design.trimV.y - design.trimV.x
        guard du > 0, dv > 0 else { return nil }
        let span = domain.y - domain.x, gaussian = report.field == .gaussian
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let fw = Double(width), fh = Double(height)
        for (k, grid) in report.values.enumerated() {
            let (a, b, c, d) = patchBounds(index: k, design: design)
            let rx0 = fw * (a - design.trimU.x) / du, rx1 = fw * (b - design.trimU.x) / du
            let ry0 = fh - fh * (d - design.trimV.x) / dv, ry1 = fh - fh * (c - design.trimV.x) / dv
            let dx = (rx1 - rx0) / Double(n), dy = (ry1 - ry0) / Double(n)
            for j in 0...n {
                let cy = ry1 - Double(j) * dy
                let py0 = max(0, min(height, Int(max(ry0, cy - dy / 2).rounded(.down))))
                let py1 = max(0, min(height, Int(min(ry1, cy + dy / 2).rounded(.up))))
                guard py0 < py1 else { continue }
                for i in 0...n {
                    let cx = rx0 + Double(i) * dx
                    let px0 = max(0, min(width, Int(max(rx0, cx - dx / 2).rounded(.down))))
                    let px1 = max(0, min(width, Int(min(rx1, cx + dx / 2).rounded(.up))))
                    guard px0 < px1 else { continue }
                    let rgb = rampRGB(span > 0 ? (grid[j * (n + 1) + i] - domain.x) / span : 0.5, gaussian: gaussian)
                    let r = UInt8((rgb.x * 255).rounded()), g = UInt8((rgb.y * 255).rounded()), bByte = UInt8((rgb.z * 255).rounded())
                    for py in py0..<py1 {
                        var offset = (py * width + px0) * 4
                        for _ in px0..<px1 {
                            pixels[offset] = r; pixels[offset + 1] = g; pixels[offset + 2] = bByte; pixels[offset + 3] = 255
                            offset += 4
                        }
                    }
                }
            }
        }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    }
}

private struct SurfaceMap: View {
    let design: SurfaceDesign
    let report: SurfaceDesign.Analysis
    @Binding var u: Double
    @Binding var v: Double
    @State private var bitmapCache = SurfaceMapBitmapCache()

    private func plot(_ size: CGSize) -> CGRect {
        let w = design.width * (design.trimU.y - design.trimU.x), h = design.height * (design.trimV.y - design.trimV.x)
        let scale = max(0, min((size.width - 24) / w, (size.height - 24) / h))
        return CGRect(x: (size.width - w * scale) / 2, y: (size.height - h * scale) / 2, width: w * scale, height: h * scale)
    }

    private var domain: SIMD2<Double> {
        let a = report.minimum.value, b = report.maximum.value
        if report.field == .gaussian { let bound = max(abs(a), abs(b)); return [-bound, bound] }
        return [a, b]
    }

    // Monotone blue to amber for scalar data. For signed Gaussian curvature
    // the dark center is zero, blue saddles and amber domes or bowls.
    private func color(_ t: Double) -> Color {
        let rgb = SurfaceMapBitmapCache.rampRGB(t, gaussian: report.field == .gaussian)
        return Color(red: rgb.x, green: rgb.y, blue: rgb.z)
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let box = plot(geo.size)
                Canvas { ctx, _ in draw(&ctx, in: box) }
                    .background(Color(red: 0.04, green: 0.065, blue: 0.105), in: RoundedRectangle(cornerRadius: 10))
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                        guard box.width > 0, box.height > 0 else { return }
                        u = min(1, max(0, (event.location.x - box.minX) / box.width))
                        v = min(1, max(0, (box.maxY - event.location.y) / box.height))
                    })
                    .accessibilityLabel("Parameter map, U right and V up")
            }
            HStack {
                Text(String(format: "%.4g", domain.x))
                LinearGradient(colors: [color(0), color(0.5), color(1)], startPoint: .leading, endPoint: .trailing)
                    .frame(height: 7).clipShape(Capsule())
                Text(String(format: "%.4g", domain.y))
            }.font(.caption.monospacedDigit())
        }
    }

    private func draw(_ ctx: inout GraphicsContext, in box: CGRect) {
        if let cgImage = bitmapCache.image(for: design, report: report, box: box, domain: domain) {
            ctx.draw(Image(decorative: cgImage, scale: 1), in: box)
        }
        let du = design.trimU.y - design.trimU.x, dv = design.trimV.y - design.trimV.x
        for k in report.values.indices {
            let (a, b, c, d) = SurfaceMapBitmapCache.patchBounds(index: k, design: design)
            let rect = CGRect(x: box.minX + box.width * (a - design.trimU.x) / du,
                              y: box.maxY - box.height * (d - design.trimV.x) / dv,
                              width: box.width * (b - a) / du, height: box.height * (d - c) / dv)
            ctx.stroke(Path(rect), with: .color(.white.opacity(0.55)), lineWidth: 0.8)
        }
        let point = CGPoint(x: box.minX + u * box.width, y: box.maxY - v * box.height)
        let dot = Path(ellipseIn: CGRect(x: point.x - 5, y: point.y - 5, width: 10, height: 10))
        ctx.stroke(dot, with: .color(.black), lineWidth: 4)
        ctx.stroke(dot, with: .color(.white), lineWidth: 2)
    }
}
