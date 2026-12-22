import SwiftUI
import MacCadCore
import MacCadSketch
import simd

/// MOD-78. A one-input tree. The driver command is a signed shaft angle, not time.
/// Nominal mesh geometry takes precedence over declared rates in automatic mode.
enum ConnectedDrive {
    struct Shaft: Encodable, Sendable {
        let joint: Int
        let name: String
        let parent: Int? // upstream row, not a CompoundMotion parent
        let ratio: Double // signed relative output / input
        let lash: Double // full angular free play at this shaft
        var driverTeeth: Int?
        var drivenTeeth: Int?
    }

    struct Network: Sendable {
        let shafts: [Shaft]
        let geometry: Bool
        let rose: Bool

        init(shafts: [Shaft], geometry: Bool = false, rose: Bool = false) throws {
            guard (2...64).contains(shafts.count) else { throw MCPFailure("Choose a drive with 2–64 continuous shafts.") }
            var gains = [Double]()
            for (i, shaft) in shafts.enumerated() {
                let gain: Double
                if let parent = shaft.parent, parent >= 0, parent < i {
                    gain = gains[parent] * shaft.ratio
                } else if i == 0, shaft.parent == nil, shaft.ratio == 1 {
                    gain = 1
                } else { throw MCPFailure("Choose one input and order the stages from driver to output.") }
                guard (1e-6...1e6).contains(abs(gain)), (0...180).contains(shaft.lash) else {
                    throw MCPFailure("Reduce the ratio or free play on \(shaft.name).")
                }
                gains.append(gain)
            }
            self.shafts = shafts
            self.geometry = geometry
            self.rose = rose
        }

        /// Build a rooted tree in increasing path length. Parallel branches share
        /// their parent's torque budget. A second path to a shaft is indeterminate.
        static func read(_ rig: CompoundMotion, wheels: [CompoundGearCheck.Wheel], declared: Bool) throws -> Network {
            guard rig.flexibleMotion == nil, rig.machine == nil, rig.writingBank == nil, !rig.hasAlmanac,
                  rig.joints.allSatisfy({ $0.pickup == nil && $0.stepDegrees == nil }) else {
                throw MCPFailure("Choose a continuous drive without indexing, calendar, writing or machine controls.")
            }
            let ids = rig.joints.indices.filter {
                let j = rig.joints[$0]
                return !j.linear && j.track == nil && j.swing == nil && abs(j.ratios.x) > 1e-8
            }
            guard let first = ids.first, ids.count > 1 else {
                throw MCPFailure("Give at least two continuous rotary joints a drive ratio in Compound Motion.")
            }
            let source = rig.joints[first].ratios.x
            guard abs(source) >= 1e-4 else { throw MCPFailure("Choose a larger input drive ratio.") }
            var rows = [Shaft(joint:first, name:rig.joints[first].name, parent:nil, ratio:1, lash:0)]
            let enabled = wheels.filter { $0.unsupported == nil }
            if declared || enabled.count < 2 || rig.roseEngine != nil {
                for (parent,id) in ids.dropFirst().enumerated() {
                    let j = rig.joints[id]
                    rows.append(.init(joint:id, name:j.name, parent:parent,
                                      ratio:j.ratios.x / rig.joints[ids[parent]].ratios.x, lash:rig.roseEngine != nil && id == 3 ? 0:0.5))
                }
                return try Network(shafts:rows,rose:rig.roseEngine != nil)
            }
            let checks = try CompoundGearCheck(enabled)
            var owners = [CADID:Int]()
            for id in ids {
                for body in rig.joints[id].bodies { owners[body] = id }
            }
            let gears = Dictionary(uniqueKeysWithValues: enabled.map { ($0.id, $0.gear) })
            var edges = [Int:[(target:Int, wheel:CADID, mate:CADID)]]()
            for pair in checks.pairs {
                guard let a = owners[pair.first], let b = owners[pair.second], a != b else { continue }
                if let issue = pair.issues.first {
                    throw MCPFailure("\(pair.driver) → \(pair.driven) · \(issue)")
                }
                edges[a,default:[]].append((b, pair.first, pair.second))
                edges[b,default:[]].append((a, pair.second, pair.first))
            }
            var cursor = 0, visited: Set<Int> = [first]
            while cursor < rows.count {
                let current = rows[cursor].joint
                for link in edges[current] ?? [] {
                    if let parent = rows[cursor].parent, rows[parent].joint == link.target { continue }
                    guard visited.insert(link.target).inserted else {
                        throw MCPFailure("More than one path drives \(rig.joints[link.target].name). Use one mesh per connection.")
                    }
                    guard let a = gears[link.wheel], let b = gears[link.mate] else { throw MCPFailure("Missing mesh.") }
                    let joint = rig.joints[link.target]
                    let same = simd_dot(rig.joints[current].axis, joint.axis) > 0
                    let k = Double(a.teeth) / Double(b.teeth)
                    let lash = (a.toothThinning + b.toothThinning) * 360 / (.pi * b.pitchDiameter)
                    rows.append(.init(joint:link.target,name:joint.name,parent:cursor,ratio:same ? -k:k,
                                      lash:lash,driverTeeth:a.teeth,drivenTeeth:b.teeth))
                }
                cursor += 1
            }
            if let missing = ids.first(where:{ !visited.contains($0) }) {
                throw MCPFailure("\(rig.joints[missing].name) has no external spur path from \(rows[0].name). Align the teeth or select declared ratios.")
            }
            return try Network(shafts:rows, geometry:true)
        }
    }

