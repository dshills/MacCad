import SwiftUI
import MacCadCore
import MacCadSketch
import simd

extension SceneDocument {
    var canBeginMotor: Bool {
        canStartFeature && !saving && !isExporting && !commandSearch && featureInsertion == nil
            && !part.assembledBodies.isEmpty && viewportSection == nil && blueprintSplit == nil
    }

    func beginMotor() {
        guard canBeginMotor else { return }
        finishMeasurement()
        motorEditorID = UUID()
    }

    // The motor editor temporarily suspends Studio just like other drafts.
    // Keep the saved lighting and framing intact when the preview closes.
    func playSavedDrive() {
        guard canBeginMotor, let drive = part.package.manifest.motorDrive else { return }
        do {
            let motion = try drive.resolve(in: part)
            beginMotor()
            playbackDrive = motion
            playMotor(motion)
        } catch { report(error) }
    }

    func playSavedExplosion() {
        guard canEditExplodedView, !isExporting, part.package.manifest.explodedView != nil else { return }
        beginExplodedView()
        playExplosion()
    }

    func pauseMotor() {
        motorTask?.cancel()
        motorTask = nil
        motorPlaying = false
    }

    func editPlayingDrive() {
        guard playbackDrive != nil else { return }
        pauseMotor()
        handCrank = nil
        playbackDrive = nil
        playbackRate = 1
        playbackLoops = false
    }

    func closeMotor() {
        clearSimulationOverlay()
        guard motorEditorID != nil else { return }
        pauseMotor()
        handCrank = nil
        playbackDrive = nil
        playbackRate = 1
        playbackLoops = false
        motorPose = [:]
        motorFraction = 0
        motorEditorID = nil
        automatedMotor = false
    }

    func positionMotor(_ motion: MotorDrive.Resolved, at fraction: Double) {
        motorFraction = min(1, max(0, fraction))
        motorPose = motion.pose(at: motorFraction)
        if simulationDrive != nil {
            let gap = motion.steps.first(where: { $0.indexer != nil })?.indexer?.gap(at: motion.drive.clock.position(motorFraction))
            if simulationGapMM != gap { simulationGapMM = gap }
        }
    }

    func turnMotor(_ motion: MotorDrive.Resolved, radians: Double) {
        pauseMotor()
        let clock = motion.drive.clock
        guard !clock.stalled else { return }
        let position = min(1,max(0,clock.position(motorFraction) + radians / motion.inputAngle))
        positionMotor(motion, at: clock.seconds(at: position) / clock.duration)
    }

    func playMotor(_ motion: MotorDrive.Resolved) {
        pauseMotor()
        handCrank = nil
        if motorFraction == 1 { positionMotor(motion, at: 0) }
        let duration = motion.duration / playbackRate
        let start = ProcessInfo.processInfo.systemUptime - motorFraction * duration
        motorPlaying = true
        motorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.motorEditorID != nil {
                let fraction = (ProcessInfo.processInfo.systemUptime - start) / duration
                self.positionMotor(motion, at: self.playbackLoops ? fraction.truncatingRemainder(dividingBy: 1) : fraction)
                if fraction >= 1 && !self.playbackLoops { self.pauseMotor(); break }
                do { try await Task.sleep(for: .milliseconds(16)) } catch { break }
            }
        }
    }
}

extension MotorDrive.Kind {
    var title: String {
        switch self {
        case .motor: "Motor"
        case .gear: "Gear mate"
        case .worm: "Worm wheel"
        case .belt: "Open belt"
        case .crossedBelt: "Crossed belt"
        case .rack: "Rack and pinion"
        case .feed: "Linear feed"
        case .orbit: "Orbit"
        case .carrier: "Planet carrier"
        case .lockedCarrier: "Carrier · Direct drive"
        case .planet: "Planet gear"
        case .rotateTrack: "Rotation track"
        case .slideTrack: "Slide track"
        }
    }
}

struct MotorEditor: View {
    @ObservedObject var document: SceneDocument
    @State private var draft: MotorDrive
    @State private var selected = 0
    @State private var message: String?
    @State private var filter = ""
    @State private var scan: Task<Void, Never>?
    @State private var samples = 9
    @State private var continuous = false
    @State private var watchedBody: CADID?
    @State private var minimum = 0.0
    @State private var budget = 4096
    @State private var sweep: MotorDrive.Resolved.Sweep?
    enum Tab { case stages, clearance, space, simulation }
    @State private var tab: Tab
    @State private var resolved: Result<MotorDrive.Resolved, Error>

    init(document: SceneDocument, tab: Tab = .stages) {
        self.document = document
        _tab = State(initialValue: document.simulationTrail == nil ? tab : .simulation)
        let first = document.selectedBody ?? document.part.assembledBodies.first?.id ?? CADID()
        let drive = document.part.package.manifest.motorDrive ??
            MotorDrive(rpm: 15, turns: 1, stages: [.init(body: first, kind: .motor, axis: .z)])
        if let selected = document.simulationTrail ?? document.selectedBody,
           let stage = drive.stages.firstIndex(where: { $0.members.contains(selected) || $0.fixedRing == selected }) {
            _selected = State(initialValue: stage)
        }
        _draft = State(initialValue: drive)
        _resolved = State(initialValue: .failure(SketchError.invalid("Preparing motor…")))
    }

    private func name(_ id: CADID) -> String { document.bodyDisplayNames.label(for: id) }
    private var ids: [CADID] { document.part.assembledBodies.map(\.id) }
    private var drivers: [CADID] {
        let gears = Set(document.part.package.manifest.features.flatMap { feature -> [CADID] in
            guard case .spurGear = feature.parameters else { return [] }
            return feature.outputs.map(\.bodyId)
        })
        return draft.stages.prefix(selected).filter { $0.kind.canDrive }.flatMap {
            [$0.body] + ($0.followers ?? []).filter { gears.contains($0) }
        }
    }
    private var rings: [CADID] {
        var stationary = Set(ids).subtracting(draft.stages.flatMap(\.members))
        if draft.stages.indices.contains(selected), let id = draft.stages[selected].fixedRing {
            stationary.insert(id)
        }
        return document.part.package.manifest.features.flatMap { feature -> [CADID] in
            guard case .spurGear(let gear) = feature.parameters, gear.isInternal else { return [] }
            return feature.outputs.map(\.bodyId).filter(stationary.contains)
        }
    }
    private var free: [CADID] {
        let reserved = Set(draft.stages.flatMap(\.members)).union(draft.stages.compactMap(\.fixedRing))
        return ids.filter { !reserved.contains($0) }
    }

