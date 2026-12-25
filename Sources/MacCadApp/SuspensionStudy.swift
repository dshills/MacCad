import Foundation
import SwiftUI
import MacCadCore
import MacCadSketch
import simd

struct SuspensionControls: Equatable {
    var positive = 0.0, negative = 0.0, rack = 0.0, speed = 0.0
    var playing = false
    var staged = false
    func solve(_ study: SuspensionStudy) throws -> SuspensionStudy.Pose {
        try study.pose(positive:positive,negative:negative,rack:rack,speed:speed)
    }
    /// Resume an interrupted cycle in place. After a manual move, start from the +X wheel.
    static func cyclePhase(from phase:Double,travel:Double,extent:Double) -> Double {
        abs(extent*sin(phase)-travel) < 1e-6 ? phase : asin(min(1,max(-1,travel/extent)))
    }
    static func cyclePhase(_ phase:Double,after seconds:Double) -> Double { phase+min(0.15,seconds)*0.043/0.033 }
}

extension SceneDocument {
    func closeSuspension() {
        suspensionPose = [:]
        suspensionSweep = []
        suspensionMarkers = nil
        suspensionOpen = false
        suspensionControls = .init()
        suspensionDraft = nil
    }
    func openSuspension() {
        guard canStartFeature else { return }
        suspensionControls = .init()
        suspensionOpen = true
    }
    func checkBindings(_ study: SuspensionStudy) throws {
        guard study.bindings.allSatisfy({ binding in
            binding.bodies.allSatisfy { part.active[$0].flatMap(part.assembledBody) != nil }
        }) else {
            throw MCPFailure("A suspension body is unavailable. Replace or remove its assignment in Setup.")
        }
    }
    func saveSuspension(_ study: SuspensionStudy?, revision:UInt64, preview:Bool = false) async throws {
        if let study { try study.validate(); try checkBindings(study) }
        var package = part.package
        package.manifest.suspension = study
        _ = try await evaluateMCPModel(at:revision,preview:preview) { try await $0.prepare(package) }
    }

    /// Evaluation needs the inspector closed. Reopen it with the unsaved draft if the save fails.
    func commitSuspension(_ study: SuspensionStudy?, draft: SuspensionStudy, revision: UInt64) async throws {
        guard suspensionOpen else { return }
        guard !saving else { throw MCPFailure("Finish saving the file before saving the study.") }
        var controls = suspensionControls
        let pose = suspensionPose, markers = suspensionMarkers, sweep = suspensionSweep
        closeSuspension()
        do { try await saveSuspension(study,revision:revision) }
        catch {
            if canStartFeature {
                openSuspension()
                suspensionDraft = draft
                controls.playing = false
                suspensionControls = controls
                suspensionPose = pose
                suspensionMarkers = markers
                suspensionSweep = sweep
            }
            throw error
        }
    }

    private func suspensionBodies(_ pair:[CADID]) throws -> (EvaluatedBody, EvaluatedBody) {
        guard pair.count == 2, pair[0] != pair[1],
              let a = part.active[pair[0]].flatMap(part.assembledBody),
              let b = part.active[pair[1]].flatMap(part.assembledBody) else {
            throw MCPFailure("Choose two distinct active bodies.")
        }
        return (a,b)
    }

    func suspensionClearance(_ pair:[CADID], pose:SuspensionStudy.Pose) async throws -> BodyClearance {
        let (a,b) = try suspensionBodies(pair)
        return try await geometry.clearance(between:a,and:b,in:pose.motion)
    }

    /// The viewport stays live while measuring. Reject a gap once its pose is no longer shown.
    func measureSuspension(_ pair:[CADID], pose:SuspensionStudy.Pose, at controls:SuspensionControls) async throws -> BodyClearance {
        let evaluation = part.evaluationID
        let reading = try await suspensionClearance(pair,pose:pose)
        guard controls == suspensionControls, evaluation == part.evaluationID else {
            throw MCPFailure("The suspension moved during the measurement. Measure again.")
        }
        return reading
    }

    func sweepPair(_ pair:[CADID], study:SuspensionStudy, travel:Double, rack:Double,
                   count:Int, clearance:Double, budget:Int) async throws -> SuspensionStudy.ContinuousClearance {
        try checkBindings(study)
        let (a,b) = try suspensionBodies(pair)
        let evaluation = part.evaluationID
        let report = try await study.continuousClearance(between:a,and:b,using:geometry,travel:travel,rack:rack,
                                                          count:count,clearanceMM:clearance,budget:budget)
        guard evaluation == part.evaluationID else { throw MCPFailure("The assembly changed. Repeat the clearance check.") }
        return report
    }
}

