import SwiftUI
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers

struct ExperienceSession {
    let evaluationID: UUID
    let program: Experience
    let run: Experience.Run
    let original: Camera
    var fraction: Double
    var playing, mounted: Bool
}

extension SceneDocument {
    func saveExperience(_ program: Experience?, at revision: UInt64) async throws {
        guard canOpenCompound, var rig = part.package.manifest.compoundMotion,
              revision == part.package.manifest.revision else { throw MCPFailure("Close playback and refresh the model first.") }
        guard program != rig.experience else { return }
        rig.experience = program
        try rig.validate(members:Set(part.assembledBodies.map(\.id)))
        var package = part.package
        package.manifest.compoundMotion = rig
        _ = try await evaluateMCPModel(at:revision) { try await $0.prepare(package) }
    }

    func openExperience() {
        do {
            guard let rig = part.package.manifest.compoundMotion, let joint = rig.joints.first else { return }
            var a = Experience.Axis(joint:0,lower:joint.linear ? -100 : -180,upper:joint.linear ? 100 : 180,
                                    inertia:joint.linear ? 1 : 0.002)
            a.volts = 6; a.travel = joint.linear ? 1 : 2; a.motor = .init()
            try presentExperience(rig.experience ?? .init(seconds:4,axes:[a]))
        } catch { report(error) }
    }

    func presentExperience(_ p: Experience, fraction: Double = 0, play: Bool = false, mounted: Bool = false) throws {
        guard let rig = part.package.manifest.compoundMotion, canOpenCompound || experienceSession != nil,
              (0.001...60).contains(p.seconds), (0...1).contains(fraction), !mounted || p.cameraJoint != nil else {
            throw MCPFailure("Finish the active operation, choose a fraction from 0 to 1 and check your camera joint.")
        }
        let prior = experienceSession
        let result: Experience.Run
        if let prior, prior.evaluationID == part.evaluationID, prior.program == p {
            result = prior.run
        } else {
            result = try p.simulate(in:rig,samples:max(121,Int(p.seconds * 60)+1))
        }
        let original = prior?.original ?? camera
        if prior?.mounted == true && !mounted { camera = original }
        compoundTask?.cancel(); compoundTask = nil
        if prior == nil { compoundState = CompoundControls() }
        displayExperience(.init(evaluationID:part.evaluationID,program:p,run:result,original:original,
                                fraction:fraction,playing:false,mounted:mounted), in:rig)
        if play { playExperience() }
    }

    func scrubExperience(_ fraction: Double) {
        guard var s = experienceSession, let rig = part.package.manifest.compoundMotion else { return }
        s.fraction = min(1,max(0,fraction))
        displayExperience(s, in:rig)
    }

    private func displayExperience(_ s: ExperienceSession, in rig: CompoundMotion) {
        compoundPose = s.program.frame(s.run.at(s.fraction).states,in:rig)
        if s.mounted {
            let lens = part.package.manifest.savedCameraViews.first { $0.name == "Lens" }.map { Camera(savedPose:$0.pose) }
            camera = s.program.mounted(lens ?? s.original,poses:compoundPose,rig:rig)
        }
        experienceSession = s
    }

    func commandExperience(axis: Int, volts: Double) throws {
        guard let session = experienceSession, session.program.axes.indices.contains(axis),
              session.program.axes[axis].motor != nil else { throw MCPFailure("Select an active motor axis.") }
        var p = session.program
        let frame = session.run.at(session.fraction)
        let state = frame.states[axis]
        guard !state.tripped || session.fraction >= 1 else { throw MCPFailure("Rewind to reset the cutoff.") }
        let t = session.fraction >= 1 ? 0 : frame.time
        var keys = (p.cues ?? []).filter { $0.joint != state.joint || $0.time < t }
        keys.append(.init(time:t,joint:state.joint,volts:volts))
        p.cues = keys.sorted { $0.time < $1.time }
        try presentExperience(p, fraction:t/p.seconds, play:true, mounted:session.mounted)
    }

