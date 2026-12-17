import AppKit
import MacCadCore
import MacCadPersistence
import MacCadSketch
import PDFKit

/// Reuse geometry between MCP calls on the same document snapshot. Never cache
/// a PDF, export ticket, destination, or the native tessellation.
actor AssemblyProjectionCache {
    private var assembled: AssemblyDrawing?
    private var exploded: ExplodedAssemblyDrawing?

    func assembly(_ part: PartEvaluation, geometry: GeometryService,
                  settings: AssemblyDrawingSettings) async throws -> AssemblyDrawing {
        let drawing = try await AssemblyDrawing.prepare(for: part, geometry: geometry, settings: settings, reusing: assembled)
        try Task.checkCancellation()
        assembled = drawing
        return drawing
    }

    func explosion(_ part: PartEvaluation, geometry: GeometryService, title: String) async throws -> ExplodedAssemblyDrawing {
        if let exploded, exploded.title == title { return exploded }
        let drawing = try await ExplodedAssemblyDrawing.prepare(for: part, geometry: geometry, title: title)
        try Task.checkCancellation()
        if drawing.issues.isEmpty { exploded = drawing }
        return drawing
    }
}

extension MacCadMCP {
    static let explodedTools: [Tool] = {
        let group = modelingObject([
            "id": string, "name": string, "bodyIDs": strings,
            "direction": ["type": "array", "items": number, "minItems": 3, "maxItems": 3],
            "distanceMM": ["type": "number", "minimum": 0, "maximum": ExplodedViewLayout.Group.distanceRange.upperBound]
        ], requiring: ["name", "bodyIDs", "direction", "distanceMM"])
        let issue = modelingObject(["code": string, "date": string, "author": string, "change": string],
                                   requiring: ["code", "date", "author", "change"])
        let offsets = modelingObject(Dictionary(uniqueKeysWithValues: AssemblyDrawingSettings.Dimension.allCases.map { ($0.rawValue, number) }), requiring: [])
        let ids = Array(AssemblyDrawingSettings.Section.ids.dropFirst())
        let localOffsets = AssemblyDrawingSettings.Dimension.allCases.filter { !$0.isOverall }
        let section = modelingObject([
            "id": choice(ids), "axis": choice(["x", "y", "z"]), "fraction": number, "stationMM": number, "detailBodyID": string,
            "offsets": modelingObject(Dictionary(uniqueKeysWithValues: localOffsets.map { ($0.rawValue, number) }), requiring: [])
        ], requiring: ["id", "axis"])
        let auxiliary = modelingObject(["bodyID": string, "face": string], requiring: ["bodyID", "face"])
        let layout = modelingObject(["stationMM": number, "auxiliary": auxiliary, "axis": choice(["x", "y", "z"]), "fraction": number, "detailBodyID": string,
                                     "additionalSections": ["type": "array", "items": section, "maxItems": ids.count],
                                     "title": string, "organization": string, "number": string, "drawnBy": string,
                                     "checkedBy": string, "offsets": offsets, "revisions": ["type": "array", "items": issue]],
                                    requiring: [])
        return [
            tool("assembly_drawing", "Get status, preview or save a complete replacement layout, clear it or export an assembled A3 PDF. Supply revision except for status. Use stationMM to lock a world coordinate on any cut, overriding fraction. Preview returns issues without changing the model. Main cut A has optional detail B. Each additionalSections entry has a unique section letter (C, E, … Y) and an optional detail using the next letter. Axis is plane normal, fraction spans visible bounds, detailBodyID must be cut, offsets are paper mm from -6 to 6. For an auxiliary true-shape sheet set auxiliary.bodyID and auxiliary.face to a visible body and a persistent planar reference from get_topology with space authored. Omit auxiliary to remove the sheet. Export uses the saved or default layout and needs an absolute PDF path.",
                 ["action": choice(["status", "preview", "save", "clear", "export"]), "revision": integer, "layout": layout,
                  "path": string, "overwrite": boolean], requiring: ["action"]),
            tool("exploded_view", "Show a saved explosion with optional fraction from 0 (assembled) to 1 (full). Play from the current fraction or replay from the start at 1. Pause freezes the preview. Drawings always use full offsets. Preview a complete replacement groups array with revision. Keep saved group IDs, omit IDs for new groups, or use [] to clear. Apply or cancel with the returned previewID.",
                 ["action": choice(["status", "show", "play", "pause", "model", "preview", "apply", "cancel"]), "revision": integer,
                  "fraction": ["type": "number", "minimum": 0, "maximum": 1] as Object,
                  "groups": ["type": "array", "items": group, "maxItems": ExplodedViewLayout.maximumGroups],
                  "previewID": string], requiring: ["action"]),
            tool("export_exploded_pdf", "Export a saved exploded layout to a native A3 PDF. Choose engineering for vector lines, presentation for a dark shaded assembly, partsList for item balloons with quantities across A3 sheets, or figure for a monochrome patent illustration. Figure references use 100 plus the saved group number when a visible edge exists.",
                 ["revision": integer, "style": choice(["engineering", "presentation", "partsList", "figure"]), "path": string, "overwrite": boolean],
                 requiring: ["revision", "style", "path"])
        ]
    }()

