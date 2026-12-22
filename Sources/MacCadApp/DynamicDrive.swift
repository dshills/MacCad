import MacCadCore
import MacCadSketch
import SwiftUI
import simd

/// MOD-84. One rigid degree of freedom, with signed ratios and independently
/// measured output inertias. Every sample is evaluated from the initial state.
struct DynamicDrive: Sendable {
    struct Step: Sendable {
        let deltaRad, speedRadS, accelerationRadS2, travelRad: Double
    }

    /// Jω' = T − sign(ω) F − bω. Constant coefficients between zero crossings.
    /// A crossing can lead to a static hold or acceleration on the opposite flank.
    static func step(startRadS w: Double, seconds dt: Double, inertiaKgM2 j: Double,
                     torqueNM t: Double, frictionNM f: Double, dampingNMS b: Double = 0) -> Step {
        if w == 0 && abs(t) <= f {
            return .init(deltaRad: 0, speedRadS: 0, accelerationRadS2: 0, travelRad: 0)
        }
        let sign = (w == 0 ? t : w) < 0 ? -1.0 : 1.0
        let net = t - sign * f
        let a = (net - b * w) / j
        let stop: Double
        if w * net < 0 {
            stop = b == 0 ? -w * j / net : j / b * log1p(-w * b / net)
        } else {
            stop = .infinity
        }
        let h = min(dt, stop)
        let x = b * h / j
        // Stable integrals of exp(-x) even as the damping tends to zero.
        let v = x < 1e-4 ? 1 - x/2 + x*x/6 - x*x*x/24 : -expm1(-x)/x
        let s = x < 1e-4 ? 0.5 - x/6 + x*x/24 - x*x*x/120 : (1-v)/x
        let angle = w * h + a * h * h * s
        if stop <= dt {
            let next = step(startRadS: 0, seconds: dt-stop, inertiaKgM2: j,
                            torqueNM: t, frictionNM: f, dampingNMS: b)
            return .init(deltaRad: angle + next.deltaRad, speedRadS: next.speedRadS,
                         accelerationRadS2: next.accelerationRadS2, travelRad: abs(angle) + next.travelRad)
        }
        return .init(deltaRad: angle, speedRadS: w + a * h * v,
                     accelerationRadS2: a * exp(-x), travelRad: abs(angle))
    }

    struct Setup: Codable, Sendable {
        var motorNM = 0.1
        var startRPM = 0.0
        var duration = 6.0
        var motorSeconds = 2.0
        var loadNM = 0.002
        var dragNM = 0.001
        var dampingNMS = 0.001
        var densityKgM3 = 7850.0
        var declared = false
        var overrides: [Adjustment] = []

        func validate() throws {
            guard (-10000...10000).contains(motorNM), (-36000...36000).contains(startRPM),
                  (0.01...300).contains(duration), (0...duration).contains(motorSeconds),
                  (0...10000).contains(dampingNMS), (0...10000).contains(loadNM),
                  (0...10000).contains(dragNM), (0.1...100000).contains(densityKgM3),
                  overrides.count <= 64, Set(overrides.map(\.joint)).count == overrides.count,
                  overrides.allSatisfy({ (0...10000).contains($0.loadNM ?? 0) && (0...1e6).contains($0.addedKgM2) })
            else { throw MCPFailure("Check the motor, density and load. Set the cut-off between zero and the study duration and use each joint once.") }
        }
    }

    struct Adjustment: Codable, Sendable {
        let joint: Int
        var loadNM: Double?
        var addedKgM2: Double
    }

    struct Shaft: Encodable, Sendable {
        let joint: Int
        let gain: Double
        let massKg, inertiaKgM2, loadNM: Double
        let fallbackBodies: Int
    }

    struct Sample: Encodable, Sendable {
        let seconds, inputDegrees, rpm, accelerationRadS2: Double
        let kineticJ, momentumNMS, motorWorkJ, outputWorkJ, frictionJ: Double
        let phase: String
    }