extension MacCadMCP {
    static let suspensionTool: Tool = {
        let point = uniformObject(SuspensionStudy.Hardpoints.controls.map(\.0), type: spatialPoint, requiring: [])
        let setup = modelingObject(["tireRadius": number, "tireWidth": number, "chassisHalfWidth": number,
            "wheelbaseMM": number, "cgHeightMM": number, "frontBrakePercent": number,
            "springNPerMM": number, "preloadN": number, "dampingNsPerMM": number,
            "obstacleCenter": spatialPoint, "obstacleRadius": number, "minimumGap": number], requiring: [])
        let bodies = array(string, min: 1)
        let binding = modelingObject(["side": ["type": "integer", "enum": [-1, 1]] as Object,
                                      "member": choice(SuspensionStudy.Member.self), "bodies": bodies],
                                     requiring: ["side", "member", "bodies"])
        return tool("suspension","""
            Solve a mirrored double wishbone with rack, pushrod, rocker and spring damper. Millimeters, X lateral, Y aft, Z up.
            Inspect saved study or use defaults. Supply partial points or setup for +X, full bindings to replace assignments.
            Save or clear persists the study, preview validates without committing. Pose or show with positive and negative wheel
            travel (positive bump for either side), rack translation and speed (wheel mm/s). Show/play uses saved settings and
            opens the live inspector. Close to restore the design. Optional pair of body IDs measures exact solid gap at a pose
            or at 3–41 samples with sweep, reporting the worst sample and any overlap volume.
            Continuous checks a solid pair across ±travel at fixed rack. Interpolate lower-arm angles between 3–41
            wheel height keys (count), closing each linkage on its neutral branch. Supply clearanceMM (default 0)
            and budget (3–1000 exact probes, default 150). Status clear proves separation, contact means gap at or
            below threshold, unresolved means do not assume safe. Hit travelMM is the key coordinate, positiveMM and
            negativeMM give actual wheel heights relative to neutral. ClosestProbe is an observation, not a minimum.
            Sweep ±travel at fixed rack for count samples. Optimize an odd grid of divisions over rack ±rangeY and ±rangeZ,
            returning keep best by peak absolute toe change. Minimum gap is sampled tire cylinder to lateral chassis planes
            and optional mirrored sphere. Each tieRod follows the rack, tieRodOuter follows the steering arm.
            Hardpoint edits do not resize solids. Use rebase on save after matching the neutral solids to the new points.
            Pose returns geometry with contact patches, roll center, height above the road and side-view anti-dive.
            Sweep returns axleGeometry in sample order. Undefined intersections omit the corresponding fields.
            Setup defaults to 3200 mm wheelbase, 320 mm CG height, 58 percent front braking with outboard brakes.
            Compare named candidate points or spring settings over comparison.racks (default [0]) and odd sweep count.
            Goals bound both sides at all samples. Score sums each target's largest absolute deviation divided by scale.
            Returns ranked extremes, score and disqualifying violations, including Baseline. Trails toggles paths on show/play.
            """, ["revision": integer, "action": choice(["inspect", "defaults", "save", "clear", "pose", "sweep", "continuous", "optimize", "compare", "show", "play", "close"]),
                  "points": point, "setup": setup, "bindings": array(binding, max: 2 * SuspensionStudy.Member.allCases.count),
                  "clearObstacle": boolean, "preview": boolean, "rebase": boolean,
                  "positive": number, "negative": number, "rack": number, "speed": number, "pair": bodies,
                  "travel": number, "count": integer, "rangeY": number, "rangeZ": number, "divisions": integer, "keep": integer,
                  "clearanceMM": number, "budget": integer, "comparison": comparisonSchema(point), "trails": boolean],
            requiring: ["revision", "action"])
    }()

    private func requireSuspensionRevision(_ args:Arguments, in doc:SceneDocument) throws {
        if !doc.suspensionOpen { return try requireRevision(args,in:doc) }
        let revision: UInt64 = try args.required("revision")
        guard revision == doc.part.package.manifest.revision, !doc.saving else {
            throw MCPFailure("Read the current revision and finish saving before continuing.")
        }
    }

