import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Aggregate the assembled solids in world coordinates. Explicit scopes keep
/// hidden construction parts from silently changing a design objective.
struct DesignMetrics {
    let minimum, maximum: SIMD3<Double>; let volume: Double; let massGrams: Double?; let missingDensityCount: Int
    var size: SIMD3<Double> { maximum - minimum }

    init?(_ bodies: [EvaluatedBody], records: [CADID: BodyRecord]) {
        guard let first = bodies.first else { return nil }
        var low = first.scene.properties.minimum, high = first.scene.properties.maximum, sum = 0.0, mass = 0.0, missing = 0
        for body in bodies {
            let p = body.scene.properties
            low = simd_min(low, p.minimum); high = simd_max(high, p.maximum); sum += p.volume
            if let d = records[body.id]?.densityKgM3 { mass += p.volume * 1e-6 * d } else { missing += 1 }
        }
        minimum = low; maximum = high; volume = sum; missingDensityCount = missing
        massGrams = missing == 0 && mass.isFinite ? mass : nil
    }
}

extension MacCadMCP {
    static let briefTool = tool("design_brief", "Inspect the committed design without loading the manifest. Set workshop:true for the embedded brief and buildability of all active bodies. Search body names, IDs, component names, generating feature names and appearance by substring. Results include hidden bodies by default. Page with offset and revision. Scope totals cover all matches, including hidden bodies unless visibleOnly. Volume sums occurrences. Mass requires saved densities. With diagnostics and revision screen the whole design for wall, journal and drawing review. Optional planId compares a ready preview to current geometry. Defaults to 1 mm walls and 0.05 mm nominal diameter tolerance.",
        ["workshop": boolean, "query": string, "visibleOnly": boolean, "order": choice(["model", "largest"]),
         "offset": integer, "limit": intRange(1...50),
         "revision": integer, "diagnostics": boolean, "planId": string, "minimumWallMM": number, "nominalToleranceMM": number], readOnly: true)

    func designOverview(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        guard try args.optional("diagnostics") == true else {
            guard !args.hasAny(["planId", "minimumWallMM", "nominalToleranceMM"]) else {
                throw MCPFailure("Enable diagnostics to specify a preview or thresholds.")
            }
            return try Self.designBrief(args, part: doc.part)
        }
        let source = try await inspectionSource(args, in: doc)
        let wall: Double = try args.optional("minimumWallMM") ?? 1, tol: Double = try args.optional("nominalToleranceMM") ?? 0.05
        guard tol.isFinite, tol >= 0 else { throw MCPFailure("Use a nonnegative nominal tolerance.") }
        let values = args.values.merging(["revision": source.part.package.manifest.revision]) { _, v in v }
        var response = try Self.designBrief(.init(values: values), part: source.part)
        let hasPlan = args.has("planId")
        let diagnostics = try await DesignDiagnostics.evaluate(
            source.part, previous: hasPlan ? doc.part : doc.previousEvaluation, minimumWall: wall, tolerance: tol)
        try source.validate()
        var output = try json(diagnostics) as? Object ?? [:]
        output["journalEdits"] = hasPlan ? [Object]() : try diagnostics.journalEdits.map {
            (try json($0) as? Object ?? [:]).merging(["steps": $0.steps]) { _, v in v }
        }
        response["diagnostics"] = output; response["planId"] = args.values["planId"]
        return response
    }

    func compactSummary(_ window: DocumentWindow) -> Object {
        let doc = window.sceneDocument, m = doc.part.package.manifest
        return ["id": window.automationID, "documentID": m.documentId.description, "revision": m.revision,
                "path": doc.url.map { $0.path as Any } ?? NSNull(), "dirty": doc.dirty, "editing": doc.editing,
                "activeBodyCount": doc.part.active.count, "featureCount": m.features.count,
                "parameterCount": m.parameters?.count ?? 0, "rebuildIssues": doc.part.rebuildIssues]
    }

