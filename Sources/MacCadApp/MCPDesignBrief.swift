import Foundation
import MacCadCore
import MacCadSketch
import simd

/// Aggregate the assembled solids in world coordinates. Explicit scopes keep
/// hidden construction parts from silently changing a design objective.
struct DesignMetrics {
    let minimum, maximum: SIMD3<Double>
    let volume: Double
    let massGrams: Double?
    let missingDensityCount: Int
    var size: SIMD3<Double> { maximum - minimum }

    init?(_ bodies: [EvaluatedBody], records: [CADID: BodyRecord]) {
        guard let first = bodies.first else { return nil }
        var low = first.scene.properties.minimum, high = first.scene.properties.maximum
        var sum = 0.0, mass = 0.0, missing = 0
        for body in bodies {
            let p = body.scene.properties
            low = simd_min(low, p.minimum)
            high = simd_max(high, p.maximum)
            sum += p.volume
            if let density = records[body.id]?.densityKgM3 {
                mass += p.volume * 1e-6 * density
            } else { missing += 1 }
        }
        minimum = low
        maximum = high
        volume = sum
        missingDensityCount = missing
        massGrams = missing == 0 && mass.isFinite ? mass : nil
    }
}

extension MacCadMCP {
    static let briefTool = tool("design_brief", "Inspect the committed design without loading the manifest. Search body names, IDs, component names, generating feature names and appearance by substring. Results include hidden bodies by default. Page with offset and revision. Scope totals cover all matches, including hidden bodies unless visibleOnly. Volume sums occurrences. Mass requires saved densities.",
        ["query": string, "visibleOnly": boolean, "order": choice(["model", "largest"]),
         "offset": integer, "limit": ["type": "integer", "minimum": 1.0, "maximum": 50.0] as Object,
         "revision": integer], readOnly: true)

    func compactSummary(_ window: DocumentWindow) -> Object {
        let doc = window.sceneDocument
        let m = doc.part.package.manifest
        return ["id": window.automationID, "documentID": m.documentId.description,
                "revision": m.revision, "path": doc.url.map { $0.path as Any } ?? NSNull(),
                "dirty": doc.dirty, "editing": doc.editing, "activeBodyCount": doc.part.active.count,
                "featureCount": m.features.count, "parameterCount": m.parameters?.count ?? 0,
                "rebuildIssues": doc.part.rebuildIssues]
    }

    static func designBrief(_ args: Arguments, part: PartEvaluation) throws -> Object {
        let m = part.package.manifest
        let offset: Int = try args.optional("offset") ?? 0
        let limit: Int = try args.optional("limit") ?? 8
        let revision: UInt64? = try args.optional("revision")
        guard offset >= 0, (1...50).contains(limit) else { throw MCPFailure("Choose a valid page of 1–50 bodies.") }
        guard (offset == 0 || revision != nil), revision == nil || revision == m.revision else {
            throw MCPFailure("Start at offset zero and use the returned revision for later pages.")
        }
        let query = (try args.optional("query") as String? ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.utf8.count <= 256 else { throw MCPFailure("Use a search term up to 256 bytes.") }
        let visible: Bool = try args.optional("visibleOnly") ?? false
        let largest = try args.optional("order") as String? == "largest"
        let records = Dictionary(uniqueKeysWithValues: m.bodies.map { ($0.id, $0) })
        let owners = m.componentOwnership.bodies
        let components = Dictionary(uniqueKeysWithValues: m.components.map { ($0.id, $0.name) })
        let features = Dictionary(uniqueKeysWithValues: m.features.map { ($0.id, $0.name) })
        func component(_ id: CADID) -> CADID? { owners[id] ?? m.components.first?.id }
        let assembled = part.assembledBodies
        var matches = assembled.filter { body in
            guard let record = records[body.id], !visible || record.visible else { return false }
            if query.isEmpty { return true }
            let fields = [record.name, body.id.description, features[body.version.featureId] ?? "",
                          body.version.featureId.description, record.appearance.rawValue,
                          component(body.id).flatMap { components[$0] } ?? "", component(body.id)?.description ?? ""]
            return fields.contains { $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil }
        }
        if largest { matches.sort { $0.scene.properties.volume > $1.scene.properties.volume } }
        let page = matches.dropFirst(offset).prefix(limit)
        let rows: [Object] = page.compactMap { body in
            guard let record = records[body.id] else { return nil }
            var row = bodySummary(body)
            row["name"] = record.name
            row["feature"] = features[body.version.featureId]
            row["visible"] = record.visible
            row["appearance"] = record.appearance.rawValue
            row["densityKgM3"] = record.densityKgM3
            if let id = component(body.id) {
                row["componentID"] = id.description
                row["component"] = components[id]
            }
            return row
        }
        let counts: [String: Int] = ["features": m.features.count, "parameters": m.parameters?.count ?? 0,
            "activeBodies": part.active.count, "assembledBodies": assembled.count, "components": m.components.count,
            "joints": m.assemblyJoints.count, "screwDrives": m.screwDrives.count, "configurations": m.configurations.count,
            "savedViews": m.savedCameraViews.count, "shopDrawings": m.shopDrawings.count]
        var result: Object = ["revision": m.revision, "documentID": m.documentId.description, "counts": counts,
                              "hasMotor": m.motorDrive != nil, "hasAssemblyDrawing": m.assemblyDrawing != nil,
                              "rebuildIssues": part.rebuildIssues, "matches": matches.count, "items": rows]
        result["savedRequirementCount"] = m.designRequirements?.count ?? 0
        if offset < matches.count, offset + rows.count < matches.count { result["nextOffset"] = offset + rows.count }
        if let totals = DesignMetrics(matches, records: records) {
            var scope: Object = ["minimumMM": [totals.minimum.x, totals.minimum.y, totals.minimum.z],
                                 "maximumMM": [totals.maximum.x, totals.maximum.y, totals.maximum.z],
                                 "sizeMM": [totals.size.x, totals.size.y, totals.size.z], "volumeMM3": totals.volume,
                                 "missingDensityCount": totals.missingDensityCount]
            scope["massGrams"] = totals.massGrams
            result["scope"] = scope
        }
        return result
    }
}
