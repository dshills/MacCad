import Foundation
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let factoryTool: Tool = {
        let bodyPair = modelingObject(["first":string,"second":string],requiring:["first","second"])
        let pairs = array(bodyPair,max:2048)
        let stock = modelingObject(["diameter":number,"insideDiameter":number,"minimumWallMM":number,"width":number,"depth":number,"length":number],requiring:["length"])
        let grip = modelingObject(["kind":choice(FactoryProgram.Fixture.Kind.self),"slides":array(integer,min:2,max:3),
                                   "opening":number,"engagement":number,"minimumGrip":number],
                                  requiring:["kind","slides","opening","engagement","minimumGrip"])
        let cut = modelingObject(["kind":choice(FactoryStock.Kind.self),"start":xyz,"end":xyz,"radius":number,
                                  "pitch":number,"depth":number],requiring:["kind","start","end"])
        let cutter = modelingObject(["name":string,"reach":number,"diameter":number,"cornerRadius":number,"accessWidth":number],
                                     requiring:["name","reach","diameter"])
        let link = modelingObject(["kind":choice(FactoryProgram.Interface.Kind.self),"first":string,
                                   "second":string,"normal":xyz,"tolerance":number,"engagement":number],
                                  requiring:["kind","first","tolerance"])
        let probe = modelingObject(["sensor":string,"start":xyz,"direction":xyz,"nominal":number,"tolerance":number],
                                    requiring:["start","direction","nominal","tolerance"])
        let op = modelingObject(["name":string,"station":string,"seconds":number,"motion":integer,"parallel":boolean,
                                 "verifyEndDiameter":boolean,"waitFor":string,"emit":string,"clamp":boolean,"cut":cut,"tool":cutter,"probe":probe,"interfaces":array(link,max:256)],
                                requiring:["name","station","seconds"])
        let setup = modelingObject(["body":string,"blank":stock,"origin":xyz,"axis":xyz,"radial":xyz,"fixture":grip,
                                    "operations":array(op,min:1,max:128),"finishedSize":xyz,"allowance":number,
                                    "contacts":pairs],requiring:["body","blank","origin","axis","radial","operations"])
        return tool("factory","""
        Digital Factory in mm and seconds. Inspect detail:true returns the program. Save/clear edit it, preview:true validates.
        Set blank.insideDiameter for tube stock and blank.minimumWallMM for the finished hollow turned wall including thread roots. Local stock is centered in XY starting at Z=0. Set axis to world Z direction of the blank and radial to its X.
        Cut coordinates are [radius,0,z] for lathe passes, XYZ tip for flat mills and drills. Probe by ray with nominal distance.
        Motion is a zero-based Robot Cell step. Parallel operations share a start and require independent stations and axes.
        Fixture slide indices are zero-based. Clamp closes or releases the jaws. Wait for or emit named signals.
        At step end check support/drive interfaces between first and second solids, tolerance in mm.
        For grip/seat use first pad, world normal from stock toward pad and minimum axial engagement in mm.
        Probe sensor anchors the ray to a body tip along the home world direction, replacing local start.
        Set operations[].verifyEndDiameter to require a matching circular rim of the CAD body at the cut endpoint, in the stock frame.
        Study a supplied or saved setup for grip, timing, DFM and inspection. Compare up to 12 complete programs by goal.
        Contacts lists posed solid contacts. Collision checks the full motion or explicit pairs/selection, including hidden bodies,
        excluding supplied allowed contacts and using authored uncut solids. Empty allowed overrides saved contact allowances.
        stockContacts rebuilds remaining material at seconds or from/to with 2–65 samples and optional selected hardware.
        Reports sampled contact, including intentional contact, independent of saved allowances. Thread crests bound the thread.
        Seek seconds, play at speed, pause, signal replacement inputs, close, or export current stock-local binary STL to path.
        Only save and clear change the document. No controller output. All actions require the current revision.
        """,["action":choice(["inspect","save","clear","study","compare","contacts","collision","stockContacts","seek","signal","play","pause","close","export"]),
             "revision":integer,"detail":boolean,"setup":setup,"preview":boolean,"candidates":array(setup,min:1,max:12),
             "goal":choice(FactoryProgram.Goal.self),"resolution":intRange(12...256),"seconds":number,"signals":array(string,max:256),
             "samples":intRange(2...65),"speed":range(0.1...4),"selected":uniqueStrings,"pairs":pairs,"allowed":pairs,"from":number,"to":number,
             "budget":intRange(1...65536),"clearanceMM":number,"path":string,"overwrite":boolean],requiring:["action","revision"])
    }()

    func factory(_ args: Arguments, in window: DocumentWindow) async throws -> Object {
        let doc = window.sceneDocument
        let revision: UInt64 = try args.required("revision")
        let action: String = try args.required("action")
        let common = ["setup","selected","allowed","budget","clearanceMM"]
        let fields: [String:[String]] = [
            "inspect":["detail"],"save":["setup","preview"],"clear":["preview"],"study":["setup","resolution"],
            "compare":["candidates","goal","resolution"],"contacts":common+["seconds"],"collision":common+["pairs","from","to"],
            "stockContacts":["setup","selected","clearanceMM","seconds","from","to","samples"],
            "seek":["seconds","signals","resolution"],"signal":["signals"],"play":["speed","signals"],
            "pause":[],"close":[],"export":["path","overwrite"]]
        guard let allowedKeys = fields[action] else { throw MCPFailure("Unknown factory action.") }
        try args.requireKeys(Set(["document","revision","action"] + allowedKeys),"Check the arguments for \(action).")
        func current() throws {
            guard revision == doc.part.package.manifest.revision, !doc.saving else {
                throw MCPFailure("Read the current revision before using Digital Factory.")
            }
        }
        try current()
        let manifest = doc.part.package.manifest
        var result: Object = ["revision":revision,"configured":manifest.factory != nil,"active":doc.factorySession != nil]
        let bodies = doc.part.assembledBodies, geometry = doc.geometry
        let members = Set(bodies.map(\.id)), rig = manifest.robotCell
        let resolution: Int = try args.optional("resolution") ?? doc.factorySession?.resolution ?? 96
        if action == "save" || action == "clear" {
            try requireRevision(args,in:doc)
            let job: FactoryProgram? = action == "save" ? try args.required("setup") : nil
            let preview: Bool = try args.optional("preview") ?? false
            try await doc.saveFactory(job,at:revision,preview:preview)
            return ["revision":doc.part.package.manifest.revision,"configured":job != nil,"preview":preview]
        }
        if action == "close" { doc.closeFactory(); result["active"] = false; return result }
        if action == "compare" {
            let candidates: [FactoryProgram] = try args.required("candidates")
            let goal: FactoryProgram.Goal = try args.optional("goal") ?? .time
            let ranking = try await Task.detached(priority:.userInitiated) {
                try await FactoryProgram.compareMeasured(candidates,cell:rig,bodies:bodies,using:geometry,goal:goal,resolution:resolution)
            }.value
            try current()
            result["ranking"] = try json(ranking)
            if let first = ranking.first, first.feasible { result["recommended"] = first.index }
            result["scope"] = "Declared dimensions, cutting, probes and required station interfaces. Check collisions separately."
            return result
        }
        let supplied: FactoryProgram? = try args.optional("setup")
        guard let program = supplied ?? manifest.factory else {
            if action == "inspect" { return result }
            throw MCPFailure("Create a Digital Factory setup first.")
        }
        let schedule: FactoryProgram.Schedule
        do {
            if supplied == nil, let running = doc.factorySession { schedule = running.schedule }
            else { schedule = try program.schedule(cell:rig,members:members) }
        } catch {
            // Keep broken references inspectable after a body or rig edit.
            guard action == "inspect" else { throw error }
            result["setupError"] = error.localizedDescription
            if try args.optional("detail") == true { result["setup"] = try json(program) }
            return result
        }
        result["duration"] = schedule.seconds
        if let grip = schedule.grip { result["grip"] = try json(grip) }
        if action == "study" {
            let report = try await Task.detached(priority:.userInitiated) {
                try await program.measuredStudy(schedule,bodies:bodies,using:geometry,resolution:resolution)
            }.value
            try current()
            result["study"] = try json(report); result["acceptable"] = report.acceptable
            return result
        }
        if action == "stockContacts" {
            let moment: Double? = try args.optional("seconds")
            let start: Double? = try args.optional("from"), end: Double? = try args.optional("to")
            let count: Int? = try args.optional("samples")
            guard (moment != nil && start == nil && end == nil && count == nil) ||
                    (moment == nil && start != nil && end != nil && count != nil) else {
                throw MCPFailure("Choose seconds or provide from, to and samples together.")
            }
            let ids: [CADID] = try args.optional("selected") ?? []
            let gap: Double = try args.optional("clearanceMM") ?? 0
            let report = try await Task.detached(priority:.userInitiated) {
                try await program.stockContacts(schedule,bodies:bodies,selected:Set(ids),
                    from:moment ?? start!,to:moment ?? end!,samples:count ?? 1,clearance:gap,using:geometry)
            }.value
            try current()
            result["stockContacts"] = try json(report)
            result["scope"] = "Sampled remaining stock, including intended contacts. Full thread crests. Check between poses separately."
            return result
        }
        if action == "contacts" || action == "collision" {
            let selected: [CADID] = try args.optional("selected") ?? []
            let allowed: [FactoryCollision.Pair] = try args.optional("allowed") ?? program.contacts ?? []
            let budget: Int = try args.optional("budget") ?? 4096
            let margin: Double = try args.optional("clearanceMM") ?? 0
            result["allowed"] = try json(allowed)
            result["scope"] = "Programmed moves assuming inputs arrive. Authored solids before cutting, excluding flexible lines."
            if action == "contacts" {
                let report = try await FactoryCollision.contacts(in:doc.part,cell:schedule.machine,
                    seconds:args.optional("seconds") ?? 0,clearanceMM:margin,selected:Set(selected),allowed:allowed,
                    budget:budget,using:doc.geometry)
                result["contacts"] = try json(report)
            } else {
                let report = try await FactoryCollision.check(in:doc.part,cell:schedule.machine,clearanceMM:margin,
                    selected:Set(selected),pairs:args.optional("pairs") ?? [],allowed:allowed,
                    from:args.optional("from") ?? 0,to:args.optional("to"),budget:budget,using:doc.geometry)
                result["collision"] = try json(report)
            }
            try current()
            return result
        }
        if action == "inspect", try args.optional("detail") == true {
            result["setup"] = try json(program)
            result["slots"] = try json(schedule.slots)
        }
        var state = try doc.factorySession ?? FactorySession(program,schedule:schedule,resolution:resolution)
        if state.resolution != resolution {
            let signals = state.signals
            state = try FactorySession(program,schedule:schedule,resolution:resolution)
            state.signals = signals
        }
        if let inputs: [String] = try args.optional("signals") { state.signals = Set(inputs) }
        if action == "export" {
            let url = try args.path(extensions:["stl"])
            let solid = state.stock
            try await writeExport(to:url,overwrite:args.overwrite(),in:window) {
                try await Task.detached(priority:.userInitiated) { try solid.binarySTL() }.value
            }
            result["path"] = url.path
        } else if action != "inspect" {
            state.playing = false
            switch action {
            case "seek": try state.seek(args.required("seconds"))
            case "signal":
                guard args.has("signals") else { throw MCPFailure("Supply signals or [] to reset.") }
                try state.seek(state.seconds)
            case "play":
                state.speed = try args.optional("speed") ?? 1
                try state.seek(state.seconds)
                try state.play()
            case "pause": break
            default: throw MCPFailure("Unsupported factory action.")
            }
            try doc.presentFactory(state)
        }
        result["active"] = doc.factorySession != nil
        result["seconds"] = state.seconds
        result["playing"] = state.playing
        result["speed"] = state.speed
        result["signals"] = state.signals.sorted()
        result["operations"] = state.active
        result["slides"] = state.frame.slides
        result["carriers"] = state.frame.carriers
        result["centers"] = try json(state.frame.centers)
        result["pose"] = try json(state.frame.pose)
        result["resolution"] = state.resolution
        result["volumeMethod"] = program.volumeMethod
        result["initialMM3"] = state.stock.initialVolumeMM3
        result["remainingMM3"] = state.stock.volumeMM3
        result["removedMM3"] = state.stock.removedMM3
        if let gate = state.waiting { result["waiting"] = gate }
        if let message = state.message { result["stopReason"] = message }
        return result
    }
}
