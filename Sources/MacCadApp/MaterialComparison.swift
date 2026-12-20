import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var materialDifferenceTool: Tool {
        tool("material_difference", "Compare a body in the current revision with a ready planId or a measured studyID and index (optional cornerIndex). Repairs compare the saved size automatically. For another plan pass configurationID to compare the same size on both sides. Measure added, removed and retained volumes in assembled coordinates, including placement changes. removedRegions and addedRegions give XYZ bounds per solid, grouped into one box above 64 solids. includeImage defaults to true for a matched Studio sheet. No changes.",
             ["revision": integer, "planId": string, "studyID": string, "index": integer, "cornerIndex": integer,
              "configurationID": string, "body": string, "includeImage": boolean], requiring: ["revision", "body"], readOnly: true)
    }

    func materialDifference(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        guard args.values["planId"] != nil || args.values["studyID"] != nil else {
            throw MCPFailure("Choose a planId or a studyID with a row index to compare.")
        }
        let id: CADID = try args.required("body")
        let image: Bool = try args.optional("includeImage") ?? true
        let (before, source) = try await comparisonPair(args, in: doc)
        return try await materialReport(id, in: doc, before: before, source: source, image: image)
    }

    func materialReport(_ id: CADID, in doc: SceneDocument, before: PartEvaluation, source: InspectionSource,
                        image: Bool) async throws -> (Object, [Data]) {
        let camera = doc.camera
        let delta = try await Self.compareMaterial(id, from: before, to: source, geometry: doc.geometry, image: image)
        var result = source.details.merging(delta.report) { _, new in new }
        let (old, new, removed, added) = (delta.old, delta.new, delta.removed, delta.added)
        guard image else { return (result, []) }
        func panel(_ label: String, _ body: EvaluatedBody, _ part: PartEvaluation) -> StudySheet.Panel {
            let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
            return .init(bodies: ViewportPNG.comparisonBodies([body], records), label: label,
                         dimensions: records[id]?.name ?? "Body", measurement: "\(StudySheet.number(body.scene.properties.volume)) mm³",
                         flagged: false)
        }
        var panels = [panel(source.details["configurationName"] as? String ?? "Current", old, before), panel("Proposed", new, source.part)]
        for (change, cut) in [(removed, true), (added, false)] {
            guard let p = change.properties else { continue }
            guard let mesh = change.mesh else {
                result["imageUnavailable"] = "The changed material could not be meshed within the display budget."
                return (result, [])
            }
            panels.append(.init(bodies: [.init(mesh: mesh, preset: cut ? .anodizedRed : .cobaltMetallic)],
                                label: p.solidCount == 1 ? "1 solid" : "\(p.solidCount) solids",
                                dimensions: cut ? "Material removed" : "Material added",
                                measurement: "\(StudySheet.number(p.volume)) mm³", flagged: cut))
        }
        do {
            let png = try await StudySheet.render(panels, view: camera, preset: .gallery)
            try source.validate()
            return (result, [png])
        } catch {
            try source.validate()
            result["imageUnavailable"] = error.localizedDescription
            return (result, [])
        }
    }

    struct MaterialDelta { let old, new: EvaluatedBody; let removed, added: MaterialDifference; let report: Object }

    static func compareMaterial(_ id: CADID, from before: PartEvaluation, to source: InspectionSource,
                                geometry: GeometryService, image: Bool) async throws -> MaterialDelta {
        guard let old = before.assembledBodies.first(where: { $0.id == id }),
              let new = source.part.assembledBodies.first(where: { $0.id == id }) else {
            throw MCPFailure("Choose one body present in both designs. Use review_changes for new or deleted bodies.")
        }

        let a = old.scene, b = new.scene
        let removed = try await geometry.materialDifference(a.solid, minus: b.solid, includeMesh: image)
        try source.validate()
        let added = try await geometry.materialDifference(b.solid, minus: a.solid, includeMesh: image)
        try source.validate()
        let retained = try await geometry.clearance(between: a.solid, and: b.solid, includeOverlapMesh: false).overlapVolume
        try source.validate()
        let v1 = a.properties.volume, v2 = b.properties.volume
        func reconciles(_ change: Double, _ volume: Double) -> Bool {
            abs(retained + change - volume) <= max(1e-6, volume * 1e-7)
        }
        guard reconciles(removed.volume, v1), reconciles(added.volume, v2) else {
            throw MCPFailure("The two cuts disagree with the shared volume. MacCad could not verify this comparison.")
        }

        func vector(_ value: SIMD3<Double>) -> [Double] { [value.x, value.y, value.z] }
        var result: Object = ["body": id.description, "beforeMM3": v1, "afterMM3": v2,
                              "netChangeMM3": v2 - v1, "retainedMM3": retained]
        for (key, change) in [("removed", removed), ("added", added)] {
            result[key + "MM3"] = change.volume; result[key + "SolidCount"] = change.properties?.solidCount ?? 0
            result[key + "Regions"] = change.regions.map { ["minimumMM": vector($0.minimum), "maximumMM": vector($0.maximum)] }
            if let p = change.properties { result[key + "BoundsMM"] = ["minimum": vector(p.minimum), "maximum": vector(p.maximum)] }
        }
        return MaterialDelta(old: old, new: new, removed: removed, added: added, report: result)
    }

    static var materialLimitsSchema: Object {
        let xyz: Object = ["type": "array", "items": number, "minItems": 3, "maxItems": 3]
        let zone = modelingObject(["minimumMM": xyz, "maximumMM": xyz], requiring: ["minimumMM", "maximumMM"])
        let entry = modelingObject(["body": string, "maximumRemovedMM3": number, "maximumAddedMM3": number,
                                    "zones": ["type": "array", "items": zone, "minItems": 1, "maxItems": 8] as Object],
                                   requiring: ["body"])
        return ["type": "array", "items": entry, "minItems": 1, "maxItems": 8]
    }
}

