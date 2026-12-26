import AppKit
import simd
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let motorTools: [Tool] = {
        let key = modelingObject(["fraction": range(0...1), "viewID": string, "curve": choice(CinemaTimeline.Curve.self),
            "driveFraction": range(0...1), "sectionPercent": range(0...100), "buildPercent": range(0...100),
            "explodedPercent": range(0...100), "focusOffsetMM": range(SavedCameraView.Studio.focusRange),
            "aperture": range(SavedCameraView.Studio.apertureRange), "lightRotation": range(-180...180),
            "exposure": range(-2...2)], requiring: ["fraction"])
        let timeline = modelingObject(["keys": array(key, min: 2, max: 64), "returnLoop": boolean,
            "sectionAxis": choice(CinemaTimeline.Axis.self), "keepPositive": boolean, "buildOrder": strings], requiring: ["keys"])
        let track = modelingObject(["keys": array(uniformObject(["fraction", "value"]), min: 2, max: 128), "cycles": integer, "curve": choice(["linear", "smooth"])], requiring: ["keys", "cycles", "curve"])
        let slider = uniformObject(["massKg", "stiffnessNPerMM", "dampingNsPerM", "frictionN", "gravityMPerS2", "lowerMM", "upperMM"])
        let rotor = uniformObject(["inertiaKgM2", "massKg", "offsetMM", "clockingDegrees", "gravityMPerS2", "driveNm",
                                   "stiffnessNmPerRad", "dampingNms", "frictionNm", "backlashDegrees", "pitchRadiusMM",
                                   "pretensionN", "bearingSpanMM", "loadStationMM"])
        let stage = modelingObject([
            "body": string, "driver": string, "fixedRing": string, "followers": strings, "reverse": boolean,
            "kind": choice(MotorDrive.Kind.self), "axis": choice(["x", "y", "z"]), "pivot": xyz,
            "diameterMM": number, "feedMM": number, "spinTurns": number, "track": track, "slider": slider, "rotor": rotor, "independentRPM": number, "crossTravel": track, "eccentric": string,
            "transmission": modelingObject(["backlashDegrees": number, "ratchetTeeth": integer], requiring: ["backlashDegrees", "ratchetTeeth"]),
            "contact": modelingObject(["roller": string, "wheel": string, "slots": integer], requiring: ["roller", "wheel", "slots"])
        ], requiring: ["body", "kind", "axis"])
        let drive = modelingObject(["rpm": number, "turns": number, "intent": indexRequirements,
                                    "load": uniformObject(["torqueNm", "resistanceNm", "inertiaKgM2"]),
                                    "stages": array(stage, min: 1, max: 100)], requiring: ["rpm", "turns", "stages"])
        return [
            indexTool,
            tool("motor", "Start with a motor, then gear, worm, belt, crossedBelt, rack, feed, orbit, carrier, planet, rotateTrack or slideTrack. Drive from an earlier fixed-axis wheel or native gear follower. For a bevel pair use gear with reciprocal tooth counts, perpendicular axes, opposite spirals and coincident apexes. For worm use a native worm or lead screw with an external wheel on an offset perpendicular axis. Match the worm module, pressure angle and signed lead angle on a cylindrical wheel. Check contact separately. Use diameterMM for non-gears, feedMM per turn, spinTurns per carrier turn for orbit. For a carrier, driver is a native sun gear and fixedRing is a stationary internal gear. Use lockedCarrier instead of carrier for 1:1 clutch lockup. The same fixedRing field identifies the released ring, which turns with the carrier. For a planet, driver is the carrier body. Omit pivot, reverse and spinTurns on both. Other pivots are world mm. Independent tracks omit driver and require track with 1–1000 cycles, linear or smooth curve and keys from fraction 0 to 1. For a straight-slot Geneva use rotateTrack with contact instead of track, one motor turn, roller on motor, wheel on follower, 3–32 slots. Start at outer dead center. A rotateTrack can substitute independentRPM for keys or use transmission with single-cycle reversal keys. Set rotor on a single forward rotation track (up to 60 seconds, no transmission) for a torsional spring with backlash, inertia about the center of mass, friction and gravity. Set both pitchRadiusMM and pretensionN to zero for direct coupling. Analyze by bodyID for bearing force vectors, peak loads and belt slack. A slideTrack can follow an earlier rotating circular eccentric by body ID instead of keys. With keys it can use slider for a spring anchor and crossTravel for Z transfer on X/Y slides. Drive load is constant reflected input resistance and inertia. Intent tests the Geneva wheel. Analyze returns graphs and tests, optionally a PNG path. Play accepts rate 0.05–4. Step by signed frames at fps. Show/play a trailBody with optional ghosts, empty trailBody clears the overlay. Values are degrees or mm from the saved pose, starting at zero. Repeat only a closed cycle. Check samples overlaps. Sweep checks continuous motion including hidden parts. Optionally limit to one moving bodyID against the rest. Supply minimumMM (0–1000, default 0, contact fails) and probeBudget (1–16384, default 4096). sweep.status is clear, blocked with a witnessed violation and first-event interval, or unresolved. Rigid groups permit internal contact only. Show a saved fraction, turn by signed angleDegrees, play, pause, or close. Save and remove require revision. In a preview_plan use only action save with drive, including body aliases from previous steps.",
                 ["action": choice(["status","analyze","step","resolve","save","remove","show","turn","play","pause","close","check","sweep"]),
                  "revision": integer, "drive": drive, "fraction": number, "angleDegrees": number, "samples": integer, "trailBody": string,
                  "ghosts": boolean, "rate": number, "frames": intRange(-100000...100000), "fps": integer,
                  "path": string, "overwrite": boolean, "bodyID": string, "minimumMM": number, "probeBudget": integer], requiring: ["action"]),
            tool("export_animation", "Write a native 1920×1080 H.264 MP4 of the current model or Studio. Active Mechanical Scores in compound and showreel use synchronized AAC and score duration by default. Set sound=false for silent export. For timeline provide timeline.keys with increasing fractions from 0 to 1. Each viewID recalls a Studio pose (omit for current). Override focus, aperture, light and explosion per key. Curve leaves the key, smooth eases the drive, linear gives steady drive progress, cut holds to the next key. Set driveFraction for slow motion or reversal. Section starts on the negative side of sectionAxis (default y), keepPositive false reverses. Build reveals parts from one to all in buildOrder then assembly order. returnLoop mirrors the path without duplicated endpoints. Supply proofFrame (zero based) with a PNG path for a single timeline, experience, mounted or comparison frame. Experience follows the saved simulation. Comparison shows two synchronized mounted views with controller off/on and mount rotation traces. Mounted follows its camera joint and uses the Lens view as its origin. Motor uses the saved drive speed unless seconds override it. Cinematic orbits with a moving light and focus pull. storyboard travels 2–20 saved Studio viewIDs in order (default all Studio views), using the first rig and animating lens, light, focus and exploded percentage. showreel travels the same path with the compound drive running (or the saved motor, if present). viewFractions sets times from 0 to 1, holdPercent is 0–80 (default 24). compound uses the current camera. driveTurns is −20 to 20 for either mode with a compound rig, default one, auxiliary inputs neutral. stagedExplosion separates visible groups in layout order then reverses. Optional ghostBodyIDs makes visible bodies glass for the movie only, except in removal. cinematicCutaway combines camera, focus, lighting and section motion. Cutaway sweeps a section through the assembled model and runs the saved motor if present. Turntable, cinematic, undriven cutaway and exploded default to six seconds. Use 0.25–60 seconds. Use mode removal with a removal request as in plan_removal. Rechecks the current assembly including hidden parts, frames an orthographic Studio movie and captions each verified pull. Sequence remove, install or roundTrip. Default two seconds per step, minimum 0.5.",
                 ["path": string, "mode": choice(MotionMovie.Mode.self), "timeline": timeline, "proofFrame": integer, "revision": integer, "viewIDs": strings,
                  "viewFractions": array(range(0...1), min: 2, max: 20), "driveTurns": range(-20...20), "sound":boolean, "holdPercent": range(0...80), "ghostBodyIDs": strings,
                  "removal": modelingObject(serviceProperties, requiring: ["bodyIDs"]), "sequence": choice(RemovalMovie.Sequence.self),
                  "fps": integer, "seconds": number, "overwrite": boolean], requiring: ["revision", "mode", "path"])
        ]
    }()

    func motor(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action"), part = doc.part, manifest = part.package.manifest
        let drive: MotorDrive? = try args.optional("drive"), fraction: Double? = try args.optional("fraction"), degrees: Double? = try args.optional("angleDegrees")
        let rate: Double? = try args.optional("rate"), trail: String? = try args.optional("trailBody"), ghosts: Bool? = try args.optional("ghosts")
        guard (trail == nil && ghosts == nil || ["show", "play", "step"].contains(action)), (rate == nil || action == "play" && (0.05...4).contains(rate ?? 0)),
              (action == "step" || !args.hasAny(["fps", "frames"])), (action == "analyze" || !args.hasAny(["path", "overwrite"])),
              (action == "turn" ? degrees?.isFinite == true : degrees == nil), (drive == nil || ["resolve", "save", "check", "sweep", "analyze"].contains(action)),
              (fraction == nil || action == "show" && (0...1).contains(fraction ?? -1)),
              (action == "sweep" || (action == "analyze" && !args.hasAny(["minimumMM", "probeBudget"])) || !args.hasAny(["minimumMM", "probeBudget", "bodyID"])),
              (!args.has("samples") || action == "check" || action == "analyze") else { throw MCPFailure("Check the motor action and arguments.") }
        if let rev: UInt64 = try args.optional("revision"), rev != manifest.revision { throw MCPFailure("Refresh the model revision.") }
        func ensureUnchanged(_ phase: String) throws {
            guard doc.part.evaluationID == part.evaluationID, doc.part.package.manifest.revision == manifest.revision else { throw MCPFailure("The model changed during the \(phase).") }
        }
        let definition = drive ?? manifest.motorDrive
        var result: Object = [:]
        switch action {
        case "save", "remove":
            try requireRevision(args, in: doc)
            guard doc.motorEditorID == nil else { throw MCPFailure("Close the motor preview before changing the drive.") }
            if action == "save", drive == nil { throw MCPFailure("Supply the drive to save.") }
            try doc.saveMotor(drive)
        case "resolve": guard drive != nil else { throw MCPFailure("Supply the drive to resolve.") }
        case "analyze":
            guard let drive = definition else { throw MCPFailure("Save or supply a drive to analyze.") }
            let motion = try drive.resolve(in: part), body: CADID? = try args.optional("bodyID"), samples: Int = try args.optional("samples") ?? 121
            guard (3...601).contains(samples), let selected = motion.steps.first(where: { s in body.map { s.stage.members.contains($0) } ?? true }) else {
                throw MCPFailure("Choose a driven body and 3–601 samples.")
            }
            let graph = SimulationTrace(motion: motion, step: selected, count: samples); result["graph"] = try json(graph)
            if args.has("path") { result["path"] = try await exportGraph(SimulationSheet(trace: graph, fraction: doc.motorFraction, title: doc.bodyDisplayNames.label(for: body ?? selected.stage.body)), args) }
        case "show", "turn", "play", "step":
            let frames: Int = try args.optional("frames") ?? 1, fps: Int = try args.optional("fps") ?? 30
            guard (1...240).contains(fps), (-100000...100000).contains(frames) else { throw MCPFailure("Check frames and fps.") }
            guard let motion = try definition?.resolve(in: part) else { throw MCPFailure("Save a motor first.") }
            let selectedTrail = motion.steps.lazy.flatMap(\.stage.members).first { $0.description == trail }
            guard trail == nil || trail == "" || selectedTrail != nil else { throw MCPFailure("Choose a moving body for the trail.") }
            if doc.motorEditorID == nil { guard doc.canBeginMotor else { throw MCPFailure("Return to Model and finish editing first.") }; doc.beginMotor(); doc.automatedMotor = true }
            guard doc.automatedMotor else { throw MCPFailure("Close the manual drive editor first.") }
            if let ghosts { doc.simulationGhosts = ghosts }
            if trail != nil { doc.simulationDrive = selectedTrail == nil ? nil : motion; doc.simulationTrail = selectedTrail }
            if action == "play" { doc.playbackRate = rate ?? 1; doc.playMotor(motion) }
            else if action == "step" { doc.pauseMotor(); doc.positionMotor(motion, at: doc.motorFraction + Double(frames) / Double(fps) / motion.duration) }
            else if let degrees { doc.turnMotor(motion, radians: Self.rad(degrees)) }
            else { doc.pauseMotor(); doc.positionMotor(motion, at: fraction ?? 0) }
        case "pause", "close":
            guard doc.automatedMotor else { throw MCPFailure("Start a motor preview first.") }
            if action == "pause" { doc.pauseMotor() } else { doc.closeMotor() }
        case "sweep":
            guard let motion = try definition?.resolve(in: part) else { throw MCPFailure("Choose a motor drive.") }
            let minimum: Double = try args.optional("minimumMM") ?? 0, budget: Int = try args.optional("probeBudget") ?? 4096, bodyID: CADID? = try args.optional("bodyID")
            let sweep = try await motion.sweep(in: part, watching: bodyID, minimum: minimum, budget: budget, using: doc.geometry)
            try ensureUnchanged("sweep")
            var report: Object = ["status": sweep.status.rawValue, "probes": sweep.probes, "minimumMM": minimum, "probeBudget": budget, "toleranceMM": 1e-7, "scope": bodyID == nil ? "assembly" : "body"]
            report["bodyID"] = bodyID?.description; report["diagnostic"] = sweep.diagnostic
            if let iv = sweep.interval { report["interval"] = ["startFraction": iv.lowerBound, "endFraction": iv.upperBound, "startSeconds": iv.lowerBound * motion.duration, "endSeconds": iv.upperBound * motion.duration] }
            if let h = sweep.witness { report["witness"] = ["first": h.first.description, "second": h.second.description, "fraction": h.fraction, "seconds": h.fraction * motion.duration, "distanceMM": h.distance, "overlapMM3": h.volume] as Object }
            result["sweep"] = report
        case "check":
            let samples: Int = try args.optional("samples") ?? 9
            guard (2...61).contains(samples), let motion = try definition?.resolve(in: part) else { throw MCPFailure("Choose a drive and 2–61 sample positions.") }
            var checks = [Object](), sampler = motion.sampler(in: part)
            for index in 0..<samples {
                let f = Double(index) / Double(samples - 1), report = try await sampler.check(at: f, using: doc.geometry)
                // Saving a new drive advances the revision without replacing the solids.
                try ensureUnchanged("check")
                checks.append(["fraction": f, "complete": report.isComplete, "issueCount": report.issues.count,
                               "overlaps": report.overlaps.map { ["first": $0.firstBodyID.description, "second": $0.secondBodyID.description, "volumeMM3": $0.volume] as Object }])
                if !report.isComplete || !report.overlaps.isEmpty { break }
            }
            result["checks"] = checks; result["sampledOnly"] = true
        case "status": break
        default: throw MCPFailure("Unknown motor action.")
        }
        result.merge(["revision": doc.part.package.manifest.revision, "fraction": doc.motorFraction, "playing": doc.motorPlaying,
                      "shown": doc.motorEditorID != nil, "ghosts": doc.simulationGhosts, "playbackRate": doc.playbackRate]) { _, v in v }
        result["trailBody"] = doc.simulationTrail?.description
        if let definition, action != "remove" {
            result["drive"] = try json(definition)
            do {
                let motion = try definition.resolve(in: part), clock = definition.clock, progress = clock.position(doc.motorFraction), pose = motion.pose(at: doc.motorFraction)
                result.merge(["durationSeconds": motion.duration, "progress": progress, "stalled": clock.stalled,
                              "findings": try json(motion.findings), "passed": motion.findings.allSatisfy(\.passed)]) { _, v in v }
                result["stages"] = try motion.steps.map { step -> Object in
                    var info: Object = ["body": step.stage.body.description, "pivot": vector(step.pivot)]
                    if let g = step.indexer {
                        info.merge(["phase": g.phase(at: progress), "unit": "degrees", "value": Self.deg(g.angle(at: progress)), "centerDistanceMM": g.centersMM,
                                    "throwMM": g.throwMM, "slots": g.slots, "rollerRadiusMM": g.rollerRadiusMM, "slotWidthMM": g.slotWidthMM, "clearanceMM": g.clearanceMM]) { _, v in v }
                    } else if let track = step.stage.track, let p = pose[step.stage.body] {
                        if let rotor = step.response?.rotor(at: doc.motorFraction) {
                            info["rotor"] = try json(rotor)
                        } else {
                            info["springForceN"] = step.response?.force(at: progress) ?? 0
                        }
                        info.merge(["translationMM": vector(p.translation), "cycles": track.cycles,
                                    "unit": step.stage.kind.linear ? "mm" : "degrees", "value": step.stage.kind.linear ? simd_dot(p.translation, p.axis) : Self.deg(p.angle)]) { _, v in v }
                    } else {
                        info["ratio"] = step.ratio; info["unit"] = step.stage.kind.linear ? "mm/turn" : "turn/turn"; info["pitchDiameterMM"] = step.pitch
                        if step.stage.kind == .orbit || step.stage.kind == .planet, let p = pose[step.stage.body] {
                            info["currentPivot"] = vector(step.pivot + p.translation); info["spinRadians"] = p.angle
                        }
                    }
                    return info
                }
            } catch { if action != "status" && action != "close" { throw error }; result["diagnostic"] = error.localizedDescription }
        }
        return result
    }

    func exportAnimation(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument; try requireRevision(args, in: doc)
        let mode: MotionMovie.Mode = try args.required("mode")
        let proof: Int? = try args.optional("proofFrame")
        guard proof == nil || [.timeline,.experience,.mounted,.comparison].contains(mode) else { throw MCPFailure("Choose timeline, experience, mounted or comparison for a still proof.") }
        let url = try args.path(extensions: proof == nil ? ["mp4"] : ["png"])
        var removal: RemovalMovie?, report: Object = [:]
        if mode == .removal {
            let source = try await inspectionSource(args, in: doc), plan = try await Self.removalPlan(args.sub("removal"), source: source, geometry: doc.geometry)
            guard plan.status == .clear else { throw MCPFailure("Removal is " + plan.status.rawValue + ". Use plan_removal to inspect the obstacles.") }
            let sequence: RemovalMovie.Sequence = try args.optional("sequence") ?? .remove
            removal = RemovalMovie(steps: plan.steps, sequence: sequence, records: Self.bodyRecords(in: source.part))
            report["sequence"] = sequence.rawValue; report["removal"] = Self.removalReport(plan, in: source.part, detailed: false)
        } else if args.hasAny(["removal", "sequence"]) { throw MCPFailure("Choose mode removal to use a removal request or sequence.") }
        let movie = try MotionMovie(document: doc, mode: mode, seconds: args.optional("seconds"), fps: args.optional("fps") ?? 24,
                                    removal: removal, ghostBodyIDs: args.optional("ghostBodyIDs") ?? [], viewIDs: args.optional("viewIDs"),
                                    viewFractions: args.optional("viewFractions"), holdPercent: args.optional("holdPercent"),
                                    driveTurns: args.optional("driveTurns"), timeline: args.optional("timeline"), sound:args.optional("sound"))
        if let timing = movie.timing { report["viewFractions"] = timing.fractions; report["holdPercent"] = timing.hold * 100 }
        if movie.compound != nil && movie.experienceRun == nil { report["driveTurns"] = movie.driveTurns; report["sound"] = movie.soundProgram != nil }
        let overwrite = try args.overwrite()
        if let proof {
            try await writeExport(to: url, overwrite: overwrite, in: window) {
                try await movie.png(at: proof)
            }
            report["proofFrame"] = proof
        } else {
            try await withModelExportTicket(in: window) { try await doc.writeMovie(movie, to: url, overwrite: overwrite, ticket: $0) }
        }
        return report.merging(["path": url.path, "frames": movie.frameCount, "fps": movie.fps, "mode": movie.mode.rawValue]) { _, v in v }
    }
}
