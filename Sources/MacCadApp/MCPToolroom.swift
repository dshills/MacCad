import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let toolroomTool: Tool = {
        typealias D = ToolroomDrive
        let axis = choice(D.Axis.self), chuck = choice(D.Chuck.self)
        let row = modelingObject(["joint": intRange(0...255), "channel": choice(D.Channel.self), "gain": number],
                                 requiring: ["joint","channel"])
        let gear = modelingObject(["name":string, "ratio":number], requiring:["name","ratio"])
        let pitch = modelingObject(["name":string, "mmPerTurn":number, "tpi":number], requiring:["name"])
        let slide = modelingObject(["axis":axis, "minimum":number, "maximum":number, "pitch":number,
                                    "backlash":number, "divisions":integer],
                                   requiring:["axis","minimum","maximum","pitch","backlash","divisions"])
        let group = modelingObject(["chuck":chuck, "joints":array(intRange(0...255), min:1, max:256, unique:true)],
                                   requiring:["chuck","joints"])
        let setup = modelingObject(["bindings":array(row,min:1,max:256), "axes":array(slide,max:4),
                                    "gears":array(gear,min:1,max:128), "feeds":array(pitch,min:1,max:128),
                                    "threads":array(pitch,min:1,max:128), "screwPitch":number, "feedPitch":number,
                                    "chuck":chuck, "jawMinimum":number, "jawMaximum":number,
                                    "chuckSets":array(group,max:3), "covers":strings],
                                   requiring:["bindings","axes","gears","feeds","threads","screwPitch","feedPitch",
                                              "chuck","jawMinimum","jawMaximum"])
        let step = uniformObject(["end","radius"])
        let turning = modelingObject(["stock":string,"tools":strings,"obstacles":strings,"origin":coordinates,
                                      "tip":coordinates,"radius":number,"length":number,"feed":number,
                                      "pitch":number,"threadLength":number,"steps":array(step,min:1,max:16)],
                                     requiring:["stock","tools","obstacles","origin","tip","radius","length","feed",
                                                "pitch","threadLength","steps"])
        let digits = modelingObject(["axis":axis,"scale":number,"offset":number,"decimals":integer,
                                     "digits":array(array(string,min:7,max:7,unique:true)), "minus":string],
                                    requiring:["axis","scale","offset","decimals","digits"])
        let command = modelingObject(["gear":integer,"feed":integer,"thread":integer,"direction":choice(D.Direction.self),
                                      "clutch":boolean,"engagement":choice(D.Engagement.self),"turns":number,"wheel":axis,
                                      "wheelTurns":number,"zero":axis,"chuck":chuck,"openingMM":number,"jaw":intRange(1...4)],
                                     requiring:[])
        return tool("toolroom", """
            Operate a selectable transmission on a saved compound joint tree. Inspect with detail for setup,
            turning, readout and transforms. Save replaces the complete setup and optional turning and readout.
            Use zero-based joint indices. A gain scales shaft turns, mm or selector detents. Use mmPerTurn or tpi.
            Save and clear support preview. Control sends incremental commands in order, atomically. Select zero-based
            gear/feed/thread before turns (input revolutions). wheel with wheelTurns jogs an axis. zero sets its DRO.
            openingMM is radial offset from home. Set jaw 1–4 only for independent. Operate clicks a bound bodyID
            or drags a wheel by wheelTurns. Play uses input rpm. Pause freezes. Reset returns home. Close restores
            the document. Cut scrubs a separate X-axis preview by fraction (0–1) or animates with play=true for
            seconds, using the selected feed and thread pitches. Manual returns to the prior setup. Check samples
            tool-to-fixture contacts through fraction, including pass boundaries. It does not prove clearance between
            samples or produce machine code. Only save and clear edit the model. Export the current viewport as PNG.
            """, ["revision":integer, "action":choice(["inspect","save","clear","control","operate","play","pause",
                                                      "reset","cut","manual","check","close"]),
                  "setup":setup, "turning":turning, "readout":array(digits), "preview":boolean,
                  "commands":array(command,min:1,max:256), "bodyID":string,"wheelTurns":number,
                  "rpm":range(0.1...600), "cutaway":boolean, "fraction":range(0...1), "seconds":range(2...300),
                  "play":boolean,"samples":intRange(1...128),"clearanceMM":range(0...10000),"detail":boolean],
                    requiring:["revision","action"])
    }()

    func toolroom(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let revision: UInt64 = try args.required("revision"), action: String = try args.required("action")
        var package = doc.part.package
        guard package.manifest.revision == revision, !doc.saving, var rig = package.manifest.compoundMotion else {
            throw MCPFailure("Read the current revision and choose a saved compound joint tree.")
        }
        let saving = action == "save" || action == "clear"
        guard !args.hasAny(["setup","turning","readout"]) || action == "save",
              !args.has("preview") || saving, !args.has("commands") || action == "control",
              !args.hasAny(["bodyID","wheelTurns"]) || action == "operate",
              !args.has("rpm") || ["control","play"].contains(action),
              !args.hasAny(["play","seconds"]) || action == "cut",
              !args.has("fraction") || ["cut","check"].contains(action),
              !args.hasAny(["samples","clearanceMM"]) || action == "check",
              !args.has("cutaway") || ["control","play","cut","manual"].contains(action) else {
            throw MCPFailure("Use the fields for the selected toolroom action.")
        }
        var result: Object = [:]
        if saving {
            guard doc.compoundState == nil else { throw MCPFailure("Close Machine Controls before changing the drive setup.") }
            try requireRevision(args, in: doc)
            let preview: Bool = try args.optional("preview") ?? false
            rig.toolroom = action == "save" ? try args.required("setup") : nil
            rig.turning = try args.optional("turning")
            rig.readout = try args.optional("readout")
            let bodies = doc.part.assembledBodies
            try rig.validate(members: Set(bodies.map(\.id)))
            if let profile = rig.turning, let blank = bodies.first(where: { $0.id == profile.stock }) {
                try profile.verifyStock(blank)
            }
            if package.manifest.compoundMotion != rig {
                package.manifest.compoundMotion = rig
                _ = try await doc.evaluateMCPModel(at:revision,preview:preview) { try await $0.prepare(package) }
            }
            result["preview"] = preview
        }
        result["revision"] = doc.part.package.manifest.revision
        result["configured"] = rig.toolroom != nil
        guard let drive = rig.toolroom else {
            if saving || action == "inspect" { return result }
            throw MCPFailure("Save a transmission first.")
        }
        let active = doc.toolroomSession
        var state = active ?? ToolroomSession()
        state.message = nil
        if let value: Bool = try args.optional("cutaway") { state.cutaway = value }
        if let rpm: Double = try args.optional("rpm") { state.rpm = rpm }
        switch action {
        case "inspect","save","clear": break
        case "close":
            if active != nil { doc.closeCompound() }
            state = .init()
        case "control":
            if args.has("commands") {
                let batch: [ToolroomDrive.Command] = try args.required("commands")
                guard (1...256).contains(batch.count) else { throw MCPFailure("Choose 1–256 machine commands.") }
                for command in batch { try state.operate(command, drive:drive) }
            }
        case "operate":
            if active == nil { try state.prepare(rig) }
            let id: CADID = try args.required("bodyID")
            guard doc.visibleGeometry.contains(where: { $0.id == id }) else { throw MCPFailure("Pick a visible control.") }
            try state.touch(id, turns:args.optional("wheelTurns"), rig:rig)
        case "play":
            guard state.position == nil else { throw MCPFailure("Use cut with play to run the machining preview.") }
            state.playing = true
        case "pause":
            guard active != nil else { throw MCPFailure("Open Machine Controls before pausing.") }
            state.playing = false
        case "reset": state = .init()
        case "manual": state.position = nil; state.playing = false
        case "cut":
            state.position = try args.optional("fraction") ?? state.position ?? 0
            state.cutSeconds = try args.optional("seconds") ?? state.cutSeconds
            state.playing = try args.optional("play") ?? false
            if state.playing && state.position == 1 { state.position = 0 }
        case "check":
            let part = doc.part
            let report = try await ToolroomCut.check(state.profile(rig), in:part,
                                                      through:args.optional("fraction") ?? 1,
                                                      samples:args.optional("samples") ?? 24,
                                                      clearanceMM:args.optional("clearanceMM") ?? 0,
                                                      from:state.manual, using:doc.geometry)
            guard doc.part.evaluationID == part.evaluationID else { throw MCPFailure("Machine changed during the check.") }
            result["clearance"] = try json(report)
        default: throw MCPFailure("Unknown toolroom action.")
        }
        if !saving && !["inspect","check","close"].contains(action) {
            try state.prepare(rig)
            try doc.presentToolroom(state)
        } else if active == nil || action == "close" { try state.prepare(rig) }
        result["active"] = doc.toolroomSession != nil
        result["playing"] = state.playing
        result["rpm"] = state.rpm
        result["seconds"] = state.cutSeconds
        result["cutaway"] = state.cutaway
        result["machine"] = try json(drive.report(state.displayed))
        result["hidden"] = state.hidden.map(\.description).sorted()
        result["readings"] = (rig.readout ?? []).map { $0.value(state.displayed) }
        if let cut = state.frame { result["cut"] = try json(cut.reading) }
        if try args.optional("detail") == true {
            result["setup"] = try json(drive)
            if let p = rig.turning { result["turning"] = try json(p) }
            if let r = rig.readout { result["readout"] = try json(r) }
            result["joints"] = try json(rig.joints)
            let motions = drive.pose(state.displayed, joints:rig.joints)
            result["transforms"] = try motions.keys.sorted().map { ["body":$0.description, "transform":try json(motions[$0]!.transform)] as Object }
        }
        return result
    }
}
