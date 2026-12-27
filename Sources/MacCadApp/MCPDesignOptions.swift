import simd
import SwiftUI
import MacCadCore
import MacCadSketch

/// Retain the proposed edits, never meshes or a prepared candidate. Only an
/// option that passed against the live revision can enter the native preview.
@MainActor final class DesignOptionReview {
    typealias Object = MacCadMCP.Object
    // Use a single load case for every rebuild. Appearance is independent of the alloy.
    struct LoadCase: Codable, Sendable {
        enum Alloy: String, CaseIterable, Codable, Sendable {
            case aluminum, steel, titanium
            var material: StructuralStudy.Material {
                switch self {
                case .aluminum: .aluminum
                case .steel: .steel
                case .titanium: .titanium
                }
            }
        }
        let body: CADID
        let alloy: Alloy
        let fixedAxis: Int
        let forceN: SIMD3<Double>
        var divisions: Int? = nil

        func estimate(_ bodies: [EvaluatedBody]) async throws -> Object {
            guard let scene = bodies.first(where: { $0.id == body })?.scene else {
                throw MCPFailure("Choose one visible body for the strength comparison.")
            }
            let result = try await MacCadMCP.runDetached {
                try StructuralStudy.solve(scene, axis: fixedAxis, fixedMax: false,
                                          forceN: forceN, material: alloy.material, divisions: divisions ?? 14)
            }
            return ["body": body.description, "alloy": alloy.rawValue, "fixedMinAxis": fixedAxis,
                    "forceN": [forceN.x, forceN.y, forceN.z], "divisions": result.divisions,
                    "maxStressMPa": result.maxStressMPa, "maxDisplacementMM": result.maxDisplacementMM,
                    "relativeResidual": result.relativeResidual, "volumeError": result.volumeError]
        }
    }
    private let loadCase: LoadCase?

    struct Option: Codable {
        struct Dimension: Codable { let name: String; let value: Double }
        struct Finish: Codable {
            let from: BodyAppearancePreset?
            let bodies: [CADID]?
            let appearance: BodyAppearancePreset
        }
        let name: String
        let dimensions: [Dimension]?
        let finishes: [Finish]?

        @MainActor func edit(_ base: PartEvaluation) throws -> (manifest: PartManifest, details: Object) {
            var manifest = base.package.manifest
            var details: Object = [:]
            if let dimensions {
                let axes = dimensions.map { DesignStudy.Axis(name: $0.name, values: [$0.value]) }
                let values = try DesignStudy.combinations(axes, in: manifest, maxAxes: 8)
                manifest = try DesignStudy.adjusted(manifest, axes: axes, values: values[0])
                details["dimensions"] = Dictionary(uniqueKeysWithValues: dimensions.map { ($0.name, $0.value) })
            }
            // Resolve every selector on the same original palette so a
            // brass-to-steel and steel-to-brass exchange is order independent.
            let records = base.package.manifest.bodies
            var edits: [CADID: BodyAppearancePreset] = [:], changes: [Object] = []
            for rule in finishes ?? [] {
                let targets: [CADID]
                if let from = rule.from, rule.bodies == nil {
                    targets = records.compactMap { $0.appearance == from && base.active[$0.id] != nil ? $0.id : nil }
                } else if let ids = rule.bodies, rule.from == nil {
                    targets = ids
                } else { throw MCPFailure("Choose either a source finish or explicit body IDs per finish change.") }
                guard !targets.isEmpty else { throw MCPFailure("No active bodies match the source finish.") }
                for id in targets {
                    guard base.active[id] != nil, edits[id] == nil else {
                        throw MCPFailure("Use active bodies only and match each body at most once.")
                    }
                    edits[id] = rule.appearance
                }
                var change: Object = ["appearance": rule.appearance.rawValue, "count": targets.count]
                if case .custom(let source) = rule.from { change["sourceHex"] = source.hex }
                else { change["from"] = rule.from?.rawValue }
                change["bodies"] = rule.bodies?.map(\.description)
                changes.append(change)
            }
            var changed = 0
            for i in manifest.bodies.indices {
                let body = manifest.bodies[i]
                if let finish = edits[body.id], finish != body.appearance {
                    manifest.bodies[i].appearance = finish
                    changed += 1
                }
            }
            guard changed > 0 || manifest != base.package.manifest else { throw MCPFailure("This option leaves the design unchanged.") }
            details["finishes"] = changes
            details["recoloredBodies"] = changed
            return (manifest, details)
        }

        /// Group repeated polished custom finishes with similar metalwork.
        /// Keep transparent covers, rubber and individual accents intact.
        static let names = ["Midnight", "Glacier", "Ember", "Regatta", "Foundry"]

