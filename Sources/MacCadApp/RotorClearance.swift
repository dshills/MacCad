import SwiftUI
import simd
import MacCadCore
import MacCadSketch

/// MOD-90. Full revolutions of the assembled display triangles, independent of blade phase.
/// Each swept cylinder encloses only the bodies assigned directly to its shaft.
struct RotorClearance: Sendable {
    typealias V = SIMD3<Double>
    struct Shaft: Sendable {
        var index: Int
        var name: String
        var center: V
        var radius: Double
        var halfHeight: Double
        var mount: V
        var rate: Double // radians per degree of steering about the common axis
        var pitchRate: Double = 0

        func at(_ steer: Double, _ pitch: Double, _ axis: V) -> V {
            mount + simd_quatd(angle: rate * steer + pitchRate * pitch, axis: axis).act(center - mount)
        }
    }

    struct Disc: Encodable {
        let joint: Int
        let name: String
        let centerMM: V
        let radiusMM, heightMM: Double
    }
    struct Pair: Encodable {
        let first, second: Int
        let radialGapMM, axialGapMM, gapMM: Double
        let extraRadiusMM: Double?
    }
    struct Reading: Encodable {
        let steerDegrees: Double
        let discs: [Disc]
        let pairs: [Pair]
        let extraRadiusMM: Double?
        let clear: Bool
        var closest: Pair { pairs[0] }
    }
    struct Sweep: Encodable {
        let status: String
        let endDegrees: Double
        let clearThroughDegrees: Double?
        let limitingPose: Reading?
        let intervalDegrees: Double
    }
    struct Report: Encodable {
        let axis: V
        let pitchDegrees, clearanceMM, growthMM: Double
        let current: Reading
        let sweep: Sweep?
        let scope = "Full-turn cylinders from assembled display meshes. Joint members only. Overlap signals a possible conflict, not a solid collision."
    }
    let axis: V
    let shafts: [Shaft]

    static func candidates(_ rig: CompoundMotion) -> [Int] {
        guard rig.machine == nil, rig.mechanicalScore == nil, rig.roseEngine == nil,
              rig.writingBank == nil, rig.flexibleMotion == nil else { return [] }
        let parents = Set(rig.joints.compactMap(\.parent))
        return rig.joints.indices.filter { i in
            let joint = rig.joints[i]
            return !parents.contains(i) && !joint.bodies.isEmpty && joint.ratios.x != 0 && plain(joint)
        }
    }

    private static func plain(_ joint: CompoundMotion.Joint) -> Bool {
        !joint.linear && joint.stepDegrees == nil && joint.swing == nil && joint.indicator == nil &&
        joint.track == nil && joint.pickup == nil && joint.liftLever == nil
    }

    init(part: PartEvaluation, indices: [Int]? = nil) throws {
        guard let rig = part.package.manifest.compoundMotion, part.rebuildIssues.isEmpty else {
            throw MCPFailure("Save a compound drive and resolve any rebuild issues first.")
        }
        let available = Self.candidates(rig)
        let ids = indices ?? available
        guard (2...16).contains(ids.count), Set(ids).count == ids.count, Set(ids).isSubset(of: available) else {
            throw MCPFailure("Choose 2–16 different continuously driven leaf shafts with assigned bodies.")
        }
        let bodies = Dictionary(uniqueKeysWithValues:part.assembledBodies.map { ($0.id, $0.scene.mesh) })
        let common = simd_normalize(rig.joints[ids[0]].axis)
        axis = common
        func parallel(_ vector: V) -> Bool { simd_length(simd_cross(simd_normalize(vector), common)) < 1e-10 }
        shafts = try ids.map { i in
            let j = rig.joints[i]
            guard parallel(j.axis) else { throw MCPFailure("Choose parallel rotor axes. Check \(j.name).") }
            var mount = j.pivot, rates = V.zero
            if let p = j.parent {
                let parent = rig.joints[p]
                guard parent.parent == nil, parent.ratios.x == 0, Self.plain(parent), parallel(parent.axis) else {
                    throw MCPFailure("\(j.name) needs a fixed shaft or one parallel hinge driven by steering or pitch alone.")
                }
                rates = parent.ratios * ((simd_dot(parent.axis,common) < 0 ? -1.0 : 1.0) * .pi / 180)
                mount = parent.pivot
            }
            var low = Double.infinity, high = -Double.infinity, r2 = 0.0
            for body in j.bodies {
                guard let mesh = bodies[body], !mesh.vertices.isEmpty else {
                    throw MCPFailure("Rebuild every member of \(j.name) before measuring.")
                }
                let origin = mesh.origin - j.pivot
                for v in mesh.vertices {
                    let delta = origin + v.position
                    let z = simd_dot(delta,common)
                    low = min(low,z)
                    high = max(high,z)
                    r2 = max(r2,simd_length_squared(delta - common*z))
                }
            }
            guard r2 > 0, r2.isFinite, low.isFinite, high.isFinite else { throw MCPFailure("No valid radius for \(j.name).") }
            return Shaft(index:i, name:j.name, center:j.pivot + common*((low+high)/2),
                         radius:sqrt(r2), halfHeight:(high-low)/2, mount:mount, rate:rates.y, pitchRate:rates.z)
        }
    }

