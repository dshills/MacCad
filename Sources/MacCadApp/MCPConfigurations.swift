import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let configurationTools: [Tool] = {
        let formula = modelingObject(["text": string, "lengthUnit": choice(LengthUnit.allCases.map(\.rawValue))],
                                     requiring: ["text", "lengthUnit"])
        let change = modelingObject(["parameterID": string, "formula": formula], requiring: ["parameterID", "formula"])
        let rule = modelingObject(["left": string, "right": string,
            "relation": choice(ConfigurationRule.Relation.allCases.map(\.rawValue))], requiring: ["left", "relation", "right"])
        let selection: Object = ["revision": integer, "configurationID": string]
        return [
            tool("list_configurations", "List saved product configurations with current parameter names, stable IDs and formulas.",
                 readOnly: true),
            tool("set_configuration_rules", "Preview replacing the compatibility rules for all saved configurations. Use two parameter IDs with lessThan or atMost for like units, or requires or excludes for Number flags (0 off, 1 on). Pass [] to remove all rules. Inspect diagnostics before applying or canceling the plan.",
                 ["revision": integer, "rules": ["type": "array", "items": rule, "maxItems": PartManifest.maximumConfigurationRules] as Object],
                 requiring: ["revision", "rules"]),
            tool("compare_configurations", "Rebuild one to eight distinct configurations in order without editing. Inspect each row for a diagnostic or assembled body dimensions and volumes.",
                 ["revision": integer, "configurationIDs": strings], requiring: ["revision", "configurationIDs"], readOnly: true),
            tool("export_configuration_stl_archive", "Rebuild one to eight configurations in order. Write verified STLs for all active bodies and a manifest to an absolute .zip path without applying the variants.",
                 ["revision": integer, "configurationIDs": strings, "path": string, "overwrite": boolean],
                 requiring: ["revision", "configurationIDs", "path"]),
            tool("export_configuration_fabrication_package", "Export one rebuilt variant as an editable project, STEP, STL, SVG drawing, CSV and manifest at an absolute .zip path. For multiple bodies select drawingBodyID from compare_configurations.",
                 ["revision": integer, "configurationID": string, "drawingBodyID": string, "path": string, "overwrite": boolean],
                 requiring: ["revision", "configurationID", "path"]),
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
        let rules = manifest.configurationRules.map { rule in
            ["left": rule.left.description, "relation": rule.relation.rawValue, "right": rule.right.description]
        }
        return ["revision": manifest.revision, "rules": rules,
                "configurations": manifest.configurations.map { configurationSummary($0, in: manifest) }]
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

    func exportConfigurations(_ args: Arguments, in window: DocumentWindow, fabrication: Bool) async throws -> Object {
        let doc = window.sceneDocument
        let revision: UInt64 = try args.required("revision")
        let ids: [CADID] = try fabrication ? [args.required("configurationID")] : args.required("configurationIDs")
        let drawing: CADID? = try args.optional("drawingBodyID")
        let url = try args.path(extensions: ["zip"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        var result: Object = ["path": url.path, "revision": revision, "configurationIDs": ids.map(\.description)]
        try await withModelExportTicket(in: window) { ticket in
            let comparison = try await doc.inspectProductConfigurations(ids)
            let body: CADID?
            if fabrication {
                guard let row = comparison.rows.first else { throw MCPFailure("Choose one configuration.") }
                if let issue = row.error { throw MCPFailure(issue) }
                guard let selected = drawing ?? (row.bodies.count == 1 ? row.bodies.first?.id : nil) else {
                    throw MCPFailure("Use compare_configurations and specify drawingBodyID for a multi-body configuration.")
                }
                body = selected
                result["drawingBodyID"] = selected.description
            } else {
                body = nil
            }
            try await doc.exportComparedConfigurations(comparison, to: url, replacingExisting: overwrite, drawingBodyID: body,
                                                       validate: { try ticket.validate() })
            result["stlCount"] = comparison.rows.reduce(0) { $0 + $1.bodies.count }
        }
        return result
    }

    private struct FormulaChange: Decodable {
        let parameterID: CADID
        let formula: ParameterFormula
    }

    func configurationStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory) async throws -> Object {
        var package = history.current.package
        let id: CADID?
        let candidate: PartHistory.Candidate
        if command == .previewConfiguration {
            let selected: CADID = try args.required("configurationID")
            id = selected
            let comparison = try await history.compareConfigurations([selected])
            if let issue = comparison.rows.first?.error { throw MCPFailure(issue) }
            candidate = try history.prepareConfigurationApply(comparison, configurationID: selected)
        } else {
            switch command {
            case .setConfigurationRules:
                id = nil
                try package.manifest.setConfigurationRules(args.required("rules"))
            case .captureConfiguration:
                id = try package.manifest.captureConfiguration(name: args.required("name"), replacing: args.optional("configurationID")).id
            case .editConfiguration:
                let selected: CADID = try args.required("configurationID")
                id = selected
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
                try package.manifest.editConfiguration(selected, name: args.optional("name") ?? saved.name, overriding: edits)
            case .removeConfiguration:
                let selected: CADID = try args.required("configurationID")
                id = selected
                try package.manifest.removeConfiguration(selected)
            default: throw MCPFailure("Unknown configuration edit.")
            }
            guard package.manifest != history.current.package.manifest else { throw MCPFailure("Change a configuration setting first.") }
            candidate = try await history.prepareParameterEdit(package)
        }
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        let manifest = history.current.package.manifest
        guard let id else {
            var result = configurationList(in: manifest)
            result["incompatible"] = manifest.configurations.compactMap { variant -> Object? in
                var candidate = manifest
                do { try candidate.applyConfiguration(variant.id); return nil }
                catch { return ["id": variant.id.description, "name": variant.name, "diagnostic": error.localizedDescription] }
            }
            return result
        }
        guard let saved = manifest.configurations.first(where: { $0.id == id }) else { return ["id": id.description] }
        return configurationSummary(saved, in: manifest)
    }
}
