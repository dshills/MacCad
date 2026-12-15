import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let formulaFunctionHelp = "Use lowercase sin, cos or tan with an angle or bare degrees. They return unitless numbers. Multiply by a length, e.g. 80 mm * sin(30 deg). asin, acos and atan take unitless inputs and return angles. sqrt requires a nonnegative value with even unit powers, e.g. sqrt(a * a + b * b). abs preserves units."

    static var parameterTools: [Tool] {
        let formula = modelingObject(["text": string, "lengthUnit": choice(LengthUnit.allCases.map(\.rawValue))],
                                     requiring: ["text", "lengthUnit"])
        return [
            tool("list_parameters", "Read named dimensions, identities, locks, formulas, evaluated values (mm, degrees or number) and missing links.",
                 readOnly: true),
            tool("edit_parameter", "Preview one parameter edit. Create with name, kind and formula. For set, rename, lock, unlock or delete select by parameterID or name. Set takes formula. Rename takes newName. Repair takes a retired missingID and an existing replacement parameterID. Apply or cancel the plan. \(formulaFunctionHelp)",
                 ["revision": integer, "action": choice(["create", "set", "rename", "lock", "unlock", "delete", "repair"]),
                  "parameterID": string, "name": string, "kind": choice(ParameterKind.allCases.map(\.rawValue)),
                  "formula": formula, "newName": string, "missingID": string],
                 requiring: ["revision", "action"])
        ]
    }

    private func parameterRecord(_ p: DocumentParameter, in manifest: PartManifest,
                                 resolution: DocumentParameterResolution) -> Object {
        var item: Object = ["name": p.name, "kind": p.kind.rawValue, "locked": manifest.isParameterLocked(p.name),
                            "formula": ["text": p.formula.text, "lengthUnit": p.formula.lengthUnit.rawValue]]
        item["parameterID"] = manifest.parameterIdentity(named: p.name)?.description
        if let id = manifest.parameterIdentity(named: p.name), manifest.dimensionLink(for: id) != nil { item["linked"] = true }
        if let value = resolution.values[p.name] {
            switch value.kind {
            case .angle: item["valueDegrees"] = value.value * (180 / .pi)
            case .length: item["valueMM"] = value.value
            case .number: item["value"] = value.value
            }
        }
        if let issue = resolution.missingByName[p.name] { item["missingID"] = issue.parameterID.description }
        return item
    }

    func listParameters(in manifest: PartManifest) throws -> Object {
        let resolution = try manifest.parameterResolution()
        let items = (manifest.parameters ?? []).map { parameterRecord($0, in: manifest, resolution: resolution) }
        let missing = try manifest.missingParameterBindings().map { ["symbol": $0.symbol, "missingID": $0.parameterID.description] }
        return ["revision": manifest.revision, "items": items, "missingLinks": missing]
    }

    func editParameter(_ args: Arguments, history: PartHistory) async throws -> Object {
        var package = history.current.package
        var manifest = package.manifest
        var definitions = manifest.parameters ?? []
        let action: String = try args.required("action")
        let keys = Set(args.values.keys).subtracting(["action", "document", "revision"])
        let selected: CADID? = try args.optional("parameterID")
        let selector = selected == nil ? "name" : "parameterID"
        var name: String
        if let selected {
            guard let current = manifest.parameterName(for: selected) else { throw MCPFailure("Choose an existing parameter ID.") }
            name = current
        } else {
            name = try args.required("name")
        }
        if action == "create" {
            guard keys == ["name", "kind", "formula"], !definitions.contains(where: { $0.name == name }) else {
                throw MCPFailure("Create requires a unique name, kind and formula.")
            }
            definitions.append(try DocumentParameter(name: name, kind: args.required("kind"), formula: args.required("formula")))
            manifest.setParameters(definitions)
        } else {
            guard let index = definitions.firstIndex(where: { $0.name == name }) else {
                throw MCPFailure("Choose an existing parameter from list_parameters.")
            }
            switch action {
            case "set" where keys == [selector, "formula"]:
                definitions[index] = try DocumentParameter(name: name, kind: definitions[index].kind, formula: args.required("formula"))
                manifest.setParameters(definitions)
            case "rename" where keys == [selector, "newName"]:
                let next: String = try args.required("newName")
                try manifest.renameParameter(name, to: next)
                name = next
            case "lock" where keys == [selector], "unlock" where keys == [selector]:
                try manifest.setParameterLocked(name, locked: action == "lock")
            case "delete" where keys == [selector]:
                definitions.remove(at: index)
                manifest.setParameters(definitions)
            case "repair" where keys == ["parameterID", "missingID"]:
                guard let selected else { throw MCPFailure("Choose a replacement parameter.") }
                try manifest.rebindMissingParameter(args.required("missingID"), to: selected)
            default:
                throw MCPFailure("Use one parameter selector and only the fields required by this action.")
            }
        }
        guard manifest != package.manifest else { throw MCPFailure("Change the parameter before previewing.") }
        package.manifest = manifest
        let candidate = try await history.prepareParameterEdit(package)
        try Task.checkCancellation()
        try history.acceptModelingPlanStep(candidate)
        let updated = history.current.package.manifest
        if let parameter = updated.parameters?.first(where: { $0.name == name }) {
            return try parameterRecord(parameter, in: updated, resolution: updated.parameterResolution())
        }
        return ["removed": name]
    }
}
