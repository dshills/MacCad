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
        playbackDrive = nil
        playbackRate = 1
        playbackLoops = false
    }

    func closeMotor() {
        guard motorEditorID != nil else { return }
        pauseMotor()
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
    }

    func playMotor(_ motion: MotorDrive.Resolved) {
        pauseMotor()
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
        case .belt: "Open belt"
        case .crossedBelt: "Crossed belt"
        case .rack: "Rack and pinion"
        case .feed: "Linear feed"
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
    @State private var resolved: Result<MotorDrive.Resolved, Error>

    init(document: SceneDocument) {
        self.document = document
        let first = document.selectedBody ?? document.part.assembledBodies.first?.id ?? CADID()
        let drive = document.part.package.manifest.motorDrive ??
            MotorDrive(rpm: 15, turns: 1, stages: [.init(body: first, kind: .motor, axis: .z)])
        _draft = State(initialValue: drive)
        _resolved = State(initialValue: .failure(SketchError.invalid("Preparing motor…")))
    }

    private func name(_ id: CADID) -> String { document.bodyDisplayNames.label(for: id) }
    private var ids: [CADID] { document.part.assembledBodies.map(\.id) }
    private var previous: [MotorDrive.Stage] { draft.stages.prefix(selected).filter { !$0.kind.linear } }
    private var free: [CADID] {
        let reserved = Set(draft.stages.flatMap(\.members))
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
                    guard let next = free.first, let source = draft.stages.last(where: { !$0.kind.linear }) else { return }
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
                    Text(selected == 0
                         ? "Choose the body that turns first and its axis. Use + to connect another moving part."
                         : "Choose a driven body, the wheel that moves it and how they connect.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if draft.stages.indices.contains(selected) { stageEditor($draft.stages[selected]).id(selected) }
                    if case .failure(let error) = resolved { Text(error.localizedDescription).foregroundStyle(.red) }
                    if let motion {
                        Divider()
                        ForEach(motion.steps, id: \.stage.body) { step in
                            HStack {
                                Text(name(step.stage.body)).lineLimit(1)
                                Spacer()
                                let speed = step.ratio * draft.rpm
                                Text(speed.formatted(.number.precision(.fractionLength(0...3))) + (step.stage.kind.linear ? " mm/min" : " rpm"))
                                    .monospacedDigit()
                            }.font(.caption)
                        }
                        Divider()
                        Stepper("\(samples) sample positions", value: $samples, in: 2...61)
                        Button(scan == nil ? "Check for Collisions" : "Stop Checking") {
                            if scan != nil { scan?.cancel(); scan = nil; message = nil }
                            else { check(motion) }
                        }
                        Text("Stops at the first detected overlap. Contact between samples can be missed.")
                            .foregroundStyle(.secondary).font(.caption)
                    }
                    if let message { Text(message).font(.callout) }
                    if let error = document.error { Text(error).foregroundStyle(.red) }
                }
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
                    Button("Remove") { save(nil) }
                }
                Spacer()
                Button("Save Drive") { save(draft) }.buttonStyle(.borderedProminent)
                    .disabled(motion == nil || scan != nil || draft == document.part.package.manifest.motorDrive)
            }
        }
        .padding(14).controlSize(.small)
        .onAppear { resolved = Result { try draft.resolve(in: document.part) } }
        .onChange(of: draft) { _, _ in
            // A manual edit transfers the preview to the user, including on MCP disconnect.
            document.automatedMotor = false
            resolved = Result { try draft.resolve(in: document.part) }
            scan?.cancel(); scan = nil; message = nil
            document.pauseMotor(); document.motorPose = [:]; document.motorFraction = 0
        }
        .onChange(of: selected) { _, _ in filter = "" }
        .onDisappear { scan?.cancel() }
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
            Picker("Driven by", selection: link.driver) {
                ForEach(previous, id: \.body) { stage in Text(name(stage.body)).tag(Optional(stage.body)) }
            }
            Picker("Link", selection: link.kind) {
                ForEach(MotorDrive.Kind.allCases.filter { $0 != .motor }, id: \.self) { kind in Text(kind.title).tag(kind) }
            }.onChange(of: current.kind) { _, kind in
                link.feedMM.wrappedValue = kind == .feed ? 1 : nil
                if kind.linear { link.diameterMM.wrappedValue = nil; link.pivot.wrappedValue = nil }
            }
        }
        Picker(current.kind.linear ? "Travel" : "Axis", selection: link.axis) {
            ForEach(MotorDrive.Axis.allCases, id: \.self) { axis in Text(axis.rawValue.uppercased()).tag(axis) }
        }.pickerStyle(.segmented)
        Toggle("Reverse direction", isOn: Binding(get: { current.reverse == true }, set: { link.reverse.wrappedValue = $0 }))
        if current.kind == .feed {
            field("mm / turn", Binding(get: { current.feedMM ?? 1 }, set: { link.feedMM.wrappedValue = $0 }))
        }
        if !current.kind.linear {
            Toggle("Manual pulley diameter", isOn: Binding(get: { current.diameterMM != nil },
                set: { link.diameterMM.wrappedValue = $0 ? 40 : nil }))
            if let diameter = current.diameterMM {
                field("Pitch Ø mm", Binding(get: { diameter }, set: { link.diameterMM.wrappedValue = $0 }))
            }
            Text("Native gears use their pitch diameters. Set the pitch for other wheels.").font(.caption).foregroundStyle(.secondary)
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
        scan = Task { @MainActor in
            defer { if !Task.isCancelled { scan = nil } }
            do {
                for index in 0..<count {
                    try Task.checkCancellation()
                    let f = Double(index) / Double(count - 1)
                    document.positionMotor(motion, at: f)
                    message = "Checking position \(index + 1) of \(count)…"
                    let report = try await motion.check(at: f, in: part, using: document.geometry)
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
            } else if document.part.package.manifest.explodedView != nil, document.canEditExplodedView {
                Button("Play Explosion", systemImage: "play.fill", action: document.playSavedExplosion)
                    .buttonStyle(.borderedProminent)
                    .help("Watch the saved groups move apart")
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
            row(hasDrive ? "Edit Motor Drive" : "Set Up Motor Drive", "gearshape.2",
                hasDrive ? "Adjust speed, scrub the drive or check for collisions." : "Spin a body, then connect gears, belts or a sliding rack.",
                document.canBeginMotor, document.beginMotor)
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
                if let step = motion.steps.first(where: { $0.stage.kind.linear }) {
                    let unit = document.unit
                    let distance = abs(step.ratio * motion.drive.turns) / unit.multiplier
                    Text("Travel  \(number(distance * document.motorFraction)) / \(number(distance)) \(unit.rawValue)")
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
