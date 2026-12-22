import SwiftUI
import MacCadCore
import MacCadSketch
import simd

/// MOD-73/75. One driven shaft with optional translating roller followers.
/// Contact is found on the document's cut splines, independent of pose keys.
enum DrivePlayground {
    typealias V = SIMD2<Double>
    enum Device: String, Codable, CaseIterable, Sendable {
        case crank, ratchet, clutch, escapement, spring
    }
    struct Settings: Codable, Equatable, Sendable {
        var rpm = 40.0, massKG = 0.12, springNPerMM = 0.3, preloadN = 1.5
        var gravity = 9.81, frictionN = 0.08, torqueLimitNM = 0.5, loadNM = 0.01
        var travelLimitMM = 150.0
        var windDegrees = 450.0, stiffnessNMPerRad = 0.025
        var teeth = 12
        var device = Device.crank
        var engaged = true
        func validate() throws {
            guard (1...600).contains(rpm), (0.01...50).contains(massKG), (0...100).contains(springNPerMM),
                  (0...500).contains(preloadN), (-30...30).contains(gravity), (0...500).contains(frictionN),
                  (0...1000).contains(loadNM), (0...1000).contains(torqueLimitNM), (0...500).contains(travelLimitMM),
                  (0...1440).contains(windDegrees), (0...1).contains(stiffnessNMPerRad),
                  (2...180).contains(teeth) else {
                throw MCPFailure("Check rpm (1–600), mass (0.01–50 kg), spring (0–100 N/mm), preload and friction (0–500 N), gravity (±30 m/s²), torque (0–1000 Nm), travel (0–500 mm) teeth (2–180), spring wind (0–1440°) and stiffness (0–1 Nm/rad).")
            }
        }
    }

    /// A cubic boundary and the locus of the center of a tangent roller.
    /// Clockwise inner wall uses positive offset, outer wall uses negative.
    struct Arc: Sendable {
        let a, b, c, d: V
        let offset: Double
        let start, end: V

        static func at(_ a: V, _ b: V, _ c: V, _ d: V, _ t: Double, _ radius: Double) -> (V, V) {
            let u = 1 - t
            let p = a * u + b * t
            let q = b * u + c * t
            let r = c * u + d * t
            let m = p * u + q * t
            let n = q * u + r * t
            let tangent = simd_normalize(n - m)
            let normal = V(-tangent.y, tangent.x)
            return (m * u + n * t + normal * radius, normal)
        }
        init(_ curve: Curve, _ radius: Double) throws {
            guard case let .spline(a, b, c, d) = curve else { throw MCPFailure("Expected cubic cam profiles.") }
            self.a = a; self.b = b; self.c = c; self.d = d; offset = radius
            start = Self.at(a,b,c,d,0,radius).0
            end = Self.at(a,b,c,d,1,radius).0
        }

        func hit(_ axis: V) -> Hit? {
            let right = V(axis.y,-axis.x)
            guard simd_dot(axis,start) > 0, simd_dot(right,start) <= 1e-8,
                  simd_dot(right,end) >= -1e-8 else { return nil }
            var lo = 0.0, hi = 1.0
            for _ in 0..<28 {
                let t = 0.5 * (lo + hi)
                let p = Self.at(a,b,c,d,t,offset).0
                if simd_dot(right,p) < 0 { lo = t } else { hi = t }
            }
            let (center, normal) = Self.at(a,b,c,d,(lo+hi)/2,offset)
            let vertical = simd_dot(normal,axis)
            guard vertical > 0.01, abs(simd_dot(right,center)) < 0.00001 else { return nil }
            return Hit(height: simd_dot(axis,center), slope: -simd_dot(right,normal) / vertical)
        }
    }

    struct Hit: Sendable {
        let height, slope: Double
    }
    struct Profile: Sendable {
        let inner, outer: [Arc]
        let pitch, roller: Double

