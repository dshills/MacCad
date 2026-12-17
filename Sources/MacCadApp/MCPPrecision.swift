import MacCadSketch
import Foundation
import MacCadCore

extension MacCadMCP {
    static let precisionTool = tool("precision", """
        List current full rims, datum planes and cutter face IDs on one assembled body (offset and limit page each list, default 100, max 500). Pass a rim ID to evaluate nominal coordinates or compare measurements in mm. Optional datums in order A,B,C are three orthogonal planes or axial rim, shoulder plane and clocking rim. Otherwise use a frame at the world origin normal to the selected rim. For position use center errors offsetMM [dx,dy] and optionally farOffsetMM at the other end. Perpendicularity needs both. Optional MMC condition hole or shaft requires limitsMM [min,max] and measuredDiameterMM. For circularRunout or parallelism supply 3–4096 signed indicator readingsMM. Default tolerance is 0.1 mm. Returns unmeasured without readings. Optional image returns a PNG report.
        """, ["revision":integer,"body":string,"rim":string,"offset":integer,"limit":integer,
              "datums":["type":"array","items":string,"minItems":3,"maxItems":3] as Object,
              "control":choice(PrecisionInspection.Control.allCases.map(\.rawValue)),"toleranceMM":number,
              "offsetMM":coordinates,"farOffsetMM":coordinates,"readingsMM":coordinates,
              "condition":choice(PrecisionInspection.Condition.allCases.map(\.rawValue)),
              "limitsMM":coordinates,"measuredDiameterMM":number,"image":boolean],
        requiring:["revision","body"],readOnly:true)

    static let cutterAccessTool = tool("cutter_access", """
        Screen ball-end cutter and holder access on one assembled body or selected face (ID from maccad_precision). Defaults Ø8 mm, 40 mm stickout, Ø24 mm holder, 240 area samples (24–1200). Limit axis tilt from each surface normal with maximumTiltDegrees (0–90, default 90). Estimate indexed and total coverage including tilted approaches, rank setups and flag obstructions. Detail adds contact positions and accessible tool axes in world coordinates. Image returns a PNG. Sampled mesh only, excluding stock, fixtures and neighbors. Does not verify toolpaths.
        """, ["revision":integer,"body":string,"face":string,"diameterMM":number,"stickoutMM":number,
              "holderMM":number,"maximumTiltDegrees":number,"samples":integer,"image":boolean,"detail":boolean],
        requiring:["revision","body"],readOnly:true)

    func precisionCall(_ name: String, args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        try requireRevision(args,in:doc)
        let id: CADID = try args.required("body")
        guard let body = doc.part.active[id].flatMap(doc.part.assembledBody) else {
            throw MCPFailure("Choose an active body.")
        }
        let evaluation = doc.part.evaluationID
        let title = doc.bodyDisplayNames.label(for:id)
        let image = try args.optional("image") ?? false
        var output: Object = ["body":id.description,"revision":doc.part.package.manifest.revision]
        let graphic: PrecisionGraphic
        if name == "maccad_cutter_access" {
            var tool = CutterAccess()
            tool.diameterMM = try args.optional("diameterMM") ?? tool.diameterMM
            tool.stickoutMM = try args.optional("stickoutMM") ?? tool.stickoutMM
            tool.holderMM = try args.optional("holderMM") ?? tool.holderMM
            tool.maximumTiltDegrees = try args.optional("maximumTiltDegrees") ?? tool.maximumTiltDegrees
            tool.samples = try args.optional("samples") ?? tool.samples
            tool.face = try args.optional("face")
            let result = try await tool.analyze(scene:body.scene)
            output["tool"] = try json(tool)
            output["surfaceMM2"] = result.surfaceMM2
            output["blockedMM2"] = result.blockedMM2
            output["indexedCoverage"] = result.indexedCoverage
            output["tiltedCoverage"] = result.tiltedCoverage
            output["setups"] = try json(result.setups)
            output["recommendation"] = result.recommendation
            output["scope"] = "Area sampled on one mesh. No machine limits, fixtures, stock, neighbors or toolpath verification."
            if try args.optional("detail") ?? false { output["contacts"] = try json(result.contacts) }
            graphic = PrecisionGraphic(name:title,result:.access(result))
        } else if let rim: String = try args.optional("rim") {
            guard args.values["offset"] == nil, args.values["limit"] == nil else { throw MCPFailure("Remove catalog pagination when evaluating a rim.") }
            var request = PrecisionInspection.Request()
            request.rim = rim
            request.datums = try args.optional("datums") ?? []
            request.control = try args.optional("control") ?? .position
            request.toleranceMM = try args.optional("toleranceMM") ?? request.toleranceMM
            request.offsetMM = try args.optional("offsetMM")
            request.farOffsetMM = try args.optional("farOffsetMM")
            request.readingsMM = try args.optional("readingsMM") ?? []
            request.condition = try args.optional("condition") ?? .regardless
            request.limitsMM = try args.optional("limitsMM")
            request.measuredDiameterMM = try args.optional("measuredDiameterMM")
            let r = try await PrecisionInspection.evaluate(request,scene:body.scene,geometry:doc.geometry)
            output["request"] = try json(request)
            output["frame"] = try json(r.frame)
            output["nominalMM"] = vector(r.nominalMM)
            output["nominalDiameterMM"] = r.nominalDiameterMM
            output["allowedMM"] = r.allowedMM
            output["bonusMM"] = r.bonusMM
            output["sizeOK"] = r.sizeOK
            output["status"] = r.status
            output["deviationMM"] = r.deviationMM
            output["marginMM"] = r.marginMM
            graphic = PrecisionGraphic(name:title,result:.inspection(r))
        } else {
            let offset = try args.optional("offset") ?? 0
            let limit = try args.optional("limit") ?? 100
            guard offset >= 0, (1...500).contains(limit) else { throw MCPFailure("Use offset ≥ 0 and limit 1–500.") }
            guard !image, Set(args.values.keys).isSubset(of:["document","revision","body","offset","limit","image"]) else {
                throw MCPFailure("Specify a full rim ID for a control, measurement or image.")
            }
            let mesh = body.scene.mesh
            let catalog = PrecisionInspection.Catalog(mesh)
            output["rims"] = try json(Array(catalog.rims.dropFirst(offset).prefix(limit)))
            output["planes"] = try json(Array(catalog.planes.dropFirst(offset).prefix(limit)))
            output["faces"] = mesh.faceReferences.sorted { $0.key < $1.key }.dropFirst(offset).prefix(limit).map {
                ["id":$0.value,"ordinal":$0.key] as Object
            }
            output["counts"] = ["rims":catalog.rims.count,"planes":catalog.planes.count,"faces":mesh.faceReferences.count]
            return output
        }
        try Task.checkCancellation()
        try requireRevision(args,in:doc)
        guard evaluation == doc.part.evaluationID else { throw MCPFailure("The model changed during analysis.") }
        if image { pngs.append(try graphic.png()) }
        return output
    }
}