    func suspension(_ args:Arguments, in doc:SceneDocument) async throws -> Object {
        try requireSuspensionRevision(args,in:doc)
        let action:String = try args.required("action")
        let manifest = doc.part.package.manifest, revision = manifest.revision
        var study = action == "defaults" ? SuspensionStudy() : manifest.suspension ?? SuspensionStudy()
        let editing = ["points","setup","bindings","clearObstacle"].contains { args.values[$0] != nil }
        let allowed = ["save","pose","sweep","continuous","optimize"]
        if action != "continuous", args.values["budget"] != nil || args.values["clearanceMM"] != nil {
            throw MCPFailure("Use budget and clearanceMM with continuous.")
        }
        if args.values["comparison"] != nil && action != "compare" { throw MCPFailure("Use comparison with compare.") }
        if args.values["trails"] != nil && !["show","play"].contains(action) { throw MCPFailure("Set trails with show or play.") }
        guard !editing || allowed.contains(action) else { throw MCPFailure("Save hardpoint and body changes before playback.") }
        guard ["save","clear"].contains(action) || args.values["preview"] == nil else { throw MCPFailure("Preview applies to save and clear.") }
        if args.values["pair"] != nil && !["pose","sweep","continuous"].contains(action) { throw MCPFailure("Use pair with pose, sweep or continuous.") }
        if ["show","play","close"].contains(action), doc.suspensionControls.staged {
            throw MCPFailure("Save or revert the changes in the open suspension inspector first.")
        }
        let rebase = try args.optional("rebase") ?? false
        guard !rebase || action == "save" else { throw MCPFailure("Use rebase only with save.") }
        let before = study.points
        if args.values["points"] != nil {
            let patch = Arguments(values:try args.object("points"))
            for (key,path) in SuspensionStudy.Hardpoints.controls where patch.values[key] != nil {
                study.points[keyPath:path] = try patch.required(key)
            }
        }
        if args.values["setup"] != nil {
            let fields = (try json(study.setup) as? Object) ?? [:]
            study.setup = try Arguments.decode(fields.merging(try args.object("setup")) { _,new in new })
        }
        if try args.optional("clearObstacle") ?? false {
            study.setup.obstacleCenter = nil
            study.setup.obstacleRadius = 0
        }
        if let bindings:[SuspensionStudy.Binding] = try args.optional("bindings") { study.bindings = bindings }
        if !study.bindings.isEmpty && before != study.points && manifest.suspension?.bindings.isEmpty == false {
            study.authored = study.authored ?? before
        }
        if rebase || study.bindings.isEmpty || study.authored == study.points { study.authored = nil }
        var result:Object = ["revision":revision,"tieRodLengthChangeMM":study.tieRodLengthChangeMM,"configured":manifest.suspension != nil,"study":try json(study),
                             "active":doc.suspensionOpen,"playing":doc.suspensionControls.playing]
        let controls = SuspensionControls(positive:try args.optional("positive") ?? 0,negative:try args.optional("negative") ?? 0,
                                          rack:try args.optional("rack") ?? 0,speed:try args.optional("speed") ?? 0,
                                          playing:action == "play")
        switch action {
        case "compare":
            guard args.values["rack"] == nil else { throw MCPFailure("Pass steering positions in comparison.racks.") }
            result["ranked"] = try await compareAxle(args, study: study)
            result["clearanceScope"] = "Sampled tire envelope to chassis sides and optional sphere"
        case "inspect","defaults":
            result["trails"] = doc.suspensionShowsTrails
            result["unavailable"] = study.members.subtracting(doc.part.assembledBodies.map(\.id)).map(\.description).sorted()
        case "save","clear":
            guard doc.canStartFeature else { throw MCPFailure("Close the active editor before saving a suspension study.") }
            let preview = try args.optional("preview") ?? false
            if action == "save" || manifest.suspension != nil {
                try await doc.saveSuspension(action == "clear" ? nil : study,revision:revision,preview:preview)
            }
            result["revision"] = doc.part.package.manifest.revision
            result["preview"] = preview
            result["configured"] = doc.part.package.manifest.suspension != nil
            if action == "clear" { result.removeValue(forKey:"study") }
        case "pose","show","play":
            let pose = try controls.solve(study)
            if action != "pose" {
                guard doc.canStartFeature || doc.suspensionOpen else { throw MCPFailure("Finish the active operation before playback.") }
                guard abs(controls.positive)<=50, abs(controls.negative)<=50, abs(controls.rack)<=35 else {
                    throw MCPFailure("Use ±50 mm wheel and ±35 mm rack travel in the inspector.")
                }
                try doc.checkBindings(study)
                if pose.minimumGap < study.setup.minimumGap { throw MCPFailure("The tire envelope is below its minimum gap.") }
                let trails: Bool = try args.optional("trails") ?? doc.suspensionShowsTrails
                if !doc.suspensionOpen { doc.openSuspension() }
                doc.suspensionShowsTrails = trails
                result["trails"] = trails
                doc.suspensionControls = controls
                doc.suspensionPose = pose.motion
                result["active"] = true
                result["playing"] = controls.playing
            }
            result["geometry"] = try json(pose.geometry)
            result["positive"] = try json(pose.positive)
            result["negative"] = try json(pose.negative)
            result["poses"] = pose.motion.keys.sorted().compactMap { id -> Object? in
                guard let m = pose.motion[id] else { return nil }
                return ["body":id.description,"pivot":vector(m.pivot),"axis":vector(m.axis),
                        "radians":m.angle,"translation":vector(m.translation)]
            }
            if let pair:[CADID] = try args.optional("pair") {
                try doc.checkBindings(study)
                let measurement = try await doc.suspensionClearance(pair,pose:pose)
                result["pairGapMM"] = measurement.distance
                result["pairOverlapMM3"] = measurement.overlapVolume
            }
        case "close":
            if doc.suspensionOpen { doc.closeSuspension() }
            result["active"] = false
            result["playing"] = false
        case "continuous":
            let pair:[CADID] = try args.required("pair")
            let report = try await doc.sweepPair(pair,study:study,travel:args.optional("travel") ?? 25,rack:controls.rack,
                                                 count:args.optional("count") ?? 21,clearance:args.optional("clearanceMM") ?? 0,
                                                 budget:args.optional("budget") ?? 150)
            result["continuous"] = try json(report)
        case "sweep","optimize":
            let travel:Double = try args.optional("travel") ?? 25, count:Int = try args.optional("count") ?? 21
            result["clearanceScope"] = "Sampled tire envelope to chassis sides and optional sphere"
            if action == "sweep" {
                let samples = try study.sweep(travel:travel,rack:controls.rack,count:count,speed:controls.speed)
                result["samples"] = try json(samples)
                result["axleGeometry"] = try json(samples.map { study.axleGeometry($0.positive, $0.negative) })
                result["minimumGapMM"] = samples.map { min($0.positive.tireGapMM,$0.negative.tireGapMM) }.min()
                if let pair:[CADID] = try args.optional("pair") {
                    guard count <= 41 else { throw MCPFailure("Use at most 41 samples for solid pair clearance.") }
                    try doc.checkBindings(study)
                    var measured=[Object]()
                    var gap=Double.infinity, volume=0.0, worst=0
                    for sample in samples {
                        try Task.checkCancellation()
                        let z=sample.positive.travelMM
                        let pose=try study.pose(positive:z,negative:z,rack:controls.rack)
                        let value=try await doc.suspensionClearance(pair,pose:pose)
                        try requireSuspensionRevision(args,in:doc)
                        measured.append(["travelMM":z,"gapMM":value.distance,"overlapMM3":value.overlapVolume])
                        if value.distance < gap || (value.distance == gap && value.overlapVolume > volume) {
                            gap=value.distance; volume=value.overlapVolume; worst=measured.count-1
                        }
                    }
                    result["pairClearance"] = ["samples":measured,"worst":measured[worst],
                        "minimumGapMM":gap,"continuous":false,"bodyIDs":pair.map(\.description)] as Object
                }
            } else {
                let y: Double = try args.optional("rangeY") ?? 15, z: Double = try args.optional("rangeZ") ?? 15
                let n: Int = try args.optional("divisions") ?? 7, k: Int = try args.optional("keep") ?? 5
                result["search"] = try json(try await Self.runDetached { [study] in
                    try study.optimize(travel: travel, rack: controls.rack, count: count, rangeY: y, rangeZ: z, divisions: n, keep: k)
                })
            }
        default: throw MCPFailure("Choose a suspension action.")
        }
        if action != "save", action != "clear" { try requireSuspensionRevision(args,in:doc) }
        return result
    }
}

