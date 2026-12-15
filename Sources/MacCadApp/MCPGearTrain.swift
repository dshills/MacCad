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
        var sum: Int { pinion + wheel }
        var reduction: Double { Double(wheel) / Double(pinion) }
    }

    struct Train: Sendable {
        let first: Stage
        let second: Stage?
        let reduction, errorPercent, width: Double
        var blankVolume: Double { first.blankVolume + (second?.blankVolume ?? 0) }
        var blankMass: Double { first.blankMass + (second?.blankMass ?? 0) }
        var patterns: Int {
            guard let second else { return 2 }
            return 2 + (first.pinion == second.pinion ? 0 : 1) + (first.wheel == second.wheel ? 0 : 1)
        }
        var largest: Int { max(first.wheel, second?.wheel ?? 0) }

        func ranksAhead(of other: Self, by objective: Objective) -> Bool {
            if abs(errorPercent) != abs(other.errorPercent) { return abs(errorPercent) < abs(other.errorPercent) }
            switch objective {
            case .mass where blankMass != other.blankMass: return blankMass < other.blankMass
            case .stock where blankVolume != other.blankVolume: return blankVolume < other.blankVolume
            case .workshop where patterns != other.patterns: return patterns < other.patterns
            default: break
            }
            return (abs(errorPercent), largest, width, first.pinion, first.wheel, second?.pinion ?? 0) <
            (abs(other.errorPercent), other.largest, other.width, other.first.pinion, other.first.wheel, other.second?.pinion ?? 0)
        }
    }

    let layout: Layout
    let target, module, faceWidth, bore, gap, thinning, tolerance: Double
    let maximumOD, centerDistance, maximumWidth: Double?
    let objective: Objective
    let maxBlankMass: Double?
    let maxPatterns: Int?
    let rank: Int
    let motorRPM: Double?

    @MainActor init(_ args: MacCadMCP.Arguments, planetary: Bool = false) throws {
        objective = try args.choice("objective",as:Objective.self) ?? .compact
        maxPatterns = try args.optional("maxGearPatterns")
        maxBlankMass = try args.optional("maxBlankMassGrams")
        guard planetary || (2...4).contains(maxPatterns ?? 4),
              maxBlankMass.map({ $0.isFinite && $0 > 0 }) ?? true else {
            throw MCPFailure("Use 2–4 external gear patterns and a positive blank mass limit.")
        }
        layout = try args.choice("layout", as: Layout.self) ?? .pair
        target = try args.required("reduction")
        module = try args.required("moduleMM")
        faceWidth = try args.required("faceWidthMM")
        bore = try args.optional("boreDiameterMM") ?? 0
        gap = try args.optional("stageGapMM") ?? 1
        thinning = try args.optional("toothThinningMM") ?? 0.05 * module
        tolerance = try args.optional("maxErrorPercent") ?? 0
        maximumOD = try args.optional("maxOutsideDiameterMM")
        maximumWidth = try args.optional("maxWidthMM")
        centerDistance = try args.optional("centerDistanceMM")
        rank = try args.optional("rank") ?? 1
        motorRPM = try args.optional("motorRPM")
        if let motorRPM, !(0.1...3000).contains(abs(motorRPM)) {
            throw MCPFailure("Use a signed motor speed of 0.1–3000 RPM.")
        }
        guard (1...100).contains(target), (0...25).contains(tolerance), (1...10).contains(rank),
              SpurGearParameters.moduleRange.contains(module), SpurGearParameters.faceWidthRange.contains(faceWidth),
              bore == 0 || (0.002...300).contains(bore), (0.001...1000).contains(gap),
              SpurGearParameters.toothThinningRange(module: module).contains(thinning),
              [maximumOD, maximumWidth, centerDistance].compactMap({ $0 }).allSatisfy({ $0.isFinite && $0 > 0 }) else {
            throw MCPFailure("Check reduction, lengths and rank. Use a zero bore or at least 0.002 mm, and tooth thinning up to module / 4.")
        }
        if layout == .pair && args.values["stageGapMM"] != nil {
            throw MCPFailure("stageGapMM applies only to inline or reverted two-stage layouts.")
        }
    }

    struct Report: Sendable {
        var feasible = 0
        var matching = 0
        var best = [Train]()
    }

    func solve() throws -> Report {
        let sizes = SpurGearParameters.teethRange.filter { n in
            guard let gear = try? SpurGearParameters(teeth: n, module: module, faceWidth: faceWidth,
                                                     boreDiameter: bore, toothThinning: thinning) else { return false }
            return gear.outsideDiameter <= (maximumOD ?? .infinity) + 1e-9
        }
        func volume(_ teeth: Int) -> Double {
            let diameter = Double(teeth + 2) * module
            return Double.pi * faceWidth / 4 * (diameter * diameter - bore * bore)
        }
        var pairs = [Stage]()
        for a in sizes {
            for b in sizes where b >= a {
                let first = volume(a), second = volume(b)
                let pair = Stage(pinion:a, wheel:b, blankVolume:first+second,
                                 blankMass:(first*7850 + second*8500)*1e-6)
                if let centerDistance, abs(Double(pair.sum) * module / 2 - centerDistance) > 1e-7 { continue }
                pairs.append(pair)
            }
        }
        var report = Report()
        let half = module / 2
        func consider(_ a: Stage, _ b: Stage?) {
            // Work in half-modules. Include the full addendum circles even
            // when a rotated tooth falls short of an axis-aligned bound.
            var left = -a.pinion, right = a.sum + a.wheel
            if let b {
                let output = layout == .reverted ? 0 : a.sum + b.sum
                left = min(left, a.sum - b.pinion, output - b.wheel)
                right = max(right, a.sum + b.pinion, output + b.wheel)
            }
            let width = Double(right - left + 4) * half
            if let maximumWidth, width > maximumWidth + 1e-9 { return }
            let ratio = Double(a.wheel * (b?.wheel ?? 1)) / Double(a.pinion * (b?.pinion ?? 1))
            let error = 100 * (ratio - target) / target
            let train = Train(first:a, second:b, reduction:ratio, errorPercent:error, width:width)
            if let maxBlankMass, train.blankMass > maxBlankMass + 1e-9 { return }
            if let maxPatterns, train.patterns > maxPatterns { return }
            report.feasible += 1
            if abs(error) <= tolerance + 1e-10 { report.matching += 1 }
            if report.best.count == 10 && abs(error) > abs(report.best[9].errorPercent) { return }
            let index = report.best.firstIndex { train.ranksAhead(of: $0, by:objective) } ?? report.best.count
            if index < 10 {
                report.best.insert(train, at: index)
                if report.best.count > 10 { report.best.removeLast() }
            }
        }
        let equalCenters = Dictionary(grouping: pairs, by: \.sum)
        for a in pairs {
            try Task.checkCancellation()
            switch layout {
            case .pair: consider(a, nil)
            case .reverted:
                for b in equalCenters[a.sum] ?? [] { consider(a, b) }
            case .inline:
                for b in pairs { consider(a, b) }
            }
        }
        return report
    }
}

