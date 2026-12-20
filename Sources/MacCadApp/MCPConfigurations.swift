import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let formulaSchema = modelingObject(["text": string, "lengthUnit": choice(LengthUnit.self)], requiring: ["text", "lengthUnit"])

    static let configurationTools: [Tool] = {
        let change = modelingObject(["parameterID": string, "formula": formulaSchema], requiring: ["parameterID", "formula"])
        let option = modelingObject(["kind": choice(ModelConfiguration.Option.Kind.self), "target": string, "value": string], requiring: ["kind", "target", "value"])
        let cell = modelingObject(["parameter": string, "formula": formulaSchema], requiring: ["parameter", "formula"])
        let family = modelingObject(["parentID": string, "inherited": strings, "partNumber": string,
                                     "properties": ["type":"object","additionalProperties":string] as Object], requiring: [])
        let row = modelingObject(["name": string, "configurationID": string, "values": array(cell, max: 128),
                                  "options": array(option, max: 128), "family": family], requiring: ["name", "values"])
        let rule = modelingObject(["left": string, "right": string, "relation": choice(ConfigurationRule.Relation.self)], requiring: ["left", "relation", "right"])
        let selection: Object = ["revision": integer, "configurationID": string]
        return [
            tool("list_configurations", "List saved product configurations with current parameter names, stable IDs and formulas.", readOnly: true),
            tool("set_configuration_rules", "Preview replacing the compatibility rules for all saved configurations. Use two parameter IDs with lessThan or atMost for like units, or requires or excludes for Number flags (0 off, 1 on). Pass [] to remove all rules. Inspect diagnostics before applying or canceling the plan.",
                 ["revision": integer, "rules": array(rule, max: PartManifest.maximumConfigurationRules)], requiring: ["revision", "rules"]),
            tool("compare_configurations", "Rebuild one to eight distinct configurations in order without editing. Inspect each row for a diagnostic or assembled body dimensions and volumes.",
                 ["revision": integer, "configurationIDs": strings], requiring: ["revision", "configurationIDs"], readOnly: true),
            tool("export_configuration_stl_archive", "Rebuild one to eight configurations in order. Write verified STLs for all active bodies and a manifest to an absolute .zip path without applying the variants.",
                 ["revision": integer, "configurationIDs": strings, "path": string, "overwrite": boolean], requiring: ["revision", "configurationIDs", "path"]),
            tool("export_configuration_fabrication_package", "Export one rebuilt variant as an editable project, STEP, STL, SVG drawing, CSV and manifest at an absolute .zip path. For multiple bodies select drawingBodyID from compare_configurations.",
                 ["revision": integer, "configurationID": string, "drawingBodyID": string, "path": string, "overwrite": boolean], requiring: ["revision", "configurationID", "path"]),
            tool("capture_configuration", "Preview saving all unlocked parameter formulas. Supply configurationID to recapture in place. Apply or cancel the plan.",
                 ["revision": integer, "name": string, "configurationID": string], requiring: ["revision", "name"]),
            tool("edit_configuration", "Preview edits by configurationID and parameterID, or pass rows alone to update a design table atomically. Each row needs name and values (parameter name and formula). Omit configurationID for a new row based on current unlocked formulas. Optional options replace the row choices. Target a feature or component ID with on/off, or a body ID with finish preset or density in kg/m³ as a string. Use if:PARAMETER_ID for numeric 0/1 suppression, jointPosition (primary in mm/degrees), patternCount (unbound count or columns), substitute (replace target branch with a preplaced alternative component ID). Family replaces parentID, inherited parameter IDs, unique partNumber and string properties. A derived row inherits parent choices and properties with local overrides. Pass family {} to detach. Compare saved rows to check the solids.",
                 ["revision": integer, "configurationID": string, "name": string, "overrides": array(change), "rows": array(row, min: 1, max: 16)], requiring: ["revision"]),
            tool("remove_configuration", "Preview deleting a saved configuration without changing active parameter values. Apply or cancel the plan.", selection, requiring: ["revision", "configurationID"]),
            tool("preview_configuration", "Rebuild a saved configuration and stage the verified geometry. Review plan_status, then apply_plan or cancel_plan.", selection, requiring: ["revision", "configurationID"])
        ]
    }()

    private func configurationSummary(_ configuration: ModelConfiguration, in manifest: PartManifest) -> Object {
        var result: Object = ["id": configuration.id.description, "name": configuration.name, "overrides": configuration.overrides.map { entry -> Object in
            let name = manifest.parameterName(for: entry.parameterID)
            var formula = entry.formula, diagnostic: String?
            do { formula = try entry.resolvedFormula(in: manifest) } catch { diagnostic = error.localizedDescription }
            if name == nil { diagnostic = "This parameter was deleted. Recapture the configuration." }
            return Self.compact(["parameterID": entry.parameterID.description, "parameterName": name ?? entry.parameterName,
                                 "locked": name.map { manifest.isParameterLocked($0) }, "diagnostic": diagnostic,
                                 "formula": ["text": formula.text, "lengthUnit": formula.lengthUnit.rawValue] as Object])
        }]
        if let family = configuration.family { result["family"] = try? json(family) }
        if let options = configuration.options {
            result["options"] = options.map { ["kind": $0.kind.rawValue, "target": $0.target.description, "value": $0.value] }
        }
        return result
    }

    func configurationList(in manifest: PartManifest) -> Object {
        ["revision": manifest.revision,
         "rules": manifest.configurationRules.map { ["left": $0.left.description, "relation": $0.relation.rawValue, "right": $0.right.description] },
         "configurations": manifest.configurations.map { configurationSummary($0, in: manifest) }]
    }

    func comparisonSummary(_ comparison: ConfigurationComparison, revision: UInt64) -> Object {
        ["revision": revision, "rows": comparison.rows.map { row in
            Self.compact(["id": row.id.description, "name": row.name, "diagnostic": row.error,
                          "bodies": row.error != nil ? nil : row.bodies.map { b -> Object in
                              ["id": b.id.description, "name": b.name, "solidCount": b.solidCount, "volumeMM3": b.volume,
                               "minimumMM": vector(b.minimum), "maximumMM": vector(b.maximum), "sizeMM": vector(b.size)]
                          }])
        }]
    }

    func exportConfigurations(_ args: Arguments, in window: DocumentWindow, fabrication: Bool) async throws -> Object {
        let doc = window.sceneDocument, revision: UInt64 = try args.required("revision")
        let ids: [CADID] = try fabrication ? [args.required("configurationID")] : args.required("configurationIDs")
        let drawing: CADID? = try args.optional("drawingBodyID"), url = try args.path(extensions: ["zip"]), overwrite = try args.overwrite()
        var result: Object = ["path": url.path, "revision": revision, "configurationIDs": ids.map(\.description)]
        try await withModelExportTicket(in: window) { ticket in
            let comparison = try await doc.inspectProductConfigurations(ids)
            var body: CADID?
            if fabrication {
                guard let row = comparison.rows.first else { throw MCPFailure("Choose one configuration.") }
                if let issue = row.error { throw MCPFailure(issue) }
                guard let selected = drawing ?? (row.bodies.count == 1 ? row.bodies.first?.id : nil) else {
                    throw MCPFailure("Use compare_configurations and specify drawingBodyID for a multi-body configuration.")
                }
                body = selected; result["drawingBodyID"] = selected.description
            }
            try await doc.exportComparedConfigurations(comparison, to: url, replacingExisting: overwrite, drawingBodyID: body, validate: { try ticket.validate() })
            result["stlCount"] = comparison.rows.reduce(0) { $0 + $1.bodies.count }
        }
        return result
    }

    private struct FormulaChange: Decodable { let parameterID: CADID; let formula: ParameterFormula }

    func configurationStep(_ command: MacCadModelingPlan.Command, args: Arguments, history: PartHistory) async throws -> Object {
        var package = history.current.package
        let id: CADID?, candidate: PartHistory.Candidate
        if command == .previewConfiguration {
            let selected: CADID = try args.required("configurationID"); id = selected
            let comparison = try await history.compareConfigurations([selected])
            if let issue = comparison.rows.first?.error { throw MCPFailure(issue) }
            candidate = try history.prepareConfigurationApply(comparison, configurationID: selected)
        } else {
            switch command {
            case .setConfigurationRules: id = nil; try package.manifest.setConfigurationRules(args.required("rules"))
            case .captureConfiguration: id = try package.manifest.captureConfiguration(name: args.required("name"), replacing: args.optional("configurationID")).id
            case .editConfiguration where args.has("rows"):
                guard !args.hasAny(["configurationID", "overrides", "name"]) else {
                    throw MCPFailure("Pass rows alone for a design table update.")
                }
                id = nil
                try package.manifest.updateDesignTable(args.required("rows"))
            case .editConfiguration:
                let selected: CADID = try args.required("configurationID"); id = selected
                guard let saved = package.manifest.configurations.first(where: { $0.id == id }) else {
                    throw MCPFailure("Choose a saved configuration from maccad_list_configurations.")
                }
                var edits: [CADID: ParameterFormula] = [:]
                for c: FormulaChange in try args.optional("overrides") ?? [] {
                    guard edits.updateValue(c.formula, forKey: c.parameterID) == nil else { throw MCPFailure("Supply each parameterID only once.") }
                }
                try package.manifest.editConfiguration(selected, name: args.optional("name") ?? saved.name, overriding: edits)
            case .removeConfiguration:
                let selected: CADID = try args.required("configurationID"); id = selected; try package.manifest.removeConfiguration(selected)
            default: throw MCPFailure("Unknown configuration edit.")
            }
            guard package.manifest != history.current.package.manifest else { throw MCPFailure("Change a configuration setting first.") }
            candidate = try await history.prepareParameterEdit(package)
        }
        try Task.checkCancellation(); try history.acceptModelingPlanStep(candidate)
        let manifest = history.current.package.manifest
        guard let id else {
            return configurationList(in: manifest).merging(["incompatible": manifest.configurations.compactMap { v -> Object? in
                var test = manifest
                do { try test.applyConfiguration(v.id); return nil }
                catch { return ["id": v.id.description, "name": v.name, "diagnostic": error.localizedDescription] }
            }]) { _, v in v }
        }
        return manifest.configurations.first(where: { $0.id == id }).map { configurationSummary($0, in: manifest) } ?? ["id": id.description]
    }
}