    // Also usable by analytical fixtures without a document or a display mesh.
    init(axis: V, shafts: [Shaft]) {
        self.axis = axis
        self.shafts = shafts
    }

    private func pair(_ i: Int, _ j: Int, _ delta: V, _ gap: Double, _ growth: Double) -> Pair {
        let a = shafts[i], b = shafts[j]
        let axial = abs(simd_dot(delta,axis)) - a.halfHeight - b.halfHeight
        let radial = simd_length(simd_cross(axis,delta)) - a.radius - b.radius - 2*growth
        let separation = radial > 0 && axial > 0 ? hypot(radial,axial) : max(radial,axial)
        let needed = sqrt(max(0,gap*gap - pow(max(0,axial),2)))
        return Pair(first:a.index,second:b.index,radialGapMM:radial,axialGapMM:axial,gapMM:separation,
                    extraRadiusMM:axial > gap ? nil : (radial-needed)/2)
    }

    func check(steer: Double, pitch: Double, gap: Double, growth: Double, to end: Double?) throws -> Report {
        guard (2...16).contains(shafts.count) else { throw MCPFailure("Choose 2–16 rotors.") }
        guard (-180...180).contains(steer), (-180...180).contains(end ?? steer),
              (-65...45).contains(pitch), (0...10000).contains(gap), (0...10000).contains(growth) else {
            throw MCPFailure("Use steering within ±180°, pitch −65…45°, and clearance and radial growth from 0 to 10,000 mm.")
        }
        func pose(_ x: Double) -> Reading {
            let discs = shafts.map { s in
                Disc(joint:s.index,name:s.name,centerMM:s.at(x,pitch,axis),radiusMM:s.radius+growth,heightMM:2*s.halfHeight)
            }
            var pairs = [Pair]()
            for i in discs.indices {
                for j in (i+1)..<discs.count {
                    pairs.append(pair(i,j,discs[i].centerMM-discs[j].centerMM,gap,growth))
                }
            }
            pairs.sort { $0.gapMM < $1.gapMM }
            return Reading(steerDegrees:x,discs:discs,pairs:pairs,extraRadiusMM:pairs.compactMap(\.extraRadiusMM).min(),
                           clear:pairs[0].gapMM > gap)
        }
        let start = pose(steer)
        func scan(_ end: Double) -> Sweep {
            func limit(_ p: Reading, after before: Double?) -> Sweep {
                Sweep(status:p.clear ? "unresolved" : "limit", endDegrees:end, clearThroughDegrees:before,
                      limitingPose:p, intervalDegrees:abs(p.steerDegrees-(before ?? p.steerDegrees)))
            }
            if !start.clear { return limit(start,after:nil) }
            // For a circular arc the interpolation error is bounded by max |x''| Δ²/8.
            // Test the entire relative chord, inflated by both errors. Never certify
            // an interval just because its end poses happen to be clear.
            let accel = shafts.map { simd_length(simd_cross(axis,$0.center-$0.mount))*$0.rate*$0.rate }
            var budget = 2048
            func walk(_ a: Reading, _ b: Reading) -> Sweep? {
                let h = b.steerDegrees-a.steerDegrees
                var proven = b.clear
                if proven {
                    outer: for i in shafts.indices {
                        for j in (i+1)..<shafts.count {
                            let p = a.discs[i].centerMM-a.discs[j].centerMM
                            let d = (b.discs[i].centerMM-b.discs[j].centerMM)-p
                            let v = simd_cross(axis,d)
                            let t = simd_length_squared(v) == 0 ? 0 :
                                min(1,max(0,-simd_dot(simd_cross(axis,p),v)/simd_length_squared(v)))
                            let error = (accel[i]+accel[j])*h*h/8
                            if pair(i,j,p+d*t,gap,growth+error/2).gapMM <= gap+1e-9 {
                                proven = false
                                break outer
                            }
                        }
                    }
                }
                if proven { return nil }
                if budget == 0 || abs(h) <= 0.001 { return limit(b,after:a.steerDegrees) }
                budget -= 1
                let mid = pose(a.steerDegrees+h/2)
                if let stop = walk(a,mid) { return stop }
                return walk(mid,b)
            }
            if end != steer, let stop = walk(start,pose(end)) { return stop }
            return Sweep(status:"clear",endDegrees:end,clearThroughDegrees:end,limitingPose:nil,intervalDegrees:0)
        }
        return Report(axis:axis,pitchDegrees:pitch,clearanceMM:gap,growthMM:growth,current:start,sweep:end.map(scan))
    }
}

