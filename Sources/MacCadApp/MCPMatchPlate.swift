import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var matchPlateTool: Tool {
        let target = modelingObject(["document": string, "revision": integer, "body": string], requiring: ["document", "revision", "body"])
        return tool("match_plate", "Infer changed dimensions from a revised drilled plate in another open document, including STEP. Start with a single editable plate from recover_plate. Match by recovered driver names and layout. Use the original linkMargins and inferCircles settings. Proposes a single parameter edit on the current plate. Wait for plan_status ready before relying on a match. Repositions the rebuilt copy virtually in the target frame and checks both solid differences. No target edits. A matching size returns status unchanged with no plan. Review saved requirements on verify_design and apply_plan separately.",
                    ["revision": integer, "body": string, "target": target, "linkMargins": boolean, "inferCircles": boolean],
                    requiring: ["revision", "body", "target"])
    }

    func matchPlate(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let base = try await inspectionSource(args, in: doc)
        let id: CADID = try args.required("body")
        guard base.part.assembledBodies.count == 1, let body = base.part.assembledBodies.first, body.id == id,
              base.part.rebuildIssues.isEmpty else {
            throw MCPFailure("Start with a single, fully rebuilt editable plate.")
        }
        let link = try args.optional("linkMargins") ?? true, infer = try args.optional("inferCircles") ?? true
        let current = try PlateRecipe(body.scene.mesh, linkMargins: link, inferCircles: infer)
        let manifest = base.part.package.manifest
        let original = try manifest.parameterValues()
        for (name, measured) in current.driverValues {
            guard let value = original[name], value.kind == measured.kind,
                  abs(value.studyValue - measured.value) < 1e-6 else {
                throw MCPFailure("The current plate does not match the recovered control \(name). Use its original recovery options or recover a fresh copy.")
            }
        }
        var sample = try args.object("target")
        sample["linkMargins"] = link
        sample["inferCircles"] = infer
        let targetArgs = Arguments(values: sample)
        let handle: String = try targetArgs.required("document")
        guard let window = application.mcpWindows.first(where: { $0.automationID == handle }), window.sceneDocument !== doc else {
            throw MCPFailure("Choose a revised plate in a different open document.")
        }
        let target = try await verifiedPlate(targetArgs, in: window.sceneDocument)
        try base.validate()
        guard let reference = target.source.part.assembledBodies.first(where: { $0.id == target.id }),
              current.sameLayout(as: target.plate) else {
            throw MCPFailure("The hole groups, sides or recovered dimensions have changed structure. Recover the new revision separately.")
        }
        let geometry = doc.geometry
        @MainActor func verify(_ candidate: PartEvaluation) async throws -> Object {
            guard candidate.rebuildIssues.isEmpty, let updated = candidate.assembledBodies.first(where: { $0.id == id }) else {
                throw MCPFailure("The proposed plate did not rebuild cleanly.")
            }
            let rebuilt = try PlateRecipe(updated.scene.mesh, linkMargins: link, inferCircles: infer)
            let transform = target.plate.pose.composed(with: rebuilt.pose.inverse)
            let aligned = try await transform.placed(updated, using: geometry)
            let added = try await geometry.materialDifference(aligned.scene.solid, minus: reference.scene.solid, includeMesh: false)
            let missing = try await geometry.materialDifference(reference.scene.solid, minus: aligned.scene.solid, includeMesh: false)
            try target.source.validate()
            guard application.mcpWindows.contains(where: { $0 === window }) else {
                throw MCPFailure("The reference plate closed during matching.")
            }
            guard added.properties == nil, missing.properties == nil,
                  abs(target.volume - aligned.scene.properties.volume) <= max(1e-6, target.volume * 1e-8) else {
                throw MCPFailure("The proposed dimensions leave \(StudySheet.number(added.volume)) mm³ extra and \(StudySheet.number(missing.volume)) mm³ missing. Check plate orientation and hole layout.")
            }
            return ["verified": true, "targetBody": target.id.description, "targetRevision": target.source.part.package.manifest.revision,
                    "volumeMM3": target.volume, "extraMM3": added.volume, "missingMM3": missing.volume]
        }

        var changes: [Object] = []
        var proposed = manifest
        let definitions = try (manifest.parameters ?? []).map { parameter -> DocumentParameter in
            let name = parameter.name
            guard let before = original[name], let after = target.plate.driverValues[name],
                  abs(before.studyValue - after.value) > 1e-7 else { return parameter }
            guard !manifest.isParameterLocked(name) else { throw MCPFailure("The target requires changing locked parameter \(name).") }
            guard try parameter.formula.references().isEmpty else {
                throw MCPFailure("Control \(name) depends on another parameter. Review its formula first.")
            }
            let value = after.kind == .angle ? after.value * .pi / 180 : after.value
            let formula = try parameter.formula.adjusted(from: before.value, to: value, as: after.kind)
            changes.append(["name": name, "from": before.studyValue, "to": after.value, "unit": after.kind == .angle ? "deg" : "mm"])
            return DocumentParameter(name: name, kind: after.kind, formula: formula)
        }
        if changes.isEmpty {
            var result = try await verify(base.part)
            try base.validate()
            result["revision"] = manifest.revision
            result["status"] = "unchanged"
            result["changes"] = changes
            return result
        }
        proposed.setParameters(definitions)
        try proposed.bindParameterReferences()
        try proposed.validateConfigurationRules()
        let values = try JSONSerialization.jsonObject(with: JSONEncoder().encode(definitions))
        let step: Object = ["command": "maccad_set_parameters", "arguments": ["parameters": values]]
        let plan = try MacCadModelingPlan(label: "Match Plate Revision", objects: [step])
        let revision = manifest.revision
        try doc.beginModelingPlan(plan, revision: revision) { history, progress in
            var package = history.current.package
            package.manifest = proposed
            let candidate = try await history.prepareParameterEdit(package)
            try history.acceptModelingPlanStep(candidate)
            let proof = try await verify(history.current)
            progress(1)
            return [proof]
        }
        var report = planStatus(in: doc, compact: true)
        report["changes"] = changes
        report["targetBody"] = target.id.description
        report["targetRevision"] = target.source.part.package.manifest.revision
        return report
    }
}

extension PlateRecipe {
    func sameLayout(as other: Self) -> Bool {
        guard driverValues.count == other.driverValues.count, holeGroups.count == other.holeGroups.count,
              driverValues.allSatisfy({ other.driverValues[$0.key]?.kind == $0.value.kind }) else { return false }
        for (a, b) in zip(holeGroups, other.holeGroups) {
            if a.drill.top != b.drill.top || a.cuts.count != b.cuts.count ||
                a.cuts.first?.ring != b.cuts.first?.ring { return false }
        }
        return true
    }
}
