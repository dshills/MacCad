import SwiftUI
import simd
import MacCadCore

@MainActor
extension SceneDocument {
    /// Commit a proposed jog to the preview only if the originating frame is still visible.
    func aimRobot(at target: RobotCell.Point) {
        guard let source = robotPlayback, !source.playing else { return }
        let pose = source.frame.pose, cell = source.cell
        robotPlayback?.message = "Finding a path…"
        let ticket = UUID()
        robotPlayback?.viewID = ticket
        Task { [weak self] in
            do {
                let path = try await Task.detached(priority:.userInitiated) {
                    let goal = try cell.arm.inverse(point:target,orientation:source.toolLocked ? pose.orientation : nil,seed:pose.values)
                    return try cell.arm.plan(from:pose.values,to:goal.values,obstacles:cell.obstacles,clearance:source.margin)
                }.value
                guard self?.robotPlayback?.viewID == ticket else { return }
                self?.changeRobot { state in
                    try state.setPath(path,at:1)
                    state.overlays = true
                }
            } catch {
                guard self?.robotPlayback?.viewID == ticket else { return }
                self?.robotPlayback?.message = error.localizedDescription
            }
        }
    }
    func studyRobot() {
        guard let source = robotPlayback else { return }
        let ticket = UUID()
        changeRobot { state in state.message = "Checking the cycle…" }
        robotPlayback?.viewID = ticket
        Task { [weak self] in
            do {
                let report = try await Task.detached(priority:.userInitiated) {
                    try source.cell.study(samples:128,signals:source.signals,margin:source.margin)
                }.value
                guard self?.robotPlayback?.viewID == ticket else { return }
                self?.changeRobot {
                    $0.study = report
                    if $0.path == nil { $0.trail = report.samples }
                    $0.overlays = true
                }
            } catch {
                guard self?.robotPlayback?.viewID == ticket else { return }
                self?.robotPlayback?.message = error.localizedDescription
            }
        }
    }
}

