import Foundation
import MacCadCore
import MacCadSketch
import simd
import SwiftUI
import UniformTypeIdentifiers

/// MOD-148. The schematic remains an ELab document. Import only the model we can
/// solve, and preserve the source graph when handing a revised motor back.
struct ExperienceCircuit {
    typealias Object = [String:Any]
    private let root: Object
    private let index, source: Int
    let motor: Experience.Motor
    let volts: Double
    let identifier: String

    init(_ url: URL) throws {
        let problem = MCPFailure("Use an ELab v4 schematic with one unlocked brushed DC motor wired directly to one grounded DC supply.")
        let attrs = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard url.pathExtension.lowercased() == "elab", attrs.isRegularFile == true,
              let bytes = attrs.fileSize, bytes <= 4_194_304 else { throw problem }
        let data = try Data(contentsOf:url,options:.mappedIfSafe)
        guard data.count <= 4_194_304, let root = try JSONSerialization.jsonObject(with:data) as? Object,
              root["format"] as? String == "elab.schematic", root["version"] as? Int == 4,
              let graph = root["graph"] as? Object, let parts = graph["components"] as? [Object],
              let wires = graph["wires"] as? [Object], parts.count <= 32, wires.count <= 128,
              let i = parts.firstIndex(where: { $0["kind"] as? String == "dc-motor" }),
              let j = parts.firstIndex(where: { $0["kind"] as? String == "dc-source" }),
              let id = parts[i]["id"] as? String, let v = parts[j]["id"] as? String,
              let supply = parts[j]["value"] as? NSNumber, CFGetTypeID(supply) != CFBooleanGetTypeID(),
              (0.001...1000).contains(supply.doubleValue),
              let power = parts[i]["power"] as? Object, let fields = power["motor"] as? Object,
              fields["locked_rotor"] as? Bool == false else { throw problem }
        var grounds = Set<String>(), names = Set<String>()
        for (k,p) in parts.enumerated() {
            guard let name = p["id"] as? String, !name.isEmpty, names.insert(name).inserted else { throw problem }
            if k != i && k != j {
                guard p["kind"] as? String == "ground" else { throw problem }
                grounds.insert(name + ".reference")
            }
        }
        let valid = grounds.union([id+".negative",v+".negative"])
        var connected = grounds, positive = false
        for wire in wires {
            guard let a = wire["from"] as? String, let b = wire["to"] as? String,
                  wire["connected"] as? Bool == true else { throw problem }
            if Set([a,b]) == Set([id+".positive",v+".positive"]) { positive = true }
            else if !valid.contains(a) || !valid.contains(b) { throw problem }
        }
        for _ in 0..<2 {
            for wire in wires {
                guard let a = wire["from"] as? String, let b = wire["to"] as? String else { throw problem }
                if connected.contains(a) || connected.contains(b) { connected.formUnion([a,b]) }
            }
        }
        guard positive, valid.isSubset(of:connected) else { throw problem }
        func number(_ key:String) throws -> Double {
            guard let n = fields[key] as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { throw problem }
            return n.doubleValue
        }
        var m = Experience.Motor()
        m.resistance = try number("armature_resistance_ohm")
        m.inductance = try number("armature_inductance_h")
        m.ke = try number("ke_v_s_per_rad")
        m.inertia = try number("inertia_kg_m2")
        m.drag = try number("friction_n_m_s_per_rad")
        m.load = try number("load_n_m_s_per_rad")
        try m.validate()
        self.root = root; self.volts = supply.doubleValue; identifier = id; motor = m; index = i; source = j
    }

    func exporting(_ axis: Experience.Axis, linear: Bool) throws -> Data {
        guard var m = axis.motor, let travel = axis.travel, let volts = axis.volts, volts > 0 else {
            throw MCPFailure("Choose a positive drive voltage and a motorized axis.")
        }
        let step = linear ? travel / (2000 * .pi) : travel / 360
        m.inertia += axis.inertia * step * step
        m.load += (axis.damping ?? 0) * step * step
        try m.validate()
        var copy = root, graph = root["graph"] as! Object
        var parts = graph["components"] as! [Object]
        parts[index]["power"] = ["motor": ["locked_rotor":false,"armature_resistance_ohm":m.resistance,
            "armature_inductance_h":m.inductance,"ke_v_s_per_rad":m.ke,"inertia_kg_m2":m.inertia,
            "friction_n_m_s_per_rad":m.drag,"load_n_m_s_per_rad":m.load] as Object]
        parts[source]["value"] = volts
        graph["components"] = parts
        copy["graph"] = graph
        copy["recordings"] = ["entries":[],"selected_index":-1,"viewing":false] as Object
        return try JSONSerialization.data(withJSONObject:copy,options:[.prettyPrinted,.sortedKeys])
    }
}