        init(curves: [Curve], groove: Bool, pitch: Double, roller: Double) throws {
            let count = curves.count / (groove ? 2 : 1)
            guard (12...150).contains(pitch), (2...15).contains(roller), (8...128).contains(count),
                  !groove || curves.count == 2 * count else { throw MCPFailure("Unsupported cam profile or roller.") }
            self.pitch = pitch; self.roller = roller
            inner = try curves.prefix(count).map { try Arc($0,roller) }
            outer = try curves.dropFirst(count).map { try Arc($0,-roller) }
            for loop in [inner,outer] where !loop.isEmpty {
                for i in loop.indices {
                    let next = loop[(i+1) % loop.count]
                    guard simd_distance(loop[i].end,next.start) < 1e-6 else {
                        throw MCPFailure("A cam profile has a gap or a corner.")
                    }
                }
            }
        }
        func boundary(_ degrees: Double) throws -> (Hit, Hit?) {
            let a = degrees * .pi / 180
            let axis = V(sin(a),cos(a))
            func find(_ arcs: [Arc]) throws -> Hit {
                for arc in arcs {
                    if let h = arc.hit(axis) { return h }
                }
                throw MCPFailure("The cam profile does not support a radial follower at \(degrees)°.")
            }
            let low = try find(inner)
            if outer.isEmpty { return (low,nil) }
            let high = try find(outer)
            guard high.height >= low.height else { throw MCPFailure("The roller binds between groove walls at \(degrees)°.") }
            return (low,high)
        }
    }

    /// Read the generated shaft layout. Extra decorative solids can be attached
    /// to the slides. No lift keys, nominal cam law or animation are consulted.
    static func profiles(_ manifest: PartManifest, rig: CompoundMotion) throws -> [Profile] {
        guard rig.writingBank == nil, rig.roseEngine == nil, rig.machine == nil, !rig.hasAlmanac else { throw MCPFailure("Use this assembly’s dedicated drive controls.") }
        let features = manifest.features
        let mismatch = MCPFailure("Restore the Cam Designer shaft, roller sketches, and radial slides before studying contact.")
        guard let shaft = rig.joints.first, shaft.name == "Camshaft" else { return [] }
        let n = rig.joints.count-1
        let upright = shaft.axis == [0,-1,0]
        let slideAxis: SIMD3<Double> = upright ? [0,0,1] : [0,1,0]
        guard (1...4).contains(n), upright || shaft.axis == [0,0,1], shaft.pivot == .zero, shaft.ratios == [1,0,0],
              !shaft.linear, shaft.track == nil, shaft.swing == nil, shaft.stepDegrees == nil,
              features.count >= 2+10*n else { throw mismatch }
        func profile(_ i: Int, _ name:String, _ group: CompoundMotion.Joint) throws -> SketchParameters {
            guard features.indices.contains(i+1), features[i].enabled, features[i+1].enabled,
                  features[i+1].name == name, case .sketch(let sketch) = features[i].parameters,
                  sketch.frame == SketchFrame(upright ? .xz : .xy), sketch.constraints.isEmpty, sketch.planeAngle == nil,
                  case .extrude = features[i+1].parameters, let id = features[i+1].outputs.first?.bodyId,
                  group.bodies.contains(id) else { throw mismatch }
            return sketch
        }
        var channel = 2+10*n
        var result = [Profile]()
        for i in 0..<n {
            let slide = rig.joints[i+1]
            let face = try profile(2+i*10, "Cam \(i+1)",shaft)
            let wheel = try profile(4+i*10, "Roller \(i+1)",slide)
            let groove = face.entities.count == 2
            let z = Double(i)*20
            guard slide.linear, slide.parent == nil, slide.axis == slideAxis, face.planeOffset == z,
                  wheel.planeOffset == z + (groove ? 4 : 1),
                  case .circle(let center,let radius)? = wheel.entities.first?.curve, center.x == 0 else { throw mismatch }
            let curves: [Curve]
            if groove {
                let slot = try profile(channel,"Channel \(i+1)",shaft)
                guard slot.planeOffset == z+3 else { throw mismatch }
                curves = slot.entities.map(\.curve)
                channel += 2
            } else {
                curves = face.entities.dropLast().map(\.curve)
            }
            result.append(try Profile(curves: curves, groove: groove, pitch: center.y, roller: radius))
        }
        let measured = Set(rig.joints.flatMap(\.bodies))
        guard !features.dropFirst(channel).contains(where: { f in
            f.outputs.contains { measured.contains($0.bodyId) && $0.disposition != .create }
        }) else { throw mismatch }
        return result
    }


    enum Contact: String, Codable, Sendable { case inner, outer, free }
    struct Follower: Codable, Sendable {
        let liftMM, velocityMMs, springN, normalN, gapMM, torqueNM: Double
        let state: Contact
        let contactPointMM: V?
    }
    struct Frame: Codable, Sendable {
        let degrees, torqueNM, availableNM: Double
        let followers: [Follower]
        let stop: String?
    }
    struct Event: Codable, Sendable {
        let degrees: Double
        let message: String
    }
    struct Sweep: Sendable {
        let frames: [Frame]
        let peakTorqueNM: Double
        let events: [Event]
        let firstStop: Frame?
    }