        static func palettes(_ part: PartEvaluation, count: Int = 3) -> [Option] {
            var groups: [[BodyAppearancePreset]] = [
                [.default, .steel, .brushedTitanium, .aluminum, .brushedAluminum, .polishedSteel, .polishedChrome, .turnedAluminum, .groundSteel, .turnedSteel, .knurledSteel],
                [.brass, .turnedBrass, .polishedGold, .agedBrass, .copper, .satinBronze, .brushedBronze, .knurledBrass, .engravedBrass],
                [.walnut, .oak, .mahogany, .marineVarnish],
                [.anodizedBlue, .anodizedRed, .cobaltMetallic, .racingEnamel, .rossoMetallic, .plastic],
                [.ceramicIvory, .pearlWhite],
                [.anodizedBlack, .castIron]
            ]
            let active = part.package.manifest.bodies.compactMap { part.active[$0.id] == nil ? nil : $0.appearance }
            let counts = Dictionary(grouping: active, by: { $0 })
            var classified = Set<BodyAppearancePreset>()
            for source in active {
                guard case .custom(let finish) = source, finish.texture == .polished,
                      (counts[source]?.count ?? 0) >= 3, classified.count < 12, classified.insert(source).inserted,
                      let rgb = try? OpaqueSRGB(hex: finish.hex) else { continue }
                if finish.metallic >= 0.65 {
                    groups[rgb.red > rgb.blue ? 1 : 0].append(source)
                } else if max(rgb.red, rgb.green, rgb.blue) < 64 {
                    groups[5].append(source)
                }
            }
            func palette(_ name: String, _ finishes: [BodyAppearancePreset]) -> Option {
                let rules = zip(groups, finishes).flatMap { group, target in
                    group.filter { counts[$0] != nil && target != $0 }.map { Finish(from: $0, bodies: nil, appearance: target) }
                }
                return .init(name: name, dimensions: nil, finishes: rules)
            }
            let choices = [
                palette("Midnight", [.anodizedBlack, .polishedGold, .walnut, .garnetMetallic, .cobaltMetallic, .anodizedBlack]),
                palette("Glacier", [.brushedTitanium, .polishedChrome, .oak, .anodizedBlue, .pearlWhite, .cobaltMetallic]),
                palette("Ember", [.turnedBrass, .copper, .mahogany, .anodizedBlack, .ceramicIvory, .garnetMetallic]),
                palette("Regatta", [.turnedAluminum, .brushedBronze, .marineVarnish, .cobaltMetallic, .ceramicIvory, .polishedSteel]),
                palette("Foundry", [.castIron, .turnedBrass, .walnut, .rossoMetallic, .brushedTitanium, .groundSteel])
            ]
            return Array(choices.prefix(count))
        }
    }

    let id = UUID()
    let evaluation: UUID
    let revision: UInt64
    let checks: DesignRequirements?
    private var eligible = [String: Option]()

    // Store only recipes for agents. Native windows also retain render panels for orbit. A branch can inherit either half of any
    // passing alternative. Each half still resolves against the exact same original.
    struct Branch: Decodable {
        let name: String
        let dimensionsFrom, finishesFrom: String?
        let dimensions: [Option.Dimension]?
        let finishes: [Option.Finish]?
        let onlyBodies: [CADID]?
    }

    private var recipes: [Option] = []
    private var gallery: [StudySheet.Panel] = []
    private var originalCamera = Camera()

    private func rotated(yaw: Double, pitch: Double) -> Camera {
        var camera = originalCamera
        camera.angles += SIMD2<Float>(Float(yaw), Float(pitch)) * (.pi / 180)
        camera.angles.y = max(-.pi / 2, min(.pi / 2, camera.angles.y))
        return camera
    }

    func redraw(yaw: Double, pitch: Double, preset: StudioSettings.Preset) async throws -> Data {
        try await StudySheet.render(gallery, view: rotated(yaw: yaw, pitch: pitch), preset: preset)
    }

    func conceptPhotos(orbit: SIMD2<Double>, preset: StudioSettings.Preset) async throws -> [String: CGImage] {
        guard gallery.count > 1 else { return [:] }
        var photos = [String: CGImage]()
        let view = rotated(yaw: orbit.x, pitch: orbit.y)
        try await StudySheet.renderPhotos(gallery, view: view, preset: preset) { _, panel, image in
            photos[panel.label] = image
        }
        return photos
    }
    private let additional: [Object]

    func branch(_ request: Branch, in part: PartEvaluation) throws -> Option {
        guard part.evaluationID == evaluation, part.package.manifest.revision == revision else {
            throw MCPFailure("The design changed. Compare the current document again.")
        }
        func source(_ key: String?) throws -> Option? {
            guard let key else { return nil }
            guard let selected = eligible[key] else { throw MCPFailure("Only a passing option can supply a branch.") }
            return selected
        }
        var dims = try source(request.dimensionsFrom)?.dimensions ?? []
        let overrides = request.dimensions ?? []
        guard Set(overrides.map(\.name)).count == overrides.count else { throw MCPFailure("Use each dimension once.") }
        dims.removeAll { old in overrides.contains { $0.name == old.name } }
        dims.append(contentsOf: overrides)
        var finishes = try source(request.finishesFrom)?.finishes ?? []
        if let ids = request.onlyBodies {
            let filter = Set(ids)
            guard !ids.isEmpty, filter.count == ids.count, filter.allSatisfy({ part.active[$0] != nil }) else {
                throw MCPFailure("Choose distinct active bodies for the finish selection.")
            }
            var applied = Set<CADID>()
            finishes = finishes.compactMap { rule in
                let targets = part.package.manifest.bodies.compactMap { record -> CADID? in
                    guard filter.contains(record.id),
                          rule.from == record.appearance || rule.bodies?.contains(record.id) == true else { return nil }
                    return record.id
                }
                guard !targets.isEmpty else { return nil }
                applied.formUnion(targets)
                return .init(from: nil, bodies: targets, appearance: rule.appearance)
            }
            guard applied == filter else { throw MCPFailure("Each selected body must have a finish in the source option.") }
        }
        finishes.append(contentsOf: request.finishes ?? [])
        guard dims.count <= 8, finishes.count <= 16 else { throw MCPFailure("Limit the combined branch to 8 dimensions and 16 finishes.") }
        return Option(name: request.name, dimensions: dims.isEmpty ? nil : dims, finishes: finishes.isEmpty ? nil : finishes)
    }

