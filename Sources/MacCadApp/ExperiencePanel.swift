import SwiftUI
import simd
import MacCadCore
import MacCadSketch
import UniformTypeIdentifiers

struct ExperienceSession {
    let evaluationID: UUID
    let program: Experience
    let programIdentity = UUID()
    let controlled: Experience.Run
    var baseline: Experience.Run?
    var uncontrolled = false
    var run: Experience.Run { uncontrolled ? baseline ?? controlled : controlled }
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
        var session: ExperienceSession
        if let prior, prior.evaluationID == part.evaluationID, prior.program == p {
            session = prior
            session.fraction = fraction
            session.playing = false
            session.mounted = mounted
        } else {
            let run = try p.simulate(in:rig,samples:max(121,Int(p.seconds * 60)+1))
            session = .init(evaluationID:part.evaluationID,program:p,controlled:run,original:prior?.original ?? camera,
                            fraction:fraction,playing:false,mounted:mounted)
        }
        if prior?.mounted == true && !mounted { camera = session.original }
        compoundTask?.cancel(); compoundTask = nil
        if prior == nil { compoundState = CompoundControls() }
        displayExperience(session, in:rig)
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

    // Keep a comparison at the exact sample count of the draft. Switching
    // changes only what is displayed, never what Save writes to the model.
    func compareExperience(_ off: Bool) throws {
        guard var s = experienceSession, let rig = part.package.manifest.compoundMotion,
              s.program.axes.contains(where: { $0.control != nil }) else {
            throw MCPFailure("Open an Experience with feedback control to compare it.")
        }
        if off && s.baseline == nil {
            s.baseline = try s.program.uncontrolled().simulate(in:rig,samples:s.controlled.frames.count)
        }
        s.uncontrolled = off
        displayExperience(s,in:rig)
    }

    private func editExperience(axis: Int, _ change: (inout Experience, Int, Double) throws -> Void) throws {
        guard let session = experienceSession, session.program.axes.indices.contains(axis),
              session.program.axes[axis].motor != nil else { throw MCPFailure("Select an active motor axis.") }
        guard !session.uncontrolled, session.program.axes[axis].locked != true else {
            throw MCPFailure("Return to the controlled run and unlock the axis first.")
        }
        var p = session.program
        let frame = session.run.at(session.fraction)
        let state = frame.states[axis]
        guard !state.tripped || session.fraction >= 1 else { throw MCPFailure("Rewind to reset the cutoff.") }
        let t = session.fraction >= 1 ? 0 : frame.time
        try change(&p,state.joint,t)
        try presentExperience(p, fraction:t/p.seconds, play:true, mounted:session.mounted)
    }

    func commandExperience(axis: Int, volts: Double) throws {
        try editExperience(axis:axis) { p,joint,time in
            guard p.axes[axis].control == nil else { throw MCPFailure("Set a controller target instead of voltage.") }
            var keys = (p.cues ?? []).filter { $0.joint != joint || $0.time < time }
            keys.append(.init(time:time,joint:joint,volts:volts))
            p.cues = keys.sorted { $0.time < $1.time }
        }
    }

