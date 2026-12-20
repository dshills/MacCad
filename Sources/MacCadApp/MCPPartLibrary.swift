import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static let libraryTools: [Tool] = [
        .init("maccad_list_library_parts", "List verified local Part Library copies, optionally filtering names. Includes recovery diagnostics.", ["search": string], readOnly: true),
        tool("save_library_part", "Save an independent copy in the local Part Library. Choose one scope: a complete componentID, active bodies, or featureIDs of solid operations to replay up to, including their dependencies and named parameters. Feature groups exclude assembly constraints and downstream edits. Leaves the document unchanged.", ["revision": integer, "name": string, "componentID": string, "bodies": strings, "featureIDs": strings], requiring: ["revision", "name"]),
        tool("insert_library_part", "Preview an editable library copy at originMM (world XYZ, default zero). A component keeps its rotation. A body group uses its first authored body as anchor. Apply or cancel the plan.", ["revision": integer, "partID": string, "originMM": xyz], requiring: ["revision", "partID"]),
        .init("maccad_rename_library_part", "Rename a saved library copy. Inserted copies retain their names.", ["partID": string, "name": string], requiring: ["partID", "name"]),
        .init("maccad_remove_library_part", "Permanently remove one library copy by ID and its exact current name. Document Undo cannot restore it.", ["partID": string, "confirmName": string], requiring: ["partID", "confirmName"]),
        .init("maccad_remove_damaged_library_part", "Permanently remove one damaged copy using its ID and exact label from the last library listing.", ["damagedID": string, "confirmLabel": string], requiring: ["damagedID", "confirmLabel"]),
        .init("maccad_reset_library", "Recovery only. Permanently deletes ALL library copies, including readable ones. Requires the latest recoveryID and explicit confirmation.", ["recoveryID": string, "confirmDeleteAll": boolean], requiring: ["recoveryID", "confirmDeleteAll"]),
        .init("maccad_export_library_part", "Write an editable .maccad package to a new absolute local path.", ["partID": string, "path": string], requiring: ["partID", "path"]),
        .init("maccad_export_library_pack", "Back up the local library to a new absolute .maccadlib path.", ["path": string], requiring: ["path"]),
        .init("maccad_preview_library_import", "Verify a .maccadlib pack and review names and duplicates. Replaces the last successful import preview.", ["path": string], requiring: ["path"]),
        .init("maccad_apply_library_import", "Import the reviewed pack as new saved copies, including duplicate names. Leaves existing copies unchanged.", ["importID": string], requiring: ["importID"]),
        .init("maccad_cancel_library_import", "Discard the reviewed library pack without importing any copies.", ["importID": string], requiring: ["importID"])
    ]

    private func librarySummary(_ entry: ComponentLibraryStore.Entry) -> Object {
        ["id": entry.id.uuidString.lowercased(), "name": entry.name, "scope": entry.componentID == nil ? "bodies" : "component",
         "featureCount": entry.package.manifest.features.count, "hasThumbnail": entry.thumbnail != nil, "capturedAt": entry.capturedAt.ISO8601Format()]
    }

    func libraryCall(_ name: String, args: Arguments) async throws -> Object {
        let store = application.componentLibrary
        switch name {
        case "maccad_list_library_parts":
            let search: String = try args.optional("search") ?? "", catalog = try await store.catalog()
            let matches = catalog.entries.filter { search.isEmpty || $0.name.localizedCaseInsensitiveContains(search) }
            application.mcpLibraryRecovery = catalog.resetToken.map { (UUID(), $0, catalog.damagedRows) }
            return Self.compact([
                "parts": matches.map(librarySummary), "totalCount": catalog.entries.count, "isPartial": catalog.isPartial,
                "temporary": Application.temporaryLibraryRoot != nil,
                "damaged": catalog.damagedRows.map { ["id": $0.id.uuidString.lowercased(), "label": $0.label, "diagnostic": $0.diagnostic] },
                "recoveryID": application.mcpLibraryRecovery?.id.uuidString.lowercased(), "diagnostic": catalog.diagnostic
            ])
        case "maccad_rename_library_part":
            let id: UUID = try args.required("partID"); try await store.rename(id: id, name: args.required("name"))
            return ["id": id.uuidString.lowercased()]
        case "maccad_remove_library_part":
            let id: UUID = try args.required("partID"); try await store.remove(id: id, confirmingName: args.required("confirmName"))
            return ["removed": id.uuidString.lowercased()]
        case "maccad_remove_damaged_library_part":
            let id: UUID = try args.required("damagedID"), label: String = try args.required("confirmLabel")
            guard let row = application.mcpLibraryRecovery?.rows.first(where: { $0.id == id && $0.label == label }) else {
                throw MCPFailure("List the library again and confirm the damaged copy's current label.")
            }
            try await store.removeDamaged(row); application.mcpLibraryRecovery = nil; return ["removed": id.uuidString.lowercased()]
        case "maccad_reset_library":
            let id: UUID = try args.required("recoveryID")
            guard try (args.required("confirmDeleteAll") as Bool), let recovery = application.mcpLibraryRecovery, recovery.id == id else {
                throw MCPFailure("Reset requires the latest recovery ID and confirmation to delete every saved copy.")
            }
            try await store.reset(recovery.reset); application.mcpLibraryRecovery = nil; return ["reset": true]
        case "maccad_export_library_part":
            let url = try args.path(extensions: ["maccad"]); try await store.exportPart(id: args.required("partID"), to: url, replacingExisting: false); return ["path": url.path]
        case "maccad_export_library_pack":
            let url = try args.path(extensions: ["maccadlib"]); try await store.exportPack(to: url, replacingExisting: false); return ["path": url.path]
        case "maccad_preview_library_import":
            let preview = try await store.previewImport(from: args.path(extensions: ["maccadlib"])), id = UUID()
            application.mcpLibraryImport = (id, preview)
            return ["importID": id.uuidString.lowercased(), "names": preview.names, "duplicateNames": preview.duplicateNames]
        case "maccad_apply_library_import", "maccad_cancel_library_import":
            let id: UUID = try args.required("importID")
            guard let review = application.mcpLibraryImport, review.id == id else { throw MCPFailure("Preview the library pack again before applying or canceling it.") }
            application.mcpLibraryImport = nil
            return name == "maccad_cancel_library_import" ? ["canceled": true] : ["parts": try await store.applyImport(review.preview).map(librarySummary)]
        default: throw MCPFailure("Unknown Part Library command.")
        }
    }

    func saveLibraryPart(_ args: Arguments, from document: SceneDocument) async throws -> Object {
        let name: String = try args.required("name"), bodies: [CADID]? = try args.optional("bodies")
        let capture: PartLibraryWindow.Capture
        if let ids: [CADID] = try args.optional("featureIDs") {
            guard bodies == nil, !args.has("componentID"), !ids.isEmpty, Set(ids).count == ids.count else {
                throw MCPFailure("Supply distinct solid feature IDs without bodies or componentID.")
            }
            capture = try await document.captureLibraryFeatureGroup(featureIDs: Set(ids))
        } else if let bodies, !args.has("componentID"), !bodies.isEmpty, Set(bodies).count == bodies.count {
            capture = try await document.captureLibraryPart(bodyIDs: Set(bodies))
        } else if bodies == nil, args.has("componentID") {
            let m = document.part.package.manifest
            let owner = try componentOwner(args, in: document.part) ?? m.components.first?.id ?? m.documentId
            capture = try await document.captureLibraryComponent(owner, requireActive: false)
        } else { throw MCPFailure("Choose one componentID, distinct bodies or distinct featureIDs.") }
        var result = librarySummary(try await application.componentLibrary.add(name: name, package: capture.package,
                                                                               thumbnail: capture.thumbnail, componentID: capture.componentID))
        if args.has("featureIDs") {
            result["features"] = capture.package.manifest.features.map(\.name)
            result["parameters"] = (capture.package.manifest.parameters ?? []).map(\.name)
        }
        return result
    }

    func insertLibraryPart(_ args: Arguments, history: PartHistory, componentID: CADID?) async throws -> Object {
        let id: UUID = try args.required("partID"), origin: SIMD3<Double> = try args.optional("originMM") ?? .zero
        guard let entry = try await application.componentLibrary.catalog().entries.first(where: { $0.id == id }) else {
            throw MCPFailure("Choose a saved part from maccad_list_library_parts.")
        }
        let before = history.current, source = try await history.prepareOpen(entry.package)
        let candidate = try await history.prepareNativeInsertion(source, selection: entry.componentID.map(NativePartInsertion.Selection.component) ?? .all,
                                                                 libraryOrigin: origin, componentID: componentID)
        try Task.checkCancellation(); try history.acceptModelingPlanStep(candidate)
        return insertionSummary(before: before, result: history.current, includeComponents: true).merging(["partID": id.uuidString.lowercased()]) { _, v in v }
    }
}