    func next(_ part: PartEvaluation, branches: [Branch]?) throws -> (DesignOptionReview, [Option]) {
        guard part.evaluationID == evaluation, part.package.manifest.revision == revision else {
            throw MCPFailure("The document changed. Compare the options again.")
        }
        let options = try branches?.map { try branch($0, in: part) } ?? recipes
        return (try DesignOptionReview(part, additional: additional, loadCase: loadCase), options)
    }

    init(_ part: PartEvaluation, additional: [Object], loadCase: LoadCase? = nil) throws {
        if let loadCase {
            guard (0...2).contains(loadCase.fixedAxis), (6...28).contains(loadCase.divisions ?? 14),
                  (1e-6...1e9).contains(simd_length(loadCase.forceN)),
                  part.visibleAssembledBodies.contains(where: { $0.id == loadCase.body }) else {
                throw MCPFailure("Choose a visible solid, axis 0–2, nonzero force (1e-6 to 1e9 N) and 6–28 grid divisions.")
            }
        }
        self.loadCase = loadCase
        self.additional = additional
        evaluation = part.evaluationID
        revision = part.package.manifest.revision
        let list = try MacCadMCP.storedChecks(part.package.manifest) + additional
        checks = list.isEmpty ? nil : try DesignRequirements(.init(values: ["requirements": list]))
    }

    enum Presentation { case sheet, interactiveSheet, conceptCards, conceptSheet }

