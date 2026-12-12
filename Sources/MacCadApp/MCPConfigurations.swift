import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let configurationTools: [Tool] = {
        let formula = modelingObject(["text": string, "lengthUnit": choice(LengthUnit.allCases.map(\.rawValue))],
                                     requiring: ["text", "lengthUnit"])
        let change = modelingObject(["parameterID": string, "formula": formula], requiring: ["parameterID", "formula"])
        let selection: Object = ["revision": integer, "configurationID": string]
        return [
            tool("list_configurations", "List saved product configurations with current parameter names, stable IDs and formulas.",
                 readOnly: true),
            tool("compare_configurations", "Rebuild one to eight distinct configurations in order without editing. Inspect each row for a diagnostic or assembled body dimensions and volumes.",
                 ["revision": integer, "configurationIDs": strings], requiring: ["revision", "configurationIDs"], readOnly: true),
            tool("capture_configuration", "Preview saving all unlocked parameter formulas. Supply configurationID to recapture in place. Apply or cancel the plan.",
                 ["revision": integer, "name": string, "configurationID": string], requiring: ["revision", "name"]),
            tool("edit_configuration", "Preview renaming or changing saved formulas by parameterID. Omitted overrides are preserved. Compare to check the resulting solids. Apply or cancel the plan.",
                 ["revision": integer, "configurationID": string, "name": string, "overrides": ["type": "array", "items": change]],
                 requiring: ["revision", "configurationID"]),
            tool("remove_configuration", "Preview deleting a saved configuration without changing active parameter values. Apply or cancel the plan.",
                 selection, requiring: ["revision", "configurationID"]),
            tool("preview_configuration", "Rebuild a saved configuration and stage the verified geometry. Review plan_status, then apply_plan or cancel_plan.",
                 selection, requiring: ["revision", "configurationID"])
        ]
    }()

    private func configurationSummary(_ configuration: ModelConfiguration, in manifest: PartManifest) -> Object {
        let overrides = configuration.overrides.map { entry -> Object in
            let name = manifest.parameterName(for: entry.parameterID)
            var item: Object = ["parameterID": entry.parameterID.description, "parameterName": name ?? entry.parameterName]
            var formula = entry.formula
            do { formula = try entry.resolvedFormula(in: manifest) }
            catch { item["diagnostic"] = error.localizedDescription }
            if let name { item["locked"] = manifest.isParameterLocked(name) }
            else { item["diagnostic"] = "This parameter was deleted. Recapture the configuration." }
            item["formula"] = ["text": formula.text, "lengthUnit": formula.lengthUnit.rawValue]
            return item
        }
        return ["id": configuration.id.description, "name": configuration.name, "overrides": overrides]
    }

    func configurationList(in manifest: PartManifest) -> Object {
        ["revision": manifest.revision, "configurations": manifest.configurations.map { configurationSummary($0, in: manifest) }]
    }

    func comparisonSummary(_ comparison: ConfigurationComparison, revision: UInt64) -> Object {
        let rows = comparison.rows.map { row -> Object in
            var result: Object = ["id": row.id.description, "name": row.name]
            if let diagnostic = row.error {
                result["diagnostic"] = diagnostic
            } else {
                result["bodies"] = row.bodies.map { body -> Object in
                    ["id": body.id.description, "name": body.name, "solidCount": body.solidCount, "volumeMM3": body.volume,
                     "minimumMM": vector(body.minimum), "maximumMM": vector(body.maximum), "sizeMM": vector(body.size)]
                }
            }
            return result
        }
        return ["revision": revision, "rows": rows]
    }

    private struct FormulaChange: Decodable {
        let parameterID: CADID
        let formula: ParameterFormula
    }

    func configurationStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory) async throws -> Object {
        var package = history.current.package
        let id: CADID
        let candidate: PartHistory.Candidate
        if command == .previewConfiguration {
            id = try args.required("configurationID")
            let comparison = try await history.compareConfigurations([id])
            if let issue = comparison.rows.first?.error { throw MCPFailure(issue) }
            candidate = try history.prepareConfigurationApply(comparison, configurationID: id)
        } else {
            switch command {
            case .captureConfiguration:
                id = try package.manifest.captureConfiguration(name: args.required("name"), replacing: args.optional("configurationID")).id
            case .editConfiguration:
                id = try args.required("configurationID")
                guard let saved = package.manifest.configurations.first(where: { $0.id == id }) else {
                    throw MCPFailure("Choose a saved configuration from maccad_list_configurations.")
                }
                let changes: [FormulaChange] = try args.optional("overrides") ?? []
                var edits: [CADID: ParameterFormula] = [:]
                for change in changes {
                    guard edits.updateValue(change.formula, forKey: change.parameterID) == nil else {
                        throw MCPFailure("Supply each parameterID only once.")
                    }
                }
                try package.manifest.editConfiguration(id, name: args.optional("name") ?? saved.name, overriding: edits)
            case .removeConfiguration:
                id = try args.required("configurationID")
                try package.manifest.removeConfiguration(id)
            default: throw MCPFailure("Unknown configuration edit.")
            }
            guard package.manifest != history.current.package.manifest else { throw MCPFailure("Change a configuration setting first.") }
            candidate = try await history.prepareParameterEdit(package)
        }
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        let manifest = history.current.package.manifest
        guard let saved = manifest.configurations.first(where: { $0.id == id }) else { return ["id": id.description] }
        return configurationSummary(saved, in: manifest)
    }
}