    static func sweep(_ profiles: [Profile], _ settings: Settings) throws -> Sweep {
        try settings.validate()
        let n = 720
        let omega = settings.rpm * .pi / 30
        let dt = 60 / (Double(n) * settings.rpm)
        var events = [Event]()
        var rows = [[Follower]]()
        for (index, profile) in profiles.enumerated() {
            let walls = try (0..<n).map { try profile.boundary(Double($0)*360/Double(n)) }
            var previous: Follower?
            var row = [Follower]()
            for i in 0...n {
                let wall = walls[i%n]
                let low = wall.0.height-profile.pitch
                let high = (wall.1?.height ?? .infinity)-profile.pitch
                func active(_ state: Contact, _ hit: Hit) -> Follower? {
                    let lift = hit.height - profile.pitch
                    let v = hit.height * hit.slope * omega
                    let a = walls[(i+n-1)%n], b = walls[(i+1)%n]
                    let before = state == .outer ? a.1 ?? a.0 : a.0
                    let after = state == .outer ? b.1 ?? b.0 : b.0
                    let accel = (after.height * after.slope - before.height * before.slope) * (omega / (2*dt))
                    let spring = max(0,settings.preloadN + lift * settings.springNPerMM)
                    let friction = abs(v) < 1e-5 ? 0 : (v > 0 ? settings.frictionN : -settings.frictionN)
                    let force = settings.massKG * (settings.gravity + accel/1000) + spring + friction
                    guard state == .outer ? force <= 0 : force >= 0 else { return nil }
                    let sign = state == .outer ? -1.0 : 1.0
                    let arm = hit.height * hit.slope
                    let normal = simd_normalize(V(-hit.slope,1))
                    let p = V(0,hit.height) - normal * (sign * profile.roller)
                    return Follower(liftMM:lift,velocityMMs:v,springN:spring,normalN:abs(force)*hypot(1,hit.slope),
                                    gapMM:0,torqueNM:force * arm/1000,state:state,contactPointMM:p)
                }

                // Constrain the roller only when a wall can push it. Integrate
                // detached motion with dry friction and a compression spring.
                let initial = previous == nil
                var x = previous?.liftMM ?? low, v = previous?.velocityMMs ?? 0
                var next: Follower?
                if previous?.state == .inner || initial { next = active(.inner,wall.0) }
                if previous?.state == .outer, let outer = wall.1 { next = active(.outer,outer) }
                if next == nil {
                    if !initial {
                        let substeps = max(1, Int(ceil(dt * sqrt(settings.springNPerMM*1000/settings.massKG) * 6)))
                        let h = dt/Double(substeps)
                        for _ in 0..<substeps {
                            let force = -settings.massKG*settings.gravity - max(0,settings.preloadN + x*settings.springNPerMM)
                            let predicted = v + h*1000*force/settings.massKG
                            let drag = h*1000*settings.frictionN/settings.massKG
                            v = copysign(max(0,abs(predicted)-drag),predicted)
                            x += h*v
                        }
                    }
                    if x <= low {
                        next = active(.inner,wall.0)
                        x = low
                        v = max(v,wall.0.height*wall.0.slope*omega)
                    } else if x >= high, let outer = wall.1 {
                        next = active(.outer,outer)
                        x = high
                        v = min(v,outer.height*outer.slope*omega)
                    }
                }
                let f = next ?? Follower(liftMM:x,velocityMMs:v,springN:max(0,settings.preloadN+x*settings.springNPerMM),
                                         normalN:0,gapMM:max(0,min(x-low,high-x)),torqueNM:0,state:.free,contactPointMM:nil)
                if f.state != previous?.state {
                    let note = f.state == .free ? "lost contact" : "\(f.state.rawValue) wall"
                    events.append(Event(degrees: Double(i)/2, message:"Follower \(index+1) · \(note)"))
                }
                row.append(f)
                previous = f
            }
            rows.append(row)
        }
        var peak = 0.0
        var frames = [Frame]()
        for i in 0...n {
            let followers = rows.map { $0[i] }
            let torque = followers.reduce(settings.loadNM) { $0 + $1.torqueNM }
            peak = max(peak,torque)
            let degrees = Double(i)/2
            let remaining = max(0,settings.windDegrees-degrees)
            let available = settings.device == .spring
                ? min(settings.torqueLimitNM,remaining * .pi/180 * settings.stiffnessNMPerRad)
                : settings.torqueLimitNM
            var stop: String?
            if followers.contains(where:{ $0.liftMM > settings.travelLimitMM }) { stop = "Travel stop" }
            else if settings.device == .spring && available < settings.torqueLimitNM && (torque > available || remaining == 0) {
                stop = "Wind the spring"
            } else if torque > available { stop = settings.device == .clutch ? "Clutch slipping" : "Insufficient torque" }
            if let stop, stop != frames.last?.stop { events.append(.init(degrees:Double(i)/2,message:stop)) }
            frames.append(.init(degrees:Double(i)/2, torqueNM:torque, availableNM:available, followers:followers, stop:stop))
        }
        return Sweep(frames:frames,peakTorqueNM:peak,events:events.sorted{$0.degrees < $1.degrees},
                     firstStop:frames.first { $0.stop != nil })
    }

