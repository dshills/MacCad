import SwiftUI
import MacCadCore
import MacCadSketch
import simd

/// MOD-71. Every track is stored on the original compound rig. A cue
/// synchronizes one local joint with the primary drive, resetting at 360°.
enum MotionSequence {
    typealias V = SIMD3<Double>
    typealias Key = CompoundMotion.Key

    struct Cue: Codable, Equatable, Sendable {
        var joint: Int
        var start = 30.0, rise = 90.0, hold = 60.0, fall = 90.0, travel = 12.0
        var end: Double { start + rise + hold + fall }

        func keys() throws -> [Key] {
            guard start >= 0, rise >= 1, hold >= 0, fall >= 1, end <= 360,
                  (0.001...100000).contains(abs(travel)) else {
                throw MCPFailure("Fit the cue in 360°. Rise and return need at least 1° each. Enter nonzero travel up to ±100000.")
            }
            var result = [Key(phase:0, value:0)]
            if start > 0 { result.append(Key(phase:start, value:0)) }
            result.append(Key(phase:start+rise, value:travel))
            if hold > 0 { result.append(Key(phase:start+rise+hold,value:travel)) }
            result.append(Key(phase:end,value:0))
            if end < 360 { result.append(Key(phase:360,value:0)) }
            return result
        }

        static func read(_ j:CompoundMotion.Joint, index:Int) -> Self? {
            guard j.ratios == V(1,0,0), let k = j.track,
                  let a = k.firstIndex(where: { $0.value != 0 }), a > 0,
                  let b = k.lastIndex(where: { $0.value != 0 }), b+1 < k.count else { return nil }
            var c = Self(joint:index)
            c.start = k[a-1].phase
            c.rise = k[a].phase - c.start
            c.hold = k[b].phase - k[a].phase
            c.fall = k[b+1].phase - k[b].phase
            c.travel = k[a].value
            guard let keys = try? c.keys(), keys.count == k.count,
                  zip(keys,k).allSatisfy({ abs($0.phase-$1.phase) < 1e-8 && $0.value == $1.value }) else { return nil }
            return c
        }
    }

    static func canTime(_ rig: CompoundMotion, _ index:Int) -> Bool {
        guard rig.joints.indices.contains(index), rig.toolroom == nil, rig.machine == nil, rig.writingBank == nil, rig.roseEngine == nil, !rig.hasAlmanac else { return false }
        let j = rig.joints[index]
        return j.stepDegrees == nil && j.pickup == nil && j.indicator == nil
    }

    static func applying(_ cues:[Cue], to original:CompoundMotion, members:Set<CADID>) throws -> CompoundMotion {
        var rig = original
        var seen = Set<Int>()
        for c in cues {
            guard canTime(rig,c.joint),seen.insert(c.joint).inserted else {
                throw MCPFailure("Use each zero-based joint once. Machine axes, calendars, pickups and indexed drives are protected.")
            }
            let keys = try c.keys()
            rig.joints[c.joint].track = keys
            rig.joints[c.joint].swing = nil
            rig.joints[c.joint].ratios = [1,0,0]
        }
        try rig.validate(members:members)
        return rig
    }

    struct Sample: Encodable, Sendable {
        let degrees:Double, point:V, speedMMs:Double, accelerationMMs2:Double
    }
    struct Study: Encodable, Sendable {
        let joint:Int, body:CADID, rpm:Double, anchor:V
        let minimum:V, maximum:V, peakSpeedMMs:Double, peakAccelerationMMs2:Double
        let samples:[Sample]
    }

