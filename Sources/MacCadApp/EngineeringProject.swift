import Foundation
import MacCadCore
import MacCadSketch

/// Dependencies are document identities. An automation handle is only an open session.
@MainActor
final class EngineeringProject {
    struct Edit: Codable {
        var designID: CADID?
        var parameter: String?
        var formula: ParameterFormula?
        var configurationID: CADID?
    }
    struct Stamp: Equatable {
        let session, design: CADID
        let evaluation: UUID
        let revision: UInt64
    }
    struct Member {
        let window: DocumentWindow
        let stamp: Stamp
        let name: String
        let original: PartEvaluation
        var id: CADID { stamp.design }
        var manifest: PartManifest { original.package.manifest }
        var sources: [CADID] { Self.dependencies(manifest) }
        static func dependencies(_ m: PartManifest) -> [CADID] {
            Set(m.linkedAssemblies.compactMap(\.assemblySource?.documentID) + m.dimensionLinks.map(\.sourceDocumentID)).sorted()
        }
        @MainActor init(_ window: DocumentWindow) {
            self.window = window
            let doc = window.sceneDocument
            original = doc.part
            name = doc.url?.deletingPathExtension().lastPathComponent ?? window.window?.title ?? "Untitled"
            stamp = Stamp(session: doc.projectHistory.sessionId, design: doc.part.package.manifest.documentId,
                          evaluation: doc.part.evaluationID, revision: doc.part.package.manifest.revision)
        }
    }
    struct Impact {
        let id: CADID
        let name: String
        let comparison: DesignComparison
        let checks: MacCadMCP.Object
        let drawingCount: Int
        let delta: ProjectDelta
    }
    struct Proposal {
        let id = CADID()
        let stamps: [Stamp]
        let updates: [CADID: PartHistory.Candidate]
        let impacts: [Impact]
        let volume: Double
        let issues: [String]
        var ready: Bool { !updates.isEmpty && issues.isEmpty }
    }
    var archives = [CADID: ProjectArchive.Session]()
    private var pending: Proposal?
    private var undo: (stamps: [Stamp], originals: [CADID: PartPackage])?

    static func graph(_ root: SceneDocument, in app: Application, extra: [CADID] = []) throws -> [Member] {
        let open = Dictionary(grouping: app.mcpWindows.map(Member.init), by: \.id)
        var seen = Set<CADID>(), visiting = Set<CADID>(), ordered = [Member]()
        func visit(_ id: CADID) throws {
            if seen.contains(id) { return }
            guard visiting.insert(id).inserted else { throw MCPFailure("Circular dependency at \(id).") }
            guard let matches = open[id], let node = matches.first else {
                throw MCPFailure("Open linked design \(id) before reviewing the project.")
            }
            guard matches.count == 1 else { throw MCPFailure("Multiple copies of \(node.name) are open. Close duplicates first.") }
            guard node.window.sceneDocument.canReviewDesign else { throw MCPFailure("Finish editing or saving \(node.name) first.") }
            for source in node.sources { try visit(source) }
            visiting.remove(id)
            seen.insert(id)
            ordered.append(node)
        }
        for extraID in extra { try visit(extraID) }
        try visit(root.part.package.manifest.documentId)
        return ordered
    }

    static func validate(_ stamps: [Stamp], in app: Application) throws {
        for stamp in stamps {
            let open = app.mcpWindows.filter { $0.sceneDocument.part.package.manifest.documentId == stamp.design }
            guard open.count == 1, let w = open.first, Member(w).stamp == stamp, w.sceneDocument.canReviewDesign else {
                throw MCPFailure("A project member closed, changed or is busy. Preview the entire project again.")
            }
        }
    }

    func prior(_ nodes: [Member]) throws -> [CADID: PartPackage] {
        guard let undo, undo.stamps == nodes.map(\.stamp) else {
            throw MCPFailure("No unchanged project transaction to roll back. Reopen a checkpoint to compare.")
        }
        return undo.originals
    }

    func stage(_ proposal: Proposal) { pending = proposal }
    func cancel(_ id: CADID) { if pending?.id == id { pending = nil } }

