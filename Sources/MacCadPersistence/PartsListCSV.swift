import Foundation
import MacCadCore

public enum PartsListCSV {
    // Allow a distinct row with IDs and mass data for every supported occurrence.
    public static let maximumBytes = PartsList.maximumOccurrences * 1024

    public enum Failure: LocalizedError, Equatable {
        case incomplete, empty, exceedsLimit

        public var errorDescription: String? {
            switch self {
            case .incomplete: "Repair the model before exporting its parts list."
            case .empty: "Create or import a solid before exporting a parts list."
            case .exceedsLimit: "This parts list exceeds the \(PartsListCSV.maximumBytes / 1024) KiB CSV export limit."
            }
        }
    }

    public static func data(for list: PartsList) throws -> Data {
        guard list.isComplete else { throw Failure.incomplete }
        guard !list.rows.isEmpty else { throw Failure.empty }
        var header = "item,part,quantity,hidden_quantity,unit_volume_mm3,solid_count_per_unit,source_body_id,source_feature_id"
        if list.hasDensities { header += ",density_kg_m3,unit_mass_kg,total_mass_kg,missing_density_count" }
        let nested = list.rows.first?.assemblyItem != nil
        if nested { header += ",assembly_item,assembly_path,component_id" }
        var bytes = Data((header + "\r\n").utf8)
        for row in list.rows {
            try Task.checkCancellation()
            var fields = [String(row.item), CSVField.quote(CSVField.spreadsheetText(row.name)), String(row.quantity),
                          String(row.hiddenQuantity), String(row.unitVolumeMM3), String(row.solidCount),
                          CSVField.quote(row.design.bodyId.description), CSVField.quote(row.design.featureId.description)]
            if list.hasDensities {
                fields += [row.densityKgM3, row.unitMassKg, row.totalMassKg].map { $0.map { String($0) } ?? "" }
                fields.append(String(row.missingDensityCount))
            }
            if let item = row.assemblyItem {
                fields += [CSVField.quote(item), CSVField.quote(CSVField.spreadsheetText(row.assemblyPath.joined(separator: " / "))),
                           CSVField.quote(row.componentID?.description ?? "")]
            }
            let line = fields.joined(separator: ",") + "\r\n"
            guard line.utf8.count <= maximumBytes - bytes.count else { throw Failure.exceedsLimit }
            bytes.append(contentsOf: line.utf8)
        }
        return bytes
    }

    public static func write(_ list: PartsList, to destination: URL, replacingExisting: Bool,
                             beforeReplacement: (@Sendable () throws -> Void)? = nil) async throws {
        let bytes = try data(for: list)
        try await STEPDestination.write(to: destination, replacingExisting: replacingExisting,
                                        beforeReplacement: beforeReplacement) { staged in
            try Task.checkCancellation()
            try bytes.write(to: staged)
        }
    }
}

enum CSVField {
    static func quote(_ text: String) -> String { "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }

    static func spreadsheetText(_ text: String) -> String {
        let first = text.trimmingCharacters(in: .whitespacesAndNewlines).first
        return first.map { "=+-@".contains($0) } == true ? "'" + text : text
    }
}
