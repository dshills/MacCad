import Foundation
import MacCadCore

public enum ProcurementCSV {
    public enum Scope: String, CaseIterable, Codable, Sendable {
        case all, buy, cut, make, unassigned

        public func includes(_ row: ProcurementList.Row) -> Bool {
            self == .all || rawValue == (row.part?.source.rawValue ?? "unassigned")
        }
    }

    public static func data(for list: ProcurementList, scope: Scope = .all) throws -> Data {
        guard list.complete else { throw PartsListCSV.Failure.incomplete }
        let rows = list.rows.filter(scope.includes)
        guard !rows.isEmpty else { throw PartsListCSV.Failure.empty }
        var csv = Data("source,code,part,quantity,length_mm,width_mm,thickness_mm,total_length_mm,material,finish,manufacturer,part_number,supplier_url,unit_price_usd,subtotal_usd,total_mass_kg,drawing_items,body_ids\r\n".utf8)
        func text(_ s: String?) -> String { CSVField.quote(CSVField.spreadsheetText(s ?? "")) }
        func number(_ n: Double?) -> String { n.map { String($0) } ?? "" }
        for row in rows {
            try Task.checkCancellation()
            let p = row.part
            let fields: [String] = [
                p?.source.rawValue ?? "unassigned", text(p?.code), text(row.name), String(row.quantity),
                number(row.lengthMM), number(row.widthMM), number(row.thicknessMM),
                number(row.lengthMM.map { $0 * Double(row.quantity) }),
                text(p?.material), text(p?.finish), text(p?.manufacturer), text(p?.partNumber), text(p?.supplierURL),
                number(p?.unitPrice), number(row.subtotalUSD), number(row.massKg),
                text(row.items.map(String.init).joined(separator: " ")),
                text(row.memberIDs.map(\.description).joined(separator: " "))
            ]
            csv.append(contentsOf: (fields.joined(separator: ",") + "\r\n").utf8)
            guard csv.count <= PartsListCSV.maximumBytes else { throw PartsListCSV.Failure.exceedsLimit }
        }
        return csv
    }

    public static func write(_ list: ProcurementList, scope: Scope, to url: URL, replacingExisting: Bool,
                             beforeReplacement: (@Sendable () throws -> Void)? = nil) async throws {
        let bytes = try data(for: list, scope: scope)
        try await STEPDestination.write(to: url, replacingExisting: replacingExisting,
                                         beforeReplacement: beforeReplacement) { destination in
            try Task.checkCancellation()
            try bytes.write(to: destination)
        }
    }
}