    func proposed(_ id: CADID, root: SceneDocument, design: CADID, in app: Application) throws -> (SceneDocument, MacCadMCP.InspectionSource) {
        guard let plan = pending, plan.id == id, plan.ready, plan.stamps.last?.session == root.projectHistory.sessionId,
              let candidate = plan.updates[design],
              let member = app.mcpWindows.first(where: { $0.sceneDocument.part.package.manifest.documentId == design }) else {
            throw MCPFailure("Select a changed design in a passing, staged proposal.")
        }
        try Self.validate(plan.stamps, in: app)
        let doc = member.sceneDocument
        let result = try doc.projectHistory.projectResult(candidate)
        let details: MacCadMCP.Object = ["designID": design.description, "proposalID": id.description]
        return (doc, MacCadMCP.InspectionSource(part: result, details: details) {
            try Self.validate(plan.stamps, in: app)
            guard self.pending?.id == id else { throw MCPFailure("The project proposal changed.") }
        })
    }

    func apply(_ id: CADID, root: SceneDocument, in app: Application) throws -> [Member] {
        guard let plan = pending, plan.id == id, plan.ready,
              plan.stamps.last?.session == root.projectHistory.sessionId else {
            throw MCPFailure("A passing preview for this project is required.")
        }
        try Self.validate(plan.stamps, in: app)
        let nodes = try Self.graph(root, in: app)
        guard nodes.map(\.stamp) == plan.stamps else { throw MCPFailure("The project dependencies changed.") }
        let changed = nodes.filter { plan.updates[$0.id] != nil }
        try PartHistory.commitProject(changed.compactMap { node in
            plan.updates[node.id].map { (node.window.sceneDocument.projectHistory, $0) }
        })
        pending = nil
        changed.forEach { $0.window.sceneDocument.didCommitProject() }
        let refreshed = nodes.map { Member($0.window) }
        undo = (refreshed.map(\.stamp), Dictionary(uniqueKeysWithValues: nodes.map { ($0.id, $0.original.package) }))
        return refreshed
    }

    private static func edit(_ manifest: inout PartManifest, changes: [Edit]) throws {
        let selected = changes.filter { $0.designID == nil || $0.designID == manifest.documentId }
        let configurations = selected.compactMap(\.configurationID)
        guard configurations.count <= 1 else { throw MCPFailure("Choose only one configuration per design.") }
        if let config = configurations.first { try manifest.applyConfiguration(config) }
        var definitions = manifest.parameters ?? [], assigned = Set<String>()
        for edit in selected {
            guard let name = edit.parameter, let formula = edit.formula,
                  let index = definitions.firstIndex(where: { $0.name == name }) else { continue }
            guard assigned.insert(name).inserted, !manifest.isParameterLocked(name) else {
                throw MCPFailure("Duplicate or locked parameter \(name). Edit its source instead.")
            }
            definitions[index] = .init(name: name, kind: definitions[index].kind, formula: formula)
        }
        if !assigned.isEmpty { manifest.setParameters(definitions) }
    }

