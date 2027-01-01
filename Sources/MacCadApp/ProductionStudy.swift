import Foundation
import MacCadCore
import SwiftUI

/// A portable recipe references the original faces, never cached geometry.
struct ProductionStudy: Codable, Equatable, Sendable {
    var chain: StackAnalysis.Study
    var settings: ProductionRun.Settings
    var measurements: ProductionMeasurements?
    var motion: ProductionMotion?

    init(_ chain: StackAnalysis.Study) {
        self.chain = chain
        settings = .init(processes: .init(repeating: .init(), count: chain.terms.count))
    }

    static let recipeLimit = 4 * 1024 * 1024

    static func recipe(from data: Data) throws -> Self {
        guard data.count <= recipeLimit else { throw MCPFailure("Use a recipe up to 4 MiB.") }
        let decoded = try JSONDecoder().decode(Self.self, from: data)
        try decoded.chain.validate()
        guard decoded.chain.terms.count == decoded.settings.processes.count,
              decoded.motion.map({ $0.bodyIDs.count == 2 }) ?? true else {
            throw MCPFailure("Check the recipe dimensions and motion.")
        }
        return decoded
    }

    struct Evidence: Encodable, Sendable {
        let spans: [StackAnalysis.Span]
        let measurements: [ProductionMeasurements.Summary]?
        let rowCount: Int
        let motion: ProductionMotion.Envelope?
        let baseline: ProductionRun.Summary
        let meetsTarget: Bool
        let options: [ProductionRun.Option]
        let assumptions = [
            "95% simultaneous binomial bounds across scheduled looks. Simulation precision is conditional on the model, not shop capability.",
            "First failure wins: original stack, thermal excursion, sampled clearance. Histogram and moments show the original temperature.",
            "Normal limits are ±3σ with tails. Triangular and uniform are bounded. Paired deviations reuse whole rows and cannot predict unseen extremes.",
            "Temperature change is uniform with linear free expansion. Preload uses the specified constant stiffness.",
            "Cost is a relative weighted inverse tolerance scale, excluding nominal changes. Measured and locked terms stay fixed. Search is discrete, not exhaustive."
        ]
    }

    @MainActor func evaluate(in doc: SceneDocument, replay: Int? = nil) async throws -> Evidence {
        let part = doc.part
        guard part.rebuildIssues.isEmpty else { throw MCPFailure("Repair the model before running production.") }
        let spans = try await StackAnalysis.measure(chain, in: part, using: doc.geometry)
        let mapping = try settings.processes.map { process -> Int? in
            guard let column = process.column else { return nil }
            guard let measurements else { throw MCPFailure("Import readings for \(column).") }
            return try measurements.columnIndex(column)
        }
        let envelope = try await motion?.measure(in: part, geometry: doc.geometry)
        let lot = try ProductionRun(study: chain, spans: spans, settings: settings,
            columns: mapping, rows: measurements?.rows ?? [],
            clearance: envelope.map { .init(gapMM: $0.minimumGapMM, requiredMM: $0.minimumClearanceMM, overlap: $0.hasOverlap) })
        let evidence = try await calculate(lot, envelope: envelope, replay: replay)
        try Task.checkCancellation()
        guard part.evaluationID == doc.part.evaluationID else { throw MCPFailure("Assembly changed. Rerun the study.") }
        return evidence
    }

    @concurrent private func calculate(_ lot: ProductionRun, envelope: ProductionMotion.Envelope?, replay: Int?) async throws -> Evidence {
        let result = try lot.simulate(lot.original, seed: UInt64(chain.seed), replay: replay)
        let options = settings.optimize ? try lot.optimize() : []
        return Evidence(spans: lot.spans, measurements: measurements?.summaries, rowCount: measurements?.rows.count ?? 0,
                        motion: envelope, baseline: result, meetsTarget: result.meets(settings.targetYield), options: options)
    }
}