    struct Session: Sendable {
        let profiles: [Profile]
        let settings: Settings
        let result: Sweep
        var selected = 0
        var handle = 0.0
        var step = 0
        var shaft = 0.0
        var locked = 0.0
        var note = ""
        var frame: Frame { result.frames[step] }
        init(_ profiles: [Profile], _ settings: Settings) throws {
            self.profiles = profiles; self.settings = settings
            result = try sweep(profiles,settings)
        }
        mutating func move(_ angle: Double) {
            let target = min(360,max(0,angle))
            let delta = target-handle
            let pitch = 360 / Double(settings.teeth)
            var aim = target
            note = ""
            switch settings.device {
            case .ratchet:
                aim = max(locked,shaft+delta)
                if aim == locked && delta < 0 { note = "Pawl holding" }
            case .clutch:
                if !settings.engaged { handle = target; note = "Clutch open"; return }
            case .escapement:
                aim = min(360,shaft+max(0,floor(target/pitch+1e-8)-floor(handle/pitch+1e-8))*pitch)
                note = aim == shaft ? "Pallet locked" : "Pallet released"
            case .crank, .spring: break
            }
            handle = target
            shaft = min(360,max(0,aim))
            step = Int((shaft*2).rounded())
            if let stop = result.firstStop, step >= Int(stop.degrees*2) {
                step = max(0,Int(stop.degrees*2)-1)
                shaft = frame.degrees
                note = stop.stop ?? ""
            }
            if settings.device == .ratchet { locked = pitch * floor(shaft/pitch+1e-8) }
        }
        /// Track the outboard roller center through the physically reachable portion
        /// of the turn. Pin the unused tail at the stop for the angle-indexed overlay.
        func trace(_ rig: CompoundMotion) -> MotionSequence.Study? {
            guard profiles.indices.contains(selected),
                  let body = rig.joints[selected+1].bodies.first else { return nil }
            let axial = Double(selected*20+9)
            let direction = rig.joints[selected+1].axis
            let anchor = axial * rig.joints[0].axis + profiles[selected].pitch * direction
            let last = max(0,Int((result.firstStop?.degrees ?? 360.5)*2)-1)
            var low = SIMD3<Double>(repeating:.infinity)
            var high = -low
            let dt = 60/(settings.rpm*720)
            let samples = result.frames.indices.map { i -> MotionSequence.Sample in
                let index = min(i,last)
                let f = result.frames[index].followers[selected]
                let p = anchor + f.liftMM * direction
                low = simd_min(low,p)
                high = simd_max(high,p)
                let v0 = result.frames[max(0,index-1)].followers[selected].velocityMMs
                let v1 = result.frames[min(last,index+1)].followers[selected].velocityMMs
                let accel = abs(v1-v0) / ((index == 0 || index == last ? 1 : 2)*dt)
                return .init(degrees:Double(i)/2,point:p,speedMMs:abs(f.velocityMMs),accelerationMMs2:accel)
            }
            return .init(joint:selected+1,body:body,rpm:settings.rpm,anchor:anchor,
                         minimum:low,maximum:high,peakSpeedMMs:samples.map(\.speedMMs).max() ?? 0,
                         peakAccelerationMMs2:samples.map(\.accelerationMMs2).max() ?? 0,samples:samples)
        }
        func pose(_ compound: CompoundMotion) -> [CADID: MotorDrive.Motion] {
            guard !frame.followers.isEmpty else { return compound.pose([frame.degrees,0,0]) }
            var rig = compound
            for (i,f) in frame.followers.enumerated() {
                rig.joints[i+1].track = nil
                rig.joints[i+1].swing = nil
                rig.joints[i+1].ratios = [0,f.liftMM,0]
            }
            return rig.pose([frame.degrees,1,0])
        }
    }
}


