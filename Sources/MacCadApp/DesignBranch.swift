import Foundation
import MacCadCore
import MacCadPersistence
import MacCadSketch

/// Three-way merge on the native manifest wire format. Feature recipes and
/// payloads are indivisible. Never splice two edits into a single sketch or
/// reorder a dependency to make a conflicting edit appear to work.
enum DesignBranch {
    typealias Object = [String: Any]

    private static func same(_ a: Any?, _ b: Any?) throws -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return try JSONSerialization.data(withJSONObject: a, options: [.sortedKeys, .fragmentsAllowed]) ==
            JSONSerialization.data(withJSONObject: b, options: [.sortedKeys, .fragmentsAllowed])
    }

    private static func choose(_ ancestor: Any?, _ current: Any?, _ incoming: Any?, path: String) throws -> Any? {
        if try same(incoming, ancestor) || same(incoming, current) { return current }
        if try same(current, ancestor) { return incoming }
        throw MCPFailure("Conflict in \(path). Both branches changed this record. Compare their revisions and resolve it before merging.")
    }

    /// Preserve the order of surviving baseline records. Independent insertions
    /// at a shared anchor follow the live entries. Native validation still runs.
    private static func records(_ ancestor: [Object], _ current: [Object], _ incoming: [Object],
                                key: String, path: String) throws -> [Object] {
        func index(_ values: [Object]) throws -> ([String], [String: Object]) {
            var ids = [String](), table = [String: Object]()
            for item in values {
                guard let id = item[key] as? String, table[id] == nil else {
                    throw MCPFailure("Ambiguous identity in \(path). Restore the snapshot as a copy.")
                }
                ids.append(id)
                table[id] = item
            }
            return (ids, table)
        }
        let (oldOrder, old) = try index(ancestor)
        let (left, local) = try index(current)
        let (right, remote) = try index(incoming)
        let shared = Set(oldOrder).intersection(left).intersection(right)
        let base = oldOrder.filter(shared.contains)
        let live = left.filter(shared.contains)
        let branch = right.filter(shared.contains)
        guard live == base && branch == base else {
            throw MCPFailure("Concurrent order changes in \(path). Recover the snapshot as a copy to inspect the dependency order.")
        }
        var merged = [String: Object]()
        for id in Set(oldOrder + left + right).sorted() {
            try Task.checkCancellation()
            let label = (local[id]?["name"] ?? remote[id]?["name"]) as? String ?? id
            merged[id] = try choose(old[id], local[id], remote[id], path: path + " · " + label) as? Object
        }
        var inserts = [String: [String]](), pending = [String]()
        for id in right {
            if local[id] != nil && merged[id] != nil {
                inserts[id] = pending
                pending = []
            } else if merged[id] != nil { pending.append(id) }
        }
        let order = left.flatMap { (inserts[$0] ?? []) + [$0] } + pending
        return order.compactMap { merged[$0] }
    }

    static func merge(base: PartPackage, live: PartPackage, branch: PartPackage) throws -> PartPackage {
        guard live.manifest.documentId == base.manifest.documentId,
              branch.manifest.documentId == live.manifest.documentId else {
            throw MCPFailure("Select a branch and parent belonging to this design.")
        }
        func object(_ package: PartPackage) throws -> Object {
            let data = try JSONEncoder().encode(package.manifest)
            guard let value = try JSONSerialization.jsonObject(with: data) as? Object else {
                throw MCPFailure("Unable to read this snapshot.")
            }
            return value
        }
        let ancestor = try object(base), current = try object(live), incoming = try object(branch)
        var next = current
        let keyed = ["features": "id", "bodies": "id", "parameters": "name", "components": "id",
                     "shopDrawings": "bodyID", "savedCameraViews": "id", "assemblyJoints": "id",
                     "screwDrives": "id", "configurations": "id"]
        for field in Set(ancestor.keys).union(current.keys).union(incoming.keys).sorted() {
            try Task.checkCancellation()
            // Checks are taken from the receiving design. An incoming branch
            // cannot silently relax its own admission criteria or change locks.
            if ["documentId", "revision", "writtenWithOCCT", "schemaVersion", "designRequirements", "lockedParameterIds"].contains(field) { continue }
            let a = ancestor[field], b = current[field], c = incoming[field]
            if try same(a, c) || same(b, c) { continue }
            if try same(a, b) { next[field] = c; continue }
            if let key = keyed[field] {
                let values = try records(a as? [Object] ?? [], b as? [Object] ?? [], c as? [Object] ?? [],
                                         key: key, path: field)
                if values.isEmpty && !["features", "bodies"].contains(field) { next[field] = nil }
                else { next[field] = values }
            } else if field == "parameterIdentities" || field == "sketchVisibility" {
                let start = a as? Object ?? [:], local = b as? Object ?? [:], remote = c as? Object ?? [:]
                var combined = local
                for id in Set(start.keys).union(remote.keys) {
                    combined[id] = try choose(start[id], local[id], remote[id], path: field + " · " + id)
                }
                next[field] = combined
            } else {
                throw MCPFailure("Both branches changed \(field). Resolve that conflict before merging.")
            }
        }
        let data = try JSONSerialization.data(withJSONObject: next)
        guard data.count <= PartManifest.maximumManifestBytes else { throw MCPFailure("Merged design exceeds the document size limit.") }
        let manifest = try JSONDecoder().decode(PartManifest.self, from: data)
        var payloads = live.geometry
        for key in Set(base.geometry.keys).union(branch.geometry.keys) {
            let a = base.geometry[key], b = live.geometry[key], c = branch.geometry[key]
            if a == c || b == c { continue }
            guard b == a else { throw MCPFailure("Conflicting imported geometry in \(key).") }
            payloads[key] = c
        }
        try manifest.validate()
        return PartPackage(manifest: manifest, geometry: payloads)
    }
}