    func compare(_ options: [Option], in doc: SceneDocument, preset: StudioSettings.Preset, image: Bool, orbit: SIMD2<Double> = .zero,
                 presentation: Presentation = .sheet, vertexLimit: Int = 6_000_000) async throws -> (Object, [Data]) {
        let base = doc.part
        var camera = doc.camera
        guard (-360...360).contains(orbit.x), (-180...180).contains(orbit.y) else { throw MCPFailure("Orbit outside allowed range.") }
        camera.angles += SIMD2<Float>(orbit) * (.pi / 180)
        camera.angles.y = max(-.pi/2, min(.pi/2, camera.angles.y))
        var passing: [String: Option] = [:]
        let names = options.map(\.name)
        guard (1...5).contains(options.count), Set(names.map { $0.lowercased() }).count == names.count,
              names.allSatisfy({ !$0.isEmpty && $0.count <= 28 && !$0.contains(where: \.isNewline) &&
                  $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && $0.lowercased() != "original" }) else {
            throw MCPFailure("Give 1–5 distinct option names of up to 28 characters. Original is reserved.")
        }
        func current() throws {
            try Task.checkCancellation()
            guard doc.part.evaluationID == evaluation, doc.part.package.manifest.revision == revision, !doc.editing, !doc.saving else {
                throw MCPFailure("The document changed. Compare the options again.")
            }
        }
        var panels = [StudySheet.Panel](), vertices = 0
        var imageIssue: String?
        let isConcept = presentation == .conceptCards || presentation == .conceptSheet
        var results = [Object](), baseline = Object()
        var baselineVolume = 0.0
        for option in [nil] + options.map(Optional.some) {
            try current()
            let name = option?.name ?? "Original"
            var row: Object = ["name": name]
            do {
                let part: PartEvaluation
                var paletteRecords: [BodyRecord]?
                if let option {
                    let edit = try option.edit(base)
                    row.merge(edit.details) { _, new in new }
                    // A finish-only comparison can use the evaluated solids directly.
                    // Checked options and all previews still run the complete candidate path.
                    if option.dimensions == nil, checks == nil {
                        part = base
                        paletteRecords = edit.manifest.bodies
                    } else {
                        let candidate = try await doc.prepareParameterCandidate(edit.manifest)
                        if let issue = candidate.downstreamProblems.first(where: \.isFailure) {
                            throw MCPFailure("\(issue.name) — \(issue.message)")
                        }
                        part = candidate.result
                    }
                } else { part = base }
                if let issue = part.rebuildIssues.first { throw MCPFailure(issue) }
                let bodies = part.visibleAssembledBodies
                let records = Dictionary(uniqueKeysWithValues: (paletteRecords ?? part.package.manifest.bodies).map { ($0.id, $0) })
                guard let metrics = DesignMetrics(bodies, records: records) else { throw MCPFailure("Show at least one body.") }
                let source = MacCadMCP.InspectionSource(part: part, details: [:], validate: current)
                let report = try await checks?.evaluate(source, geometry: doc.geometry, requirePass: false, detail: .study)
                try current()
                var failed = report?.failed ?? []
                if part.package.manifest.workshop != nil {
                    let shop = try await MacCadMCP.runDetached { WorkshopReport(part: part) }
                    try current()
                    row["workshop"] = Self.workshopSummary(shop)
                    failed += shop.checks.filter { $0.state == .fail }.map { $0.title }
                }
                var totals: Object = ["sizeMM": [metrics.size.x, metrics.size.y, metrics.size.z], "volumeMM3": metrics.volume,
                                      "visibleBodies": bodies.count, "missingDensityCount": metrics.missingDensityCount]
                totals["massGrams"] = metrics.massGrams
                if option == nil { baselineVolume = metrics.volume }
                else { totals["volumeDeltaMM3"] = metrics.volume - baselineVolume }
                if let loadCase {
                    do {
                        row["strength"] = try await loadCase.estimate(bodies)
                    } catch {
                        // A coarse mesh can lose thin webs. Retain the other measurements,
                        // but never offer an unchecked alternative for preview.
                        row["strength"] = ["unavailable": error.localizedDescription, "divisions": loadCase.divisions ?? 14] as Object
                        failed.append("Strength")
                    }
                    try current()
                }
                row["metrics"] = totals
                row["checks"] = report?.rows ?? []
                row["failed"] = failed
                row["eligible"] = failed.isEmpty && option != nil
                if image && imageIssue == nil {
                    let count = bodies.reduce(0) { $0 + $1.scene.mesh.vertices.count }
                    if vertices + count > vertexLimit {
                        if !isConcept {
                            throw MCPFailure("Try fewer options or includeImage:false (six million displayed vertices).")
                        }
                        // Never let panel order determine eligibility. Drop all images
                        // together and finish checking the remaining alternatives.
                        imageIssue = "The comparison exceeds the image limit. Measurements and checks are still available."
                        panels.removeAll()
                    }
                    vertices += count
                }
                if image && imageIssue == nil {
                    let meshes = ViewportPNG.comparisonBodies(bodies, records)
                    row["panel"] = panels.count
                    let size = [metrics.size.x, metrics.size.y, metrics.size.z].map(StudySheet.number).joined(separator: " × ") + " mm"
                    let counts = Dictionary(grouping: bodies.compactMap { records[$0.id]?.appearance }, by: { $0 })
                    let common = counts.filter { BodyAppearancePreset.allCases.contains($0.key) }
                        .sorted { ($0.value.count, $0.key.rawValue) > ($1.value.count, $1.key.rawValue) }
                    let palette = common.prefix(2).map(\.key.displayName).joined(separator: "  ·  ")
                    let fallback = palette.isEmpty || options.contains(where: { $0.dimensions != nil }) ? size : palette
                    let shop = row["workshop"] as? Object
                    let label = shop != nil || loadCase != nil ? Self.caption(row) : fallback
                    let edited = option?.dimensions
                    let verdict: String
                    if !failed.isEmpty { verdict = "CHECKS FAILED" }
                    else if let edit = edited?.first, edited?.count == 1, edit.name.count < 22 {
                        verdict = edit.name + "  " + StudySheet.number(edit.value)
                    } else { verdict = checks == nil ? "REBUILT" : "CHECKS PASS" }
                    panels.append(.init(bodies: meshes, label: name, dimensions: label, measurement: verdict, flagged: !failed.isEmpty))
                }
                if let option, failed.isEmpty { passing[name] = option }
            } catch {
                try current()
                guard option != nil else { throw error }
                row["eligible"] = false
                row["error"] = String(error.localizedDescription.prefix(512))
            }
            if option == nil { baseline = row } else { results.append(row) }
        }
        if panels.count <= 1 {
            baseline.removeValue(forKey: "panel")
            for i in results.indices { results[i].removeValue(forKey: "panel") }
        }
        var pictures: [Data] = []
        if panels.count > 1 && presentation != .conceptCards {
            pictures = [try await StudySheet.render(panels, view: camera, preset: preset)]
        }
        try current()
        if presentation == .interactiveSheet || presentation == .conceptCards {
            gallery = panels
            originalCamera = doc.camera
        }
        eligible = passing
        recipes = options
        let serialized = try JSONSerialization.jsonObject(with: JSONEncoder().encode(options))
        var result: Object = ["recipes": serialized, "yawDegrees": orbit.x, "pitchDegrees": orbit.y,
                 "reviewID": id.uuidString, "revision": revision, "preset": preset.rawValue, "original": baseline,
                 "alternatives": results, "checks": checks?.names ?? [], "panelCount": panels.count > 1 ? panels.count : 0]
        result["imageIssue"] = imageIssue
        return (result, pictures)
    }

