import Foundation
import MacCadCore
import MacCadPersistence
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
        Screen ball-end cutter and holder access on one assembled body or selected face (ID from maccad_precision). Defaults Ø8 mm, 40 mm stickout, Ø24 mm holder, 240 area samples (24–1200). Limit axis tilt from each surface normal with maximumTiltDegrees (0–90, default 90). Estimate indexed and total coverage including tilted approaches, rank setups and flag obstructions. Uncertain contacts within mesh tolerance contribute to uncertainMM2 and never count as reachable. Detail adds contact positions and accessible tool axes in world coordinates. Image returns a PNG. Sampled mesh only, excluding stock, fixtures and neighbors. Does not verify toolpaths.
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
            output.merge(["tool": try json(t), "surfaceMM2": r.surfaceMM2, "blockedMM2": r.blockedMM2, "uncertainMM2": r.uncertainMM2,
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

extension MacCadMCP {
    static var manufacturingDefinitionTool: Tool {
        tool("manufacturing_definition", """
            Author associative 3D PMI. Use list to find saved definition IDs, inspect with definitionID to resolve live limits,
            preview or save with name, body, rim and optional datums A/B/C from maccad_precision plus control, toleranceMM,
            signed deviationsMM [lower,upper] spanning zero and raMicrometers. Optional condition defaults to regardless.
            Supply definitionID to replace an existing entry. inspect, preview and save accept image, angleDegrees and
            mateID for a coaxial hole/shaft MMC fit, using size limits and virtual conditions. Save and remove are one
            undoable edit, save the document to persist. Export all resolved definitions as MacCad.PMI/1 JSON in the result
            and optionally to an absolute .json path. A .step or .stp path writes verified AP242 solids with semantic
            dimensions, GD&T and datums for all annotated bodies. Use import_step to restore them. Design intent only.
            """, ["revision": integer, "action": choice(["list", "inspect", "preview", "save", "remove", "export"]),
                  "definitionID": string, "name": string, "body": string, "rim": string, "datums": array(string, min: 3, max: 3),
                  "control": choice(PrecisionInspection.Control.self), "condition": choice(PrecisionInspection.Condition.self),
                  "toleranceMM": number, "deviationsMM": array(number, min: 2, max: 2), "raMicrometers": number,
                  "mateID": string, "image": boolean, "angleDegrees": number, "path": string, "overwrite": boolean],
             requiring: ["revision", "action"])
    }

    func manufacturingDefinition(_ args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        try requireRevision(args, in: doc)
        let action: String = try args.required("action")
        let part = doc.part, manifest = part.package.manifest
        let saved = manifest.manufacturingDefinitions
        let common: Set<String> = ["document", "revision", "action"]
        let invalid = "Remove the unrelated fields for this 3D PMI action."
        var response: Object = ["revision": manifest.revision]
        func unchanged() throws {
            try Task.checkCancellation()
            try requireRevision(args, in: doc)
            guard part.evaluationID == doc.part.evaluationID else { throw MCPFailure("The model changed during analysis.") }
        }
        if action == "list" {
            try args.requireKeys(common, invalid)
            response["items"] = try json(saved)
            return response
        }
        if action == "export" {
            try args.requireKeys(common.union(["path", "overwrite"]), invalid)
            let report = try await PrecisionInspection.Package.resolve(part, using: doc.geometry)
            try unchanged()
            response["package"] = try json(report)
            if args.has("path") {
                let url = try args.path(extensions: ["json", "step", "stp"])
                let data: Data
                if url.pathExtension.lowercased() == "json" {
                    data = try report.encoded()
                } else {
                    let verified = try await report.verifiedAP242(in: doc)
                    try unchanged()
                    data = verified.bytes
                    response["verifiedAP242"] = ["bodies": verified.occurrences.count,
                                                 "definitions": report.items.count, "bytes": data.count]
                }
                let window = try openWindow(for: args.required("document")), overwrite = try args.overwrite()
                try await withModelExportTicket(in: window) { ticket in
                    try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) {
                        try data.write(to: $0)
                    }
                }
                response["path"] = url.path
            } else if args.has("overwrite") { throw MCPFailure("Supply a JSON or STEP path to overwrite.") }
            return response
        }
        func selected(_ field: String) throws -> ManufacturingDefinition {
            let id: CADID = try args.required(field)
            guard let entry = saved.first(where: { $0.id == id }) else { throw MCPFailure("Choose a saved 3D definition.") }
            return entry
        }
        if action == "remove" {
            try args.requireKeys(common.union(["definitionID"]), invalid)
            try doc.saveManufacturingDefinition(nil, id: selected("definitionID").id)
            return ["revision": doc.part.package.manifest.revision]
        }
        let entry: ManufacturingDefinition
        if action == "inspect" {
            try args.requireKeys(common.union(["definitionID", "mateID", "image", "angleDegrees"]), invalid)
            entry = try selected("definitionID")
        } else {
            guard ["preview", "save"].contains(action), !args.hasAny(["path", "overwrite"]) else { throw MCPFailure(invalid) }
            let id = args.has("definitionID") ? try selected("definitionID").id : CADID()
            entry = try ManufacturingDefinition(id: id, bodyID: args.required("body"), name: args.required("name"),
                                                rim: args.required("rim"), datums: args.optional("datums") ?? [],
                                                control: args.required("control"), condition: args.optional("condition") ?? .regardless,
                                                toleranceMM: args.required("toleranceMM"), deviationsMM: args.required("deviationsMM"),
                                                raMicrometers: args.required("raMicrometers"))
        }
        func scene(_ definition: ManufacturingDefinition) throws -> SolidScene {
            guard let body = part.active[definition.bodyID].flatMap(part.assembledBody) else {
                throw MCPFailure("Restore the body for “\(definition.name)” or choose another body.")
            }
            return body.scene
        }
        let target = try scene(entry)
        let value = try await PrecisionInspection.annotate(entry, on: target, geometry: doc.geometry)
        response["item"] = try json(value)
        if args.has("mateID") {
            let mate = try selected("mateID")
            guard mate.id != entry.id else { throw MCPFailure("Select a separate mating part.") }
            let other = try await PrecisionInspection.annotate(mate, on: scene(mate), geometry: doc.geometry)
            response["fit"] = try json(value.fit(with: other))
        }
        try unchanged()
        if try args.optional("image") ?? false {
            let angle: Double = try args.optional("angleDegrees") ?? 32
            guard (-360...360).contains(angle) else { throw MCPFailure("Use an image angle between −360° and 360°.") }
            pngs.append(try ManufacturingGraphic(item: value, scene: target, angle: angle).png())
        } else if args.has("angleDegrees") { throw MCPFailure("Request an image to set a view angle.") }
        if action == "save" {
            try doc.saveManufacturingDefinition(entry, id: entry.id)
            response["revision"] = doc.part.package.manifest.revision
        }
        return response
    }
}

extension PrecisionInspection.Package {
    @MainActor func verifiedAP242(in document: SceneDocument) async throws -> GeometryService.VerifiedSTEP {
        let groups = Dictionary(grouping: items, by: { $0.definition.bodyID })
        var bodies = [GeometryService.ExchangeBody]()
        for body in document.exportScope().bodies {
            guard let annotations = groups[body.id] else { continue }
            var item = body.assemblyItem
            item.annotations = try annotations.map { a in
                let datums = a.datums.map { ref in
                    ref.diameterMM == nil ? -Int32(ref.ordinal) : Int32(ref.ordinal)
                }
                return try .init(a.definition, diameter: a.nominalDiameterMM, rim: a.target.ordinal, datums: datums)
            }
            bodies.append(item)
        }
        guard bodies.count == groups.count else { throw MCPFailure("Restore all annotated bodies before exporting STEP.") }
        return try await document.geometry.verifiedSTEPExchange(bodies)
    }
}