extension SceneDocument {
    func openDrivePlayground() {
        guard canOpenCompound, let rig = part.package.manifest.compoundMotion else { return }
        do {
            let profiles = try DrivePlayground.profiles(part.package.manifest, rig:rig)
            displayDrive(try .init(profiles,.init()))
        } catch { report(error) }
    }

    func displayDrive(_ study: DrivePlayground.Session) {
        guard let rig = part.package.manifest.compoundMotion, driveStudy != nil || canOpenCompound else { return }
        if driveStudy?.selected != study.selected || driveStudy?.settings != study.settings {
            sequenceStudy = study.trace(rig)
            sequenceBox = false
        }
        showCompound(.init(angle:study.frame.degrees))
        compoundPose = study.pose(rig)
        driveStudy = study
    }
}

extension MacCadMCP {
    static let drivePlaygroundTool = tool("drive_playground","""
        Sweep a compound assembly over one positive turn. Cam Designer radial slides use roller contact with
        the actual cut splines instead of programmed lifts. Other rigs retain their joints and use loadNM only.
        Per follower defaults: massKG 0.12, gravity 9.81 m/s² toward shaft, springNPerMM 0.3, preloadN 1.5,
        frictionN 0.08. Shaft defaults: rpm 40, loadNM 0.01, torqueLimitNM 0.5, travelLimitMM 150, crank, 12 teeth.
        Supply absolute handle angles in order, starting from rest. Ratchet retains whole teeth on reversal,
        escapement releases one tooth per positive pitch, clutch disengages when engaged:false or slips under overload.
        Spring drive unwinds from windDegrees (450) at stiffnessNMPerRad (0.025), capped by torqueLimitNM.
        analyze returns a fresh study. show previews its final pose until close. inspect reads a displayed study.
        The 0.5° sweep is a forward constant-speed estimate, not a dynamic impact or general collision check.
        follower (one-based) selects a roller trace. detail includes transforms and all sampled frames including unreachable positions past a stop.
        """, ["revision":integer,"action":choice(["analyze","show","inspect","close"]),
              "device":choice(DrivePlayground.Device.self),"teeth":intRange(2...180),"engaged":boolean,
              "rpm":range(1...600),"massKG":range(0.01...50),"gravity":range(-30...30),
              "springNPerMM":range(0...100),"preloadN":range(0...500),"frictionN":range(0...500),
              "torqueLimitNM":range(0...1000),"loadNM":range(0...1000),"travelLimitMM":range(0...500),
              "follower":intRange(1...4),"windDegrees":range(0...1440),"stiffnessNMPerRad":range(0...1),
              "handleDegrees":array(range(0...360), min:1,max:720), "detail":boolean], requiring:["revision","action"])