    func preview(_ nodes: [Member], in app: Application, changes: [Edit] = [],
                 restoring: [CADID: PartPackage]? = nil, adopting: [CADID: PartPackage] = [:], drilling: [CADID: PartPackage] = [:], minimumMM: Double? = nil,
                 images: Bool = false) async throws -> Proposal {
        guard let root = nodes.last else { throw MCPFailure("Choose a project root.") }
        if let restoring {
            guard Set(restoring.keys) == Set(nodes.map(\.id)), changes.isEmpty else {
                throw MCPFailure("Restore requires the same set of project documents and no new changes.")
            }
        }
        for edit in changes {
            let targets = nodes.filter { edit.designID == nil || edit.designID == $0.id }
            if let name = edit.parameter, edit.formula != nil, edit.configurationID == nil {
                let kinds = targets.compactMap { $0.manifest.parameters?.first { $0.name == name }?.kind }
                guard !kinds.isEmpty, kinds.allSatisfy({ $0 == kinds.first }) else {
                    throw MCPFailure("Unknown or incompatible parameter \(name). Specify a designID.")
                }
            } else if edit.configurationID == nil || edit.designID == nil || targets.isEmpty || edit.parameter != nil || edit.formula != nil {
                throw MCPFailure("Specify parameter and formula, or designID and configurationID.")
            }
        }
        var results = [CADID: PartEvaluation](), updates = [CADID: PartHistory.Candidate]()
        var impacts = [Impact](), issues = [String]()
        for node in nodes {
            try Task.checkCancellation()
            let doc = node.window.sceneDocument
            var package = restoring?[node.id] ?? adopting[node.id] ?? drilling[node.id] ?? node.original.package
            let dependencies = Member.dependencies(package.manifest)
            guard dependencies.allSatisfy({ results[$0] != nil }) else {
                throw MCPFailure("The checkpoint changed the dependency order of \(node.name).")
            }
            try Self.edit(&package.manifest, changes: changes)
            let dimensions = package.manifest.dimensionLinks
            if !dimensions.isEmpty {
                try package.manifest.updateDimensionLinks(try dimensions.compactMap { link in
                    guard let source = results[link.sourceDocumentID] else { return nil }
                    return try link.refreshed(from: source)
                })
            }
            let links = package.manifest.linkedAssemblies.compactMap(\.assemblySource)
            for id in dependencies {
                guard let source = results[id], links.contains(where: {
                    $0.documentID == id && ($0.revision != source.package.manifest.revision || restoring != nil || adopting[node.id] != nil || updates[id] != nil)
                }) else { continue }
                package = try await package.updatingAssembly(.refresh(feature: nil), source: source, using: doc.geometry)
            }
            let result: PartEvaluation
            if package.manifest != node.manifest || package.geometry != node.original.package.geometry {
                let candidate = try await doc.projectHistory.prepareParameterEdit(package)
                result = try doc.projectHistory.projectResult(candidate)
                updates[node.id] = candidate
            } else { result = node.original }
            results[node.id] = result
            if !result.rebuildIssues.isEmpty { issues.append("\(node.name) needs repair.") }
            var checks: MacCadMCP.Object = [:]
            // Enforce both the accepted contract and the proposed one when restoring a branch.
            for manifest in [node.manifest, result.package.manifest] where manifest.designRequirements != nil {
                if !checks.isEmpty && node.manifest.designRequirements == result.package.manifest.designRequirements { break }
                let requirements = try MacCadMCP.requirements(.init(values: ["requirements": "saved"]), in: manifest)
                let report = try await MacCadMCP.regression(requirements, on: result, geometry: doc.geometry)
                checks[checks.isEmpty ? "accepted" : "proposed"] = report
                if report["passed"] as? Bool != true {
                    let failed = (report["failed"] as? [String] ?? []).joined(separator: ", ")
                    issues.append("\(node.name) failed saved requirements. \(failed)")
                }
            }
            if node.id == root.id, let minimumMM {
                let report = try await AssemblyInterference.check(bodies: result.assembledBodies,
                    moving: Set(result.active.keys), minimumClearance: minimumMM, using: doc.geometry)
                checks["clearance"] = ["minimumMM": minimumMM, "overlaps": report.overlaps.count,
                                       "shortfalls": report.shortfalls.count, "unverified": report.issues.count] as MacCadMCP.Object
                if !report.isComplete || report.hasViolation { issues.append("Root clearance failed or could not be verified.") }
            }
            let show = images && (node.id == root.id || (updates[node.id] != nil && impacts.count < 2))
            let comparison = try await DesignComparison.build(node.original, result, show)
            let m = result.package.manifest
            impacts.append(.init(id: node.id, name: node.name, comparison: comparison, checks: checks,
                                 drawingCount: m.shopDrawings.count + (m.assemblyDrawing == nil ? 0 : 1),
                                 delta: ProjectDelta(from: node.original, to: result, report: comparison.report)))
        }
        try Self.validate(nodes.map(\.stamp), in: app)
        return Proposal(stamps: nodes.map(\.stamp), updates: updates, impacts: impacts,
                        volume: impacts.last?.comparison.report.current.volumeMM3 ?? 0, issues: issues)
    }
}

/// Display costs reflect the current tessellation, never a change in the solids.
struct ProjectDisplay: Encodable {
    struct Item: Encodable, Identifiable {
        let id: CADID, name: String, triangles: Int, extentMM: Double
    }
    let components: Int, definitions: Int, sharedOccurrences: Int
    let bodies: Int, triangles: Int, mostDetailed: [Item]
    let retained: [CADID], retainedTriangles: Int

