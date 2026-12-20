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

    func assembly(_ part: PartEvaluation, geometry: GeometryService, settings: AssemblyDrawingSettings) async throws -> AssemblyDrawing {
        let drawing = try await AssemblyDrawing.prepare(for: part, geometry: geometry, settings: settings, reusing: assembled)
        try Task.checkCancellation(); assembled = drawing; return drawing
    }

    func explosion(_ part: PartEvaluation, geometry: GeometryService, title: String) async throws -> ExplodedAssemblyDrawing {
        if let exploded, exploded.title == title { return exploded }
        let drawing = try await ExplodedAssemblyDrawing.prepare(for: part, geometry: geometry, title: title)
        try Task.checkCancellation(); if drawing.issues.isEmpty { exploded = drawing }; return drawing
    }
}

extension MacCadMCP {
    static let explodedTools: [Tool] = {
        let axis = choice(ShopDrawingSettings.SectionAxis.self), ids = Array(AssemblyDrawingSettings.Section.ids.dropFirst())
        let group = modelingObject(["id": string, "name": string, "bodyIDs": strings, "direction": xyz,
                                    "distanceMM": range(0...ExplodedViewLayout.Group.distanceRange.upperBound)],
                                   requiring: ["name", "bodyIDs", "direction", "distanceMM"])
        let localOffsets = uniformObject(AssemblyDrawingSettings.Dimension.allCases.filter { !$0.isOverall }.map(\.rawValue), requiring: [])
        let jog = uniformObject(["splitMM", "stationMM"])
        let span = uniformObject(["lowerMM", "upperMM"])
        let alignment = uniformObject(["pivotXMM", "angleDegrees"])
        let section = modelingObject(["alignment": alignment, "breakRange": span, "revolved": boolean, "jog": jog, "id": choice(ids), "axis": axis, "fraction": number, "stationMM": number, "detailBodyID": string, "offsets": localOffsets],
                                     requiring: ["id", "axis"])
        let face = uniformObject(["bodyID", "face"], type: string)
        let layout = modelingObject([
            "faceDimensions": array(modelingObject(["first": face, "second": face], requiring: ["first", "second"]), max: 12),
            "quality": choice(AssemblyDrawingSettings.Quality.self), "hiddenEdges": boolean,
            "projection": choice(AssemblyDrawingSettings.Projection.self),
            "alignment": alignment, "breakRange": span, "revolved": boolean, "jog": jog, "clouds": choice(["capture", "keep", "off"]),
            "stationMM": number, "auxiliary": face, "axis": axis, "fraction": number,
            "detailBodyID": string, "additionalSections": array(section, max: ids.count), "title": string, "organization": string,
            "number": string, "drawnBy": string, "checkedBy": string,
            "offsets": uniformObject(AssemblyDrawingSettings.Dimension.allCases.map(\.rawValue), requiring: []),
            "revisions": array(uniformObject(["code", "date", "author", "change"], type: string))
        ], requiring: [])
        return [
            tool("assembly_drawing", "Get status, preview or save a complete replacement layout, clear it or export an assembled A3 PDF. Supply revision except for status. General arrangement defaults to sampled, thirdAngle. For exact solid visibility set quality to exact, optionally hiddenEdges true. Dense models fail explicitly. Set projection to firstAngle for top below front. Use stationMM to lock a world coordinate on any cut, overriding fraction. On a Y cut without detail, jog, break or revolution, alignment.pivotXMM and angleDegrees (signed 1 to 135) turn the right leg around Z from +X toward +Y. For straight sections set revolved true to overlay the rotated cut on sheet 1 or breakRange.lowerMM and upperMM to omit a span on the section sheet (X for Y and Z cuts, Y for X cuts, no detail). Offset cuts use jog.stationMM above jog.splitMM along X for a Y cut or Y for X and Z cuts. Set clouds to capture a drawing baseline, keep the saved one, or off to remove it. Merge returned template into a layout for shared title fields and style. Preview returns issues without changing the model. Main cut A has optional detail B. Each additionalSections entry has a unique section letter (C, E, … Y) and an optional detail using the next letter. Axis is plane normal, fraction spans visible bounds, detailBodyID must be cut, offsets are paper mm from -6 to 6. For an auxiliary true-shape sheet set auxiliary.bodyID and auxiliary.face to a visible body and a persistent planar reference from get_topology with space authored. Omit auxiliary to remove the sheet. For up to 12 faceDimensions, set first and second like auxiliary to parallel planes on different bodies. Each dimension sheet measures normal spacing, not body clearance. Export uses the saved or default layout and needs an absolute PDF path.",
                 ["action": choice(["status", "preview", "save", "clear", "export"]), "revision": integer, "layout": layout, "path": string, "overwrite": boolean], requiring: ["action"]),
            tool("exploded_view", "Show a saved explosion with optional fraction from 0 (assembled) to 1 (full). Play from the current fraction or replay from the start at 1. Pause freezes the preview. Drawings always use full offsets. Preview a complete replacement groups array with revision. Keep saved group IDs, omit IDs for new groups, or use [] to clear. Apply or cancel with the returned previewID.",
                 ["action": choice(["status", "show", "play", "pause", "model", "preview", "apply", "cancel"]), "revision": integer,
                  "fraction": range(0...1), "groups": array(group, max: ExplodedViewLayout.maximumGroups), "previewID": string], requiring: ["action"]),
            tool("export_exploded_pdf", "Export a saved exploded layout to a native A3 PDF. Choose engineering for vector lines, presentation for a dark shaded assembly, partsList for item balloons with quantities across A3 sheets, or figure for a monochrome patent illustration. Figure references use 100 plus the saved group number when a visible edge exists.",
                 ["revision": integer, "style": choice(["engineering", "presentation", "partsList", "figure"]), "path": string, "overwrite": boolean], requiring: ["revision", "style", "path"])
        ]
    }()

