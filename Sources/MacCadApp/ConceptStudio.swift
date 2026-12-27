import Foundation
import MacCadCore
import MacCadSketch

/// HIST-26. A concept is an editable recipe against a specific evaluation. The
/// comparison owns no new solids, and Preview always rebuilds the chosen recipe.
@MainActor
struct ConceptStudio {
    typealias Option = DesignOptionReview.Option
    typealias Object = MacCadMCP.Object

    struct Driver {
        let name: String
        let value: Double
        let kind: ParameterKind
        var unit: String { kind == .angle ? "°" : (kind == .length ? "mm" : "") }

        func shifted(_ center: Double, by fraction: Double) -> Double {
            let delta = abs(center == 0 ? 1 : center) * fraction
            // Avoid fractional gear teeth and pattern counts.
            if kind == .number && center.rounded() == center {
                return center + (delta < 0 ? -1 : 1) * max(1, abs(delta).rounded())
            }
            return center + delta
        }
    }

    enum Goal: String, CaseIterable {
        case volume, mass, footprint
        var title: String {
            switch self {
            case .volume: "Least volume"
            case .mass: "Least mass"
            case .footprint: "Smallest footprint"
            }
        }

        func score(_ row: Object) -> Double? {
            guard let metrics = row["metrics"] as? Object else { return nil }
            switch self {
            case .volume: return metrics["volumeMM3"] as? Double
            case .mass: return metrics["massGrams"] as? Double
            case .footprint:
                guard let size = metrics["sizeMM"] as? [Double], size.count == 3 else { return nil }
                return size[0] * size[1]
            }
        }

        func display(_ row: Object) -> String {
            guard let x = score(row) else { return self == .mass ? "No mass data" : "Unavailable" }
            let amount: Double
            let unit: String
            switch self {
            case .volume: (amount, unit) = x >= 1_000_000 ? (x / 1_000_000, "L") : (x / 1_000, "cm³")
            case .mass: (amount, unit) = x >= 1_000 ? (x / 1_000, "kg") : (x, "g")
            case .footprint: (amount, unit) = x >= 1_000_000 ? (x / 1_000_000, "m²") : (x / 100, "cm²")
            }
            return amount.formatted(.number.precision(.significantDigits(1...5))) + " " + unit
        }

        func delta(_ row: Object, from original: Object) -> String? {
            guard let value = score(row), let initial = score(original), initial > 0 else { return nil }
            let percent = (value / initial - 1) * 100
            return abs(percent) < 0.005 ? "Unchanged" : String(format: "%+.2f%%", percent)
        }

        func ranking(_ rows: [Object]) -> [String] {
            let scored = rows.compactMap { row -> (String, Double)? in
                guard row["eligible"] as? Bool == true, let name = row["name"] as? String,
                      let score = score(row), score.isFinite else { return nil }
                return (name, score)
            }
            return scored.sorted { $0.1 < $1.1 }.map { $0.0 }
        }

        func leader(_ rows: [Object]) -> String? {
            let ordered = ranking(rows)
            guard let name = ordered.first, let best = rows.first(where: { $0["name"] as? String == name }) else { return nil }
            // A shared score should never give an arbitrary card the only badge.
            let tie = rows.contains { row in
                row["eligible"] as? Bool == true && row["name"] as? String != name && display(row) == display(best)
            }
            return tie ? nil : name
        }
    }

    let drivers: [Driver]
    let configurations: [Option]

    init(_ model: PartManifest) throws {
        let values = try model.parameterValues()
        let unlocked: [Driver] = try (model.parameters ?? []).compactMap { p in
            guard !model.isParameterLocked(p.name), try p.formula.references().isEmpty,
                  let value = values[p.name]?.value else { return nil }
            return Driver(name: p.name, value: p.kind == .angle ? value * 180 / .pi : value, kind: p.kind)
        }
        drivers = unlocked
        var variants = [Option]()
        var signatures = Set<[Double]>()
        for size in model.configurations {
            // Snapshot only independent numeric sizes. Product switches, linked
            // expressions and locked cells cannot be faithfully replayed as numbers.
            guard !size.name.isEmpty, size.name == size.name.trimmingCharacters(in: .whitespacesAndNewlines),
                  size.name.count <= 28, size.name.lowercased() != "original",
                  !size.name.contains(where: \.isNewline),
                  !variants.contains(where: { $0.name.lowercased() == size.name.lowercased() }),
                  let variant = try? model.resolvedConfiguration(size.id),
                  variant.choices.isEmpty, (1...8).contains(variant.overrides.count) else { continue }
            var copy = model
            guard (try? copy.applyConfiguration(size.id)) != nil,
                  let configured = try? copy.parameterValues() else { continue }
            let dimensions: [Option.Dimension] = variant.overrides.compactMap { cell in
                guard (try? cell.formula.references().isEmpty) == true,
                      let name = model.parameterName(for: cell.parameterID),
                      let driver = unlocked.first(where: { $0.name == name }),
                      let value = configured[name]?.value else { return nil }
                return .init(name: name, value: driver.kind == .angle ? value * 180 / .pi : value)
            }
            guard dimensions.count == variant.overrides.count else { continue }
            let signature = unlocked.compactMap { configured[$0.name]?.value }
            guard signatures.insert(signature).inserted else { continue }
            variants.append(.init(name: size.name, dimensions: dimensions, finishes: nil))
            if variants.count == 4 { break }
        }
        configurations = variants.count == 4 ? variants : []
    }