    struct Settings: Codable, Equatable, Sendable {
        var rpm = 30.0
        var efficiency = 0.94
        var dragNM = 0.02
        var loadNM = 1.0
        var torqueLimitNM = 2.0
        var backlashDegrees: Double?
        var declared = false
        var overrides: [Override] = []
    }

    struct Override: Codable, Equatable, Sendable {
        let joint: Int
        var loadNM: Double?
        var dragNM: Double?
        var efficiency: Double?
        var torqueLimitNM: Double?
        var backlashDegrees: Double?
    }

    struct Reading: Encodable, Sendable {
        let joint: Int
        var degrees: Double
        var rpm: Double
        var torqueNM: Double
        var demandNM: Double
        let loadNM: Double
        let dragNM: Double
        let efficiency: Double
        let backlashDegrees: Double
        let torqueLimitNM: Double?
        var takingUp: Bool
    }

    struct Frame: Encodable, Sendable {
        let requestedDegrees: Double
        let reachedDegrees: Double
        let inputW: Double
        let outputW: Double
        let lossW: Double
        let stop: String?
        let shafts: [Reading]
    }

    struct Session: Sendable {
        let network: Network
        let settings: Settings
        private let gains: [Double]
        let overload: String?
        var frame: Frame
        var dynamics: DynamicDrive?
        var elapsed = 0.0
        var playing = false
        var reverse = false
        var slow = false