    /// Trace a point in assembly rest coordinates, including ancestor motion.
    /// Transform all eight corners of the original bounds at every sample.
    static func study(_ rig:CompoundMotion, joint:Int, body:CADID, low:V, high:V, point:V?,
                      rpm:Double, steps:Int) throws -> Study {
        guard rig.joints.indices.contains(joint), rig.joints[joint].bodies.contains(body),
              (0.1...6000).contains(rpm), (12...720).contains(steps) else {
            throw MCPFailure("Choose a joint with the selected body, 0.1–6000 rpm and 12–720 steps.")
        }
        let anchor = point ?? (low+high)/2
        guard simd_length(anchor) <= 1e8 else { throw MCPFailure("Choose a finite point within the workspace.") }
        var minimum = V(repeating: .infinity), maximum = -minimum
        var points = [V]()
        let dt = 60 / rpm / Double(steps)
        for i in 0...steps {
            try Task.checkCancellation()
            let a = 360 * Double(i) / Double(steps)
            guard let pose = rig.pose([a,0,0])[body] else { throw MCPFailure("The sequence lost its tracked body.") }
            let q = simd_quatd(angle: pose.angle,axis:pose.axis)
            func world(_ p:V) -> V { q.act(p-pose.pivot) + pose.pivot + pose.translation }
            points.append(world(anchor))
            for x in [low.x,high.x] {
                for y in [low.y,high.y] {
                    for z in [low.z,high.z] {
                        let p = world([x,y,z])
                        minimum = simd_min(minimum,p)
                        maximum = simd_max(maximum,p)
                    }
                }
            }
        }
        let samples = points.indices.map { i -> Sample in
            let j = min(steps-1,max(1,i))
            let v0 = (points[j]-points[j-1])/dt, v1 = (points[j+1]-points[j])/dt
            let speed = i == 0 ? v0 : (i == steps ? v1 : (v0+v1)/2)
            return Sample(degrees:Double(i)*360/Double(steps),point:points[i],
                          speedMMs:simd_length(speed),accelerationMMs2:simd_length((v1-v0)/dt))
        }
        return Study(joint:joint,body:body,rpm:rpm,anchor:anchor,minimum:minimum,maximum:maximum,
                     peakSpeedMMs:samples.map(\.speedMMs).max() ?? 0,
                     peakAccelerationMMs2:samples.map(\.accelerationMMs2).max() ?? 0,samples:samples)
    }

    @MainActor static func save(_ rig:CompoundMotion, in doc: SceneDocument, at revision:UInt64, preview:Bool) async throws {
        var package = doc.part.package
        guard package.manifest.revision == revision, !doc.editing, !doc.saving else { throw MCPFailure("Finish editing and refresh the sequence.") }
        guard let original = package.manifest.compoundMotion, original != rig else { return }
        // Retiming a generated follower also changes the cam surface. Reuse
        // Cam Designer's checked history replacement rather than detaching it.
        if var request = CamDesigner.read(package.manifest) {
            guard original.joints.count == rig.joints.count, original.joints[0] == rig.joints[0] else {
                throw MCPFailure("Keep the camshaft rotating continuously. Time its individual followers.")
            }
            for i in request.tracks.indices where original.joints[i+1] != rig.joints[i+1] {
                guard let cue = Cue.read(rig.joints[i+1],index:i+1),cue.travel > 0 else {
                    throw MCPFailure("A generated cam requires a positive follower lift.")
                }
                request.tracks[i].delay = cue.start
                request.tracks[i].rise = cue.rise
                request.tracks[i].dwell = cue.hold
                request.tracks[i].fall = cue.fall
                request.tracks[i].liftMM = cue.travel
            }
            let shape = try CamDesigner.solve(request)
            guard shape.valid else { throw MCPFailure(shape.shapes.flatMap { $0.report.warnings }.joined(separator:" ")) }
            try await CamDesigner.install(shape, in:doc, revision:revision, preview:preview)
            return
        }
        package.manifest.compoundMotion = rig
        _ = try await doc.evaluateMCPModel(at:revision,preview:preview) { try await $0.prepare(package) }
    }
}

extension MacCadMCP {
    static let motionSequenceTool:Tool = {
        let cue = modelingObject(["joint":integer,"start":range(0...358),"rise":range(1...359),
                                  "hold":range(0...358),"fall":range(1...359),"travel":range(-100000...100000)],
                                 requiring:["joint","start","rise","hold","fall","travel"])
        return tool("motion_sequence","""
            Inspect, preview or save timed joints on an existing compound rig. Joint indices start at zero.
            Replace each listed joint's current drive with one smooth pulse per primary turn. Start, rise,
            hold and fall are durations in input degrees, travel is signed mm or degrees. Return to home
            by 360°. Omit cues to inspect. With joint, sample that joint's first attached body or bodyID.
            point is a rest position in world mm (default body box center). Secondary inputs remain zero.
            Saving a generated follower recuts its cam. The shaft remains continuous.
            Bounds enclose transformed body boxes at samples. Rates use finite differences, unreliable at
            discontinuities. Not a solid interference or load check. Use compound_motion to play a saved rig.
            """,["revision":integer,"action":choice(["inspect","preview","save"]),
                 "cues":array(cue,min:1,max:256),"joint":integer,"bodyID":string,"point":xyz,
                 "rpm":range(0.1...6000),"steps":intRange(12...720)],requiring:["revision","action"])
    }()