extension MacCadMCP {
    static var gearTrainTool: Tool {
        Tool("maccad_design_gear_train", "Find editable 20° external spur gears for a reduction (input speed / output speed). No document needed. Use pair for one stage, inline for two stages or reverted for two with coaxial input and output. Each stage ratio is at least one. centerDistanceMM constrains each stage. maxWidthMM spans the tip circles along X. maxErrorPercent defaults to zero. Returns up to ten ranks by absolute ratio error, then objective (compact, stock volume, mass or workshop pattern count), largest OD and width. maxGearPatterns limits distinct steel pinion and brass wheel blanks. maxBlankMassGrams uses 7850 and 8500 kg/m³, plus preview_plan steps for one matching rank (default 1). Steps include Gear Mesh constraints and initial clearance checks. Add signed motorRPM to save a drive for one output turn, replacing any previous drive on apply. Use a new document. No shafts are generated.",
             ["layout": choice(GearTrainSearch.Layout.allCases.map(\.rawValue)),
              "objective": choice(GearTrainSearch.Objective.allCases.map(\.rawValue)), "maxBlankMassGrams": number,
              "maxGearPatterns": ["type":"integer","minimum":2,"maximum":4] as Object,
              "reduction": range(1...100), "moduleMM": range(SpurGearParameters.moduleRange),
              "faceWidthMM": range(SpurGearParameters.faceWidthRange), "stageGapMM": range(0.001...1000),
              "boreDiameterMM": range(0...300), "toothThinningMM": range(0...1.25),
              "maxOutsideDiameterMM": range(0.001...1000), "centerDistanceMM": range(0.001...1000),
              "maxWidthMM": range(0.001...1000), "maxErrorPercent": range(0...25),
              "motorRPM": range(-3000...3000),
              "rank": ["type": "integer", "minimum": 1, "maximum": 10] as Object],
             requiring: ["reduction", "moduleMM", "faceWidthMM"], readOnly: true)
    }