/// MOD-149. Compare the same command sequence with one substitution at a time.
struct ExperienceTrial: Codable, Sendable {
    let travel: Double
    let inertia: Double?
    let volts: Double?
    let costUSD: Double?
    var finalPosition: Double?
    var peakAmps: Double?
    var suppliedJ: Double?
    var reasons: [String]?

    func evaluate(_ setup: Experience, _ rig: CompoundMotion, axis: Int, distance: Double,
                  current: Double, budget: Double?) throws -> Self {
        if setup.axes.indices.contains(axis), setup.axes[axis].control != nil || setup.axes[axis].locked == true {
            throw MCPFailure("Use a free, open-loop drive for voltage trials. Use Tune for a feedback controller.")
        }
        guard setup.axes.indices.contains(axis), setup.axes[axis].motor != nil, distance >= 0,
              current > 0, (costUSD ?? 0) >= 0, (budget ?? 0) >= 0 else {
            throw MCPFailure("Choose a powered axis, nonnegative travel and budget, and a positive current ceiling.")
        }
        var test = setup
        test.axes[axis].travel = travel
        if let inertia { test.axes[axis].inertia = inertia }
        if let volts { test.axes[axis].volts = volts }
        let r = try test.simulate(in:rig)
        var result = self, reasons = [String]()
        let last = r.frames.last!.states[axis]
        if abs(last.position - (test.axes[axis].start ?? 0)) + 1e-7 < distance { reasons.append("Insufficient net travel") }
        if r.peakAmps > current { reasons.append("Motor current") }
        if let budget, (costUSD ?? .infinity) > budget { reasons.append(costUSD == nil ? "Missing price" : "Over budget") }
        if (r.minimumSlackMM ?? 0) < 0 { reasons.append("Short cable") }
        if r.contactCount > 0 { reasons.append("Slide contact") }
        if r.events.contains(where: { $0.reason == "endStop" }) { reasons.append("Mechanical stop") }
        result.finalPosition = last.position
        result.peakAmps = r.peakAmps
        result.suppliedJ = r.suppliedJ
        result.reasons = reasons
        return result
    }
}

extension Experience {
    mutating func record(axis i: Int, rig: CompoundMotion, label: String, speed: Double) throws {
        guard axes.indices.contains(i), rig.joints.indices.contains(axes[i].joint) else { throw MCPFailure("Choose a drive.") }
        guard axes[i].control == nil, axes[i].locked != true, axes[i].disturbance == nil else {
            throw MCPFailure("Use a free, open-loop drive without disturbances for a steady speed measurement.")
        }
        let joint = rig.joints[axes[i].joint]
        let g = joint.linear ? (gravity ?? 0) * simd_normalize(joint.axis).z : 0
        try axes[i].calibrate(label:label,speed:speed,linear:joint.linear,gravity:g)
    }

    func mounted(_ original: Camera, poses: CompoundMotion.Frame, rig: CompoundMotion) -> Camera {
        guard let cameraJoint, rig.joints.indices.contains(cameraJoint),
              let body = rig.joints[cameraJoint].bodies.first, let p = poses[body] else { return original }
        var camera = original
        camera.rebase(by:.init(rotation:simd_quatd(angle:p.angle,axis:p.axis),translation:p.translation),preservingRoll:true)
        return camera
    }
}

/// MOD-153, MOD-154. Keep the result with its exact preview and setup page.
/// A parameter change or sheet dismissal cancels the outstanding comparison.
struct ExperienceLab: View {
    let program: Experience
    let rig: CompoundMotion
    let axis: Int
    let measurements: Bool
    let apply: (Experience) -> Void
    @CurrentWorkspaceStyle private var style
    @State private var task: Task<Void,Never>?
    @State private var message = ""
    @State private var study: Experience.Study?
    @State private var correlation: Experience.Correlation?
    @State private var source = ""
    @State private var fit = true
    @State private var options = Options()

