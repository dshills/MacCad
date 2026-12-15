import SwiftUI
import MacCadCore
import MacCadSketch
import simd

struct SimulationTrace: Encodable {
    struct Sample: Encodable {
        let fraction, seconds, position, shaftRPM, torqueNm, forceN: Double
        var velocity: Double = 0
        let gapMM: Double?
        let phase: String
    }
    let unit, forceSource: String
    let samples: [Sample]
    let duration: Double
    let findings: [MotorDrive.Finding]

    init(motion: MotorDrive.Resolved, step: MotorDrive.Resolved.Step, count: Int = 121) {
        let clock = motion.drive.clock
        let linear = step.stage.kind.linear
        duration = clock.duration
        unit = linear ? "mm" : "°"
        findings = motion.findings
        forceSource = step.stage.slider != nil ? "Spring" : "Crank tangent"
        let crank = motion.steps.compactMap(\.indexer).first
        let radius = crank?.throwMM ?? (motion.steps.first?.pitch ?? 0) / 2
        let load = motion.drive.load
        var rows = [Sample]()
        for i in 0..<count {
            let f = Double(i) / Double(count - 1)
            let progress = clock.position(f)
            let seconds = f * clock.duration
            guard let pose = motion.pose(at: f)[step.stage.body] else { continue }
            let displacement = linear ? simd_dot(pose.axis, pose.translation) : pose.angle * 180 / .pi
            let starting = seconds < clock.ramp
            let torque = starting || clock.stalled ? load?.torqueNm : load?.resistanceNm
            let speed = starting ? seconds * clock.acceleration : clock.speed
            let tangent = radius > 0 ? (torque ?? 0) * 1000 / radius : 0
            let force = step.stage.slider == nil ? tangent : step.response?.force(at: progress) ?? 0
            let sign = (motion.drive.rpm > 0 ? 1.0 : -1.0) * motion.steps[0].ratio
            rows.append(.init(fraction: f, seconds: seconds, position: displacement, shaftRPM: speed * sign * 30 / .pi,
                              torqueNm: torque ?? 0, forceN: force, gapMM: crank?.gap(at: progress),
                              phase: clock.stalled ? "stalled" : crank?.phase(at: progress) ?? (starting ? "launch" : "running")))
        }
        for i in rows.indices {
            let a = rows[max(0,i-1)], b = rows[min(rows.count-1,i+1)]
            rows[i].velocity = (b.position - a.position) / (b.seconds - a.seconds)
        }
        samples = rows
    }
}

extension MotorDrive.IndexGeometry {
    func gap(at t: Double) -> Double? {
        guard t >= entry, t <= exit else { return nil }
        let theta = t * 2 * Double.pi, slot = halfPitch - abs(angle(at: t))
        let x = centersMM + throwMM * cos(theta), y = throwMM * sin(theta)
        let radial = min(0, x * cos(slot) + y * sin(slot) - (centersMM - throwMM))
        let side = y * cos(slot) - x * sin(slot)
        return max(0, clearanceMM - hypot(radial, side))
    }
}

private let midnight = Color(red: 0.045, green: 0.074, blue: 0.109)
private let mint = Color(red: 0.26, green: 0.9, blue: 0.77)
private let brass = Color(red: 1, green: 0.76, blue: 0.35)
private func decimal(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...3))) }

