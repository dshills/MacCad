import SwiftUI
import MacCadCore

extension PhysicsPlayground {
    var velocityLabel: String {
        let value = angular ? speed * 30 / .pi : speed
        return value.formatted(.number.precision(.fractionLength(1))) + (angular ? " rpm" : " mm/s")
    }
    var energyLabel: String {
        let joules = sample.kineticJ
        return (joules < 1 ? joules * 1e3 : joules).formatted(.number.precision(.fractionLength(2))) +
            (joules < 1 ? " mJ" : " J")
    }
}

struct PhysicsInspector: View {
    @ObservedObject var document: SceneDocument
    let run: PhysicsPlayground
    let playback: JointPlayback
    @State private var draft: PhysicsPlayground.Setup
    @State private var velocity: Double

    init(document: SceneDocument, run: PhysicsPlayground, playback: JointPlayback) {
        self.document = document
        self.run = run
        self.playback = playback
        _draft = State(initialValue: run.setup)
        _velocity = State(initialValue: run.angular ? 120 : 100)
    }

    private var force: String { run.angular ? "N·m" : "N" }
    private var length: String { run.angular ? "rad" : "m" }
    private var speed: String { run.angular ? "rpm" : "mm/s" }
    private var loaded: Bool { draft == run.setup && !document.isWorking }

    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 5)
            TextField(title, value: value, format: .number.grouping(.never).precision(.significantDigits(1...8)))
                .labelsHidden().monospacedDigit().multilineTextAlignment(.trailing).frame(width: 85)
        }
    }
    private func parameter(_ key: WritableKeyPath<PhysicsPlayground.Setup, Double?>, _ current: Double) -> Binding<Double> {
        Binding(get: { draft[keyPath: key] ?? current }, set: { draft[keyPath: key] = $0 })
    }
    private func metric(_ title: String, _ value: Double, _ unit: String) -> some View {
        LabeledContent(title, value: value.formatted(.number.precision(.significantDigits(1...4))) + " " + unit)
            .monospacedDigit()
    }
    private var scope: some View {
        VStack(spacing: 8) {
            HStack {
                Text("Speed").font(.caption).foregroundStyle(.secondary)
                Text(run.velocityLabel).fontWeight(.semibold)
                Spacer()
                Text(run.energyLabel).foregroundStyle(.orange)
            }
            Canvas { context, size in
                let middle = size.height / 2
                var base = Path()
                base.move(to: CGPoint(x: 0, y: middle)); base.addLine(to: CGPoint(x: size.width, y: middle))
                context.stroke(base, with: .color(.secondary.opacity(0.5)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                var signal = Path()
                for (index, v) in run.trace.enumerated() {
                    let x = size.width * Double(index + 160 - run.trace.count) / 159
                    let point = CGPoint(x: x, y: middle - (middle - 3) * v / max(0.001, run.peakSpeed))
                    if index == 0 { signal.move(to: point) } else { signal.addLine(to: point) }
                }
                context.stroke(signal, with: .color(.mint), style: .init(lineWidth: 2, lineJoin: .round))
            }.frame(height: 50).accessibilityHidden(true)
            HStack {
                Text(run.seconds.formatted(.number.precision(.fractionLength(2))) + " s")
                Spacer()
                Text("Impacts \(run.impacts)")
            }.font(.caption).foregroundStyle(.secondary)
        }
        .monospacedDigit().padding(10)
        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }

    private var controls: some View {
        Group {
            Text(run.angular ? "Spin the ring and release to coast." : "Drag the arrow, then release to slide.")
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(playback.playing ? "Pause" : "Release", systemImage: playback.playing ? "pause.fill" : "play.fill") {
                    document.toggleJointCycle()
                }.buttonStyle(.borderedProminent)
                Spacer()
                Picker("Playback speed", selection: Binding(get: { playback.speed }, set: { document.setJointSpeed($0) })) {
                    ForEach([0.25, 0.5, 1, 2], id: \.self) { rate in Text(rate.formatted() + "×").tag(rate) }
                }.labelsHidden().fixedSize()
            }
            HStack {
                field(speed, $velocity)
                Button("Flick") { document.playPhysics(velocity: run.angular ? velocity * .pi / 30 : velocity) }
            }
        }.disabled(!loaded)
    }

    private var conditions: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Test conditions").font(.headline)
            Picker("Material", selection: $draft.densityKgM3) {
                Text("Saved density").tag(Double?.none)
                ForEach([("Steel", 7850.0), ("Aluminum", 2700), ("Brass", 8500), ("PLA", 1240)], id: \.0) { name, density in
                    Text(name).tag(Optional(density))
                }
                if let value = draft.densityKgM3, ![7850,2700,8500,1240].contains(value) {
                    Text("Custom").tag(Optional(value))
                }
            }
            if draft.densityKgM3 != nil { field("Density (kg/m³)", parameter(\.densityKgM3, 2700)) }
            Picker("Gravity axis", selection: $draft.gravityAxis) {
                ForEach(PhysicsPlayground.Setup.Axis.allCases, id: \.self) { Text($0.rawValue.uppercased()).tag($0) }
            }.pickerStyle(.segmented)
            field("Gravity (m/s²)", $draft.gravity)
            field("Load (\(force))", $draft.load)
            field("Friction (\(force))", $draft.friction)
            field("Damping (\(force)·s/\(length))", parameter(\.damping, run.damping))
            field("Spring (\(force)/\(length))", parameter(\.stiffness, run.stiffness))
            field("Neutral (\(run.angular ? "rad" : "mm"))", parameter(\.neutral, run.neutral))
            field("Rebound (0–1)", $draft.restitution)
            if playback.motion.kind == .hinge {
                if playback.motion.span >= 2 * .pi - 1e-10 {
                    Toggle("Free spin past limits", isOn: $draft.continuous)
                        .help("Ignore angle stops for a continuous shaft without a spring or contact guard")
                }
                if document.part.package.manifest.compoundMotion != nil {
                    Toggle("Linked rotors", isOn: $draft.linkedRotors)
                }
            }
            Toggle("Stop at contact", isOn: $draft.stopAtContact)
                .help("Precompute both paths and hold at the first unverified interval. Turn off Linked rotors and Free spin first.")
            HStack {
                Button("Defaults") { draft = .init() }
                Spacer()
                Button("Restart test") { document.preparePhysics(draft) }
                    .disabled(document.isWorking)
            }
            if document.isWorking { ProgressView().controlSize(.small) }
            else if !loaded { Text("Restart to use the new settings.").foregroundStyle(.orange) }
        }
    }

    var body: some View {
        scope
        controls
        if !run.rotors.isEmpty {
            ForEach(run.rotors.indices, id: \.self) { i in
                let rotor = run.rotors[i]
                metric(rotor.name, rotor.gain * run.speed * 30 / .pi, "rpm")
            }
        }
        if run.stops.values.contains(where: { $0.status == .unresolved }) {
            Text("Path unresolved. Travel stops at the last verified pose.").foregroundStyle(.orange)
        }
        Divider()
        conditions.onChange(of: draft) { _, _ in
            if playback.playing { document.settleJoint() }
        }
        DisclosureGroup("Measurements") {
            metric("Moving", run.inertia.mass, "kg")
            if run.angular { metric("Inertia", run.inertia.effective, "kg·m²") }
            metric("Gravity", run.sample.gravityLoad, force)
            metric("Spring", run.sample.springLoad, force)
            metric("Spring energy", run.sample.springJ, "J")
            metric("Travel", run.travel, run.angular ? "rad" : "mm")
            metric("Peak energy", run.peakEnergyJ, "J")
            if run.inertia.fallbackCount > 0 {
                Text("\(run.inertia.fallbackCount) bodies use 2,700 kg/m³ fallback.").foregroundStyle(.secondary)
            }
        }
        Text("Test poses are temporary. Only the active axis moves, with eligible linked rotors. Contact checks are optional.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
