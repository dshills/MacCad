import Foundation
import MacCadCore

extension MacCadMCP {
    static var manufacturingChecksTool: Tool {
        tool("manufacturing_checks", "Run the native Manufacturing Checks editor with revision and process. Inspect status, select or preview a finding with reportID and findingID. Fit or open its feature. Switch current/proposed or apply with reportID and previewID. Cancel with sessionID. Read scope and incompleteReasons before interpreting results.",
             ["action": choice(["run", "status", "select", "fit", "feature", "preview", "current", "proposed", "apply", "cancel"]),
              "revision": integer, "process": choice(ManufacturingChecks.Process.allCases.map(\.rawValue)),
              "minimumWallMM": number, "minimumClearanceMM": number, "toolDiameterMM": number, "overhangDegrees": number,
              "sessionID": string, "reportID": string, "findingID": string, "previewID": string], requiring: ["action"])
    }

    private func manufacturingSettings(_ args: Arguments) throws -> ManufacturingChecks.Settings {
        guard let process = try args.choice("process", as: ManufacturingChecks.Process.self) else {
            throw MCPFailure("Choose fdm, cnc or laser.")
        }
        guard process == .cnc || args.values["toolDiameterMM"] == nil,
              process == .fdm || args.values["overhangDegrees"] == nil else {
            throw MCPFailure("Tool diameter applies to CNC and overhang angle applies to FDM.")
        }
        var settings = ManufacturingChecks.Settings.defaults(for: process)
        if let wall: Double = try args.optional("minimumWallMM") { settings.minimumWall = wall }
        if let clearance: Double = try args.optional("minimumClearanceMM") { settings.minimumClearance = clearance }
        if let tool: Double = try args.optional("toolDiameterMM") { settings.toolDiameter = tool }
        if let angle: Double = try args.optional("overhangDegrees") { settings.overhangAngle = angle }
        try settings.validate()
        return settings
    }

    private func manufacturingReport(_ report: ManufacturingChecks.Report) -> Object {
        let settings = report.settings
        var thresholds: Object = ["process": settings.process.rawValue, "minimumWallMM": settings.minimumWall,
                                  "minimumClearanceMM": settings.minimumClearance]
        if settings.process == .cnc { thresholds["toolDiameterMM"] = settings.toolDiameter }
        if settings.process == .fdm { thresholds["overhangDegrees"] = settings.overhangAngle }
        let findings = report.findings.map { finding -> Object in
            var item: Object = ["id": finding.id, "kind": finding.kind.rawValue, "title": finding.title,
                                "message": finding.message, "bodyIDs": finding.bodyIDs.map(\.description)]
            item["featureID"] = finding.featureID?.description
            item["measuredValue"] = finding.measuredValue
            item["threshold"] = finding.threshold
            switch finding.kind {
            case .fittedWall, .fittedClearance, .extrusionThickness, .holeDiameter:
                item["measuredUnit"] = "mm"
                item["thresholdUnit"] = "mm"
            case .holeReach:
                item["measuredUnit"] = "ratio"
                item["thresholdUnit"] = "ratio"
            case .fdmOverhang:
                item["measuredUnit"] = "mm2"
                item["thresholdUnit"] = "degrees"
            case .interference:
                item["measuredUnit"] = "mm3"
            case .holeReachUnverified, .laserProfileUnverified:
                break
            }
            if let correction = finding.correction {
                item["correction"] = ["kind": correction.kind.rawValue, "valueMM": correction.value,
                                      "featureID": correction.featureID.description] as Object
            }
            return item
        }
        return ["settings": thresholds, "complete": report.isComplete, "scope": report.scope,
                "incompleteReasons": report.incompleteReasons, "findings": findings,
                "trianglesChecked": report.trianglesChecked,
                "laserVerifiedBodyIDs": report.laserVerifiedBodyIDs.sorted().map(\.description)]
    }