        init(_ network: Network, _ settings: Settings) throws {
            guard (0.1...3600).contains(settings.rpm), (0.25...1).contains(settings.efficiency),
                  (0...10000).contains(settings.loadNM), (0...10000).contains(settings.dragNM),
                  (0...10000).contains(settings.torqueLimitNM), (0...180).contains(settings.backlashDegrees ?? 0) else {
                throw MCPFailure("Check the input speed, efficiency, torque and backlash limits.")
            }
            self.network = network
            self.settings = settings
            let shafts = network.shafts
            let ids = Set(shafts.map(\.joint))
            guard Set(settings.overrides.map(\.joint)).count == settings.overrides.count,
                  settings.overrides.allSatisfy({ ids.contains($0.joint) }) else {
                throw MCPFailure("Specify each shaft override once by its zero-based joint number.")
            }
            let parents = Set(shafts.compactMap(\.parent))
            var rows = [Reading](), gains = [Double]()
            for (i, shaft) in shafts.enumerated() {
                let o = settings.overrides.first { $0.joint == shaft.joint }
                let load = o?.loadNM ?? (parents.contains(i) ? 0:settings.loadNM)
                let drag = o?.dragNM ?? settings.dragNM
                let efficiency = i == 0 ? 1 : o?.efficiency ?? settings.efficiency
                let locked = network.rose && shaft.joint == 3
                let lash = (i == 0 || locked) ? 0 : o?.backlashDegrees ?? settings.backlashDegrees ?? shaft.lash
                if locked, let play = o?.backlashDegrees, play != 0 {
                    throw MCPFailure("Keep the registration between dial and rosette fixed. Adjust the spindle play instead.")
                }
                let limit = o?.torqueLimitNM ?? (i == 0 ? settings.torqueLimitNM:nil)
                guard (0...10000).contains(load), (0...10000).contains(drag), (0.25...1).contains(efficiency),
                      (0...180).contains(lash), (0...10000).contains(limit ?? 0),
                      i > 0 || (o?.efficiency == nil && o?.backlashDegrees == nil && o?.torqueLimitNM == nil) else {
                    throw MCPFailure("Check settings on \(shaft.name). Use the common input limit and change mesh settings only on driven shafts.")
                }
                rows.append(.init(joint:shaft.joint,degrees:0,rpm:0,torqueNM:0,demandNM:0,
                                  loadNM:load,dragNM:drag,efficiency:efficiency,backlashDegrees:lash,
                                  torqueLimitNM:limit,takingUp:false))
                gains.append((shaft.parent.map { gains[$0] } ?? 1) * shaft.ratio)
            }
            self.gains = gains
            let demand = Self.reflect(shafts, rows, active:[Bool](repeating:true,count:rows.count))
            var warning: String?
            for i in rows.indices.reversed() {
                rows[i].demandNM = demand[i]
                if demand[i] > (rows[i].torqueLimitNM ?? .infinity) {
                    warning = shafts[i].name
                }
            }
            overload = warning
            frame = .init(requestedDegrees:0,reachedDegrees:0,inputW:0,outputW:0,lossW:0,stop:nil,shafts:rows)
        }

        private static func reflect(_ shafts:[Shaft], _ rows:[Reading], active:[Bool]) -> [Double] {
            var demand = rows.indices.map { active[$0] ? rows[$0].loadNM + rows[$0].dragNM : 0 }
            for i in rows.indices.reversed() {
                if let p = shafts[i].parent {
                    demand[p] += demand[i] * abs(shafts[i].ratio) / rows[i].efficiency
                }
            }
            return demand
        }

        /// The travel before each shaft starts is the sum of preceding free
        /// play plus the distance from this shaft to its next flank, referred
        /// to the input. Test demand only at those exact transitions.
        mutating func move(_ commanded: Double) {
            playing = false
            let start = frame.reachedDegrees
            let delta = commanded - start, amount = abs(delta)
            guard amount > 1e-12 else {
                var rows = frame.shafts
                for i in rows.indices { rows[i].rpm = 0; rows[i].torqueNM = 0; rows[i].takingUp = false }
                frame = .init(requestedDegrees:commanded,reachedDegrees:start,inputW:0,outputW:0,lossW:0,stop:nil,shafts:rows)
                return
            }
            let sign = delta > 0 ? 1.0 : -1.0
            let shafts = network.shafts
            var rows = frame.shafts
            var starts = [Double](repeating:0,count:rows.count)
            for i in rows.indices {
                guard let p = shafts[i].parent else { continue }
                let offset = rows[p].degrees * shafts[i].ratio - rows[i].degrees
                let advance = offset * (gains[i]*sign > 0 ? 1 : -1)
                starts[i] = starts[p] + max(0, rows[i].backlashDegrees/2 - advance) / abs(gains[i])
            }
            var distance = amount, stop: String?
            var active = [Bool](repeating:false,count:rows.count)
            var torque = [Double](repeating:0,count:rows.count)
            for t in Set(starts).sorted() where t < amount {
                active = starts.map { $0 <= t }
                torque = Self.reflect(shafts,rows,active:active)
                if let i = rows.indices.first(where:{ torque[$0] > (rows[$0].torqueLimitNM ?? .infinity) }) {
                    distance = t
                    stop = shafts[i].name
                    break
                }
            }
            var output = 0.0
            for i in rows.indices {
                rows[i].degrees += sign*gains[i]*max(0,distance-starts[i])
                rows[i].rpm = active[i] && stop == nil ? sign*settings.rpm*gains[i] : 0
                rows[i].torqueNM = torque[i]
                rows[i].takingUp = !active[i]
                output += abs(rows[i].rpm) * rows[i].loadNM * .pi / 30
            }
            let input = torque[0] * abs(rows[0].rpm) * .pi / 30
            frame = .init(requestedDegrees:commanded,reachedDegrees:start+sign*distance,inputW:input,
                          outputW:output,lossW:max(0,input-output),stop:stop,shafts:rows)
        }

