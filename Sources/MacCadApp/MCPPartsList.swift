import AppKit
import Combine
import MacCadCore
import MacCadPersistence

extension MacCadMCP {
    static let partsListTools = [
        tool("parts_list", "Inspect the committed Parts List grouped by design version. Nested assemblies separate rows by owner, with assemblyItem, assemblyPath and componentID. Numeric item matches exploded drawing balloons. Hidden bodies count toward quantities, volumes and saved-density mass. Rows with mixed densities retain one design and omit a shared unit mass. Check missingDensityCount and totalMassKg separately from geometry completeness. Use memberIDs to inspect or set individual densities.", readOnly: true),
        tool("export_parts_list_csv", "Write the complete Parts List at revision to an absolute local .csv path. Saved densities add density, unit mass, total mass and missing count columns. Unavailable values are blank. Set overwrite only to replace an existing file.",
             ["revision": integer, "path": string, "overwrite": boolean], requiring: ["revision", "path"])
    ]

    func partsList(in doc: SceneDocument) throws -> PartsList {
        guard doc.canShowPartsList else { throw MCPFailure("Finish editing and create or import a part before inspecting its parts list.") }
        return PartsList.build(from: doc.part)
    }

    private func partsListTotals(_ list: PartsList) -> Object {
        ["revision": list.revision, "totalQuantity": list.totalQuantity, "hasDensities": list.hasDensities,
         "missingDensityCount": list.missingDensityCount, "totalMassKg": list.totalMassKg.map { $0 as Any } ?? NSNull()]
    }

    func partsListSummary(_ list: PartsList) -> Object {
        func nullable(_ v: Double?) -> Any { v.map { $0 as Any } ?? NSNull() }
        return partsListTotals(list).merging([
            "complete": list.isComplete, "incompleteReasons": list.incompleteReasons,
            "hiddenQuantity": list.hiddenQuantity, "totalVolumeMM3": list.totalVolumeMM3,
            "rows": list.rows.map { r -> Object in
                var row: Object = ["item": r.item, "part": r.name, "quantity": r.quantity, "hiddenQuantity": r.hiddenQuantity,
                 "unitVolumeMM3": r.unitVolumeMM3, "solidCountPerUnit": r.solidCount, "densityKgM3": nullable(r.densityKgM3),
                 "unitMassKg": nullable(r.unitMassKg), "totalMassKg": nullable(r.totalMassKg), "missingDensityCount": r.missingDensityCount,
                 "hasMixedDensities": r.hasMixedDensities, "sourceBodyID": r.design.bodyId.description,
                 "sourceFeatureID": r.design.featureId.description, "memberIDs": r.memberIDs.map(\.description)]
                row["procurementCode"] = r.procurementCode
                if let item = r.assemblyItem {
                    row["assemblyItem"] = item
                    row["assemblyPath"] = r.assemblyPath
                    row["componentID"] = r.componentID?.description ?? "root"
                }
                return row
            }
        ]) { _, v in v }
    }

    func exportPartsListCSV(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let list = try partsList(in: window.sceneDocument), url = try args.path(extensions: ["csv"]), overwrite = try args.overwrite()
        try await withModelExportTicket(in: window) { ticket in
            try await PartsListCSV.write(list, to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() })
        }
        return partsListTotals(list).merging(["path": url.path, "rowCount": list.rows.count]) { _, v in v }
    }

    func withModelExportTicket(in window: DocumentWindow, write: (ShopDrawingExportTicket) async throws -> Void) async throws {
        let doc = window.sceneDocument
        guard let modelWindow = window.window, !doc.isExporting else { throw MCPFailure("Finish the current export and use an open document.") }
        let ticket = ShopDrawingExportTicket()
        let tokens = [doc.$part.dropFirst().sink { _ in ticket.stop(.drawingChanged) },
                      doc.$url.dropFirst().sink { _ in ticket.stop(.drawingChanged) },
                      NotificationCenter.default.publisher(for: NSWindow.willCloseNotification, object: modelWindow).sink { _ in ticket.stop(.closed) }]
        defer { tokens.forEach { $0.cancel() } }
        do { try await write(ticket) }
        catch is ShopDrawingExportTicket.Interruption { throw MCPFailure("The document changed or closed. Refresh the model before exporting again.") }
    }
}