private enum SuspensionMetric: String, CaseIterable {
    case toe = "Toe °", camber = "Camber °", caster = "Caster °", ratio = "Motion ratio"
    case gain = "Camber gain °/mm", wheelRate = "Wheel rate N/mm"
    case spring = "Spring N", load = "Wheel force N", gap = "Tire gap mm", stroke = "Compression mm"
    func read(_ corner:SuspensionStudy.Corner) -> Double {
        switch self {
        case .toe: corner.toeDegrees
        case .camber: corner.camberDegrees
        case .caster: corner.casterDegrees
        case .ratio: corner.motionRatio
        case .gain: corner.camberGainDegreesPerMM
        case .wheelRate: corner.wheelRateNPerMM
        case .spring: corner.springN
        case .load: corner.wheelForceN
        case .gap: corner.tireGapMM
        case .stroke: corner.compressionMM
        }
    }
}
private struct SuspensionChart: View {
    let samples:[SuspensionStudy.Sample]
    let controls:SuspensionControls
    let metric:SuspensionMetric
    let extent:Double
    let scrub:(Double)->Void
    var body: some View {
        GeometryReader { proxy in
            Canvas { context, size in
                guard samples.count > 1 else { return }
                let values = samples.flatMap { [metric.read($0.positive),metric.read($0.negative)] }
                let lo = values.min() ?? 0, hi = values.max() ?? 1
                let spread = max(hi-lo,1e-6)
                func x(_ z:Double) -> CGFloat { (z/extent+1)*0.5*size.width }
                func y(_ value:Double) -> CGFloat { 19+(hi-value)/spread*(size.height-38) }
                for i in 1...3 {
                    let left = size.width * Double(i) / 4
                    context.strokeLine(.init(x: left, y: 0), .init(x: left, y: size.height), color: .white.opacity(i == 2 ? 0.26 : 0.12))
                }
                for plus in [false, true] {
                    let color: Color = plus ? .mint : .orange
                    let pts = samples.map { row -> CGPoint in
                        let s = plus ? row.positive : row.negative
                        return CGPoint(x: x(s.travelMM), y: y(metric.read(s)))
                    }
                    context.stroke(.polyline(pts), with: .color(color), style: StrokeStyle(lineWidth: 2, dash: plus ? [] : [4, 4]))
                    let loc = x(plus ? controls.positive : controls.negative)
                    context.fill(Path(CGRect(x: loc - 0.75, y: 0, width: 1.5, height: size.height)), with: .color(color.opacity(0.9)))
                }
                for (number,vertical) in [(hi,10.0),(lo,size.height-10)] {
                    let label = Text(String(format:"%.3f",number)).font(.caption.monospacedDigit()).foregroundColor(.white)
                    context.draw(label,at:CGPoint(x:7,y:vertical),anchor:.leading)
                }
            }.background(Color(red:0.046,green:0.083,blue:0.119)).clipShape(RoundedRectangle(cornerRadius:9))
                .contentShape(Rectangle()).gesture(DragGesture(minimumDistance:0).onChanged { v in
                    scrub(extent*(2*min(1,max(0,v.location.x/max(proxy.size.width,1)))-1))
                })
        }.frame(height:126)
        .accessibilityLabel("Both wheels over plus and minus \(extent) millimeters. Use the travel sliders to scrub.")
    }
}

struct SuspensionInspector: View {
    @ObservedObject var document:SceneDocument
    @State private var study:SuspensionStudy
    @State private var tab = 0
    @State private var selected = 0
    @State private var member = SuspensionStudy.Member.lower
    @State private var side = 1
    @State private var metric = SuspensionMetric.camber
    @State private var extent = 25.0
    @State private var rangeY = 15.0
    @State private var rangeZ = 15.0
    @State private var retainedRack:SIMD3<Double>?
    @State private var results:SuspensionStudy.Search?
    @State private var selectedBody:CADID?
    @State private var first:CADID?
    @State private var second:CADID?
    @State private var measured = ""
    @State private var clearanceMM = 0.0
    @State private var budget = 150
    @State private var keyCount = 21
    @State private var hit: SuspensionStudy.ContactProbe?
    @State private var sweepTask: Task<Void, Never>?
    @State private var error = ""
    @State private var phase = 0.0
    @State private var sweep = [SuspensionStudy.Sample]()
    @State private var current:SuspensionStudy.Pose?
    @State private var stop = true
    @State private var restoring = false
    @State private var busy = false
    @State private var bind = false
    @State private var exact = false
    @State private var spring = false
    private let revision:UInt64
    init(document:SceneDocument) {
        self.document = document
        let manifest = document.part.package.manifest
        revision = manifest.revision
        _study = State(initialValue:document.suspensionDraft ?? manifest.suspension ?? .init())
    }
    private var controls:SuspensionControls { document.suspensionControls }
    private var changed:Bool { study != document.part.package.manifest.suspension }
    private var points: [(String, WritableKeyPath<SuspensionStudy.Hardpoints,SIMD3<Double>>)] { SuspensionStudy.Hardpoints.controls }
    private var playing:Bool { document.suspensionControls.playing }