    /// Integrate the squared distance to the axis over each signed tetrahedron.
    /// The mesh gives a radius of gyration. The kernel's volume gives the mass.
    /// This avoids unbounded adaptive integration of curved gear tooth trims.
    static func meanRadiusSquared(_ scene: SolidScene, axis: SIMD3<Double>, pivot: SIMD3<Double>) throws -> Double {
        let mesh = scene.mesh
        let base = simd_cross(axis, mesh.origin - pivot)
        var sixVolume = 0.0, moment = 0.0
        for i in stride(from:0,to:mesh.indices.count,by:3) {
            if i % 3072 == 0 { try Task.checkCancellation() }
            let a = mesh.vertices[Int(mesh.indices[i])].position
            let b = mesh.vertices[Int(mesh.indices[i+1])].position
            let c = mesh.vertices[Int(mesh.indices[i+2])].position
            let weight = simd_dot(a,simd_cross(b,c))
            let p = base + simd_cross(axis,a)
            let q = base + simd_cross(axis,b)
            let r = base + simd_cross(axis,c)
            let squares = simd_length_squared(base) + simd_length_squared(p) + simd_length_squared(q) + simd_length_squared(r)
            moment += weight * (simd_length_squared(base+p+q+r) + squares)
            sixVolume += weight
        }
        let relative = sixVolume / (6 * scene.properties.volume)
        guard (0.95...1.05).contains(relative), moment.isFinite, moment > 0 else {
            throw MCPFailure("The shaft mesh does not resolve a solid reliably. Rebuild before measuring inertia.")
        }
        return moment / (20 * sixVolume)
    }

    let setup: Setup
    let shafts: [Shaft]
    let inertiaKgM2, loadNM, frictionNM, dampingNMS: Double

    init(_ setup: Setup, shafts: [Shaft]) throws {
        try setup.validate()
        guard !shafts.isEmpty, setup.overrides.allSatisfy({ edit in shafts.contains { $0.joint == edit.joint } }) else {
            throw MCPFailure("Pick an active shaft's joint number for each adjustment.")
        }
        self.setup = setup
        self.shafts = shafts
        let gain2 = shafts.reduce(0) { $0 + $1.gain * $1.gain }
        inertiaKgM2 = shafts.reduce(0) { $0 + $1.inertiaKgM2 * $1.gain * $1.gain }
        loadNM = shafts.reduce(0) { $0 + $1.loadNM * abs($1.gain) }
        frictionNM = shafts.reduce(0) { $0 + setup.dragNM * abs($1.gain) }
        dampingNMS = setup.dampingNMS * gain2
        guard (1e-14...1e14).contains(inertiaKgM2) else { throw MCPFailure("Check every shaft inertia.") }
        let peak = max(abs(setup.startRPM), abs(sample(setup.motorSeconds).rpm))
        guard peak.isFinite,
              shafts.allSatisfy({ abs($0.gain) * peak <= 120000 })
        else { throw MCPFailure("Check shaft inertia or reduce torque and speed to keep every shaft below 120,000 rpm.") }
    }

    func sample(_ seconds: Double) -> Sample {
        let w0 = setup.startRPM * .pi / 30
        let on = Self.step(startRadS: w0, seconds: min(seconds,setup.motorSeconds),
                           inertiaKgM2: inertiaKgM2, torqueNM: setup.motorNM,
                           frictionNM: frictionNM + loadNM, dampingNMS: dampingNMS)
        let coasting = setup.motorSeconds < setup.duration && seconds >= setup.motorSeconds || setup.motorNM == 0
        let off = Self.step(startRadS: on.speedRadS, seconds: max(0,seconds-setup.motorSeconds),
                            inertiaKgM2: inertiaKgM2, torqueNM: 0,
                            frictionNM: frictionNM + loadNM, dampingNMS: dampingNMS)
        let result = coasting ? off : on
        let work = setup.motorNM * on.deltaRad
        let delivered = loadNM * (on.travelRad + off.travelRad)
        let energy = inertiaKgM2 * result.speedRadS * result.speedRadS / 2
        let loss = max(0, inertiaKgM2 * w0 * w0 / 2 + work - energy - delivered)
        let stopped = result.speedRadS == 0 && result.accelerationRadS2 == 0
        return Sample(seconds: seconds, inputDegrees: (on.deltaRad + off.deltaRad) * 180 / .pi,
                      rpm: result.speedRadS * 30 / .pi, accelerationRadS2: result.accelerationRadS2,
                      kineticJ: energy, momentumNMS: inertiaKgM2 * result.speedRadS,
                      motorWorkJ: work, outputWorkJ: delivered, frictionJ: loss,
                      phase: coasting ? (stopped ? "stopped" : "coasting") : (stopped ? "stalled" : "driven"))
    }
}