    private struct ExplodedGroupInput: Decodable {
        let id: CADID?
        let name: String
        let bodyIDs: [CADID]
        let direction: SIMD3<Double>
        let distanceMM: Double
    }

    private func explodedGroups(_ layout: ExplodedViewLayout?) -> [Object] {
        (layout?.groups ?? []).map { group in
            ["id": group.id.description, "name": group.name, "bodyIDs": group.bodyIDs.map(\.description),
             "direction": vector(group.direction), "distanceMM": group.distance]
        }
    }

    func explodedView(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let action: String = try args.required("action")
        let fraction: Double? = try args.optional("fraction")
        if let fraction, action != "show" || !(0...1).contains(fraction) {
            throw MCPFailure("Supply a fraction from 0 to 1 only with show.")
        }
        let manifest = doc.part.package.manifest
        if let revision: UInt64 = try args.optional("revision"), revision != manifest.revision {
            throw MCPFailure("The model changed. Read the current revision.")
        }
        guard (args.values["groups"] != nil) == (action == "preview"),
              (args.values["previewID"] != nil) == (action == "apply" || action == "cancel") else {
            throw MCPFailure("Supply groups only for preview and previewID only for apply or cancel.")
        }
        switch action {
        case "status": break
        case "preview":
            let _: UInt64 = try args.required("revision")
            let inputs: [ExplodedGroupInput] = try args.required("groups")
            let saved = Set(manifest.explodedView?.groups.map(\.id) ?? [])
            let groups = try inputs.map { input -> ExplodedViewLayout.Group in
                if let id = input.id, !saved.contains(id) { throw MCPFailure("Omit the ID for a new exploded group.") }
                guard input.bodyIDs.allSatisfy({ doc.part.active[$0] != nil }) else {
                    throw MCPFailure("Choose active body IDs for each group.")
                }
                return try .init(id: input.id ?? CADID(), name: input.name, bodyIDs: input.bodyIDs,
                                 direction: input.direction, distance: input.distanceMM)
            }
            let layout = groups.isEmpty ? nil : try ExplodedViewLayout(groups: groups)
            guard layout != manifest.explodedView else { throw MCPFailure("Change the exploded layout before previewing.") }
            _ = try doc.previewAutomatedExplosion(layout)
        case "apply", "cancel":
            let id: UUID = try args.required("previewID")
            guard doc.explodedEditorID != nil, doc.explodedAutomationPreview == id else {
                throw MCPFailure("The exploded preview is no longer current. Check the editor and preview again.")
            }
            if action == "apply", !doc.saveExplodedView(doc.explodedDraftLayout) {
                throw MCPFailure(doc.error ?? "Could not save the exploded layout.")
            }
            doc.closeExplodedEditor()
        case "show", "play", "pause", "model":
            guard doc.explodedEditorID == nil, !doc.showsStudio,
                  action == "model" || (manifest.explodedView != nil && doc.canToggleExplodedView) else {
                throw MCPFailure("Finish editing, leave Studio and save a layout before showing the explosion.")
            }
            if action == "pause" {
                guard doc.isShowingExplodedView else { throw MCPFailure("Show the explosion before pausing.") }
                doc.stopExplosion()
            } else {
                doc.showExplodedView(action != "model")
                if action == "play" { doc.playExplosion() }
                if action == "show" { doc.scrubExplosion(fraction ?? 1) }
            }
        default: throw MCPFailure("Unknown exploded view action.")
        }

        let current = doc.part.package.manifest
        var result: Object = ["revision": current.revision, "groups": explodedGroups(current.explodedView),
                              "shown": doc.isShowingExplodedView, "editing": doc.explodedEditorID != nil,
                              "fraction": doc.isShowingExplodedView ? doc.explodedFraction : 0, "playing": doc.explosionPlaying]
        if let id = doc.explodedAutomationPreview {
            result["previewID"] = id.uuidString.lowercased()
            result["proposedGroups"] = explodedGroups(doc.explodedDraftLayout)
        }
        let offsets = doc.explodedPreviewOffsets
        result["bodies"] = doc.part.assembledBodies.map { body -> Object in
            let offset = offsets[body.id] ?? .zero
            return ["id": body.id.description, "name": doc.bodyDisplayNames.label(for: body.id),
                    "offsetMM": vector(offset), "minimumMM": vector(body.scene.properties.minimum + offset),
                    "maximumMM": vector(body.scene.properties.maximum + offset)]
        }
        return result
    }