    struct SetUp {
        let options: [Option]
        let source: String
        let axes: [String]
    }

    func generate(_ part: PartEvaluation, axes requested: [String]?, spread: Double,
                  palettes: Bool, seed: Option? = nil) throws -> SetUp {
        guard (1...50).contains(spread) else { throw MCPFailure("Choose a spread of 1–50 percent.") }
        let finishes = Option.palettes(part, count: 4)
        func rules(_ index: Int) -> [Option.Finish]? {
            guard palettes else { return nil }
            return seed == nil ? finishes[index].finishes : seed?.finishes
        }
        if requested == nil, seed == nil, !configurations.isEmpty {
            let sizes = configurations.enumerated().map { i, size in
                Option(name: size.name, dimensions: size.dimensions, finishes: rules(i))
            }
            return SetUp(options: sizes, source: "configurations", axes: [])
        }
        let inherited = seed?.dimensions ?? []
        // Refining a named size should vary its moving dimensions first.
        // A pilot or mounting interface shared across all sizes stays fixed.
        let defaults = inherited.isEmpty ? drivers.map(\.name) : inherited.map(\.name)
        let variable = defaults.filter { name in
            Set(configurations.compactMap { $0.dimensions?.first { d in d.name == name }?.value }).count > 1
        }
        let focus = seed == nil || variable.isEmpty ? defaults : variable
        let names = requested ?? Array(focus.prefix(2))
        guard names.count <= 2, Set(names).count == names.count else {
            throw MCPFailure("Choose one or two different driving parameters.")
        }
        if names.isEmpty {
            guard palettes && seed == nil else { throw MCPFailure("Add an unlocked driving parameter or try finishes only.") }
            return SetUp(options: finishes, source: "finishes", axes: [])
        }
        let axes = try names.map { key -> Driver in
            guard let d = drivers.first(where: { $0.name == key }) else {
                throw MCPFailure("Choose an unlocked driving parameter instead of \(key).")
            }
            return d
        }
        let fixed = inherited.filter { !names.contains($0.name) }
        guard fixed.count + axes.count <= 8 else { throw MCPFailure("Keep at most eight dimensions in a refined concept.") }
        let matrix: [[Double]] = axes.count == 1 ? [[-1], [-1.0/3], [1.0/3], [1]] :
            [[-1, -1], [1, -1], [-1, 1], [1, 1]]
        var values = [[Double]]()
        for (j, driver) in axes.enumerated() {
            let center = inherited.first(where: { $0.name == driver.name })?.value ?? driver.value
            var column = matrix.map { driver.shifted(center, by: $0[j] * spread / 100) }
            if axes.count == 1 && Set(column).count < 4 && driver.kind == .number {
                column = [-2.0, -1, 1, 2].map { center + $0 }
            }
            guard column.allSatisfy(\.isFinite), Set(column).count == (axes.count == 1 ? 4 : 2) else {
                throw MCPFailure("Increase the spread or choose a different driver.")
            }
            values.append(column)
        }
        let options = matrix.indices.map { i in
            let edits = axes.indices.map { j in Option.Dimension(name: axes[j].name, value: values[j][i]) }
            let name = seed == nil && palettes ? finishes[i].name : "Concept " + String(i + 1)
            return Option(name: name, dimensions: edits + fixed, finishes: rules(i))
        }
        return SetUp(options: options, source: seed == nil ? "dimensions" : "refinement", axes: names)
    }

    static func seed(_ name: String, from review: DesignOptionReview, in part: PartEvaluation) throws -> Option {
        try review.passingOption(name, in: part)
    }
}