extension SceneDocument {
    /// Estimate inertia around each fixed shaft at the saved pose (mm to m).
    func dynamicSession(_ setup: DynamicDrive.Setup) async throws -> ConnectedDrive.Session {
        try setup.validate()
        if let issue = part.featureRebuildIssue { throw MCPFailure(issue) }
        let manifest = part.package.manifest
        guard let rig = manifest.compoundMotion else { throw MCPFailure("Open a shaft train first.") }
        var session = try connectedSession(.init(efficiency: 1, dragNM: setup.dragNM, loadNM: setup.loadNM,
                                                 backlashDegrees: 0, declared: setup.declared))
        let shafts = session.network.shafts
        let parents = Set(shafts.compactMap(\.parent))
        let bodies = Dictionary(uniqueKeysWithValues: part.assembledBodies.map { ($0.id, $0.scene) })
        let density = Dictionary(uniqueKeysWithValues: manifest.bodies.map { ($0.id, $0.densityKgM3) })
        var rotors = [DynamicDrive.Shaft]()
        for (i, shaft) in shafts.enumerated() {
            try Task.checkCancellation()
            let joint = rig.joints[shaft.joint]
            guard joint.parent == nil || rig.roseEngine != nil else {
                throw MCPFailure("Use fixed-axis shafts for dynamics. \(joint.name) has a moving parent.")
            }
            let edit = setup.overrides.first { $0.joint == shaft.joint }
            let solids = joint.bodies.compactMap { bodies[$0] }
            guard !solids.isEmpty, solids.count == joint.bodies.count else {
                throw MCPFailure("Rebuild the rotating solids on \(joint.name).")
            }
            let densities = joint.bodies.map { density[$0] ?? nil }
            let (mass,inertia) = try await MacCadMCP.runDetached {
                let n = simd_normalize(joint.axis)
                var total = 0.0, polar = edit?.addedKgM2 ?? 0
                for (scene, value) in zip(solids,densities) {
                    let kg = scene.properties.volume * (value ?? setup.densityKgM3) / 1e9
                    let r2 = try DynamicDrive.meanRadiusSquared(scene,axis:n,pivot:joint.pivot)
                    total += kg
                    polar += kg * r2 / 1e6
                }
                return (total,polar)
            }
            let gain = (shaft.parent.map { rotors[$0].gain } ?? 1) * shaft.ratio
            let load = edit?.loadNM ?? (parents.contains(i) ? 0 : setup.loadNM)
            rotors.append(.init(joint: shaft.joint, gain: gain, massKg: mass, inertiaKgM2: inertia,
                                loadNM: load, fallbackBodies: densities.filter { $0 == nil }.count))
        }
        guard manifest.revision == part.package.manifest.revision else { throw MCPFailure("Reopen dynamics on the updated assembly.") }
        session.dynamics = try DynamicDrive(setup, shafts: rotors)
        session.seek(0)
        return session
    }
}

extension ConnectedDrive.Session {
    mutating func seek(_ seconds: Double) {
        guard let dynamics else { return }
        elapsed = max(0,min(seconds,dynamics.setup.duration))
        let sample = dynamics.sample(elapsed)
        var rows = frame.shafts
        let moving = sample.rpm != 0 || sample.accelerationRadS2 != 0
        let direction = (sample.rpm == 0 ? sample.accelerationRadS2 : sample.rpm) < 0 ? -1.0 : 1.0
        var loadPower = 0.0, lossPower = 0.0
        for i in rows.indices.reversed() {
            let rotor = dynamics.shafts[i]
            let rpm = rotor.gain * sample.rpm
            let speed = rpm * .pi / 30
            let drag = dynamics.setup.dragNM + abs(speed) * dynamics.setup.dampingNMS
            let sign = rotor.gain < 0 ? -direction : direction
            rows[i].degrees = rotor.gain * sample.inputDegrees
            rows[i].rpm = rpm
            loadPower += abs(speed) * rotor.loadNM
            lossPower += abs(speed) * drag
            let applied = sign * (rotor.loadNM + drag) + rotor.inertiaKgM2 * rotor.gain * sample.accelerationRadS2
            rows[i].torqueNM = moving ? applied : 0
        }
        for i in rows.indices.reversed() {
            if let p = network.shafts[i].parent {
                rows[p].torqueNM += rows[i].torqueNM * network.shafts[i].ratio
            }
        }
        frame = .init(requestedDegrees: sample.inputDegrees, reachedDegrees: sample.inputDegrees,
                      inputW: rows[0].torqueNM * sample.rpm * .pi / 30, outputW: loadPower,
                      lossW: lossPower, stop: sample.phase == "stalled" ? network.shafts[0].name : nil, shafts: rows)
    }
}

