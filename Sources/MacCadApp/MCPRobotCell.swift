import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let robotCellTool: Tool = {
        let carrier = intRange(-1...43)
        let joint = modelingObject(["name":string,"kind":choice(RobotKinematics.Kind.self),"pivot":xyz,
                                    "axis":xyz,"lower":number,"upper":number,"radius":number],
                                   requiring:["name","pivot","axis","lower","upper"])
        let arm = modelingObject(["joints":array(joint,min:1,max:12),"toolTip":xyz],requiring:["joints","toolTip"])
        let box = modelingObject(["name":string,"minimum":xyz,"maximum":xyz],requiring:["name","minimum","maximum"])
        let route = modelingObject(["kind":choice(RobotRouting.Kind.self),"anchors":array(xyz,min:2,max:32),
                                    "obstacles":array(box,max:64),"radiusMM":number,"bendRadiusMM":number,
                                    "clearanceMM":number,"slackMM":number,"lengthMM":number],requiring:["anchors"])
        let line = modelingObject(["name":string,"route":route,"parents":array(carrier,min:2,max:32)],
                                  requiring:["name","route","parents"])
        let slide = modelingObject(["name":string,"axis":xyz,"lower":number,"upper":number,"parent":integer,
                                    "bodies":uniqueStrings],requiring:["name","axis","lower","upper","bodies"])
        let load = modelingObject(["name":string,"bodies":uniqueStrings,"center":xyz,"pickupTolerance":number],
                                  requiring:["name","bodies","center"])
        let values = array(number,min:1,max:12), slides = array(number,max:32)
        let step = modelingObject(["name":string,"seconds":number,"values":values,"slides":slides,"waitFor":string,
                                   "emit":string,"load":integer,"carrier":carrier],requiring:["name","seconds","values","slides"])
        let setup = modelingObject(["arm":arm,"links":array(strings,min:1,max:12),"slides":array(slide,max:32),
                                    "loads":array(load,max:64),"steps":array(step,max:256),"routes":array(line,max:16),
                                    "obstacles":array(box,max:128)],requiring:["arm","links","slides","loads","routes","steps","obstacles"])
        return tool("robot_cell","""
        Inspect, configure and rehearse robots. All actions require current revision. Inspect with detail returns setup.
        Save replaces setup, clear removes it. Only these edit the document and support preview. Empty groups use [].
        Joint zero is the assembly as drawn. Use world mm XYZ and degrees, revolute or prismatic. links holds one body-ID
        array per joint. Carriers are zero-based links followed by auxiliary slides, -1 means ground or release.
        Each timed step waits for waitFor, moves all axes, then emits its signal and transfers load to carrier.
        A route has a parent carrier per anchor (first and last are ports, others clamps). Its keepouts are independent.
        Query forward with values, inverse with point and optional fixed XYZ orientation and seed, reach with samples,
        route for an independent cable/hose, or plan to point or values with optional seed and clearanceMM. Supply arm
        on forward/inverse/reach/plan for a standalone solve. Plan checks link capsules against static box obstacles only.
        Check reports sampled cycle clearances and shared line lengths. No certification of self-contact or machine safety.
        Jog values or slides, showPlan then scrub progress or playPath, seek seconds, play at speed, pause, signal
        with replacement input names, display overlays and showReach, close to restore. Export paused viewport via export_image.
        """,["action":choice(["inspect","save","clear","forward","inverse","reach","plan","route","check","jog",
                              "showPlan","scrub","playPath","seek","play","pause","signal","display","close"]),
             "revision":integer,"detail":boolean,"setup":setup,"preview":boolean,"arm":arm,"route":route,"point":xyz,
             "orientation":xyz,"values":values,"slides":slides,"seed":values,"obstacles":array(box,max:128),
             "clearanceMM":number,"signals":array(string,max:256),"samples":intRange(1...4096),"speed":range(0.1...4),
             "seconds":number,"progress":range(0...1),"overlays":boolean,"showReach":boolean,"toolLocked":boolean],
                    requiring:["action","revision"])
    }()

    func robotCell(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let action: String = try args.required("action"), revision: UInt64 = try args.required("revision")
        guard revision == doc.part.package.manifest.revision, !doc.saving else {
            throw MCPFailure("Read the current revision before operating Robot Cell.")
        }
        let fields: [String:[String]] = [
            "inspect":["detail"],"save":["setup","preview"],"clear":["preview"],"forward":["arm","values"],
            "inverse":["arm","point","orientation","seed"],"reach":["arm","samples"],"route":["route"],
            "plan":["arm","point","orientation","seed","values","obstacles","clearanceMM","samples"],
            "showPlan":["point","orientation","values","clearanceMM","samples","progress"],
            "jog":["values","slides"],"scrub":["progress"],"playPath":["speed"],
            "check":["signals","samples","clearanceMM"],"seek":["seconds","signals"],"play":["signals","speed"],
            "pause":[],"signal":["signals"],"display":["overlays","showReach","toolLocked"],"close":[]
        ]
        guard let extras = fields[action] else { throw MCPFailure("Unknown Robot Cell action.") }
        try args.requireKeys(Set(["revision","document","action"] + extras),"Use only arguments for \(action).")
        var result: Object = ["revision":revision]
        let saved = doc.part.package.manifest.robotCell
        if action == "save" || action == "clear" {
            try requireRevision(args,in:doc)
            let candidate: RobotCell? = action == "save" ? try args.required("setup") : nil
            let preview: Bool = try args.optional("preview") ?? false
            try await doc.saveRobotCell(candidate,at:revision,preview:preview)
            return ["revision":doc.part.package.manifest.revision,"configured":candidate != nil,"preview":preview]
        }
        if action == "route" {
            let route: RobotRouting = try args.required("route")
            result["route"] = try json(route.solve())
            return result
        }
        let custom: RobotKinematics? = try args.optional("arm")
        let active = doc.robotPlayback
        if action == "inspect" {
            result["configured"] = saved != nil
            result["active"] = active != nil
            guard let saved else { return result }
            if try args.optional("detail") == true { result["setup"] = try json(saved) }
        }
        guard let arm = custom ?? saved?.arm else { throw MCPFailure("Configure a Robot Cell or supply an arm for this query.") }
        let current = custom == nil ? active?.frame.pose.values : nil
        let seed: [Double] = try args.optional("seed") ?? current ?? arm.joints.map { _ in 0 }
        let samples: Int? = try args.optional("samples")
        let margin: Double = try args.optional("clearanceMM") ?? 0
        let inputs: [String]? = try args.optional("signals")
        if action == "signal" && inputs == nil { throw MCPFailure("Send input signal names or [] to reset them.") }
        let signals = inputs.map { Set($0) } ?? active?.signals ?? []
        let orientation: SIMD3<Double>? = try args.optional("orientation")
        var proposal: RobotKinematics.Path?
        switch action {
        case "forward":
            result["pose"] = try json(arm.forward(args.required("values"))); return result
        case "inverse":
            result["pose"] = try json(arm.inverse(point:args.required("point"),orientation:orientation,seed:seed)); return result
        case "reach":
            let points = try await Task.detached(priority:.userInitiated) { try arm.reach(samples:samples ?? 512) }.value
            result["points"] = try json(points); return result
        case "plan","showPlan":
            guard args.has("point") != args.has("values"), orientation == nil || args.has("point") else {
                throw MCPFailure("Specify either target joint values or a point with optional orientation.")
            }
            let target: [Double] = args.has("values") ? try args.required("values")
                : try arm.inverse(point:args.required("point"),orientation:orientation,seed:seed).values
            let boxes: [RobotKinematics.Obstacle] = try args.optional("obstacles") ?? (custom == nil ? saved?.obstacles : nil) ?? []
            let path = try await Task.detached(priority:.userInitiated) {
                try arm.plan(from:seed,to:target,obstacles:boxes,clearance:margin,samples:samples ?? 24)
            }.value
            guard doc.part.package.manifest.revision == revision,
                  action != "showPlan" || active?.viewID == doc.robotPlayback?.viewID else {
                throw MCPFailure("The cell moved or changed during planning. Pause before planning a live move.")
            }
            result["path"] = try json(path)
            result["detour"] = path.detour
            if action == "plan" { return result }
            proposal = path
        default: break
        }
        guard let cell = saved else { throw MCPFailure("Save a Robot Cell first.") }
        result["duration"] = cell.duration
        if action == "check" {
            let report = try await Task.detached(priority:.userInitiated) {
                try cell.study(samples:samples ?? 64,signals:signals,margin:margin)
            }.value
            guard doc.part.package.manifest.revision == revision else { throw MCPFailure("The cell changed during the study.") }
            result["study"] = try json(report)
            return result
        }
        if action == "close" { doc.closeRobot(); result["active"] = false; return result }
        var state = try active ?? RobotPlayback(cell,signals:signals)
        if inputs != nil { try state.signal(signals) }
        if action != "inspect" && action != "display" { state.playing = false }
        switch action {
        case "inspect","pause": break
        case "jog":
            guard args.hasAny(["values","slides"]) else { throw MCPFailure("Choose joint values or slide distances.") }
            state.path = nil; try state.trace()
            try state.jog(args.optional("values") ?? state.frame.pose.values,slides:args.optional("slides"))
        case "showPlan":
            guard let proposal else { throw MCPFailure("No planned path.") }
            state.margin = margin
            try state.setPath(proposal,at:args.optional("progress") ?? 1)
        case "scrub": try state.follow(args.required("progress"))
        case "signal": break
        case "seek": try state.seek(args.required("seconds"))
        case "play","playPath":
            state.speed = try args.optional("speed") ?? 1
            state.playingPath = action == "playPath"
            if state.playingPath {
                try state.follow(state.progress >= 1 ? 0 : state.progress)
            } else {
                guard !cell.steps.isEmpty else { throw MCPFailure("Add a step before playing the sequence.") }
                try state.seek(state.frame.seconds >= cell.duration ? 0 : state.frame.seconds)
            }
            state.playing = state.frame.waiting == nil || state.playingPath
        case "display":
            state.overlays = try args.optional("overlays") ?? state.overlays
            state.showReach = try args.optional("showReach") ?? state.showReach
            state.toolLocked = try args.optional("toolLocked") ?? state.toolLocked
            if state.showReach && state.reach.isEmpty { state.reach = try arm.reach(samples:1024) }
        default: throw MCPFailure("Unsupported Robot Cell action.")
        }
        if action != "inspect" { try doc.presentRobot(state) }
        let f = state.frame
        result["active"] = doc.robotPlayback != nil
        result["playing"] = state.playing
        result["seconds"] = f.seconds
        result["pose"] = try json(f.pose)
        result["slides"] = f.slides
        result["signals"] = f.signals.sorted()
        result["inputs"] = state.signals.sorted()
        result["carriers"] = f.carriers
        result["centers"] = try json(f.centers)
        result["routes"] = try json(state.services)
        result["overlays"] = state.overlays
        result["showReach"] = state.showReach
        result["toolLocked"] = state.toolLocked
        if state.path != nil { result["progress"] = state.progress }
        if let i = f.step { result["step"] = i; result["name"] = cell.steps[i].name }
        if let waiting = f.waiting { result["waiting"] = waiting }
        result["linkClearances"] = try json(state.gaps)
        if let gap = state.gap { result["clearance"] = try json(gap) }
        if let message = state.message { result["stopReason"] = message }
        return result
    }
}