        mutating func tick(seconds: Double) {
            if let dynamics {
                seek(elapsed + seconds / (slow ? 8 : 1))
                playing = elapsed < dynamics.setup.duration
                return
            }
            let delta = seconds*settings.rpm*6/(slow ? 8:1)
            let target = frame.reachedDegrees + (reverse ? -delta : delta)
            move(max(-36000,min(36000,target)))
            playing = frame.stop == nil && abs(target) < 36000
        }

        var spindleDegrees: Double? {
            network.rose ? frame.shafts.first(where: { $0.joint == 2 })?.degrees : nil
        }

        func pose(_ rig: CompoundMotion) -> [CADID:MotorDrive.Motion] {
            var model = rig
            let rows = frame.shafts
            let output = rig.roseEngine == nil ? rows.last! : (rows.first { $0.joint == 2 } ?? rows.last!)
            let phase = output.degrees / rig.joints[output.joint].ratios.x
            for i in model.joints.indices {
                model.joints[i].ratios.x *= phase
            }
            if let rose = rig.roseEngine {
                model.roseEngine = nil
                let travel = rose.travel(output.degrees)
                model.joints[1].ratios.x = travel
                if rig.joints.count > 4, rig.joints[4].pivot == [0,0,34], rig.joints[4].ratios == .zero {
                    model.joints[4].ratios.x = atan2(travel,66)*180/Double.pi
                }
            }
            for row in rows { model.joints[row.joint].ratios.x = row.degrees }
            model.mechanicalScore = nil
            var poses = model.pose([1,0,0])
            // The scaled joint ratios above encode shaft angles, but followers
            // use the actual barrel angle rather than that unit input.
            if let barrel = rows.first(where: { $0.joint == 0 }) {
                rig.mechanicalScore?.apply(barrel.degrees, poses: &poses)
            }
            return poses
        }
    }
}

extension SceneDocument {
    func connectedSession(_ settings: ConnectedDrive.Settings) throws -> ConnectedDrive.Session {
        guard let rig = part.package.manifest.compoundMotion else { throw MCPFailure("Open Torino or a saved Compound Motion drive.") }
        let wheels = CompoundGearCheck.wheels(in:part)
        return try .init(.read(rig,wheels:wheels,declared:settings.declared),settings)
    }

    var initialDriveSettings: ConnectedDrive.Settings {
        // The cam is speed increasing. Use a light engraving load at its output.
        .init(loadNM: part.package.manifest.compoundMotion?.roseEngine == nil ? 1 : 0.05)
    }

    func openConnectedDrive() {
        guard canOpenCompound else { return }
        do { displayConnected(try connectedSession(initialDriveSettings)) }
        catch { report(error) }
    }

    func openSteadyDrive(_ study: ConnectedDrive.Session) {
        var setup = initialDriveSettings
        setup.declared = study.settings.declared
        do { displayConnected(try connectedSession(setup)) }
        catch { report(error) }
    }

    func displayConnected(_ session: ConnectedDrive.Session) {
        guard connectedStudy != nil || canOpenCompound,
              let rig = part.package.manifest.compoundMotion else { return }
        compoundPose = session.pose(rig)
        compoundState = .init(angle:session.frame.reachedDegrees)
        connectedStudy = session
        if !session.playing {
            compoundTask?.cancel()
            compoundTask = nil
        } else if compoundTask == nil {
            compoundTask = Task { @MainActor [weak self] in
                var last = ProcessInfo.processInfo.systemUptime
                while !Task.isCancelled {
                    do { try await Task.sleep(for:.milliseconds(33)) } catch { return }
                    guard let self, var state = self.connectedStudy, state.playing else { return }
                    let now = ProcessInfo.processInfo.systemUptime
                    state.tick(seconds:now-last)
                    last = now
                    self.displayConnected(state)
                }
            }
        }
    }
}