extension MacCadMCP {
    static let dynamicDriveTool: Tool = {
        let adjustment = modelingObject(["joint":intRange(0...255), "loadNM":range(0...10000),
                                         "addedKgM2":range(0...1e6)], requiring:["joint","addedKgM2"])
        return tool("dynamic_drive","""
            Rigid fixed-axis dynamics on a Connected Drive train. Analyze or show from initial rpm, signed motor torque until
            motorSeconds, then coast to duration. Estimate inertia from mesh shape, solid volume and saved body densities or densityKgM3 (7850).
            Default duration 6 s, motorSeconds 2 s, motorNM 0.1, startRPM 0. Resistance loadNM (0.002) per leaf,
            dry dragNM (0.001) and viscous dampingNMS (0.001) per shaft. Overrides by zero-based joint add external
            inertia and optionally set that shaft's load. Declared bypasses spur mesh checks.
            Analyze defaults to final time, show to zero. Seek sets seconds on a shown study. Play, pause, inspect and
            close operate on the study. Slow plays at one eighth speed. Samples includes endpoints over the whole
            duration. Detail includes world transforms. Energy and momentum are referred to the input.
            Rotary inertias only. Ignores backlash, compliance, contact, gravity and varying leverage.
            """, ["revision": integer, "action": choice(["analyze","show","seek","play","pause","inspect","close"]),
                  "motorNM":range(-10000...10000), "motorSeconds":range(0...300), "duration":range(0.01...300),
                  "startRPM":range(-36000...36000), "densityKgM3":range(0.1...100000),
                  "dragNM":range(0...10000), "dampingNMS":range(0...10000), "loadNM":range(0...10000),
                  "declared":boolean,"overrides":array(adjustment,min:0,max:64),
                  "seconds":range(0...300),"samples":intRange(2...721),"detail":boolean,"slow":boolean],
                    requiring:["action","revision"])
    }()

