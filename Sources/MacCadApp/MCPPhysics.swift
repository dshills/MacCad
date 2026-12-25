import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    private static let physicsInput: Object = [
        "revision": integer, "motionID": string, "axis": choice(AssemblyJoint.Axis.self),
        "start": number, "velocity": number, "gravity": range(-100...100), "gravityAxis": choice(PhysicsPlayground.Setup.Axis.self),
        "densityKgM3": range(0.1...100000), "load": range(-1e6...1e6), "friction": range(0...1e6),
        "damping": range(0...1e9), "stiffness": range(0...1e12), "neutral": number, "restitution": range(0...1),
        "stopAtContact": boolean, "linkedRotors": boolean, "continuous": boolean
    ]
    private static let physicsHelp = """
        Choose motionID from list_motions and optional secondary axis. Start (default saved), neutral, travel and speed use mm or rad, seconds.
        Signed gravity in m/s² (default −9.80665 along z), load in N or Nm, dry friction in N or Nm, viscous damping in N·s/m or Nm·s/rad
        (default effective inertia × 0.65), stiffness in N/m or Nm/rad (default saved spring), restitution 0–1. Density overrides all saved
        densities, otherwise unknown bodies use 2700 kg/m³. Linked rotors default on for matching fixed-ratio shafts. Continuous free
        spin requires a full-turn hinge without spring or contact guard. StopAtContact restricts a single branch to the proven path.
        """
    static let physicsPlaygroundTool = tool("physics_playground", """
        Open Physics Playground using action=open and a revision. \(physicsHelp)
        Use returned sessionID and revision to play (optional velocity or speed multiplier), pause, show (start and/or velocity),
        or close and restore. Status without a session reports the active preview. No document writes.
        """, physicsInput.merging(["action": choice(["open", "play", "show", "pause", "status", "close"]),
                                  "sessionID": string, "speed": number]) { a, _ in a }, requiring: ["action"])
    static let testDesignTool = tool("test_design", """
        Run an offscreen mechanical test from the saved assembly. \(physicsHelp)
        Simulate 0.001–60 seconds (default 2), samples includes endpoints (default 61). Check minimum cumulative travel,
        maximum absolute speed, maximum kinetic energy in J and maximumImpacts. Returns measured peaks, stop evidence,
        passed or failed checks and trace. Does not move the document. One coordinate, other joints held. No stress analysis.
        """, physicsInput.merging(["seconds": range(0.001...60), "samples": intRange(2...721),
                                   "minimumTravel": number, "maximumSpeed": number,
                                   "maximumEnergyJ": number, "maximumImpacts": integer]) { a, _ in a },
                                        requiring: ["revision", "motionID"], readOnly: true)

    private func physicsRun(_ args: Arguments, in doc: SceneDocument) async throws -> (InteractiveMotion, PhysicsPlayground) {
        let part = doc.part
        let revision: UInt64 = try args.required("revision")
        guard revision == part.package.manifest.revision else { throw MCPFailure("Read the latest assembly revision.") }
        let motion = try InteractiveMotion(id: args.required("motionID"), in: part, coordinate: args.optional("axis"))
        var setup = PhysicsPlayground.Setup()
        setup.load = try args.optional("load") ?? 0
        setup.friction = try args.optional("friction") ?? 0
        setup.damping = try args.optional("damping")
        setup.gravity = try args.optional("gravity") ?? setup.gravity
        setup.gravityAxis = try args.optional("gravityAxis") ?? .z
        setup.densityKgM3 = try args.optional("densityKgM3")
        setup.stiffness = try args.optional("stiffness")
        setup.neutral = try args.optional("neutral")
        setup.restitution = try args.optional("restitution") ?? setup.restitution
        setup.stopAtContact = try args.optional("stopAtContact") ?? false
        setup.linkedRotors = try args.optional("linkedRotors") ?? true
        setup.continuous = try args.optional("continuous") ?? false
        let run = try await PhysicsPlayground.prepare(motion: motion, in: part, geometry: doc.geometry, setup: setup,
                                                     start: args.optional("start"), velocity: args.optional("velocity") ?? 0)
        try Task.checkCancellation()
        guard part.evaluationID == doc.part.evaluationID else { throw MCPFailure("The assembly changed. Rerun this test.") }
        return (motion, run)
    }

    private func physicsResult(_ run: PhysicsPlayground, motion: InteractiveMotion) throws -> Object {
        var result: Object = ["motionID": motion.id.description, "name": motion.name,
                              "axis": motion.coordinate?.rawValue ?? "primary",
                              "unit": run.angular ? "rad" : "mm", "massKg": run.inertia.mass,
                              "fallbackBodies": run.inertia.fallbackCount,
                              "lower": run.limits.lowerBound, "upper": run.limits.upperBound,
                              "setup": try json(run.setup), "effectiveDamping": run.damping,
                              "effectiveStiffness": run.stiffness, "neutral": run.neutral,
                              "sample": try json(run.sample), "peakSpeed": run.peakSpeed, "peakEnergyJ": run.peakEnergyJ,
                              "rotors": run.rotors.map { rotor -> Object in
                                  ["name": rotor.name, "gain": rotor.gain, "bodies": rotor.bodies.sorted().map(\.description)]
                              }]
        result[run.angular ? "inertiaKgM2" : "effectiveMassKg"] = run.inertia.effective
        result["contact"] = [false, true].compactMap { side -> Object? in
            guard let stop = run.stops[side] else { return nil }
            return Self.compact(["end": side ? "upper" : "lower", "position": stop.position,
                                 "status": stop.status.rawValue, "bodyIDs": stop.pair.map(\.description), "gapMM": stop.gapMM])
        }
        result["scope"] = "Single rigid coordinate. Stops are joint limits unless continuous spin or path guarding is selected. No compliance or stress prediction."
        return result
    }

    func testDesign(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let seconds: Double = try args.optional("seconds") ?? 2
        let samples: Int = try args.optional("samples") ?? 61
        guard (0.001...60).contains(seconds), (2...721).contains(samples) else {
            throw MCPFailure("Choose 0.001–60 seconds and 2–721 samples.")
        }
        let evaluation = doc.part.evaluationID
        let (motion, initial) = try await physicsRun(args, in: doc)
        let (run, rows) = try await Self.runDetached {
            var simulation = initial
            let rows = try simulation.test(seconds: seconds, samples: samples)
            return (simulation, rows)
        }
        guard evaluation == doc.part.evaluationID else { throw MCPFailure("The assembly changed. Rerun this test.") }
        var result = try physicsResult(run, motion: motion)
        var checks = [Object]()
        for (name, measured) in [("minimumTravel", run.travel), ("maximumSpeed", run.peakSpeed),
                                 ("maximumEnergyJ", run.peakEnergyJ), ("maximumImpacts", Double(run.impacts))] {
            guard let value: Double = try args.optional(name) else { continue }
            guard value.isFinite, value >= 0, name != "maximumImpacts" || value.rounded() == value else {
                throw MCPFailure("Use a nonnegative limit for \(name) and whole counts for impacts.")
            }
            let rounding = 1e-10 * max(1, measured, value)
            let pass = name == "minimumTravel" ? measured + rounding >= value : measured <= value + rounding
            checks.append(["name": name, "measured": measured, "limit": value, "passed": pass])
        }
        let unresolved = run.stops.values.contains { $0.status == .unresolved }
        let failed = checks.contains { ($0["passed"] as? Bool) == false }
        result["revision"] = doc.part.package.manifest.revision
        result["checks"] = checks
        result["status"] = failed ? "failed" : unresolved ? "unresolved" : checks.isEmpty ? "measured" : "passed"
        result["trace"] = try json(rows)
        return result
    }

    func physicsPlayground(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action")
        let revision = doc.part.package.manifest.revision
        if action != "status" || args.has("revision") {
            guard try (args.required("revision") as UInt64) == revision else { throw MCPFailure("Read the latest assembly revision.") }
        }
        if action == "open" {
            guard doc.canMoveJoint, !args.has("sessionID"), !args.has("speed") else {
                throw MCPFailure("Finish any active edit first. Use sessionID and speed after opening.")
            }
            let (motion, run) = try await physicsRun(args, in: doc)
            guard doc.canMoveJoint, !motion.members.isDisjoint(with: doc.visibleBodyIDs) else {
                throw MCPFailure("Finish active edits and show the moving assembly branch.")
            }
            var playback = JointPlayback(motion, bodies: doc.part.assembledBodies)
            playback.present(run)
            doc.openJointPlayback(playback, automated: true)
        } else {
            var allowed: Set<String> = ["document", "revision", "action", "sessionID"]
            if action == "show" { allowed.formUnion(["start", "velocity"]) }
            if action == "play" { allowed.formUnion(["speed", "velocity"]) }
            try args.requireKeys(allowed, "Choose setup fields on open and position on show.")
            if action != "status" || args.has("sessionID") {
                guard try doc.automatedJointSession == (args.required("sessionID") as UUID),
                      let state = doc.jointPlayback, var run = state.physics else {
                    throw MCPFailure("The Physics Playground session is no longer active.")
                }
                switch action {
                case "status": break
                case "pause": doc.settleJoint()
                case "close": doc.cancelAssemblyMotion()
                case "show", "play":
                    let speed: Double = try args.optional("speed") ?? state.speed
                    guard [0.25, 0.5, 1, 2].contains(speed) else { throw MCPFailure("Use speed 0.25, 0.5, 1 or 2.") }
                    if action == "show" || args.has("velocity") {
                        try run.release(at: args.optional("start") ?? run.position, velocity: args.optional("velocity") ?? 0)
                        doc.showPhysics(run)
                    }
                    if action == "play" { doc.setJointSpeed(speed); doc.playPhysics() }
                default: throw MCPFailure("Unknown Physics Playground action.")
                }
            }
        }
        guard let state = doc.jointPlayback, let run = state.physics else { return ["active": false, "revision": revision] }
        var result = try physicsResult(run, motion: state.motion)
        result["revision"] = revision
        result["active"] = true
        result["playing"] = state.playing
        result["speed"] = state.speed
        result["issue"] = doc.error
        result["sessionID"] = doc.automatedJointSession?.uuidString.lowercased()
        return result
    }
}
