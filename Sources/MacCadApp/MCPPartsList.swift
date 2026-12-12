import AppKit
import Combine
import MacCadCore
import MacCadPersistence

extension MacCadMCP {
    static let partsListTools = [
        tool("parts_list", "Inspect the committed Parts List, grouped by verified design version. Includes hidden quantities, member IDs, native volumes and incomplete reasons.", readOnly: true),
        tool("export_parts_list_csv", "Write the complete Parts List at revision to an absolute local .csv path. Set overwrite only to replace an existing file.",
             ["revision": integer, "path": string, "overwrite": boolean], requiring: ["revision", "path"])
    ]

    func partsList(in doc: SceneDocument) throws -> PartsList {
        guard doc.canShowPartsList else {
            throw MCPFailure("Finish editing and create or import a part before inspecting its parts list.")
        }
        return PartsList.build(from: doc.part)
    }

    func partsListSummary(_ list: PartsList) -> Object {
        let rows = list.rows.enumerated().map { index, row -> Object in
            ["item": index + 1, "part": row.name, "quantity": row.quantity, "hiddenQuantity": row.hiddenQuantity,
             "unitVolumeMM3": row.unitVolumeMM3, "solidCountPerUnit": row.solidCount,
             "sourceBodyID": row.design.bodyId.description, "sourceFeatureID": row.design.featureId.description,
             "memberIDs": row.memberIDs.map(\.description)]
        }
        return ["revision": list.revision, "complete": list.isComplete, "incompleteReasons": list.incompleteReasons,
                "totalQuantity": list.totalQuantity, "hiddenQuantity": list.hiddenQuantity,
                "totalVolumeMM3": list.totalVolumeMM3, "rows": rows]
    }

    func exportPartsListCSV(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let list = try partsList(in: window.sceneDocument)
        let url = try args.path(extensions: ["csv"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        try await withModelExportTicket(in: window) { ticket in
            try await PartsListCSV.write(list, to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() })
        }
        return ["revision": list.revision, "path": url.path, "rowCount": list.rows.count, "totalQuantity": list.totalQuantity]
    }

    func withModelExportTicket(in window: DocumentWindow, write: (ShopDrawingExportTicket) async throws -> Void) async throws {
        let doc = window.sceneDocument
        guard let modelWindow = window.window, !doc.isExporting else {
            throw MCPFailure("Finish the current export and use an open document.")
        }
        let ticket = ShopDrawingExportTicket()
        let changes = doc.$part.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
        let rename = doc.$url.dropFirst().sink { _ in ticket.stop(.drawingChanged) }
        let close = NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: modelWindow)
            .sink { _ in ticket.stop(.closed) }
        defer { changes.cancel(); rename.cancel(); close.cancel() }
        do {
            try await write(ticket)
        } catch is ShopDrawingExportTicket.Interruption {
            throw MCPFailure("The document changed or closed. Refresh the model before exporting again.")
        }
    }
}