    func dynamicDrive(_ args: Arguments, in doc: SceneDocument) async throws -> Object {
        let m = doc.part.package.manifest
        let action: String = try args.required("action")
        let revision: UInt64 = try args.required("revision")
        func validateState() throws {
            guard revision == doc.part.package.manifest.revision, !doc.saving,
                  !doc.editing || doc.connectedStudy != nil else {
                throw MCPFailure("Read the current revision and finish other edits before studying the drive.")
            }
        }
        try validateState()
        var session: ConnectedDrive.Session
        let detail: Bool = try args.optional("detail") ?? false
        let samples: Int? = try args.optional("samples")
        if let samples, !(2...721).contains(samples) { throw MCPFailure("Choose 2–721 samples.") }
        switch action {
        case "analyze", "show":
            guard !args.has("slow") else { throw MCPFailure("Use slow with play.") }
            var setup = DynamicDrive.Setup()
            setup.motorNM = try args.optional("motorNM") ?? setup.motorNM
            setup.duration = try args.optional("duration") ?? setup.duration
            setup.motorSeconds = try args.optional("motorSeconds") ?? min(setup.duration,setup.motorSeconds)
            setup.startRPM = try args.optional("startRPM") ?? setup.startRPM
            setup.loadNM = try args.optional("loadNM") ?? setup.loadNM
            setup.dragNM = try args.optional("dragNM") ?? setup.dragNM
            setup.dampingNMS = try args.optional("dampingNMS") ?? setup.dampingNMS
            setup.densityKgM3 = try args.optional("densityKgM3") ?? setup.densityKgM3
            setup.declared = try args.optional("declared") ?? false
            setup.overrides = try args.optional("overrides") ?? []
            session = try await doc.dynamicSession(setup)
            try validateState()
        case "close","play","pause","inspect","seek":
            var keys: Set<String> = ["document","action","revision"]
            if action != "close" { keys.formUnion(["detail","samples"]) }
            if action == "seek" { keys.insert("seconds") }
            if action == "play" { keys.insert("slow") }
            try args.requireKeys(keys,"Use show for setup, seek for time and play for speed.")
            guard let shown = doc.connectedStudy, shown.dynamics != nil else {
                throw MCPFailure("Show drive dynamics first.")
            }
            session = shown
            if action == "close" {
                doc.closeCompound()
                return ["active":false, "revision":m.revision]
            }
            if action != "inspect" { session.playing = action == "play" }
            if action == "play" { session.slow = try args.optional("slow") ?? session.slow }
        default: throw MCPFailure("Choose analyze, show, seek, play, pause, inspect or close.")
        }
        guard let drive = session.dynamics else { throw MCPFailure("Set up drive dynamics first.") }
        if action == "seek" || args.has("seconds") {
            let seconds: Double = try args.required("seconds")
            guard (0...drive.setup.duration).contains(seconds) else { throw MCPFailure("Stay within the study duration.") }
            session.seek(seconds)
        } else if action == "analyze" { session.seek(drive.setup.duration) }
        if action == "play", session.elapsed >= drive.setup.duration { session.seek(0) }
        if action != "analyze" && action != "inspect" {
            guard doc.connectedStudy != nil || doc.canOpenCompound else { throw MCPFailure("Close other playback first.") }
            doc.displayConnected(session)
        }
        let now = drive.sample(session.elapsed)
        var result: Object = ["revision":m.revision, "active":doc.connectedStudy?.dynamics != nil,
            "playing":session.playing, "slow":session.slow, "settings":try json(drive.setup),
            "source":session.network.geometry ? "spur":"declared", "shafts":try json(session.network.shafts),
            "rotors":try json(drive.shafts), "inertiaKgM2":drive.inertiaKgM2, "sample":try json(now),
            "reflectedLoadNM":drive.loadNM,"reflectedDragNM":drive.frictionNM,"reflectedDampingNMS":drive.dampingNMS,
            "inputW":session.frame.inputW, "outputW":session.frame.outputW, "lossW":session.frame.lossW]
        result["readings"] = session.frame.shafts.enumerated().map { i,row -> Object in
            let inertia = drive.shafts[i].inertiaKgM2
            let speed = row.rpm * .pi / 30
            return ["joint":row.joint,"degrees":row.degrees,"rpm":row.rpm,
                    "kineticJ":inertia * speed * speed / 2,"momentumNMS":inertia * speed,
                    "torqueNM":row.torqueNM]
        }
        if let samples {
            let interval = drive.setup.duration / Double(samples-1)
            result["trace"] = try json((0..<samples).map { drive.sample($0 == samples-1 ? drive.setup.duration : Double($0)*interval) })
        }
        if detail, let rig = m.compoundMotion {
            let motions = session.pose(rig)
            result["transforms"] = try motions.keys.sorted().map { ["body":$0.description,"transform":try json(motions[$0]!.transform)] as Object }
        }
        return result
    }
}

struct DriveDynamicsSetup: View {
    @ObservedObject var document: SceneDocument
    let study: ConnectedDrive.Session
    @State var setup: DynamicDrive.Setup
    @Binding var shown: Bool
    @State private var index = 0
    @State private var error = ""
    @State private var calculating = false

