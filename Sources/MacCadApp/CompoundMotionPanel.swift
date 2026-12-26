import SwiftUI
import AVFAudio
import MacCadCore
import MacCadSketch
import simd

struct CompoundControls {
    var angle = 0.0, steering = 0.0, pitch = 0.0, rpm = 6.0
    var playing = false
    var audible = false
    var axes: FiveAxisMachine.Position?
    var toolroom: ToolroomSession?
    mutating func index(to station: Int, divisions: Int) throws {
        guard (2...3600).contains(divisions), (0...divisions).contains(station) else {
            throw MCPFailure("Choose 2–3600 divisions and a station from zero through that count.")
        }
        axes = nil
        playing = false
        angle = 360 * Double(station) / Double(divisions)
    }

    func jogging(_ position: FiveAxisMachine.Position) -> Self {
        var next = self
        next.axes = position
        next.playing = false
        return next
    }

    // Park auxiliary motion during manual travel, retaining the program position for Play.
    var channels: SIMD3<Double> { axes == nil ? .init(angle, steering, pitch) : .zero }
}

extension SceneDocument {
    var canOpenCompound: Bool {
        guard canStartFeature, viewportSection == nil, blueprintSplit == nil, let rig = part.package.manifest.compoundMotion else { return false }
        let members = Set(part.assembledBodies.map(\.id))
        return rig.joints.allSatisfy { members.isSuperset(of: $0.bodies) }
    }

    func showCompound(_ controls: CompoundControls) {
        guard !loadingLoads, dynamicsSession == nil, experienceSession == nil, toolroomSession == nil else { return }
        guard let rig = sequenceDraft ?? part.package.manifest.compoundMotion, compoundState != nil || canOpenCompound else { return }
        var controls=controls
        if let score=rig.mechanicalScore, sequenceDraft==nil {
            let p=score.program
            controls.rpm=60/p.seconds
            if !controls.playing || !controls.audible {scorePlayer?.stop();scorePlayer=nil}
            else if scorePlayer==nil {
                do {
                    let audio=try AVAudioPlayer(data:InstrumentBuilder.audio(p,seconds:p.seconds))
                    audio.numberOfLoops = -1
                    audio.currentTime=p.wrap(controls.angle/360*p.seconds)
                    if audio.play() {scorePlayer=audio} else {controls.audible=false}
                } catch {controls.audible=false; report(error)}
            }
        }
        compoundPose = rig.frame(controls.channels, axes: controls.axes)
        compoundState = controls
        if !controls.playing {
            compoundTask?.cancel()
            compoundTask = nil
        } else if compoundTask == nil {
            compoundTask = Task { @MainActor [weak self] in
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                    guard let self, var state = self.compoundState, state.playing else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    if let player=self.scorePlayer, player.isPlaying, player.duration>0 {
                        state.angle=360*player.currentTime/player.duration
                    } else {state.angle += (now - last) * state.rpm * 6}
                    if rig.roseEngine != nil && abs(state.angle) >= 360 {
                        state.angle = state.angle < 0 ? -360 : 360
                        state.playing = false
                    }
                    if self.sequenceDraft != nil && state.angle >= 360 {
                        state.angle = 360
                        state.playing = false
                    }
                    last = now
                    self.showCompound(state)
                }
            }
        }
    }

    func closeCompound() {
        loadingLoads = false
        dynamicsSession = nil
        if let session = experienceSession { camera = session.original; experienceSession = nil }
        scorePlayer?.stop();scorePlayer=nil;compoundTask?.cancel(); compoundTask = nil; compoundPose = .init(); compoundState = nil; connectedStudy = nil; driveStudy = nil; sequenceDraft = nil; sequenceStudy = nil; sequenceBox = true }
}

struct CompoundMotionPanel: View {
    @CurrentWorkspaceStyle private var style
    @ObservedObject var document: SceneDocument
    @State private var divisions = 37
    @State private var showsTravel = false
    @State private var showsSetup = false
    @State private var showsStroke = false
    @State private var showsRotors = false
    @State private var showsGears = false
    @State private var gearWheels: [CompoundGearCheck.Wheel] = []