    init(_ part: PartEvaluation, minimumSizeMM: Double, every: Int = 1) throws {
        guard (1...10_000).contains(every) else { throw MCPFailure("Choose a display interval from 1 through 10,000.") }
        guard minimumSizeMM.isFinite, minimumSizeMM >= 0 else { throw MCPFailure("Use a nonnegative display size.") }
        components = max(part.package.manifest.components.count, 1)
        definitions = Set(part.bodies.map { ObjectIdentifier($0.scene.solid) }).count
        sharedOccurrences = part.active.count - definitions
        let names = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0.name) })
        let items = part.visibleAssembledBodies.map { body -> Item in
            let bounds = body.scene.properties
            let extent = bounds.maximum - bounds.minimum
            return Item(id: body.id, name: names[body.id] ?? body.id.description,
                        triangles: body.scene.mesh.indices.count / 3, extentMM: extent.max())
        }
        bodies = items.count
        triangles = items.reduce(0) { $0 + $1.triangles }
        mostDetailed = Array(items.sorted { $0.triangles == $1.triangles ? $0.id < $1.id : $0.triangles > $1.triangles }.prefix(10))
        // Sample whole repeated components in placement order. Never drop unique parts by stride.
        var skipped = Set<CADID>()
        if every > 1 {
            let manifest = part.package.manifest
            var ordinal = [CADID: Int](), chosen = [CADID: Bool]()
            for feature in manifest.features {
                guard let family = feature.instanceFamily, let id = feature.componentID else { continue }
                if chosen[id] == nil {
                    chosen[id] = ordinal[family, default: 0].isMultiple(of: every)
                    ordinal[family, default: 0] += 1
                }
                if chosen[id] == false { skipped.formUnion(feature.outputs.map(\.bodyId)) }
            }
        }
        let kept = items.filter { $0.extentMM >= minimumSizeMM && !skipped.contains($0.id) }
        retained = kept.map(\.id)
        retainedTriangles = kept.reduce(0) { $0 + $1.triangles }
    }

    @MainActor func simplify(_ doc: SceneDocument) throws {
        let ids = Set(retained)
        guard !ids.isEmpty, doc.canReviewDesign, doc.isolationCandidates(in: ids).ids == ids,
              !doc.isShowingExplodedView else {
            throw MCPFailure("Keep at least one visible body. Exit Exploded View and restore hidden components first.")
        }
        doc.isolateBodies(ids)
    }
}

/// Compare by design identity, including changes that have no net volume effect.
struct ProjectDelta: Encodable, Sendable {
    struct Line: Encodable, Identifiable, Sendable {
        let id: CADID
        let name: String
        let previous, proposed: Int
        let volumeChangeMM3: Double
        let modified: Bool
    }
    let parts: [Line]
    let reviewSheets: [String]
    let complete: Bool

    init(from old: PartEvaluation, to new: PartEvaluation, report: DesignComparison.Report) {
        let left = PartsList.build(from: old), right = PartsList.build(from: new)
        complete = left.isComplete && right.isComplete
        let prior = Dictionary(grouping: left.rows, by: { $0.design.bodyId })
        let next = Dictionary(grouping: right.rows, by: { $0.design.bodyId })
        let changed = Set(report.changes.filter { $0.reasons != ["Moved"] }.map(\.id))
        parts = Set(prior.keys).union(next.keys).sorted().compactMap { id in
            let a = prior[id] ?? [], b = next[id] ?? []
            let x = a.reduce(0) { $0 + $1.quantity }, y = b.reduce(0) { $0 + $1.quantity }
            let edited = (a + b).contains { !changed.isDisjoint(with: $0.memberIDs) }
            guard x != y || edited || a != b else { return nil }
            func volume(_ rows: [PartsList.Row]) -> Double {
                rows.reduce(0.0) { $0 + Double($1.quantity) * $1.unitVolumeMM3 }
            }
            return Line(id: id, name: b.first?.name ?? a.first?.name ?? id.description,
                        previous: x, proposed: y, volumeChangeMM3: volume(b) - volume(a), modified: edited)
        }
        let a = old.package.manifest, b = new.package.manifest
        let affected = Set(report.changes.map(\.id))
        let layouts = Set((a.shopDrawings + b.shopDrawings).map(\.bodyID))
        var sheets = layouts.sorted().filter { id in
            affected.contains(id) || a.shopDrawings.first(where: { $0.bodyID == id }) != b.shopDrawings.first(where: { $0.bodyID == id })
        }.map(\.description)
        if a.assemblyDrawing != b.assemblyDrawing || (b.assemblyDrawing != nil && !affected.isEmpty) {
            sheets.insert("assembly", at: 0)
        }
        reviewSheets = sheets
    }
}