struct IndexComparison: View {
    let options: [IndexAlternative]
    let rank: Int
    let objective: String
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("MACCAD    /    MECHANISM STUDY").tracking(2).font(.caption.bold()).foregroundStyle(mint)
            Text("Geneva index   ·   \(objective)").font(.title.bold())
            ForEach(options.indices, id: \.self) { i in
                let a = options[i]
                HStack(spacing: 16) {
                    Text(String(format: "%02d",i+1)).font(.title.bold()).foregroundStyle(i+1 == rank ? brass : .secondary)
                    Canvas { context, size in
                        let scale = min((size.width-8) / (options.map(\.span).max() ?? a.span), (size.height-4)/(2*a.radius))
                        let origin = CGPoint(x: 3 + a.radius * scale, y: size.height/2)
                        var ctx = context
                        ctx.translateBy(x: origin.x, y: origin.y)
                        ctx.scaleBy(x: scale, y: scale)
                        func circle(_ x: Double, _ r: Double, _ color: Color) {
                            ctx.fill(Path(ellipseIn: CGRect(x: x-r,y: -r,width: 2*r,height: 2*r)),with: .color(color))
                        }
                        circle(0, a.radius, brass)
                        circle(0, (a.d-a.crank)*0.32, midnight)
                        for j in 0..<a.geometry.slots {
                            let u = Double(2*j+1)*a.geometry.halfPitch
                            var p = Path()
                            p.move(to: CGPoint(x: (a.d-a.crank)*cos(u), y: (a.d-a.crank)*sin(u)))
                            p.addLine(to: CGPoint(x: a.radius*cos(u), y: a.radius*sin(u)))
                            ctx.stroke(p,with: .color(midnight),style: StrokeStyle(lineWidth:a.width,lineCap:.round))
                        }
                        circle(a.d, a.roller*0.8, .white)
                        var arm = Path()
                        arm.move(to: CGPoint(x:a.d,y:0))
                        arm.addLine(to: CGPoint(x:a.d+a.crank,y:0))
                        ctx.stroke(arm,with:.color(mint),style:StrokeStyle(lineWidth:a.width+1,lineCap:.round))
                        circle(a.d+a.crank, a.roller, .white)
                    }.frame(width: 190,height: 104)
                    metric("Span", decimal(a.span) + " mm")
                    metric("Roller Ø", decimal(2*a.roller) + " mm")
                    metric("Root web", decimal(a.web) + " mm")
                    metric("Midpoint lag", decimal(a.lostDegrees) + "°")
                }
                .padding(.horizontal,14).padding(.vertical,6)
                .background(.white.opacity(i+1 == rank ? 0.10 : 0.035), in: RoundedRectangle(cornerRadius: 10))
            }
            Text("Nominal timing and geometry   /   Verify solid clearances on the selected design.").font(.caption).foregroundStyle(.secondary)
        }.padding(28).foregroundStyle(.white).background(midnight)
    }

    private func metric(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading,spacing: 6) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value).font(.system(.body, design:.rounded).bold()).monospacedDigit()
        }.frame(width: 110, alignment: .leading)
    }
}

struct SimulationSheet: View {
    let trace: SimulationTrace
    let fraction: Double
    let title: String
    var body: some View {
        VStack(alignment: .leading,spacing: 19) {
            Text("MACCAD    /    MOTION STUDY").font(.caption.bold()).tracking(2).foregroundStyle(mint)
            Text(title).font(.title.bold())
            SimulationGraphs(trace: trace, fraction: fraction)
            ForEach(trace.findings.indices, id: \.self) { i in
                let f = trace.findings[i]
                Text("\(f.passed ? "PASS" : "CHECK")     \(f.name)    \(decimal(f.actual))    /    \(decimal(f.limit))")
                    .foregroundStyle(f.passed ? mint : brass)
            }
        }.padding(32).frame(width:720).foregroundStyle(.white).background(midnight)
    }
}

struct SimulationGraphs: View {
    let trace: SimulationTrace
    let fraction: Double
    private var i: Int { Int((fraction * Double(trace.samples.count - 1)).rounded()) }
    var body: some View {
        if trace.samples.indices.contains(i) {
            let s = trace.samples[i]
            VStack(alignment: .leading,spacing: 10) {
                HStack {
                    Text(s.phase.uppercased()).foregroundStyle(mint)
                    Spacer()
                    Text("\(decimal(s.seconds)) / \(decimal(trace.duration)) s")
                }.font(.caption.bold())
                plot("Travel", trace.unit, \.position, mint)
                plot("Velocity", trace.unit + "/s", \.velocity, .cyan)
                plot("Input", "rpm", \.shaftRPM, .indigo)
                plot("Torque", "N·m", \.torqueNm, brass)
                plot(trace.forceSource, "N", \.forceN, .orange)
                if trace.samples.contains(where: { $0.gapMM != nil }) {
                    HStack {
                        Text("Slot gap")
                        Spacer()
                        Text(s.gapMM.map { decimal($0) + " mm" } ?? "Out of slot")
                    }
                    Canvas { ctx,size in
                        let w = size.width / Double(trace.samples.count)
                        for (j,r) in trace.samples.enumerated() {
                            let color = r.gapMM.map { $0 < 0.001 ? brass : mint.opacity(0.4 + 0.6 * min(1,$0/0.2)) } ?? .white.opacity(0.1)
                            ctx.fill(Path(CGRect(x:Double(j)*w,y:0,width:w+0.5,height:size.height)),with:.color(color))
                        }
                        ctx.fill(Path(CGRect(x:fraction*size.width-1,y:0,width:2,height:size.height)),with:.color(.white))
                    }.frame(height:12)
                }
            }.monospacedDigit().font(.caption).foregroundStyle(.white)
        }
    }