    func motionSequence(_ args:Arguments,in doc:SceneDocument) async throws -> Object {
        try requireRevision(args,in:doc)
        let revision = doc.part.package.manifest.revision
        guard let original = doc.part.package.manifest.compoundMotion else { throw MCPFailure("Open a compound motion rig first.") }
        let action:String = try args.required("action")
        let cues:[MotionSequence.Cue] = try args.optional("cues") ?? []
        guard (action == "inspect" && cues.isEmpty) || (["preview","save"].contains(action) && !cues.isEmpty) else {
            throw MCPFailure("Omit cues for inspect. Supply cues to preview or save.")
        }
        let bodies = doc.part.assembledBodies
        let rig = try MotionSequence.applying(cues,to:original,members:Set(bodies.map(\.id)))
        var response:Object = ["joints":try json(rig.joints),"preview":action == "preview"]
        if let index:Int = try args.optional("joint") {
            let id:CADID? = try args.optional("bodyID")
            guard rig.joints.indices.contains(index), let selected = id ?? rig.joints[index].bodies.first,
                  let solid = bodies.first(where:{$0.id == selected}) else { throw MCPFailure("Choose a joint with an active body.") }
            let props = solid.scene.properties
            let point:SIMD3<Double>? = try args.optional("point")
            let rpm = try args.optional("rpm") ?? 6.0
            let steps = try args.optional("steps") ?? 120
            let study = try await Self.runDetached {
                try MotionSequence.study(rig,joint:index,body:selected,low:props.minimum,high:props.maximum,point:point,rpm:rpm,steps:steps)
            }
            try requireRevision(args,in:doc)
            response["study"] = try json(study)
        } else if args.hasAny(["bodyID","point","rpm","steps"]) { throw MCPFailure("Choose a joint for the study.") }
        if action != "inspect" { try await MotionSequence.save(rig,in:doc,at:revision,preview:action == "preview") }
        response["revision"] = doc.part.package.manifest.revision
        return response
    }
}


extension SceneDocument {
    func openMotionSequence() {
        guard canOpenCompound, let rig = part.package.manifest.compoundMotion else { return }
        sequenceDraft = rig
        showCompound(.init())
    }

    /// Recutting needs the playback session closed. Reopen the staged timing if the save fails.
    func saveMotionSequence(_ draft: CompoundMotion, at revision: UInt64) async throws {
        guard sequenceDraft != nil else { return }
        var controls = compoundState ?? .init()
        let study = sequenceStudy, box = sequenceBox
        closeCompound()
        do { try await MotionSequence.save(draft,in:self,at:revision,preview:false) }
        catch {
            if part.package.manifest.revision == revision, canOpenCompound {
                sequenceDraft = draft
                controls.playing = false
                showCompound(controls)
                sequenceStudy = study
                sequenceBox = box
            }
            throw error
        }
    }
}