    private struct Options: Equatable {
        var maxAmps = 10.0, maxError = 1000.0
        var vary = false, custom = false, useDiameter = false
        var travel = 1.0, motor = Experience.Motor()
    }
    private var linear: Bool { rig.joints[program.axes[axis].joint].linear }
    private var unit: String { linear ? "mm" : "°" }
    private var errorUnit: String { unit + (program.axes[axis].control?.mode == "velocity" ? "/s" : "") }

    private func cancel() {
        task?.cancel()
        task = nil
        message = ""
    }

    private func request<T: Sendable>(_ work: @escaping @Sendable () throws -> T, then: @escaping (T) -> Void) {
        cancel()
        task = Task { @MainActor in
            do {
                let result = try await MacCadMCP.runDetached(work)
                guard !Task.isCancelled else { return }
                then(result)
            } catch {
                guard !Task.isCancelled else { return }
                message = error.localizedDescription
            }
            task = nil
        }
    }

    private func tune() {
        let settings = options, program = program, rig = rig, axis = axis
        study = nil
        request {
            let choices = settings.custom ? [Experience.DriveOption(name:"Custom",
                travel:settings.useDiameter ? nil : settings.travel,
                pitchDiameterMM:settings.useDiameter ? settings.travel : nil,motor:settings.motor)] : []
            return try program.tune(in:rig,axis:axis,maxAmps:settings.maxAmps,maxError:settings.maxError,
                                    varyDrive:settings.vary,choices:choices)
        } then: { study = $0 }
    }

    private func importTrace() {
        let open = NSOpenPanel()
        open.allowedContentTypes = [.commaSeparatedText,.plainText]
        open.message = "Choose a time,position CSV in seconds and " + (linear ? "millimeters." : "degrees.")
        guard open.runModal() == .OK, let url = open.url else { return }
        let program = program, rig = rig, axis = axis, fit = fit
        correlation = nil
        source = url.lastPathComponent
        request {
            let values = try url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= 262144 else {
                throw MCPFailure("Choose a CSV file up to 256 KiB.")
            }
            let file = try FileHandle(forReadingFrom:url)
            defer { try? file.close() }
            guard let data = try file.read(upToCount:262145), let csv = String(data:data,encoding:.utf8) else {
                throw MCPFailure("Use a UTF-8 CSV file.")
            }
            return try program.correlate(in:rig,axis:axis,csv:csv,fit:fit)
        } then: { correlation = $0 }
    }