    var body: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Label("Suspension",systemImage:"waveform.path.ecg").font(.headline)
                Spacer()
                Button("Done") { document.closeSuspension() }
            }
            Picker("View",selection:$tab) {
                Text("Travel").tag(0)
                Text("Setup").tag(1)
                Text("Search").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            ScrollView {
                VStack(alignment:.leading,spacing:10) {
                    if !error.isEmpty { Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
                    if tab == 0 { travel }
                    if tab == 1 { setup }
                    if tab == 2 { search }
                }.frame(maxWidth:.infinity,alignment:.leading).padding(.trailing,4)
            }
            HStack {
                Button("Revert") { study=document.part.package.manifest.suspension ?? .init() }.disabled(!changed)
                Spacer()
                Button("Save Study") { save(study) }.buttonStyle(.borderedProminent).disabled(!changed || current == nil)
            }
        }
        .controlSize(.small).padding(12).disabled(busy)
        .overlay {
            if let sweepTask {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("Checking travel").font(.callout)
                    Button("Cancel") { sweepTask.cancel() }
                }.padding(12).background(.regularMaterial,in:RoundedRectangle(cornerRadius:10))
            }
        }
        .onDisappear { sweepTask?.cancel() }
        .onAppear { document.suspensionDraft=nil; refresh() }
        .onChange(of:study) { old,new in
            if old.points != new.points, old.bindings.isEmpty == false, new.authored == nil,
               new != document.part.package.manifest.suspension {
                study.authored = old.authored ?? old.points
                return
            }
            if new.authored != nil && (new.bindings.isEmpty || new.authored == new.points) {
                study.authored = nil
                return
            }
            document.suspensionControls.staged = new != (document.part.package.manifest.suspension ?? .init())
            let retain = retainedRack == new.points.rack
            retainedRack=nil
            refresh(retain:retain)
        }
        .onChange(of:extent) { _,_ in refresh() }
        .onChange(of:tab) { _,_ in document.suspensionControls.playing=false }
        .onChange(of:controls) { old,new in
            if restoring { restoring=false;return }
            if old.rack != new.rack || old.speed != new.speed { refresh(previous:old) }
            else if old != new { update(new,previous:old) }
        }
        .task(id:playing) {
            guard playing else { return }
            phase = SuspensionControls.cyclePhase(from:phase,travel:controls.positive,extent:extent)
            var last = ProcessInfo.processInfo.systemUptime
            while playing && document.suspensionOpen && !Task.isCancelled {
                do { try await Task.sleep(for:.milliseconds(33)) } catch { return }
                let now = ProcessInfo.processInfo.systemUptime
                phase = SuspensionControls.cyclePhase(phase,after:now-last)
                last = now
                var c=controls
                c.positive=extent*sin(phase)
                c.negative = -c.positive
                document.suspensionControls=c
            }
        }
    }
    private func update(_ input:SuspensionControls,previous:SuspensionControls? = nil) {
        measured=""; hit=nil
        do {
            let pose = try input.solve(study)
            if stop && pose.minimumGap < study.setup.minimumGap {
                throw MCPFailure("Tire envelope below the requested gap. Adjust the keep-out or turn off Stop.")
            }
            try document.checkBindings(study)
            current=pose
            document.suspensionMarkers=pose
            document.suspensionPose=pose.motion
            error=""
        } catch {
            self.error=error.localizedDescription
            if let previous {
                var last=previous
                last.playing=false
                if last != controls { restoring=true; document.suspensionControls=last }
            } else {
                current=nil
                document.suspensionControls.playing=false
                document.suspensionMarkers=nil
                document.suspensionPose=[:]
            }
        }
    }
    private func refresh(retain:Bool = false, previous:SuspensionControls? = nil) {
        if !retain { results=nil }
        update(controls,previous:previous)
        if restoring { return }
        do { sweep=try study.sweep(travel:extent,rack:controls.rack,count:41,speed:controls.speed) }
        catch { sweep=[];self.error=error.localizedDescription }
        document.suspensionSweep = sweep
    }
    private func save(_ draft:SuspensionStudy?) {
        do {
            if let draft { try draft.validate(); try document.checkBindings(draft) }
        } catch { self.error=error.localizedDescription;return }
        busy=true
        let edited=study
        Task { @MainActor in
            defer { busy=false }
            do { try await document.commitSuspension(draft,draft:edited,revision:revision) }
            catch { document.report(error) }
        }
    }
    private func slider(_ name:String,_ key:WritableKeyPath<SuspensionControls,Double>,_ range:ClosedRange<Double>) -> some View {
        let value = Binding<Double>(get:{controls[keyPath:key]},set:{ number in
            var c=controls
            c.playing=false
            c[keyPath:key]=number
            document.suspensionControls=c
        })
        return HStack {
            Text(name).frame(width:52,alignment:.leading)
            Slider(value:value,in:range).accessibilityLabel(name)
            Text(String(format:"%.1f",value.wrappedValue)).monospacedDigit().frame(width:44,alignment:.trailing)
        }
    }
    private func row(_ name:String,_ pose:SuspensionStudy.Pose,_ key:KeyPath<SuspensionStudy.Corner,Double>) -> some View {
        HStack {
            Text(name)
            Spacer()
            Text(String(format:"%.3f",pose.positive[keyPath:key])).foregroundStyle(Color.mint).frame(width:68,alignment:.trailing)
            Text(String(format:"%.3f",pose.negative[keyPath:key])).foregroundStyle(Color.orange).frame(width:68,alignment:.trailing)
        }.font(.caption.monospacedDigit())
    }

    @ViewBuilder private var travel:some View {
        HStack {
            Button { document.suspensionControls.playing.toggle() } label:{
                Label(playing ? "Pause" : "Cycle",systemImage:playing ? "pause.fill":"play.fill")
            }
            Button("Reset") { document.suspensionControls = .init(staged:controls.staged) }
            Spacer()
            Toggle("Trails",isOn:$document.suspensionShowsTrails)
                .help("Show the wheel, steering arm, rocker and damper paths through the travel range")
            Toggle("Stop",isOn:$stop).onChange(of:stop) { _,_ in refresh() }.help("Stop at a sampled tire envelope shortfall")
        }
        if study.bindings.isEmpty { Text("Use Setup to assign moving solids. These readings use the study hardpoints.").font(.caption) }
        else if !controls.staged {
            Text("Drag a wheel in the model to move one side.").font(.caption).foregroundStyle(.secondary)
        }
        if study.authored != nil {
            Text(String(format:"Neutral rod Δ %+.3f mm · Solids stay rigid",study.tieRodLengthChangeMM)).font(.caption)
        }
        slider("+X mm", \.positive, -50...50)
        slider("−X mm", \.negative, -50...50)
        slider("Rack", \.rack, -35...35)
        CasePicker("Graph", selection: $metric, label: \.rawValue)
        if !sweep.isEmpty {
            SuspensionChart(samples: sweep, controls: controls, metric: metric, extent: extent) { value in
                var c = controls; c.playing = false; c.positive = value; c.negative = value
                document.suspensionControls = c
            }
            HStack { Text("−\(Int(extent)) mm"); Spacer(); Text("Drag for heave"); Spacer(); Text("+\(Int(extent)) mm") }
                .font(.caption).foregroundStyle(.secondary)
        }
        if let p = current {
            HStack {
                Text("Wheel").font(.headline); Spacer()
                Text("+X").foregroundStyle(Color.mint)
                Text("−X").foregroundStyle(Color.orange).frame(width: 68, alignment: .trailing)
            }
            ForEach(Self.cornerRows, id: \.0) { label, key in row(label, p, key) }
            geometryReadout(p.geometry)
        }
        Text("Gap uses a tire cylinder against chassis sides and optional sphere at each sampled pose.").font(.caption).foregroundStyle(.secondary)
        DisclosureGroup("Measure solids at this pose",isExpanded:$exact) {
            bodyPicker("First", $first)
            bodyPicker("Second", $second)
            Button("Measure") {
                hit = nil
                guard let first,let second,let current else { return }
                busy=true
                let start=controls
                Task { @MainActor in
                    defer { busy=false }
                    do {
                        let reading=try await document.measureSuspension([first,second],pose:current,at:start)
                        measured=String(format:"Gap %.3f mm · Overlap %.3f mm³",reading.distance,reading.overlapVolume)
                    } catch { self.error=error.localizedDescription }
                }
            }.disabled(playing || first == nil || second == nil || first == second || current == nil)
            Divider()
            continuousPanel
            Text(measured).font(.caption).textSelection(.enabled)
        }
    }

    private func geometryReadout(_ g: SuspensionStudy.AxleGeometry) -> some View {
        func value(_ v: Double?) -> String { v.map { String(format:"%.2f", abs($0) < 0.005 ? 0 : $0) } ?? "—" }
        return VStack(alignment: .leading, spacing: 6) {
            Label("Roll center", systemImage: "scope").font(.headline)
            HStack { Text("Height above road"); Spacer(); Text(value(g.rollHeightMM) + " mm") }
            HStack { Text("Lateral offset"); Spacer(); Text(value(g.rollCenter?.x) + " mm") }
            HStack {
                Text("Anti-dive %")
                Spacer()
                Text(value(g.positiveAntiDivePercent)).foregroundStyle(Color.mint)
                Text(value(g.negativeAntiDivePercent)).foregroundStyle(Color.orange).frame(width:68,alignment:.trailing)
            }
            Text("Trails show the roll center and relative wheel loads. A dash means the projection is undefined.")
                .foregroundStyle(.secondary)
        }.font(.caption.monospacedDigit()).padding(9)
         .background(Color.accentColor.opacity(0.08),in:RoundedRectangle(cornerRadius:8))
    }

    private var continuousPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Continuous clearance", systemImage:"waveform.path").font(.headline)
            Text("Check both solids as the lower arms rotate between wheel height keys. Steering stays fixed.")
                .font(.caption).foregroundStyle(.secondary)
            field("Threshold mm", $clearanceMM)
            Stepper("Travel ±\(Int(extent)) mm",value:$extent,in:5...50,step:5)
            Stepper("Keys  \(keyCount)", value:$keyCount, in:3...41, step:2)
            Stepper("Probe budget  \(budget)",value:$budget,in:50...1000,step:50)
            Button("Check full travel") {
                guard let first, let second else { return }
                busy = true
                measured = ""
                hit = nil
                sweepTask = Task { @MainActor in
                    defer { busy = false; sweepTask = nil }
                    do {
                        let report = try await document.sweepPair([first,second],study:study,travel:extent,rack:controls.rack,
                                                                  count:keyCount,clearance:clearanceMM,budget:budget)
                        try Task.checkCancellation()
                        let info = "\(report.probes) probes · \(report.certifiedIntervals) intervals cleared"
                        if let point = report.hit {
                            hit = point
                            measured = String(format:"Threshold reached by %+.4f mm · %.5f mm gap · %.4f mm³ overlap\n",
                                              point.travelMM, point.gapMM, point.overlapMM3) + info
                        } else if report.status == .clear {
                            measured = "Clear throughout · " + info
                        } else {
                            measured = "Unresolved · " + info + "\n" + (report.reason ?? "")
                        }
                        error = ""
                    } catch is CancellationError { measured = "Canceled" }
                    catch { self.error=error.localizedDescription }
                }
            }.disabled(playing || first == nil || second == nil || first == second || current == nil)
            if let hit {
                Button("Show threshold pose") {
                    stop = false
                    var c = controls
                    c.positive = hit.positiveMM
                    c.negative = hit.negativeMM
                    document.suspensionControls = c
                }.help("Move to the observed clearance shortfall with tire Stop off.")
            }
        }
        .onChange(of: clearanceMM) { _,_ in measured=""; hit=nil }
        .onChange(of: keyCount) { _,_ in measured=""; hit=nil }
        .onChange(of: budget) { _,_ in measured=""; hit=nil }
    }

    private func bodyPicker(_ name:String,_ selection:Binding<CADID?>) -> some View {
        let labels = document.bodyDisplayNames
        return Picker(name,selection:selection) {
            Text("Choose a body").tag(CADID?.none)
            ForEach(document.part.package.manifest.bodies,id:\.id) { body in
                Text(labels.label(for:body.id)).tag(Optional(body.id))
            }
        }.onChange(of:selection.wrappedValue) { _,_ in measured=""; hit=nil }
    }
    private static let cornerRows: [(String, KeyPath<SuspensionStudy.Corner, Double>)] = [
        ("Toe °", \.toeDegrees), ("Camber °", \.camberDegrees), ("Caster °", \.casterDegrees),
        ("Ratio", \.motionRatio), ("Gain °/mm", \.camberGainDegreesPerMM), ("Rate N/mm", \.wheelRateNPerMM),
        ("Stroke mm", \.compressionMM), ("Spring N", \.springN), ("Wheel N", \.wheelForceN), ("Tire gap mm", \.tireGapMM)
    ]

    private func field(_ name: String, _ value: Binding<Double>) -> some View {
        LabeledContent(name) { DecimalTextField(title: name, value: value, width: 82).labelsHidden() }
    }
    private func xyz(_ value: Binding<SIMD3<Double>>) -> some View {
        HStack {
            ForEach(0..<3, id: \.self) { i in
                VStack(alignment: .leading) {
                    Text(["X", "Y", "Z"][i]).font(.caption).foregroundStyle(.secondary)
                    DecimalTextField(title: "mm", value: .map(value, get: { $0[i] }, set: { $0[i] = $1 }))
                }
            }
        }
    }
    private func detach(_ body: CADID) {
        var groups = study.bindings
        for i in groups.indices { groups[i].bodies.removeAll { $0 == body } }
        study.bindings = groups.filter { !$0.bodies.isEmpty }
    }

    @ViewBuilder private var setup: some View {
        Text("Double wishbone · mm").font(.headline)
        Text("X across, Y aft, Z up. The −X wheel mirrors these points. Edits change the study, leaving solid dimensions unchanged.")
            .font(.caption).foregroundStyle(.secondary)
        Picker("Hardpoint", selection: $selected) {
            ForEach(points.indices, id: \.self) { Text(points[$0].0).tag($0) }
        }
        xyz($study.points[dynamicMember: points[selected].1])
        if study.authored != nil {
            Button("Use current points as solid reference") { study.authored = nil }
            Text("Use after remodeling the solids at the revised hardpoints.").font(.caption).foregroundStyle(.secondary)
        }
        DisclosureGroup("Bodies · \(study.members.count)", isExpanded: $bind) {
            Picker("Side", selection: $side) { Text("+X").tag(1); Text("−X").tag(-1) }
            CasePicker("Member", selection: $member, label: \.rawValue)
            bodyPicker("Body", $selectedBody)
            Button("Assign to member") {
                guard let body = selectedBody else { return }
                detach(body)
                if let i = study.bindings.firstIndex(where: { $0.member == member && $0.side == side }) {
                    study.bindings[i].bodies.append(body)
                } else { study.bindings.append(.init(side: side, member: member, bodies: [body])) }
            }.disabled(selectedBody == nil)
            let ids = study.bindings.filter { $0.side == side && $0.member == member }.flatMap(\.bodies)
            ForEach(ids, id: \.self) { id in
                HStack {
                    Text(document.bodyDisplayNames.label(for: id)).font(.caption); Spacer()
                    Button { detach(id) } label: { Image(systemName: "minus.circle") }.help("Remove assignment")
                }
            }
        }
        DisclosureGroup("Spring and damper", isExpanded: $spring) {
            field("Spring N/mm", $study.setup.springNPerMM)
            field("Preload N", $study.setup.preloadN)
            field("Damping N·s/mm", $study.setup.dampingNsPerMM)
            field("Test speed mm/s", $document.suspensionControls.speed)
            Text("Positive speed means compression. Force is evaluated at the entered speed, independent of playback rate.").font(.caption)
        }
        DisclosureGroup("Vehicle and braking") {
            field("Wheelbase mm", .map($study.setup, get: \.wheelbase, set: { $0.wheelbaseMM = $1 }))
            field("CG height mm", .map($study.setup, get: \.cgHeight, set: { $0.cgHeightMM = $1 }))
            field("Front braking %", .map($study.setup, get: \.brakeShare, set: { $0.frontBrakePercent = $1 }))
            Text("Anti-dive assumes outboard front brakes. Wheel rate uses spring rate × motion ratio squared while compressed.")
                .font(.caption).foregroundStyle(.secondary)
        }
        Divider()
        Text("Tire envelope").font(.headline)
        field("Tire radius", $study.setup.tireRadius)
        field("Tire width", $study.setup.tireWidth)
        field("Chassis half-width", $study.setup.chassisHalfWidth)
        field("Minimum gap", $study.setup.minimumGap)
        Toggle("Keep-out sphere", isOn: .map($study.setup, get: { $0.obstacleCenter != nil }, set: {
            $0.obstacleCenter = $1 ? [580, 0, 360] : nil; $0.obstacleRadius = $1 ? 25 : 0
        }))
        if let center=Binding($study.setup.obstacleCenter) {
            xyz(center)
            field("Radius", $study.setup.obstacleRadius)
        }
        if document.part.package.manifest.suspension != nil {
            Button("Remove saved study",role:.destructive) { save(nil) }
        }
    }
    @ViewBuilder private var search:some View {
        Text("Minimize bump steer").font(.headline)
        Text("Rank rack hardpoints by the largest toe change on either wheel from ride height. Each candidate sets a new neutral tie-rod length.")
            .font(.caption).foregroundStyle(.secondary)
        Stepper("Travel  ±\(Int(extent)) mm",value:$extent,in:5...50,step:5)
        field("Rack ±Y mm",$rangeY)
        field("Rack ±Z mm",$rangeZ)
        Text(String(format:"Steering %.1f mm · gap ≥ %.2f mm",controls.rack,study.setup.minimumGap)).font(.caption.monospacedDigit())
        Button("Compare 49 candidates") {
            busy=true
            let input=study, y=rangeY, z=rangeZ, travel=extent, rack=controls.rack
            Task { @MainActor in
                defer { busy=false }
                do {
                    results = try await Task.detached(priority:.userInitiated) {
                        try input.optimize(travel:travel,rack:rack,rangeY:y,rangeZ:z)
                    }.value
                    error=""
                } catch { self.error=error.localizedDescription }
            }
        }.onChange(of:rangeY) { _,_ in results=nil }.onChange(of:rangeZ) { _,_ in results=nil }
        if let results {
            if let baseline=results.baseline {
                Button(String(format:"Baseline %.4f°",baseline.peakToeChangeDegrees)) {
                    if study.points.rack != baseline.rack { retainedRack=baseline.rack;study.points.rack=baseline.rack }
                    tab=0
                }.help("Restore the baseline rack in the study")
            }
            Text("\(results.unreachable) unreachable · \(results.clearanceRejected) shortfalls").font(.caption)
            ForEach(results.best.indices,id:\.self) { i in
                let candidate=results.best[i]
                Button {
                    if candidate.rack != study.points.rack { retainedRack=candidate.rack; study.points.rack=candidate.rack }
                    tab=0
                } label:{
                    HStack {
                        VStack(alignment:.leading) {
                            Text(String(format:"%d    Y %.1f   Z %.1f",i+1,candidate.rack.y,candidate.rack.z))
                            Text(String(format:"Gap %.2f mm",candidate.minimumGapMM)).font(.caption)
                        }
                        Spacer()
                        Text(String(format:"%.4f°",candidate.peakToeChangeDegrees)).monospacedDigit()
                    }
                }.help("Use this rack in the study")
            }
            Text("Select a result to preview. Save Study retains the hardpoints. Update neutral solids separately.").font(.caption)
        }
        Text("21 sampled positions per candidate. Only the tire envelope is checked. Use Travel to measure exact solids at one pose.").font(.caption).foregroundStyle(.secondary)
    }
}

