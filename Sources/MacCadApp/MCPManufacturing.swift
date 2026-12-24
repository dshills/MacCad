import Foundation
import MacCadCore

extension MacCadMCP {
    static var manufacturingChecksTool: Tool {
        let fit = modelingObject(["pin":string,"sleeve":string,"pinToleranceMM":number,"boreToleranceMM":number,
                                  "positionMM":number,"maximumPlayMM":number,"minimumEngagementMM":number],
                                 requiring:["pin","sleeve","pinToleranceMM","boreToleranceMM","positionMM","maximumPlayMM","minimumEngagementMM"])
        return tool("manufacturing_checks", "Run the native Manufacturing Checks editor with revision and process. Inspect status, select or preview a finding with reportID and findingID. Fit or open its feature. Switch current/proposed or apply with reportID and previewID. Cancel with sessionID. Review nextStep on each finding. Hole findings with positions and pointsMM use one-based pattern indices and current world coordinates. CNC includes straight cutter approach and blind floors. Check thin sections and unfilled socket-head seats across all processes. Read scope and incompleteReasons before interpreting results. Read-only review checks a document or temporary variation, named fits and changed shop dependencies. Supply process and revision. Pin/bore tolerances are symmetric diameter deviations. Position and play are radial.",
             ["action": choice(["review", "run", "status", "select", "fit", "feature", "preview", "current", "proposed", "apply", "cancel"]),
              "revision": integer, "process": choice(ManufacturingChecks.Process.self),
              "fits":array(fit,min:1,max:32),"variation":variationSchema,"planId":string,"configurationID":string,
              "fitOnly":boolean,
              "minimumWallMM": number, "minimumClearanceMM": number, "toolDiameterMM": number, "overhangDegrees": number,
              "sessionID": string, "reportID": string, "findingID": string, "previewID": string], requiring: ["action"])
    }

    private func manufacturingSettings(_ args: Arguments) throws -> ManufacturingChecks.Settings {
        guard let process = try args.choice("process", as: ManufacturingChecks.Process.self) else { throw MCPFailure("Choose fdm, cnc or laser.") }
        guard process == .cnc || !args.has("toolDiameterMM"), process == .fdm || !args.has("overhangDegrees") else {
            throw MCPFailure("Tool diameter applies to CNC and overhang angle applies to FDM.")
        }
        var s = ManufacturingChecks.Settings.defaults(for: process)
        s.minimumWall = try args.optional("minimumWallMM") ?? s.minimumWall
        s.minimumClearance = try args.optional("minimumClearanceMM") ?? s.minimumClearance
        s.toolDiameter = try args.optional("toolDiameterMM") ?? s.toolDiameter
        s.overhangAngle = try args.optional("overhangDegrees") ?? s.overhangAngle
        try s.validate()
        return s
    }

    func manufacturingReport(_ report: ManufacturingChecks.Report) -> Object {
        let s = report.settings
        var thresholds: Object = ["process": s.process.rawValue, "minimumWallMM": s.minimumWall, "minimumClearanceMM": s.minimumClearance]
        if s.process == .cnc { thresholds["toolDiameterMM"] = s.toolDiameter }
        if s.process == .fdm { thresholds["overhangDegrees"] = s.overhangAngle }
        let findings: [Object] = report.findings.map { f in
            let units: (String?, String?) = switch f.kind {
            case .fittedWall, .fittedClearance, .extrusionThickness, .holeDiameter, .thinWall, .thinFloor, .obstructedEntry: ("mm", "mm")
            case .holeReach: ("ratio", "ratio")
            case .fdmOverhang: ("mm2", "degrees")
            case .interference: ("mm3", nil)
            case .holeReachUnverified, .laserProfileUnverified: (nil, nil)
            case .missingFastener: ("seats", nil)
            }
            var item: Object = ["id": f.id, "kind": f.kind.rawValue, "title": f.title, "message": f.message, "bodyIDs": f.bodyIDs.map(\.description)]
            item["featureID"] = f.featureID?.description; item["measuredValue"] = f.measuredValue; item["threshold"] = f.threshold
            item["nextStep"] = f.nextStep
            if !f.positions.isEmpty {
                item["positions"] = f.positions
                item["pointsMM"] = f.pointsMM.map { [$0.x, $0.y, $0.z] }
            }
            item["measuredUnit"] = units.0; item["thresholdUnit"] = units.1
            item["correction"] = f.correction.map { ["kind": $0.kind.rawValue, "valueMM": $0.value, "featureID": $0.featureID.description] as Object }
            return item
        }
        return ["settings": thresholds, "complete": report.isComplete, "scope": report.scope, "incompleteReasons": report.incompleteReasons,
                "findings": findings, "trianglesChecked": report.trianglesChecked,
                "laserVerifiedBodyIDs": report.laserVerifiedBodyIDs.sorted().map(\.description)]
    }