extension MacCadMCP {
    static var conceptStudioTool: Tool {
        tool("concept_studio", """
        Compare four editable concepts with the original at matched scale. drivers lists free parameters and available size presets. compare (default) uses four saved numeric configurations when available, otherwise varies the first two drivers, or finishes alone. Supply one or two drivers to explore explicitly. spreadPercent defaults to 15 (5 for refine); scalar counts step by whole units. Set palettes:false for geometry only. Ranking minimizes visible volume, mass where density exists, or XY bounding area among eligible concepts. Refine an eligible name using reviewID to explore four neighbors without changing the document. Preview an eligible name with reviewID to stage one undoable edit. Poll plan_status, review_changes, apply_plan or cancel_plan. Keep the latest reviewID. An imageIssue means the measurements and checks are complete without a PNG. A tied or unscored ranking has no leader.
        """, ["action": choice(["drivers","compare","refine","preview"]), "revision": integer,
              "drivers": array(string, min: 1, max: 2, unique: true), "spreadPercent": range(1...50),
              "rankBy": choice(ConceptStudio.Goal.self), "palettes": boolean, "includeImage": boolean,
              "preset": choice(StudioSettings.Preset.self), "yawDegrees": range(-360...360),
              "pitchDegrees": range(-180...180), "requirements": requirementList,
              "name": string, "reviewID": string], requiring: ["revision"])
    }

    func conceptStudio(_ args: Arguments, in doc: SceneDocument) async throws -> (Object, [Data]) {
        try requireRevision(args, in: doc)
        let action: String = try args.optional("action") ?? "compare"
        let base: Set<String> = ["document", "revision", "action"]
        if action == "preview" {
            try args.requireKeys(base.union(["reviewID", "name"]), "Preview needs only the latest reviewID and name.")
            let previous = try conceptReview(args, doc)
            try previous.preview(args.required("name"), in: doc)
            optionReviews.removeObject(forKey: doc)
            return (planStatus(in: doc), [])
        }
        let studio = try ConceptStudio(doc.part.package.manifest)
        let info: [Object] = studio.drivers.map { ["name": $0.name, "value": $0.value, "unit": $0.unit] }
        if action == "drivers" {
            try args.requireKeys(base, "Read drivers with just the current revision.")
            return (["drivers": info, "configurations": studio.configurations.map(\.name),
                     "revision": doc.part.package.manifest.revision], [])
        }
        let setup: ConceptStudio.SetUp
        let review: DesignOptionReview
        let drivers: [String]? = try args.optional("drivers")
        let usePalettes: Bool = try args.optional("palettes") ?? true
        switch action {
        case "compare":
            guard !args.hasAny(["name","reviewID"]) else { throw MCPFailure("Choose refine or preview to reuse a review.") }
            let extra: [Object] = try args.has("requirements") ? args.array("requirements").map { item in
                guard let value = item as? Object else { throw MCPFailure("Supply a named requirement.") }
                return value
            } : []
            review = try DesignOptionReview(doc.part, additional: extra)
            setup = try studio.generate(doc.part, axes: drivers, spread: args.optional("spreadPercent") ?? 15, palettes: usePalettes)
        case "refine":
            guard !args.has("requirements") else { throw MCPFailure("A refinement inherits the same checks.") }
            let previous = try conceptReview(args, doc)
            let seed = try ConceptStudio.seed(args.required("name"), from: previous, in: doc.part)
            setup = try studio.generate(doc.part, axes: drivers, spread: args.optional("spreadPercent") ?? 5, palettes: usePalettes, seed: seed)
            review = try previous.next(doc.part, branches: nil).0
        default: throw MCPFailure("Choose drivers, compare, refine or preview.")
        }
        let goal = try args.choice("rankBy", as: ConceptStudio.Goal.self) ?? .volume
        let preset = try args.choice("preset", as: StudioSettings.Preset.self) ?? .cinema
        let yaw: Double = try args.optional("yawDegrees") ?? 0
        let pitch: Double = try args.optional("pitchDegrees") ?? 0
        let (data, pictures) = try await review.compare(setup.options, in: doc, preset: preset,
            image: args.optional("includeImage") ?? true, orbit: SIMD2(yaw, pitch), presentation: .conceptSheet)
        var result = data
        result["source"] = setup.source
        result["drivers"] = info
        result["axes"] = setup.axes
        result["rankBy"] = goal.rawValue
        let rows = data["alternatives"] as? [Object] ?? []
        result["ranking"] = goal.ranking(rows)
        result["leader"] = goal.leader(rows)
        result["eligibleCount"] = rows.filter { $0["eligible"] as? Bool == true }.count
        if let original = data["original"] as? Object, let baseline = goal.score(original) {
            result["baselineScore"] = baseline
            result["alternatives"] = rows.map { row -> Object in
                guard let score = goal.score(row) else { return row }
                var scored = row
                scored["score"] = score
                scored["scoreDelta"] = score - baseline
                return scored
            }
        }
        optionReviews.setObject(review, forKey: doc)
        return (result, pictures)
    }

    private func conceptReview(_ args: Arguments, _ doc: SceneDocument) throws -> DesignOptionReview {
        guard let review = optionReviews.object(forKey: doc), review.id == (try args.required("reviewID") as UUID) else {
            throw MCPFailure("Use the latest reviewID and eligible name for this document.")
        }
        return review
    }
}