extension EngineeringProject.Member {
    /// Dependency closure is source-first, so one pass is sufficient.
    func downstream(in nodes: [Self]) -> [Self] {
        var reached: Set<CADID> = [id]
        return nodes.filter { candidate in
            guard !reached.isDisjoint(with: candidate.sources) else { return false }
            reached.insert(candidate.id)
            return true
        }
    }
}

/// Each station gets a persistent component. All its bodies refer to the same
/// definition-space source versions, so moving one station never moves the others.
struct ComponentArray: Codable {
    var bodies: [CADID]
    var name: String
    var columns: Int
    var rows: Int
    var columnMM: Double
    var rowMM: Double
    var centerMM: SIMD3<Double>?

    func package(in part: PartEvaluation) throws -> PartPackage {
        var result = part.package
        var components = result.manifest.components
        if components.isEmpty { components = [PartComponent(name: PartComponent.rootName)] }
        guard (1...10_000).contains(rows), (1...10_000).contains(columns),
              rows * columns > 1, components.count + rows * columns - 1 <= PartComponent.maximumCount,
              !bodies.isEmpty, Set(bodies).count == bodies.count, bodies.count <= 10_000 / (rows * columns),
              columnMM.isFinite, rowMM.isFinite else {
            throw MCPFailure("Select distinct source bodies. Include the seed in a grid of 2–10,000 positions and at most 10,000 resulting solids.")
        }
        let prefix = try PartComponent.validatedName(name)
        let records = Dictionary(uniqueKeysWithValues: result.manifest.bodies.map { ($0.id, $0) })
        let owners = result.manifest.componentOwnership.bodies
        let owner = owners[bodies[0]]
        let pose = result.manifest.componentPlacement(owner)
        let seed = try bodies.map { id -> (BodyRecord, BodyVersion) in
            guard let record = records[id], let version = part.active[id], owners[id] == owner else {
                throw MCPFailure("Use active solids from one source component.")
            }
            return (record, version)
        }
        if let centerMM {
            guard rows == 1, pose.rotation.x == 0, pose.rotation.y == 0,
                  centerMM.indices.allSatisfy({ centerMM[$0].isFinite }) else {
                throw MCPFailure("A rotary array uses one row around world Z with an untilted source.")
            }
        } else if columns > 1 && abs(columnMM) < 0.001 || rows > 1 && abs(rowMM) < 0.001 {
            throw MCPFailure("Set a nonzero pitch of at least 0.001 mm for each repeated direction.")
        }
        // A partial selection of a purchased unit is not a second complete unit.
        let selected = Set(bodies)
        let partialGroups = Set(records.values.compactMap { body in
            part.active[body.id] != nil && !selected.contains(body.id) ? body.procurement?.group : nil
        })
        let family = CADID()
        for index in 1..<(columns * rows) {
            try Task.checkCancellation()
            let placement: ComponentPlacement
            if let centerMM {
                let t = 2 * Double.pi * Double(index) / Double(columns)
                let p = pose.translation - centerMM
                let translation = centerMM + SIMD3(p.x*cos(t) - p.y*sin(t), p.y*cos(t) + p.x*sin(t), p.z)
                placement = .init(translation: translation, rotation: SIMD3(0,0,(pose.rotation.z+t).remainder(dividingBy: 2 * .pi)))
            } else {
                let offset = SIMD3(Double(index % columns) * columnMM, Double(index / columns) * rowMM, 0)
                placement = .init(translation: pose.translation + offset, rotation: pose.rotation)
            }
            try placement.validate()
            let label = "\(prefix) \(index + 1)"
            let component = PartComponent(name: try PartComponent.validatedName(label), placement: placement)
            components.append(component)
            var purchaseGroups = [String: String]()
            for (record, source) in seed {
                let body = CADID()
                let output = FeatureOutput(body, .create, Feature.bodyInstanceOutputKey(for: record.id))
                var feature = Feature(.bodyInstance(.init()), inputs: [.target(source)], name: label,
                                      outputs: [output], componentID: component.id)
                feature.instanceFamily = family
                result.manifest.features.append(feature)
                var occurrence = BodyRecord(id: body, name: record.name, visible: record.visible,
                                            appearance: record.appearance, densityKgM3: record.densityKgM3)
                occurrence.faceFinishes = record.faceFinishes
                if let info = record.procurement, info.group.map(partialGroups.contains) != true {
                    occurrence.procurement = info.copied(remapping: &purchaseGroups)
                }
                result.manifest.bodies.append(occurrence)
            }
        }
        result.manifest.components = components
        return result
    }
}