    func manufacturingChecks(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action"), revision = doc.part.package.manifest.revision
        if let req: UInt64 = try args.optional("revision"), req != revision {
            throw MCPFailure("Read the current model revision before checking manufacturing.")
        }
        if action == "review" {
            try args.requireKeys(["document","revision","action","process","minimumWallMM","minimumClearanceMM",
                                  "toolDiameterMM","overhangDegrees","fits","fitOnly","variation","planId","configurationID"],
                                 "Use review thresholds, fits and optional variation or plan.")
            let _: UInt64 = try args.required("revision")
            let source = try await variedInspection(args,in:doc)
            let base = doc.part, model = source.part
            let fits: [JournalReview.Limits] = try args.optional("fits") ?? []
            let fitOnly: Bool = try args.optional("fitOnly") ?? false
            guard !fitOnly || !fits.isEmpty else { throw MCPFailure("Choose a fit to review.") }
            let settings = try manufacturingSettings(args)
            let geometry = doc.geometry
            var response = source.details
            let measurements = try await Task.detached(priority:.userInitiated) {
                try JournalReview.inspect(fits,bodies:model.assembledBodies)
            }.value
            response["fits"] = try json(measurements)
            response["revision"] = revision
            response["fitScope"] = "Longest overlapping parallel cylindrical lands with complete rims. Symmetric size limits and worst-case radial position."
            var acceptable = measurements.allSatisfy { $0.issues.isEmpty } && model.rebuildIssues.isEmpty
            response["rebuildIssues"] = model.rebuildIssues
            if let job = model.package.manifest.factory {
                let stale = job.designIssues(model.assembledBodies)
                response["designIssues"] = try json(stale)
                acceptable = acceptable && stale.isEmpty
            }
            if !fitOnly {
                let report = try await ManufacturingChecks.evaluate(model,settings:settings,using:geometry)
                response["manufacturing"] = manufacturingReport(report)
                acceptable = acceptable && report.isComplete && report.findings.isEmpty
            }
            if base.evaluationID != model.evaluationID {
                let (baseline,impact) = await Task.detached(priority:.userInitiated) {
                    let original = try? JournalReview.inspect(fits,bodies:base.assembledBodies)
                    return (original,ShopImpact.changes(from:base,to:model))
                }.value
                if let baseline { response["baselineFits"] = try json(baseline) }
                else { response["baselineUnavailable"] = true }
                response["impact"] = try json(impact)
            }
            try source.validate()
            response["acceptable"] = acceptable
            response["fitOnly"] = fitOnly
            return response
        }
        guard !args.hasAny(["fits","fitOnly","variation","planId","configurationID"]) else {
            throw MCPFailure("Use review to inspect a proposed design or fit.")
        }
        switch action {
        case "run":
            let _: UInt64 = try args.required("revision")
            guard doc.canBeginManufacturingChecks, !doc.showsStudio else {
                throw MCPFailure("Finish editing and return to a solid model before starting a check.")
            }
            let settings = try manufacturingSettings(args)
            doc.beginManufacturingChecks(settings: settings)
            guard let session = doc.manufacturingChecksEditorID, let task = doc.runManufacturingChecks(settings) else {
                throw MCPFailure("Could not start the check.")
            }
            await task.value
            guard doc.manufacturingChecksEditorID == session, doc.manufacturingChecksReport?.settings == settings else {
                throw MCPFailure(doc.error ?? "The check was canceled or changed. Inspect status.")
            }
        case "cancel":
            guard doc.manufacturingChecksEditorID == (try args.required("sessionID") as UUID) else { throw MCPFailure("This check session has ended.") }
            doc.cancelManufacturingChecks()
        case "status": break
        default:
            let id: UUID = try args.required("reportID")
            guard let report = doc.manufacturingChecksReport, report.id == id, !doc.isWorking else {
                throw MCPFailure("This report is no longer current. Inspect status or rerun the check.")
            }
            switch action {
            case "select", "fit", "feature", "preview":
                let findingID: String = try args.required("findingID")
                guard let finding = report.findings.first(where: { $0.id == findingID }) else { throw MCPFailure("Select a finding from the current report.") }
                guard action != "preview" || finding.correction != nil else { throw MCPFailure("This finding has no automatic correction.") }
                guard action != "feature" || finding.featureID != nil else { throw MCPFailure("This finding has no source feature.") }
                doc.selectManufacturingFinding(findingID)
                if action == "fit" { doc.fitManufacturingFinding() }
                if action == "feature" { doc.openManufacturingFindingFeature() }
                if action == "preview" {
                    guard let task = doc.previewManufacturingCorrection() else { throw MCPFailure("Cannot preview this correction.") }
                    await task.value
                    guard doc.manufacturingChecksReport?.id == id, doc.selectedManufacturingFindingID == findingID,
                          doc.manufacturingCorrectionReport != nil else { throw MCPFailure(doc.error ?? "The correction preview was interrupted.") }
                }
            case "current", "proposed", "apply":
                guard doc.manufacturingCorrectionReport?.id == (try args.required("previewID") as UUID) else {
                    throw MCPFailure("Preview the selected correction again.")
                }
                if action == "current" { doc.showCurrentManufacturingGeometry() }
                if action == "proposed" { doc.showManufacturingCorrectionPreview() }
                if action == "apply" {
                    guard doc.canApplyManufacturingCorrection else { throw MCPFailure("Show the proposed correction before applying.") }
                    doc.applyManufacturingCorrection()
                    guard doc.part.package.manifest.revision != revision else { throw MCPFailure(doc.error ?? "The correction could not be applied.") }
                }
            default: throw MCPFailure("Unknown manufacturing action.")
            }
        }
        var result: Object = ["revision": doc.part.package.manifest.revision, "open": doc.manufacturingChecksEditorID != nil,
                              "showingProposed": doc.showsManufacturingCorrection, "working": doc.isWorking]
        result["sessionID"] = doc.manufacturingChecksEditorID?.uuidString.lowercased()
        result["findingID"] = doc.selectedManufacturingFindingID
        if let report = doc.manufacturingChecksReport { result["reportID"] = report.id.uuidString.lowercased(); result["report"] = manufacturingReport(report) }
        if let updated = doc.manufacturingCorrectionReport { result["previewID"] = updated.id.uuidString.lowercased(); result["proposed"] = manufacturingReport(updated) }
        return result
    }
}
