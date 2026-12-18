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
        let base = try await inspectionSource(args, in: doc), id: CADID = try args.required("body")
        guard base.part.assembledBodies.count == 1, let body = base.part.assembledBodies.first, body.id == id,
              base.part.rebuildIssues.isEmpty else {
            throw MCPFailure("Start with a single, fully rebuilt editable plate.")
        }
        let link = try args.optional("linkMargins") ?? true, infer = try args.optional("inferCircles") ?? true
        let current = try PlateRecipe(body.scene.mesh, linkMargins: link, inferCircles: infer)
        let manifest = base.part.package.manifest, original = try manifest.parameterValues()
        for (name, measured) in current.driverValues {
            guard let value = original[name], value.kind == measured.kind, abs(value.studyValue - measured.value) < 1e-6 else {
                throw MCPFailure("The current plate does not match the recovered control \(name). Use its original recovery options or recover a fresh copy.")
            }
        }
        let targetArgs = Arguments(values: try args.object("target").merging(["linkMargins": link, "inferCircles": infer]) { _, v in v })
        let window = try otherWindow(for: targetArgs.required("document"), excluding: doc,
                                     message: "Choose a revised plate in a different open document.")
        let target = try await verifiedPlate(targetArgs, in: window.sceneDocument)
        try base.validate()
        guard let reference = target.source.part.assembledBodies.first(where: { $0.id == target.id }),
              current.sameLayout(as: target.plate) else {
            throw MCPFailure("The hole groups, sides or recovered dimensions have changed structure. Recover the new revision separately.")
        }
        let geometry = doc.geometry, targetRev = target.source.part.package.manifest.revision
        @MainActor func verify(_ candidate: PartEvaluation) async throws -> Object {
            guard candidate.rebuildIssues.isEmpty, let updated = candidate.assembledBodies.first(where: { $0.id == id }) else {
                throw MCPFailure("The proposed plate did not rebuild cleanly.")
            }
            let rebuilt = try PlateRecipe(updated.scene.mesh, linkMargins: link, inferCircles: infer)
            let aligned = try await target.plate.pose.composed(with: rebuilt.pose.inverse).placed(updated, using: geometry)
            let (added, missing, matched) = try await solidDifferencePair(aligned, against: reference, geometry: geometry)
            try target.source.validate()
            guard application.mcpWindows.contains(where: { $0 === window }) else { throw MCPFailure("The reference plate closed during matching.") }
            guard matched else {
                throw MCPFailure("The proposed dimensions leave \(StudySheet.number(added.volume)) mm³ extra and \(StudySheet.number(missing.volume)) mm³ missing. Check plate orientation and hole layout.")
            }
            return ["verified": true, "targetBody": target.id.description, "targetRevision": targetRev,
                    "volumeMM3": target.volume, "extraMM3": added.volume, "missingMM3": missing.volume]
        }

        var changes: [Object] = [], proposed = manifest
        let definitions = try (manifest.parameters ?? []).map { parameter -> DocumentParameter in
            let name = parameter.name
            guard let before = original[name], let after = target.plate.driverValues[name],
                  abs(before.studyValue - after.value) > 1e-7 else { return parameter }
            guard !manifest.isParameterLocked(name) else { throw MCPFailure("The target requires changing locked parameter \(name).") }
            guard try parameter.formula.references().isEmpty else {
                throw MCPFailure("Control \(name) depends on another parameter. Review its formula first.")
            }
            let formula = try parameter.formula.adjusted(from: before.value, to: after.kind == .angle ? Self.rad(after.value) : after.value, as: after.kind)
            changes.append(["name": name, "from": before.studyValue, "to": after.value, "unit": after.kind == .angle ? "deg" : "mm"])
            return DocumentParameter(name: name, kind: after.kind, formula: formula)
        }
        if changes.isEmpty {
            let result = try await verify(base.part)
            try base.validate()
            return result.merging(["revision": manifest.revision, "status": "unchanged", "changes": changes]) { _, v in v }
        }
        proposed.setParameters(definitions)
        try proposed.bindParameterReferences(); try proposed.validateConfigurationRules()
        let plan = try MacCadModelingPlan(label: "Match Plate Revision", objects: [Self.planStep("set_parameters", ["parameters": try json(definitions)])])
        try doc.beginModelingPlan(plan, revision: manifest.revision) { history, progress in
            var package = history.current.package; package.manifest = proposed
            try history.acceptModelingPlanStep(try await history.prepareParameterEdit(package))
            let proof = try await verify(history.current); progress(1); return [proof]
        }
        return planStatus(in: doc, compact: true).merging(
            ["changes": changes, "targetBody": target.id.description, "targetRevision": targetRev]) { _, v in v }
    }
}

extension PlateRecipe {
    func sameLayout(as other: Self) -> Bool {
        driverValues.count == other.driverValues.count && holeGroups.count == other.holeGroups.count
            && driverValues.allSatisfy { other.driverValues[$0.key]?.kind == $0.value.kind }
            && zip(holeGroups, other.holeGroups).allSatisfy {
                $0.drill.top == $1.drill.top && $0.cuts.count == $1.cuts.count && $0.cuts.first?.ring == $1.cuts.first?.ring
            }
    }
}