extension MacCadMCP {
    static let connectedDriveTool: Tool = {
        let shaft = modelingObject([
            "joint":intRange(0...255), "loadNM":range(0...10000), "dragNM":range(0...10000),
            "efficiency":range(0.25...1), "torqueLimitNM":range(0...10000), "backlashDegrees":range(0...180)
        ], requiring:["joint"])
        return tool("connected_drive","""
            Analyze one rotary input driving a tree of supported straight external gear pairs on a saved compound rig.
            Declared mode uses adjacent continuous rotary joints in saved order. Automatic mode falls back to declared
            rates for rose engines or rigs with fewer than two supported gears. First shaft drives. Auxiliary channels zero.
            rpm (30) is input magnitude. handleDegrees are absolute input shaft positions from zero, including reversals.
            loadNM (1, or 0.05 on a rose engine) at each leaf, dragNM (0.02) per shaft, efficiency (0.94) per stage, torqueLimitNM (2) at input.
            Full backlashDegrees at each driven shaft defaults to tooth thinning at the pitch circle or 0.5° in declared mode.
            overrides reference zero-based compound joint indices. Only drag and load override the input.
            analyze returns a fresh study. show also previews the last pose. advance adds commands to the displayed study.
            play resumes a shown study, optionally setting reverse or slow (one eighth speed). pause freezes playback.
            inspect reads and close discards the preview. detail adds world transforms and requested frames.
            Shaft parent is the zero-based upstream row. demandNM is fully engaged demand. torqueNM is current demand
            including attempted torque at a stop. All results are quasi-static estimates, without collision or strength validation.
            """, ["revision":integer,"action":choice(["analyze","show","advance","play","pause","inspect","close"]), "reverse":boolean, "slow":boolean,
                  "handleDegrees":array(range(-36000...36000),min:1,max:720),
                  "rpm":range(0.1...3600),"efficiency":range(0.25...1),
                  "loadNM":range(0...10000),"dragNM":range(0...10000),"torqueLimitNM":range(0...10000),
                  "backlashDegrees":range(0...180),"declared":boolean,"overrides":array(shaft,min:0,max:64),
                  "detail":boolean], requiring:["revision","action"])
    }()