/// A live editor above the viewport. The original rig remains in the document
/// until the user saves the whole set of changes as one transaction.
struct MotionSequenceEditor: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    let rig: CompoundMotion
    let state: CompoundControls
    @State private var selected = 0
    @State private var bodyIndex = 0
    @State private var cue = MotionSequence.Cue(joint:0)
    @State private var error = ""
    @State private var rate = false
    @State private var showBox = true
    @State private var showDetail = false
    @State private var anchor = SIMD3<Double>.zero
    @State private var revision:UInt64?
    @State private var camSet = false
    private var index:Int { min(selected,rig.joints.count-1) }
    private var joint:CompoundMotion.Joint { rig.joints[index] }
    private var angle:Double {
        if state.angle == 360 { return 360 }
        let a = state.angle.truncatingRemainder(dividingBy:360)
        return a < 0 ? a+360 : a
    }
    private var dirty:Bool { document.part.package.manifest.compoundMotion != rig }
    private var tracking:CADID? { joint.bodies.indices.contains(bodyIndex) ? joint.bodies[bodyIndex] : joint.bodies.first }
    private var recordName:String {
        document.part.package.manifest.bodies.first { $0.id == tracking }?.name ?? "No body"
    }
    private struct Query:Equatable {
        let rig:CompoundMotion, joint:Int, body:CADID?, rpm:Double, point:SIMD3<Double>?
    }

    private func select(_ number:Int) {
        selected = number
        bodyIndex = 0
        showDetail = false
        error = ""
        cue = MotionSequence.Cue.read(rig.joints[number],index:number) ?? .init(joint:number)
    }
    private func update(_ changes:(inout CompoundControls)->Void) {
        var s = state
        changes(&s)
        document.showCompound(s)
    }
    private func stage() {
        do {
            let ids = Set(document.part.assembledBodies.map(\.id))
            document.sequenceDraft = try MotionSequence.applying([cue],to:rig,members:ids)
            update { $0.playing = false; $0.angle = cue.start + cue.rise }
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    private func save() {
        guard let revision else { return }
        let draft = rig
        Task {
            do { try await document.saveMotionSequence(draft,at:revision) }
            catch { document.report(error) }
        }
    }

    private func entry(_ title:String,_ value:Binding<Double>) -> some View {
        HStack(spacing:4) {
            Text(title)
            TextField(title,value:value,format:.number.grouping(.never)).textFieldStyle(.roundedBorder).frame(width:56)
        }
    }
    private var editBar: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:10) {
                if camSet && index == 0 {
                    Text("Continuous shaft · Select a follower to retime its physical cam.")
                } else if MotionSequence.canTime(rig,index) {
                    entry("Start °",$cue.start)
                    entry("Rise °",$cue.rise)
                    entry("Hold °",$cue.hold)
                    entry("Return °",$cue.fall)
                    entry(joint.linear ? "Lift mm":"Swing °",$cue.travel)
                    Button(MotionSequence.Cue.read(joint,index:index) == nil ? "Replace drive":"Stage timing") { stage() }
                        .help("Replace this local motion with one smooth rise, hold and return per drive revolution. Save to keep it.")
                    if camSet { Text("Save to recut the cam").foregroundStyle(.secondary) }
                    if let original = document.part.package.manifest.compoundMotion, original.joints.indices.contains(index), joint != original.joints[index] {
                        Button("Revert joint") {
                            var restored = rig
                            restored.joints[index] = original.joints[index]
                            document.sequenceDraft = restored
                            cue = MotionSequence.Cue.read(restored.joints[index],index:index) ?? .init(joint:index)
                            update { $0.playing = false }
                            error = ""
                        }
                    }
                } else {
                    Text("Timing is locked for machine, indexed, calendar and pickup motion.").foregroundStyle(.secondary)
                }
            }
        }
    }
    private var toolbar:some View {
        HStack {
            Button { update { if $0.angle >= 360 { $0.angle = 0 }; $0.playing.toggle() } } label: {
                Image(systemName:state.playing ? "pause.fill":"play.fill")
            }.accessibilityLabel(state.playing ? "Pause":"Play")
            Picker("Joint",selection:Binding(get:{index},set:{ select($0) })) {
                ForEach(rig.joints.indices,id:\.self) { i in
                    Text("\(i+1) · \(rig.joints[i].name)").tag(i)
                }
            }.labelsHidden().frame(maxWidth:204)
            Slider(value:Binding(get:{angle},set:{ v in update { $0.angle = v; $0.playing = false } }),in:0...360)
                .accessibilityLabel("Drive angle")
            Text("\(angle,specifier:"%.1f")°").monospacedDigit().frame(width:54)
            Picker("Speed",selection:Binding(get:{state.rpm},set:{ rpm in update { $0.rpm = rpm } })) {
                ForEach([1.0,3,6,12,18,24,30],id:\.self) { Text("\(Int($0)) rpm").tag($0) }
            }.labelsHidden().fixedSize()
            Button(dirty ? "Discard":"Done") { document.closeCompound() }
            Button("Save sequence",action:save).buttonStyle(.borderedProminent).disabled(!dirty || revision == nil)
        }
    }
    private func studyBar(_ s: MotionSequence.Study) -> some View {
        let count = s.samples.count-1
        let i = min(count,max(0,Int((angle*Double(count)/360).rounded())))
        let sample = s.samples[i]
        return HStack {
            if joint.bodies.count > 1 {
                Picker("Track",selection:$bodyIndex) {
                    ForEach(joint.bodies.indices,id:\.self) { n in
                        let label = document.part.package.manifest.bodies.first { $0.id == joint.bodies[n] }?.name
                        Text(label ?? "\(n+1)").tag(n)
                    }
                }.labelsHidden().frame(maxWidth:164)
            } else { Text(recordName).lineLimit(1) }
            Button("Point",systemImage:"scope") {
                anchor = s.anchor
                showDetail.toggle()
            }.help("Pick the body center or a custom point in rest coordinates.")
            Toggle("Sweep",isOn:$showBox).onChange(of:showBox) { _,v in document.sequenceBox = v }
            Picker("Chart",selection:$rate) {
                Text("Speed").tag(false)
                Text("Accel.").tag(true)
            }.labelsHidden().pickerStyle(.segmented).frame(width:125)
            SignalChart(values:rate ? s.samples.map(\.accelerationMMs2) : s.samples.map(\.speedMMs),
                        index:i,color:rate ? .orange : .teal).frame(height:32)
            Text(rate ? String(format:"%.2f mm/s²",sample.accelerationMMs2) : String(format:"%.2f mm/s",sample.speedMMs))
                .monospacedDigit().frame(minWidth:100)
        }
        .help("The viewport trace includes parent motion. The dashed box spans sampled body bounds. Rates are finite differences and can miss rapid changes.")
    }
    private var tracks: some View {
        ScrollView {
            LazyVStack(spacing:3) {
                ForEach(rig.joints.indices,id:\.self) { j in
                    let row = rig.joints[j]
                    HStack {
                        Button { select(j) } label: {
                            Text(row.name).lineLimit(1).frame(width:150,alignment:.leading)
                        }.buttonStyle(.plain)
                        GeometryReader { geo in
                            TimelineLane(joint:row,current:angle,highlighted:index == j)
                                .contentShape(Rectangle())
                                .gesture(DragGesture(minimumDistance:0).onChanged { p in
                                    if index != j { select(j) }
                                    let x = p.location.x/max(geo.size.width,1)
                                    update { $0.angle = min(360,max(0,x*360)); $0.playing = false }
                                })
                        }.frame(height:22)
                    }.foregroundStyle(j == index ? Color.accentColor : .secondary)
                }
            }
        }.frame(height:min(72,CGFloat(rig.joints.count)*25))
    }
    var body:some View {
        let point = showDetail ? anchor : nil
        let query = Query(rig:rig,joint:index,body:tracking,rpm:state.rpm,point:point)
        VStack(alignment:.leading,spacing:6) {
            toolbar
            tracks
            editBar
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            if let s = document.sequenceStudy {
                studyBar(s)
                if showDetail {
                    HStack {
                        Text("Rest point (mm)")
                        entry("X",$anchor.x)
                        entry("Y",$anchor.y)
                        entry("Z",$anchor.z)
                        Button("Use center") { showDetail = false }
                    }
                }
            } else if tracking == nil { Text("Choose a joint with attached parts to view a trace.") }
        }.padding(.horizontal,14).padding(.vertical,8).font(.callout)
            .background(style.ledger).tint(style.controlTint)
            .onAppear {
                revision = document.part.package.manifest.revision
                camSet = CamDesigner.read(document.part.package.manifest) != nil
                select(rig.joints.firstIndex(where:{ $0.track != nil }) ?? 0)
            }
            .onChange(of:bodyIndex) { _,_ in showDetail = false }
            .task(id:query) {
                guard let id = query.body, let body = document.part.assembledBodies.first(where:{$0.id==id}) else {
                    document.sequenceStudy = nil
                    return
                }
                let props = body.scene.properties
                do {
                    let s = try await Task.detached {
                        try MotionSequence.study(query.rig,joint:query.joint,body:id,low:props.minimum,high:props.maximum,
                                                 point:query.point,rpm:query.rpm,steps:120)
                    }.value
                    guard !Task.isCancelled, document.sequenceDraft != nil else { return }
                    document.sequenceStudy = s
                } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
            }
    }
}