    private struct ExplodedGroupInput: Decodable {
        let id: CADID?; let name: String; let bodyIDs: [CADID]; let direction: SIMD3<Double>; let distanceMM: Double
    }

    private func explodedGroups(_ layout: ExplodedViewLayout?) -> [Object] {
        (layout?.groups ?? []).map { ["id": $0.id.description, "name": $0.name, "bodyIDs": $0.bodyIDs.map(\.description), "direction": vector($0.direction), "distanceMM": $0.distance] }
    }

    func explodedView(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        let action: String = try args.required("action"), fraction: Double? = try args.optional("fraction"), manifest = doc.part.package.manifest
        if let fraction, action != "show" || !(0...1).contains(fraction) { throw MCPFailure("Supply a fraction from 0 to 1 only with show.") }
        if let revision: UInt64 = try args.optional("revision"), revision != manifest.revision { throw MCPFailure("The model changed. Read the current revision.") }
        guard args.has("groups") == (action == "preview"), args.has("previewID") == (action == "apply" || action == "cancel") else {
            throw MCPFailure("Supply groups only for preview and previewID only for apply or cancel.")
        }
        switch action {
        case "status": break
        case "preview":
            let _: UInt64 = try args.required("revision")
            let inputs: [ExplodedGroupInput] = try args.required("groups"), saved = Set(manifest.explodedView?.groups.map(\.id) ?? [])
            let groups = try inputs.map { g -> ExplodedViewLayout.Group in
                if let id = g.id, !saved.contains(id) { throw MCPFailure("Omit the ID for a new exploded group.") }
                guard g.bodyIDs.allSatisfy({ doc.part.active[$0] != nil }) else { throw MCPFailure("Choose active body IDs for each group.") }
                return try .init(id: g.id ?? CADID(), name: g.name, bodyIDs: g.bodyIDs, direction: g.direction, distance: g.distanceMM)
            }
            let layout = groups.isEmpty ? nil : try ExplodedViewLayout(groups: groups)
            guard layout != manifest.explodedView else { throw MCPFailure("Change the exploded layout before previewing.") }
            _ = try doc.previewAutomatedExplosion(layout)
        case "apply", "cancel":
            guard try doc.explodedAutomationPreview == (args.required("previewID") as UUID), doc.explodedEditorID != nil else {
                throw MCPFailure("The exploded preview is no longer current. Check the editor and preview again.")
            }
            if action == "apply", !doc.saveExplodedView(doc.explodedDraftLayout) { throw MCPFailure(doc.error ?? "Could not save the exploded layout.") }
            doc.closeExplodedEditor()
        case "show", "play", "pause", "model":
            guard doc.explodedEditorID == nil, !doc.showsStudio, action == "model" || (manifest.explodedView != nil && doc.canToggleExplodedView) else {
                throw MCPFailure("Finish editing, leave Studio and save a layout before showing the explosion.")
            }
            if action == "pause" {
                guard doc.isShowingExplodedView else { throw MCPFailure("Show the explosion before pausing.") }
                doc.stopExplosion()
            } else {
                doc.showExplodedView(action != "model")
                if action == "play" { doc.playExplosion() }; if action == "show" { doc.scrubExplosion(fraction ?? 1) }
            }
        default: throw MCPFailure("Unknown exploded view action.")
        }
        let current = doc.part.package.manifest, offsets = doc.explodedPreviewOffsets
        return Self.compact([
            "revision": current.revision, "groups": explodedGroups(current.explodedView),
            "shown": doc.isShowingExplodedView, "editing": doc.explodedEditorID != nil,
            "fraction": doc.isShowingExplodedView ? doc.explodedFraction : 0, "playing": doc.explosionPlaying,
            "previewID": doc.explodedAutomationPreview?.uuidString.lowercased(),
            "proposedGroups": doc.explodedAutomationPreview != nil ? explodedGroups(doc.explodedDraftLayout) : nil,
            "bodies": doc.part.assembledBodies.map { body -> Object in
                let offset = offsets[body.id] ?? .zero
                return ["id": body.id.description, "name": doc.bodyDisplayNames.label(for: body.id), "offsetMM": vector(offset),
                        "minimumMM": vector(body.scene.properties.minimum + offset), "maximumMM": vector(body.scene.properties.maximum + offset)]
            }
        ])
    }