    func connectedDrive(_ args:Arguments, in doc:SceneDocument) async throws -> Object {
        let revision: UInt64 = try args.required("revision")
        let action: String = try args.required("action")
        guard revision == doc.part.package.manifest.revision, !doc.saving,
              !doc.editing || doc.connectedStudy != nil else {
            throw MCPFailure("Read the current revision and close other edits or playback.")
        }
        guard doc.connectedStudy?.dynamics == nil || action == "analyze" else {
            throw MCPFailure("Use dynamic_drive to control or close this timed study.")
        }
        var session: ConnectedDrive.Session
        let detail = try args.optional("detail") ?? false
        let commands: [Double] = try args.optional("handleDegrees") ?? []
        if args.has("handleDegrees") {
            guard (1...720).contains(commands.count), commands.allSatisfy({ abs($0) <= 36000 }) else {
                throw MCPFailure("Send 1–720 absolute angles within ±36,000°.")
            }
        }
        switch action {
        case "close","inspect","advance","play","pause":
            var keys: Set<String> = ["document","action","revision","detail"]
            if action == "play" { keys.formUnion(["reverse","slow"]) }
            if action == "advance" {
                keys.insert("handleDegrees")
                guard !commands.isEmpty else { throw MCPFailure("Supply handleDegrees to advance the drive.") }
            }
            try args.requireKeys(keys,"Use show to change the drive setup.")
            if action == "close" {
                if doc.connectedStudy != nil { doc.closeCompound() }
                return ["revision":revision,"active":false]
            }
            guard let study = doc.connectedStudy else { throw MCPFailure("Show a connected drive first.") }
            session = study
            if action == "play" {
                session.reverse = try args.optional("reverse") ?? session.reverse
                session.slow = try args.optional("slow") ?? session.slow
                session.playing = true
            } else if action == "pause" { session.playing = false }
        case "show","analyze":
            guard !args.hasAny(["reverse","slow"]) else { throw MCPFailure("Use reverse and slow with play.") }
            var settings = doc.initialDriveSettings
            settings.rpm = try args.optional("rpm") ?? settings.rpm
            settings.efficiency = try args.optional("efficiency") ?? settings.efficiency
            settings.dragNM = try args.optional("dragNM") ?? settings.dragNM
            settings.loadNM = try args.optional("loadNM") ?? settings.loadNM
            settings.torqueLimitNM = try args.optional("torqueLimitNM") ?? settings.torqueLimitNM
            settings.backlashDegrees = try args.optional("backlashDegrees")
            settings.declared = try args.optional("declared") ?? false
            settings.overrides = try args.optional("overrides") ?? []
            session = try doc.connectedSession(settings)
        default: throw MCPFailure("Choose analyze, show, advance, play, pause, inspect or close.")
        }
        var frames = [ConnectedDrive.Frame]()
        for h in commands {
            session.move(h)
            if detail { frames.append(session.frame) }
        }
        if ["show","advance","play","pause"].contains(action) {
            guard doc.connectedStudy != nil || doc.canOpenCompound else { throw MCPFailure("Close other playback and edits first.") }
            doc.displayConnected(session)
        }
        var result: Object = ["revision":revision, "active":doc.connectedStudy != nil,
                              "playing":session.playing,"reverse":session.reverse,"slow":session.slow,
                              "settings":try json(session.settings),"shafts":try json(session.network.shafts),
                              "source":session.network.geometry ? "spur":"declared","pose":try json(session.frame)]
        if let spindle = session.spindleDegrees { result["spindleDegrees"] = spindle }
        if let overload = session.overload { result["overload"] = overload }
        if detail, let rig = doc.part.package.manifest.compoundMotion {
            result["frames"] = try json(frames)
            let poses = session.pose(rig)
            result["transforms"] = try poses.keys.sorted().map { ["body":$0.description,"transform":try json(poses[$0]!.transform)] as Object }
        }
        return result
    }
}

struct ConnectedDrivePanel: View {
    @ObservedObject var document: SceneDocument
    let study: ConnectedDrive.Session
    @CurrentWorkspaceStyle private var style
    @State private var tuning = false
    @State private var timing = false
    private func control(_ key:WritableKeyPath<ConnectedDrive.Session,Bool>) -> Binding<Bool> {
        Binding(get:{ study[keyPath:key] },set:{ value in
            guard var session = document.connectedStudy else { return }
            session[keyPath:key] = value
            document.displayConnected(session)
        })
    }

    private func move(_ commanded: Double) {
        guard var state = document.connectedStudy else { return }
        state.move(commanded)
        document.displayConnected(state)
    }

    private func action(_ title: String, _ icon: String, _ handler: @escaping () -> Void) -> some View {
        Button(action:handler) { Label(title,systemImage:icon).labelStyle(.iconOnly).frame(width:16) }
            .help(title)
    }