    func pauseExperience() {
        compoundTask?.cancel(); compoundTask = nil
        experienceSession?.playing = false
    }

    func playExperience() {
        guard let s = experienceSession else { return }
        pauseExperience()
        let begin = ProcessInfo.processInfo.systemUptime
        let from = s.fraction >= 1 ? 0 : s.fraction
        experienceSession?.playing = true
        compoundTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.experienceSession != nil else { return }
                let fraction = from + (ProcessInfo.processInfo.systemUptime - begin) / s.program.seconds
                self.scrubExperience(fraction)
                if fraction >= 1 { self.pauseExperience(); return }
                try? await Task.sleep(for:.milliseconds(16))
            }
        }
    }
}

struct ExperiencePanel: View {
    @ObservedObject var document: SceneDocument
    let session: ExperienceSession
    let rig: CompoundMotion
    @State private var selection = 0
    @State private var showEditor = false
    @State private var programText = ""
    @State private var errorMessage = ""
    @State private var payload = 1.0
    @State private var voltage = 0.0
    @State private var travel = 1.0
    @State private var speed = 0.0
    @State private var measured = 0.0
    @State private var label = "Bench 1"
    @State private var target = 0.0
    @State private var amps = 2.0
    @State private var trials = [ExperienceTrial]()
    private var axis: Int { min(selection,session.program.axes.count-1) }
    private var frame: Experience.Frame { session.run.at(session.fraction) }
    private var state: Experience.State { frame.states[axis] }

    private func update(_ p: Experience, at position: Double = 0, play: Bool = false) {
        do {
            try document.presentExperience(p,fraction:position,play:play,mounted:session.mounted && p.cameraJoint != nil)
            trials = []; errorMessage = ""
        } catch { errorMessage = error.localizedDescription }
    }
    private func command(_ volts: Double) {
        do {
            try document.commandExperience(axis:axis,volts:volts)
            trials = []; errorMessage = ""
        } catch { errorMessage = error.localizedDescription }
    }
    private func edit() {
        document.pauseExperience()
        let a = session.program.axes[axis]
        payload = a.inertia
        voltage = a.volts ?? 0
        travel = a.travel ?? 1
        speed = a.speed ?? 0
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        programText = String(decoding:(try? encoder.encode(session.program)) ?? Data(),as:UTF8.self)
        showEditor = true
    }
    private func file(_ write: Bool) {
        document.pauseExperience()
        let open = NSOpenPanel()
        open.allowedContentTypes = [UTType(filenameExtension:"elab") ?? .data]
        open.message = write ? "Select the original motor schematic as a template." : "Select an ELab DC motor schematic."
        guard open.runModal() == .OK, let url = open.url else { return }
        do {
            let circuit = try ExperienceCircuit(url)
            var p = session.program
            if write {
                let data = try circuit.exporting(p.axes[axis],linear:rig.joints[state.joint].linear)
                let save = NSSavePanel()
                save.nameFieldStringValue = "Loaded Motor.elab"
                save.allowedContentTypes = open.allowedContentTypes
                if save.runModal() == .OK, let destination = save.url { try data.write(to:destination,options:.withoutOverwriting) }
            } else {
                p.axes[axis].motor = circuit.motor
                p.axes[axis].volts = circuit.volts
                if p.axes[axis].travel == nil { p.axes[axis].travel = 1 }
                update(p)
            }
        } catch { errorMessage = error.localizedDescription }
    }