    func manufacturingChecks(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action")
        let revision = doc.part.package.manifest.revision
        if let requested: UInt64 = try args.optional("revision"), requested != revision {
            throw MCPFailure("Read the current model revision before checking manufacturing.")
        }
        if action == "run" {
            let _: UInt64 = try args.required("revision")
            guard doc.canBeginManufacturingChecks, !doc.showsStudio else {
                throw MCPFailure("Finish editing and return to a solid model before starting a check.")
            }
            let settings = try manufacturingSettings(args)
            doc.beginManufacturingChecks(settings: settings)
            guard let session = doc.manufacturingChecksEditorID,
                  let task = doc.runManufacturingChecks(settings) else { throw MCPFailure("Could not start the check.") }
            await task.value
            guard doc.manufacturingChecksEditorID == session, doc.manufacturingChecksReport?.settings == settings else {
                throw MCPFailure(doc.error ?? "The check was canceled or changed. Inspect status.")
            }
        } else if action == "cancel" {
            let session: UUID = try args.required("sessionID")
            guard doc.manufacturingChecksEditorID == session else { throw MCPFailure("This check session has ended.") }
            doc.cancelManufacturingChecks()
        } else if action != "status" {
            let id: UUID = try args.required("reportID")
            guard let report = doc.manufacturingChecksReport, report.id == id, !doc.isWorking else {
                throw MCPFailure("This report is no longer current. Inspect status or rerun the check.")
            }
            switch action {
            case "select", "fit", "feature", "preview":
                let findingID: String = try args.required("findingID")
                guard let finding = report.findings.first(where: { $0.id == findingID }) else {
                    throw MCPFailure("Select a finding from the current report.")
                }
                guard action != "preview" || finding.correction != nil else { throw MCPFailure("This finding has no automatic correction.") }
                guard action != "feature" || finding.featureID != nil else { throw MCPFailure("This finding has no source feature.") }
                doc.selectManufacturingFinding(findingID)
                if action == "fit" { doc.fitManufacturingFinding() }
                if action == "feature" { doc.openManufacturingFindingFeature() }
                if action == "preview" {
                    guard let task = doc.previewManufacturingCorrection() else { throw MCPFailure("Cannot preview this correction.") }
                    await task.value
                    guard doc.manufacturingChecksReport?.id == id, doc.selectedManufacturingFindingID == findingID,
                          doc.manufacturingCorrectionReport != nil else {
                        throw MCPFailure(doc.error ?? "The correction preview was interrupted.")
                    }
                }
            case "current", "proposed", "apply":
                let preview: UUID = try args.required("previewID")
                guard doc.manufacturingCorrectionReport?.id == preview else { throw MCPFailure("Preview the selected correction again.") }
                if action == "current" { doc.showCurrentManufacturingGeometry() }
                if action == "proposed" { doc.showManufacturingCorrectionPreview() }
                if action == "apply" {
                    guard doc.canApplyManufacturingCorrection else { throw MCPFailure("Show the proposed correction before applying.") }
                    doc.applyManufacturingCorrection()
                    guard doc.part.package.manifest.revision != revision else {
                        throw MCPFailure(doc.error ?? "The correction could not be applied.")
                    }
                }
            default: throw MCPFailure("Unknown manufacturing action.")
            }
        }
        var result: Object = ["revision": doc.part.package.manifest.revision, "open": doc.manufacturingChecksEditorID != nil,
                              "showingProposed": doc.showsManufacturingCorrection, "working": doc.isWorking]
        result["sessionID"] = doc.manufacturingChecksEditorID?.uuidString.lowercased()
        result["findingID"] = doc.selectedManufacturingFindingID
        if let report = doc.manufacturingChecksReport {
            result["reportID"] = report.id.uuidString.lowercased()
            result["report"] = manufacturingReport(report)
        }
        if let updated = doc.manufacturingCorrectionReport {
            result["previewID"] = updated.id.uuidString.lowercased()
            result["proposed"] = manufacturingReport(updated)
        }
        return result
    }
}