/// Pick a moving upright in world space, then resolve pointer motion on the
/// camera projection of a vertical rail through that hit, including perspective.
struct SuspensionWheelDrag {
    let start: SuspensionControls
    private let side: Int
    private let axis: BodyPlacementHandles.ProjectedAxis
    private let initial: Double

    init?(controls: SuspensionControls, side: Int, origin: SIMD3<Double>, cursor: CGPoint, camera: Camera, size: CGSize) {
        guard size.width > 0, size.height > 0, abs(camera.eyeDirection.z) < 0.995 else { return nil }
        let matrix = ViewportClip.preciseTransform(camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center))
        let anchor = matrix * SIMD4(origin - camera.center, 1)
        guard let point = ViewportClip.screenPoint(anchor, size: size, clipDepth: true),
              let axis = BodyPlacementHandles.ProjectedAxis(start: point, anchor: anchor, step: matrix * SIMD4(0, 0, 1, 0), size: size),
              let value = axis.coordinate(at: cursor) else { return nil }
        self.start = controls
        self.side = side
        self.axis = axis
        self.initial = value
    }

    func update(at cursor: CGPoint) -> SuspensionControls {
        var result = start
        result.playing = false
        let delta = (axis.coordinate(at: cursor) ?? initial) - initial
        if side > 0 { result.positive = max(-50, min(50, result.positive + delta)) }
        else { result.negative = max(-50, min(50, result.negative + delta)) }
        return result
    }
}
