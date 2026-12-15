import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

extension MacCadMCP {
    static var exportTravelTool: Tool {
        var properties = travelProperties
        properties["bodyIDs"] = ["type": "array", "items": string, "minItems": 2, "maxItems": 2] as Object
        properties["revision"] = integer
        properties["planId"] = string
        properties["studyID"] = string
        properties["index"] = integer
        properties["cornerIndex"] = integer
        properties["configurationID"] = string
        properties["variation"] = variationSchema
        properties["path"] = string
        properties["overwrite"] = boolean
        properties["title"] = string
        properties["preset"] = choice(StudioSettings.Preset.allCases.map(\.rawValue))
        return tool("export_travel", "Save one interactive offline .html report with Studio frames and gap measurements for two bodyIDs at the adaptive check_travel positions. At least one body must move. Provide a saved motionID and target. Optional start, unit, axis and clearance rules as in check_travel. Supports ready planId or studyID with index, plus optional variation of unlocked drivers in mm, degrees or numbers. The pair graph shows samples, not a continuous minimum. Absolute path. No model edits.",
                    properties, requiring: ["revision", "motionID", "target", "bodyIDs", "path"])
    }

    func exportTravel(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        let url = try args.path(extensions: ["html"])
        let overwrite: Bool = try args.optional("overwrite") ?? false
        let presetName: String = try args.optional("preset") ?? "gallery"
        let title: String = try args.optional("title") ?? "Travel and clearance"
        guard let preset = StudioSettings.Preset(rawValue: presetName),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.utf8.count <= 240 else {
            throw MCPFailure("Choose a Studio preset and a nonempty title up to 240 UTF-8 bytes.")
        }
        let source = try await variedInspection(args, in: doc)
        let part = source.part, camera = doc.camera
        let ids: [CADID] = try args.required("bodyIDs")
        let pair = Set(ids)
        let move = try Self.motionChange(args, in: part)
        guard ids.count == 2, pair.count == 2, !pair.isDisjoint(with: move.movingBodyIDs),
              pair.isSubset(of: Set(part.assembledBodies.map(\.id))) else {
            throw MCPFailure("Choose two assembled bodies including one that follows this motion.")
        }
        let minimum: Double = try args.optional("minimumClearanceMM") ?? 0
        let limitID: CADID? = try args.optional("clearanceBodyID")
        if let limitID, !pair.contains(limitID) { throw MCPFailure("Include the clearance body in bodyIDs.") }
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        let geometry = doc.geometry
        var receipt = source.details
        try await withModelExportTicket(in: window) { ticket in
            let report = try await Self.travelReport(args, source: source, geometry: geometry)
            guard let samples = report["samples"] as? [Object], !samples.isEmpty else {
                throw MCPFailure("Travel positions could not be sampled.")
            }
            let evaluator = PartEvaluator(geometry: geometry)
            var budget = ConfigurationMeshBudget()
            var frames = [[ViewportPNG.Body]](), entries = [Object]()
            var closest = Double.infinity, closestIndex = 0
            for (index, sample) in samples.enumerated() {
                try source.validate()
                try ticket.validate()
                guard let position = sample["position"] as? Double else { throw MCPFailure("Missing sample position.") }
                var inputs = args.values
                inputs["target"] = position
                let pose = try Self.motionChange(.init(values: inputs), in: part)
                let posed = try await evaluator.positioning(pose.configuration, in: part)
                guard posed.rebuildIssues.isEmpty else { throw MCPFailure(posed.rebuildIssues.joined(separator: " ")) }
                let check = try await ClearanceReport.check(ids, against: nil, minimum: minimum, part: posed, geometry: geometry)
                guard let reading = check.pairs.first else { throw MCPFailure("The pair could not be measured.") }
                let gap = reading.reading.distance
                if gap < closest { closest = gap; closestIndex = index }
                entries.append(["position": position, "gapMM": gap, "overlapMM3": reading.reading.overlapVolume,
                                "status": reading.status.rawValue])
                let visible = posed.assembledBodies.filter { pair.contains($0.id) || records[$0.id]?.visible == true }
                try budget.retain(visible.map(\.scene.mesh))
                frames.append(ViewportPNG.comparisonBodies(visible, records))
            }
            receipt["path"] = url.path
            receipt["sampleCount"] = entries.count
            receipt["travelStatus"] = report["travelStatus"]
            receipt["minimumSampledGapMM"] = closest
            receipt["closestPosition"] = entries[closestIndex]["position"]
            receipt["unit"] = move.unit
            receipt["bodyIDs"] = ids.map(\.description)
            var summary = report.filter { !["samples", "smallestSampledShortfall", "planId", "studyID"].contains($0.key) }
            if report["planId"] != nil { summary["preview"] = "Plan preview" }
            if report["studyID"] != nil { summary["preview"] = "Study preview" }
            if let name = report["configurationName"] as? String {
                summary["preview"] = [summary["preview"] as? String, name].compactMap { $0 }.joined(separator: " · ")
            }
            summary["title"] = title
            summary["names"] = ids.map { records[$0]?.name ?? $0.description }
            summary["closestIndex"] = closestIndex
            summary["scope"] = limitID.flatMap { records[$0]?.name }
            let data = try await StudySheet.offlineReport("TravelExplorer", frames: frames, entries: entries,
                                                          summary: summary, view: camera, preset: preset)
            try source.validate()
            try await STEPDestination.write(to: url, replacingExisting: overwrite, beforeReplacement: { try ticket.validate() }) { staged in
                try data.write(to: staged)
            }
        }
        return receipt
    }
}