    private func plot(_ label: String, _ unit: String, _ field: KeyPath<SimulationTrace.Sample,Double>, _ color: Color) -> some View {
        let values = trace.samples.map { $0[keyPath: field] }
        let lo = min(0,values.min() ?? 0), hi = max(0,values.max() ?? 0)
        return VStack(spacing: 3) {
            HStack {
                Text(label).foregroundStyle(.white.opacity(0.72))
                Spacer()
                Text(decimal(values[i]) + " " + unit).bold()
            }
            Canvas { ctx,size in
                let w = size.width, h = size.height
                func y(_ v: Double) -> Double { 2 + (h-4)*(1 - (v-lo)/max(1e-12,hi-lo)) }
                var line = Path()
                line.move(to: CGPoint(x:0,y:y(values[0])))
                for (j,v) in values.enumerated() {
                    line.addLine(to: CGPoint(x: w*Double(j)/Double(values.count-1),y:y(v)))
                }
                ctx.fill(Path(CGRect(x:0,y:y(0),width:w,height:1)),with:.color(.white.opacity(0.15)))
                ctx.stroke(line,with:.color(color),lineWidth:1.6)
                ctx.fill(Path(CGRect(x:w*fraction,y:0,width:1,height:h)),with:.color(.white.opacity(0.45)))
                ctx.fill(Path(ellipseIn: CGRect(x:w*fraction-3,y:y(values[i])-3,width:6,height:6)),with:.color(.white))
            }.frame(height:38)
        }
    }
}

struct SimulationPanel: View {
    @ObservedObject var document: SceneDocument
    @Binding var drive: MotorDrive
    @Binding var selection: Int
    let motion: MotorDrive.Resolved
    @State private var trace: SimulationTrace?
    @State private var trails = true

    private func jump(_ fraction: Double) {
        document.pauseMotor()
        document.positionMotor(motion, at: fraction)
    }

    private func refresh() {
        guard motion.steps.indices.contains(selection) else { return }
        let step = motion.steps[selection]
        trace = SimulationTrace(motion: motion, step: step)
        document.simulationDrive = motion
        if !document.automatedMotor {
            document.simulationTrail = trails ? step.stage.contact?.wheel ?? step.stage.body : nil
        }
        document.simulationGapMM = motion.steps.compactMap(\.indexer).first?.gap(at: motion.drive.clock.position(document.motorFraction))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("Trace", selection: $selection) {
                ForEach(motion.steps.indices, id: \.self) { index in
                    let stage = motion.steps[index].stage
                    Text(document.bodyDisplayNames.label(for: stage.contact?.wheel ?? stage.body)).tag(index)
                }
            }
            HStack {
                Button { jump(document.motorFraction - 1 / (30 * motion.duration)) } label: {
                    Image(systemName: "backward.frame")
                }.help("Previous frame at 30 fps")
                Button { jump(document.motorFraction + 1 / (30 * motion.duration)) } label: {
                    Image(systemName: "forward.frame")
                }.help("Next frame at 30 fps")
                Spacer()
                Picker("Speed",selection: $document.playbackRate) {
                    ForEach([0.1,0.25,0.5,1,2],id:\.self) { rate in Text(decimal(rate) + "×").tag(rate) }
                }.onChange(of: document.playbackRate) { _,_ in
                    if document.motorPlaying { document.playMotor(motion) }
                }
            }
            HStack {
                Toggle("Trail",isOn:$trails)
                Toggle("Ghosts",isOn:$document.simulationGhosts).disabled(!trails)
            }
            if let trace {
                SimulationGraphs(trace: trace, fraction: document.motorFraction)
                    .padding(12).background(midnight,in:RoundedRectangle(cornerRadius:12))
                    .overlay {
                        GeometryReader { geo in
                            Color.clear.contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { drag in
                                jump((drag.location.x-12)/max(1,geo.size.width-24))
                            })
                        }
                    }.help("Drag across the plots to position the assembly")
                if drive.load == nil {
                    Text("Ideal speed. Set a shaft load to calculate input torque and tangential force.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                ForEach(trace.findings.indices,id:\.self) { index in
                    let item = trace.findings[index]
                    Button {
                        if let contact = motion.steps.firstIndex(where: { $0.indexer != nil }) { selection = contact }
                        jump(item.fraction)
                    } label: {
                        VStack(alignment:.leading,spacing:3) {
                            Label(item.name + "   " + decimal(item.actual) + " / " + decimal(item.limit),
                                  systemImage: item.passed ? "checkmark.circle" : "exclamationmark.triangle.fill")
                            if !item.passed { Text(item.recommendation).font(.caption).fixedSize(horizontal:false, vertical:true) }
                        }.foregroundStyle(item.passed ? Color.secondary : Color.orange)
                    }.buttonStyle(.plain).help("Inspect this event in the model")
                }
            }
        }
        .onAppear { refresh() }
        .onChange(of: selection) { _,_ in refresh() }
        .onChange(of: motion.drive) { _,_ in refresh() }
        .onChange(of: trails) { _,_ in document.automatedMotor = false; refresh() }
        .onDisappear { document.clearSimulationOverlay() }
    }
}

