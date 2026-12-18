import Foundation
import MacCadCore

/// Straight, unshifted external pairs. Enumerate only tooth counts the
/// native feature accepts for the chosen bore, module and face width.
struct GearTrainSearch: Sendable {
    enum Objective: String, CaseIterable, Sendable { case compact, mass, stock, workshop }
    enum Layout: String, CaseIterable, Sendable { case pair, inline, reverted }

    struct Stage: Sendable {
        let pinion, wheel: Int
        let blankVolume, blankMass: Double
        var sum: Int { pinion + wheel }; var reduction: Double { Double(wheel) / Double(pinion) }
    }

    struct Train: Sendable {
        let first: Stage; let second: Stage?
        let reduction, errorPercent, width: Double
        var blankVolume: Double { first.blankVolume + (second?.blankVolume ?? 0) }
        var blankMass: Double { first.blankMass + (second?.blankMass ?? 0) }
        var patterns: Int { second.map { 2 + (first.pinion == $0.pinion ? 0 : 1) + (first.wheel == $0.wheel ? 0 : 1) } ?? 2 }
        var largest: Int { max(first.wheel, second?.wheel ?? 0) }

        func ranksAhead(of other: Self, by objective: Objective) -> Bool {
            if abs(errorPercent) != abs(other.errorPercent) { return abs(errorPercent) < abs(other.errorPercent) }
            switch objective {
            case .mass where blankMass != other.blankMass: return blankMass < other.blankMass
            case .stock where blankVolume != other.blankVolume: return blankVolume < other.blankVolume
            case .workshop where patterns != other.patterns: return patterns < other.patterns
            default: break
            }
            return (abs(errorPercent), largest, width, first.pinion, first.wheel, second?.pinion ?? 0)
                < (abs(other.errorPercent), other.largest, other.width, other.first.pinion, other.first.wheel, other.second?.pinion ?? 0)
        }
    }

    let layout: Layout; let objective: Objective; let rank: Int; let maxPatterns: Int?
    let target, module, faceWidth, bore, gap, thinning, tolerance: Double
    let maximumOD, centerDistance, maximumWidth, maxBlankMass, motorRPM: Double?

    @MainActor init(_ args: MacCadMCP.Arguments, planetary: Bool = false) throws {
        objective = try args.choice("objective", as: Objective.self) ?? .compact
        maxPatterns = try args.optional("maxGearPatterns"); maxBlankMass = try args.optional("maxBlankMassGrams")
        guard planetary || (2...4).contains(maxPatterns ?? 4), maxBlankMass.map({ $0.isFinite && $0 > 0 }) ?? true else {
            throw MCPFailure("Use 2–4 external gear patterns and a positive blank mass limit.")
        }
        layout = try args.choice("layout", as: Layout.self) ?? .pair
        target = try args.required("reduction"); module = try args.required("moduleMM"); faceWidth = try args.required("faceWidthMM")
        bore = try args.optional("boreDiameterMM") ?? 0; gap = try args.optional("stageGapMM") ?? 1
        thinning = try args.optional("toothThinningMM") ?? 0.05 * module; tolerance = try args.optional("maxErrorPercent") ?? 0
        maximumOD = try args.optional("maxOutsideDiameterMM"); maximumWidth = try args.optional("maxWidthMM")
        centerDistance = try args.optional("centerDistanceMM"); rank = try args.optional("rank") ?? 1; motorRPM = try args.optional("motorRPM")
        if let motorRPM, !(0.1...3000).contains(abs(motorRPM)) { throw MCPFailure("Use a signed motor speed of 0.1–3000 RPM.") }
        guard (1...100).contains(target), (0...25).contains(tolerance), (1...10).contains(rank),
              SpurGearParameters.moduleRange.contains(module), SpurGearParameters.faceWidthRange.contains(faceWidth),
              bore == 0 || (0.002...300).contains(bore), (0.001...1000).contains(gap),
              SpurGearParameters.toothThinningRange(module: module).contains(thinning),
              [maximumOD, maximumWidth, centerDistance].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw MCPFailure("Check reduction, lengths and rank. Use a zero bore or at least 0.002 mm, and tooth thinning up to module / 4.")
        }
        if layout == .pair && args.has("stageGapMM") { throw MCPFailure("stageGapMM applies only to inline or reverted two-stage layouts.") }
    }

    struct Report: Sendable { var feasible = 0, matching = 0, best = [Train]() }

    func solve() throws -> Report {
        let sizes = SpurGearParameters.teethRange.filter {
            (try? SpurGearParameters(teeth: $0, module: module, faceWidth: faceWidth, boreDiameter: bore, toothThinning: thinning))
                .map { $0.outsideDiameter <= (maximumOD ?? .infinity) + 1e-9 } ?? false
        }
        func volume(_ n: Int) -> Double { let d = Double(n + 2) * module; return .pi * faceWidth / 4 * (d * d - bore * bore) }
        var pairs = [Stage]()
        for a in sizes {
            for b in sizes where b >= a {
                let first = volume(a), second = volume(b), pair = Stage(pinion: a, wheel: b, blankVolume: first + second, blankMass: (first * 7850 + second * 8500) * 1e-6)
                if centerDistance.map({ abs(Double(pair.sum) * module / 2 - $0) <= 1e-7 }) ?? true { pairs.append(pair) }
            }
        }
        var report = Report()
        let half = module / 2
        func consider(_ a: Stage, _ b: Stage?) {
            // Work in half-modules, including full addendum circles even when rotated teeth fall short of axis-aligned bounds.
            var left = -a.pinion, right = a.sum + a.wheel
            if let b {
                let output = layout == .reverted ? 0 : a.sum + b.sum
                left = min(left, a.sum - b.pinion, output - b.wheel); right = max(right, a.sum + b.pinion, output + b.wheel)
            }
            let width = Double(right - left + 4) * half
            if let maximumWidth, width > maximumWidth + 1e-9 { return }
            let ratio = Double(a.wheel * (b?.wheel ?? 1)) / Double(a.pinion * (b?.pinion ?? 1)), error = 100 * (ratio - target) / target
            let train = Train(first: a, second: b, reduction: ratio, errorPercent: error, width: width)
            if (maxBlankMass.map { train.blankMass > $0 + 1e-9 } ?? false) || (maxPatterns.map { train.patterns > $0 } ?? false) { return }
            report.feasible += 1; if abs(error) <= tolerance + 1e-10 { report.matching += 1 }
            if report.best.count == 10 && abs(error) > abs(report.best[9].errorPercent) { return }
            let index = report.best.firstIndex { train.ranksAhead(of: $0, by: objective) } ?? report.best.count
            if index < 10 { report.best.insert(train, at: index); if report.best.count > 10 { report.best.removeLast() } }
        }
        let equalCenters = Dictionary(grouping: pairs, by: \.sum)
        for a in pairs {
            try Task.checkCancellation()
            switch layout {
            case .pair: consider(a, nil)
            case .reverted: for b in equalCenters[a.sum] ?? [] { consider(a, b) }
            case .inline: for b in pairs { consider(a, b) }
            }
        }
        return report
    }
}