    var body: some View {
        VStack(alignment:.leading, spacing:7) {
            HStack {
                Label("Experience",systemImage:"waveform.path.ecg").font(.headline)
                Picker("Axis",selection:$selection) {
                    ForEach(session.program.axes.indices,id:\.self) { i in
                        Text(rig.joints[session.program.axes[i].joint].name).tag(i)
                    }
                }.labelsHidden().frame(maxWidth:180).onChange(of:selection) { trials = [] }
                Button(session.playing ? "Pause" : "Run",systemImage:session.playing ? "pause.fill" : "play.fill") {
                    if session.playing { document.pauseExperience() } else { document.playExperience() }
                }.buttonStyle(.borderedProminent)
                Button("Rewind",systemImage:"backward.end.fill") { document.pauseExperience(); document.scrubExperience(0) }.labelStyle(.iconOnly)
                Slider(value:Binding(get:{session.fraction},set:{ document.pauseExperience(); document.scrubExperience($0) }))
                Text(String(format:"%.2f s",frame.time)).monospacedDigit()
                if session.program.cameraJoint != nil {
                    Button(session.mounted ? "Bench" : "Lens") {
                        do { try document.presentExperience(session.program,fraction:session.fraction,play:session.playing,mounted:!session.mounted) }
                        catch { errorMessage = error.localizedDescription }
                    }
                }
                Button("Setup",action:edit)
                Button("Save") {
                    let revision = document.part.package.manifest.revision
                    document.closeCompound()
                    Task { @MainActor in
                        do { try await document.saveExperience(session.program,at:revision) }
                        catch { document.report(error) }
                    }
                }.disabled(session.program == rig.experience)
                Button("Done") { document.closeCompound() }
            }
            instruments
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(.orange).lineLimit(2) }
        }.controlSize(.small).padding(10).background(.regularMaterial)
        .sheet(isPresented:$showEditor) { editor }
    }

    private var instruments: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:14) {
                let axisUnit = rig.joints[state.joint].linear ? "mm" : "°"
                Circle().fill(state.tripped || state.stopped ? Color.orange : state.volts == 0 ? .secondary : .mint)
                    .frame(width:9,height:9).shadow(color:.mint.opacity(0.5),radius:5)
                Text(state.tripped ? "Cutoff" : state.stopped ? "At stop" : String(format:"%+.2f V",state.volts))
                Text(String(format:"%.2f %@   %+.2f %@/s    %.3f A    %.0f rpm",state.position,axisUnit,state.velocity,axisUnit,state.currentA,state.motorRPM))
                    .monospacedDigit()
                if let event = session.run.events.last(where:{ $0.time <= frame.time }) {
                    Label(String(format:"%@ · %.3f s",event.reason,event.time),systemImage:"bolt.fill")
                        .foregroundStyle(.orange)
                        .help(rig.joints[event.joint].name)
                }
                if let slack = frame.cableSlackMM {
                    Text(String(format:"Cable %+.1f mm",slack)).foregroundStyle(slack < 0 ? Color.orange : .secondary)
                }
                if let v = session.program.axes[axis].volts {
                    ControlGroup {
                        Button("Reverse") { command(-abs(v)) }
                        Button("Brake") { command(0) }
                        Button("Forward") { command(abs(v)) }
                    }.disabled(state.tripped && session.fraction < 1)
                }
                Canvas { context,size in
                    let frames = session.run.frames
                    var line = Path()
                    for (i,f) in frames.enumerated() {
                        let x = Double(i) / Double(frames.count-1) * size.width
                        let y = size.height * (0.5 - 0.46 * f.states[axis].currentA / max(0.001,session.run.peakAmps))
                        if i == 0 { line.move(to:CGPoint(x:x,y:y)) } else { line.addLine(to:CGPoint(x:x,y:y)) }
                    }
                    context.stroke(line,with:.color(.mint),lineWidth:1.25)
                    context.fill(Path(CGRect(x:session.fraction * size.width,y:0,width:1,height:size.height)),with:.color(.orange))
                }.frame(width:135,height:24).help("Winding current over this run")
            }
        }
    }

    private var driveFields: some View {
        let a = session.program.axes[axis]
        let j = rig.joints[a.joint]
        let unit = j.linear ? "mm" : "°"
        return HStack {
            Text(j.name).bold().lineLimit(1)
            Spacer()
            Text(j.linear ? "Mass kg" : "Inertia kg·m²")
            TextField("Payload",value:$payload,format:.number).frame(width:76)
            if a.motor != nil {
                Text("V")
                TextField("Volts",value:$voltage,format:.number).frame(width:54)
                Text(unit + "/turn")
                TextField("Travel",value:$travel,format:.number).frame(width:70)
            } else {
                Text("Start " + unit + "/s")
                TextField("Speed",value:$speed,format:.number).frame(width:70)
            }
            Button("Apply to preview") {
                var p = session.program
                p.axes[axis].inertia = payload
                if a.motor != nil {
                    p.axes[axis].volts = voltage
                    p.axes[axis].travel = travel
                } else { p.axes[axis].speed = speed }
                update(p)
            }
        }
    }

    private var editor: some View {
        VStack(alignment:.leading,spacing:12) {
            Text("Drive setup").font(.title2.bold())
            Text("Apply changes to the preview, then close this sheet and choose Save to keep them.").foregroundStyle(.secondary)
            driveFields
            Divider()
            HStack {
                Button("Read ELab…") { file(false) }
                Button("Export load…") { file(true) }
                Spacer()
                Text(rig.joints[state.joint].linear ? "Steady mm/s" : "Steady °/s")
                TextField("Reading",value:$measured,format:.number).frame(width:70)
                TextField("Label",text:$label).frame(width:90)
                Button("Calibrate") {
                    var p = session.program
                    do {
                        try p.record(axis:axis,rig:rig,label:label,speed:measured)
                        update(p)
                    } catch { errorMessage = error.localizedDescription }
                }
            }
            if let reading = session.program.axes[axis].readings?.last {
                Text(String(format:"%@   Expected %.2f   Measured %.2f   Inferred damping %.5g",reading.label,reading.predicted,reading.speed,reading.drag))
            }
            HStack {
                Text("Minimum travel")
                TextField("Travel",value:$target,format:.number).frame(width:65)
                Text("Peak A")
                TextField("Current",value:$amps,format:.number).frame(width:65)
                Button("Compare five reductions") {
                    do {
                        let p = session.program
                        trials = try [0.5,0.75,1,1.25,1.5].map { gain in
                            try ExperienceTrial(travel:(p.axes[axis].travel ?? 1)*gain,inertia:nil,volts:nil,costUSD:nil)
                                .evaluate(p,rig,axis:axis,distance:target,current:amps,budget:nil)
                        }
                    } catch { errorMessage = error.localizedDescription }
                }
            }
            ForEach(trials.indices,id:\.self) { i in
                let t = trials[i]
                HStack {
                    Text(String(format:"%.3g / turn    %.3f A    %.2f J", t.travel,t.peakAmps ?? 0,t.suppliedJ ?? 0)).monospacedDigit()
                    Text(t.reasons == [] ? "Pass" : (t.reasons ?? []).joined(separator:", "))
                    Spacer()
                    Button("Try") {
                        var p = session.program
                        p.axes[axis].travel = t.travel
                        update(p)
                    }.disabled(t.reasons != [])
                }
            }
            Text("Advanced program · positions in mm or degrees, loads and motor values in SI").font(.headline)
            TextEditor(text:$programText).font(.system(.body,design:.monospaced)).border(.secondary.opacity(0.4))
            Text(errorMessage).foregroundStyle(.orange)
            HStack {
                Button("Close") { showEditor = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("Preview program") {
                    do {
                        let p = try JSONDecoder().decode(Experience.self,from:Data(programText.utf8))
                        update(p)
                        if errorMessage.isEmpty { selection = 0; showEditor = false }
                    } catch { errorMessage = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(20).frame(width:780,height:640)
        .onChange(of:session.program) { edit() }
    }
}