extension SceneDocument {
    func clearSimulationOverlay() {
        simulationTrail = nil
        simulationDrive = nil
        simulationGapMM = nil
    }
}

private func setting(_ title: String, _ value: Binding<Double>) -> some View {
    HStack {
        Text(title).font(.caption)
        Spacer()
        TextField(title,value:value,format:.number.precision(.fractionLength(0...6)))
            .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing).frame(width:94)
    }
}

struct SimulationSettings: View {
    @Binding var drive: MotorDrive
    var body: some View {
        VStack(alignment:.leading,spacing:6) {
            Toggle("Torque-limited motor", isOn: Binding(get:{ drive.load != nil }, set:{ drive.load = $0 ? .init() : nil }))
            if let load = Binding($drive.load) {
                setting("Available torque · N·m", load.torqueNm)
                setting("Resisting torque · N·m", load.resistanceNm)
                setting("Inertia · kg·m²", load.inertiaKgM2)
                Text("Use the equivalent total inertia and load at the input shaft.").font(.caption).foregroundStyle(.secondary)
            }
            if drive.stages.contains(where: { $0.contact != nil }) || drive.intent != nil {
                Toggle("Index requirements", isOn: Binding(get:{ drive.intent != nil }, set:{ drive.intent = $0 ? .init() : nil }))
                if let goal = Binding($drive.intent) {
                    Stepper("Stations · \(goal.wrappedValue.positions)",value:goal.positions,in:3...32)
                    setting("Maximum window · s",goal.indexSeconds)
                    setting("Maximum span · mm",goal.envelopeMM)
                    setting("Minimum play · mm",goal.minimumPlayMM)
                }
            }
        }
    }
}

struct StageResponseEditor: View {
    @Binding var stage: MotorDrive.Stage
    let cams: [CADID]
    let name: (CADID) -> String
    private var initial: MotorDrive.Track {
        .init(keys:[.init(fraction:0,value:0),.init(fraction:1,value:0)])
    }
    var body: some View {
        if stage.kind == .rotateTrack && stage.contact == nil {
            Toggle("Independent motor", isOn: Binding(get:{ stage.independentRPM != nil },set:{ on in
                stage.independentRPM = on ? 12 : nil
                stage.transmission = nil
                stage.track = on ? nil : initial
            }))
            if let rpm = Binding($stage.independentRPM) {
                setting("Shaft speed · rpm",rpm)
            } else {
                Toggle("Backlash and pawl", isOn: Binding(get:{ stage.transmission != nil },set:{ stage.transmission = $0 ? .init() : nil }))
                if let link = Binding($stage.transmission) {
                    setting("Backlash · degrees",link.backlashDegrees)
                    Stepper("Ratchet teeth · \(link.wrappedValue.ratchetTeeth)",value:link.ratchetTeeth,in:0...1000)
                    Text("Key the input angle including reversals. Zero teeth disables the pawl.").font(.caption)
                }
            }
        }
        if stage.kind == .slideTrack {
            if !cams.isEmpty || stage.eccentric != nil {
                Toggle("Flat tappet on eccentric",isOn:Binding(get:{stage.eccentric != nil},set:{ on in
                    stage.slider = nil; stage.crossTravel = nil; stage.reverse = nil
                    stage.eccentric = on ? cams.first : nil
                    stage.track = on ? nil : initial
                }))
                if let cam = Binding($stage.eccentric) {
                    Picker("Cam disk",selection:cam) { ForEach(cams,id:\.self) { id in Text(name(id)).tag(id) } }
                }
            }
            if stage.track != nil {
                Toggle("Spring follower", isOn: Binding(get:{stage.slider != nil},set:{stage.slider = $0 ? .init() : nil}))
                if let slide = Binding($stage.slider) {
                    Text("The keys move the spring anchor. Gravity is signed along the slide.").font(.caption)
                    setting("Mass · kg",slide.massKg)
                    setting("Spring · N/mm",slide.stiffnessNPerMM)
                    setting("Damping · N·s/m",slide.dampingNsPerM)
                    setting("Dry friction · N",slide.frictionN)
                    setting("Gravity · m/s²",slide.gravityMPerS2)
                    setting("Lower stop · mm",slide.lowerMM)
                    setting("Upper stop · mm",slide.upperMM)
                }
                if stage.axis != .z || stage.crossTravel != nil {
                    Toggle("Second travel on Z",isOn:Binding(get:{stage.crossTravel != nil},set:{stage.crossTravel = $0 ? initial : nil}))
                    if let track = Binding($stage.crossTravel) {
                        DisclosureGroup("Z transfer") { MotionTrackEditor(track: track, linear: true) }
                    }
                }
            }
        }
    }
}