    func drivePlayground(_ args:Arguments, in doc:SceneDocument) async throws -> Object {
        let revision: UInt64 = try args.required("revision")
        func check() throws {
            guard revision == doc.part.package.manifest.revision, !doc.saving,
                  !doc.editing || doc.driveStudy != nil else {
                throw MCPFailure("Read the current revision and close other edits or playback first.")
            }
        }
        try check()
        let action:String = try args.required("action")
        let session: DrivePlayground.Session
        if ["inspect","close"].contains(action) {
            try args.requireKeys(["revision","action","document","detail"],"Inspect or close accepts no drive changes.")
            if action == "close" {
                if doc.driveStudy != nil { doc.closeCompound() }
                return ["revision":revision,"active":false]
            }
            guard let existing = doc.driveStudy else { throw MCPFailure("Show a drive study first.") }
            session = existing
        } else {
            guard ["analyze","show"].contains(action), let rig = doc.part.package.manifest.compoundMotion else {
                throw MCPFailure("Open an assembly with Compound Motion.")
            }
            var s = DrivePlayground.Settings()
            s.device = try args.optional("device") ?? s.device
            s.teeth = try args.optional("teeth") ?? s.teeth
            s.engaged = try args.optional("engaged") ?? s.engaged
            s.massKG = try args.optional("massKG") ?? s.massKG
            s.springNPerMM = try args.optional("springNPerMM") ?? s.springNPerMM
            s.preloadN = try args.optional("preloadN") ?? s.preloadN
            s.gravity = try args.optional("gravity") ?? s.gravity
            s.frictionN = try args.optional("frictionN") ?? s.frictionN
            s.torqueLimitNM = try args.optional("torqueLimitNM") ?? s.torqueLimitNM
            s.travelLimitMM = try args.optional("travelLimitMM") ?? s.travelLimitMM
            s.loadNM = try args.optional("loadNM") ?? s.loadNM
            s.rpm = try args.optional("rpm") ?? s.rpm
            s.windDegrees = try args.optional("windDegrees") ?? s.windDegrees
            s.stiffnessNMPerRad = try args.optional("stiffnessNMPerRad") ?? s.stiffnessNMPerRad
            let commands: [Double] = try args.optional("handleDegrees") ?? [0]
            guard (1...720).contains(commands.count),commands.allSatisfy({(0...360).contains($0)}) else {
                throw MCPFailure("Use 1–720 handle angles in 0–360°.")
            }
            let follower: Int? = try args.optional("follower")
            let settings = s, manifest = doc.part.package.manifest
            session = try await Self.runDetached {
                var next = try DrivePlayground.Session(DrivePlayground.profiles(manifest,rig:rig),settings)
                if let follower {
                    guard follower >= 1, follower <= next.profiles.count else { throw MCPFailure("Select an available cam follower.") }
                    next.selected = follower - 1
                }
                for h in commands { next.move(h) }
                return next
            }
            try check()
            if action == "show" {
                guard doc.driveStudy != nil || doc.canOpenCompound else { throw MCPFailure("Close other edits or playback first.") }
                doc.displayDrive(session)
            }
        }
        var result: Object = ["revision":revision,"active":doc.driveStudy != nil,"settings":try json(session.settings),
                              "profileCount":session.profiles.count,"handleDegrees":session.handle,"pose":try json(session.frame),
                              "note":session.note,"peakTorqueNM":session.result.peakTorqueNM,
                              "events":try json(session.result.events)]
        if !session.profiles.isEmpty { result["follower"] = session.selected + 1 }
        if let stop = session.result.firstStop { result["firstStop"] = try json(stop) }
        if try args.optional("detail") == true, let rig = doc.part.package.manifest.compoundMotion {
            if let trace = session.trace(rig) { result["trace"] = try json(trace) }
            result["samples"] = try json(session.result.frames)
            let poses = session.pose(rig)
            result["transforms"] = try poses.keys.sorted().map { ["body":$0.description,"transform":try json(poses[$0]!.transform)] as Object }
        }
        return result
    }
}

struct DrivePlaygroundPanel: View {
    @CurrentWorkspaceStyle private var style
    @ObservedObject var document: SceneDocument
    let study: DrivePlayground.Session
    @State private var adjusting = false
    private var follower: Int { study.selected }
    @State private var issue = ""
    @State private var playing = false
    @State private var slow = false

    private func move(_ h:Double) {
        guard var session = document.driveStudy else { return }
        session.move(h)
        document.displayDrive(session)
    }
    private func rewind(_ settings: DrivePlayground.Settings) {
        playing = false
        do {
            document.displayDrive(try .init(study.profiles,settings))
            issue = ""
            adjusting = false
        } catch { issue = error.localizedDescription }
    }
    private var controls: some View {
        HStack {
            Button {
                if !playing && study.handle >= 360 { rewind(study.settings) }
                playing.toggle()
            } label: { Image(systemName: playing ? "pause.fill":"play.fill") }
                .accessibilityLabel(playing ? "Pause":"Play")
            Toggle("Slow motion",isOn:$slow).help("Play at one eighth of the selected speed")
            Picker("Drive", selection: Binding(get:{study.settings.device},set:{ value in
                var s = study.settings
                s.device = value
                rewind(s)
            })) {
                ForEach(DrivePlayground.Device.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
            }.labelsHidden().frame(width:125)
            Button("Loads",systemImage:"slider.horizontal.3") { playing = false; adjusting = true }
                .popover(isPresented:$adjusting) {
                    DriveLoads(settings:study.settings,issue:$issue,apply:rewind)
                }
            Menu("Events") {
                if study.result.events.isEmpty { Text("No changes in contact") }
                ForEach(study.result.events.indices,id:\.self) { i in
                    let event = study.result.events[i]
                    Button(String(format:"%.1f°  %@",event.degrees,event.message)) {
                        playing = false
                        move(event.degrees)
                    }
                }
            }.fixedSize()
            Spacer()
            Button("Reset") { rewind(study.settings) }
            Button("Done") { document.closeCompound() }
        }
    }

    private var inform: some View {
        HStack {
            Text(String(format:"Shaft %.1f° · %.3f Nm · peak %.3f Nm",study.frame.degrees,study.frame.torqueNM,study.result.peakTorqueNM))
            let first = study.result.firstStop
            if study.settings.device == .spring {
                Text(String(format:"Available %.3f Nm",study.frame.availableNM))
            }
            if !study.note.isEmpty { Text(study.note).foregroundStyle(.orange) }
            else if let stop = first { Text(String(format:"%@ at %.1f°",stop.stop ?? "",stop.degrees)).foregroundStyle(.orange) }
            else { Text("Within torque and travel limits").foregroundStyle(.secondary) }
        }.monospacedDigit()
    }
    private var contact: some View {
        HStack {
            if study.frame.followers.indices.contains(follower) {
                let f = study.frame.followers[follower]
                Picker("Follower",selection:Binding(get:{follower},set:{ index in
                    guard var current = document.driveStudy, current.profiles.indices.contains(index) else { return }
                    current.selected = index
                    document.displayDrive(current)
                })) {
                    ForEach(study.frame.followers.indices,id:\.self) { i in Text("\(i+1)").tag(i) }
                }.fixedSize()
                Text(String(format:"%.2f mm · spring %.2f N",f.liftMM,f.springN))
                Text(f.state == .free ? String(format:"Detached · %.2f mm gap",f.gapMM) :
                        String(format:"%@ · %.2f N",f.state.rawValue.capitalized,f.normalN))
                    .foregroundStyle(f.state == .free ? Color.orange:Color.primary)
            } else { Text("Compound joints · External load only").foregroundStyle(.secondary) }
        }.monospacedDigit()
    }

    var body: some View {
        HStack(spacing:16) {
            DriveDial(study:study, follower:follower) { playing = false; move($0) }
                .frame(width:138,height:138)
            VStack(alignment:.leading,spacing:6) {
                controls
                inform
                contact
                DriveChart(study:study).frame(height:36)
                Slider(value:Binding(get:{study.handle},set:{ playing = false; move($0) }),in:0...360,step:0.5)
                    .accessibilityLabel("Drive handle")
            }
        }.font(.callout).padding(12).background(style.ledger).tint(style.controlTint)
            .task(id:playing) {
                guard playing else { return }
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(33)) } catch { return }
                    guard let current = document.driveStudy else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    let target = min(360,current.handle+(now-last)*current.settings.rpm*6/(slow ? 8:1))
                    move(target)
                    if target >= 360 { playing = false; return }
                    last = now
                }
            }
    }
}