/// Restrict edits on individual bodies. Compare the two directed cuts so
/// replacing missing stock elsewhere can never conceal a forbidden cut.
@MainActor struct MaterialLimits {
    typealias Object = MacCadMCP.Object
    @MainActor struct Rule {
        let body: CADID
        let removed, added: Double?
        let zones: [MotionSpace]

        func problems(_ delta: MacCadMCP.MaterialDelta) -> [String] {
            var issues = [String]()
            for (action, limit, change) in [("Removed", removed, delta.removed), ("Added", added, delta.added)] {
                if let limit, change.volume > limit, limit == 0 || change.volume - limit > 64 * change.volume.ulp {
                    issues.append("\(action) \(StudySheet.number(change.volume)) mm³ exceeds the limit of \(StudySheet.number(limit)) mm³.")
                }
                if !zones.isEmpty {
                    for (i, region) in change.regions.enumerated() {
                        guard !zones.contains(where: { zone in
                            (0..<3).allSatisfy { j in
                                region.minimum[j] >= zone.low[j] - 1e-10 && region.maximum[j] <= zone.high[j] + 1e-10
                            }
                        }) else { continue }
                        issues.append("\(action) region \(i + 1) does not fit within one permitted zone.")
                        break
                    }
                }
            }
            return issues
        }
    }
    let rules: [Rule]

    init?(_ args: MacCadMCP.Arguments) throws {
        guard args.values["materialLimits"] != nil else { return nil }
        let entries = try args.array("materialLimits")
        guard (1...8).contains(entries.count) else { throw MCPFailure("Give material limits for 1–8 bodies.") }
        var seen = Set<CADID>()
        rules = try entries.map { entry in
            guard let item = entry as? Object else { throw MCPFailure("Choose a body with material limits.") }
            let input = MacCadMCP.Arguments(values: item)
            let id: CADID = try input.required("body")
            let removed: Double? = try input.optional("maximumRemovedMM3")
            let added: Double? = try input.optional("maximumAddedMM3")
            guard seen.insert(id).inserted, [added, removed].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 >= 0 }) else {
                throw MCPFailure("Use each body once with nonnegative finite volume limits.")
            }
            var zones = [MotionSpace]()
            if item["zones"] != nil {
                let boxes = try input.array("zones")
                guard (1...8).contains(boxes.count) else { throw MCPFailure("Choose 1–8 zones per body.") }
                for box in boxes {
                    guard let zone = try MotionSpace(.init(values: ["inside": box])) else { throw MCPFailure("Missing zone.") }
                    zones.append(zone)
                }
            }
            guard removed != nil || added != nil || !zones.isEmpty else {
                throw MCPFailure("Specify permitted zones, a volume limit or both for each body.")
            }
            return Rule(body: id, removed: removed, added: added, zones: zones)
        }
    }

    func verify(from before: PartEvaluation, to source: MacCadMCP.InspectionSource, geometry: GeometryService,
                requirePass: Bool) async throws -> (rows: [Object], problems: [String]) {
        var rows = [Object](), problems = [String]()
        for rule in rules {
            try source.validate()
            let delta = try await MacCadMCP.compareMaterial(rule.body, from: before, to: source, geometry: geometry, image: false)
            let name = before.package.manifest.bodies.first { $0.id == rule.body }?.name ?? rule.body.description
            let issues = rule.problems(delta)
            if requirePass, let issue = issues.first { throw MCPFailure("\(name) — \(issue)") }
            var row = delta.report
            row["name"] = name; row["passed"] = issues.isEmpty; row["problems"] = issues
            rows.append(row); problems += issues.map { "\(name) — \($0)" }
        }
        return (rows, problems)
    }
}