extension MacCadMCP {
    /// Always evaluate the receiving design's requirements, so a branch cannot
    /// erase an inconvenient test from its own baseline and declare success.
    static func regression(_ requirements: DesignRequirements, on part: PartEvaluation,
                           geometry: GeometryService) async throws -> Object {
        let source = InspectionSource(part: part, details: [:]) { try Task.checkCancellation() }
        let report = try await requirements.evaluate(source, geometry: geometry, requirePass: false, detail: .study)
        return ["passed": report.failed.isEmpty && part.rebuildIssues.isEmpty, "failed": report.failed,
                "rebuildIssues": part.rebuildIssues, "results": report.rows]
    }

    func mergeBranch(_ args: Arguments, history: PartHistory, geometry: GeometryService) async throws -> Object {
        let live = history.current
        let docID = live.package.manifest.documentId
        let id: CADID = try args.required("snapshotID")
        let store = application.designHistory
        let entries = try await store.list(docID)
        guard let entry = entries.first(where: { $0.id == id }), let parent = entry.parent else {
            throw MCPFailure("Choose a branch with a saved parent.")
        }
        let ancestor = try await store.load(parent, in: docID)
        let branch = try await store.load(id, in: docID)
        let package = try DesignBranch.merge(base: ancestor, live: live.package, branch: branch)
        let candidate = try await history.prepareParameterEdit(package)
        try history.acceptModelingPlanStep(candidate)
        let merged = history.current
        var result: Object = ["snapshotID": id.description, "parentID": parent.description]
        if live.package.manifest.designRequirements != nil {
            let checks = try Self.requirements(.init(values: ["requirements": "saved"]), in: live.package.manifest)
            let report = try await Self.regression(checks, on: merged, geometry: geometry)
            guard report["passed"] as? Bool == true else {
                let failures = report["failed"] as? [String] ?? []
                throw MCPFailure("Merge failed the current design checks. " + failures.joined(separator: ", "))
            }
            result["checks"] = checks.names
        }
        return result
    }
}
