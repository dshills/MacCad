import AppKit
import Combine
import MacCadCore
import MacCadPersistence

extension MacCadMCP {
    static let partsListTools = [
        tool("parts_list", "Inspect the committed Parts List grouped by design version. Hidden bodies count toward quantities, volumes and saved-density mass. Rows with mixed densities retain one design and omit a shared unit mass. Check missingDensityCount and totalMassKg separately from geometry completeness. Use memberIDs to inspect or set individual densities.",
             readOnly: true),
        tool("export_parts_list_csv", "Write the complete Parts List at revision to an absolute local .csv path. Saved densities add density, unit mass, total mass and missing count columns. Unavailable values are blank. Set overwrite only to replace an existing file.",
             ["revision": integer, "path": string, "overwrite": boolean], requiring: ["revision", "path"])
    ]

    func partsList(in doc: SceneDocument) throws -> PartsList {
        guard doc.canShowPartsList else {
            throw MCPFailure("Finish editing and create or import a part before inspecting its parts list.")
        }
        return PartsList.build(from: doc.part)
    }

    private func partsListTotals(_ list: PartsList) -> Object {
        ["revision": list.revision, "totalQuantity": list.totalQuantity, "hasDensities": list.hasDensities,
         "missingDensityCount": list.missingDensityCount, "totalMassKg": list.totalMassKg.map { $0 as Any } ?? NSNull()]
    }

    func partsListSummary(_ list: PartsList) -> Object {
        var report = partsListTotals(list)
        report["complete"] = list.isComplete
        report["incompleteReasons"] = list.incompleteReasons
        report["hiddenQuantity"] = list.hiddenQuantity
        report["totalVolumeMM3"] = list.totalVolumeMM3
        report["rows"] = list.rows.enumerated().map { index, row -> Object in
            ["item": index + 1, "part": row.name, "quantity": row.quantity, "hiddenQuantity": row.hiddenQuantity,
             "unitVolumeMM3": row.unitVolumeMM3, "solidCountPerUnit": row.solidCount,
             "densityKgM3": row.densityKgM3.map { $0 as Any } ?? NSNull(),
             "unitMassKg": row.unitMassKg.map { $0 as Any } ?? NSNull(),
             "totalMassKg": row.totalMassKg.map { $0 as Any } ?? NSNull(),
             "missingDensityCount": row.missingDensityCount, "hasMixedDensities": row.hasMixedDensities,
             "sourceBodyID": row.design.bodyId.description, "sourceFeatureID": row.design.featureId.description,
             "memberIDs": row.memberIDs.map(\.description)]
        }
        return report
    }

    func exportPartsListCSV(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let list = try partsList(in: window.sceneDocument)
        let url = try args.path(extensions: ["csv"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        try await withModelExportTicket(in: window) { ticket in
            try await PartsListCSV.write(list, to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() })
        }
        var receipt = partsListTotals(list)
        receipt["path"] = url.path
        receipt["rowCount"] = list.rows.count
        return receipt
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