extension MacCadMCP {
    static var exportConfigurationDrawingsTool: Tool {
        tool("export_configuration_drawings", "Export one to eight distinct configurations in order to a ZIP. Each rebuilt variant gets an assembly PDF using the saved layout, a BOM CSV including hidden quantities and an entry in manifest.json. Family property title and part number override drawing fields. No variant is applied.",
             ["revision": integer, "configurationIDs": array(string, min: 1, max: ConfigurationComparison.maximumVariants),
              "path": string, "overwrite": boolean], requiring: ["revision", "configurationIDs", "path"])
    }

    func exportConfigurationDrawings(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument, revision: UInt64 = try args.required("revision")
        guard doc.part.package.manifest.revision == revision else { throw MCPFailure("Use the current document revision.") }
        let ids: [CADID] = try args.required("configurationIDs")
        let url = try args.path(extensions: ["zip"]), overwrite = try args.overwrite()
        try await withModelExportTicket(in: window) { ticket in
            let comparison = try await doc.inspectProductConfigurations(ids)
            try await doc.exportComparedConfigurations(comparison, to: url, replacingExisting: overwrite,
                drawingBodyID: nil, drawings: true, validate: { try ticket.validate() })
        }
        return ["path": url.path, "revision": revision, "configurationIDs": ids.map(\.description),
                "drawingCount": ids.count, "bomCount": ids.count]
    }
}