    func assemblyDrawing(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        let part = doc.part
        let manifest = part.package.manifest
        let action: String = try args.required("action")
        let replacing = action == "save" || action == "preview"
        guard ["status", "clear", "preview", "save", "export"].contains(action),
              (args.values["layout"] != nil) == replacing,
              (args.values["path"] != nil) == (action == "export"),
              action == "export" || args.values["overwrite"] == nil else {
            throw MCPFailure("Supply a layout only for preview or save and a path only for export.")
        }
        let revision: UInt64? = try args.optional("revision")
        guard revision == manifest.revision || (revision == nil && action == "status") else {
            throw MCPFailure("Supply the current model revision.")
        }
        guard action == "status" || (doc.canShowAssemblyDrawing && !doc.saving) else {
            throw MCPFailure("Finish editing and show the assembled components.")
        }
        var result: Object = [:]
        if action == "clear" {
            guard doc.saveAssemblyDrawing(nil) else { throw MCPFailure(doc.error ?? "Could not clear layout.") }
        } else if replacing || action == "export" {
            var selected = manifest.assemblyDrawing ?? AssemblyDrawingSettings()
            if replacing {
                let input = Arguments(values: try args.object("layout"))
                selected = AssemblyDrawingSettings()
                selected.axis = try input.choice("axis", as: ShopDrawingSettings.SectionAxis.self) ?? .y
                selected.fraction = try input.optional("fraction") ?? 0.5
                selected.stationMM = try input.optional("stationMM")
                selected.detailBodyID = try input.optional("detailBodyID")
                if let view: AssemblyDrawingSettings.Auxiliary = try input.optional("auxiliary") {
                    selected.auxiliary = AssemblyDrawing.authoredPlane(view, in: part) ?? view
                }
                selected.additionalSections = try input.optional("additionalSections")
                selected.title = try input.optional("title") ?? ""
                selected.organization = try input.optional("organization") ?? ""
                selected.number = try input.optional("number") ?? ""
                selected.drawnBy = try input.optional("drawnBy") ?? ""
                selected.checkedBy = try input.optional("checkedBy") ?? ""
                selected.offsets = try input.optional("offsets") ?? [:]
                selected.revisions = try input.optional("revisions") ?? []
            }
            let settings = selected
            let title = doc.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
            try await withModelExportTicket(in: window) { ticket in
                let drawing = try await doc.drawingProjections.assembly(part, geometry: doc.geometry, settings: settings)
                try ticket.validate()
                let pdf = try await ShopDrawingPDF.renderPreview {
                    try drawing.render(settings, title: title, preview: action == "preview")
                }
                try ticket.validate()
                guard let pages = PDFDocument(data: pdf.data), pages.pageCount > 0 else { throw MCPFailure("Cannot open the drawing.") }
                result["sheets"] = pages.pageCount
                result["issues"] = pdf.issues
                result["cutPositionMM"] = drawing.cuts[0].position
                result["cutBodyIDs"] = drawing.cuts[0].cutBodyIDs.map(\.description)
                var sheet = 2
                result["sections"] = zip(settings.sections, drawing.cuts).map { section, cut -> Object in
                    var entry: Object = ["id": section.id, "sheet": sheet, "cutPositionMM": cut.position,
                                         "cutBodyIDs": cut.cutBodyIDs.map(\.description)]
                    sheet += 1
                    if let id = section.detailBodyID {
                        entry["detailID"] = section.detailID
                        entry["detailBodyID"] = id.description
                        entry["detailSheet"] = sheet
                        sheet += 1
                    }
                    return entry
                }
                if let input = settings.auxiliary {
                    var entry: Object = ["sheet": sheet, "bodyID": input.bodyID.description, "face": input.face]
                    if let view = drawing.auxiliary {
                        entry["normal"] = [view.normal.x, view.normal.y, view.normal.z]
                        entry["centerMM"] = [view.centroid.x, view.centroid.y, view.centroid.z]
                        entry["sizeMM"] = [view.span.x, view.span.y]
                    }
                    if let issue = drawing.auxiliaryIssue { entry["issue"] = issue }
                    result["auxiliary"] = entry
                }
                if action == "export" {
                    let url = try args.path(extensions: ["pdf"])
                    let overwrite = try args.optional("overwrite") ?? false
                    try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                        try pdf.data.write(to: staged)
                    }
                    result["path"] = url.path
                }
            }
            if action == "save" {
                guard doc.canShowAssemblyDrawing, doc.part.evaluationID == part.evaluationID,
                      doc.part.package.manifest.revision == revision, doc.saveAssemblyDrawing(settings) else {
                    throw MCPFailure(doc.error ?? "Refresh the model before applying the layout.")
                }
            }
        }
        let current = doc.part.package.manifest
        result["revision"] = current.revision
        result["saved"] = current.assemblyDrawing != nil
        let data = try JSONEncoder().encode(current.assemblyDrawing ?? AssemblyDrawingSettings())
        result["layout"] = try JSONSerialization.jsonObject(with: data)
        return result
    }

    func exportExplodedPDF(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        let part = doc.part
        let revision: UInt64 = try args.required("revision")
        guard part.package.manifest.revision == revision,
              doc.canShowExplodedDrawing, doc.explodedEditorID == nil, !doc.saving else {
            throw MCPFailure("Finish the current edit and use the current revision with a saved exploded layout.")
        }
        let style: String = try args.required("style")
        let url = try args.path(extensions: ["pdf"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        let title = doc.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
        try await withModelExportTicket(in: window) { ticket in
            let geometry = doc.geometry, projections = doc.drawingProjections
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                let drawing = try await projections.explosion(part, geometry: geometry, title: title)
                try ticket.validate()
                guard drawing.issues.isEmpty else { throw MCPFailure(drawing.issues.joined(separator: "\n")) }
                let shading = style == "presentation" ? try await drawing.makePresentation(in: part) : nil
                let parts = style == "partsList" ? PartsList.build(from: part) : nil
                let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(presentation: shading, partsList: parts, figure: style == "figure") }
                try ticket.validate()
                guard pdf.issues.isEmpty else { throw MCPFailure(pdf.issues.joined(separator: "\n")) }
                guard let document = PDFDocument(data: pdf.data), document.pageCount > 0 else { throw MCPFailure("The exported assembly sheet could not be opened.") }
                try pdf.data.write(to: staged)
            }
        }
        return ["revision": revision, "style": style, "path": url.path]
    }
}
