import SwiftUI
import MacCadCore
import MacCadSketch
import simd

extension SceneDocument {
    var canBeginMotor: Bool {
        canStartFeature && !showsStudio && !saving && !isExporting && !commandSearch && featureInsertion == nil
            && !part.assembledBodies.isEmpty && viewportSection == nil && blueprintSplit == nil
    }

    func beginMotor() {
        guard canBeginMotor else { return }
        finishMeasurement()
        motorEditorID = UUID()
    }

    func pauseMotor() {
        motorTask?.cancel()
        motorTask = nil
        motorPlaying = false
    }

    func closeMotor() {
        guard motorEditorID != nil else { return }
        pauseMotor()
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
        let start = ProcessInfo.processInfo.systemUptime - motorFraction * motion.duration
        motorPlaying = true
        motorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled, let self, self.motorEditorID != nil {
                let fraction = (ProcessInfo.processInfo.systemUptime - start) / motion.duration
                self.positionMotor(motion, at: fraction)
                if fraction >= 1 { self.pauseMotor(); break }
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
            Label("Motor Drive", systemImage: "gearshape.2").font(.headline)
            HStack {
                field("RPM", $draft.rpm)
                field("Turns", $draft.turns)
            }
            HStack {
                Button {
                    guard let motion else { return }
                    if document.motorPlaying { document.pauseMotor() } else { document.playMotor(motion) }
                } label: { Image(systemName: document.motorPlaying ? "pause.fill" : "play.fill") }
                .accessibilityLabel(document.motorPlaying ? "Pause motor" : "Play motor")
                Slider(value: Binding(get: { document.motorFraction }, set: { fraction in
                    guard let motion else { return }
                    document.pauseMotor()
                    document.positionMotor(motion, at: fraction)
                }), in: 0...1).accessibilityLabel("Motor position")
                Text(document.motorFraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
            }.disabled(motion == nil || scan != nil)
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