private struct DriveLoads: View {
    @State var settings: DrivePlayground.Settings
    @Binding var issue: String
    let apply: (DrivePlayground.Settings) -> Void
    var body: some View {
        Form {
            TextField("Speed (rpm)",value:$settings.rpm,format:.number)
            TextField("Drive limit (Nm)",value:$settings.torqueLimitNM,format:.number)
            TextField("Load (Nm)",value:$settings.loadNM,format:.number)
            TextField("Mass per slide (kg)",value:$settings.massKG,format:.number)
            TextField("Gravity (m/s²)",value:$settings.gravity,format:.number)
            TextField("Friction (N)",value:$settings.frictionN,format:.number)
            TextField("Preload (N)",value:$settings.preloadN,format:.number)
            TextField("Spring (N/mm)",value:$settings.springNPerMM,format:.number)
            TextField("Slide stop (mm)",value:$settings.travelLimitMM,format:.number)
            Stepper("\(settings.teeth) teeth",value:$settings.teeth,in:2...180)
            if settings.device == .spring {
                TextField("Wind (°)",value:$settings.windDegrees,format:.number)
                TextField("Stiffness (Nm/rad)",value:$settings.stiffnessNMPerRad,format:.number)
            }
            if settings.device == .clutch { Toggle("Engaged",isOn:$settings.engaged) }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            Text("Forward sweep in 0.5° steps. Scrub to inspect. Impact forces excluded.").font(.caption)
            Button("Apply and reset") { apply(settings) }.keyboardShortcut(.defaultAction)
        }.padding(18).frame(width:335)
    }
}