struct RobotPanel: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    @State private var jogging = false
    @State private var target = SIMD3<Double>.zero

    var body: some View {
        if let state = document.robotPlayback {
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:10) {
                    Label("Robot Cell",systemImage:"move.3d").font(.headline)
                    Button { toggle(state) } label: {
                        Label(state.playing ? "Pause" : state.path != nil ? "Play move" : "Play cycle",
                              systemImage:state.playing ? "pause.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent).disabled(state.path == nil && state.cell.steps.isEmpty)
                    Button { document.changeRobot { try $0.seek(0) } } label: {
                        Image(systemName:"backward.end.fill")
                    }.help("Return to the start of the saved cycle")
                    Button("Jog") {
                        document.changeRobot { _ in }
                        target = state.frame.pose.tip; jogging = true
                    }.popover(isPresented:$jogging) {
                        if let current = document.robotPlayback { controls(current) }
                    }
                    Button("Check") { document.studyRobot() }.help("Sample this cycle at 128 times")
                    options(state)
                    Spacer(minLength:0)
                    Button("Setup…") { document.closeRobot(); document.robotSetupOpen = true }
                    Button("Done") { document.closeRobot() }
                }.controlSize(.small)
                if let wait = state.frame.waiting {
                    HStack {
                        Text("Waiting for \(wait)").foregroundStyle(.orange)
                        Button("Send \(wait)") { document.changeRobot { try $0.signal($0.signals.union([wait])) } }
                    }
                }
                if state.path != nil || !state.cell.steps.isEmpty { timeline(state) }
                diagnostics(state)
            }.padding(.horizontal,14).padding(.vertical,8)
            Divider()
        } else if document.part.package.manifest.robotCell != nil && document.canOpenRobot {
            HStack {
                Button { document.openRobot() } label: {
                    Label("Robot Cell",systemImage:"play.circle.fill")
                }.buttonStyle(.borderedProminent).controlSize(.small)
                Text("Play the sequence, drag the tool or check clearance.").font(.callout).foregroundStyle(.secondary)
                Spacer()
            }.padding(.horizontal,14).padding(.vertical,6)
            Divider()
        }
    }

    private func toggle(_ state: RobotPlayback) {
        document.changeRobot { s in
            if state.playing { return }
            if state.path != nil {
                try s.follow(state.progress >= 1 ? 0 : state.progress)
                s.playingPath = true
            } else {
                try s.seek(state.frame.seconds >= state.cell.duration ? 0 : state.frame.seconds)
                if s.frame.waiting != nil { return }
            }
            s.playing = true
        }
    }

    private func options(_ state: RobotPlayback) -> some View {
        Menu {
            Button(state.overlays ? "Hide guides" : "Show guides") { document.changeRobot { $0.overlays.toggle() } }
            Button(state.showReach ? "Hide reach" : "Show reach") {
                document.changeRobot { s in
                    if s.reach.isEmpty { s.reach = try s.cell.arm.reach(samples:1024) }
                    s.showReach.toggle(); s.overlays = true
                }
            }
            Button(state.toolLocked ? "Free tool orientation" : "Hold tool orientation") {
                document.changeRobot { $0.toolLocked.toggle() }
            }
            Menu("Playback speed") {
                ForEach([0.25,0.5,1,2,4], id:\.self) { value in
                    Button(String(format:"%g×",value)) { document.robotPlayback?.speed = value }
                }
            }
            if !state.signals.isEmpty {
                Button("Reset external signals") { document.changeRobot { try $0.signal([]) } }
            }
        } label: { Label("Guides",systemImage:"scope") }.fixedSize()
    }

    private func timeline(_ s: RobotPlayback) -> some View {
        let planning = s.path != nil
        let length = planning ? 1 : max(0.01,s.cell.duration)
        let current = planning ? s.progress : s.frame.seconds
        let name = planning ? (s.path?.detour == true ? "Detour" : "Direct move") :
            (s.manual ? "Manual" : s.frame.step.map { s.cell.steps[$0].name } ?? "Home")
        return HStack(spacing:10) {
            Menu(name) {
                ForEach(s.cell.steps.indices,id:\.self) { i in
                    Button("\(i+1)  \(s.cell.steps[i].name)") {
                        document.changeRobot { try $0.seek(s.cell.steps.prefix(i+1).reduce(0){ $0 + $1.seconds }) }
                    }
                }
            }.frame(width:132).controlSize(.small).disabled(s.cell.steps.isEmpty)
            VStack(spacing:1) {
                if !planning {
                    GeometryReader { geometry in
                        HStack(spacing:0) {
                            ForEach(s.cell.steps.indices,id:\.self) { i in
                                Capsule().fill(i == s.frame.step ? style.valid : style.count.opacity(0.42))
                                    .padding(.horizontal,1)
                                    .frame(width:geometry.size.width * s.cell.steps[i].seconds / length)
                            }
                        }
                    }.frame(height:4)
                }
                Slider(value:Binding(get:{ current },set:{ t in
                    document.changeRobot { if planning { try $0.follow(t) } else { try $0.seek(t) } }
                }),in:0...length).controlSize(.small).accessibilityLabel(planning ? "Planned move" : "Cycle time")
            }
            Text(planning ? String(format:"%.0f%%",current*100) : String(format:"%.2f / %.2f s",current,length))
                .monospacedDigit().font(.caption)
        }
    }

    private func diagnostics(_ s: RobotPlayback) -> some View {
        let p = s.frame.pose
        return VStack(alignment:.leading,spacing:4) {
            HStack(spacing:12) {
                Text(String(format:"TCP  %.1f   %.1f   %.1f mm",p.tip.x,p.tip.y,p.tip.z))
                if let gap = s.gap {
                    Text(String(format:"%@  %.1f mm",gap.obstacle,gap.distance))
                        .foregroundStyle(gap.distance <= s.margin + 1e-8 ? Color.orange : style.valid)
                }
                if p.singular { Text("Singular pose").foregroundStyle(.orange) }
                if !p.atLimits.isEmpty { Text("Limit · " + p.atLimits.joined(separator:", ")) }
                if let i = s.frame.carriers.firstIndex(where: { $0 >= 0 }) {
                    Text("Carrying " + s.cell.loads[i].name).foregroundStyle(style.valid)
                }
            }.monospacedDigit().lineLimit(1)
            if let message = s.message { Text(message).foregroundStyle(.orange).textSelection(.enabled) }
            if let report = s.study {
                HStack {
                    Text("\(report.samples.count) samples · link capsules vs boxes")
                    if let gap = report.minimumClearanceMM { Text(String(format:"Minimum %.2f mm",gap)) }
                    if let t = report.firstViolationSeconds {
                        Button("First shortfall") { document.changeRobot { try $0.seek(t) } }
                    }
                    if let waiting = report.waiting { Text("Stopped at \(waiting)") }
                }
                ForEach(report.services.indices,id:\.self) { i in
                    let line = report.services[i]
                    HStack {
                        Text(String(format:"%@ · %.1f mm suggested",line.name,line.recommendedLengthMM))
                        if let t = line.firstFailureSeconds {
                            Button("First warning") { document.changeRobot { try $0.seek(t) } }
                            Text(line.warnings.joined(separator:" ")).foregroundStyle(.orange)
                        }
                    }
                }
            } else if let line = s.services.first {
                Text(String(format:"Line %.1f mm · required %.1f mm  ",line.lengthMM,line.requiredMM) + line.warnings.joined(separator:" "))
                    .foregroundStyle(line.feasible ? style.count : Color.orange)
            }
        }.font(.caption)
    }

    private func controls(_ s: RobotPlayback) -> some View {
        ScrollView {
          VStack(alignment:.leading,spacing:10) {
            Text("Move tool center").font(.headline)
            Text("Drag the target in the view or enter XYZ in mm.").foregroundStyle(.secondary)
            HStack {
                ForEach(0..<3,id:\.self) { i in
                    TextField(["X","Y","Z"][i],value:Binding(get:{target[i]},set:{target[i]=$0}),format:.number)
                }
                Button("Plan") { jogging = false; document.aimRobot(at:target) }.buttonStyle(.borderedProminent)
            }
            HStack {
                Text("Minimum gap")
                TextField("mm",value:Binding(get:{s.margin},set:{ v in
                    document.changeRobot { $0.margin = max(0,min(v,1e6)); $0.study = nil }
                }),format:.number).frame(width:68)
                Text("mm · link capsules vs boxes").foregroundStyle(.secondary)
            }
            Divider()
            ForEach(s.cell.arm.joints.indices,id:\.self) { i in
                let joint = s.cell.arm.joints[i]
                jogRow(joint.name,s.frame.pose.values[i],joint.lower...joint.upper,joint.kind == .revolute ? "°" : " mm") { value in
                    document.changeRobot { state in
                        var values = state.frame.pose.values; values[i] = value
                        if state.path != nil { state.path = nil; try state.trace() }; try state.jog(values)
                    }
                }
            }
            ForEach(s.cell.slides.indices,id:\.self) { i in
                let slide = s.cell.slides[i]
                jogRow(slide.name,s.frame.slides[i],slide.lower...slide.upper," mm") { value in
                    document.changeRobot { state in
                        var values = state.frame.slides; values[i] = value
                        try state.jog(state.frame.pose.values,slides:values)
                    }
                }
            }
          }.controlSize(.small).padding(16).frame(width:390)
        }.frame(width:406,height:min(490,156 + CGFloat(s.cell.links.count+s.cell.slides.count)*33))
    }
    private func jogRow(_ name: String,_ value: Double,_ range: ClosedRange<Double>,_ unit: String,
                        _ set: @escaping @MainActor @Sendable (Double)->Void) -> some View {
        HStack {
            Text(name).lineLimit(1).frame(width:90,alignment:.leading)
            Slider(value:Binding(get:{value},set:set),in:range).accessibilityLabel(name)
            Text(String(format:"%.1f",value)+unit).monospacedDigit().frame(width:74,alignment:.trailing)
        }
    }
}