    private func indexRow(_ current: CompoundControls) -> some View {
        let count = min(max(divisions, 2), 3600)
        let step = Int((current.angle.truncatingRemainder(dividingBy: 360) * Double(count) / 360).rounded())
        let position = (step + count) % count
        func move(_ direction: Int) {
            var state = current
            let station = (position + direction + count) % count
            guard (try? state.index(to: station, divisions: divisions)) != nil else { return }
            document.showCompound(state)
        }
        return HStack {
            Text("Divisions")
            TextField("Count", value: $divisions, format: .number.grouping(.never)).frame(width: 55)
            Button("Previous", systemImage: "chevron.left") { move(-1) }
            Button("Next cut", systemImage: "chevron.right") { move(1) }
            Text(String(format: "Pitch %.5f°", 360 / Double(count))).monospacedDigit()
            Spacer()
        }.disabled(current.playing)
    }

    private func value(_ key: WritableKeyPath<CompoundControls, Double>) -> Binding<Double> {
        Binding(get: {
            let input = document.compoundState?[keyPath: key] ?? 0
            if document.part.package.manifest.compoundMotion?.roseEngine != nil { return input }
            return key == \.angle ? input.remainder(dividingBy: 360) : input
        }, set: { new in
            guard var state = document.compoundState else { return }
            if key == \.angle {
                state.playing = false
                state.axes = nil
                if document.part.package.manifest.compoundMotion?.roseEngine != nil { state.angle=new }
                else { state.angle += new - state.angle.remainder(dividingBy: 360) }
            } else if (key == \.pitch || key == \.steering) && document.part.package.manifest.compoundMotion?.hasAlmanac == true {
                state[keyPath: key] = new.rounded()
            } else { state[keyPath: key] = new }
            document.showCompound(state)
        })
    }

    private func control(_ name: String, _ key: WritableKeyPath<CompoundControls, Double>,
                         _ range: ClosedRange<Double>, suffix: String = "°") -> some View {
        let binding = value(key)
        return HStack(spacing: 6) {
            Text(name)
            Slider(value: binding, in: range).accessibilityLabel(name)
            Text("\(Int(binding.wrappedValue.rounded()))\(suffix)").monospacedDigit().frame(minWidth: 42, alignment: .trailing)
        }
    }