private struct DriveDial: View {
    let study: DrivePlayground.Session
    let follower: Int
    let turn: (Double) -> Void
    @State private var start: Double?
    var body: some View {
        Canvas { ctx,size in
            let r = size.width/2
            let center = CGPoint(x:r,y:r)
            func polar(_ degrees:Double, _ distance:Double) -> CGPoint {
                let a = degrees * .pi / 180
                return CGPoint(x:r-distance*sin(a), y:r-distance*cos(a))
            }
            ctx.fill(.circle(center:center,radius:r),with:.color(Color(red:0.045,green:0.09,blue:0.16)))
            let ticks = [.ratchet,.escapement].contains(study.settings.device) ? study.settings.teeth : 36
            for j in 0..<ticks {
                let a = 360*Double(j)/Double(ticks)
                ctx.strokeLine(polar(a,r-4),polar(a,r-10),color:.white.opacity(0.45))
            }
            let angle = study.frame.degrees
            if study.profiles.indices.contains(follower) {
                let p = study.profiles[follower]
                let f = study.frame.followers[follower]
                let maxLift = study.result.frames.lazy.map { $0.followers[follower].liftMM }.max() ?? 0
                let scale = (r-17)/max(1,p.pitch+p.roller+maxLift)
                let t = angle * .pi/180
                func locate(_ v:DrivePlayground.V) -> CGPoint { CGPoint(x:r+scale*v.x,y:r-scale*v.y) }
                func outline(_ arcs:[DrivePlayground.Arc]) -> Path {
                    func rotate(_ v:DrivePlayground.V) -> CGPoint {
                        locate([v.x*cos(t)-v.y*sin(t),v.x*sin(t)+v.y*cos(t)])
                    }
                    var path = Path()
                    if let arc = arcs.first { path.move(to:rotate(arc.a)) }
                    for arc in arcs { path.addCurve(to:rotate(arc.d),control1:rotate(arc.b),control2:rotate(arc.c)) }
                    return path
                }
                if !p.outer.isEmpty { ctx.stroke(outline(p.outer),with:.color(.cyan)) }
                let rim = outline(p.inner)
                ctx.fill(rim,with:.color(.orange.opacity(0.4)))
                ctx.stroke(rim,with:.color(.orange))
                let wheel = DrivePlayground.V(0,p.pitch+f.liftMM)
                ctx.fill(.circle(center:locate(wheel),radius:p.roller*scale),with:.color(f.state == .free ? .red : .white))
                if let point = f.contactPointMM {
                    let end = wheel - simd_normalize(wheel-point)*min(0.8*p.pitch,p.roller+f.normalN)
                    ctx.strokeLine(locate(point),locate(end),color:.mint,width:2)
                    ctx.fill(.circle(center:locate(point),radius:2.5),with:.color(.mint))
                }
            }
            let output = polar(angle,r-12)
            ctx.strokeLine(center,output,color:.cyan,width:2)
            let handle = polar(study.handle,r-5)
            ctx.strokeLine(center,handle,color:.white.opacity(0.5),width:3)
            ctx.fill(.circle(center:center,radius:5),with:.color(.cyan))
            ctx.fill(.circle(center:handle,radius:5),with:.color(study.note.isEmpty ? .yellow:.orange))
        }.contentShape(Circle()).gesture(
            DragGesture(minimumDistance:0).onChanged { drag in
                let x = 69-drag.location.x, y = 69-drag.location.y
                guard hypot(x,y)>10 else { return }
                let angle = atan2(x,y)*180/Double.pi
                let position = angle < 0 ? angle+360 : angle
                if start == nil {
                    turn(position)
                } else {
                    turn(min(360,max(0,study.handle+(position-(start ?? position)).remainder(dividingBy:360))))
                }
                start = position
            }.onEnded { _ in start = nil }
        ).help("Drag the handle. Cyan marks the shaft, mint marks roller contact and red shows separation.")
    }
}

private struct DriveChart: View {
    let study: DrivePlayground.Session
    var body: some View {
        Canvas { ctx,size in
            let samples = study.result.frames
            let peak = max(0.001,samples.map{ abs($0.torqueNM) }.max() ?? 0)
            func x(_ a:Double) -> CGFloat { size.width * a/360 }
            func y(_ t:Double) -> CGFloat { size.height*(0.5 - 0.46*t/peak) }
            ctx.strokeLine(.init(x:0,y:y(0)),.init(x:size.width,y:y(0)), color:.secondary.opacity(0.45))
            if let stop = study.result.firstStop {
                ctx.fill(Path(CGRect(x:x(stop.degrees),y:0,width:size.width-x(stop.degrees),height:size.height)),with:.color(.red.opacity(0.18)))
            }
            for f in samples where f.followers.contains(where: { $0.state == .free }) {
                ctx.strokeLine(.init(x:x(f.degrees),y:0),.init(x:x(f.degrees),y:size.height),color:.orange.opacity(0.18))
            }
            var path = Path()
            path.addLines(samples.map { CGPoint(x:x($0.degrees),y:y($0.torqueNM)) })
            ctx.stroke(path,with:.color(.teal),lineWidth:1.6)
            let cursor = x(study.frame.degrees)
            ctx.strokeLine(CGPoint(x:cursor,y:0),CGPoint(x:cursor,y:size.height),color:.primary,width:1.4)
        }.help("Input torque across one forward turn. Orange indicates separation. Red indicates unreachable motion.")
    }
}
