import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let compoundMotionTool: Tool = {
        let key = modelingObject(["phase": range(0...360), "value": number], requiring: ["phase", "value"])
        let mount = modelingObject(["joint": intRange(0...255), "pointMM": coordinates], requiring: ["pointMM"])
        let pickup = modelingObject(["station": integer, "transfer": integer], requiring: ["station", "transfer"])
        let joint = modelingObject(["pickup": pickup, "track": array(key, min: 2, max: 32), "name": string, "parent": integer, "axis": coordinates, "pivot": coordinates, "ratios": coordinates, "linear": boolean, "bodies": strings, "swing": range(0.001...360), "stepDegrees": range(0.001...360), "indicator": choice(CompoundMotion.Indicator.self)],
                                   requiring: ["name", "axis", "pivot", "ratios", "linear", "bodies"])
        return tool("compound_motion", """
            Inspect, author or run an articulated assembly. Save joints in parent-first order, omitting parent for roots.
            Parent is a zero-based joint index. Axis and pivot (mm) use assembled coordinates. Ratios multiply the three
            degree inputs [drive, steering, pitch] to give degrees or linear mm. Assign each body ID only once.
            Optional swing is sinusoidal amplitude (degrees or mm) with ratios giving phase. Optional indicator uses
            zero ratios and a rotary axis. Calendar epoch is 2000-01-01 UTC plus angleDegrees/3110400 days,
            steeringDegrees days and pitchDegrees Gregorian years. Moon age and equation of time are illustrative.
            Optional stepDegrees rounds continuous rotary travel to the nearest increment for an indexed drive.
            Alternatively supply track keys {phase,value} from (0,0) to (360,0 or whole rotary turns). Values in mm
            or degrees ease between stops, dwell for equal adjacent values, and repeat for each 360° of weighted input.
            Set pickup on a child of a stepped carrier with zero-based station and transfer (another earlier joint index).
            When the carrier rotates by minus station × stepDegrees, the transfer frame moves that indexed child too.
            Index pauses and moves the drive to station × 360 / divisions. Station is zero-based.
            checkGears compares nominal external spur meshes and the three saved joint rates at rest, without moving
            the preview. Omit gearIDs for nearby overlapping pairs or supply [driver, driven] body IDs for a specific pair.
            checkTravel samples separation of mountA and mountB over one revolution at fixed steering and pitch
            (current controls or zero). Each mount has assembled pointMM [x,y,z] and optional zero-based joint index
            (omit for the fixed frame). travelSteps defaults to 72 intervals. Optional minMM and maxMM check sampled
            lengths only. Returns travel with samples, shortest, longest, strokeMM and firstOutside when violated.
            checkRotors measures full-turn mesh cylinders for 2–16 parallel, continuously driven leaf shafts.
            rotorIndices are zero-based joint indices, default all driven leaf shafts. Each can ride a single parallel
            steering/pitch hinge. Set clearanceMM (default 0) and growthMM (extra radius per shaft, default 0).
            steeringDegrees and pitchDegrees default to the paused pose or zero. Optional endSteeringDegrees bounds
            the fold up to first limit or uncertainty. Read-only. Overlap is a warning, not proof of blade contact.
            With checkSolids=true and zero growth, also check actual parked rotor members against all other groups
            and fixed bodies at angleDegrees (defaults to current drive or zero). Touching allowed. A single pose only.
            Save and clear accept preview. Show and play set controls. Pause freezes the current preview. Close restores
            assembly. Inspect with detail returns world transforms for the current pose. RPM controls the drive input.
            """, ["revision": integer, "action": choice(["inspect", "save", "clear", "show", "play", "pause", "close", "index", "checkGears", "checkRotors", "checkTravel"]),
                  "mountA": mount, "mountB": mount, "travelSteps": intRange(4...360),
                  "minMM": range(0...1e8), "maxMM": range(0...1e8),
                  "checkSolids": boolean, "rotorIndices": array(intRange(0...255), min: 2, max: 16, unique: true),
                  "clearanceMM": range(0...10000), "growthMM": range(0...10000), "endSteeringDegrees":range(-180...180),
                  "gearIDs": array(string, min: 2, max: 2, unique: true),
                  "divisions": integer, "station": integer,
                  "joints": array(joint, min: 1, max: 256), "angleDegrees": number, "steeringDegrees": range(-180...180),
                  "pitchDegrees": range(-65...45), "rpm": range(-30...30), "preview": boolean, "detail": boolean],
                  requiring: ["revision", "action"])
    }()

    func compoundMotion(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        guard !doc.loadingLoads, doc.dynamicsSession == nil, doc.experienceSession == nil, doc.sequenceDraft == nil, doc.driveStudy == nil, doc.connectedStudy == nil else { throw MCPFailure("Close Connected Drive, Drive Playground or Motion Sequence before controlling the rig.") }
        let revision: UInt64 = try args.required("revision"), action: String = try args.required("action")
        guard revision == doc.part.package.manifest.revision, !doc.saving else { throw MCPFailure("Finish saving and read the current revision.") }
        guard action == "checkTravel" || !args.hasAny(["mountA","mountB","travelSteps","minMM","maxMM"]) else {
            throw MCPFailure("Use mount points, travel steps and length limits with checkTravel.")
        }
        guard action == "checkRotors" || !args.hasAny(["rotorIndices","checkSolids","clearanceMM","growthMM","endSteeringDegrees"]) else {
            throw MCPFailure("Use rotor indices, growth, clearance and end steering with checkRotors.")
        }
        guard action == "checkGears" || !args.has("gearIDs") else { throw MCPFailure("Use gearIDs with checkGears.") }
        guard action == "index" || !args.hasAny(["divisions", "station"]) else {
            throw MCPFailure("Use divisions and station with index.")
        }
        guard !args.has("joints") || action == "save", !args.has("preview") || ["clear", "save"].contains(action),
              ["play", "show"].contains(action) || !args.has("rpm"),
              ["play", "show", "checkRotors"].contains(action) || !args.has("angleDegrees"),
              ["play", "show", "checkRotors", "checkTravel"].contains(action) || !args.hasAny(["steeringDegrees", "pitchDegrees"]) else {
            throw MCPFailure("Use joints with save, preview with save or clear, and controls with show or play.")
        }
        guard doc.toolroomSession == nil || action == "inspect" else {
            throw MCPFailure("Close Machine Controls with maccad_toolroom before changing the compound preview.")
        }
        var reply: Object = [:]
        switch action {
        case "checkTravel":
            guard let rig = doc.part.package.manifest.compoundMotion else { throw MCPFailure("Save a compound drive first.") }
            let steer: Double = try args.optional("steeringDegrees") ?? doc.compoundState?.steering ?? 0
            let pitch: Double = try args.optional("pitchDegrees") ?? doc.compoundState?.pitch ?? 0
            let report = try rig.travel(from: args.required("mountA"), to: args.required("mountB"),
                                        steps: args.optional("travelSteps") ?? 72,
                                        minMM: args.optional("minMM"), maxMM: args.optional("maxMM"),
                                        steering: steer, pitch: pitch)
            reply["travel"] = try json(report)
        case "checkRotors":
            let part = doc.part
            let indices: [Int]? = try args.optional("rotorIndices")
            let steer: Double = try args.optional("steeringDegrees") ?? doc.compoundState?.steering ?? 0
            let pitch: Double = try args.optional("pitchDegrees") ?? doc.compoundState?.pitch ?? 0
            let gap: Double = try args.optional("clearanceMM") ?? 0
            let growth: Double = try args.optional("growthMM") ?? 0
            let end: Double? = try args.optional("endSteeringDegrees")
            let solids: Bool = try args.optional("checkSolids") ?? false
            let angle: Double = try args.optional("angleDegrees") ?? doc.compoundState?.angle ?? 0
            guard solids ? growth == 0 : !args.has("angleDegrees") else {
                throw MCPFailure("Use angleDegrees with checkSolids and set growthMM to zero for actual solids.")
            }
            let report = try await Task.detached(priority:.userInitiated) {
                try RotorClearance(part:part, indices:indices).check(steer:steer,pitch:pitch,gap:gap,growth:growth,to:end)
            }.value
            if solids {
                let survey = try await AssemblyInterference.jointSurvey(in:part,joints:Set(report.current.discs.map(\.joint)),
                                                                        channels:[angle,steer,pitch],using:doc.geometry)
                let names = Dictionary(uniqueKeysWithValues:part.package.manifest.bodies.map { ($0.id,$0.name) })
                let contacts: [Object] = survey.report.overlaps.prefix(100).map { hit in
                    let ids = [hit.firstBodyID,hit.secondBodyID]
                    return ["names":ids.map { names[$0] ?? $0.description }, "bodyIDs":ids.map(\.description),"volumeMM3":hit.volume]
                }
                reply["parked"] = ["angleDegrees":angle,"complete":survey.report.isComplete,
                    "passed":survey.report.isComplete && !survey.report.hasViolation,"solidProbes":survey.probes,
                    "overlapCount":survey.report.overlaps.count,"truncated":survey.report.overlaps.count > contacts.count,
                    "overlaps":contacts,"issues":survey.report.issues.map(Self.assemblyIssue)] as Object
            }
            guard doc.part.evaluationID == part.evaluationID, doc.part.package.manifest.revision == revision else {
                throw MCPFailure("Model changed during rotor measurement. Inspect again.")
            }
            reply["rotorCheck"] = try json(report)
        case "checkGears":
            guard doc.part.package.manifest.compoundMotion != nil else { throw MCPFailure("Save a compound drive first.") }
            reply["gearCheck"] = try json(CompoundGearCheck(CompoundGearCheck.wheels(in: doc.part), pair: args.optional("gearIDs")))
        case "save", "clear":
            try requireRevision(args, in: doc)
            var package = doc.part.package
            let preview: Bool = try args.optional("preview") ?? false
            var rig: CompoundMotion? = action == "clear" ? nil : CompoundMotion(joints: try args.required("joints"))
            if action == "save", let installed=package.manifest.compoundMotion,
               installed.mechanicalScore != nil || installed.flexibleMotion != nil {
                throw MCPFailure("Use the installed instrument or flexible motion editor to change this rig, or explicitly clear it first.")
            }
            if action == "save", package.manifest.compoundMotion?.roseEngine != nil {
                throw MCPFailure("Use Rose Engine to update this drive, or clear the rig before replacing it.")
            }
            if action == "save", package.manifest.compoundMotion?.toolroom != nil {
                throw MCPFailure("Clear the toolroom setup before replacing the joint tree.")
            }
            if action == "save", package.manifest.compoundMotion?.dynamics != nil {
                throw MCPFailure("Clear Machine Loads before replacing its joint tree.")
            }
            if action == "save", package.manifest.compoundMotion?.experience != nil {
                throw MCPFailure("Clear the Experience program before replacing its joint tree.")
            }
            rig?.machine = package.manifest.compoundMotion?.machine
            try rig?.validate(members: Set(doc.part.assembledBodies.map(\.id)))
            if rig != package.manifest.compoundMotion {
                package.manifest.compoundMotion = rig
                _ = try await doc.evaluateMCPModel(at: revision, preview: preview) { try await $0.prepare(package) }
            }
            reply["preview"] = preview
        case "index":
            guard doc.compoundState != nil || doc.canOpenCompound else { throw MCPFailure("Choose an available motion rig.") }
            var state = doc.compoundState ?? CompoundControls()
            try state.index(to: args.required("station"), divisions: args.required("divisions"))
            doc.showCompound(state)
        case "play", "show", "pause":
            guard doc.compoundState != nil || (action != "pause" && doc.canOpenCompound) else {
                throw MCPFailure("Check the saved joints, active bodies and current editor before starting playback.")
            }
            var state = doc.compoundState ?? CompoundControls()
            state.angle = try args.optional("angleDegrees") ?? state.angle; state.pitch = try args.optional("pitchDegrees") ?? state.pitch
            state.steering = try args.optional("steeringDegrees") ?? state.steering; state.rpm = try args.optional("rpm") ?? state.rpm
            guard abs(state.angle) <= 1e9, (-65...45).contains(state.pitch), abs(state.steering) <= 180, abs(state.rpm) <= 30 else {
                throw MCPFailure("Use ±180° steering, −65° to +45° pitch, ±30 rpm and up to one billion degrees of drive travel.")
            }
            if action != "pause" { state.axes = nil }
            state.playing = action == "play"; state.audible=false; doc.showCompound(state)
        case "close": doc.closeCompound()
        case "inspect": break
        default: throw MCPFailure("Unknown compound motion action.")
        }
        let manifest = doc.part.package.manifest
        reply.merge(["revision": manifest.revision, "configured": manifest.compoundMotion != nil,
                     "active": doc.compoundState != nil, "playing": doc.compoundState?.playing ?? false]) { _, v in v }
        if action == "inspect", let rig = manifest.compoundMotion { reply["joints"] = try json(rig.joints) }
        if let state = doc.compoundState {
            reply.merge(["angleDegrees": state.angle, "steeringDegrees": state.steering, "pitchDegrees": state.pitch,
                         "rpm": state.rpm, "movingBodies": doc.compoundPose.count]) { _, v in v }
            if manifest.compoundMotion?.hasAlmanac == true {
                reply["almanac"] = try json(CompoundMotion.Almanac(state.channels))
            }
            if try args.optional("detail") == true {
                let poses = doc.compoundPose.byBody
                reply["transforms"] = try poses.keys.sorted().map { ["body": $0.description, "transform": try json(poses[$0]!.transform)] as Object }
            }
        }
        return reply
    }
}