struct RotorPanel: View {
    @ObservedObject var document: SceneDocument
    let rig: CompoundMotion
    @State private var selected: Set<Int>
    @State private var geometry: RotorClearance?
    @State private var error: String?
    @State private var gap = 2.0
    @State private var growth = 0.0
    @State private var end = 90.0

    init(document: SceneDocument, rig: CompoundMotion) {
        self.document = document
        self.rig = rig
        _selected = State(initialValue:Set(RotorClearance.candidates(rig)))
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Label("Rotor Clearance",systemImage:"fanblades").font(.title3.bold())
                Spacer()
                Menu("\(selected.count) shafts") {
                    ForEach(RotorClearance.candidates(rig),id:\.self) { i in
                        Toggle("\(i) · \(rig.joints[i].name)",isOn:Binding(get:{ selected.contains(i) },set:{ on in
                            if on { selected.insert(i) } else { selected.remove(i) }
                        }))
                    }
                }.fixedSize()
            }
            if let geometry, let state = document.compoundState {
                controls
                let result = Result { try geometry.check(steer:state.steering,pitch:state.pitch,gap:gap,growth:growth,to:end) }
                switch result {
                case .success(let report): readings(report,state)
                case .failure(let issue): Text(issue.localizedDescription)
                }
            } else if let error { Text(error).fixedSize(horizontal:false,vertical:true) }
            else { ProgressView("Measuring shaft members…") }
        }
        .padding(16).frame(width:440)
        .task(id:selected) {
            geometry = nil
            error = nil
            let ids = selected.sorted(), part = document.part
            let result = await Task.detached(priority:.userInitiated) {
                Result { try RotorClearance(part:part,indices:ids) }
            }.value
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let layout): geometry = layout
            case .failure(let problem): error = problem.localizedDescription
            }
        }
    }

    private var controls: some View {
        HStack(spacing:12) {
            field("Keep clear · mm",$gap)
            field("Add to radius · mm",$growth)
            field("Scan to · °",$end)
        }
    }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        VStack(alignment:.leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField(title,value:value,format:.number.grouping(.never)).monospacedDigit()
        }
    }

    @ViewBuilder private func readings(_ report: RotorClearance.Report, _ state: CompoundControls) -> some View {
        let r = report.current
        let pair = r.closest
        let a = rig.joints[pair.first].name, b = rig.joints[pair.second].name
        RotorMap(report:report).frame(height:196).clipShape(RoundedRectangle(cornerRadius:12))
            .accessibilityLabel("Full turn envelopes. Nearest pair \(a) and \(b).")
        HStack {
            Label(r.clear ? "Above target" : "Check spacing",systemImage:r.clear ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(r.clear ? Color.accentColor : Color.orange)
            Spacer()
            Text(String(format:"%.2f mm gap",pair.gapMM)).monospacedDigit().bold()
        }
        Text("\(pair.first) · \(a)   /   \(pair.second) · \(b)").font(.callout)
        if let allowance = r.extraRadiusMM {
            Text(String(format:"Uniform radius margin   %+.2f mm",allowance)).monospacedDigit()
        }
        Divider()
        HStack {
            Text("Steer")
            Slider(value:Binding(get:{state.steering},set:{ move($0,state) }),in:-180...180)
                .accessibilityLabel("Steering angle")
            TextField("Steer",value:Binding(get:{state.steering},set:{
                if (-180...180).contains($0) { move($0,state) }
            }),format:.number.precision(.fractionLength(0...3))).frame(width:68).monospacedDigit()
            Text("°")
        }
        if let sweep = report.sweep {
            HStack {
                if let limit = sweep.limitingPose {
                    let title = sweep.status == "limit" ? "At limit" : "Unresolved"
                    VStack(alignment:.leading,spacing:2) {
                        Text("\(title) at \(String(format:"%.3f°",limit.steerDegrees))").font(.callout.bold())
                        Text("Shafts \(limit.closest.first) and \(limit.closest.second)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Show") { move(limit.steerDegrees,state) }
                } else {
                    Text("Clear through \(sweep.endDegrees.formatted())°").bold()
                    Spacer()
                }
                Button("End") { move(sweep.endDegrees,state) }
                    .help("Preview the requested endpoint, including beyond a spacing limit.")
                Button("Home") { move(0,state) }
            }
        }
        ParkedRotorCheck(document:document, shafts:selected, channels:state.channels)
            .id(ParkedRotorCheck.Key(shafts:selected,channels:state.channels,evaluation:document.part.evaluationID))
            .disabled(growth != 0)
            .id(growth == 0)
        Text(growth == 0 ? "Full-turn mesh envelopes flag possible contact. Check solids tests this angle against other groups, including hidden parts. Touching is allowed." :
             "Radius growth affects envelopes only. Set growth to zero to check the actual solids.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
    }

    private func move(_ degrees: Double, _ state: CompoundControls) {
        var next = state
        next.steering = degrees
        next.playing = false
        document.showCompound(next)
    }
}

private struct RotorMap: View {
    let report: RotorClearance.Report

    var body: some View {
        Canvas { context,size in
            let axis = report.axis
            let up = abs(axis.y) < 0.95 ? SIMD3<Double>(0,1,0) : SIMD3<Double>(0,0,1)
            let x = simd_normalize(simd_cross(up,axis)), y = simd_cross(axis,x)
            let r = report.current
            let discs = r.discs
            let centers = discs.map { SIMD2(simd_dot(x,$0.centerMM),-simd_dot(y,$0.centerMM)) }
            var low = centers[0], high = low
            for i in discs.indices {
                low = simd_min(low,centers[i]-discs[i].radiusMM)
                high = simd_max(high,centers[i]+discs[i].radiusMM)
            }
            let scale = min((size.width-26)/(high.x-low.x),(size.height-26)/(high.y-low.y))
            let points = centers.map { p in
                CGPoint(x:size.width/2+(p.x-(low.x+high.x)/2)*scale,y:size.height/2+(p.y-(low.y+high.y)/2)*scale)
            }
            let warn = Set(r.pairs.filter { $0.gapMM <= report.clearanceMM }.flatMap { [$0.first,$0.second] })
            for i in discs.indices {
                let d = discs[i], p = points[i], radius = d.radiusMM*scale
                let color = warn.contains(d.joint) ? Color.orange : Color.mint
                let path = Path(ellipseIn:CGRect(x:p.x-radius,y:p.y-radius,width:radius*2,height:radius*2))
                context.fill(path,with:.color(color.opacity(0.13)))
                context.stroke(path,with:.color(color),lineWidth:1.4)
            }
            var line = Path()
            for (i,d) in discs.enumerated() where d.joint == r.closest.first || d.joint == r.closest.second {
                if line.isEmpty { line.move(to:points[i]) } else { line.addLine(to:points[i]) }
            }
            context.stroke(line,with:.color(.white.opacity(0.68)),style:StrokeStyle(lineWidth:1,dash:[3,4]))
            for i in discs.indices {
                let p = points[i]
                context.fill(Path(ellipseIn:CGRect(x:p.x-12,y:p.y-12,width:24,height:24)),with:.color(.white))
                context.draw(Text("\(discs[i].joint)").font(.caption.bold()).foregroundColor(.black),at:p)
            }
        }.background(Color(red:0.04,green:0.095,blue:0.15))
    }
}

private struct ParkedRotorCheck: View {
    struct Key: Hashable {
        let shafts: Set<Int>
        let channels: SIMD3<Double>
        let evaluation: UUID
    }

    let document: SceneDocument
    let shafts: Set<Int>
    let channels: SIMD3<Double>
    @State private var checking = false
    @State private var message: String?
    @State private var passed = false

    var body: some View {
        HStack {
            Button("Check solids") { checking = true }.disabled(checking)
            if checking { ProgressView().controlSize(.small) }
            else if let message {
                Text(message).font(.callout).foregroundStyle(passed ? Color.primary : Color.orange)
                    .fixedSize(horizontal:false,vertical:true)
            } else { Text("Drive \(channels.x.formatted(.number.precision(.fractionLength(0...2))))°").foregroundStyle(.secondary) }
        }.task(id:checking) {
            guard checking else { return }
            defer { checking = false }
            let part = document.part
            do {
                let survey = try await AssemblyInterference.jointSurvey(in:part,joints:shafts,channels:channels,using:document.geometry)
                try Task.checkCancellation()
                passed = survey.report.isComplete && !survey.report.hasViolation
                if let hit = survey.report.overlaps.max(by: { $0.volume < $1.volume }) {
                    let names = part.package.manifest.bodies
                    let a = names.first { $0.id == hit.firstBodyID }?.name ?? "Part"
                    let b = names.first { $0.id == hit.secondBodyID }?.name ?? "Part"
                    let note = survey.report.isComplete ? "" : "Incomplete check · "
                    message = "\(note)\(a) and \(b) overlap by \(hit.volume.formatted(.number.precision(.significantDigits(3)))) mm³"
                } else { message = passed ? "No overlap at this pose" : "Incomplete check" }
            } catch { passed = false; message = error.localizedDescription }
        }
    }
}