extension EngineeringProject {
    struct Trial: Encodable {
        let fraction, value: Double
        let passed: Bool
        let issues: [String]
        let changedDesigns, changedBodies, sheetsToReview: Int
        let volumeDeltaMM3: Double?
    }

    struct Regression: Encodable {
        let designID: CADID
        let parameter: String
        let kind: ParameterKind
        let trials: [Trial]
        let selected: Edit?
        var targetPassed: Bool { trials.first { $0.fraction == 1 }?.passed == true }
    }

    /// Test the requested edit first. If it fails, find the furthest passing sample on a
    /// coarse grid, then bisect its upper interval. Each trial starts from the same graph.
    func regress(_ nodes: [Member], in app: Application, change: Edit, minimumMM: Double?,
                 refinements: Int = 4) async throws -> Regression {
        guard (0...8).contains(refinements), let name = change.parameter, change.configurationID == nil,
              change.formula != nil, let node = nodes.first(where: { $0.id == (change.designID ?? nodes.last?.id) }),
              let parameter = node.manifest.parameters?.first(where: { $0.name == name }),
              let initial = try node.manifest.parameterValues()[name]?.value else {
            throw MCPFailure("Select one numeric parameter on an open design and 0–8 refinements.")
        }
        var target = change
        target.designID = node.id
        var edited = node.manifest
        try Self.edit(&edited, changes: [target])
        guard let value = try edited.parameterValues()[name]?.value, value != initial, (value-initial).isFinite else {
            throw MCPFailure("Choose a target different from the current value.")
        }
        let stamps = nodes.map(\.stamp)
        var trials = [Trial]()
        func attempt(_ fraction: Double) async throws -> Edit? {
            try Task.checkCancellation()
            try Self.validate(stamps, in: app)
            var edit = target
            let number = fraction == 1 ? value : initial + (value - initial) * fraction
            if fraction < 1 {
                edit.formula = try parameter.formula.adjusted(from: initial, to: number, as: parameter.kind)
            }
            do {
                let plan = try await preview(nodes, in: app, changes: fraction == 0 ? [] : [edit], minimumMM: minimumMM)
                let report = plan.impacts.last?.comparison.report
                var issues = plan.issues
                if fraction > 0 && plan.updates[node.id] == nil { issues.append("Parameter did not change.") }
                trials.append(Trial(fraction: fraction, value: number, passed: issues.isEmpty, issues: issues,
                    changedDesigns: plan.updates.count, changedBodies: report?.changes.count ?? 0,
                    sheetsToReview: plan.impacts.reduce(0) { $0 + $1.delta.reviewSheets.count },
                    volumeDeltaMM3: report.map { $0.current.volumeMM3 - $0.snapshot.volumeMM3 }))
                return issues.isEmpty ? edit : nil
            } catch {
                try Task.checkCancellation()
                try Self.validate(stamps, in: app)
                trials.append(Trial(fraction: fraction, value: number, passed: false, issues: [error.localizedDescription],
                                   changedDesigns: 0, changedBodies: 0, sheetsToReview: 0, volumeDeltaMM3: nil))
                return nil
            }
        }
        let baseline = try await attempt(0)
        var selected = try await attempt(1)
        if selected == nil {
            var lo = 0.0, hi = 1.0
            for fraction in [0.75, 0.5, 0.25] {
                if let proposal = try await attempt(fraction) {
                    lo = fraction
                    selected = proposal
                    break
                }
                hi = fraction
            }
            if baseline != nil || selected != nil {
                for _ in 0..<refinements {
                    let mid = (lo + hi) / 2
                    if let proposal = try await attempt(mid) {
                        lo = mid
                        selected = proposal
                    } else { hi = mid }
                }
            }
        }
        return Regression(designID: node.id, parameter: name, kind: parameter.kind, trials: trials, selected: selected)
    }
}