    static func caption(_ row: Object) -> String {
        let shop = row["workshop"] as? Object
        let metrics = row["metrics"] as? Object
        var fields: [String] = []
        if let state = shop?["state"] as? String { fields.append(state.capitalized) }
        if let grams = (shop ?? metrics)?["massGrams"] as? Double {
            fields.append(String(format: "%.1f g", grams))
        } else if let volume = metrics?["volumeMM3"] as? Double {
            fields.append(String(format: "%.1f cm³", volume / 1000))
        }
        if let price = shop?["costUSD"] as? Double { fields.append(String(format: "$%.2f", price)) }
        if let time = shop?["printHours"] as? Double { fields.append(String(format: "~%.2f h", time)) }
        if let stress = (row["strength"] as? Object)?["maxStressMPa"] as? Double {
            fields.append(String(format: "~%.3g MPa", stress))
        } else if row["strength"] != nil { fields.append("Stress unavailable") }
        return fields.joined(separator: " · ")
    }

    static func workshopSummary(_ report: WorkshopReport) -> Object {
        var data: Object = ["state": report.state.rawValue,
                            "issues": report.checks.filter { $0.state != .pass }.map { $0.detail }]
        data["massGrams"] = report.massGrams
        data["costUSD"] = report.costUSD
        data["printHours"] = report.printHours
        return data
    }

    func passingOption(_ name: String, in part: PartEvaluation) throws -> Option {
        guard part.evaluationID == evaluation, part.package.manifest.revision == revision,
              let selected = eligible[name] else { throw MCPFailure("Choose an eligible option from a comparison of this revision.") }
        return selected
    }

    func preview(_ name: String, in doc: SceneDocument) throws {
        try stage(passingOption(name, in: doc.part), in: doc)
    }

    fileprivate func stage(_ selected: Option, in doc: SceneDocument) throws {
        let name = selected.name
        let geometry = doc.geometry
        var commands = [MacCadModelingPlan.Command]()
        if selected.dimensions != nil { commands.append(.setParameters) }
        if selected.finishes?.isEmpty == false { commands.append(.setBody) }
        try doc.beginModelingReview(label: name, commands: commands, revision: revision) { [checks] history, progress in
            let edit = try selected.edit(history.current)
            var package = history.current.package
            package.manifest = edit.manifest
            try history.acceptModelingPlanStep(try await history.prepareParameterEdit(package))
            let source = MacCadMCP.InspectionSource(part: history.current, details: [:]) { try Task.checkCancellation() }
            let report = try await checks?.evaluate(source, geometry: geometry, requirePass: true, detail: .study)
            if history.current.package.manifest.workshop != nil {
                let shop = WorkshopReport(part: history.current)
                if let failure = shop.checks.first(where: { $0.state == .fail }) {
                    throw MCPFailure("Workshop · " + failure.detail)
                }
            }
            var result = edit.details
            result["checks"] = report?.rows ?? []
            progress(commands.count)
            return [result]
        }
    }
}

extension MacCadMCP {
    static var designOptionsTool: Tool { alternativesTool(explore: false) }

    static func alternativesTool(explore: Bool) -> Tool {
        let dimension = modelingObject(["name": string, "value": number], requiring: ["name", "value"])
        let preset = choice(BodyAppearancePreset.allCases.map(\.rawValue))
        let finish = modelingObject(["from": preset, "bodies": array(string, min: 1, max: 256, unique: true),
                                     "appearance": preset], requiring: ["appearance"])
        let option = modelingObject(["name": string, "dimensions": array(dimension, min: 1, max: 8),
                                     "finishes": array(finish, min: 1, max: 16)], requiring: ["name"])
        let branch = modelingObject(["name": string, "dimensionsFrom": string, "finishesFrom": string,
            "onlyBodies": array(string, min: 1, max: 256, unique: true),
            "dimensions": array(dimension, min: 1, max: 8), "finishes": array(finish, min: 1, max: 16)], requiring: ["name"])
        let load = modelingObject(["body": string, "alloy": choice(DesignOptionReview.LoadCase.Alloy.self),
                                    "fixedAxis": intRange(0...2), "divisions": intRange(6...28), "forceN": array(number, min: 3, max: 3)],
                                   requiring: ["body", "alloy", "fixedAxis", "forceN"])
        return tool(explore ? "explore_variants" : "design_options", (explore
            ? "Five matched alternatives by default. Supply parameter and values for an automatic dimensional sweep. "
            : "Three curated palettes by default. ") + "Optional loadCase compares one visible assembled solid at 6–28 divisions (default 14, unresolved strength blocks preview), fixed minimum X/Y/Z (fixedAxis 0/1/2), vector forceN at the opposite end. Indicative linear stress only. Saved workshop limits block failing variants. Workshop estimates cover the project. Use yawDegrees and pitchDegrees to orbit the matched views relative to the model. Reuse reviewID alone to redraw the same options or add branches to inherit passing dimensionsFrom and finishesFrom by name, optionally limiting finishes to onlyBodies. Dimensions override inherited values. Additional finish rules must be disjoint. The returned recipes can be compared again as alternatives. Keep the latest reviewID. Compare up to five named alternatives and the original on one matched Studio PNG. Each option can change unlocked driving dimensions (mm, degrees or scalar) and finishes (from preset or explicit bodies, including hidden active bodies, evaluated simultaneously). No density changes. Metrics cover visible assembled bodies. Saved checks always run, extra named requirements are additive. With only revision, reviewID and an eligible name, recheck and stage the option as one undoable native preview. Poll plan_status, review_changes, then apply_plan or cancel_plan.",
                    ["revision": integer, "alternatives": array(option, min: 1, max: 5), "preset": choice(StudioSettings.Preset.self),
                     "yawDegrees": range(-360...360), "pitchDegrees": range(-180...180),
                     "branches": array(branch, min: 1, max: 5),
                     "loadCase": load, "parameter": string, "values": array(number, min: 1, max: 5, unique: true),
                     "includeImage": boolean, "requirements": requirementList, "reviewID": string, "name": string], requiring: ["revision"])
    }

