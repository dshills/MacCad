import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let formulaFunctionHelp = "Use lowercase sin, cos or tan with an angle or bare degrees. They return unitless numbers. Multiply by a length, e.g. 80 mm * sin(30 deg). asin, acos and atan take unitless inputs and return angles. sqrt requires a nonnegative value with even unit powers, e.g. sqrt(a * a + b * b). abs preserves units."

    static var parameterTools: [Tool] {
        [
            tool("list_parameters", "Read named dimensions, identities, locks, formulas, evaluated values (mm, degrees or number) and missing links.", readOnly: true),
            tool("edit_parameter", "Preview one parameter edit. Create with name, kind and formula. For set, rename, lock, unlock or delete select by parameterID or name. Set takes formula. Rename takes newName. Repair takes a retired missingID and an existing replacement parameterID. Apply or cancel the plan. \(formulaFunctionHelp)",
                 ["revision": integer, "action": choice(["create", "set", "rename", "lock", "unlock", "delete", "repair"]),
                  "parameterID": string, "name": string, "kind": choice(ParameterKind.self),
                  "formula": formulaSchema, "newName": string, "missingID": string], requiring: ["revision", "action"])
        ]
    }

    private func parameterRecord(_ p: DocumentParameter, in manifest: PartManifest, resolution: DocumentParameterResolution) -> Object {
        let id = manifest.parameterIdentity(named: p.name), value = resolution.values[p.name]
        return Self.compact([
            "name": p.name, "kind": p.kind.rawValue, "locked": manifest.isParameterLocked(p.name),
            "formula": ["text": p.formula.text, "lengthUnit": p.formula.lengthUnit.rawValue] as Object,
            "parameterID": id?.description, "linked": id.flatMap { manifest.dimensionLink(for: $0) } != nil ? true : nil,
            "valueDegrees": value?.kind == .angle ? value.map { Self.deg($0.value) } : nil,
            "valueMM": value?.kind == .length ? value?.value : nil, "value": value?.kind == .number ? value?.value : nil,
            "missingID": resolution.missingByName[p.name]?.parameterID.description
        ])
    }

    func listParameters(in manifest: PartManifest) throws -> Object {
        let resolution = try manifest.parameterResolution()
        return ["revision": manifest.revision,
                "items": (manifest.parameters ?? []).map { parameterRecord($0, in: manifest, resolution: resolution) },
                "missingLinks": try manifest.missingParameterBindings().map { ["symbol": $0.symbol, "missingID": $0.parameterID.description] }]
    }

    func editParameter(_ args: Arguments, history: PartHistory) async throws -> Object {
        var package = history.current.package, manifest = package.manifest, definitions = manifest.parameters ?? []
        let action: String = try args.required("action"), keys = Set(args.values.keys).subtracting(["action", "document", "revision"])
        let selected: CADID? = try args.optional("parameterID"), selector = selected == nil ? "name" : "parameterID"
        var name: String = try selected.map { id -> String in
            guard let current = manifest.parameterName(for: id) else { throw MCPFailure("Choose an existing parameter ID.") }
            return current
        } ?? args.required("name")
        if action == "create" {
            guard keys == ["name", "kind", "formula"], !definitions.contains(where: { $0.name == name }) else {
                throw MCPFailure("Create requires a unique name, kind and formula.")
            }
            definitions.append(try DocumentParameter(name: name, kind: args.required("kind"), formula: args.required("formula")))
            manifest.setParameters(definitions)
        } else {
            guard let index = definitions.firstIndex(where: { $0.name == name }) else { throw MCPFailure("Choose an existing parameter from list_parameters.") }
            switch action {
            case "set" where keys == [selector, "formula"]:
                definitions[index] = try DocumentParameter(name: name, kind: definitions[index].kind, formula: args.required("formula"))
                manifest.setParameters(definitions)
            case "rename" where keys == [selector, "newName"]:
                let next: String = try args.required("newName"); try manifest.renameParameter(name, to: next); name = next
            case "lock" where keys == [selector], "unlock" where keys == [selector]:
                try manifest.setParameterLocked(name, locked: action == "lock")
            case "delete" where keys == [selector]: definitions.remove(at: index); manifest.setParameters(definitions)
            case "repair" where keys == ["parameterID", "missingID"]:
                guard let selected else { throw MCPFailure("Choose a replacement parameter.") }
                try manifest.rebindMissingParameter(args.required("missingID"), to: selected)
            default: throw MCPFailure("Use one parameter selector and only the fields required by this action.")
            }
        }
        guard manifest != package.manifest else { throw MCPFailure("Change the parameter before previewing.") }
        package.manifest = manifest
        let candidate = try await history.prepareParameterEdit(package)
        try Task.checkCancellation(); try history.acceptModelingPlanStep(candidate)
        let updated = history.current.package.manifest
        guard let parameter = updated.parameters?.first(where: { $0.name == name }) else { return ["removed": name] }
        return try parameterRecord(parameter, in: updated, resolution: updated.parameterResolution())
    }
}