extension MacCadMCP {
    static func gearDesignSchema(_ extra: Object) -> Object {
        (["reduction": range(1...100), "moduleMM": range(SpurGearParameters.moduleRange), "faceWidthMM": range(SpurGearParameters.faceWidthRange),
          "boreDiameterMM": range(0...300), "toothThinningMM": range(0...1.25), "maxOutsideDiameterMM": range(0.001...1000),
          "centerDistanceMM": range(0.001...1000), "maxBlankMassGrams": number, "maxErrorPercent": range(0...25),
          "motorRPM": range(-3000...3000), "rank": intRange(1...10)] as Object).merging(extra) { _, v in v }
    }

    static func finalizeGearSearch(_ result: inout Object, feasible: Int, matched: Int, rank: Int,
                                   noLayout: String, ratioMiss: String, rankUnavailable: String, steps: () -> [Object]) {
        if feasible == 0 { result["status"] = "noLayout"; result["message"] = noLayout }
        else if matched == 0 { result["status"] = "ratioMiss"; result["message"] = ratioMiss }
        else if rank > matched { result["status"] = "rankUnavailable"; result["message"] = rankUnavailable }
        else { result["status"] = "matched"; result["steps"] = steps() }
    }

    static var gearTrainTool: Tool {
        Tool("maccad_design_gear_train", "Find editable 20° external spur gears for a reduction (input speed / output speed). No document needed. Use pair for one stage, inline for two stages or reverted for two with coaxial input and output. Each stage ratio is at least one. centerDistanceMM constrains each stage. maxWidthMM spans the tip circles along X. maxErrorPercent defaults to zero. Returns up to ten ranks by absolute ratio error, then objective (compact, stock volume, mass or workshop pattern count), largest OD and width. maxGearPatterns limits distinct steel pinion and brass wheel blanks. maxBlankMassGrams uses 7850 and 8500 kg/m³, plus preview_plan steps for one matching rank (default 1). Steps include Gear Mesh constraints and initial clearance checks. Add signed motorRPM to save a drive for one output turn, replacing any previous drive on apply. Use a new document. No shafts are generated.",
             gearDesignSchema(["layout": choice(GearTrainSearch.Layout.self), "objective": choice(GearTrainSearch.Objective.self),
                               "maxGearPatterns": intRange(2...4), "stageGapMM": range(0.001...1000), "maxWidthMM": range(0.001...1000)]),
             requiring: ["reduction", "moduleMM", "faceWidthMM"], readOnly: true)
    }