    func targetExperience(axis: Int, target: Double) throws {
        try editExperience(axis:axis) { p,_,time in
            guard var control = p.axes[axis].control else { throw MCPFailure("Enable position or speed control first.") }
            var targets = (control.targets ?? []).filter { $0.time < time }
            if time == 0 { control.target = target }
            else { targets.append(.init(time:time,target:target)) }
            control.targets = targets.isEmpty ? nil : targets
            p.axes[axis].control = control
        }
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
    @State private var enteringTarget = false
    @State private var liveTarget = 0.0
    @State private var page = SetupPage.drive
    @State private var expanded = true
    @CurrentWorkspaceStyle private var style
    private enum SetupPage: String,CaseIterable {
        case drive = "Drive", control = "Control", loads = "Loads", tune = "Tune"
        case measurements = "Measurements", program = "Program"
    }
    private var activeAxis: Experience.Axis { session.program.axes[axis] }
    private var hasController: Bool { session.program.axes.contains { $0.control != nil } }
    private var linear: Bool { rig.joints[state.joint].linear }
    private var unit: String { linear ? "mm" : "°" }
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
        page = activeAxis.control != nil ? .control : .drive
        refreshEditor()
        showEditor = true
    }
    private func refreshEditor() {
        document.pauseExperience()
        let a = session.program.axes[axis]
        payload = a.inertia
        voltage = a.volts ?? 0
        travel = a.travel ?? 1
        speed = a.speed ?? 0
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
        programText = String(decoding:(try? encoder.encode(session.program)) ?? Data(),as:UTF8.self)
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

    // The actuator's own rotation leaves its axis fixed, so any of its
    // posed bodies also gives us the orientation of the parent frame.
    private var projectedAxis: SIMD3<Float>? {
        let joint = rig.joints[state.joint]
        guard state.feedback != nil, let id = joint.bodies.first, let pose = document.compoundPose[id] else { return nil }
        let q = simd_quatd(angle:pose.angle,axis:pose.axis)
        let direction = SIMD3<Float>(q.act(simd_normalize(joint.axis)))
        let xy = document.camera.projectedOffset(direction)
        return SIMD3(xy.x,-xy.y,simd_dot(direction,document.camera.eyeDirection))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:8) {
            ViewThatFits(in:.horizontal) {
                transport(compact:false)
                transport(compact:true)
            }
            if expanded {
                HStack(spacing:14) {
                    ExperienceInstruments(session:session,axis:axis,linear:linear,projectedAxis:projectedAxis,scrub:scrub)
                    Divider()
                    controls.frame(width:184)
                }.frame(height:70)
            }
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(style.invalid).lineLimit(2) }
        }
        .font(.callout).controlSize(.small).tint(style.controlTint)
        .padding(.horizontal,14).padding(.vertical,8).background(style.ledger)
        .sheet(isPresented:$showEditor) { editor }
        .task(id:session.programIdentity) {
            guard hasController, session.baseline == nil else { return }
            let p = session.program, rig = rig, count = session.controlled.frames.count
            do {
                let comparison = try await MacCadMCP.runDetached {
                    try p.uncontrolled().simulate(in:rig,samples:count)
                }
                guard !Task.isCancelled, let current = document.experienceSession,
                      current.evaluationID == session.evaluationID, current.program == p,
                      current.baseline == nil else { return }
                document.experienceSession?.baseline = comparison
            } catch {
                if !Task.isCancelled { errorMessage = "Comparison unavailable. " + error.localizedDescription }
            }
        }
        .onChange(of:session.program) {
            if selection != axis { selection = axis }
            trials = []
            if showEditor { refreshEditor() }
        }
    }

    private func scrub(_ fraction: Double) {
        document.pauseExperience()
        document.scrubExperience(fraction)
    }

    private func transport(compact: Bool) -> some View {
        HStack(spacing:8) {
            Button { expanded.toggle() } label: {
                Label("Experience",systemImage:"waveform.path.ecg").font(.headline)
                Image(systemName:expanded ? "chevron.down" : "chevron.right").font(.caption)
            }.buttonStyle(.plain).help(expanded ? "Hide instruments" : "Show instruments")
            Picker("Axis",selection:Binding(get:{axis},set:{selection = $0})) {
                ForEach(session.program.axes.indices,id:\.self) { i in
                    Text(rig.joints[session.program.axes[i].joint].name).tag(i)
                }
            }.labelsHidden().frame(width:compact ? 112 : 158).onChange(of:selection) {
                trials = []
                target = 0; amps = 2; measured = 0; label = "Bench 1"
                enteringTarget = false
                if showEditor { refreshEditor() }
            }
            Button(session.playing ? "Pause" : "Run",systemImage:session.playing ? "pause.fill" : "play.fill") {
                if session.playing { document.pauseExperience() } else { document.playExperience() }
            }.buttonStyle(.borderedProminent)
            Button("Rewind",systemImage:"backward.end.fill") { scrub(0) }.labelStyle(.iconOnly)
            Slider(value:Binding(get:{session.fraction},set:{scrub($0)})).frame(minWidth:compact ? 65 : 154)
                .accessibilityLabel("Playback time").accessibilityValue(String(format:"%.2f seconds",frame.time))
            Text(String(format:"%.2f s",frame.time)).monospacedDigit().frame(minWidth:48,alignment:.trailing)
            if session.program.cameraJoint != nil {
                Button(session.mounted ? "Bench" : "Lens") {
                    do { try document.presentExperience(session.program,fraction:session.fraction,play:session.playing,mounted:!session.mounted) }
                    catch { errorMessage = error.localizedDescription }
                }.help("Switch between the bench and the mounted camera.")
            }
            Button("Setup",action:edit)
            Button("Save") {
                let revision = document.part.package.manifest.revision
                document.closeCompound()
                Task { @MainActor in
                    do { try await document.saveExperience(session.program,at:revision) }
                    catch { document.report(error) }
                }
            }.disabled(session.program == rig.experience || session.uncontrolled)
            Button("Done") { document.closeCompound() }.help("Discard the preview and restore the original view.")
        }.lineLimit(1)
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:6) {
            if hasController {
                Picker("Control",selection:Binding(get:{session.uncontrolled},set:{ off in
                    do { try document.compareExperience(off); errorMessage = "" }
                    catch { errorMessage = error.localizedDescription }
                })) {
                    Text("On").tag(false)
                    Text("Off").tag(true)
                }.pickerStyle(.segmented).disabled(session.baseline == nil)
                    .help("Compare all controllers at this instant. Off locks moving-base drives and removes power from other controlled motors.")
            }
            if let control = activeAxis.control {
                HStack {
                    Button("Target…") {
                        document.pauseExperience()
                        liveTarget = state.feedback?.target ?? control.target
                        enteringTarget = true
                    }.disabled(session.uncontrolled || activeAxis.locked == true || (state.tripped && session.fraction < 1))
                    .popover(isPresented:$enteringTarget) { targetEntry(control) }
                    Text(String(format:"%.4g",state.feedback?.target ?? control.target) + " " + unit + (control.mode == "velocity" ? "/s" : ""))
                        .lineLimit(1).monospacedDigit()
                    Spacer()
                    Button("Tune") { edit(); page = .tune }
                }
            } else if let v = activeAxis.volts {
                ControlGroup {
                    Button("Reverse") { command(-abs(v)) }
                    Button("Brake") { command(0) }
                    Button("Forward") { command(abs(v)) }
                }.disabled(session.uncontrolled || activeAxis.locked == true || (state.tripped && session.fraction < 1))
            }
            if !hasController {
                if let event = session.run.events.last(where:{ $0.time <= frame.time }) {
                    Label(String(format:"%@ · %.3f s",event.reason,event.time),systemImage:"bolt.fill")
                        .foregroundStyle(style.count).help(rig.joints[event.joint].name)
                }
                if let slack = frame.cableSlackMM {
                    Text(String(format:"Cable %+.1f mm",slack)).foregroundStyle(slack < 0 ? style.invalid : style.secondary)
                } else if activeAxis.motor == nil {
                    Text(String(format:"%.3f s",frame.time)).monospacedDigit()
                    Text("Scrub to inspect motion").font(.caption).foregroundStyle(style.secondary)
                }
            }
        }.lineLimit(1)
    }

    private func targetEntry(_ control: Experience.Controller) -> some View {
        VStack(alignment:.leading,spacing:10) {
            Text(control.mode == "velocity" ? "Set speed" : "Set position").font(.headline)
            Text("Replace later targets and resume from here. At the end of a run this starts a new sequence.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                TextField("Target",value:$liveTarget,format:.number.grouping(.never).precision(.fractionLength(0...7)))
                Text(unit + (control.mode == "velocity" ? "/s" : ""))
                Button("Apply") {
                    do {
                        try document.targetExperience(axis:axis,target:liveTarget)
                        errorMessage = ""
                    } catch { errorMessage = error.localizedDescription }
                    enteringTarget = false
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(14).frame(width:260)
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
                TextField("Volts",value:$voltage,format:.number).frame(width:54).disabled(a.control != nil)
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
                    if a.control == nil { p.axes[axis].volts = voltage }
                    p.axes[axis].travel = travel
                } else { p.axes[axis].speed = speed }
                update(p)
            }
        }
    }

    private var driveEditor: some View {
        VStack(alignment:.leading,spacing:12) {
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
            .disabled(activeAxis.control != nil || activeAxis.locked == true)
            if let reading = activeAxis.readings?.last {
                Text(String(format:"%@   Expected %.2f   Measured %.2f   Inferred damping %.5g",reading.label,reading.predicted,reading.speed,reading.drag))
            }
            if activeAxis.control == nil && activeAxis.motor != nil && activeAxis.locked != true {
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
            }
            if activeAxis.control != nil {
                Text("Feedback sets the drive voltage. To use a constant voltage, ELab or a steady reading, disable feedback first. Compare controlled drives under Tune.")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
        }
    }

    private var editor: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Text("Experience").font(.title2.bold())
                Text(rig.joints[activeAxis.joint].name).font(.title2).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Close") { showEditor = false }.keyboardShortcut(.cancelAction)
            }
            Picker("Setup page",selection:$page) {
                ForEach(SetupPage.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).onChange(of:page) { errorMessage = "" }
            VStack(alignment:.leading,spacing:10) {
                switch page {
                case .program:
                    Text("Advanced program · positions in mm or degrees, loads and motor values in SI").font(.headline)
                    TextEditor(text:$programText).font(.system(.body,design:.monospaced)).border(.secondary.opacity(0.4))
                    HStack {
                        Spacer()
                        Button("Preview program") {
                            do {
                                let p = try JSONDecoder().decode(Experience.self,from:Data(programText.utf8))
                                update(p)
                                if errorMessage.isEmpty { selection = 0; showEditor = false }
                            } catch { errorMessage = error.localizedDescription }
                        }.keyboardShortcut(.defaultAction)
                    }
                case .drive:
                    ScrollView { driveEditor.padding(4) }
                case .control, .loads:
                    ExperienceAxisEditor(program:session.program, rig:rig, axis:axis, loads:page == .loads) {
                        update($0)
                    }.id(session.programIdentity.uuidString + page.rawValue + String(axis))
                case .tune,.measurements:
                    ExperienceLab(program:session.program,rig:rig,axis:axis,measurements:page == .measurements) {
                        update($0)
                    }.id(session.programIdentity.uuidString + page.rawValue + String(axis))
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            if !errorMessage.isEmpty { Text(errorMessage).foregroundStyle(style.invalid) }
            Text("Changes stay in the preview until you close this sheet and choose Save. Done discards the preview.")
                .foregroundStyle(.secondary).font(.callout)
        }
        .padding(18).frame(width:752,height:520)
    }
}