    func designOptions(_ args: Arguments, in doc: SceneDocument, explore: Bool = false) async throws -> (Object, [Data]) {
        try requireRevision(args, in: doc)
        if args.has("loadCase") && args.hasAny(["reviewID", "branches", "name"]) {
            throw MCPFailure("Keep the original load case or start a new comparison.")
        }
        let sweep = args.hasAny(["parameter", "values"])
        if sweep && args.hasAny(["name", "reviewID", "alternatives", "branches"]) {
            throw MCPFailure("Use a new comparison for a parameter sweep.")
        }
        if args.has("name") {
            guard !args.hasAny(["alternatives", "requirements", "preset", "includeImage", "branches", "yawDegrees", "pitchDegrees"]),
                  let review = optionReviews.object(forKey: doc), review.id == (try args.required("reviewID") as UUID) else {
                throw MCPFailure("Choose the latest reviewID and name without changing the options.")
            }
            try review.preview(args.required("name"), in: doc)
            optionReviews.removeObject(forKey: doc)
            return (planStatus(in: doc), [])
        }
        let additional = try args.has("requirements") ? args.array("requirements").map { item -> Object in
            guard let row = item as? Object else { throw MCPFailure("Supply a named requirement.") }
            return row
        } : []
        let review: DesignOptionReview
        let options: [DesignOptionReview.Option]
        if args.hasAny(["reviewID", "branches"]) {
            guard !args.hasAny(["alternatives", "requirements"]), let previous = optionReviews.object(forKey: doc),
                  previous.id == (try args.required("reviewID") as UUID) else {
                throw MCPFailure("Use the latest reviewID without replacing its requirements or alternatives.")
            }
            (review, options) = try previous.next(doc.part, branches: args.optional("branches"))
        } else {
            review = try DesignOptionReview(doc.part, additional: additional, loadCase: args.optional("loadCase"))
            if sweep {
                let axis: String = try args.required("parameter")
                let values: [Double] = try args.required("values")
                guard (1...5).contains(values.count), Set(values).count == values.count else {
                    throw MCPFailure("Supply one to five distinct driving values.")
                }
                options = zip(DesignOptionReview.Option.palettes(doc.part, count: values.count), values).map {
                    .init(name: $0.name, dimensions: [.init(name: axis, value: $1)], finishes: $0.finishes)
                }
            } else {
                options = try args.optional("alternatives") ?? DesignOptionReview.Option.palettes(doc.part, count: explore ? 5 : 3)
            }
        }
        let preset = try args.choice("preset", as: StudioSettings.Preset.self) ?? .gallery
        let result = try await review.compare(options, in: doc, preset: preset,
                                              image: args.optional("includeImage") ?? true,
                                              orbit: SIMD2(try args.optional("yawDegrees") ?? 0, try args.optional("pitchDegrees") ?? 0))
        optionReviews.setObject(review, forKey: doc)
        return result
    }
}

/// Manual and automated comparisons share generation, camera, verification
/// and the staged review. Closing the sheet before Preview leaves no draft.
struct CompareFinishesSheet: View {
    @ObservedObject var document: SceneDocument
    let close: () -> Void

    @State private var preset: StudioSettings.Preset = .gallery
    @State private var review: DesignOptionReview?
    @State private var image: NSImage?
    @State private var rows: [MacCadMCP.Object] = []
    @State private var issue: String?
    @State private var orbit = SIMD2<Double>.zero
    @State private var redraw: Task<Void, Never>?
    @State private var axis = ""
    @State private var values = Array(repeating: "", count: 5)
    @State private var count = 3
    @State private var baseline = ""
    @State private var comparisonID = UUID()
    @State private var comparedAxis = ""
    @State private var comparedValues: [String] = []
    @State private var mixes = Array(0..<5)
    @State private var pairCheck = false
    @State private var solidID: CADID?
    @State private var alloy: DesignOptionReview.LoadCase.Alloy = .aluminum
    @State private var fixedAxis = 0
    @State private var forceAxis = 2
    @State private var load = -10.0
    @State private var divisions = 14

    private var loadCase: DesignOptionReview.LoadCase? {
        guard let solidID else { return nil }
        var vector = SIMD3<Double>.zero
        vector[forceAxis] = load
        return .init(body: solidID, alloy: alloy, fixedAxis: fixedAxis, forceN: vector, divisions: divisions)
    }