    private func machineRow(_ machine: FiveAxisMachine, _ rig: CompoundMotion, _ current: CompoundControls) -> some View {
        let position = current.axes ?? machine.programmed(current.angle)
        let tcp = machine.forward(position, rig: rig)
        return VStack(spacing: 4) {
            HStack {
                ForEach(0..<5, id: \.self) { i in
                    let letter = FiveAxisMachine.letters[i]
                    let value = Binding<Double>(get: { position.values[i] }, set: { v in
                        var p = position
                        p[keyPath: FiveAxisMachine.Position.keys[i]] = v
                        document.showCompound(current.jogging(p))
                    })
                    VStack(spacing: 0) {
                        Text(String(format:"%@ %.2f%@",letter, value.wrappedValue, i < 3 ? " mm" : "°")).monospacedDigit()
                        Slider(value:value, in:machine.lower.values[i]...machine.upper.values[i])
                            .accessibilityLabel("Jog \(letter)")
                    }
                }
            }
            HStack {
                Button("Travel",systemImage:"viewfinder") { showsTravel = true }
                    .popover(isPresented:$showsTravel) { MachineTravelPanel(document:document,rig:rig,machine:machine) }
                Text(String(format:"Tool center in work coordinates    %.3f   %.3f   %.3f mm", tcp.workPoint.x,tcp.workPoint.y,tcp.workPoint.z))
                    .monospacedDigit()
                if tcp.singular { Label("C singularity",systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
            }.font(.caption)
        }
    }

    var body: some View {
        let rose = document.part.package.manifest.compoundMotion?.roseEngine
        let isClock = document.part.package.manifest.compoundMotion?.hasAlmanac == true
        let machine = document.part.package.manifest.compoundMotion?.machine
        if let study = document.connectedStudy, document.compoundState != nil {
            ConnectedDrivePanel(document:document,study:study)
            Divider()
        } else if let study = document.driveStudy, document.compoundState != nil {
            DrivePlaygroundPanel(document:document,study:study)
            Divider()
        } else if let current = document.compoundState, let draft = document.sequenceDraft {
            MotionSequenceEditor(document:document,rig:draft,state:current)
            Divider()
        } else if let rig = document.part.package.manifest.compoundMotion, let drive = rig.toolroom,
                  let session = document.toolroomSession {
            ToolroomPanel(document: document, rig: rig, drive: drive, session: session)
            Divider()
        } else if let current = document.compoundState {
            VStack(spacing: 7) {
                HStack {
                    Button {
                        var next = current
                        next.axes = nil
                        if rose != nil && abs(next.angle) >= 360 { next.angle=0 }
                        next.playing.toggle()
                        document.showCompound(next)
                    } label: {
                        Label(current.playing ? "Pause" : "Play", systemImage: current.playing ? "pause.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent)
                    if let score=document.part.package.manifest.compoundMotion?.mechanicalScore {
                        Button(current.audible ? "Mute":"Sound", systemImage:current.audible ? "speaker.wave.2":"speaker.slash") {
                            var next=current;next.audible.toggle();document.showCompound(next)
                        }
                        Text(String(format:"%.1f bpm",score.program.bpm)).monospacedDigit()
                    } else {control("Speed", \.rpm, -30...30, suffix: " rpm")}
                    if let rig = document.part.package.manifest.compoundMotion, RotorClearance.candidates(rig).count >= 2 {
                        Button("Rotor Clearance",systemImage:"fanblades") { showsRotors = true }
                            .disabled(current.playing)
                            .popover(isPresented:$showsRotors) {
                                RotorPanel(document:document,rig:rig)
                            }
                    }
                    if let rig = document.part.package.manifest.compoundMotion,
                       rig.machine == nil, rig.flexibleMotion == nil, rig.mechanicalScore == nil {
                        Button("Stroke", systemImage:"ruler") { showsStroke = true }
                            .disabled(current.playing)
                            .popover(isPresented:$showsStroke) {
                                StrokePanel(document:document, rig:rig, controls:current)
                            }
                    }
                    if gearWheels.count > 1 {
                        Button("Check Gears", systemImage:"gearshape.2") { showsGears = true }
                            .popover(isPresented:$showsGears) {
                                GearCheckPanel(wheels:gearWheels)
                            }
                    }
                    Button("Reset") { document.showCompound(.init()) }
                        .task(id: document.part.evaluationID) {
                            gearWheels = CompoundGearCheck.wheels(in:document.part)
                        }
                    Button("Done") { document.closeCompound() }
                }
                HStack(spacing: 16) {
                    control(rose == nil ? "Drive":"Cut", \.angle, rose == nil ? -180...180 : -360...360)
                    if let rose {
                        Text(String(format:"Travel %.2f mm   ·   Removed %.2f mm³",rose.travel(current.angle),rose.pattern.removedVolume(through:current.angle)))
                            .monospacedDigit().font(.caption)
                    } else if isClock {
                        control("Days", \.steering, -180...180, suffix: " d")
                        control("Years", \.pitch, -65...45, suffix: " y")
                    } else {
                        if let rig = document.part.package.manifest.compoundMotion,
                           let parent = rig.joints.first(where: { $0.pickup != nil })?.parent,
                           rig.joints[parent].ratios == SIMD3(0,1,0), let step = rig.joints[parent].stepDegrees {
                            let divisions = Int((360 / step).rounded())
                            let slot = (divisions - Int((current.steering / step).rounded())) % divisions
                            Menu("Station \(slot + 1)") {
                                ForEach(0..<divisions, id: \.self) { i in
                                    Button("Station \(i + 1)") {
                                        var state = current
                                        state.axes = nil
                                        state.angle = 0
                                        state.steering = (-Double(i) * step).remainder(dividingBy: 360)
                                        state.playing = false
                                        document.showCompound(state)
                                    }
                                }
                            }
                        } else if let rig = document.part.package.manifest.compoundMotion,
                                  rig.joints.enumerated().contains(where: { i, joint in
                                      machine?.axes.contains(i) != true && joint.ratios.y != 0
                                  }) {
                            control("Steer", \.steering, -180...180)
                        }
                        if machine == nil { control("Pitch", \.pitch, -65...45) }
                    }
                }
                if !isClock && !current.playing {
                    HStack {
                        let stops = document.part.package.manifest.compoundMotion?.joints
                            .filter { $0.ratios == SIMD3(1,0,0) }.flatMap { $0.track?.map(\.phase) ?? [] } ?? []
                        let phases = stops + (machine?.path.map(\.phase) ?? [])
                        if !phases.isEmpty {
                            Menu("Cycle stops") {
                                ForEach(Set(phases).sorted(), id: \.self) { phase in
                                    Button("\(phase.formatted())°") {
                                        var state = current
                                        state.axes = nil
                                        state.angle = phase
                                        document.showCompound(state)
                                    }
                                }
                            }.fixedSize()
                        }
                        if let rig = document.part.package.manifest.compoundMotion, let machine {
                            machineRow(machine, rig, current)
                        } else { indexRow(current) }
                    }
                }
                if isClock {
                    let a = CompoundMotion.Almanac(current.channels)
                    Text(String(format: "%04d-%02d-%02d UTC   ·   Moon age %.1f d   ·   Equation of time %+.1f min",
                                a.year, a.month, a.day, a.moonAgeDays, a.equationMinutes)).monospacedDigit()
                }
            }.font(.callout).padding(.horizontal, 14).padding(.vertical, 8).background(style.ledger).tint(style.controlTint)
            Divider()
        } else if document.canOpenCompound && document.part.package.manifest.compoundMotion?.toolroom != nil {
            HStack(spacing: 14) {
                Button("Machine Controls", systemImage: "dial.medium.fill") { document.showMachineControls() }
                    .buttonStyle(.borderedProminent)
                if document.part.package.manifest.compoundMotion?.turning != nil {
                    Button("Preview Turning", systemImage: "play.fill") {
                        document.updateToolroom { state, _ in state.position = 0; state.playing = true }
                    }
                }
                if let rig = document.part.package.manifest.compoundMotion, let drive = rig.toolroom {
                    Button("Setup…", systemImage: "slider.horizontal.3") { showsSetup = true }
                        .popover(isPresented:$showsSetup) {
                            ToolroomSetup(document:document, original:rig,
                                          revision:document.part.package.manifest.revision,
                                          drive:drive, profile:rig.turning)
                                .id(document.part.evaluationID)
                        }
                }
                Text("Select a feed or turn a handwheel on the machine.")
                    .lineLimit(1).foregroundStyle(style.secondary)
                Spacer()
            }.font(.callout).padding(.horizontal, 14).padding(.vertical, 6).background(style.ledger).tint(style.controlTint)
            Divider()
        } else if document.canOpenCompound, let plan = document.part.package.manifest.compoundMotion?.dynamics {
            HStack(spacing:12) {
                Button("Machine Loads…", systemImage:"chart.xyaxis.line") { document.openDynamics() }
                    .buttonStyle(.borderedProminent)
                Text(String(format:"%d joints  ·  %.2g s",plan.axes.count,plan.seconds))
                Text("Inspect drive demand and support through the move.").lineLimit(1).foregroundStyle(style.secondary)
                Spacer()
            }.font(.callout).padding(.horizontal,14).padding(.vertical,6).background(style.ledger).tint(style.controlTint)
            Divider()
        } else if document.canOpenCompound, let program = document.part.package.manifest.compoundMotion?.experience {
            HStack(spacing:12) {
                Button("Experience…",systemImage:"waveform.path.ecg") { document.openExperience() }
                    .buttonStyle(.borderedProminent)
                Text(String(format:"%d axes  ·  %.2g s",program.axes.count,program.seconds)).monospacedDigit()
                Text(program.cameraJoint == nil ? "Run the motion and inspect contact." : "Ride along with Lens or watch from the bench.")
                    .foregroundStyle(style.secondary).lineLimit(1)
                Spacer()
            }.font(.callout).padding(.horizontal,14).padding(.vertical,6).background(style.ledger).tint(style.controlTint)
            Divider()
        } else if document.canOpenCompound {
            HStack {
                Button { document.showCompound(.init(playing: true)) } label: {
                    Label("Run Compound Motion", systemImage: "play.circle.fill")
                }.buttonStyle(.borderedProminent)
                if rose != nil {
                    Button("Rose Engine…",systemImage:"dial.medium") { document.roseEngineOpen = true }
                } else if machine == nil && !isClock {
                    Button("Sequence",systemImage:"timeline.selection") { document.openMotionSequence() }
                        .help("Time the joints, trace a point and inspect sampled swept bounds.")
                }
                if machine != nil {
                    Button("Jog Axes", systemImage: "slider.horizontal.3") { document.showCompound(.init()) }
                        .help("Open the axis controls with playback stopped.")
                }
                ViewThatFits(in: .horizontal) {
                    Text(machine != nil ? "Move X, Y, Z, A and C or check machine travel."
                         : isClock ? "Play the movement or advance the calendar."
                         : "Pause to adjust the motion controls.").fixedSize()
                    EmptyView()
                }.font(.callout).foregroundStyle(style.secondary)
                Spacer()
            }.padding(.horizontal, 14).padding(.vertical, 6).background(style.ledger).tint(style.controlTint)
            Divider()
        }
    }
}

struct MachineMap: View {
    let map: FiveAxisMachine.Envelope
    private let ink = Color(red:0.035,green:0.088,blue:0.14)
    private let ice = Color(red:0.39,green:0.91,blue:0.84)
    private let gold = Color(red:1,green:0.78,blue:0.42)

    @MainActor func png() throws -> Data {
        try renderPNG(width:1200,height:660,error:"Couldn’t render the five-axis travel map.")
    }

    var body: some View {
        Canvas { c, size in
            c.scaleBy(x:size.width/800,y:size.height/440)
            func text(_ str: String, _ x: Double, _ y: Double, _ pt: Double, _ color: Color) {
                c.draw(Text(verbatim:str).font(.system(size:pt,weight:.semibold,design:.rounded).monospacedDigit())
                    .foregroundColor(color),at:CGPoint(x:x,y:y),anchor:.leading)
            }
            let span = map.maximum-map.minimum
            let n = map.resolution
            c.fill(Path(CGRect(x:0,y:0,width:800,height:440)),with:.color(ink))
            text("FIVE-AXIS TRAVEL",24,30,16,ice)
            text(String(format:"X  %.1f     Y  %.1f     Z  %.1f mm",span.x,span.y,span.z),298,30,16,.white)
            for axis in [1,2] {
                let left = axis == 1 ? 24.0 : 414.0
                let scale = min(360/span.x,254/max(span.y,span.z))
                let w = span.x*scale, h = span[axis]*scale
                let x = left + (360-w)/2, y = 214-h/2
                text(axis == 1 ? "TOP    X / Y" : "FRONT    X / Z",left,70,13,.white)
                let data = map.projection(vertical:axis)
                for k in data.indices where data[k] > 0 {
                    let rect = CGRect(x:x+Double(k%n)*w/Double(n),y:y+Double(n-1-k/n)*h/Double(n),
                                      width:w/Double(n)+0.2,height:h/Double(n)+0.2)
                    let value = Double(data[k])/Double(n)
                    let color = value < 0.6 ? ice.opacity(0.33+value) : gold
                    c.fill(Path(rect),with:.color(color))
                }
                for i in 0...8 {
                    c.fill(Path(CGRect(x:x+Double(i)*w/8,y:y,width:0.8,height:h)),with:.color(.white.opacity(0.23)))
                    c.fill(Path(CGRect(x:x,y:y+Double(i)*h/8,width:w,height:0.8)),with:.color(.white.opacity(0.23)))
                }
            }
            text("SWEPT VOLUME UPPER BOUND",24,375,13,ice)
            text(String(format:"%.3f L",map.upperVolumeMM3/1e6),24,407,23,.white)
            text("Gold marks at least 60% depth coverage",360,375,14,gold)
            text("64³ cells  ·  Auxiliary drives parked",360,405,14,.white)
        }.aspectRatio(800.0/440,contentMode:.fit)
    }
}

private struct MachineTravelPanel: View {
    @ObservedObject var document: SceneDocument
    let rig: CompoundMotion
    let machine: FiveAxisMachine
    @State private var map: FiveAxisMachine.Envelope?
    @State private var result: String?
    @State private var checking = false

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            if let map { MachineMap(map:map).clipShape(RoundedRectangle(cornerRadius:10)) }
            else if result == nil { ProgressView("Mapping programmed travel…") }
            Text("Bounds include every moving body along the saved axis path. Touching counts as blocked.").font(.callout)
            if let result { Text(result).font(.callout).textSelection(.enabled) }
            HStack {
                Button(checking ? "Cancel" : "Check Clearance") { checking.toggle() }.disabled(map == nil)
                if checking { ProgressView().controlSize(.small) }
            }
        }.padding().frame(width:600)
        .task(id:checking) {
            let test = checking
            if !test && map != nil { return }
            do {
                let report = try await machine.sweep(machine.path.map(\.position),rig:rig,bodies:document.part.assembledBodies,
                    moving:nil,against:nil,gap:0,geometry:document.geometry,envelopeOnly:!test)
                try Task.checkCancellation()
                if let envelope = report.envelope { map = envelope }
                else {
                    let names = document.bodyDisplayNames
                    let pair = (report.pair ?? []).map { names.label(for:$0) }.joined(separator:" / ")
                    result = report.status == "clear" ? "Clear across \(report.segments) moves." :
                        "\(report.status.capitalized) on move \(report.segments) · \(pair)"
                }
            } catch {
                if Task.isCancelled { return }
                result = error.localizedDescription
            }
            checking = false
        }
    }
}

struct GearCheckPanel: View {
    let wheels: [CompoundGearCheck.Wheel]
    @State private var first: CADID?
    @State private var second: CADID?

    private func picker(_ name: String, selection: Binding<CADID?>) -> some View {
        Picker(name, selection:selection) {
            Text("Automatic").tag(nil as CADID?)
            ForEach(wheels) { wheel in Text(wheel.name).tag(Optional(wheel.id)) }
        }
    }

    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            Label("Check Gears", systemImage:"gearshape.2").font(.headline)
            picker("Driver",selection:$first)
            picker("Driven",selection:$second)
            if (first == nil) != (second == nil) {
                Text("Choose both gears to check a specific pair, including separated wheels.")
            } else {
                let ids = [first,second].compactMap { $0 }
                switch Result(catching: { try CompoundGearCheck(wheels,pair:ids.isEmpty ? nil : ids) }) {
                case .failure(let error):
                    Text(error.localizedDescription).foregroundStyle(.orange)
                case .success(let report):
                    Text(report.scope).font(.caption).foregroundStyle(.secondary)
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:8) {
                            if report.pairs.isEmpty { Text("No nearby pairs. Choose a driver and driven gear above.") }
                            ForEach(report.pairs.indices, id: \.self) { i in
                                let pair = report.pairs[i]
                                Divider()
                                Label("\(pair.driver) → \(pair.driven)",systemImage:pair.issues.isEmpty ? "checkmark.circle" : "exclamationmark.triangle")
                                    .foregroundStyle(pair.issues.isEmpty ? Color.green : .orange)
                                Text(String(format:"%d × %d teeth    %.6g / %.6g mm centers    %.5g mm overlap",
                                            pair.driverTeeth,pair.drivenTeeth,pair.centerMM,pair.nominalCenterMM,pair.faceOverlapMM))
                                    .monospacedDigit()
                                if let target = pair.expectedRatio, let phase = pair.phaseErrorDegrees {
                                    let actual = pair.actualRatio.map { String(format:"%+.4g×",$0) } ?? "—"
                                    Text(String(format:"Drive %@    Target %+.4g×    Phase offset %.5g°",actual,target,abs(phase) < 1e-5 ? 0 : phase))
                                        .monospacedDigit().foregroundStyle(.secondary)
                                }
                                ForEach(pair.issues,id:\.self) { Text($0) }
                            }
                            if !report.unpaired.isEmpty { Text("Unpaired · "+report.unpaired.joined(separator:", ")) }
                            if !report.skipped.isEmpty {
                                Text("Outside this check").bold()
                                ForEach(report.skipped.indices,id:\.self) { Text(report.skipped[$0]) }
                            }
                        }.font(.callout).textSelection(.enabled)
                    }.frame(height:284)
                    Text(report.limitation).foregroundStyle(.secondary).font(.caption)
                }
            }
        }.frame(width:406,alignment:.leading).padding()
    }
}

