import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static var driveProperties: Object {
        ["bodyIDs": ["type": "array", "items": string, "minItems": 2, "maxItems": 2, "uniqueItems": true] as Object,
         "samples": ["type": "integer", "minimum": 2, "maximum": 61] as Object,
         "startFraction": number, "endFraction": number, "oneTooth": boolean, "adaptive": boolean,
         "minimumClearanceMM": number, "maximumClearanceMM": number]
    }

    static var checkDriveTool: Tool {
        var fields = driveProperties
        fields.merge(["revision": integer, "planId": string, "studyID": string, "index": integer,
                      "cornerIndex": integer, "configurationID": string, "variation": variationSchema]) { old, _ in old }
        return tool("check_drive", "Sample the saved motor for one pair of bodyIDs. Measures positive clearance, contact and overlap on 2–61 poses (default 9), including both endpoints. Use fractions 0–1 or oneTooth true for one pitch from startFraction on two directly meshed native gears. Optional inclusive minimumClearanceMM and maximumClearanceMM. Contact fails. Reports sampled extrema and inspection fields for inspect_clearance. Default checks only samples. With adaptive true, samples is a measurement budget. Bound travel between poses and inspect driveStatus (clear, violation or unresolved). Only clear passes. fixedSeparation reports a lower bound from a coordinate unchanged by either stage. axialSymmetry identifies a solid whose rotation preserves the gap for both limits. eccentricity reports a turned body's offset from its fixed rotation axis. Applies only to this pair. Accepts a ready planId, studyID with index and optional cornerIndex, or temporary variation.",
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
                if step.stage.kind == .gear || step.stage.kind == .worm, teeth[driver] != nil {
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

    static func measureDrive(_ args: Arguments, source: InspectionSource, geometry: GeometryService)
        async throws -> DriveClearanceReport {
        let ids: [CADID] = try args.required("bodyIDs")
        let pair = try DrivePair(ids, in: source.part)
        let count: Int = try args.optional("samples") ?? 9
        let adaptive: Bool = try args.optional("adaptive") ?? false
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
            let clock = pair.motor.drive.clock
            guard !clock.stalled else { throw MCPFailure("A stalled drive cannot advance one tooth.") }
            end = clock.seconds(at: clock.position(start) + 1 / pitches) / clock.duration
            if abs(end - 1) <= 1e-14 { end = 1 }
        }
        guard (2...61).contains(count), start >= 0, start < end, end <= 1 else {
            throw MCPFailure("Choose 2–61 samples over an increasing drive range within 0–1.")
        }
        let scan = try await DriveClearanceScan.run(motor: pair.motor, first: pair.first, second: pair.second,
            start: start, end: end, minimum: minimum, maximum: maximum, count: count, adaptive: adaptive,
            geometry: geometry, validate: source.validate)
        return DriveClearanceReport(pair: pair, scan: scan, minimum: minimum, maximum: maximum)
    }

    static func driveReport(_ args: Arguments, source: InspectionSource, geometry: GeometryService,
                            includeSamples: Bool) async throws -> Object {
        let report = try await measureDrive(args, source: source, geometry: geometry)
        let pair = report.pair, scan = report.scan, minimum = report.minimum, maximum = report.maximum
        let ids = [pair.first.id, pair.second.id]
        let adaptive = !scan.intervals.isEmpty, count = scan.samples.count
        guard let start = scan.samples.first?.fraction, let end = scan.samples.last?.fraction else {
            throw MCPFailure("The drive returned no samples.")
        }
        let worst = scan.worst, failures = scan.failures, unresolved = scan.unresolved
        var inspection: Object = ["bodyIDs": ids.map(\.description), "motorFraction": worst.fraction,
                                  "minimumClearanceMM": minimum]
        inspection["maximumClearanceMM"] = maximum
        inspection["variation"] = source.details["variation"]
        var result: Object = ["sampledOnly": !adaptive, "sampleCount": scan.samples.count, "failedSamples": failures.count,
                              "passed": failures.isEmpty && unresolved.isEmpty,
                              "startFraction": start, "endFraction": end, "samplesPassed": failures.isEmpty,
                              "tightest": scan.low.record, "widest": scan.high.record, "inspection": inspection]
        if adaptive {
            result["driveStatus"] = scan.status
            if let fixed = scan.fixedSeparation {
                result["fixedSeparation"] = ["axis": fixed.axis.rawValue, "minimumMM": fixed.distance] as Object
            }
            if let symmetry = scan.symmetry {
                result["axialSymmetry"] = ["bodyID": symmetry.body.description, "axis": symmetry.axis.rawValue]
            }
            if let orbit = scan.eccentricity {
                result["eccentricity"] = ["bodyID": orbit.body.description, "axis": orbit.axis.rawValue,
                                          "offsetMM": orbit.radius, "orbitDiameterMM": orbit.radius * 2] as Object
            }
            result["intervalCount"] = scan.intervals.count
            result["unresolvedCount"] = unresolved.count
            if includeSamples { result["intervals"] = scan.intervals.map(\.record) }
            if let range = unresolved.first {
                result["firstUnresolved"] = ["startFraction": range.lowerBound, "endFraction": range.upperBound]
                result["problem"] = "Unresolved motor travel from \(range.lowerBound) to \(range.upperBound). Narrow the range or increase the sample budget."
            }
        }
        if !failures.isEmpty {
            result["problem"] = "Drive \(worst.status) at fraction \(worst.fraction), gap \(worst.gap.distance) mm."
        }
        if !adaptive, pair.motor.drive.load == nil, let pitches = pair.pitches {
            let step = pitches * (end - start) / Double(count - 1)
            result["toothPitchesPerStep"] = step
            if step.rounded() >= 1, abs(step - step.rounded()) < 1e-9 {
                result["warning"] = "Every sample repeats the same tooth phase. Try oneTooth with at least three samples."
            }
        }
        if includeSamples { result["samples"] = scan.samples.map(\.record) }
        return result
    }
}

@MainActor protocol MotorCheckReading {
    func saved(in document: SceneDocument, name: String) throws -> SavedDesignChecks
}

/// Keep the exact settings used for the measurement. A refined subrange or a
/// changed draft must never replace a full-drive rule.
@MainActor struct MotorPairReading: MotorCheckReading {
    typealias Object = MacCadMCP.Object
    struct Rule: Equatable {
        var name: String
        var pair: [CADID]
        var minimum: Double
        var maximum: Double?
        var budget: Int

        @MainActor static func editable(in manifest: PartManifest, motor: MotorDrive) throws -> [Rule] {
            let moving = Set(motor.stages.flatMap(\.members))
            return try MacCadMCP.storedChecks(manifest).compactMap { entry in
                guard entry.count == 2, let name = entry["name"] as? String,
                      let drive = entry["drive"] as? Object, drive["adaptive"] as? Bool == true,
                      Set(drive.keys).isSubset(of: ["bodyIDs","adaptive","samples","minimumClearanceMM","maximumClearanceMM"]) else { return nil }
                let args = MacCadMCP.Arguments(values: drive)
                var ids: [CADID] = try args.required("bodyIDs")
                guard ids.count == 2, ids[0] != ids[1] else { return nil }
                if !moving.contains(ids[0]) { ids.reverse() }
                guard moving.contains(ids[0]) else { return nil }
                return try Self(name: name, pair: ids, minimum: args.optional("minimumClearanceMM") ?? 0,
                                maximum: args.optional("maximumClearanceMM"), budget: args.optional("samples") ?? 9)
            }
        }
    }

    let scan: DriveClearanceScan
    let settings: Rule
    let original: Rule?
    let editor, evaluation: UUID
    let revision: UInt64
    let drive: MotorDrive

    static func measure(in document: SceneDocument, motion: MotorDrive.Resolved, settings: Rule, original: Rule?,
                        range: ClosedRange<Double>) async throws -> Self {
        let part = document.part, revision = part.package.manifest.revision
        let bodies = settings.pair.compactMap { part.active[$0].flatMap(part.assembledBody) }
        guard let editor = document.motorEditorID, bodies.count == 2, bodies[0].id != bodies[1].id,
              motion.drive.stages.contains(where: { $0.members.contains(bodies[0].id) }),
              part.rebuildIssues.isEmpty, (2...61).contains(settings.budget) else {
            throw MCPFailure("Choose a moving part and a different body in a fully rebuilt assembly.")
        }
        let scan = try await DriveClearanceScan.run(motor: motion, first: bodies[0], second: bodies[1],
            start: range.lowerBound, end: range.upperBound, minimum: settings.minimum, maximum: settings.maximum,
            count: settings.budget, adaptive: true, geometry: document.geometry) {
                try Task.checkCancellation()
                guard document.motorEditorID == editor, document.part.evaluationID == part.evaluationID,
                      document.part.package.manifest.revision == revision else { throw CancellationError() }
            }
        return Self(scan: scan, settings: settings, original: original, editor: editor,
                    evaluation: part.evaluationID, revision: revision, drive: motion.drive)
    }

    func saved(in document: SceneDocument, name: String) throws -> SavedDesignChecks {
        let manifest = document.part.package.manifest
        guard editor == document.motorEditorID, evaluation == document.part.evaluationID,
              revision == manifest.revision, drive == manifest.motorDrive,
              scan.samples.first?.fraction == 0, scan.samples.last?.fraction == 1 else {
            throw MCPFailure("Check the full saved drive again before saving this pair.")
        }
        var args: Object = ["bodyIDs": settings.pair.map(\.description), "minimumClearanceMM": settings.minimum,
                            "samples": settings.budget, "adaptive": true]
        args["maximumClearanceMM"] = settings.maximum
        let entry: Object = ["name": name.trimmingCharacters(in: .whitespacesAndNewlines), "drive": args]
        var list = try MacCadMCP.storedChecks(manifest)
        if let original {
            guard settings.pair == original.pair, try Rule.editable(in: manifest, motor: drive).contains(original),
                  let i = list.firstIndex(where: { $0["name"] as? String == original.name }) else {
                throw MCPFailure("Choose the saved pair again or start a new check.")
            }
            list[i] = entry
        } else { list.append(entry) }
        _ = try DesignRequirements(.init(values: ["requirements": list]))
        return try SavedDesignChecks(json: JSONSerialization.data(withJSONObject: list), in: manifest)
    }
}

/// Native motor editor and MCP checks share the same exact-solid measurements and interval decisions.
struct DriveClearanceScan {
    typealias Object = MacCadMCP.Object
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
    struct Interval {
        let range: ClosedRange<Double>
        let status: String
        let travel: Double
        var record: Object {
            ["startFraction": range.lowerBound, "endFraction": range.upperBound,
             "status": status, "travelBoundMM": travel]
        }
    }

    let samples: [Sample]
    let intervals: [Interval]
    let fixedSeparation: (axis: MotorDrive.Axis, distance: Double)?
    let symmetry: (body: CADID, axis: MotorDrive.Axis)?
    let eccentricity: MotorDrive.Resolved.EccentricRotation?
    let low, high, worst: Sample
    var failures: [Sample] { samples.filter { $0.status != "clear" } }
    var unresolved: [ClosedRange<Double>] { intervals.compactMap { $0.status == "unresolved" ? $0.range : nil } }
    var status: String { !failures.isEmpty ? "violation" : unresolved.isEmpty ? "clear" : "unresolved" }

    @MainActor static func run(motor: MotorDrive.Resolved, first: EvaluatedBody, second: EvaluatedBody,
                               start: Double, end: Double, minimum: Double, maximum: Double?,
                               count: Int, adaptive: Bool, geometry: GeometryService,
                               validate: @MainActor () throws -> Void) async throws -> Self {
        func measure(_ fraction: Double) async throws -> Sample {
            try Task.checkCancellation()
            try validate()
            let gap = try await geometry.clearance(between: first, and: second, in: motor.pose(at: fraction))
            let status = ClearanceReport.Status(gap, minimum: minimum)
            let high = status == .clear && maximum.map { gap.exceeds($0) } == true
            return Sample(fraction: fraction, gap: gap, status: high ? "aboveMaximum" : status.rawValue,
                          degrees: motor.inputAngle * motor.drive.clock.position(fraction) * 180 / .pi)
        }
        var symmetry: (body: CADID, axis: MotorDrive.Axis)?
        var eccentricity: MotorDrive.Resolved.EccentricRotation?
        let fixed = adaptive ? motor.fixedSeparation(between: first, and: second) : nil
        var samples = [Sample]()
        var intervals = [Interval]()
        var pending = [(Sample, Sample)]()
        if adaptive {
            let left = try await measure(start), right = try await measure(end)
            samples = [left, right]
            if left.status == "clear", right.status == "clear",
               abs(left.gap.distance - right.gap.distance) <= 1e-7,
               maximum != nil || (fixed?.distance ?? 0) <= minimum + 1e-7 {
                symmetry = try await motor.invariantPair(between: first, and: second, using: geometry)
            }
            if left.status == "clear", right.status == "clear", symmetry == nil,
               maximum != nil || (fixed?.distance ?? 0) <= minimum + 1e-7 {
                eccentricity = try await motor.eccentricRotation(between: first, and: second, using: geometry)
            }
            // Whole turns can alias at both endpoints and every dyadic midpoint.
            // Visit the opposite center position first, retaining both intervals.
            if let orbit = eccentricity, count >= 3, (end - start) * orbit.turns >= 1,
               start + 0.5 / orbit.turns > start, start + 0.5 / orbit.turns < end {
                let opposite = try await measure(start + 0.5 / orbit.turns)
                samples.append(opposite)
                pending = [(left, opposite), (opposite, right)]
            } else {
                pending.append((left, right))
            }
            // Bisect breadth first. At any interior pose the variation spent reaching it
            // from both ends must fit inside the same total point-travel budget.
            while !pending.isEmpty {
                let (a, b) = pending.removeFirst()
                let range = a.fraction...b.fraction
                let travel = eccentricity?.variation(over: b.fraction - a.fraction)
                    ?? motor.gapTravelBound(between: first, and: second, in: range)
                let mean = (a.gap.distance + b.gap.distance) / 2
                // Transverse travel cannot close a fixed gap. It can still widen
                // the true distance, so keep the full upper bound for a maximum.
                let diameter = eccentricity.map { 2 * $0.radius + 1e-8 } ?? .infinity
                let lower = max(mean - travel / 2, fixed?.distance ?? 0,
                                max(a.gap.distance, b.gap.distance) - diameter)
                let upper = min(mean + travel / 2, min(a.gap.distance, b.gap.distance) + diameter)
                let middle = a.fraction + (b.fraction - a.fraction) / 2
                let status: String
                if a.status != "clear" || b.status != "clear" {
                    status = "violation"
                } else if symmetry != nil || travel == 0 || (lower > minimum + 1e-7 && (maximum.map { upper < $0 - 1e-7 } ?? true)) {
                    status = "clear"
                } else if samples.count < count && a.fraction < middle && middle < b.fraction {
                    let mid = try await measure(middle)
                    samples.append(mid)
                    pending.append((a, mid))
                    pending.append((mid, b))
                    continue
                } else {
                    status = "unresolved"
                }
                intervals.append(.init(range: range, status: status, travel: travel))
            }
            samples.sort { $0.fraction < $1.fraction }
            intervals.sort { $0.range.lowerBound < $1.range.lowerBound }
        } else {
            for i in 0..<count {
                let fraction = i == count - 1 ? end : start + (end - start) * Double(i) / Double(count - 1)
                guard samples.last.map({ $0.fraction < fraction }) ?? true else {
                    throw MCPFailure("Increase the drive range to sample distinct positions.")
                }
                samples.append(try await measure(fraction))
            }
        }
        try validate()
        guard let low = samples.min(by: {
            if $0.gap.distance == $1.gap.distance { return $0.gap.overlapVolume > $1.gap.overlapVolume }
            return $0.gap.distance < $1.gap.distance
        }), let high = samples.max(by: { $0.gap.distance < $1.gap.distance }) else {
            throw MCPFailure("The drive returned no samples.")
        }
        // Prefer contact, overlap or a shortfall. If even the smallest
        // gap exceeds the upper bound, replay the widest one.
        let tooWide = high.status == "aboveMaximum" && (low.status == "clear" || low.status == "aboveMaximum")
        let worst = tooWide ? high : low
        return Self(samples: samples, intervals: intervals, fixedSeparation: fixed, symmetry: symmetry, eccentricity: eccentricity, low: low, high: high, worst: worst)
    }
}