    static func designGearTrain(_ args: Arguments) async throws -> Object {
        let search = try GearTrainSearch(args), report = try await runDetached { try search.solve() }, scale = search.module / 2
        let matches = report.best.enumerated().map { i, train -> Object in
            let stages = [train.first, train.second].compactMap { $0 }.map {
                ["pinionTeeth": $0.pinion, "wheelTeeth": $0.wheel, "reduction": $0.reduction, "centerDistanceMM": Double($0.sum) * scale] as Object
            }
            let od = Double(train.largest + 2) * search.module, depth = train.second == nil ? search.faceWidth : search.faceWidth * 2 + search.gap
            return ["rank": i + 1, "accepted": i < report.matching, "reduction": train.reduction, "errorPercent": train.errorPercent,
                    "stages": stages, "gearPatterns": train.patterns, "outsideDiameterMM": od,
                    "blankVolumeMM3": train.blankVolume, "blankMassGrams": train.blankMass, "sizeMM": [train.width, od, depth]]
        }
        var answer: Object = ["layout": search.layout.rawValue, "objective": search.objective.rawValue, "targetReduction": search.target,
                              "sameRotation": search.layout != .pair, "maxErrorPercent": search.tolerance,
                              "feasibleCount": report.feasible, "matchingCount": report.matching, "candidates": matches, "rank": search.rank]
        finalizeGearSearch(&answer, feasible: report.feasible, matched: report.matching, rank: search.rank,
                           noLayout: "No valid tooth counts fit. Check the bore, module, center distance and package limits.",
                           ratioMiss: "Review the nearest reductions before changing the error allowance or layout.",
                           rankUnavailable: "Choose a rank marked accepted.") { gearSteps(search, train: report.best[search.rank - 1]) }
        return answer
    }

    private static func gearSteps(_ search: GearTrainSearch, train: GearTrainSearch.Train) -> [Object] {
        var steps = [Object](), ids = [String]()
        func add(_ c: String, _ a: Object, as k: String? = nil) { steps.append(planStep(c, a, as: k)) }
        let intermediateX = Double(train.first.sum) * search.module / 2
        func stage(_ n: Int, _ stage: GearTrainSearch.Stage) {
            func gear(_ role: String, _ teeth: Int, _ appearance: String) -> String {
                let key = "\(role)\(n)", body = "$\(key).bodyID"
                add("spur_gear", ["teeth": teeth, "module": search.module, "faceWidth": search.faceWidth, "boreDiameter": search.bore, "toothThinning": search.thinning], as: key)
                add("set_body", ["body": body, "name": "Stage \(n) \(role) · \(teeth)T", "appearance": appearance, "densityKgM3": role == "pinion" ? 7850 : 8500])
                ids.append(body); return body
            }
            let parent = gear("pinion", stage.pinion, "turnedSteel"), child = gear("wheel", stage.wheel, "turnedBrass")
            if n == 2 {
                let z = search.faceWidth + search.gap
                add("move_body", ["body": parent, "translationMM": [intermediateX, 0, z]])
                // The authored line of centers chooses which side the mesh occupies. Reverted pairs face back toward the input.
                if search.layout == .inline { add("move_body", ["body": child, "translationMM": [intermediateX + Double(stage.sum) * search.module / 2, 0, z]]) }
            }
            add("suggest_joints", ["parentBody": parent, "childBody": child], as: "mesh\(n)")
            let source = "$mesh\(n).items.0.arguments"
            add("create_joint", ["name": "Stage \(n) mesh", "kind": "gearMesh", "parent": source + ".parent", "child": source + ".child"])
        }
        stage(1, train.first); if let second = train.second { stage(2, second) }
        if let rpm = search.motorRPM {
            var motor: [Object] = [["body": ids[0], "axis": "z", "kind": "motor", "pivot": [0, 0, 0]],
                                   ["body": ids[1], "driver": ids[0], "axis": "z", "kind": "gear", "pivot": [intermediateX, 0, 0]]]
            if let second = train.second {
                let x = search.layout == .reverted ? 0 : intermediateX + Double(second.sum) * search.module / 2
                motor[1]["followers"] = [ids[2]]
                motor.append(["body": ids[3], "driver": ids[2], "axis": "z", "kind": "gear", "pivot": [x, 0, 0]])
            }
            add("motor", ["action": "save", "drive": ["rpm": rpm, "turns": train.reduction, "stages": motor] as Object])
        }
        add("check_clearances", ["bodyIDs": ids, "requireClear": true]); return steps
    }
}