    func assemblyDrawing(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, part = doc.part, manifest = part.package.manifest
        let action: String = try args.required("action"), replacing = action == "save" || action == "preview"
        guard ["status", "clear", "preview", "save", "export"].contains(action), args.has("layout") == replacing,
              args.has("path") == (action == "export"), action == "export" || !args.has("overwrite") else {
            throw MCPFailure("Supply a layout only for preview or save and a path only for export.")
        }
        let revision: UInt64? = try args.optional("revision")
        guard revision == manifest.revision || (revision == nil && action == "status") else { throw MCPFailure("Supply the current model revision.") }
        guard action == "status" || (doc.canShowAssemblyDrawing && !doc.saving) else { throw MCPFailure("Finish editing and show the assembled components.") }
        var result: Object = [:]
        if action == "clear" {
            guard doc.saveAssemblyDrawing(nil) else { throw MCPFailure(doc.error ?? "Could not clear layout.") }
        } else if replacing || action == "export" {
            var settings = manifest.assemblyDrawing ?? AssemblyDrawingSettings()
            if replacing {
                let input = try args.sub("layout"); settings = AssemblyDrawingSettings()
                settings.quality = try input.choice("quality", as: AssemblyDrawingSettings.Quality.self)
                settings.projection = try input.choice("projection", as: AssemblyDrawingSettings.Projection.self)
                settings.hiddenEdges = try input.optional("hiddenEdges")
                settings.alignment = try input.optional("alignment")
                settings.jog = try input.optional("jog")
                settings.breakRange = try input.optional("breakRange")
                settings.revolved = try input.optional("revolved")
                switch try input.optional("clouds") as String? {
                case "capture": settings.cloudBaseline = AssemblyDrawing.snapshot(part)
                case "keep":
                    guard let baseline = manifest.assemblyDrawing?.cloudBaseline else { throw MCPFailure("Capture a revision baseline first.") }
                    settings.cloudBaseline = baseline
                case "off", nil: break
                default: throw MCPFailure("Choose capture, keep or off for revision clouds.")
                }
                settings.faceDimensions = try (input.optional("faceDimensions") as [AssemblyDrawingSettings.FacePair]?).map { pairs in
                    pairs.map { .init(first: AssemblyDrawing.authoredPlane($0.first, in: part) ?? $0.first,
                                      second: AssemblyDrawing.authoredPlane($0.second, in: part) ?? $0.second) }
                }
                settings.axis = try input.choice("axis", as: ShopDrawingSettings.SectionAxis.self) ?? .y
                settings.fraction = try input.optional("fraction") ?? 0.5; settings.stationMM = try input.optional("stationMM")
                settings.detailBodyID = try input.optional("detailBodyID"); settings.additionalSections = try input.optional("additionalSections")
                settings.auxiliary = try (input.optional("auxiliary") as AssemblyDrawingSettings.Auxiliary?).map { AssemblyDrawing.authoredPlane($0, in: part) ?? $0 }
                settings.title = try input.optional("title") ?? ""; settings.organization = try input.optional("organization") ?? ""
                settings.number = try input.optional("number") ?? ""; settings.drawnBy = try input.optional("drawnBy") ?? ""
                settings.checkedBy = try input.optional("checkedBy") ?? ""
                settings.offsets = try input.optional("offsets") ?? [:]; settings.revisions = try input.optional("revisions") ?? []
            }
            let reviewed = settings
            let title = doc.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
            try await withModelExportTicket(in: window) { ticket in
                let drawing = try await doc.drawingProjections.assembly(part, geometry: doc.geometry, settings: settings)
                try ticket.validate()
                let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(reviewed, title: title, preview: action == "preview") }
                try ticket.validate()
                guard let pages = PDFDocument(data: pdf.data), pages.pageCount > 0 else { throw MCPFailure("Cannot open the drawing.") }
                var sheet = 2
                let sections: [Object] = zip(settings.sections, drawing.cuts).map { section, cut -> Object in
                    let base = sheet; sheet += section.detailBodyID == nil ? 1 : 2
                    let jog: Object? = section.jog.map { ["splitMM": $0.splitMM, "stationMM": $0.stationMM] }
                    let omitted: Object? = section.breakRange.map { ["lowerMM": $0.lowerMM, "upperMM": $0.upperMM] }
                    let alignment: Object? = section.alignment.map { ["pivotXMM": $0.pivotXMM, "angleDegrees": $0.angleDegrees] }
                    return Self.compact(["alignment": alignment, "breakRange": omitted, "revolved": section.revolved, "jog": jog, "id": section.id, "sheet": base, "cutPositionMM": cut.position, "cutBodyIDs": cut.cutBodyIDs.map(\.description),
                                         "detailID": section.detailBodyID != nil ? section.detailID : nil,
                                         "detailBodyID": section.detailBodyID?.description, "detailSheet": section.detailBodyID != nil ? base + 1 : nil])
                }
                let aux: Object? = settings.auxiliary.map { input in
                    Self.compact(["sheet": sheet, "bodyID": input.bodyID.description, "face": input.face,
                                  "normal": drawing.auxiliary.map { vector($0.normal) }, "centerMM": drawing.auxiliary.map { vector($0.centroid) },
                                  "sizeMM": drawing.auxiliary.map { [$0.span.x, $0.span.y] }, "issue": drawing.auxiliaryIssue])
                }
                result = Self.compact(["sheets": pages.pageCount, "issues": pdf.issues, "cutPositionMM": drawing.cuts[0].position,
                                       "cutBodyIDs": drawing.cuts[0].cutBodyIDs.map(\.description), "sections": sections, "auxiliary": aux])
                if !drawing.spacings.isEmpty {
                    let firstSheet = sheet + (aux == nil ? 0 : 1)
                    let dimensions: [Object] = drawing.spacings.enumerated().map { index, spacing in
                        Self.compact(["sheet": firstSheet + index, "distanceMM": spacing?.distance, "issue": drawing.spacingIssues[index]])
                    }
                    result["faceDimensions"] = dimensions
                }
                if let baseline = settings.cloudBaseline {
                    let delta = drawing.changes(from: baseline)
                    result["clouds"] = ["baselineRevision": baseline.revision, "changedBodyIDs": delta.changed.map(\.description),
                                        "hiddenOrRemovedBodyIDs": delta.removed] as Object
                }
                result["quality"] = drawing.quality.rawValue
                result["projection"] = (settings.projection ?? .thirdAngle).rawValue
                result["hiddenEdges"] = settings.hiddenEdges ?? false
                if action == "export" {
                    let url = try args.path(extensions: ["pdf"])
                    try await STEPDestination.write(to: url, replacingExisting: args.overwrite(), beforeReplacement: { try ticket.validate() }) { try pdf.data.write(to: $0) }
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
        result["revision"] = current.revision; result["saved"] = current.assemblyDrawing != nil
        var saved = current.assemblyDrawing ?? AssemblyDrawingSettings()
        let baseline = saved.cloudBaseline
        saved.cloudBaseline = nil
        var serialized = try json(saved) as? Object ?? [:]
        if let baseline {
            serialized["clouds"] = "keep"
            result["baselineRevision"] = baseline.revision
        }
        result["template"] = try json(AssemblyDrawing.Template(saved))
        result["layout"] = serialized
        return result
    }

    func exportExplodedPDF(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, part = doc.part, revision: UInt64 = try args.required("revision")
        guard part.package.manifest.revision == revision, doc.canShowExplodedDrawing, doc.explodedEditorID == nil, !doc.saving else {
            throw MCPFailure("Finish the current edit and use the current revision with a saved exploded layout.")
        }
        let style: String = try args.required("style"), url = try args.path(extensions: ["pdf"])
        let title = doc.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
        try await writeExport(to: url, overwrite: args.overwrite(), in: window) {
            let drawing = try await doc.drawingProjections.explosion(part, geometry: doc.geometry, title: title)
            guard drawing.issues.isEmpty else { throw MCPFailure(drawing.issues.joined(separator: "\n")) }
            let shading = style == "presentation" ? try await drawing.makePresentation(in: part) : nil
            let parts = style == "partsList" ? PartsList.build(from: part) : nil
            let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(presentation: shading, partsList: parts, figure: style == "figure") }
            guard pdf.issues.isEmpty else { throw MCPFailure(pdf.issues.joined(separator: "\n")) }
            guard let document = PDFDocument(data: pdf.data), document.pageCount > 0 else { throw MCPFailure("The exported assembly sheet could not be opened.") }
            return pdf.data
        }
        return ["revision": revision, "style": style, "path": url.path]
    }
}