private struct ExperienceAxisEditor: View {
    let program: Experience
    let rig: CompoundMotion
    let axis: Int
    let loads: Bool
    let apply: (Experience) -> Void
    @State private var enabled: Bool
    @State private var controller: Experience.Controller
    @State private var gravity: Double
    @State private var proximity: Double?
    @State private var cutoff: Double?
    @State private var locked: Bool
    @State private var disturbance: Experience.Disturbance

    init(program: Experience,rig: CompoundMotion,axis: Int,loads: Bool,apply: @escaping (Experience) -> Void) {
        self.program = program; self.rig = rig; self.axis = axis; self.loads = loads; self.apply = apply
        let a = program.axes[axis]
        _enabled = .init(initialValue:loads ? a.disturbance != nil : a.control != nil)
        _controller = .init(initialValue:a.control ?? .init(limitV:max(1,abs(a.volts ?? 12))))
        _gravity = .init(initialValue:program.gravity ?? 0)
        _proximity = .init(initialValue:a.proximity)
        _cutoff = .init(initialValue:a.sensor)
        _locked = .init(initialValue:a.locked ?? false)
        _disturbance = .init(initialValue:a.disturbance ?? .init())
    }

    private var active: Experience.Axis { program.axes[axis] }
    private var linear: Bool { rig.joints[active.joint].linear }
    private var unit: String { linear ? "mm" : "°" }

