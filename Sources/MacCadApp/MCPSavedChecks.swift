import Foundation
import MacCadCore

extension MacCadMCP {
    static var requirementSource: Object {
        ["anyOf": [requirementList, choice(["saved"])]]
    }

    static var getRequirementsTool: Tool {
        tool("get_requirements", "Read the document's saved design checks, resolving tolerance parameters by identity. An empty list means none are saved. Does not run checks.",
             [:], readOnly: true)
    }

    static var setRequirementsTool: Tool {
        tool("set_requirements", "Replace or clear the document's saved design checks as one undoable edit. For replace, supply 1–16 verify_design requirements. Runs the checks first. Failed design limits may be stored, invalid checks cannot. Save the document to persist. Use requirements:\"saved\" on verify_design, design_study or apply_plan to run them explicitly.",
             ["revision": integer, "action": choice(["replace", "clear"]), "requirements": requirementList],
             requiring: ["revision", "action"])
    }

    /// Document-supplied dictionaries go through the same allowlist as
    /// tool arguments. Never dispatch a command read from a model.
    static func storedChecks(_ manifest: PartManifest) throws -> [Object] {
        guard let saved = manifest.designRequirements else { return [] }
        let json = try saved.resolvedJSON(in: manifest)
        guard let list = try JSONSerialization.jsonObject(with: json) as? [Object],
              setRequirementsTool.accepts(["action": "replace", "revision": 0, "requirements": list],
                                          excluding: ["document"]) else {
            throw MCPFailure("The saved checks have an unsupported field. Replace or clear the document checks.")
        }
        return list
    }

    static func requirements(_ args: Arguments, in manifest: PartManifest) throws -> DesignRequirements {
        guard args.values["requirements"] as? String == "saved" else { return try DesignRequirements(args) }
        let list = try storedChecks(manifest)
        guard !list.isEmpty else { throw MCPFailure("No design checks are saved in this document.") }
        return try DesignRequirements(Arguments(values: ["requirements": list]))
    }

    func setRequirements(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        try requireRevision(args, in: doc)
        let action: String = try args.required("action")
        var response = Object()
        let saved: SavedDesignChecks?
        if action == "replace" {
            let source = try await inspectionSource(args, in: doc)
            let checks = try DesignRequirements(args)
            let data = try JSONSerialization.data(withJSONObject: args.array("requirements"), options: [.sortedKeys])
            saved = try SavedDesignChecks(json: data, in: source.part.package.manifest)
            let evaluation = try await checks.evaluate(source, geometry: doc.geometry, requirePass: false, detail: .summary)
            try source.validate()
            for row in evaluation.rows {
                let readings = [row] + (row["corners"] as? [Object] ?? [])
                if let error = readings.compactMap({ $0["error"] as? String }).first {
                    throw MCPFailure("Cannot store an invalid check. " + error)
                }
            }
            response["failed"] = evaluation.failed
            response["passed"] = evaluation.failed.isEmpty
        } else {
            guard action == "clear", args.values["requirements"] == nil else {
                throw MCPFailure("Use clear without a list, or replace with named checks.")
            }
            saved = nil
        }
        try requireRevision(args, in: doc)
        try doc.saveDesignChecks(saved)
        response["revision"] = doc.part.package.manifest.revision
        response["count"] = saved?.count ?? 0
        return response
    }
}
