import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var driveProperties: Object {
        ["bodyIDs": ["type": "array", "items": string, "minItems": 2, "maxItems": 2, "uniqueItems": true] as Object,
         "samples": ["type": "integer", "minimum": 2, "maximum": 61] as Object,
         "startFraction": number, "endFraction": number, "oneTooth": boolean,
         "minimumClearanceMM": number, "maximumClearanceMM": number]
    }

    static var checkDriveTool: Tool {
        var fields = driveProperties
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer,
                      "cornerIndex": integer, "configurationID": string, "variation": variationSchema]) { old, _ in old }
        return tool("check_drive", "Sample the saved motor for one pair of bodyIDs. Measures positive clearance, contact and overlap on 2–61 poses (default 9), including both endpoints. Use fractions 0–1 or oneTooth true for one pitch from startFraction on two directly meshed native gears. Optional inclusive minimumClearanceMM and maximumClearanceMM. Contact fails. Reports sampled extrema and inspection fields for inspect_clearance. No guarantee between samples or for other bodies. Accepts a ready planId, studyID with index and optional cornerIndex, or temporary variation.",
                    fields, requiring: ["revision", "bodyIDs"], readOnly: true)
    }

    struct DrivePair {
        let motor: MotorDrive.Resolved
        let first: EvaluatedBody
        let second: EvaluatedBody
        let pitches: Double?

        init(_ ids: [CADID], in part: PartEvaluation, requireMotion: Bool = true) throws {
            guard part.rebuildIssues.isEmpty else { throw MCPFailure("Repair the rebuild before measuring the drive.") }
            guard ids.count == 2, ids[0] != ids[1] else { throw ClearanceReport.InputError.groups }
            guard let drive = part.package.manifest.motorDrive else { throw MCPFailure("Save a motor first.") }
            let resolved = try drive.resolve(in: part)
            guard !requireMotion || resolved.steps.contains(where: { $0.stage.members.contains(where: ids.contains) }) else {
                throw MCPFailure("Choose at least one body in the saved drive.")
            }
            func body(_ id: CADID) throws -> EvaluatedBody {
                guard let version = part.active[id], let result = part.assembledBody(version) else {
                    throw ClearanceReport.InputError.inactive(id)
                }
                return result
            }
            motor = resolved
            first = try body(ids[0])
            second = try body(ids[1])
            // Use the driven wheel's speed even if the pinion is a compound shaft follower.
            var teeth = [CADID: Int]()
            for feature in part.package.manifest.features {
                guard case .spurGear(let gear) = feature.parameters else { continue }
                for output in feature.outputs where ids.contains(output.bodyId) { teeth[output.bodyId] = gear.teeth }
            }
            pitches = resolved.steps.compactMap { step -> Double? in
                guard let driver = step.stage.driver, let count = teeth[step.stage.body] else { return nil }
                if step.stage.kind == .gear, teeth[driver] != nil {
                    return Double(count) * abs(step.ratio) * drive.turns
                }
                // At either contact, count planet teeth in the rotating carrier frame.
                if step.stage.kind == .planet,
                   let arm = resolved.steps.first(where: { $0.stage.body == driver }),
                   [arm.stage.driver, arm.stage.fixedRing].compactMap({ $0 }).contains(where: ids.contains) {
                    return Double(count) * abs(step.ratio - arm.ratio) * drive.turns
                }
                return nil
            }.first
        }

        func positioned(at fraction: Double, using geometry: GeometryService) async throws -> [EvaluatedBody] {
            guard (0...1).contains(fraction) else { throw MCPFailure("Choose a motorFraction between zero and one.") }
            let pose = motor.pose(at: fraction)
            var bodies = [EvaluatedBody]()
            for body in [first, second] {
                guard let motion = pose[body.id], motion.transform.rotation != .zero || motion.translation != .zero else {
                    bodies.append(body)
                    continue
                }
                let solid = try await geometry.transform(body.scene.solid, by: motion.transform)
                let scene = try await geometry.scene(for: solid)
                bodies.append(.init(version: body.version, scene: scene, rgba: body.rgba))
            }
            return bodies
        }
    }

    static func driveReport(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                            includeSamples: Bool) async throws -> Object {
        let ids: [CADID] = try args.required("bodyIDs")
        let pair = try DrivePair(ids, in: source.part)
        let count: Int = try args.optional("samples") ?? 9
        let start: Double = try args.optional("startFraction") ?? 0
        var end: Double = try args.optional("endFraction") ?? 1
        let minimum: Double = try args.optional("minimumClearanceMM") ?? 0
        let maximum: Double? = try args.optional("maximumClearanceMM")
        guard minimum.isFinite, minimum >= 0, maximum.map({ $0.isFinite && $0 >= minimum }) ?? true else {
            throw MCPFailure("Use finite, nonnegative clearance limits in increasing order.")
        }
        if try args.optional("oneTooth") == true {
            guard args.values["endFraction"] == nil, let pitches = pair.pitches, pitches > 0 else {
                throw MCPFailure("For oneTooth choose directly meshed native gears and omit endFraction.")
            }
            end = start + 1 / pitches
            if abs(end - 1) <= 1e-14 { end = 1 }
        }
        guard (2...61).contains(count), start >= 0, start < end, end <= 1 else {
            throw MCPFailure("Choose 2–61 samples over an increasing drive range within 0–1.")
        }
        struct Sample {
            let fraction: Double
            let gap: BodyClearance
            let status: String
            let degrees: Double
            var record: Object {
                ["motorFraction": fraction, "inputDegrees": degrees, "distanceMM": gap.distance,
                 "overlapMM3": gap.overlapVolume, "status": status]
            }
        }
        var samples = [Sample]()
        for i in 0..<count {
            try source.validate()
            let fraction = i == count - 1 ? end : start + (end - start) * Double(i) / Double(count - 1)
            guard samples.last.map({ $0.fraction < fraction }) ?? true else {
                throw MCPFailure("Increase the drive range to sample distinct positions.")
            }
            let gap = try await geometry.clearance(between: pair.first, and: pair.second, in: pair.motor.pose(at: fraction))
            let status = ClearanceReport.Status(gap, minimum: minimum)
            let high = status == .clear && maximum.map { gap.exceeds($0) } == true
            samples.append(.init(fraction: fraction, gap: gap, status: high ? "aboveMaximum" : status.rawValue,
                                 degrees: pair.motor.inputAngle * fraction * 180 / .pi))
        }
        try source.validate()
        guard let low = samples.min(by: {
            if $0.gap.distance == $1.gap.distance { return $0.gap.overlapVolume > $1.gap.overlapVolume }
            return $0.gap.distance < $1.gap.distance
        }), let high = samples.max(by: { $0.gap.distance < $1.gap.distance }) else {
            throw MCPFailure("The drive returned no samples.")
        }
        let failures = samples.filter { $0.status != "clear" }
        // Prefer contact, overlap or a shortfall. If even the smallest
        // gap exceeds the upper bound, replay the widest one.
        let tooWide = high.status == "aboveMaximum" && (low.status == "clear" || low.status == "aboveMaximum")
        let worst = tooWide ? high : low
        var inspection: Object = ["bodyIDs": ids.map(\.description), "motorFraction": worst.fraction,
                                  "minimumClearanceMM": minimum]
        inspection["maximumClearanceMM"] = maximum
        inspection["variation"] = source.details["variation"]
        var result: Object = ["sampledOnly": true, "sampleCount": count, "failedSamples": failures.count,
                              "startFraction": start, "endFraction": end, "samplesPassed": failures.isEmpty,
                              "tightest": low.record, "widest": high.record, "inspection": inspection]
        if !failures.isEmpty {
            result["problem"] = "Drive \(worst.status) at fraction \(worst.fraction), gap \(worst.gap.distance) mm."
        }
        if let pitches = pair.pitches {
            let step = pitches * (end - start) / Double(count - 1)
            result["toothPitchesPerStep"] = step
            if step.rounded() >= 1, abs(step - step.rounded()) < 1e-9 {
                result["warning"] = "Every sample repeats the same tooth phase. Try oneTooth with at least three samples."
            }
        }
        if includeSamples { result["samples"] = samples.map(\.record) }
        return result
    }
}