    private func field(_ label: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label,value:value,format:.number.grouping(.never)).frame(width:92)
        }
    }

    private func adjustment(_ joint: Int) -> Binding<DynamicDrive.Adjustment> {
        Binding(get: {
            setup.overrides.first { $0.joint == joint } ?? .init(joint:joint,addedKgM2:0)
        }, set: { value in
            setup.overrides.removeAll { $0.joint == joint }
            setup.overrides.append(value)
        })
    }

    var body: some View {
        let shafts = study.network.shafts
        let edit = adjustment(shafts[index].joint)
        VStack(alignment:.leading,spacing:8) {
            Label("Drive dynamics",systemImage:"waveform.path.ecg").font(.headline)
            Text("Apply torque, then let the train coast. Negative torque brakes and reverses the drive.")
                .fixedSize(horizontal:false,vertical:true).font(.caption).foregroundStyle(.secondary)
            field("Motor torque (Nm)",$setup.motorNM)
            field("Initial speed (rpm)",$setup.startRPM)
            field("Switch off at (s)",$setup.motorSeconds)
            field("Duration (s)",$setup.duration)
            Divider()
            field("Resistance per output (Nm)",$setup.loadNM)
            field("Dry friction per shaft (Nm)",$setup.dragNM)
            field("Viscous drag (Nm·s/rad)",$setup.dampingNMS)
            field("Default density (kg/m³)",$setup.densityKgM3)
            Toggle("Use declared ratios",isOn:$setup.declared)
            Divider()
            Picker("Shaft",selection:$index) {
                ForEach(shafts.indices,id:\.self) { i in Text(shafts[i].name).tag(i) }
            }
            field("Additional inertia (kg·m²)",edit.addedKgM2)
            HStack {
                Toggle("Load override (Nm)",isOn:Binding(get:{edit.wrappedValue.loadNM != nil},
                      set:{edit.wrappedValue.loadNM = $0 ? setup.loadNM : nil}))
                Spacer()
                TextField("Load override",value:Binding(get:{edit.wrappedValue.loadNM ?? 0},
                          set:{edit.wrappedValue.loadNM = $0}),format:.number.grouping(.never))
                    .frame(width:92).disabled(edit.wrappedValue.loadNM == nil)
            }
            Text("Uses solid volume, mesh shape and saved densities. Fixed shafts only. No backlash, gear losses or impact.")
                .fixedSize(horizontal:false,vertical:true).font(.caption).foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).fixedSize(horizontal:false,vertical:true).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { shown = false }
                Spacer()
                if calculating { ProgressView().controlSize(.small) }
                Button("Calculate") {
                    calculating = true
                    Task {
                        defer { calculating = false }
                        do {
                            let result = try await document.dynamicSession(setup)
                            guard shown, document.connectedStudy != nil else { return }
                            document.displayConnected(result)
                            shown = false
                        } catch { self.error = error.localizedDescription }
                    }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(16).frame(width:350).textFieldStyle(.roundedBorder).font(.callout).disabled(calculating)
    }
}

struct DynamicDriveTrace: View {
    let drive: DynamicDrive
    let time: Double

    var body: some View {
        let sample = drive.sample(time)
        let duration = drive.setup.duration
        HStack(spacing:12) {
            Text(String(format:"%.2f s · %@",time,sample.phase.capitalized))
                .foregroundStyle(sample.phase == "stalled" ? Color.orange : .primary)
            Canvas { context,size in
                let speed = (0...80).map { drive.sample(duration*Double($0)/80).rpm }
                let maxRPM = max(1,speed.max() ?? 0)
                let minRPM = min(0,speed.min() ?? 0)
                func point(_ fraction: Double,_ rpm:Double) -> CGPoint {
                    CGPoint(x:size.width*fraction,y:1+(size.height-2)*(maxRPM-rpm)/(maxRPM-minRPM))
                }
                var base = Path()
                base.move(to:point(0,0)); base.addLine(to:point(1,0))
                context.stroke(base,with:.color(.secondary.opacity(0.6)))
                var plot = Path()
                plot.move(to:point(0,speed[0]))
                for i in 1..<speed.count { plot.addLine(to:point(Double(i)/80,speed[i])) }
                context.stroke(plot,with:.color(.mint),lineWidth:1.5)
                let dot = point(time/duration,sample.rpm)
                context.fill(Path(ellipseIn:CGRect(x:dot.x-3,y:dot.y-3,width:6,height:6)),with:.color(.cyan))
            }.frame(height:17).help("Input speed over time")
            Text(String(format:"%.3g J   %+.3g rad/s²   %.3g kg·m²",
                        sample.kineticJ,sample.accelerationRadS2,drive.inertiaKgM2))
                .help(String(format:"Input momentum %.4g N·m·s, output work %.4g J, heat %.4g J",
                             sample.momentumNMS,sample.outputWorkJ,sample.frictionJ))
        }.font(.caption.monospacedDigit())
    }
}