extension MacCadMCP {
    static let productionTool = tool("production_run", """
        Run virtual production on a saved tolerance stack (name), or terms + targetMM as in stack_analysis.
        samples (1000–100000) caps runs, seed fixes order. precisionPP > 0 stops at a 95% interval half-width
        in percentage points. targetYield is percent. Optional processes, one per term in order: column names
        paired signed deviations in measurementsCSV (header + rows in mm), or triangular overrides distribution.
        ppmPerC with temperatureChangeC models expansion. Motion measures a pair over joint or motor samples,
        adding the signed stack delta to each gap. optimize compares up to three proposals on fresh draws.
        locked and measured terms are fixed. weight sets relative precision cost. shiftLimitMM permits one
        nominal change. replay selects a 1-based baseline unit. image shows that unit or a representative
        failure. option (1–3) selects a validated plan image instead, with optional exaggeration and hot display.
        includeRecipe returns native recipeJSON including readings. Supply recipeJSON alone with document,
        revision and optional display controls to rerun. This is a read-only estimate, not certification.
        """, axialStackFields.merging([
            "includeRecipe": boolean, "recipeJSON": string,
            "processes": array(modelingObject(["column": string, "triangular": boolean,
                "ppmPerC": range(-1000...1000), "weight": range(0.001...1000000), "locked": boolean], requiring: []), min: 2, max: 32),
            "measurementsCSV": string, "temperatureChangeC": range(-500...500), "motion": productionMotionSchema,
            "precisionPP": range(0...100), "targetYield": range(0.001...100), "optimize": boolean, "shiftLimitMM": range(0...1000),
            "option": intRange(1...3), "replay": intRange(1...100000), "exaggeration": range(1...1000), "hot": boolean
        ]) { _, v in v }, requiring: ["revision"], readOnly: true)

    private func productionInput(_ args: Arguments, in doc: SceneDocument) throws -> ProductionStudy {
        if let recipe: String = try args.optional("recipeJSON") {
            try args.requireKeys(["document", "revision", "recipeJSON", "includeRecipe", "image", "hot",
                                  "exaggeration", "replay", "option"], "Use a recipe without other study settings.")
            return try ProductionStudy.recipe(from: Data(recipe.utf8))
        }
        var chain: StackAnalysis.Study
        if let name: String = try args.optional("name") {
            guard !args.has("terms"), var saved = doc.part.package.manifest.toleranceStudies?[name] else {
                throw MCPFailure("Use a saved stack name or provide terms with targetMM.")
            }
            saved.targetMM = try args.optional("targetMM") ?? saved.targetMM
            saved.samples = try args.optional("samples") ?? saved.samples
            saved.seed = try args.optional("seed") ?? saved.seed
            saved.distribution = try args.optional("distribution") ?? saved.distribution
            saved.stiffnessNPerMM = try args.optional("stiffnessNPerMM") ?? saved.stiffnessNPerMM
            chain = saved
        } else { chain = try stackDefinition(args) }
        var input = ProductionStudy(chain)
        input.motion = try args.optional("motion")
        if let csv: String = try args.optional("measurementsCSV") { input.measurements = try .init(csv: csv) }
        if args.has("processes") { input.settings.processes = try args.required("processes") }
        input.settings.optimize = try args.optional("optimize") ?? false
        try args.update(&input.settings, ("precisionPP", \.precisionPP), ("temperatureChangeC", \.temperatureChangeC),
                        ("targetYield", \.targetYield), ("shiftLimitMM", \.shiftLimitMM))
        return input
    }

    func productionRun(_ args: Arguments, in doc: SceneDocument, pngs: inout [Data]) async throws -> Object {
        try requireRevision(args, in: doc)
        let input = try productionInput(args, in: doc)
        let chain = input.chain
        let replay: Int? = try args.optional("replay")
        let report = try await input.evaluate(in: doc, replay: replay)
        try requireRevision(args, in: doc)
        let option: Int = try args.optional("option") ?? 0
        guard option == 0 || (option > 0 && option <= report.options.count && replay == nil) else {
            throw MCPFailure("Choose a returned option with optimize enabled and omit baseline replay.")
        }
        if try args.optional("image") ?? false {
            let scale: Double = try args.optional("exaggeration") ?? 100
            let hot: Bool = try args.optional("hot") ?? false
            guard (1...1000).contains(scale) else { throw MCPFailure("Choose 1–1000× exaggeration.") }
            let summary = option == 0 ? report.baseline : report.options[option-1].validation
            let unit = summary.selected(replay)
            pngs.append(try ProductionPlate(part: doc.part, spans: report.spans, summary: summary, unit: unit,
                target: chain.targetMM, hot: hot, scale: scale).png())
        }
        var result: Object = ["revision": doc.part.package.manifest.revision, "study": try json(chain),
                              "settings": try json(input.settings), "report": try json(report)]
        if try args.optional("includeRecipe") ?? false {
            result["recipeJSON"] = String(decoding: try JSONEncoder().encode(input), as: UTF8.self)
        }
        return result
    }
}

extension ProductionRun.Summary {
    func selected(_ index: Int?) -> ProductionRun.Unit {
        examples.first(where: { $0.index == index }) ?? examples.first(where: { $0.outcome != .pass }) ?? examples[0]
    }
}
