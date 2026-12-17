import Foundation
import simd
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let motorTools: [Tool] = {
        let key = modelingObject(["fraction": number, "value": number], requiring: ["fraction", "value"])
        let track = modelingObject(["keys": ["type": "array", "items": key, "minItems": 2, "maxItems": 128] as Object,
                                    "cycles": integer, "curve": choice(["linear", "smooth"])],
                                   requiring: ["keys", "cycles", "curve"])
        let sliderFields = ["massKg","stiffnessNPerMM","dampingNsPerM","frictionN","gravityMPerS2","lowerMM","upperMM"]
        let slider = modelingObject(Dictionary(uniqueKeysWithValues: sliderFields.map { ($0, number) }), requiring: sliderFields)
        let stage = modelingObject(["body": string, "driver": string, "fixedRing": string, "followers": strings, "reverse": boolean,
            "kind": choice(MotorDrive.Kind.allCases.map(\.rawValue)), "axis": choice(["x", "y", "z"]),
            "pivot": ["type": "array", "items": number, "minItems": 3, "maxItems": 3] as Object,
            "diameterMM": number, "feedMM": number, "spinTurns": number, "track": track,
            "slider": slider, "independentRPM": number, "crossTravel": track, "eccentric": string,
            "transmission": modelingObject(["backlashDegrees":number,"ratchetTeeth":integer], requiring: ["backlashDegrees","ratchetTeeth"]),
            "contact": modelingObject(["roller": string, "wheel": string, "slots": integer],
                                       requiring: ["roller","wheel","slots"])], requiring: ["body", "kind", "axis"])
        let drive = modelingObject(["rpm": number, "turns": number, "intent": indexRequirements,
            "load": modelingObject(["torqueNm": number,"resistanceNm": number,"inertiaKgM2": number],
                                   requiring: ["torqueNm","resistanceNm","inertiaKgM2"]),
            "stages": ["type":"array", "items": stage, "minItems":1, "maxItems":100] as Object], requiring: ["rpm","turns","stages"])
        return [
            indexTool,
            tool("motor", "Start with a motor, then gear, worm, belt, crossedBelt, rack, feed, orbit, carrier, planet, rotateTrack or slideTrack. Drive from an earlier fixed-axis wheel or native gear follower. For a bevel pair use gear with reciprocal tooth counts, perpendicular axes, opposite spirals and coincident apexes. For worm use a native worm or lead screw with an external wheel on an offset perpendicular axis. Match the worm module, pressure angle and signed lead angle on a cylindrical wheel. Check contact separately. Use diameterMM for non-gears, feedMM per turn, spinTurns per carrier turn for orbit. For a carrier, driver is a native sun gear and fixedRing is a stationary internal gear. Use lockedCarrier instead of carrier for 1:1 clutch lockup. The same fixedRing field identifies the released ring, which turns with the carrier. For a planet, driver is the carrier body. Omit pivot, reverse and spinTurns on both. Other pivots are world mm. Independent tracks omit driver and require track with 1–1000 cycles, linear or smooth curve and keys from fraction 0 to 1. For a straight-slot Geneva use rotateTrack with contact instead of track, one motor turn, roller on motor, wheel on follower, 3–32 slots. Start at outer dead center. A rotateTrack can substitute independentRPM for keys or use transmission with single-cycle reversal keys. A slideTrack can follow an earlier rotating circular eccentric by body ID instead of keys. With keys it can use slider for a spring anchor and crossTravel for Z transfer on X/Y slides. Drive load is constant reflected input resistance and inertia. Intent tests the Geneva wheel. Analyze returns graphs and tests, optionally a PNG path. Play accepts rate 0.05–4. Step by signed frames at fps. Show/play a trailBody with optional ghosts, empty trailBody clears the overlay. Values are degrees or mm from the saved pose, starting at zero. Repeat only a closed cycle. Check samples overlaps. Sweep checks continuous motion including hidden parts. Optionally limit to one moving bodyID against the rest. Supply minimumMM (0–1000, default 0, contact fails) and probeBudget (1–16384, default 4096). sweep.status is clear, blocked with a witnessed violation and first-event interval, or unresolved. Rigid groups permit internal contact only. Show a saved fraction, turn by signed angleDegrees, play, pause, or close. Save and remove require revision. In a preview_plan use only action save with drive, including body aliases from previous steps.",
                 ["action": choice(["status","analyze","step","resolve","save","remove","show","turn","play","pause","close","check","sweep"]),
                  "revision": integer, "drive": drive, "fraction": number, "angleDegrees": number, "samples": integer, "trailBody":string,"ghosts":boolean,"rate":number,"frames":integer,"fps":integer,"path":string,"overwrite":boolean,
                  "bodyID": string, "minimumMM": number, "probeBudget": integer], requiring: ["action"]),
            tool("export_animation", "Write a native 1920×1080 H.264 MP4 of the current model or Studio. Motor uses the saved drive speed unless seconds override it. Cinematic orbits with a moving light and focus pull. storyboard travels 2–20 saved Studio viewIDs in order (default all Studio views), using the first rig and animating lens, light, focus and exploded percentage. stagedExplosion separates visible groups in layout order then reverses. Optional ghostBodyIDs makes visible bodies glass for the movie only, except in removal. cinematicCutaway combines camera, focus, lighting and section motion. Cutaway sweeps a section through the assembled model and runs the saved motor if present. Turntable, cinematic, undriven cutaway and exploded default to six seconds. Use 0.25–60 seconds. Use mode removal with a removal request as in plan_removal. Rechecks the current assembly including hidden parts, frames an orthographic Studio movie and captions each verified pull. Sequence remove, install or roundTrip. Default two seconds per step, minimum 0.5.",
                 ["path": string, "mode": choice(MotionMovie.Mode.allCases.map(\.rawValue)), "revision": integer,
                  "viewIDs": strings, "ghostBodyIDs": strings, "removal": modelingObject(removalProperties, requiring: ["bodyIDs"]),
                  "sequence": choice(RemovalMovie.Sequence.allCases.map(\.rawValue)), "fps": integer, "seconds": number, "overwrite": boolean], requiring: ["revision","mode","path"])
        ]
    }()

    func motor(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action")
        let part = doc.part
        let manifest = part.package.manifest
        let drive: MotorDrive? = try args.optional("drive")
        let fraction: Double? = try args.optional("fraction")
        let degrees: Double? = try args.optional("angleDegrees")
        let rate: Double? = try args.optional("rate")
        let trail: String? = try args.optional("trailBody")
        let ghosts: Bool? = try args.optional("ghosts")
        guard (trail == nil && ghosts == nil || ["show","play","step"].contains(action)),
              (rate == nil || action == "play" && (0.05...4).contains(rate ?? 0)),
              (action == "step" || (args.values["fps"] == nil && args.values["frames"] == nil)),
              (action == "analyze" || (args.values["path"] == nil && args.values["overwrite"] == nil)),
              (action == "turn" ? degrees?.isFinite == true : degrees == nil),
              (drive == nil || ["resolve","save","check","sweep","analyze"].contains(action)),
              (fraction == nil || action == "show" && (0...1).contains(fraction ?? -1)),
              (action == "sweep" || action == "analyze" && args.values["minimumMM"] == nil && args.values["probeBudget"] == nil || (args.values["minimumMM"] == nil && args.values["probeBudget"] == nil && args.values["bodyID"] == nil)),
              (args.values["samples"] == nil || action == "check" || action == "analyze") else { throw MCPFailure("Check the motor action and arguments.") }
        if let rev: UInt64 = try args.optional("revision"), rev != manifest.revision { throw MCPFailure("Refresh the model revision.") }
        let definition = drive ?? manifest.motorDrive
        var result: Object = [:]
        switch action {
        case "save", "remove":
            try requireRevision(args, in: doc)
            guard doc.motorEditorID == nil else { throw MCPFailure("Close the motor preview before changing the drive.") }
            if action == "save", drive == nil { throw MCPFailure("Supply the drive to save.") }
            try doc.saveMotor(drive)
        case "resolve":
            guard drive != nil else { throw MCPFailure("Supply the drive to resolve.") }
        case "analyze":
            guard let drive = definition else { throw MCPFailure("Save or supply a drive to analyze.") }
            let motion = try drive.resolve(in: part)
            let body: CADID? = try args.optional("bodyID")
            let samples: Int = try args.optional("samples") ?? 121
            guard (3...601).contains(samples),
                  let selected = motion.steps.first(where: { step in body.map { step.stage.members.contains($0) } ?? true }) else {
                throw MCPFailure("Choose a driven body and 3–601 samples.")
            }
            let graph = SimulationTrace(motion: motion, step: selected, count: samples)
            result["graph"] = try json(graph)
            if args.values["path"] != nil {
                result["path"] = try await exportGraph(SimulationSheet(trace: graph, fraction: doc.motorFraction,
                    title: doc.bodyDisplayNames.label(for: body ?? selected.stage.body)), args)
            }
        case "show", "turn", "play", "step":
            let frames: Int = try args.optional("frames") ?? 1
            let fps: Int = try args.optional("fps") ?? 30
            guard (1...240).contains(fps), (-100000...100000).contains(frames) else { throw MCPFailure("Check frames and fps.") }
            guard let motion = try definition?.resolve(in: part) else { throw MCPFailure("Save a motor first.") }
            let selectedTrail = motion.steps.lazy.flatMap { $0.stage.members }.first { $0.description == trail }
            guard trail == nil || trail == "" || selectedTrail != nil else { throw MCPFailure("Choose a moving body for the trail.") }
            if doc.motorEditorID == nil {
                guard doc.canBeginMotor else { throw MCPFailure("Return to Model and finish editing first.") }
                doc.beginMotor()
                doc.automatedMotor = true
            }
            guard doc.automatedMotor else { throw MCPFailure("Close the manual drive editor first.") }
            if let ghosts { doc.simulationGhosts = ghosts }
            if trail != nil {
                doc.simulationDrive = selectedTrail == nil ? nil : motion
                doc.simulationTrail = selectedTrail
            }
            if action == "play" { doc.playbackRate = rate ?? 1; doc.playMotor(motion) }
            else if action == "step" {
                doc.pauseMotor()
                doc.positionMotor(motion, at: doc.motorFraction + Double(frames) / Double(fps) / motion.duration)
            }
            else if let degrees { doc.turnMotor(motion, radians: degrees / 180 * .pi) }
            else { doc.pauseMotor(); doc.positionMotor(motion, at: fraction ?? 0) }
        case "pause", "close":
            guard doc.automatedMotor else { throw MCPFailure("Start a motor preview first.") }
            if action == "pause" { doc.pauseMotor() } else { doc.closeMotor() }
        case "sweep":
            guard let motion = try definition?.resolve(in: part) else { throw MCPFailure("Choose a motor drive.") }
            let minimum: Double = try args.optional("minimumMM") ?? 0
            let budget: Int = try args.optional("probeBudget") ?? 4096
            let bodyID: CADID? = try args.optional("bodyID")
            let sweep = try await motion.sweep(in: part, watching: bodyID, minimum: minimum, budget: budget, using: doc.geometry)
            guard doc.part.evaluationID == part.evaluationID, doc.part.package.manifest.revision == manifest.revision else {
                throw MCPFailure("The model changed during the sweep.")
            }
            var report: Object = ["status": sweep.status.rawValue, "probes": sweep.probes,
                                  "minimumMM": minimum, "probeBudget": budget, "toleranceMM": 1e-7]
            report["scope"] = bodyID == nil ? "assembly" : "body"
            report["bodyID"] = bodyID?.description
            if let interval = sweep.interval {
                report["interval"] = ["startFraction": interval.lowerBound, "endFraction": interval.upperBound,
                                      "startSeconds": interval.lowerBound * motion.duration,
                                      "endSeconds": interval.upperBound * motion.duration]
            }
            if let hit = sweep.witness {
                report["witness"] = ["first": hit.first.description, "second": hit.second.description,
                                     "fraction": hit.fraction, "seconds": hit.fraction * motion.duration,
                                     "distanceMM": hit.distance, "overlapMM3": hit.volume] as Object
            }
            report["diagnostic"] = sweep.diagnostic
            result["sweep"] = report
        case "check":
            let samples: Int = try args.optional("samples") ?? 9
            guard (2...61).contains(samples), let motion = try definition?.resolve(in: part) else {
                throw MCPFailure("Choose a drive and 2–61 sample positions.")
            }
            var checks = [Object]()
            var sampler = motion.sampler(in: part)
            for index in 0..<samples {
                let f = Double(index) / Double(samples - 1)
                let report = try await sampler.check(at: f, using: doc.geometry)
                // Saving a new drive advances the revision without replacing the solids.
                guard doc.part.evaluationID == part.evaluationID, doc.part.package.manifest.revision == manifest.revision else {
                    throw MCPFailure("The model changed during the check.")
                }
                checks.append(["fraction":f, "complete":report.isComplete, "issueCount":report.issues.count,
                    "overlaps": report.overlaps.map { ["first":$0.firstBodyID.description,"second":$0.secondBodyID.description,
                                                       "volumeMM3":$0.volume] as Object }])
                if !report.isComplete || !report.overlaps.isEmpty { break }
            }
            result["checks"] = checks
            result["sampledOnly"] = true
        case "status": break
        default: throw MCPFailure("Unknown motor action.")
        }
        result["revision"] = doc.part.package.manifest.revision
        result["fraction"] = doc.motorFraction
        result["playing"] = doc.motorPlaying
        result["shown"] = doc.motorEditorID != nil
        result["trailBody"] = doc.simulationTrail?.description
        result["ghosts"] = doc.simulationGhosts
        result["playbackRate"] = doc.playbackRate
        if let definition, action != "remove" {
            result["drive"] = try json(definition)
            do {
                let motion = try definition.resolve(in: part)
                result["durationSeconds"] = motion.duration
                let clock = definition.clock
                let progress = clock.position(doc.motorFraction)
                result["progress"] = progress
                result["stalled"] = clock.stalled
                result["findings"] = try json(motion.findings)
                result["passed"] = motion.findings.allSatisfy(\.passed)
                let pose = motion.pose(at: doc.motorFraction)
                result["stages"] = motion.steps.map { step -> Object in
                    if let g = step.indexer {
                        return ["body": step.stage.body.description, "pivot": vector(step.pivot),
                                "phase": g.phase(at: progress), "unit": "degrees",
                                "value": g.angle(at: progress) * 180 / Double.pi,
                                "centerDistanceMM": g.centersMM, "throwMM": g.throwMM, "slots": g.slots,
                                "rollerRadiusMM": g.rollerRadiusMM, "slotWidthMM": g.slotWidthMM, "clearanceMM": g.clearanceMM]
                    }
                    if let track = step.stage.track, let position = pose[step.stage.body] {
                        return ["body": step.stage.body.description, "pivot": vector(step.pivot),
                                "translationMM": vector(position.translation), "springForceN": step.response?.force(at: progress) ?? 0,
                                "cycles": track.cycles, "unit": step.stage.kind.linear ? "mm" : "degrees",
                                "value": step.stage.kind.linear ? simd_dot(position.translation, position.axis) : position.angle * 180 / .pi]
                    }
                    var info: Object = ["body":step.stage.body.description, "ratio":step.ratio, "pivot":vector(step.pivot),
                                        "unit":step.stage.kind.linear ? "mm/turn" : "turn/turn"]
                    info["pitchDiameterMM"] = step.pitch
                    if step.stage.kind == .orbit || step.stage.kind == .planet, let position = pose[step.stage.body] {
                        info["currentPivot"] = vector(step.pivot + position.translation)
                        info["spinRadians"] = position.angle
                    }
                    return info
                }
            } catch {
                if action != "status" && action != "close" { throw error }
                result["diagnostic"] = error.localizedDescription
            }
        }
        return result
    }

    func exportAnimation(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        try requireRevision(args, in: doc)
        let url = try args.path(extensions: ["mp4"])
        let mode: MotionMovie.Mode = try args.required("mode")
        var removal: RemovalMovie?
        var report: Object = [:]
        if mode == .removal {
            let input = try Arguments(values: args.object("removal"))
            let source = try await inspectionSource(args, in: doc)
            let plan = try await Self.removalPlan(input, source: source, geometry: doc.geometry)
            guard plan.status == .clear else {
                throw MCPFailure("Removal is " + plan.status.rawValue + ". Use plan_removal to inspect the obstacles.")
            }
            let sequence: RemovalMovie.Sequence = try args.optional("sequence") ?? .remove
            let records = Dictionary(uniqueKeysWithValues: source.part.package.manifest.bodies.map { ($0.id, $0) })
            removal = RemovalMovie(steps: plan.steps, sequence: sequence, records: records)
            report["sequence"] = sequence.rawValue
            report["removal"] = Self.removalReport(plan, in: source.part, detailed: false)
        } else if args.values["removal"] != nil || args.values["sequence"] != nil {
            throw MCPFailure("Choose mode removal to use a removal request or sequence.")
        }
        let movie = try MotionMovie(document: doc, mode: mode, seconds: args.optional("seconds"),
                                    fps: args.optional("fps") ?? 24, removal: removal, ghostBodyIDs: args.optional("ghostBodyIDs") ?? [],
                                    viewIDs: args.optional("viewIDs"))
        let overwrite: Bool = try args.optional("overwrite") ?? false
        try await withModelExportTicket(in: window) { ticket in
            try await doc.writeMovie(movie, to: url, overwrite: overwrite, ticket: ticket)
        }
        report["path"] = url.path
        report["frames"] = movie.frameCount
        report["fps"] = movie.fps
        report["mode"] = movie.mode.rawValue
        return report
    }
}