    static func designBrief(_ args: Arguments, part: PartEvaluation) throws -> Object {
        let m = part.package.manifest
        let offset: Int = try args.optional("offset") ?? 0, limit: Int = try args.optional("limit") ?? 8
        let revision: UInt64? = try args.optional("revision")
        guard offset >= 0, (1...50).contains(limit) else { throw MCPFailure("Choose a valid page of 1–50 bodies.") }
        guard (offset == 0 || revision != nil), revision == nil || revision == m.revision else {
            throw MCPFailure("Start at offset zero and use the returned revision for later pages.")
        }
        let query = (try args.optional("query") as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.utf8.count <= 256 else { throw MCPFailure("Use a search term up to 256 bytes.") }
        let visible: Bool = try args.optional("visibleOnly") ?? false, largest = try args.optional("order") as String? == "largest"
        let records = bodyRecords(in: part), owners = m.componentOwnership.bodies
        let components = Dictionary(uniqueKeysWithValues: m.components.map { ($0.id, $0.name) })
        let features = Dictionary(uniqueKeysWithValues: m.features.map { ($0.id, $0.name) })
        func component(_ id: CADID) -> CADID? { owners[id] ?? m.components.first?.id }
        let assembled = part.assembledBodies
        var matches = assembled.filter { body in
            guard let record = records[body.id], !visible || record.visible else { return false }
            if query.isEmpty { return true }
            let comp = component(body.id)
            return [record.name, body.id.description, features[body.version.featureId] ?? "",
                    body.version.featureId.description, record.appearance.rawValue,
                    comp.flatMap { components[$0] } ?? "", comp?.description ?? ""]
                .contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        if largest { matches.sort { $0.scene.properties.volume > $1.scene.properties.volume } }
        let rows: [Object] = matches.dropFirst(offset).prefix(limit).compactMap { body in
            guard let r = records[body.id] else { return nil }
            var row = bodySummary(body)
            row["name"] = r.name; row["feature"] = features[body.version.featureId]
            row["visible"] = r.visible; row["appearance"] = r.appearance.rawValue; row["densityKgM3"] = r.densityKgM3
            if let id = component(body.id) { row["componentID"] = id.description; row["component"] = components[id] }
            return row
        }
        let counts: [String: Int] = ["features": m.features.count, "parameters": m.parameters?.count ?? 0,
            "activeBodies": part.active.count, "assembledBodies": assembled.count, "components": m.components.count,
            "joints": m.assemblyJoints.count, "screwDrives": m.screwDrives.count, "configurations": m.configurations.count,
            "savedViews": m.savedCameraViews.count, "shopDrawings": m.shopDrawings.count]
        var result: Object = ["revision": m.revision, "documentID": m.documentId.description, "counts": counts,
                              "hasMotor": m.motorDrive != nil, "hasAssemblyDrawing": m.assemblyDrawing != nil,
                              "rebuildIssues": part.rebuildIssues, "matches": matches.count, "items": rows,
                              "savedRequirementCount": m.designRequirements?.count ?? 0]
        if try args.optional("workshop") == true {
            if let brief = m.workshop { result["workshop"] = try jsonObject(brief) }
            result["buildability"] = try jsonObject(WorkshopReport(part: part))
        }
        if offset < matches.count, offset + rows.count < matches.count { result["nextOffset"] = offset + rows.count }
        if let t = DesignMetrics(matches, records: records) {
            func vec(_ p: SIMD3<Double>) -> [Double] { [p.x, p.y, p.z] }
            var scope: Object = ["minimumMM": vec(t.minimum), "maximumMM": vec(t.maximum), "sizeMM": vec(t.size),
                                 "volumeMM3": t.volume, "missingDensityCount": t.missingDensityCount]
            scope["massGrams"] = t.massGrams
            result["scope"] = scope
        }
        return result
    }
}