private struct TimelineLane:View {
    let joint:CompoundMotion.Joint
    let current:Double
    let highlighted:Bool
    var body:some View {
        Canvas { ctx,size in
            let w = size.width, h = size.height
            let tint:Color = highlighted ? .mint : .cyan
            ctx.fill(Path(roundedRect:CGRect(origin:.zero,size:size),cornerRadius:4),with:.color(.black.opacity(0.5)))
            for t in [0.25,0.5,0.75] {
                ctx.strokeLine(CGPoint(x:t*w,y:0),CGPoint(x:t*w,y:h),color:.white.opacity(0.18),width:1)
            }
            var path = Path()
            let values = (0...120).map { k -> Double in
                let phase = Double(k)*3*joint.ratios.x
                if let swing = joint.swing { return swing*sin(phase * .pi/180) }
                if let step = joint.stepDegrees { return (phase/step).rounded()*step }
                return joint.displacement(at:phase) ?? phase
            }
            let minValue = values.min() ?? 0, range = max(1e-9,(values.max() ?? 0)-minValue)
            for i in values.indices {
                let pt = CGPoint(x:w*CGFloat(i)/120,y:h-4-(h-8)*(values[i]-minValue)/range)
                if i == 0 { path.move(to:pt) } else { path.addLine(to:pt) }
            }
            ctx.stroke(path,with:.color(tint),lineWidth:1.6)
            let x = current/360*w
            ctx.strokeLine(CGPoint(x:x,y:0),CGPoint(x:x,y:h),color:.orange,width:2)
        }
    }
}
