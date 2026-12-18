import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let precisionTool = tool("precision", """
        List current full rims, datum planes and cutter face IDs on one assembled body (offset and limit page each list, default 100, max 500). Pass a rim ID to evaluate nominal coordinates or compare measurements in mm. Optional datums in order A,B,C are three orthogonal planes or axial rim, shoulder plane and clocking rim. Otherwise use a frame at the world origin normal to the selected rim. For position use center errors offsetMM [dx,dy] and optionally farOffsetMM at the other end. Perpendicularity needs both. Optional MMC condition hole or shaft requires limitsMM [min,max] and measuredDiameterMM. For circularRunout or parallelism supply 3–4096 signed indicator readingsMM. Default tolerance is 0.1 mm. Returns unmeasured without readings. Optional image returns a PNG report.
        """, ["revision": integer, "body": string, "rim": string, "offset": integer, "limit": integer,
              "datums": array(string, min: 3, max: 3), "control": choice(PrecisionInspection.Control.self),
              "toleranceMM": number, "offsetMM": coordinates, "farOffsetMM": coordinates, "readingsMM": coordinates,
              "condition": choice(PrecisionInspection.Condition.self),
              "limitsMM": coordinates, "measuredDiameterMM": number, "image": boolean],
        requiring: ["revision", "body"], readOnly: true)

    static let cutterAccessTool = tool("cutter_access", """
        Screen ball-end cutter and holder access on one assembled body or selected face (ID from maccad_precision). Defaults Ø8 mm, 40 mm stickout, Ø24 mm holder, 240 area samples (24–1200). Limit axis tilt from each surface normal with maximumTiltDegrees (0–90, default 90). Estimate indexed and total coverage including tilted approaches, rank setups and flag obstructions. Detail adds contact positions and accessible tool axes in world coordinates. Image returns a PNG. Sampled mesh only, excluding stock, fixtures and neighbors. Does not verify toolpaths.
        """, ["revision": integer, "body": string, "face": string, "diameterMM": number, "stickoutMM": number,
              "holderMM": number, "maximumTiltDegrees": number, "samples": integer, "image": boolean, "detail": boolean],
        requiring: ["revision", "body"], readOnly: true)

    func precisionCall(_ name: String, args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        try requireRevision(args, in: doc)
        let id: CADID = try args.required("body")
        guard let body = doc.part.active[id].flatMap(doc.part.assembledBody) else { throw MCPFailure("Choose an active body.") }
        let evaluation = doc.part.evaluationID, title = doc.bodyDisplayNames.label(for: id), image = try args.optional("image") ?? false
        var output: Object = ["body": id.description, "revision": doc.part.package.manifest.revision]
        let graphic: PrecisionGraphic
        if name == "maccad_cutter_access" {
            var t = CutterAccess()
            t.diameterMM = try args.optional("diameterMM") ?? t.diameterMM; t.stickoutMM = try args.optional("stickoutMM") ?? t.stickoutMM
            t.holderMM = try args.optional("holderMM") ?? t.holderMM; t.maximumTiltDegrees = try args.optional("maximumTiltDegrees") ?? t.maximumTiltDegrees
            t.samples = try args.optional("samples") ?? t.samples; t.face = try args.optional("face")
            let r = try await t.analyze(scene: body.scene)
            output.merge(["tool": try json(t), "surfaceMM2": r.surfaceMM2, "blockedMM2": r.blockedMM2,
                          "indexedCoverage": r.indexedCoverage, "tiltedCoverage": r.tiltedCoverage,
                          "setups": try json(r.setups), "recommendation": r.recommendation,
                          "scope": "Area sampled on one mesh. No machine limits, fixtures, stock, neighbors or toolpath verification."]) { _, v in v }
            if try args.optional("detail") ?? false { output["contacts"] = try json(r.contacts) }
            graphic = PrecisionGraphic(name: title, result: .access(r))
        } else if let rim: String = try args.optional("rim") {
            guard !args.hasAny(["offset", "limit"]) else { throw MCPFailure("Remove catalog pagination when evaluating a rim.") }
            var req = PrecisionInspection.Request()
            req.rim = rim; req.datums = try args.optional("datums") ?? []; req.control = try args.optional("control") ?? .position
            req.toleranceMM = try args.optional("toleranceMM") ?? req.toleranceMM; req.offsetMM = try args.optional("offsetMM")
            req.farOffsetMM = try args.optional("farOffsetMM"); req.readingsMM = try args.optional("readingsMM") ?? []
            req.condition = try args.optional("condition") ?? .regardless; req.limitsMM = try args.optional("limitsMM")
            req.measuredDiameterMM = try args.optional("measuredDiameterMM")
            let r = try await PrecisionInspection.evaluate(req, scene: body.scene, geometry: doc.geometry)
            output.merge(["request": try json(req), "frame": try json(r.frame), "nominalMM": vector(r.nominalMM),
                          "nominalDiameterMM": r.nominalDiameterMM, "allowedMM": r.allowedMM, "bonusMM": r.bonusMM,
                          "status": r.status]) { _, v in v }
            output["sizeOK"] = r.sizeOK; output["deviationMM"] = r.deviationMM; output["marginMM"] = r.marginMM
            graphic = PrecisionGraphic(name: title, result: .inspection(r))
        } else {
            let offset = try args.optional("offset") ?? 0, limit = try args.optional("limit") ?? 100
            guard offset >= 0, (1...500).contains(limit) else { throw MCPFailure("Use offset ≥ 0 and limit 1–500.") }
            let invalid = "Specify a full rim ID for a control, measurement or image."
            guard !image else { throw MCPFailure(invalid) }
            try args.requireKeys(["document", "revision", "body", "offset", "limit", "image"], invalid)
            let mesh = body.scene.mesh, catalog = PrecisionInspection.Catalog(mesh)
            output.merge(["rims": try json(Array(catalog.rims.dropFirst(offset).prefix(limit))),
                          "planes": try json(Array(catalog.planes.dropFirst(offset).prefix(limit))),
                          "faces": mesh.faceReferences.sorted { $0.key < $1.key }.dropFirst(offset).prefix(limit).map { ["id": $0.value, "ordinal": $0.key] as Object },
                          "counts": ["rims": catalog.rims.count, "planes": catalog.planes.count, "faces": mesh.faceReferences.count]]) { _, v in v }
            return output
        }
        try Task.checkCancellation()
        try requireRevision(args, in: doc)
        guard evaluation == doc.part.evaluationID else { throw MCPFailure("The model changed during analysis.") }
        if image { pngs.append(try graphic.png()) }
        return output
    }
}