private struct StrokePanel: View {
    private struct Input: Equatable {
        var a = CompoundMotion.Mount(pointMM:.zero)
        var b = CompoundMotion.Mount(pointMM:.zero)
        var low = "", high = ""
        var steps = 72
    }
    let document: SceneDocument
    let rig: CompoundMotion
    let controls: CompoundControls
    @State private var input = Input()
    @State private var report: CompoundMotion.TravelStudy?
    @State private var problem: String?

    private func mount(_ name: String, _ point: Binding<CompoundMotion.Mount>) -> some View {
        HStack {
            Picker(name, selection:point.joint) {
                Text("Fixed frame").tag(Int?.none)
                ForEach(rig.joints.indices, id:\.self) { i in
                    if !rig.joints[i].bodies.isEmpty {
                        Text(rig.joints[i].name).tag(Optional(i))
                    }
                }
            }.frame(width:184)
            ForEach(0..<3, id:\.self) { i in
                let axis = ["X","Y","Z"][i]
                TextField(axis, value:Binding(get:{ point.wrappedValue.pointMM[i] },
                                              set:{ point.wrappedValue.pointMM[i] = $0 }),
                          format:.number.grouping(.never).precision(.fractionLength(0...5)))
                    .frame(width:74).accessibilityLabel("\(name) \(axis) in mm")
            }
        }
    }

