import MacCadSketch
import Foundation
import MacCadCore
import MacCadPersistence

extension MacCadMCP {
    static var procurementSchema: Object {
        modelingObject(["code": string, "source": choice(PartProcurement.Source.self),
                        "description": string, "material": string, "finish": string, "manufacturer": string,
                        "partNumber": string, "supplierURL": string, "unitPrice": range(0...1_000_000_000),
                        "lengthAxis": choice(PartProcurement.Axis.self), "group": string], requiring: ["code","source"])
    }

    static let procurementTools = [
        tool("procurement", "Review purchases, made parts and cut stock for the current model, including hidden occurrences. Set procurement with set_body. A shared group denotes one purchased unit. Cut dimensions in mm are the body bounds along the specified model axes before assembly motion. Use complete, unassignedQuantity and unpricedPurchases before treating the priced USD subtotal as a budget.", readOnly: true),
        tool("set_procurement", "Replace the sourcing details on an entire current procurement row in one undoable step. Pass its first member ID. An omitted group preserves separate purchased assemblies. Use clear true to remove the decision.",
             ["revision": integer, "firstMember": string, "procurement": procurementSchema, "clear": boolean],
             requiring: ["revision", "firstMember"]),
        tool("export_procurement_csv", "Export a revision-checked purchasing or cut list with drawing item numbers, quantity, material, supplier and optional cost. Choose a scope or export all rows. Cut lengths exclude kerf and allowances.",
             ["revision": integer, "path": string, "scope": choice(ProcurementCSV.Scope.self), "overwrite": boolean],
             requiring: ["revision", "path"])
    ]

    func procurementSummary(in doc: SceneDocument) throws -> Object {
        guard doc.canShowPartsList else { throw MCPFailure("Close the active edit and choose a document with solids.") }
        return try doc.purchaseReport { list in
            ["revision": list.revision, "complete": list.complete, "currency": "USD",
                "pricedSubtotalUSD": list.pricedSubtotalUSD, "unpricedPurchases": list.unpricedPurchases,
                "unassignedQuantity": list.unassignedQuantity, "incompleteReasons": list.incompleteReasons,
                "rows": try MCPServer.EncodedMember(list.rows)]
        }
    }

    func updateProcurement(_ args: Arguments, in doc: SceneDocument) throws -> Object {
        try requireRevision(args, in: doc)
        let member: CADID = try args.required("firstMember")
        let info: PartProcurement? = try args.optional("procurement")
        let clear: Bool = try args.optional("clear") ?? false
        guard doc.canShowPartsList, clear == (info == nil), info?.group == nil,
              let row = doc.purchaseOrder.rows.first(where: { $0.id == member }) else {
            throw MCPFailure("Choose a current row and either supply procurement without a group or set clear.")
        }
        guard doc.setProcurement(info, for: Set(row.memberIDs)) else {
            throw MCPFailure("Check the purchase details. No change was committed.")
        }
        return try procurementSummary(in: doc)
    }

    func exportProcurementCSV(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        guard doc.canShowPartsList else { throw MCPFailure("Finish editing before exporting a purchasing list.") }
        let scope: ProcurementCSV.Scope = try args.optional("scope") ?? .all
        let url = try args.path(extensions: ["csv"]), overwrite = try args.overwrite()
        let list = doc.purchaseOrder
        try await withModelExportTicket(in: window) { ticket in
            try await ProcurementCSV.write(list, scope: scope, to: url, replacingExisting: overwrite,
                                          beforeReplacement: { try ticket.validate() })
        }
        return ["path":url.path, "revision":list.revision, "scope":scope.rawValue,
                "rowCount":list.rows.filter(scope.includes).count]
    }
}