    private func field(_ label: String,_ value: Binding<Double>) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(label,value:value,format:.number.grouping(.never).precision(.fractionLength(0...12))).labelsHidden()
        }
    }

    private var tuning: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:12) {
                field("Peak A · all drives",$options.maxAmps).frame(width:116)
                field("Peak error · " + errorUnit,$options.maxError).frame(width:116)
                Toggle("Vary drive",isOn:$options.vary)
                    .help("Test a different motor and ±20% travel alongside controller gains.")
                Toggle("Custom option",isOn:$options.custom)
                Spacer()
                Button("Auto-tune",action:tune).buttonStyle(.borderedProminent).disabled(task != nil)
            }
            if options.custom {
                HStack {
                    if linear { Toggle("Pitch Ø",isOn:$options.useDiameter).help("Use pitch diameter in mm instead of travel per motor turn.") }
                    field(options.useDiameter ? "Pitch Ø mm" : unit + "/turn",$options.travel)
                    field("Ω",$options.motor.resistance)
                    field("H",$options.motor.inductance)
                    field("Ke V·s/rad",$options.motor.ke)
                    field("J kg·m²",$options.motor.inertia)
                    field("Drag SI",$options.motor.drag)
                    field("Load SI",$options.motor.load)
                }
            }
            if let study {
                if let best = study.best, let i = study.bestIndex {
                    let row = study.trials[i]
                    HStack {
                        Text(String(format:"RMS error   %.4g → %.4g %@",study.trials[0].rms,row.rms,errorUnit))
                            .monospacedDigit().bold().foregroundStyle(style.valid)
                        Text(String(format:"%.4g %@/turn    %.4g Ω",row.travel,unit,row.motor.resistance))
                        Spacer()
                        Button("Preview best") { apply(best) }.disabled(best == program)
                    }
                } else { Text("No option met the limits. Check the trial details below.").foregroundStyle(style.invalid) }
                ScrollView {
                    Grid(alignment:.leading,horizontalSpacing:14,verticalSpacing:6) {
                        GridRow {
                            ForEach(["Drive","RMS","Peak","Overshoot","Peak A","J","Kp / Ki / Kd"],id:\.self) { Text($0).bold() }
                        }
                        ForEach(study.trials.indices,id:\.self) { i in
                            let s = study.trials[i]
                            GridRow {
                                Text(i == 0 ? "Current" : s.name).frame(maxWidth:140,alignment:.leading)
                                Text(String(format:"%.3g",s.rms))
                                Text(String(format:"%.3g",s.peak))
                                Text(s.overshoot.map { String(format:"%.3g",$0) } ?? "—")
                                Text(String(format:"%.3g",s.peakAmps))
                                Text(String(format:"%.3g",s.suppliedJ))
                                Text(String(format:"%.3g / %.3g / %.3g",s.kp,s.ki,s.kd))
                            }.foregroundStyle(!s.passed ? style.invalid : i == study.bestIndex ? style.valid : style.ink)
                            if !s.passed {
                                Text(s.reasons.joined(separator:", ")).foregroundStyle(style.invalid).gridCellColumns(7)
                            }
                        }
                    }.font(.caption.monospacedDigit()).textSelection(.enabled)
                }
            } else {
                Text("Rank gain settings by RMS tracking error, then energy. Peak error includes the first sample. Only Preview best changes the draft.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func overlay(_ result: Experience.Correlation) -> some View {
        func series(_ key: KeyPath<Experience.TracePoint,Double>, _ title: String,_ color: Color) -> ExperiencePlot.Series {
            .init(label:title,points:result.points.map { CGPoint(x:$0.time,y:$0[keyPath:key]) },dashed:false,color:color)
        }
        var lines = [series(\.measured,"Measured",style.count),series(\.predicted,"Predicted",style.linear)]
        if result.fitted != nil {
            let points = result.points.map { CGPoint(x:$0.time,y:$0.fitted ?? $0.predicted) }
            lines.append(.init(label:"Fit",points:points,dashed:true,color:style.valid))
        }
        return VStack(alignment:.leading,spacing:10) {
            HStack {
                Text(source).lineLimit(1).truncationMode(.middle)
                Spacer()
                ForEach(lines.indices,id:\.self) { i in
                    Text((lines[i].dashed ? "╌ " : "━ ") + lines[i].label).foregroundStyle(lines[i].color)
                }
            }
            ExperiencePlot(lines:lines,duration:program.seconds)
            HStack {
                Text("0 s")
                Spacer()
                Text(String(format:"RMS %.4g %@    Peak %.4g %@    %d samples",result.rms,unit,result.peak,unit,result.points.count))
                Spacer()
                Text(String(format:"%.3g s",program.seconds))
            }.monospacedDigit()
            if let fitted = result.fitted, let rms = result.fittedRMS {
                HStack {
                    Text(String(format:"Fitted RMS %.4g %@    Damping %.5g %@",rms,unit,result.damping,linear ? "N·s/m" : "N·m·s/rad"))
                        .foregroundStyle(style.valid)
                    Spacer()
                    Button("Preview fit") { apply(fitted) }
                }
            } else if fit { Text("Changing viscous damping did not improve this fit.").foregroundStyle(.secondary) }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            if measurements {
                HStack {
                    Button("Import CSV…",action:importTrace).buttonStyle(.borderedProminent).disabled(task != nil)
                    Toggle("Fit viscous damping",isOn:$fit).onChange(of:fit) { cancel(); correlation = nil }
                }
                Text("Start with time,position and 3–3,601 increasing samples in seconds and " + unit + " including base motion. Only the fitted damping can be saved.")
                    .foregroundStyle(.secondary)
                if let correlation { overlay(correlation) }
            } else if program.axes[axis].control != nil, program.axes[axis].locked != true {
                tuning
            } else {
                Text("Enable feedback under Control and unlock the axis, then apply the preview to start tuning.")
            }
            if task != nil { HStack { ProgressView().controlSize(.small); Button("Cancel",action:cancel) } }
            if !message.isEmpty { Text(message).foregroundStyle(style.invalid) }
        }.onDisappear(perform:cancel)
        .onAppear {
            options.motor = program.axes[axis].motor ?? .init()
            options.travel = program.axes[axis].travel ?? 1
        }
        .onChange(of:options) { cancel(); study = nil }
    }
}
