import Foundation
import MacCadPersistence
import MacCadCore
import MacCadSketch

extension MacCadMCP {
    static let experienceTools: [Tool] = {
        let index = intRange(0...255)
        let vector = array(number,min:3,max:3)
        let motor = uniformObject(["resistance","inductance","ke","inertia","drag","load"])
        let reading = modelingObject(["label":string,"speed":number,"volts":number,"predicted":number,"drag":number],
                                     requiring:["label","speed","volts","predicted","drag"])
        let target = uniformObject(["time","target"])
        let controller = modelingObject([
            "mode":choice(["position","velocity"]),"target":number,"kp":number,"ki":number,"kd":number,
            "limitV":number,"targets":array(target,max:128)
        ],requiring:["mode","target","kp","ki","kd","limitV"])
        let disturbance = modelingObject([
            "baseJoint":index,"amplitude":number,"frequencyHz":number,"phaseDegrees":number,
            "force":number,"payload":number,"startTime":number,"endTime":number
        ],requiring:[])
        let drive = modelingObject(["name":string,"motor":motor,"travel":number,"pitchDiameterMM":number],requiring:["name"])
        let axis = modelingObject(["joint":index,"lower":number,"upper":number,"inertia":number,
            "start":number,"speed":number,"load":number,"friction":number,"damping":number,
            "spring":number,"neutral":number,"bounce":number,"motor":motor,"travel":number,
            "control":controller,"disturbance":disturbance,"proximity":number,"locked":boolean,
            "volts":number,"sensor":number,"readings":array(reading,max:32)], requiring:["joint","lower","upper","inertia"])
        let cue = modelingObject(["joint":index,"time":number,"volts":number],requiring:["joint","time","volts"])
        let link = modelingObject(["joint":index,"driver":index,"gain":number],requiring:["joint","driver","gain"])
        let lead = modelingObject(["joint":index,"anchor":vector,"tip":vector,"lengthMM":number],
                                  requiring:["joint","anchor","tip","lengthMM"])
        let contact = modelingObject(["left":index,"right":index,"gapMM":number,"bounce":number],
                                     requiring:["left","right","gapMM","bounce"])
        let program = modelingObject(["seconds":range(0.001...60),"gravity":number,"cameraJoint":index,
            "axes":array(axis,min:1,max:12),"cues":array(cue,max:128),"followers":array(link,max:128),
            "contacts":array(contact,max:6),"lead":lead],requiring:["seconds","axes"])
        let trial = modelingObject(["travel":number,"volts":number,"inertia":number,"costUSD":number],requiring:["travel"])
        return [
            tool("experience", """
            Operate a saved ordinary Compound Motion tree. Inspect for zero-based joint indices. Configure replaces the complete program as one edit. Clear removes only this program. Simulate is read-only. Show or play at a fraction, pause or close. With an open preview, play resumes. Command writes a new volts cue for axis (array index), replacing its future commands and resuming. Save commits and closes the preview. Close alone discards it. Optional program for simulate/show/play. Joint positions and speed in mm or degrees per second. Axis inertia kg for slides, kg m² for rotation. Signed load in N or Nm, spring and damping per SI unit. Gravity signed along Z for slides. Motor fields in SI. Travel is mm or degrees per motor revolution. Sensor latches voltage to zero until restart. Cues set voltage at seconds. Followers use driver displacement times gain. Contact gap is the free distance between parallel slides at zero. Lead checks sampled straight-line reach from fixed anchor to moving tip. For feedback axes use control with PID gains, voltage limit and optional time-ordered target steps instead of cues. Target sets a live step, compare switches to the uncontrolled baseline at the current time. Disturbance amplitude is continuous sine displacement of a free ancestor baseJoint or the same joint. Force (N or Nm) and payload (kg or kg m²) apply from startTime until endTime. Proximity is distance to either stop. Feedback includes encoder, base, combined position, velocity, acceleration, axial effort, switch and saturation readings. Save before exporting animation mode experience or mounted.
            """,["action":choice(["inspect","configure","clear","simulate","show","play","pause","command","target","compare","save","close"]),
                 "revision":integer,"program":program,"samples":intRange(2...601),"fraction":range(0...1),"mounted":boolean,"axis":intRange(0...11),"volts":number,"target":number,"uncontrolled":boolean],
                 requiring:["revision","action"]),
            tool("experience_control", """
            Read-only. Use a saved Experience or supply a draft program. Compare returns synchronized controlled and uncontrolled telemetry. Base-driven controlled axes lock to the platform, other controlled axes receive zero volts. Tune searches PID gains for a zero-based axis, optionally comparing motors and travel per turn. For linear axes pitchDiameterMM gives travel = pi times diameter. Rank by sampled RMS tracking error then total supplied joules. maxError limits peak sampled error, maxAmps limits peak individual winding current. Correlate accepts absolute CSV path or inline csv with header time,position (seconds and measured mm or degrees including base). Optional fit estimates viscous damping. Preview best or fitted via experience show with program, then explicitly save. Transmission changes describe a study and do not resize solids.
            """,["revision":integer,"action":choice(["compare","tune","correlate"]),"axis":intRange(0...11),
                 "program":program,"samples":intRange(2...601),"maxAmps":number,"maxError":number,
                 "varyDrive":boolean,"choices":array(drive,max:6),"path":string,"csv":string,"fit":boolean],
                 requiring:["revision","action"],readOnly:true),
            tool("experience_trials","Compare motor travel per revolution, payload inertia, voltage and declared price for a zero-based axis index. Rank passing trials by supplied joules. minimumTravel uses absolute net mm or degrees. maxAmps caps individual winding current. Missing price fails a budget. No edits.",
                 ["revision":integer,"axis":intRange(0...11),"trials":array(trial,min:1,max:32),
                  "minimumTravel":number,"maxAmps":number,"budgetUSD":number],
                 requiring:["revision","axis","trials","minimumTravel","maxAmps"],readOnly:true),
            tool("experience_bench","Use a zero-based axis index. Read a local .elab v4 direct motor circuit with importMotor. Use exportLoad with templatePath (original .elab) and a new .elab path for an equivalent steady drive including reflected inertia and viscous damping. Excludes dry friction, stops and cues. Calibrate from measured signed steady speed in mm/s or degrees/s under the initial voltage and record a label. Import and calibrate edit the document. Save separately.",
                 ["revision":integer,"axis":intRange(0...11),"action":choice(["importMotor","exportLoad","calibrate"]),
                  "path":string,"templatePath":string,"label":string,"speed":number,"travel":number],
                 requiring:["revision","axis","action"])
        ]
    }()