    private var loadControls: some View {
        let active = Set(document.part.visibleAssembledBodies.map(\.id))
        let choices = document.part.package.manifest.bodies.filter { active.contains($0.id) }
        return HStack {
            Picker("Strength", selection: $solidID) {
                Text("Off").tag(CADID?.none)
                ForEach(choices, id: \.id) { body in Text(body.name).tag(Optional(body.id)) }
            }.frame(maxWidth: 220).onChange(of: solidID) { comparisonID = UUID() }
            if solidID != nil {
                Picker("Material", selection: $alloy) {
                    ForEach(DesignOptionReview.LoadCase.Alloy.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }.labelsHidden().fixedSize().onChange(of: alloy) { comparisonID = UUID() }
                Picker("Fix min", selection: $fixedAxis) {
                    ForEach(0..<3, id: \.self) { Text(["X","Y","Z"][$0]).tag($0) }
                }.fixedSize().onChange(of: fixedAxis) { comparisonID = UUID() }
                Picker("Load", selection: $forceAxis) {
                    ForEach(0..<3, id: \.self) { Text(["X","Y","Z"][$0]).tag($0) }
                }.fixedSize().onChange(of: forceAxis) { comparisonID = UUID() }
                TextField("Newtons", value: $load, format: .number).frame(width: 64)
                    .onChange(of: load) { comparisonID = UUID() }
                Text("N")
                Stepper("Grid \(divisions)", value: $divisions, in: 6...28)
                    .fixedSize().onChange(of: divisions) { comparisonID = UUID() }
            }
            Spacer()
        }.controlSize(.small)
        .help("Single solid, 6–28 divisions. Load the opposite end. Compare trends, then refine in Structural Study.")
    }

    private var drivers: [String] {
        let model = document.part.package.manifest
        return (model.parameters ?? []).compactMap { parameter in
            guard !model.isParameterLocked(parameter.name),
                  (try? parameter.formula.references().isEmpty) == true else { return nil }
            return parameter.name
        }
    }

    private var validValues: Bool {
        axis.isEmpty || values.prefix(count).allSatisfy { StudySheet.parseDecimal($0) != nil }
    }

    private func orbitBy(_ movement: SIMD2<Double>) {
        guard let review, image != nil else { return }
        orbit += movement
        orbit.x = orbit.x.truncatingRemainder(dividingBy: 360)
        orbit.y = min(90, max(-90, orbit.y))
        redraw?.cancel()
        redraw = Task {
            do {
                try await Task.sleep(for: .milliseconds(70))
                let data = try await review.redraw(yaw: orbit.x, pitch: orbit.y, preset: preset)
                try Task.checkCancellation()
                image = NSImage(data: data)
            } catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    @ViewBuilder private var controls: some View {
        HStack {
            if !drivers.isEmpty {
                Picker("Vary", selection: $axis) {
                    Text("Finishes only").tag("")
                    ForEach(drivers, id: \.self) { Text($0).tag($0) }
                }.labelStyle(.titleOnly).fixedSize().onChange(of: axis) {
                    if axis.isEmpty { comparisonID = UUID(); return }
                    let model = document.part.package.manifest
                    guard let parameter = model.parameters?.first(where: { $0.name == axis }),
                          let value = try? model.parameterValues()[axis]?.value else { return }
                    let display = parameter.kind == .angle ? value * 180 / .pi : value
                    values = [0.85, 1.0, 1.15, 0.925, 1.075].map { StudySheet.number($0 * display) }
                    comparisonID = UUID()
                }
            }
            if document.part.visibleAssembledBodies.count == 2 {
                Toggle("Check pair", isOn: $pairCheck).onChange(of: pairCheck) { comparisonID = UUID() }
                    .help("Require positive separation between the two visible bodies in every candidate.")
            }
            Spacer()
            Button("Turn left", systemImage: "rotate.left") { orbitBy(SIMD2(-30, 0)) }
            Button("Turn right", systemImage: "rotate.right") { orbitBy(SIMD2(30, 0)) }
            Button("Look down", systemImage: "arrow.up") { orbitBy(SIMD2(0, 15)) }
            Button("Look up", systemImage: "arrow.down") { orbitBy(SIMD2(0, -15)) }
            Button("Reset camera", systemImage: "viewfinder") { orbitBy(-orbit) }
        }.labelStyle(.iconOnly).controlSize(.small)
        if !axis.isEmpty {
            HStack(spacing: 5) {
                Text(count == 3 ? "mm, degrees or scalar" : "Values").font(.caption).foregroundStyle(.secondary)
                ForEach(0..<count, id: \.self) { i in
                    Text(DesignOptionReview.Option.names[i])
                    TextField("Value", text: $values[i]).frame(minWidth: 36, maxWidth: 76)
                        .onSubmit { if validValues { comparisonID = UUID() } }
                }
                Button("Compare") { comparisonID = UUID() }.disabled(!validValues)
            }.controlSize(.small)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "swatchpalette").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Design Alternatives").font(.title2.weight(.semibold))
                    Text(baseline.isEmpty ? "Matched cameras and lighting. Densities stay fixed." : "Original · " + baseline)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Options", selection: $count) {
                    Text("3").tag(3)
                    Text("5").tag(5)
                }.pickerStyle(.segmented).fixedSize().onChange(of: count) { comparisonID = UUID() }
                Picker("Lighting", selection: $preset) {
                    ForEach([StudioSettings.Preset.gallery, .cinema, .showcase], id: \.self) {
                        Text($0.title).tag($0)
                    }
                }.fixedSize()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            VStack(spacing: 8) { controls; loadControls }.padding(.horizontal, 14).padding(.vertical, 6)
            Group {
                if let issue {
                    ContentUnavailableView("Unable to compare designs", systemImage: "exclamationmark.triangle",
                                           description: Text(issue))
                } else if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .accessibilityLabel("Original and proposed finishes in matching Studio views")
                        .gesture(DragGesture(minimumDistance: 5).onEnded { drag in
                            orbitBy(SIMD2(Double(drag.translation.width) * 0.33, -Double(drag.translation.height) * 0.33))
                        })
                        .help("Drag to rotate every design together.")
                } else {
                    ProgressView("Preparing matching Studio views…")
                }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !rows.isEmpty {
                Divider()
                HStack(spacing: 18) {
                    ForEach(rows.indices, id: \.self) { index in
                        let row = rows[index], name = row["name"] as? String ?? ""
                        let failures = row["failed"] as? [String] ?? []
                        let reason = (row["strength"] as? MacCadMCP.Object)?["unavailable"] as? String
                        let note = row["error"] as? String ?? reason ?? (failures.isEmpty
                            ? "\(row["recoloredBodies"] as? Int ?? 0) finishes change"
                            : "Failed " + failures.joined(separator: ", "))
                        VStack(spacing: 5) {
                            if !comparedAxis.isEmpty {
                                Picker("Finish", selection: $mixes[index]) {
                                    ForEach(rows.indices, id: \.self) { n in
                                        if rows[n]["eligible"] as? Bool == true {
                                            Text(rows[n]["name"] as? String ?? "").tag(n)
                                        }
                                    }
                                    Text("Original").tag(-1)
                                }.controlSize(.small)
                            }
                            Button("Preview \(name)") {
                                guard let review else { return }
                                do {
                                    if !comparedAxis.isEmpty, mixes[index] != index {
                                        let other = mixes[index]
                                        let branch = DesignOptionReview.Branch(name: "Combined", dimensionsFrom: name,
                                            finishesFrom: other < 0 ? nil : rows[other]["name"] as? String,
                                            dimensions: nil, finishes: nil, onlyBodies: nil)
                                        let combined = try review.branch(branch, in: document.part)
                                        try review.stage(combined, in: document)
                                    } else { try review.preview(name, in: document) }
                                    close()
                                } catch { issue = error.localizedDescription }
                            }.disabled(row["eligible"] as? Bool != true || review == nil ||
                                comparedAxis != axis || (!axis.isEmpty && comparedValues != values))
                            Text(DesignOptionReview.caption(row)).font(.caption.monospacedDigit()).lineLimit(2).help(DesignOptionReview.caption(row))
                            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(note)
                        }.frame(maxWidth: .infinity)
                    }
                }.padding(14)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: comparisonID) { await compare() }
        .onChange(of: preset) { if image != nil { orbitBy(.zero) } else { comparisonID = UUID() } }
        .onDisappear { redraw?.cancel() }
    }

    private func compare() async {
        redraw?.cancel()
        baseline = ""; review = nil; image = nil; issue = nil; rows = []; mixes = Array(0..<5)
        comparedAxis = axis
        comparedValues = values
        do {
            let pair = document.part.visibleAssembledBodies.map { $0.id.description }
            let extra: [MacCadMCP.Object] = pairCheck && pair.count == 2 ? [
                ["name": "Pair clearance", "clearancePair": pair,
                 "constraints": [["metric": "gapMM", "minimum": 0.0] as MacCadMCP.Object]]
            ] : []
            let next = try DesignOptionReview(document.part, additional: extra, loadCase: loadCase)
            var options = DesignOptionReview.Option.palettes(document.part, count: count)
            if !axis.isEmpty {
                for i in options.indices {
                    guard let number = StudySheet.parseDecimal(values[i]) else { throw MCPFailure("Enter a finite value for each option.") }
                    options[i] = .init(name: options[i].name, dimensions: [.init(name: axis, value: number)], finishes: options[i].finishes)
                }
            }
            let (result, images) = try await next.compare(options, in: document, preset: preset, image: true,
                                                          orbit: orbit, presentation: .interactiveSheet)
            try Task.checkCancellation()
            guard let data = images.first, let picture = NSImage(data: data) else {
                throw MCPFailure("No alternate finishes could be shown. Choose a visible part with a standard metal, wood or enamel finish.")
            }
            baseline = DesignOptionReview.caption(result["original"] as? MacCadMCP.Object ?? [:])
            image = picture
            rows = result["alternatives"] as? [MacCadMCP.Object] ?? []
            review = next
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}
