import SwiftUI
import MacCadCore
import MacCadSketch

/// Retain the proposed edits, never meshes or a prepared candidate. Only an
/// option that passed against the live revision can enter the native preview.
@MainActor final class DesignOptionReview {
    typealias Object = MacCadMCP.Object
    struct Option: Decodable {
        struct Dimension: Decodable { let name: String; let value: Double }
        struct Finish: Decodable {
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
        static func palettes(_ part: PartEvaluation) -> [Option] {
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
            return [
                palette("Midnight", [.anodizedBlack, .polishedGold, .walnut, .garnetMetallic, .cobaltMetallic, .anodizedBlack]),
                palette("Glacier", [.brushedTitanium, .polishedChrome, .oak, .anodizedBlue, .pearlWhite, .cobaltMetallic]),
                palette("Ember", [.turnedBrass, .copper, .mahogany, .anodizedBlack, .ceramicIvory, .garnetMetallic])
            ]
        }
    }

    let id = UUID()
    let evaluation: UUID
    let revision: UInt64
    let checks: DesignRequirements?
    private var eligible = [String: Option]()

    init(_ part: PartEvaluation, additional: [Object]) throws {
        evaluation = part.evaluationID
        revision = part.package.manifest.revision
        let list = try MacCadMCP.storedChecks(part.package.manifest) + additional
        checks = list.isEmpty ? nil : try DesignRequirements(.init(values: ["requirements": list]))
    }

    func compare(_ options: [Option], in doc: SceneDocument, preset: StudioSettings.Preset, image: Bool) async throws -> (Object, [Data]) {
        let base = doc.part, camera = doc.camera
        let names = options.map(\.name)
        guard (1...3).contains(options.count), Set(names.map { $0.lowercased() }).count == names.count,
              names.allSatisfy({ !$0.isEmpty && $0.count <= 28 && !$0.contains(where: \.isNewline) &&
                  $0 == $0.trimmingCharacters(in: .whitespacesAndNewlines) && $0.lowercased() != "original" }) else {
            throw MCPFailure("Give 1–3 distinct option names of up to 28 characters. Original is reserved.")
        }
        func current() throws {
            try Task.checkCancellation()
            guard doc.part.evaluationID == evaluation, doc.part.package.manifest.revision == revision, !doc.editing, !doc.saving else {
                throw MCPFailure("The document changed. Compare the options again.")
            }
        }
        var panels = [StudySheet.Panel](), vertices = 0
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
                let failed = report?.failed ?? []
                var totals: Object = ["sizeMM": [metrics.size.x, metrics.size.y, metrics.size.z], "volumeMM3": metrics.volume,
                                      "visibleBodies": bodies.count, "missingDensityCount": metrics.missingDensityCount]
                totals["massGrams"] = metrics.massGrams
                if option == nil { baselineVolume = metrics.volume }
                else { totals["volumeDeltaMM3"] = metrics.volume - baselineVolume }
                row["metrics"] = totals
                row["checks"] = report?.rows ?? []
                row["failed"] = failed
                row["eligible"] = failed.isEmpty && option != nil
                if image {
                    let meshes = ViewportPNG.comparisonBodies(bodies, records)
                    let count = meshes.reduce(0) { $0 + $1.mesh.vertices.count }
                    guard vertices + count <= 6_000_000 else { throw MCPFailure("Try fewer options or includeImage:false (six million displayed vertices).") }
                    vertices += count
                    row["panel"] = panels.count
                    let size = [metrics.size.x, metrics.size.y, metrics.size.z].map(StudySheet.number).joined(separator: " × ") + " mm"
                    let counts = Dictionary(grouping: bodies.compactMap { records[$0.id]?.appearance }, by: { $0 })
                    let common = counts.filter { BodyAppearancePreset.allCases.contains($0.key) }
                        .sorted { ($0.value.count, $0.key.rawValue) > ($1.value.count, $1.key.rawValue) }
                    let palette = common.prefix(2).map(\.key.displayName).joined(separator: "  ·  ")
                    let label = palette.isEmpty || options.contains(where: { $0.dimensions != nil }) ? size : palette
                    let verdict = failed.isEmpty ? (checks == nil ? "REBUILT" : "CHECKS PASS") : "CHECKS FAILED"
                    panels.append(.init(bodies: meshes, label: name, dimensions: label, measurement: verdict, flagged: !failed.isEmpty))
                }
                if let option, failed.isEmpty { eligible[name] = option }
            } catch {
                try current()
                guard option != nil else { throw error }
                row["eligible"] = false
                row["error"] = String(error.localizedDescription.prefix(512))
            }
            if option == nil { baseline = row } else { results.append(row) }
        }
        if panels.count == 1 { baseline.removeValue(forKey: "panel") }
        let pictures = panels.count > 1 ? [try await StudySheet.render(panels, view: camera, preset: preset)] : []
        try current()
        return (["reviewID": id.uuidString, "revision": revision, "preset": preset.rawValue, "original": baseline,
                 "alternatives": results, "checks": checks?.names ?? [], "panelCount": pictures.isEmpty ? 0 : panels.count], pictures)
    }

    func preview(_ name: String, in doc: SceneDocument) throws {
        guard doc.part.evaluationID == evaluation, doc.part.package.manifest.revision == revision,
              let selected = eligible[name] else { throw MCPFailure("Choose an eligible option from a comparison of this revision.") }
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
            var result = edit.details
            result["checks"] = report?.rows ?? []
            progress(commands.count)
            return [result]
        }
    }
}