    func experienceRequest(_ name:String, _ args:Arguments, in doc:SceneDocument) async throws -> Object {
        let revision: UInt64 = try args.required("revision")
        guard revision == doc.part.package.manifest.revision, !doc.saving,
              let rig = doc.part.package.manifest.compoundMotion else {
            throw MCPFailure("Save a compound rig and use its current revision.")
        }
        if name == "maccad_experience_trials" {
            let axis: Int = try args.required("axis"), trials: [ExperienceTrial] = try args.required("trials")
            let limit: Double = try args.required("maxAmps"), target: Double = try args.required("minimumTravel")
            let budget: Double? = try args.optional("budgetUSD")
            guard let setup = rig.experience, (1...32).contains(trials.count) else { throw MCPFailure("Save a program and provide 1–32 trials.") }
            let rows = try await Self.runDetached {
                try trials.map { try $0.evaluate(setup,rig,axis:axis,distance:target,current:limit,budget:budget) }
            }
            guard revision == doc.part.package.manifest.revision else { throw MCPFailure("The model changed during the trial.") }
            let ranked = rows.indices.filter { rows[$0].reasons == [] }.sorted { (rows[$0].suppliedJ ?? 0) < (rows[$1].suppliedJ ?? 0) }
            return ["trials":try json(rows),"passingIndicesByEnergy":ranked,"revision":revision]
        }
        let action: String = try args.required("action")
        if name == "maccad_experience_control" {
            let draft: Experience? = try args.optional("program")
            guard let p = draft ?? rig.experience else { throw MCPFailure("Supply or save an Experience program.") }
            let bytes: Data
            switch action {
            case "compare":
                let samples: Int = try args.optional("samples") ?? 241
                guard (2...601).contains(samples), p.axes.contains(where:{ $0.control != nil }) else {
                    throw MCPFailure("Choose a controlled program and 2–601 samples.")
                }
                bytes = try await Self.runDetached {
                    let runs = try ["controlled":p.simulate(in:rig,samples:samples),
                                    "uncontrolled":p.uncontrolled().simulate(in:rig,samples:samples)]
                    return try JSONEncoder().encode(runs)
                }
            case "tune":
                let i: Int = try args.required("axis")
                let current: Double = try args.optional("maxAmps") ?? 10
                let error: Double = try args.optional("maxError") ?? 1e6
                let vary: Bool = try args.optional("varyDrive") ?? false
                let choices: [Experience.DriveOption] = try args.optional("choices") ?? []
                bytes = try await Self.runDetached {
                    try JSONEncoder().encode(p.tune(in:rig,axis:i,maxAmps:current,maxError:error,varyDrive:vary,choices:choices))
                }
            case "correlate":
                let i: Int = try args.required("axis")
                let fit: Bool = try args.optional("fit") ?? false
                let text: String? = try args.optional("csv")
                guard (text == nil) != (args.values["path"] == nil) else {
                    throw MCPFailure("Supply one of csv or path.")
                }
                let file = try text == nil ? args.path(extensions:["csv"]) : nil
                bytes = try await Self.runDetached {
                    let csv: String
                    if let file {
                        let info = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
                        guard info.isRegularFile == true, let size = info.fileSize, size <= 262144 else {
                            throw MCPFailure("Use a CSV file up to 256 KiB.")
                        }
                        csv = try String(contentsOf:file,encoding:.utf8)
                    } else { csv = text ?? "" }
                    return try JSONEncoder().encode(p.correlate(in:rig,axis:i,csv:csv,fit:fit))
                }
            default: throw MCPFailure("Choose compare, tune or correlate.")
            }
            guard revision == doc.part.package.manifest.revision else { throw MCPFailure("The rig changed. Repeat the study.") }
            return ["revision":revision,"study":MCPServer.EncodedMember(bytes:bytes)]
        }
        if name == "maccad_experience_bench" {
            let i: Int = try args.required("axis")
            guard var p = rig.experience, p.axes.indices.contains(i) else { throw MCPFailure("Choose a saved drive axis.") }
            let linear = rig.joints[p.axes[i].joint].linear
            switch action {
            case "importMotor":
                let circuit = try ExperienceCircuit(args.path(extensions:["elab"]))
                p.axes[i].motor = circuit.motor
                p.axes[i].volts = circuit.volts
                p.axes[i].travel = try args.optional("travel") ?? p.axes[i].travel
            case "exportLoad":
                let source = try Arguments(values:["path":args.required("templatePath") as String]).path(extensions:["elab"])
                let destination = try args.path(extensions:["elab"])
                let bytes = try ExperienceCircuit(source).exporting(p.axes[i],linear:linear)
                try await STEPDestination.write(to:destination,replacingExisting:false) { try bytes.write(to:$0) }
                return ["path":destination.path,"revision":revision,"model":"constant voltage and reflected inertia and damping"]
            case "calibrate":
                try p.record(axis:i,rig:rig,label:args.required("label"),speed:args.required("speed"))
            default: throw MCPFailure("Unknown bench operation.")
            }
            try await doc.saveExperience(p,at:revision)
            return ["revision":doc.part.package.manifest.revision,"axis":try json(p.axes[i])]
        }
        var result: Object = [:]
        switch action {
        case "inspect":
            result["joints"] = rig.joints.enumerated().map { i,j in
                ["joint":i,"name":j.name,"units":j.linear ? "mm" : "degrees"] as Object
            }
        case "configure","clear":
            let edit: Experience? = action == "clear" ? nil : try args.required("program")
            try await doc.saveExperience(edit,at:revision)
        case "show","play","simulate":
            let supplied: Experience? = try args.optional("program")
            let session = action == "simulate" || supplied != nil ? nil : doc.experienceSession
            guard let program = supplied ?? session?.program ?? rig.experience else { throw MCPFailure("Supply or save an experience program.") }
            let count: Int = try args.optional("samples") ?? 241
            guard (2...601).contains(count) else { throw MCPFailure("Choose 2–601 samples.") }
            if action == "simulate" {
                let run = try await Self.runDetached {
                    try JSONEncoder().encode(program.simulate(in:rig,samples:count))
                }
                guard revision == doc.part.package.manifest.revision else { throw MCPFailure("The rig changed. Run again.") }
                result["run"] = MCPServer.EncodedMember(bytes:run)
            } else {
                let fraction: Double = try args.optional("fraction") ?? session?.fraction ?? 0
                let mounted: Bool = try args.optional("mounted") ?? session?.mounted ?? false
                try doc.presentExperience(program,fraction:fraction,play:action == "play",mounted:mounted)
            }
        case "compare":
            try doc.compareExperience(args.required("uncontrolled"))
        case "target":
            try doc.targetExperience(axis:args.required("axis"),target:args.required("target"))
        case "command":
            try doc.commandExperience(axis:args.required("axis"),volts:args.required("volts"))
        case "save":
            guard let active = doc.experienceSession else { throw MCPFailure("Open Experience first.") }
            doc.closeCompound()
            try await doc.saveExperience(active.program,at:revision)
        case "pause":
            guard doc.experienceSession != nil else { throw MCPFailure("Open Experience first.") }
            doc.pauseExperience()
        case "close":
            if doc.experienceSession != nil { doc.closeCompound() }
        default: throw MCPFailure("Unknown Experience action.")
        }
        result["revision"] = doc.part.package.manifest.revision
        result["active"] = doc.experienceSession != nil
        if let p = doc.part.package.manifest.compoundMotion?.experience { result["program"] = try json(p) }
        if let s = doc.experienceSession {
            result["activeProgram"] = try json(s.program)
            result["uncontrolled"] = s.uncontrolled
            result["playing"] = s.playing
            result["frame"] = try json(s.run.at(s.fraction))
            result["mounted"] = s.mounted
        }
        return result
    }
}