struct RobotGuides: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera
    @State private var drag: CGSize = .zero
    private let mint = Color(red:0.31,green:0.99,blue:0.84)
    private func color(_ gap: Double?, margin: Double) -> Color {
        guard let gap else { return mint }
        if gap <= margin + 1e-8 { return .red }
        if gap < margin + 10 { return .orange }
        if gap < margin + 35 { return .yellow }
        return mint
    }

    var body: some View {
        if let state = document.robotPlayback, state.overlays {
            GeometryReader { proxy in
                let lens = camera.value
                let size = proxy.size
                let matrix = lens.matrix(aspect:Float(max(1,size.width)/max(1,size.height)), relativeTo:lens.center)
                let pose = state.frame.pose
                let project: (SIMD3<Double>)->CGPoint? = { lens.screenPoint($0,matrix:matrix,size:size) }
                Canvas { context, _ in
                    if state.showReach {
                        var cloud = Path()
                        for p in state.reach {
                            guard let point = project(p) else { continue }
                            cloud.addEllipse(in:CGRect(x:point.x-2,y:point.y-2,width:4,height:4))
                        }
                        context.fill(cloud,with:.color(.cyan.opacity(0.36)))
                    }
                    func line(_ a: SIMD3<Double>,_ b: SIMD3<Double>,_ color:Color,_ width:CGFloat) {
                        guard let start = project(a), let end = project(b) else { return }
                        var path = Path()
                        path.move(to:start); path.addLine(to:end)
                        context.stroke(path,with:.color(.black.opacity(0.4)),lineWidth:width+1.5)
                        context.stroke(path,with:.color(color),lineWidth:width)
                    }
                    for (a,b) in zip(state.trail,state.trail.dropFirst()) {
                        line(a.tip,b.tip,color(b.gapMM,margin:state.margin),2.2)
                    }
                    let points = pose.pivots + [pose.tip]
                    for gap in state.gaps where gap.joint+1 < points.count {
                        let tint = color(gap.distance,margin:state.margin)
                        line(points[gap.joint],points[gap.joint+1],tint.opacity(0.42),8)
                    }
                    if let gap = state.gap {
                        line(gap.onLink,gap.onObstacle,color(gap.distance,margin:state.margin),2)
                    }
                    for service in state.services where !service.feasible {
                        for (a,b) in zip(service.points,service.points.dropFirst()) { line(a,b,.orange,2) }
                    }
                }.allowsHitTesting(false).accessibilityHidden(true)
                if let center = project(pose.tip), !state.playing {
                    Image(systemName:"scope").font(.title2.bold()).foregroundStyle(mint)
                        .padding(5).background(.black.opacity(0.65),in:Circle())
                        .overlay(Circle().stroke(mint.opacity(0.65)))
                        .contentShape(Circle()).offset(drag).position(center)
                        .gesture(DragGesture(minimumDistance:2,coordinateSpace:.global)
                            .onChanged { drag = $0.translation }
                            .onEnded { value in
                                drag = .zero
                                let destination = CGPoint(x:center.x+value.translation.width,y:center.y+value.translation.height)
                                if let target = lens.point(onPlaneAt:pose.tip,normal:SIMD3<Double>(lens.eyeDirection),
                                                           under:destination,size:size,matrix:matrix) {
                                    document.aimRobot(at:target)
                                }
                            })
                        .accessibilityLabel("Robot tool target")
                        .help("Drag to plan a move parallel to the screen. Use Jog for exact coordinates.")
                }
            }.clipped()
        }
    }
}