extension MacCadMCP {
    static var designOptionsTool: Tool {
        let dimension = modelingObject(["name": string, "value": number], requiring: ["name", "value"])
        let preset = choice(BodyAppearancePreset.allCases.map(\.rawValue))
        let finish = modelingObject(["from": preset, "bodies": array(string, min: 1, max: 256, unique: true),
                                     "appearance": preset], requiring: ["appearance"])
        let option = modelingObject(["name": string, "dimensions": array(dimension, min: 1, max: 8),
                                     "finishes": array(finish, min: 1, max: 16)], requiring: ["name"])
        return tool("design_options", "Compare up to three named alternatives and the original on one matched Studio PNG. Omit alternatives for three curated palettes. Each option can change unlocked driving dimensions (mm, degrees or scalar) and finishes (from preset or explicit bodies, including hidden active bodies, evaluated simultaneously). No density changes. Metrics cover visible assembled bodies. Saved checks always run, extra named requirements are additive. With only revision, reviewID and an eligible name, recheck and stage the option as one undoable native preview. Poll plan_status, review_changes, then apply_plan or cancel_plan.",
                    ["revision": integer, "alternatives": array(option, min: 1, max: 3), "preset": choice(StudioSettings.Preset.self),
                     "includeImage": boolean, "requirements": requirementList, "reviewID": string, "name": string], requiring: ["revision"])
    }

    func designOptions(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        try requireRevision(args, in: doc)
        if args.hasAny(["reviewID", "name"]) {
            guard !args.hasAny(["alternatives", "requirements", "preset", "includeImage"]),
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
        let review = try DesignOptionReview(doc.part, additional: additional)
        let options: [DesignOptionReview.Option] = try args.optional("alternatives") ?? DesignOptionReview.Option.palettes(doc.part)
        let preset = try args.choice("preset", as: StudioSettings.Preset.self) ?? .gallery
        let result = try await review.compare(options, in: doc, preset: preset,
                                              image: args.optional("includeImage") ?? true)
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

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Image(systemName: "swatchpalette").font(.title2).foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Compare Finishes").font(.title2.weight(.semibold))
                    Text("The same camera and lighting across all options. Densities stay fixed.")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Lighting", selection: $preset) {
                    ForEach([StudioSettings.Preset.gallery, .cinema, .showcase], id: \.self) {
                        Text($0.title).tag($0)
                    }
                }.fixedSize()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
            }.padding(16)
            Divider()
            Group {
                if let issue {
                    ContentUnavailableView("Unable to compare finishes", systemImage: "exclamationmark.triangle",
                                           description: Text(issue))
                } else if let image {
                    Image(nsImage: image).resizable().scaledToFit()
                        .accessibilityLabel("Original and proposed finishes in matching Studio views")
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
                        let note = row["error"] as? String ?? (failures.isEmpty
                            ? "\(row["recoloredBodies"] as? Int ?? 0) finishes change"
                            : "Failed " + failures.joined(separator: ", "))
                        VStack(spacing: 5) {
                            Button("Preview \(name)") {
                                guard let review else { return }
                                do {
                                    try review.preview(name, in: document)
                                    close()
                                } catch { issue = error.localizedDescription }
                            }.disabled(row["eligible"] as? Bool != true || review == nil)
                            Text(note).font(.caption).foregroundStyle(.secondary).lineLimit(2).help(note)
                        }.frame(maxWidth: .infinity)
                    }
                }.padding(14)
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: preset) { await compare() }
    }

    private func compare() async {
        review = nil; image = nil; issue = nil; rows = []
        do {
            let next = try DesignOptionReview(document.part, additional: [])
            let (result, images) = try await next.compare(DesignOptionReview.Option.palettes(document.part),
                                                          in: document, preset: preset, image: true)
            try Task.checkCancellation()
            guard let data = images.first, let picture = NSImage(data: data) else {
                throw MCPFailure("No alternate finishes could be shown. Choose a visible part with a standard metal, wood or enamel finish.")
            }
            image = picture
            rows = result["alternatives"] as? [MacCadMCP.Object] ?? []
            review = next
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}