    private var header: some View {
        HStack {
            action(study.playing ? "Pause":"Play",study.playing ? "pause.fill":"play.fill") {
                if let drive = study.dynamics, study.elapsed >= drive.setup.duration {
                    var replay = study
                    replay.seek(0)
                    replay.playing = true
                    document.displayConnected(replay)
                } else { control(\.playing).wrappedValue.toggle() }
            }
            if study.dynamics == nil {
                action("Reverse","arrow.left.arrow.right") { control(\.reverse).wrappedValue.toggle() }
                Text(study.reverse ? "Reverse":"Forward")
            }
            Toggle("Slow",isOn:control(\.slow))
            Divider().frame(height:14)
            Text(study.network.geometry ? "Spur mesh":"Declared ratios").foregroundStyle(.secondary)
            Spacer()
            Button("Dynamics",systemImage:"waveform.path.ecg") { control(\.playing).wrappedValue = false; timing = true }
                .popover(isPresented:$timing) {
                    DriveDynamicsSetup(document:document,study:study,
                        setup:study.dynamics?.setup ?? .init(declared:study.settings.declared),shown:$timing)
                }
            if study.dynamics != nil {
                Button("Static") { document.openSteadyDrive(study) }
            } else {
                Button("Setup",systemImage:"slider.horizontal.3") { control(\.playing).wrappedValue = false; tuning = true }
                    .popover(isPresented:$tuning) {
                        ConnectedSettings(document:document, study:study, settings:study.settings, shown:$tuning)
                    }
            }
            action("Rewind","backward.end.fill") {
                if study.dynamics != nil {
                    var reset = study
                    reset.playing = false
                    reset.seek(0)
                    document.displayConnected(reset)
                    return
                }
                if let fresh = try? ConnectedDrive.Session(study.network,study.settings) { document.displayConnected(fresh) }
            }
            Button("Done") { document.closeCompound() }
        }
    }

    private func gauge(_ i: Int) -> some View {
        let shaft = study.network.shafts[i], r = study.frame.shafts[i]
        let overloaded = study.dynamics == nil && r.demandNM > (r.torqueLimitNM ?? .infinity)
        let tint: Color = overloaded ? .orange : r.takingUp ? .secondary : (i == 0 ? .cyan : .mint)
        return HStack(spacing:8) {
            ZStack {
                Circle().strokeBorder(tint.opacity(0.35),lineWidth:4)
                Circle().trim(from:0.02,to:0.27).stroke(tint,lineWidth:3).padding(2)
                Capsule().fill(tint).frame(width:3,height:11).offset(y:-10)
                Circle().fill(tint).frame(width:6,height:6)
            }.rotationEffect(.degrees(-r.degrees)).frame(width:34,height:34)
            VStack(alignment:.leading,spacing:2) {
                Text(shaft.name).fontWeight(.semibold).lineLimit(1)
                Text(String(format:"%+.1f rpm   %.3f Nm",r.rpm,r.torqueNM))
                Text(r.takingUp ? "Taking up play":String(format:"%+.1f°   ×%+.3g",r.degrees,shaft.ratio))
                    .foregroundStyle(.secondary)
            }.font(.caption.monospacedDigit())
        }
        .frame(width:178,alignment:.leading).padding(8)
        .background(tint.opacity(0.08),in:RoundedRectangle(cornerRadius:10))
        .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(tint.opacity(0.25)))
        .help(study.dynamics.map { String(format:"%.3g kg · %.4g kg·m² · %d bodies use default density",
            $0.shafts[i].massKg, $0.shafts[i].inertiaKgM2, $0.shafts[i].fallbackBodies) }
            ?? String(format:"Joint %d · %.3f° free play · %.3f Nm engaged",r.joint,r.backlashDegrees,r.demandNM))
    }

    private var power: some View {
        let f = study.frame
        return HStack {
            Text(String(format:"%.2f W in   %.2f W out   %.2f W lost",f.inputW,f.outputW,f.lossW))
            Spacer()
            if let stop = f.stop {
                Text("Torque stop · \(stop)").foregroundStyle(.orange)
            } else if let alert = study.overload {
                Text("Overload at engagement · \(alert)").foregroundStyle(.orange)
            } else {
                Text(String(format:"%.3f / %.3f Nm engaged",f.shafts[0].demandNM,study.settings.torqueLimitNM))
            }
        }.font(.caption.monospacedDigit())
    }

    private var range: ClosedRange<Double> {
        let span = max(360,ceil(abs(study.frame.reachedDegrees)/360)*360)
        return -span...span
    }

    var body: some View {
        VStack(spacing:7) {
            header
            ScrollView(.horizontal) {
                HStack(spacing:7) {
                    ForEach(study.network.shafts.indices,id:\.self) { i in
                        if let parent = study.network.shafts[i].parent {
                            if parent + 1 == i { Image(systemName:"chevron.right").foregroundStyle(.secondary) }
                            else { Text("from \(study.network.shafts[parent].name) →").font(.caption) }
                        }
                        gauge(i)
                    }
                }
            }
            if let drive = study.dynamics {
                DynamicDriveTrace(drive:drive,time:study.elapsed)
                Slider(value:Binding(get:{study.elapsed},set:{ time in
                    var session = study
                    session.playing = false
                    session.seek(time)
                    document.displayConnected(session)
                }),in:0...drive.setup.duration).accessibilityLabel("Time in seconds")
            } else {
                power
                Slider(value:Binding(get:{ study.frame.reachedDegrees },set:{ move($0) }),in:range)
                    .accessibilityLabel("Input shaft degrees")
            }
        }.padding(12).background(style.ledger).tint(style.controlTint).font(.callout)
    }
}