    static func designGearTrain(_ args: Arguments) async throws -> Object {
        let search = try GearTrainSearch(args)
        let worker = Task.detached(priority: .userInitiated) { try search.solve() }
        let report = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
        let scale = search.module / 2
        func describe(_ stage: GearTrainSearch.Stage) -> Object {
            ["pinionTeeth": stage.pinion, "wheelTeeth": stage.wheel, "reduction": stage.reduction,
             "centerDistanceMM": Double(stage.sum) * scale]
        }
        let matches = report.best.enumerated().map { i, train -> Object in
            let stages = [train.first, train.second].compactMap { $0 }.map(describe)
            let depth = train.second == nil ? search.faceWidth : search.faceWidth * 2 + search.gap
            return ["rank": i + 1, "accepted": i < report.matching, "reduction": train.reduction,
                    "errorPercent": train.errorPercent, "stages": stages, "gearPatterns":train.patterns,
                    "outsideDiameterMM": Double(train.largest + 2) * search.module,
                    "blankVolumeMM3":train.blankVolume, "blankMassGrams":train.blankMass,
                    "sizeMM": [train.width, Double(train.largest + 2) * search.module, depth]]
        }
        var answer: Object = ["layout": search.layout.rawValue, "objective":search.objective.rawValue, "targetReduction": search.target,
                              "sameRotation": search.layout != .pair, "maxErrorPercent": search.tolerance,
                              "feasibleCount": report.feasible, "matchingCount": report.matching,
                              "candidates": matches, "rank": search.rank]
        if report.feasible == 0 {
            answer["status"] = "noLayout"
            answer["message"] = "No valid tooth counts fit. Check the bore, module, center distance and package limits."
        } else if report.matching == 0 {
            answer["status"] = "ratioMiss"
            answer["message"] = "Review the nearest reductions before changing the error allowance or layout."
        } else if search.rank > report.matching {
            answer["status"] = "rankUnavailable"
            answer["message"] = "Choose a rank marked accepted."
        } else {
            answer["status"] = "matched"
            answer["steps"] = gearSteps(search, train: report.best[search.rank - 1])
        }
        return answer
    }

    private static func gearSteps(_ search: GearTrainSearch, train: GearTrainSearch.Train) -> [Object] {
        var steps = [Object](), ids = [String]()
        func add(_ command: String, _ arguments: Object, alias: String? = nil) {
            var step: Object = ["command": "maccad_\(command)", "arguments": arguments]
            step["as"] = alias
            steps.append(step)
        }
        let intermediateX = Double(train.first.sum) * search.module / 2
        func stage(_ n: Int, _ stage: GearTrainSearch.Stage) {
            func gear(_ role: String, teeth: Int, appearance: String) -> String {
                let key = role + String(n)
                let body = "$\(key).bodyID"
                add("spur_gear", ["teeth": teeth, "module": search.module, "faceWidth": search.faceWidth,
                                  "boreDiameter": search.bore, "toothThinning": search.thinning], alias: key)
                add("set_body", ["body": body, "name": "Stage \(n) \(role) · \(teeth)T", "appearance": appearance, "densityKgM3":role == "pinion" ? 7850 : 8500])
                ids.append(body)
                return body
            }
            let parent = gear("pinion", teeth: stage.pinion, appearance: "turnedSteel")
            let child = gear("wheel", teeth: stage.wheel, appearance: "turnedBrass")
            if n == 2 {
                let z = search.faceWidth + search.gap
                add("move_body", ["body": parent, "translationMM": [intermediateX, 0, z]])
                // The authored line of centers chooses which side the mesh
                // occupies. Reverted pairs face back toward the input.
                if search.layout == .inline {
                    let x = intermediateX + Double(stage.sum) * search.module / 2
                    add("move_body", ["body": child, "translationMM": [x, 0, z]])
                }
            }
            add("suggest_joints", ["parentBody": parent, "childBody": child], alias: "mesh\(n)")
            let source = "$mesh\(n).items.0.arguments"
            add("create_joint", ["name": "Stage \(n) mesh", "kind": "gearMesh",
                                 "parent": source + ".parent", "child": source + ".child"])
        }
        stage(1, train.first)
        if let second = train.second { stage(2, second) }
        if let rpm = search.motorRPM {
            var motor: [Object] = [
                ["body": ids[0], "axis": "z", "kind": "motor", "pivot": [0, 0, 0]],
                ["body": ids[1], "driver": ids[0], "axis": "z", "kind": "gear", "pivot": [intermediateX, 0, 0]]
            ]
            if let second = train.second {
                let x = search.layout == .reverted ? 0 : intermediateX + Double(second.sum) * search.module / 2
                motor[1]["followers"] = [ids[2]]
                motor.append(["body": ids[3], "driver": ids[2], "axis": "z", "kind": "gear", "pivot": [x, 0, 0]])
            }
            let drive: Object = ["rpm": rpm, "turns": train.reduction, "stages": motor]
            add("motor", ["action": "save", "drive": drive])
        }
        add("check_clearances", ["bodyIDs": ids, "requireClear": true])
        return steps
    }
}