    private func show(_ point: CompoundMotion.TravelStudy.Reading) {
        var next = controls
        next.playing = false
        next.axes = nil
        next.angle = point.angleDegrees
        document.showCompound(next)
    }

    private func inspect() {
        func limit(_ text: String) throws -> Double? {
            if text.trimmingCharacters(in:.whitespaces).isEmpty { return nil }
            guard let value = try? Double(text, format:.number.grouping(.never), lenient:false) else {
                throw ModelInputError("Enter lengths in millimeters or leave limits blank.")
            }
            return value
        }
        do {
            report = try rig.travel(from:input.a, to:input.b, steps:input.steps,
                                    minMM:limit(input.low), maxMM:limit(input.high),
                                    steering:controls.steering, pitch:controls.pitch)
            problem = nil
        } catch { report = nil; problem = error.localizedDescription }
    }

    var body: some View {
        VStack(alignment:.leading, spacing:10) {
            Label("Measure stroke",systemImage:"ruler").font(.headline)
            Text("Choose two frames and enter assembled X, Y, Z coordinates in mm.").font(.callout)
            mount("A", $input.a)
            mount("B", $input.b)
            HStack {
                TextField("Min mm",text:$input.low)
                TextField("Max mm",text:$input.high)
                Stepper("\(input.steps) steps", value:$input.steps,in:4...360).fixedSize()
                Button("Measure", action:inspect).buttonStyle(.borderedProminent)
            }
            if let problem { Text(problem).foregroundStyle(.orange) }
            if let r = report {
                Divider()
                Text(String(format:"Stroke %.3f mm",r.strokeMM)).font(.title3.bold())
                GeometryReader { bounds in
                    Path { path in
                        for (index, sample) in r.samples.enumerated() {
                            let position = (sample.distanceMM-r.shortest.distanceMM) / max(1e-9,r.strokeMM)
                            let p = CGPoint(x:sample.angleDegrees/360*bounds.size.width,
                                            y:(1-position)*bounds.size.height)
                            if index == 0 { path.move(to:p) } else { path.addLine(to:p) }
                        }
                    }.stroke(.tint,lineWidth:2)
                }.frame(height:60).padding(6).background(.quaternary,in:RoundedRectangle(cornerRadius:6))
                HStack {
                    Button(String(format:"Shortest  %.2f mm · %.1f°",r.shortest.distanceMM,r.shortest.angleDegrees)) { show(r.shortest) }
                    Button(String(format:"Longest  %.2f mm · %.1f°",r.longest.distanceMM,r.longest.angleDegrees)) { show(r.longest) }
                }
                if let violation = r.firstOutside {
                    Button("Show first of \(r.outsideCount) outside limits") { show(violation) }
                        .foregroundStyle(.orange)
                } else if !input.low.isEmpty || !input.high.isEmpty {
                    Label("All samples within limits",systemImage:"checkmark.circle")
                }
            }
            Text("One drive turn at current steering and pitch. Check between samples for missed peaks.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .monospacedDigit().frame(width:448,alignment:.leading).padding()
        .onChange(of:input) { report = nil; problem = nil }
        .onAppear {
            if let i = rig.joints.firstIndex(where:{ $0.linear && !$0.bodies.isEmpty }) ??
                       rig.joints.firstIndex(where:{ !$0.bodies.isEmpty }) {
                let j = rig.joints[i]
                input.b = .init(joint:i, pointMM:j.pivot)
                input.a.pointMM = j.pivot + 100 * simd_normalize(j.axis)
            }
        }
    }
}