private struct ConnectedSettings: View {
    @ObservedObject var document: SceneDocument
    let study: ConnectedDrive.Session
    @State var settings: ConnectedDrive.Settings
    @Binding var shown: Bool
    @State private var selected = 0
    @State private var error = ""

    private func field(_ label: String,_ value: Binding<Double>) -> some View {
        HStack {
            Text(label)
            Spacer()
            TextField(label,value:value,format:.number.grouping(.never)).frame(width:88)
        }
    }

    private func optional(_ label:String,_ value:Binding<Double?>,_ fallback:Double) -> some View {
        HStack {
            Toggle(label,isOn:Binding(get:{value.wrappedValue != nil},set:{ enabled in value.wrappedValue = enabled ? fallback:nil }))
            Spacer()
            TextField(label,value:Binding(get:{value.wrappedValue ?? fallback},set:{value.wrappedValue = $0}),
                      format:.number.grouping(.never)).frame(width:88).disabled(value.wrappedValue == nil)
        }
    }

    private func edit(_ id:Int,_ key:WritableKeyPath<ConnectedDrive.Override,Double?>) -> Binding<Double?> {
        Binding(get:{ settings.overrides.first { $0.joint == id }?[keyPath:key] },set:{ v in
            if let i = settings.overrides.firstIndex(where:{ $0.joint == id }) {
                settings.overrides[i][keyPath:key] = v
            } else {
                var o = ConnectedDrive.Override(joint:id)
                o[keyPath:key] = v
                settings.overrides.append(o)
            }
        })
    }

    var body: some View {
        let row = study.frame.shafts[selected]
        let id = row.joint
        VStack(alignment:.leading,spacing:9) {
            Text("Drive and losses").font(.headline)
            Toggle("Use declared ratios in joint order",isOn:$settings.declared)
            field("Input speed (rpm)",$settings.rpm)
            field("Input limit (Nm)",$settings.torqueLimitNM)
            field("Resistance per output (Nm)",$settings.loadNM)
            field("Shaft drag (Nm)",$settings.dragNM)
            field("Efficiency per stage (0.25–1)",$settings.efficiency)
            optional("Override free play (°)",$settings.backlashDegrees,0.5)
            Divider()
            Picker("Shaft",selection:$selected) {
                ForEach(study.network.shafts.indices,id:\.self) { i in
                    Text(study.network.shafts[i].name).tag(i)
                }
            }
            optional("Load (Nm)",edit(id,\.loadNM),row.loadNM)
            optional("Drag (Nm)",edit(id,\.dragNM),row.dragNM)
            if selected > 0 {
                optional("Limit (Nm)",edit(id,\.torqueLimitNM),settings.torqueLimitNM)
                optional("Efficiency",edit(id,\.efficiency),row.efficiency)
                if !study.network.rose || id != 3 {
                    optional("Free play (°)",edit(id,\.backlashDegrees),row.backlashDegrees)
                }
            }
            Text("Constant speed between stops. Turn back to take up the opposite flank. Settings last until Done.")
                .font(.caption).foregroundStyle(.secondary)
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                Button("Cancel") { shown = false }
                Spacer()
                Button("Apply and reset") {
                    do {
                        document.displayConnected(try document.connectedSession(settings))
                        shown = false
                    } catch { self.error = error.localizedDescription }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(16).frame(width:340).textFieldStyle(.roundedBorder).font(.callout)
    }
}