    var body: some View {
        let motion = try? resolved.get()
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Motor Drive", systemImage: "gearshape.2").font(.headline)
                Spacer()
                if let motion {
                    Text("\(motion.duration.formatted(.number.precision(.fractionLength(0...2)))) s")
                        .monospacedDigit().foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Button {
                        guard let motion else { return }
                        if document.motorPlaying { document.pauseMotor() } else { document.playMotor(motion) }
                    } label: {
                        Label(document.motorPlaying ? "Pause" : document.motorFraction == 1 ? "Replay" : "Play",
                              systemImage: document.motorPlaying ? "pause.fill" : "play.fill")
                            .frame(minWidth: 60)
                    }
                    .buttonStyle(.borderedProminent).controlSize(.regular)
                    Button("Rewind", systemImage: "backward.end.fill") {
                        guard let motion else { return }
                        document.pauseMotor()
                        document.positionMotor(motion, at: 0)
                    }.disabled(document.motorFraction == 0 && !document.motorPlaying)
                    Spacer()
                    Text(document.motorFraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                Slider(value: Binding(get: { document.motorFraction }, set: { fraction in
                    guard let motion else { return }
                    document.pauseMotor()
                    document.positionMotor(motion, at: fraction)
                }), in: 0...1).accessibilityLabel("Motor position")
                Text("Drag to inspect a position. Close returns the parts to the start.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            .disabled(motion == nil || scan != nil)
            .padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
            Picker("Motor controls", selection: $tab) {
                Text("Stages").tag(Tab.stages)
                Text("Simulate").tag(Tab.simulation)
                Text("Clearance").tag(Tab.clearance).disabled(document.part.active.count < 2)
                Text("Space").tag(Tab.space)
            }
            .labelsHidden().pickerStyle(.segmented).frame(maxWidth: .infinity)
            .disabled(scan != nil)
            if tab == .simulation {
                ScrollView {
                    DisclosureGroup("Motor load and requirements") {
                        SimulationSettings(drive: $draft).padding(.vertical, 6)
                    }.padding(.bottom, 6)
                    if let motion {
                        SimulationPanel(document: document, drive: $draft, selection: $selected, motion: motion)
                    } else if case .failure(let error) = resolved {
                        Text(error.localizedDescription).font(.caption).foregroundStyle(.orange)
                        Button("Edit stages") { tab = .stages }
                    }
                }
            } else if tab == .space, let motion {
                ScrollView {
                    MotorSpacePanel(document: document, motion: motion, scan: $scan)
                }
            } else if tab == .clearance, let motion {
                ScrollView {
                    MotorGapPanel(document: document, motion: motion, scan: $scan)
                }
            } else {
                stageControls(motion)
            }
            if draft == document.part.package.manifest.motorDrive {
                Button("Export Animation…", systemImage: "film") {
                    document.closeMotor()
                    document.chooseMovie()
                }
                .disabled(scan != nil || motion == nil || document.isExporting)
                .help("Close the preview and export the saved drive as a movie")
            } else {
                Text("Save Drive to keep these settings and enable movie export.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Close", action: document.closeMotor).keyboardShortcut(.cancelAction)
                if document.part.package.manifest.motorDrive != nil {
                    Button("Remove") { save(nil) }.disabled(scan != nil)
                }
                Spacer()
                Button("Save Drive") { save(draft) }.buttonStyle(.borderedProminent)
                    .disabled(motion == nil || scan != nil || draft == document.part.package.manifest.motorDrive)
            }
        }
        .padding(14).controlSize(.small)
        .onAppear { resolved = Result { try draft.resolve(in: document.part) } }
        // Resizing can move the inspector between columns and recreate its
        // panel. Only leaving Simulate, losing the drive or closing the editor
        // should clear the trail.
        .onChange(of: tab == .simulation && motion != nil) { _, active in
            if !active { document.clearSimulationOverlay() }
        }
        .onChange(of: draft) { _, _ in
            // A manual edit transfers the preview to the user, including on MCP disconnect.
            document.automatedMotor = false
            resolved = Result { try draft.resolve(in: document.part) }
            scan?.cancel(); scan = nil; message = nil; sweep = nil
            if let watchedBody, !draft.stages.contains(where: { $0.members.contains(watchedBody) }) { self.watchedBody = nil }
            document.pauseMotor(); document.motorPose = [:]; document.motorFraction = 0
        }
        .onChange(of: selected) { _, _ in filter = "" }
        .onDisappear { scan?.cancel() }
    }

    @ViewBuilder private func stageControls(_ motion: MotorDrive.Resolved?) -> some View {
        HStack {
            field("RPM", $draft.rpm).help("Speed in revolutions per minute. Use a negative number to run backwards.")
            field("Turns", $draft.turns).help("Total revolutions of the motor.")
        }
        HStack {
            Picker("Stage", selection: $selected) {
                ForEach(draft.stages.indices, id: \.self) { i in
                    Text("\(i + 1) · \(name(draft.stages[i].body))").tag(i)
                }
            }
            Button {
                guard let next = free.first, let source = draft.stages.last(where: { $0.kind.canDrive }) else { return }
                draft.stages.append(.init(body: next, kind: .gear, axis: source.axis, driver: source.body))
                selected = draft.stages.count - 1
            } label: { Image(systemName: "plus") }.disabled(free.isEmpty || draft.stages.count >= 100).help("Add driven body")
            Button {
                selected = 0
                draft.stages.removeLast()
            } label: { Image(systemName: "minus") }.disabled(draft.stages.count < 2).help("Remove last stage")
        }
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                if selected == 0 {
                    Text("Choose the body that turns first and its axis. Use + to connect another moving part.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else if let stage = motion?.steps.dropFirst(selected).first,
                          stage.stage.kind.isCarrier || stage.stage.kind == .planet {
                    HStack {
                        Image(systemName: "gearshape.2.fill").foregroundStyle(.tint)
                        Text(stage.stage.kind.isCarrier ? "Carrier speed" : "Planet spin")
                        Spacer()
                        Text((stage.ratio * draft.rpm).formatted(.number.precision(.fractionLength(0...3))) + " rpm")
                            .fontWeight(.medium).monospacedDigit()
                    }
                    .padding(8).background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                } else {
                    Text("Link a driven wheel or choose a rotation or slide track to time motion independently.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if draft.stages.indices.contains(selected) { stageEditor($draft.stages[selected]).id(selected) }
                if case .failure(let error) = resolved { Text(error.localizedDescription).foregroundStyle(.red) }
                if let motion {
                    Divider()
                    ForEach(motion.steps, id: \.stage.body) { step in
                        HStack {
                            Text(name(step.stage.body)).lineLimit(1)
                            Spacer()
                            if let g = step.indexer {
                                Text("\(g.phase(at: motion.drive.clock.position(document.motorFraction))) · \(g.clearanceMM, specifier: "%.3f") mm play")
                            } else if let track = step.stage.track {
                                Text("\(track.keys.count) keys × \(track.cycles)")
                            } else {
                                let speed = step.ratio * draft.rpm
                                Text(speed.formatted(.number.precision(.fractionLength(0...3))) + (step.stage.kind.linear ? " mm/min" : " rpm"))
                                    .monospacedDigit()
                            }
                        }.font(.caption)
                    }
                    Divider()
                    collisionOptions
                    Button(scan == nil ? "Check for Collisions" : "Stop Checking") {
                        if scan != nil { scan?.cancel(); scan = nil; message = nil }
                        else { check(motion) }
                    }
                    if let sweep { sweepResult(sweep, motion) }
                }
                if let message { Text(message).font(.callout) }
                if let error = document.error { Text(error).foregroundStyle(.red) }
            }
        }
    }

    private var collisionOptions: some View {
        VStack(alignment: .leading, spacing: 7) {
            Picker("Collision check", selection: $continuous) {
                Text("Sampled").tag(false)
                Text("Continuous").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if continuous {
                Picker("Watch", selection: $watchedBody) {
                    Text("All moving bodies").tag(CADID?.none)
                    ForEach(draft.stages.flatMap(\.members), id: \.self) { id in
                        Text(name(id)).tag(Optional(id))
                    }
                }
                field("Running gap (mm)", $minimum)
                Picker("Pair probes", selection: $budget) {
                    ForEach([256, 1024, 4096, 16384], id: \.self) { count in Text(count.formatted()).tag(count) }
                }
                Text("Checks between poses, including hidden bodies. Moving contacts block travel. Rigid groups allow internal contact.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                Stepper("\(samples) sample positions", value: $samples, in: 2...61)
                Text("Stops at the first detected overlap. Contact between samples can be missed.")
                    .foregroundStyle(.secondary).font(.caption)
            }
        }
        .disabled(scan != nil)
        .onChange(of: continuous) { _, _ in sweep = nil; message = nil }
        .onChange(of: minimum) { _, _ in sweep = nil; message = nil }
        .onChange(of: watchedBody) { _, _ in sweep = nil; message = nil }
        .onChange(of: budget) { _, _ in sweep = nil; message = nil }
        .onChange(of: samples) { _, _ in message = nil }
    }

    private func sweepResult(_ result: MotorDrive.Resolved.Sweep, _ motion: MotorDrive.Resolved) -> some View {
        let tint: Color = result.status == .blocked ? .red : result.status == .clear ? .green : .orange
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(result.status.rawValue.capitalized, systemImage: result.status == .clear ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                    .fontWeight(.semibold).foregroundStyle(tint)
                Spacer()
                Text("\(result.probes) probes").monospacedDigit().foregroundStyle(.secondary)
            }
            if let hit = result.witness {
                Text("\(name(hit.first)) · \(name(hit.second))")
                Text(hit.volume > 0 ? "Overlapping solids" : "Gap \(hit.distance.formatted(.number.precision(.fractionLength(0...6)))) mm")
            }
            if let interval = result.interval {
                let start = (interval.lowerBound * motion.duration).formatted(.number.precision(.significantDigits(1...8)))
                let end = (interval.upperBound * motion.duration).formatted(.number.precision(.significantDigits(1...8)))
                Text(result.witness == nil ? "Unchecked from \(start) s" : "First violation within \(start)–\(end) s")
                    .monospacedDigit()
                if let hit = result.witness {
                    Button("Show violation", systemImage: "scope") {
                        document.pauseMotor()
                        document.positionMotor(motion, at: hit.fraction)
                    }
                }
            } else {
                Text(watchedBody == nil ? "Full drive cleared between poses." : "Selected body cleared the full drive.")
            }
            if let diagnostic = result.diagnostic { Text(diagnostic) }
        }
        .font(.caption).fixedSize(horizontal: false, vertical: true)
        .padding(9).background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
    }

    private func save(_ drive: MotorDrive?) {
        do { try document.saveMotor(drive); document.closeMotor() }
        catch { document.report(error) }
    }

    private func field(_ label: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(label)
            TextField(label, value: value, format: .number.precision(.fractionLength(0...6)))
                .textFieldStyle(.roundedBorder).multilineTextAlignment(.trailing)
        }
    }

    @ViewBuilder private func stageEditor(_ link: Binding<MotorDrive.Stage>) -> some View {
        let current = link.wrappedValue
        Picker("Body", selection: Binding(get: { current.body }, set: { newID in
            for i in draft.stages.indices where draft.stages[i].driver == current.body { draft.stages[i].driver = newID }
            link.body.wrappedValue = newID
        })) {
            ForEach([current.body] + free, id: \.self) { id in Text(name(id)).tag(id) }
        }
        if selected > 0 {
            if !current.kind.keyed {
                let source = current.kind.isCarrier ? "Sun gear" : "Driven by"
                Picker(current.kind == .orbit || current.kind == .planet ? "Carrier" : source, selection: link.driver) {
                    let choices = drivers
                    if let driver = current.driver, !choices.contains(driver) {
                        Text("Choose another driver").tag(Optional(driver))
                    }
                    ForEach(choices, id: \.self) { id in Text(name(id)).tag(Optional(id)) }
                }
            }
            Picker("Link", selection: Binding(get: { current.kind }, set: { kind in
                guard kind != current.kind else { return }
                var stage = current
                stage.kind = kind
                stage.contact = nil
                stage.slider = nil
                stage.crossTravel = nil
                stage.independentRPM = nil
                stage.transmission = nil
                stage.eccentric = nil
                stage.driver = kind.keyed ? nil : (stage.driver ?? drivers.first)
                stage.track = kind.keyed ? .init(keys: [
                    .init(fraction: 0, value: 0), .init(fraction: 0.5, value: kind.linear ? 10 : 45),
                    .init(fraction: 1, value: 0)
                ]) : nil
                stage.feedMM = kind == .feed ? 1 : nil
                stage.spinTurns = kind == .orbit ? 1 : nil
                stage.fixedRing = kind.isCarrier ? (current.fixedRing ?? rings.first) : nil
                if kind == .planet {
                    stage.driver = draft.stages.prefix(selected).last(where: { $0.kind.isCarrier })?.body ?? stage.driver
                }
                if kind.isCarrier || kind == .planet {
                    stage.pivot = nil
                    stage.reverse = nil
                }
                if !kind.canDrive { stage.diameterMM = nil }
                if kind.linear { stage.pivot = nil }
                link.wrappedValue = stage
            })) {
                ForEach(MotorDrive.Kind.allCases.filter { $0 != .motor }, id: \.self) { kind in Text(kind.title).tag(kind) }
            }
        }
        Picker(current.kind.linear ? "Travel" : "Axis", selection: link.axis) {
            ForEach(MotorDrive.Axis.allCases, id: \.self) { axis in Text(axis.rawValue.uppercased()).tag(axis) }
        }.pickerStyle(.segmented)
        if current.kind.isCarrier {
            Picker(current.kind == .lockedCarrier ? "Clutched ring" : "Fixed ring", selection: link.fixedRing) {
                Text("Choose a ring").tag(Optional<CADID>.none)
                ForEach(rings, id: \.self) { id in Text(name(id)).tag(Optional(id)) }
            }
            Text(current.kind == .lockedCarrier
                 ? "Release the ring brake and lock the sun, ring and carrier together. Direct drive turns them at input speed."
                 : "Drive the carrier from the sun. Keep the internal ring stationary and add each planet as a Planet gear.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if current.kind == .planet {
            Text("The carrier sets the orbit. Tooth counts set the spin. Reverse the sun to reverse the drive.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        } else if current.contact == nil && current.eccentric == nil {
            Toggle("Reverse direction", isOn: Binding(get: { current.reverse == true }, set: { link.reverse.wrappedValue = $0 }))
        }
        if current.kind == .rotateTrack, let crank = draft.stages.first {
            Toggle("Roller and slot contact", isOn: Binding(get: { current.contact != nil }, set: { enabled in
                var stage = current
                stage.independentRPM = nil
                stage.transmission = nil
                stage.contact = enabled ? .init(roller: crank.body, wheel: current.body, slots: 6) : nil
                stage.reverse = nil
                stage.track = enabled ? nil : .init(keys: [.init(fraction: 0, value: 0), .init(fraction: 1, value: 0)])
                link.wrappedValue = stage
            }))
            if let contact = Binding(link.contact) {
                Picker("Crank roller", selection: contact.roller) {
                    ForEach(crank.members, id: \.self) { id in Text(name(id)).tag(id) }
                }
                Picker("Slotted wheel", selection: contact.wheel) {
                    ForEach(current.members, id: \.self) { id in Text(name(id)).tag(id) }
                }
                Stepper("Slots · \(contact.wrappedValue.slots)", value: contact.slots, in: 3...32)
                Text("Use one revolution. Start the roller farthest from the wheel. Slot width and throw follow the model.").font(.caption)
            }
        }
        if current.kind.keyed {
            let cams = draft.stages.prefix(selected).filter { $0.kind == .rotateTrack && $0.contact == nil }.flatMap(\.members)
            StageResponseEditor(stage: link, cams: cams, name: name)
        }
        if let track = Binding(link.track) {
            MotionTrackEditor(track: track, linear: current.kind.linear)
        }
        if current.kind == .worm {
            Text("Use a native worm or lead screw as the input stage and an external wheel on an offset perpendicular shaft. The start and tooth counts set the ratio. Check contact separately.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if current.kind == .feed {
            field("mm / turn", Binding(get: { current.feedMM ?? 1 }, set: { link.feedMM.wrappedValue = $0 }))
        }
        if current.kind == .orbit {
            field("Spin turns", Binding(get: { current.spinTurns ?? 1 }, set: { link.spinTurns.wrappedValue = $0 }))
            Text("The carrier moves this center. Spin is measured against the fixed model per carrier turn. Use 0 to keep orientation or 1 to turn with the carrier.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if current.kind.canDrive {
            Toggle("Manual pulley diameter", isOn: Binding(get: { current.diameterMM != nil },
                set: { link.diameterMM.wrappedValue = $0 ? 40 : nil }))
            if let diameter = current.diameterMM {
                field("Pitch Ø mm", Binding(get: { diameter }, set: { link.diameterMM.wrappedValue = $0 }))
            }
            Text("Native gears use their pitch diameters. Set the pitch for other wheels.").font(.caption).foregroundStyle(.secondary)
        }
        if !current.kind.linear && !current.kind.isCarrier && current.kind != .planet {
            Toggle("Custom center (mm)", isOn: Binding(get: { current.pivot != nil }, set: { value in
                link.pivot.wrappedValue = value ? .zero : nil
            }))
            if let pivot = current.pivot {
                ForEach(0..<3, id: \.self) { k in
                    field(["X","Y","Z"][k], Binding(get: { pivot[k] }, set: { v in link.wrappedValue.pivot?[k] = v }))
                }
            }
        }
        DisclosureGroup("Move together · \(current.followers?.count ?? 0)") {
            TextField("Filter bodies", text: $filter).textFieldStyle(.roundedBorder)
            let followers = Set(current.followers ?? [])
            let choices = (Array(followers).sorted() + free).filter { filter.isEmpty || name($0).localizedCaseInsensitiveContains(filter) }
            LazyVStack(alignment: .leading) {
                ForEach(choices, id: \.self) { id in
                    Toggle(name(id), isOn: Binding(get: { followers.contains(id) }, set: { on in
                        var group = Set(link.wrappedValue.followers ?? [])
                        if on { group.insert(id) } else { group.remove(id) }
                        link.followers.wrappedValue = group.sorted()
                    }))
                }
            }
        }
    }

    private func check(_ motion: MotorDrive.Resolved) {
        document.pauseMotor()
        let count = samples, part = document.part
        sweep = nil
        message = nil
        scan = Task { @MainActor in
            defer { if !Task.isCancelled { scan = nil } }
            do {
                if continuous {
                    message = "Checking continuous travel…"
                    let result = try await motion.sweep(in: part, watching: watchedBody, minimum: minimum, budget: budget, using: document.geometry)
                    try Task.checkCancellation()
                    guard document.part.evaluationID == part.evaluationID,
                          document.part.package.manifest.revision == part.package.manifest.revision else {
                        message = "The model changed. Check the drive again."
                        return
                    }
                    message = nil
                    sweep = result
                    if let position = result.witness?.fraction ?? result.interval?.lowerBound {
                        document.positionMotor(motion, at: position)
                    }
                    return
                }
                var sampler = motion.sampler(in: part)
                for index in 0..<count {
                    try Task.checkCancellation()
                    let f = Double(index) / Double(count - 1)
                    document.positionMotor(motion, at: f)
                    message = "Checking position \(index + 1) of \(count)…"
                    let report = try await sampler.check(at: f, using: document.geometry)
                    try Task.checkCancellation()
                    if let hit = report.overlaps.first {
                        message = "Overlap at \(f.formatted(.percent)) · \(name(hit.firstBodyID)) and \(name(hit.secondBodyID))"
                        return
                    }
                    guard report.isComplete else { message = "Incomplete check at position \(index + 1)."; return }
                }
                message = "No overlap at the \(count) sampled positions."
            } catch { if !Task.isCancelled { message = error.localizedDescription } }
        }
    }
}


/// Checks the current drive draft without saving or replacing its definition.
struct MotorGapPanel: View {
    @ObservedObject var document: SceneDocument
    let motion: MotorDrive.Resolved
    @Binding var scan: Task<Void, Never>?
    @State private var pair: [CADID] = []
    @State private var minimum = "0"
    @State private var maximum = ""
    @State private var error: String?
    @State private var reading: MotorPairReading?
    @State private var rules: [MotorPairReading.Rule] = []
    @State private var original: MotorPairReading.Rule?
    @State private var name = "Drive gap"
    @State private var budget = "61"
    @State private var exporting = false
    @State private var range = 0.0...1.0
    private var moving: [CADID] { motion.steps.flatMap(\.stage.members) }
    private var available: [CADID] { document.part.assembledBodies.map(\.id) }

    private func initialPair() {
        let active = available, driven = moving
        let manifest = document.part.package.manifest
        rules = ((try? MotorPairReading.Rule.editable(in: manifest, motor: motion.drive)) ?? [])
            .filter { $0.pair.allSatisfy(active.contains) }
        if let first = rules.first {
            recall(first)
            return
        }
        let selection = document.selectedBody
        guard let a = driven.first(where: { $0 == selection }) ?? driven.first,
              let b = active.first(where: { $0 != a && $0 == selection }) ??
                active.first(where: { !driven.contains($0) }) ?? active.first(where: { $0 != a }) else { return }
        pair = [a, b]
    }

    private func recall(_ rule: MotorPairReading.Rule?) {
        invalidate()
        original = rule
        name = rule?.name ?? "Drive gap"
        if let rule {
            pair = rule.pair
            minimum = NSNumber(value: rule.minimum).stringValue
            maximum = rule.maximum.map { NSNumber(value: $0).stringValue } ?? ""
            budget = String(rule.budget)
            run(0...1)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if pair.count == 2 {
                Group {
                    if !rules.isEmpty {
                        Picker("Check", selection: Binding(get: { original?.name }, set: { selected in
                            recall(rules.first { $0.name == selected })
                        })) {
                            Text("New check").tag(nil as String?)
                            ForEach(rules, id: \.name) { Text($0.name).tag(Optional($0.name)) }
                        }
                    }
                    picker("Moving", candidates: moving, index: 0)
                    picker("Against", candidates: available.filter { $0 != pair[0] }, index: 1)
                    HStack {
                        limit("Min mm", text: $minimum, hint: "0")
                        limit("Max mm", text: $maximum, hint: "None")
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Budget").font(.caption).foregroundStyle(.secondary)
                            TextField("Budget", text: $budget)
                                .textFieldStyle(.roundedBorder).monospacedDigit()
                                .onSubmit { if scan == nil { run(0...1) } }
                        }.frame(width: 54).help("Maximum of 2–61 measurements. Saved drive checks share a total of 64.")
                    }
                }.disabled(scan != nil)
                HStack {
                    if scan != nil {
                        ProgressView().controlSize(.small)
                        Button(exporting ? "Cancel Export" : "Stop Checking") { scan?.cancel(); scan = nil; exporting = false }
                    } else {
                        Button("Check Full Drive", systemImage: "waveform.path.ecg") { run(0...1) }
                            .buttonStyle(.borderedProminent)
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
                if let reading {
                    MotorGapResult(reading: reading.scan, range: range, fraction: document.motorFraction,
                                   minimum: reading.settings.minimum, maximum: reading.settings.maximum, show: show, refine: run)
                    if range == 0...1, scan == nil, motion.drive == document.part.package.manifest.motorDrive {
                        TextField("Check name", text: $name).textFieldStyle(.roundedBorder)
                        HStack {
                            Button(original == nil ? "Save Check" : "Update Check", systemImage: "checkmark.seal") {
                                do { try document.saveMotorCheck(reading, name: name) }
                                catch { self.error = error.localizedDescription }
                            }.disabled(original == reading.settings && original?.name == name)
                            .help("Save these limits in Model → Design Checks and close the motor editor")
                            Spacer()
                            Button("Export PDF…", systemImage: "doc") { export(reading) }
                                .disabled(document.isExporting)
                        }
                    }
                } else {
                    Text("Check one pair between positions. Choose a budget of 2–61 measurements. Contact fails even at a zero minimum.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { if pair.isEmpty { initialPair() } }
        .onChange(of: pair) { invalidate() }
        .onChange(of: minimum) { invalidate() }
        .onChange(of: maximum) { invalidate() }
        .onChange(of: budget) { invalidate() }
    }

    private func picker(_ label: String, candidates: [CADID], index: Int) -> some View {
        Picker(label, selection: Binding(get: { pair[index] }, set: { next in
            if original != nil && pair[index] != next { recall(nil) }
            if pair[1 - index] == next { pair.swapAt(0, 1) }
            else { pair[index] = next }
        })) {
            ForEach(candidates, id: \.self) { id in
                Text(document.bodyDisplayNames.label(for: id, includingVisibility: true)).tag(id)
            }
        }
    }

    private func limit(_ label: String, text: Binding<String>, hint: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            TextField(hint, text: text).textFieldStyle(.roundedBorder).accessibilityLabel(label)
                .onSubmit { if scan == nil { run(0...1) } }
        }
    }

    private func export(_ reading: MotorPairReading) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.title = "Export Drive Clearance"
        panel.nameFieldStringValue = "Drive Clearance.pdf"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        document.pauseMotor()
        error = nil
        exporting = true
        scan = Task { @MainActor in
            defer { if !Task.isCancelled { scan = nil; exporting = false } }
            do { try await reading.exportPDF(in: document, title: name.trimmingCharacters(in: .whitespacesAndNewlines), to: url) }
            catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

    private func invalidate() { reading = nil; error = nil }

    private func show(_ position: Double) {
        document.pauseMotor()
        document.positionMotor(motion, at: position)
    }

    private func run(_ domain: ClosedRange<Double>) {
        invalidate()
        func parse(_ text: String) -> Double? {
            Double(text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: "."))
        }
        let high = parse(maximum)
        guard let low = parse(minimum), low.isFinite, low >= 0,
              maximum.isEmpty || high.map({ $0.isFinite && $0 >= low }) == true else {
            error = "Enter a nonnegative minimum. Leave the maximum empty or set it at least as high."
            return
        }
        guard let budget = Int(budget.trimmingCharacters(in: .whitespaces)), (2...61).contains(budget) else { error = "Use a budget of 2–61 measurements."; return }
        let settings = MotorPairReading.Rule(name: original?.name ?? "", pair: pair, minimum: low, maximum: high, budget: budget)
        document.pauseMotor()
        range = domain
        scan = Task { @MainActor in
            defer { if !Task.isCancelled { scan = nil } }
            do {
                let result = try await MotorPairReading.measure(in: document, motion: motion, settings: settings,
                                                                original: original, range: domain)
                reading = result
                show(result.scan.worst.fraction)
            } catch is CancellationError { return }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct MotorGapResult: View {
    let reading: DriveClearanceScan
    let range: ClosedRange<Double>
    let fraction: Double
    let minimum: Double
    let maximum: Double?
    let show: (Double) -> Void
    let refine: (ClosedRange<Double>) -> Void

    private var color: Color {
        switch reading.status {
        case "clear": .green
        case "violation": .red
        default: .orange
        }
    }

    private var title: String {
        switch reading.worst.status {
        case "belowMinimum": "Below minimum"
        case "aboveMaximum": "Above maximum"
        case "overlap": "Interference"
        case "contact": "In contact"
        default: reading.unresolved.isEmpty ? (range == 0...1 ? "Travel clear" : "Interval clear") : "Travel unresolved"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Label(title, systemImage: reading.status == "clear" ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.headline).foregroundStyle(color)
            Text("\(reading.samples.count) measurements · \(percent(range.lowerBound))–\(percent(range.upperBound))")
                .font(.caption).foregroundStyle(.secondary)
            if let symmetry = reading.symmetry {
                Label("Constant gap · \(symmetry.axis.rawValue.uppercased()) axis", systemImage: "rotate.3d")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("The solid stays unchanged as it revolves around the drive axis. Both gap limits hold between positions.")
            } else if let orbit = reading.eccentricity {
                Label("Offset from \(orbit.axis.rawValue.uppercased()) axis · \(StudySheet.number(orbit.radius)) mm",
                      systemImage: "circle.dotted")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("The center follows a circle of diameter \(StudySheet.number(2 * orbit.radius)) mm about the rotation axis.")
            } else if let fixed = reading.fixedSeparation {
                Label("Fixed \(fixed.axis.rawValue.uppercased()) separation · \(StudySheet.number(fixed.distance)) mm",
                      systemImage: "arrow.up.and.down.and.arrow.left.and.right")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .help("Neither part moves along this axis. The gap cannot fall below this separation.")
            }
            plot
            if range != 0...1 {
                Text("This result covers only the range shown.").font(.caption).foregroundStyle(.secondary)
            }
            if reading.samples.count == 2, reading.low.gap.distance == reading.high.gap.distance {
                poseButton("Start", reading.samples[0])
                poseButton("End", reading.samples[1])
            } else {
                poseButton("Tightest", reading.low)
                poseButton("Widest", reading.high)
            }
            if let span = reading.unresolved.first {
                Text("\(reading.unresolved.count) intervals need more measurements.").font(.caption)
                Button("Check first unresolved interval") { refine(span) }
                    .disabled(span.lowerBound.nextUp >= span.upperBound)
            }
        }
        .padding(10).background(.quaternary, in: RoundedRectangle(cornerRadius: 10))
    }

    private func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0...4)))
    }

    private func poseButton(_ label: String, _ sample: DriveClearanceScan.Sample) -> some View {
        Button { show(sample.fraction) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label).font(.caption).foregroundStyle(.secondary)
                    Text(StudySheet.number(sample.gap.distance) + " mm").fontWeight(.medium)
                }
                Spacer()
                Text(StudySheet.number(sample.degrees) + "°")
                Image(systemName: "scope").foregroundStyle(.tint)
            }
            .monospacedDigit().contentShape(Rectangle())
        }.buttonStyle(.plain).help("Show this measured position")
    }

    private var plot: some View {
        Canvas { context, size in
            let width = size.width - 10, height = size.height - 18
            let span = range.upperBound - range.lowerBound
            func x(_ f: Double) -> CGFloat { 5 + width * ((f - range.lowerBound) / span) }
            let bottom = min(minimum, reading.low.gap.distance)
            let peak = max(reading.high.gap.distance, maximum ?? minimum)
            let scale = max(1e-12, peak - bottom)
            func y(_ mm: Double) -> CGFloat {
                5 + height * (0.88 - 0.76 * (mm - bottom) / scale)
            }
            let top = maximum.map(y) ?? 5
            let band = CGRect(x: 5, y: top, width: width, height: max(1, y(minimum) - top))
            context.fill(Path(band), with: .color(.green.opacity(0.12)))
            for limit in [minimum, maximum].compactMap({ $0 }) {
                let level = y(limit)
                var line = Path()
                line.move(to: CGPoint(x: 5, y: level))
                line.addLine(to: CGPoint(x: width + 5, y: level))
                context.stroke(line, with: .color(.green.opacity(0.85)), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            for interval in reading.intervals {
                let a = x(interval.range.lowerBound), b = x(interval.range.upperBound)
                let tint: Color = interval.status == "clear" ? .green : interval.status == "violation" ? .red : .orange
                context.fill(Path(CGRect(x: a, y: size.height - 5, width: max(1, b - a), height: 4)), with: .color(tint))
            }
            var path = Path()
            for (i, sample) in reading.samples.enumerated() {
                let p = CGPoint(x: x(sample.fraction), y: y(sample.gap.distance))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
            // Sparse endpoint measurements do not describe the waveform between turns.
            let sparse = reading.eccentricity != nil && reading.samples.count <= 3
            context.stroke(path, with: .color(.accentColor), style: StrokeStyle(lineWidth: 1.5, dash: sparse ? [3, 4] : []))
            for sample in reading.samples {
                let radius: CGFloat = sample.status == "clear" && !sparse ? 2 : 4
                let point = CGRect(x: x(sample.fraction) - radius, y: y(sample.gap.distance) - radius,
                                   width: 2 * radius, height: 2 * radius)
                context.fill(Path(ellipseIn: point), with: .color(sample.status == "clear" ? .accentColor : .red))
            }
            if range.contains(fraction) {
                context.fill(Path(CGRect(x: x(fraction) - 0.5, y: 0, width: 1, height: size.height - 7)), with: .color(.primary.opacity(0.6)))
            }
        }
        .frame(height: 84)
        .overlay {
            GeometryReader { proxy in
                Color.clear.contentShape(Rectangle()).onTapGesture { point in
                    let t = (point.x - 5) / max(1, proxy.size.width - 10)
                    let target = range.lowerBound + t * (range.upperBound - range.lowerBound)
                    if let nearest = reading.samples.min(by: { abs($0.fraction - target) < abs($1.fraction - target) }) {
                        show(nearest.fraction)
                    }
                }
            }
        }
        .accessibilityLabel("Measured clearance versus motor position")
        .help("Click to inspect a measurement. Dashed lines show requested limits. Green intervals cleared, red touch a failed sample, orange need more checks.")
    }
}

/// The same entry point sits beside Saved Views in Model and above Studio's lighting controls.
struct MotionControls: View {
    @ObservedObject var document: SceneDocument
    @State private var showing = false

    var body: some View {
        HStack(spacing: 7) {
            if document.part.package.manifest.motorDrive != nil, document.canBeginMotor {
                Button("Play Drive", systemImage: "play.fill", action: document.playSavedDrive)
                    .buttonStyle(.borderedProminent)
                    .help("Run the saved motor in Model. Close the preview to return here.")
            } else if document.canMoveJoint {
                Button("Move Joint", systemImage: "hand.draw", action: document.beginMovingJoint)
                    .buttonStyle(.borderedProminent)
                    .help("Drag a saved joint or cycle between its travel limits")
            } else if document.part.package.manifest.explodedView != nil, document.canEditExplodedView {
                Button("Play Explosion", systemImage: "play.fill", action: document.playSavedExplosion)
                    .buttonStyle(.borderedProminent)
                    .help("Watch the saved groups move apart")
            }
            if let issue = document.driveReviewIssue {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange).help(issue)
            }
            Button("Motion", systemImage: "play.circle") { showing.toggle() }
                .help("Animate parts, connect joints or export a movie")
                .popover(isPresented: $showing) {
                    MotionChoices(document: document) { showing = false }
                }
        }
        .disabled(document.isExporting || document.saving)
        .fixedSize()
    }
}

private struct MotionChoices: View {
    @ObservedObject var document: SceneDocument
    let dismiss: () -> Void

    var body: some View {
        let manifest = document.part.package.manifest
        let hasDrive = manifest.motorDrive != nil
        let hasLayout = manifest.explodedView != nil
        VStack(alignment: .leading, spacing: 4) {
            Text("Motion").font(.headline).padding(.horizontal, 8).padding(.vertical, 5)
            if document.viewportSection != nil || document.blueprintSplit != nil {
                Text("Close Section and Blueprint to play a motor or export a movie.")
                    .font(.callout).foregroundStyle(.secondary).padding(8)
            }
            if let issue = document.driveReviewIssue {
                Text(issue).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
            }
            row(hasDrive ? "Edit Motor Drive" : "Set Up Motor Drive", "gearshape.2",
                hasDrive ? "Use Simulate for graphs and trails, or check for collisions." : "Spin a body, then connect gears, belts or a sliding rack.",
                document.canBeginMotor, document.beginMotor)
            if document.hasMovableJoint {
                row("Move Joint", "hand.draw", "Drag a part, turn a shaft or cycle a joint between its limits.",
                    document.canMoveJoint, document.beginMovingJoint)
            }
            row("Assembly Constraints", "point.3.connected.trianglepath.dotted",
                "Solve a linkage, check its freedom and drag a connected part.",
                document.canStartFeature && !document.part.active.isEmpty, { document.mechanismOpen = true })
            row("Suspension Study", "chart.xyaxis.line",
                "Steer, compress the suspension and compare toe and camber.",
                document.canStartFeature, document.openSuspension)
            row("Assembly Motion", "link",
                document.canEditAssemblyMotion ? "Preview a hinge, slider or screw drive and check its travel." : "Add a second body to connect parts with a joint.",
                document.canEditAssemblyMotion, document.beginAssemblyMotion)
            if hasLayout {
                row("Play Exploded View", "play.square.stack", "Watch the saved groups move apart.",
                    document.canEditExplodedView, document.playSavedExplosion)
            }
            row(hasLayout ? "Edit Exploded Layout" : "Set Up Exploded View", "square.3.layers.3d",
                "Group parts and choose how far each group moves.", document.canEditExplodedView, document.beginExplodedView)
            Divider().padding(.vertical, 3)
            row("Export Animation…", "film", "Save a turntable, saved drive or exploded layout as a 1080p MP4.",
                document.canExportMovie) {
                // Let the popover dismiss before entering the modal save panel.
                Task { @MainActor in document.chooseMovie() }
            }
        }
        .padding(10).frame(width: 304)
    }

    private func row(_ title: String, _ icon: String, _ detail: String, _ enabled: Bool,
                     _ action: @escaping () -> Void) -> some View {
        Button {
            dismiss()
            action()
        } label: {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: icon).font(.title3).foregroundStyle(.tint).frame(width: 24)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.body.weight(.medium))
                    Text(detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .multilineTextAlignment(.leading).padding(8).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(!enabled)
    }
}

/// A saved drive is a viewing session. Only Edit Drive opens a writable draft.
struct DriveTransport: View {
    @ObservedObject var document: SceneDocument
    let motion: MotorDrive.Resolved

    var body: some View {
        VStack(spacing: 11) {
            HStack(spacing: 16) {
                Label("Motor Drive", systemImage: "gearshape.2").fontWeight(.semibold)
                Text("\(number(motion.drive.rpm)) rpm").foregroundStyle(.secondary)
                if let step = motion.steps.first(where: { $0.stage.kind.linear && !$0.stage.kind.keyed }) {
                    let unit = document.unit
                    let distance = abs(step.ratio * motion.drive.turns) / unit.multiplier
                    Text("Travel  \(number(distance * motion.drive.clock.position(document.motorFraction))) / \(number(distance)) \(unit.rawValue)")
                        .foregroundStyle(.secondary).help(document.bodyDisplayNames.label(for: step.stage.body))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Button("Edit Drive", systemImage: "slider.horizontal.3", action: document.editPlayingDrive)
                Button("Export", systemImage: "square.and.arrow.up") {
                    document.closeMotor()
                    document.chooseMovie()
                }.help("Export the saved drive at its original speed")
                Button("Done", action: document.closeMotor).keyboardShortcut(.cancelAction).foregroundStyle(.tint)
            }
            Divider()
            HStack(spacing: 14) {
                Button("Rewind", systemImage: "backward.end.fill") {
                    document.pauseMotor()
                    document.positionMotor(motion, at: 0)
                }.labelStyle(.iconOnly)
                Button {
                    if document.motorPlaying { document.pauseMotor() } else { document.playMotor(motion) }
                } label: {
                    Label(document.motorPlaying ? "Pause" : document.motorFraction == 1 ? "Replay" : "Play",
                          systemImage: document.motorPlaying ? "pause.fill" : "play.fill")
                        .labelStyle(.iconOnly).foregroundStyle(.white).frame(width: 32, height: 32)
                        .background(.tint, in: Circle())
                }
                Text("\(number(motion.duration * document.motorFraction)) s").frame(minWidth: 46)
                Slider(value: Binding(get: { document.motorFraction }, set: {
                    document.pauseMotor()
                    document.positionMotor(motion, at: $0)
                }), in: 0...1).accessibilityLabel("Motor position")
                Text("\(number(motion.duration)) s")
                Menu {
                    ForEach([0.25, 0.5, 1, 1.5, 2], id: \.self) { rate in
                        Button("\(rate.formatted())×") {
                            document.playbackRate = rate
                            if document.motorPlaying { document.playMotor(motion) }
                        }
                    }
                } label: { Text("\(document.playbackRate.formatted())×") }
                .fixedSize().help("Playback speed only. The saved RPM does not change.")
                Toggle("Loop", systemImage: "repeat", isOn: $document.playbackLoops)
                    .toggleStyle(.button).labelStyle(.iconOnly).help("Loop playback")
            }
        }
        .monospacedDigit().buttonStyle(.plain).padding(.horizontal, 20).padding(.vertical, 12)
        .frame(maxWidth: 1090)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .overlay { RoundedRectangle(cornerRadius: 18).stroke(.primary.opacity(0.18)) }
        .padding(18)
    }

    private func number(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }
}

struct PlaybackCameraMenu: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera
    var body: some View {
        let views = document.part.package.manifest.savedCameraViews
        let name = views.first { Camera(savedPose: $0.pose) == camera.value }?.name
        Menu {
            ForEach(views, id: \.id) { view in
                Button(view.name) { document.recallPlaybackCamera(view.id) }
            }
            Divider()
            Button("Fit", action: document.fit)
        } label: {
            Label(name ?? "Saved Views", systemImage: "bookmark")
        }.fixedSize().controlSize(.large)
    }
}

/// A crank lies in the input shaft's transverse plane. Pick the farthest
/// offset follower (a handle or timing mark), falling back to the wheel rim.
struct HandCrank {
    let center, axis, radius: SIMD3<Double>

    init(center: SIMD3<Double>, axis: SIMD3<Double>, radius: SIMD3<Double>) {
        self.center = center
        self.axis = axis
        self.radius = radius
    }

    init(step: MotorDrive.Resolved.Step, bodies: [EvaluatedBody]) {
        let normal = step.stage.axis.vector
        let members = Set(step.stage.members)
        var best = SIMD3<Double>.zero, origin = step.pivot, extent = 0.0
        for body in bodies where members.contains(body.id) {
            let box = body.scene.properties
            let mid = (box.minimum + box.maximum) * 0.5
            let projected = step.pivot + normal * simd_dot(mid - step.pivot, normal)
            let radial = mid - projected
            let span = (box.maximum - box.minimum) * (SIMD3(repeating: 1) - normal)
            extent = max(extent, span.max() * 0.5)
            if simd_length_squared(radial) > simd_length_squared(best) {
                best = radial
                origin = projected
            }
        }
        axis = normal
        center = origin
        let transverse = normal.x == 0 ? SIMD3<Double>(1, 0, 0) : SIMD3<Double>(0, 1, 0)
        radius = simd_length(best) > extent * 0.25 ? best : transverse * extent
    }

    func point(_ radians: Double) -> SIMD3<Double> {
        center + simd_quatd(angle: radians, axis: axis).act(radius)
    }

    func ring(camera: Camera, size: CGSize) -> CGPath? {
        guard size.width > 0, size.height > 0, abs(simd_dot(SIMD3<Double>(camera.eyeDirection), axis)) > 0.12 else { return nil }
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        let path = CGMutablePath()
        for i in 0..<96 {
            guard let p = camera.screenPoint(point(Double(i) * .pi / 48), matrix: matrix, size: size) else { return nil }
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
        return path
    }

    func hitTest(_ cursor: CGPoint, camera: Camera, size: CGSize) -> Bool {
        guard let path = ring(camera: camera, size: size) else { return false }
        return path.copy(strokingWithWidth: 30, lineCap: .round, lineJoin: .round, miterLimit: 1).contains(cursor)
    }

    func angle(from start: CGPoint, to end: CGPoint, camera: Camera, size: CGSize) -> Double? {
        guard size.width > 0, size.height > 0 else { return nil }
        let matrix = camera.matrix(aspect: Float(size.width / size.height), relativeTo: camera.center)
        func radial(_ point: CGPoint) -> SIMD3<Double>? {
            guard let hit = camera.point(onPlaneAt: center, normal: axis, under: point, size: size, matrix: matrix),
                  simd_distance(hit, center) > 0.1 * simd_length(radius) else { return nil }
            return hit - center
        }
        guard let a = radial(start), let b = radial(end) else { return nil }
        return atan2(simd_dot(axis, simd_cross(a, b)), simd_dot(a, b))
    }
}

struct PlaybackControls: View {
    @ObservedObject var document: SceneDocument
    @ObservedObject var camera: ViewportCamera
    let drive: MotorDrive.Resolved

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let crank = document.handCrank {
                GeometryReader { proxy in
                    ring(crank, size: proxy.size)
                }
                .allowsHitTesting(false)
                .clipped()
            }
            HStack {
                PlaybackCameraMenu(document: document, camera: camera)
                Toggle("Hand Crank", systemImage: "hand.draw", isOn: Binding(get: { document.handCrank != nil }, set: { enabled in
                    if enabled {
                        document.pauseMotor()
                        document.handCrank = HandCrank(step: drive.steps[0], bodies: document.part.assembledBodies)
                    } else { document.handCrank = nil }
                }))
                .toggleStyle(.button).controlSize(.large)
                .help("Pause and drag the input shaft around its axis")
            }
            .padding(14)
        }
    }

    @ViewBuilder private func ring(_ crank: HandCrank, size: CGSize) -> some View {
        let lens = camera.value
        let matrix = lens.matrix(aspect: Float(max(size.width, 1) / max(1, size.height)), relativeTo: lens.center)
        let angle = drive.inputAngle * drive.drive.clock.position(document.motorFraction)
        if let outline = crank.ring(camera: lens, size: size),
           let knob = lens.screenPoint(crank.point(angle), matrix: matrix, size: size) {
            let path = Path(outline)
            ZStack(alignment: .topLeading) {
                path.stroke(.black.opacity(0.55), lineWidth: 4)
                path.stroke(.cyan, style: StrokeStyle(lineWidth: 2, dash: [6, 3]))
                Circle().fill(.cyan).overlay { Circle().stroke(.white, lineWidth: 2) }
                    .frame(width: 15, height: 15).shadow(radius: 3).position(knob)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Hand crank")
            .accessibilityValue("\((angle * 180 / .pi).formatted()) degrees")
            .accessibilityAdjustableAction { direction in
                document.turnMotor(drive, radians: (direction == .increment ? 1 : -1) * .pi / 12)
            }
            hint("Drag the ring  ·  \(Int((angle * 180 / .pi).rounded()))°")
        } else {
            hint("Turn the view to face the input shaft")
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(.callout.monospacedDigit()).padding(8)
            .background(.regularMaterial, in: Capsule()).padding(.leading, 14).padding(.top, 56)
            .allowsHitTesting(false)
    }
}

struct MotionTrackEditor: View {
    @Binding var track: MotorDrive.Track
    let linear: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Synchronized track", systemImage: "timeline.selection").fontWeight(.semibold)
            Picker("Curve", selection: $track.curve) {
                Text("Linear").tag(MotorDrive.Track.Curve.linear)
                Text("Smooth").tag(MotorDrive.Track.Curve.smooth)
            }.pickerStyle(.segmented)
            Stepper("Cycles × \(track.cycles)", value: $track.cycles, in: 1...1000)
            Text("Time per cycle (%) · \(linear ? "Travel (mm)" : "Rotation (°)")")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(Array(track.keys.enumerated()), id: \.offset) { index, key in
                let middle = index > 0 && index < track.keys.count - 1
                HStack {
                    TextField("Time %", value: Binding(get: { key.fraction * 100 }, set: { percent in
                        if track.keys.indices.contains(index) { track.keys[index].fraction = percent / 100 }
                    }), format: .number).disabled(!middle)
                    TextField("Travel", value: Binding(get: { key.value }, set: { value in
                        if track.keys.indices.contains(index) { track.keys[index].value = value }
                    }), format: .number).disabled(index == 0)
                    Button("Insert key after", systemImage: "plus") {
                        let next = track.keys[index + 1]
                        track.keys.insert(.init(fraction: (next.fraction + key.fraction) / 2,
                                                value: (next.value + key.value) / 2), at: index + 1)
                    }.disabled(index == track.keys.count - 1 || track.keys.count >= 128)
                    Button("Delete key", systemImage: "minus") { track.keys.remove(at: index) }.disabled(!middle)
                }.labelStyle(.iconOnly).textFieldStyle(.roundedBorder).monospacedDigit()
            }
            Text("Each cycle spans 0–100%. Repeat a position to hold it. Smooth eases to a stop at every key.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(9).background(.quaternary, in: RoundedRectangle(cornerRadius: 9))
    }
}
