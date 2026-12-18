import Foundation
import MacCadCore
import MacCadSketch

struct SculptEditorItem: Identifiable {
    let id = UUID()
    var featureID: CADID?
}

struct SculptDraft {
    var id = CADID()
    var editing = false
    var design = SculptDesign()
    var source: BodyVersion?

    @MainActor
    init(featureID:CADID?, in part:PartEvaluation) throws {
        if let featureID {
            guard let f=part.package.manifest.features.first(where:{$0.id==featureID && $0.enabled}),
                  case .spatial(.sculpt(let saved))=f.parameters else {throw MCPFailure("Choose an enabled Sculpt feature.")}
            design=saved; id=featureID; editing=true
            if case .target(let v)?=f.inputs.first {source=v}
        }
    }

    mutating func use(_ cage:SculptDesign.Cage) {
        design.seed = .custom; design.center=nil; design.size=nil; design.cage=cage
    }

    @MainActor
    func run(in doc:SceneDocument, revision:UInt64, preview:Bool) async throws -> EvaluatedBody {
        guard doc.canStartFeature, !doc.isExporting else {throw MCPFailure("Finish the current operation first.")}
        let inputs=source.map { [FeatureInput.target($0)] } ?? []
        try design.validate(inputs:inputs)
        let parameters=Feature.Parameters.spatial(.sculpt(design))
        var package=doc.part.package
        if editing {
            guard let i=package.manifest.features.firstIndex(where:{$0.id==id}),
                  package.manifest.features[i].inputs == inputs else {throw MCPFailure("Create a new Sculpt to change the source body.")}
            package.manifest.features[i].parameters=parameters
        } else {
            let owner=doc.activeComponentID ?? package.manifest.components.first?.id
            package.manifest.features.append(Feature(parameters,inputs:inputs,id:id,componentID:owner))
        }
        let result = try await doc.evaluateMCPModel(at:revision,selection:id,preview:preview) { history in
            let candidate = try await history.prepare(package,editing:id)
            guard candidate.result.versions.keys.contains(where:{$0.featureId==id}) else {
                throw MCPFailure("The sculpt did not form a solid. Reduce the displacement or check the cage.")
            }
            return candidate
        }
        guard let value=result.versions.first(where:{$0.key.featureId==id})?.value else {throw MCPFailure("Missing sculpt result.")}
        return value
    }
}

extension MacCadMCP {
    static let sculptTool:Tool = {
        @MainActor func list(_ item:Object,_ lo:Int,_ hi:Int)->Object {
            ["type":"array","items":item,"minItems":lo,"maxItems":hi]
        }
        let point=list(number,3,3), edge=list(integer,2,2)
        let axis=choice(SculptDesign.Axis.allCases.map(\.rawValue))
        let operation=modelingObject([
            "kind":choice(SculptDesign.Operation.Kind.allCases.map(\.rawValue)),"axis":axis,"amount":number,
            "start":number,"end":number,"path":list(point,2,128),"offsets":list(point,27,27)
        ],requiring:["kind","axis","amount"])
        let cage=modelingObject(["vertices":list(point,4,512),"faces":list(list(integer,3,32),4,512),
                                 "creases":list(edge,0,1024)],requiring:["vertices","faces"])
        let design=modelingObject(["seed":choice(SculptDesign.Seed.allCases.map(\.rawValue)),
            "size":point,"center":point,"divisions":integer,"sharpness":number,"cage":cage,"operations":list(operation,0,12)],requiring:["seed"])
        let move=modelingObject(["vertices":list(integer,1,512),"deltaMM":point,"radius":number,"mirror":axis],requiring:["vertices","deltaMM"])
        return tool("sculpt","""
            Create, inspect or edit a subdivision solid or a faceted deformation of a source solid.
            Supply design or an existing featureID. Dimensions in component XYZ mm. divisions 0–3,
            sharpness 0 smooth to 1 angular. Custom closed cage faces and crease edges index vertices
            from zero. Optional loop splits opposite edges, refine subdivides the cage, move displaces
            vertices (select both edge endpoints or all face corners), in that order. Optional mirror
            axis reflects the move about cage center. Returns controls and zero-based edges.
            Modifier amount is degrees for bend/twist or fractional gain for taper/bulge/stretch.
            Use amount 0 for path (XYZ centerline) and lattice (27 XYZ offsets, X fastest).
            start/end inside 0–1 protect outer stations. seed body requires sourceBodyID on creation,
            produces a new linked faceted solid, 4096 triangles max. Use preview:true before applying.
            """, ["revision":integer,"featureID":string,"sourceBodyID":string,"design":design,
                  "loop":edge,"refine":boolean,"move":move,"preview":boolean], requiring:["revision"])
    }()

    func sculpt(_ args:Arguments, in doc:SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let revision=doc.part.package.manifest.revision
        let id:CADID?=try args.optional("featureID"), source:CADID?=try args.optional("sourceBodyID")
        let design:SculptDesign?=try args.optional("design")
        guard id != nil || design != nil else {throw MCPFailure("Supply a sculpt design or an existing featureID.")}
        var draft=try SculptDraft(featureID:id,in:doc.part)
        if let design {draft.design=design}
        if let source {
            guard id == nil, let body=doc.part.bodies.first(where:{$0.version.bodyId==source}) else {
                throw MCPFailure("Select a current body for a new Sculpt.")
            }
            draft.source=body.version
        }
        struct Move:Decodable {
            let vertices:[Int], deltaMM:SIMD3<Double>, radius:Double?, mirror:SculptDesign.Axis?
        }
        let loop:[Int]?=try args.optional("loop")
        let move:Move?=try args.optional("move")
        let refine:Bool=try args.optional("refine") ?? false
        let preview:Bool=try args.optional("preview") ?? false
        if let loop {
            guard loop.count==2 else {throw MCPFailure("Choose two edge vertices.")}
            draft.use(try draft.design.controls().loop(loop[0],loop[1]))
        }
        if refine {draft.use(try draft.design.controls().refined(sharpness:draft.design.sharpness ?? 0))}
        if let move {
            draft.use(try draft.design.controls().moving(move.vertices,by:move.deltaMM,radius:move.radius ?? 0,mirror:move.mirror))
        }
        let body: EvaluatedBody
        if design == nil, loop == nil, !refine, move == nil {
            guard let current=doc.part.versions.first(where:{$0.key.featureId==draft.id})?.value else {throw MCPFailure("Missing sculpt.")}
            body=current
        } else {
            body=try await draft.run(in:doc,revision:revision,preview:preview)
        }
        var result:Object=["revision":doc.part.package.manifest.revision,"featureID":draft.id.description,
                           "preview":preview,"bodyID":body.version.bodyId.description,"design":try json(draft.design),
                           "volumeMM3":body.scene.properties.volume]
        if let version=draft.source {result["sourceBodyID"]=version.bodyId.description}
        else {
            let cage=try draft.design.controls()
            result["controls"]=try json(cage);result["edges"]=cage.edgePairs
        }
        return result
    }
}