    private func field(_ title: String,_ value: Binding<Double>) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.callout).foregroundStyle(.secondary)
            TextField(title,value:value,format:.number.grouping(.never).precision(.fractionLength(0...9)))
                .labelsHidden().monospacedDigit()
        }
    }
    private func field(_ title: String,_ value: Binding<Double?>,_ fallback: Double = 0) -> some View {
        field(title,Binding(get:{value.wrappedValue ?? fallback},set:{value.wrappedValue = $0}))
    }

    private var controlFields: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Toggle("Feedback control",isOn:$enabled).disabled(active.motor == nil)
                Toggle("Lock at start",isOn:$locked)
                Spacer()
                Picker("Track",selection:$controller.mode) {
                    Text("Position").tag("position")
                    Text("Velocity").tag("velocity")
                }.pickerStyle(.segmented).frame(width:230).disabled(!enabled)
            }
            if enabled {
                HStack {
                    field("Initial target · " + unit + (controller.mode == "velocity" ? "/s" : ""),$controller.target)
                    field("Voltage limit · V",$controller.limitV)
                    field("Proportional · Kp",$controller.kp)
                    field("Integral · Ki",$controller.ki)
                    field("Derivative · Kd",$controller.kd)
                }
                Text("Feedback includes base motion. Use Target during playback to add a step. Edit the full sequence in Program.")
                    .foregroundStyle(.secondary)
                if let targets = controller.targets, !targets.isEmpty {
                    Button("Clear \(targets.count) scheduled targets") { controller.targets = nil }
                }
                if program.cues?.contains(where:{ $0.joint == active.joint }) == true {
                    Text("Enabling feedback replaces this axis’s voltage cues.").foregroundStyle(.orange)
                }
            } else if active.motor == nil { Text("Add a motor in Program before enabling feedback.").foregroundStyle(.secondary) }
            Divider()
            Text("Virtual sensors").font(.headline)
            HStack(spacing:12) {
                Toggle("Sense stops",isOn:Binding(get:{proximity != nil},set:{proximity = $0 ? 1 : nil}))
                field("Near either stop · " + unit,$proximity).disabled(proximity == nil)
                Toggle("Cut power",isOn:Binding(get:{cutoff != nil},set:{cutoff = $0 ? active.upper : nil}))
                    .disabled(active.motor == nil)
                field("Encoder cutoff · " + unit,$cutoff).disabled(cutoff == nil)
            }
            Text("Sense stops adds proximity, limit, acceleration and load readings to an open-loop axis. Encoder and cutoff use travel relative to the bearing.")
                .foregroundStyle(.secondary)
        }
    }

    private var loadFields: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Toggle("Move the base or apply a load",isOn:$enabled)
                Spacer()
                field("All slides · gravity Z (m/s²)",$gravity).frame(width:190)
            }
            VStack(alignment:.leading,spacing:10) {
                HStack {
                    field("Amplitude · " + unit,$disturbance.amplitude)
                    field("Frequency · Hz",$disturbance.frequencyHz,1)
                    field("Phase · °",$disturbance.phaseDegrees)
                }
                Picker("Moving base",selection:$disturbance.baseJoint) {
                    Text("At this joint").tag(Int?.none)
                    ForEach(0..<active.joint,id:\.self) { index in
                        Text(rig.joints[index].name).tag(Optional(index))
                    }
                }
                Text("Use a free parent with the same axis direction. The base moves throughout the run.").foregroundStyle(.secondary)
                Divider()
                HStack {
                    field(linear ? "Force · N" : "Torque · N·m",$disturbance.force)
                    field(linear ? "Added mass · kg" : "Added inertia · kg·m²",$disturbance.payload)
                    field("From · s",$disturbance.startTime)
                    field("Until · s",$disturbance.endTime,program.seconds)
                }
                Text("The signed load and added payload act only during this interval.").foregroundStyle(.secondary)
            }.disabled(!enabled)
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:16) {
            ScrollView {
                Group {
                    if loads { loadFields } else { controlFields }
                }.padding(4).frame(maxWidth:.infinity,alignment:.leading)
            }
            HStack {
                Spacer()
                Button("Apply to preview") {
                    var p = program
                    if loads {
                        p.axes[axis].disturbance = enabled ? disturbance : nil
                        p.gravity = gravity
                    } else {
                        p.axes[axis].control = enabled ? controller : nil
                        p.axes[axis].locked = locked ? true : nil
                        p.axes[axis].sensor = cutoff
                        p.axes[axis].proximity = proximity
                        if enabled { p.cues?.removeAll { $0.joint == active.joint } }
                    }
                    apply(p)
                }.buttonStyle(.borderedProminent)
            }
        }
    }
}
