import AppKit
import Combine
import MacCadCore
import MacCadPersistence
import MacCadSketch
import PDFKit

extension MacCadMCP {
    static let explodedTools: [Tool] = {
        let group = modelingObject([
            "id": string, "name": string, "bodyIDs": strings,
            "direction": ["type": "array", "items": number, "minItems": 3, "maxItems": 3],
            "distanceMM": ["type": "number", "minimum": 0, "maximum": ExplodedViewLayout.Group.distanceRange.upperBound]
        ], requiring: ["name", "bodyIDs", "direction", "distanceMM"])
        return [
            tool("exploded_view", "Read status or show the saved explosion, then return to model. Preview a complete replacement groups array with revision. Keep saved group IDs, omit IDs for new groups, or use [] to clear. Apply or cancel with the returned previewID.",
                 ["action": choice(["status", "show", "model", "preview", "apply", "cancel"]), "revision": integer,
                  "groups": ["type": "array", "items": group, "maxItems": ExplodedViewLayout.maximumGroups],
                  "previewID": string], requiring: ["action"]),
            tool("export_exploded_pdf", "Export a saved exploded layout to a native A3 PDF. Choose engineering for vector lines or presentation for a dark shaded assembly and assembled inset.",
                 ["revision": integer, "style": choice(["engineering", "presentation"]), "path": string, "overwrite": boolean],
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
        case "show", "model":
            guard doc.explodedEditorID == nil, !doc.showsStudio,
                  action == "model" || (manifest.explodedView != nil && doc.canToggleExplodedView) else {
                throw MCPFailure("Finish editing, leave Studio and save a layout before showing the explosion.")
            }
            doc.showExplodedView(action == "show")
        default: throw MCPFailure("Unknown exploded view action.")
        }

        let current = doc.part.package.manifest
        var result: Object = ["revision": current.revision, "groups": explodedGroups(current.explodedView),
                              "shown": doc.isShowingExplodedView, "editing": doc.explodedEditorID != nil]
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

    func exportExplodedPDF(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        let part = doc.part
        let revision: UInt64 = try args.required("revision")
        guard part.package.manifest.revision == revision, let modelWindow = window.window,
              doc.canShowExplodedDrawing, doc.explodedEditorID == nil, !doc.saving, !doc.isExporting else {
            throw MCPFailure("Finish the current edit and use the current revision with a saved exploded layout.")
        }
        let style: String = try args.required("style")
        let url = try args.path(extensions: ["pdf"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        let title = doc.url?.deletingPathExtension().lastPathComponent ?? "Untitled Assembly"
        let ticket = ShopDrawingExportTicket()
        let changes = doc.$part.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
        let rename = doc.$url.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
        let close = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: modelWindow)
            .sink { _ in ticket.stop(.closed) }
        defer { changes.cancel(); rename.cancel(); close.cancel() }
        let geometry = doc.geometry
        try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
            let drawing = try await ExplodedAssemblyDrawing.prepare(for: part, geometry: geometry, title: title)
            try ticket.validate()
            guard drawing.issues.isEmpty else { throw MCPFailure(drawing.issues.joined(separator: "\n")) }
            let shading = style == "presentation" ? try await drawing.makePresentation(in: part) : nil
            let pdf = try await ShopDrawingPDF.renderPreview { try drawing.render(presentation: shading) }
            try ticket.validate()
            guard pdf.issues.isEmpty else { throw MCPFailure(pdf.issues.joined(separator: "\n")) }
            guard PDFDocument(data: pdf.data)?.pageCount == 1 else { throw MCPFailure("The exported assembly sheet could not be opened.") }
            try pdf.data.write(to: staged)
        }
        return ["revision": revision, "style": style, "path": url.path]
    }
}
