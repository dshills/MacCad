import MacCadCore
import MacCadSketch
import SwiftUI
import simd

struct LinkagePlayback {
    let graph: AssemblyMechanism
    let study: LinkageStudy
    let report: LinkageStudy.Report
    var step: Int
    var playing = false
    var frame: LinkageStudy.Frame { report.frames[step] }
    var loops: Bool {
        guard report.stop == nil, let first = report.frames.first, let last = report.frames.last else { return false }
        return zip(first.poses, last.poses).allSatisfy {
            simd_distance($0.translation, $1.translation) < 1e-4 && abs(simd_dot($0.rotation, $1.rotation)) > 0.9999999
        }
    }
}

extension SceneDocument {
    var canRunLinkage: Bool {
        canStartFeature && !isExporting && viewportSection == nil && blueprintSplit == nil && part.package.manifest.mechanism != nil
    }

    func showLinkage(graph: AssemblyMechanism, study: LinkageStudy, report: LinkageStudy.Report, step: Int) throws {
        guard linkageState != nil || canRunLinkage, graph == part.package.manifest.mechanism,
              report.frames.indices.contains(step) else {
            throw MCPFailure("Check the solved step, close other edits and read the current linkage.")
        }
        closeLinkage()
        linkagePose = graph.playback(report.frames[step], relativeTo: report.frames[0])
        linkageState = .init(graph: graph, study: study, report: report, step: step)
    }

    func closeLinkage() { linkageTask?.cancel(); linkageTask = nil; linkagePose = [:]; linkageState = nil }

    func runLinkage() {
        guard canRunLinkage, linkageTask == nil, let graph = part.package.manifest.mechanism, let study = graph.study else { return }
        let revision = part.package.manifest.revision
        linkageTask = Task { [weak self] in
            do {
                let report = try await MacCadMCP.runDetached { try graph.run(study) }
                guard let self, !Task.isCancelled else { return }
                linkageTask = nil
                guard revision == part.package.manifest.revision, canRunLinkage, !linkageOpen else { return }
                try showLinkage(graph: graph, study: study, report: report, step: 0)
                playLinkage()
            } catch {
                guard !Task.isCancelled else { return }
                self?.linkageTask = nil; self?.report(error)
            }
        }
    }

    func seekLinkage(_ step: Int, playing: Bool = false) {
        guard var state = linkageState, state.report.frames.indices.contains(step) else { return }
        if !playing { linkageTask?.cancel(); linkageTask = nil }
        state.playing = playing; state.step = step
        linkagePose = state.graph.playback(state.frame, relativeTo: state.report.frames[0])
        linkageState = state
    }

    func playLinkage() {
        guard let s = linkageState, !s.playing, s.report.frames.count > 1 else { return }
        let last = s.report.frames.count - 1, initial = s.step == last ? 0 : s.step
        let speed = 6 * s.study.rpm * Double(s.study.steps) / abs(s.study.sweepDegrees), loop = s.loops
        seekLinkage(initial, playing: true)
        linkageTask = Task { @MainActor [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(33)) } catch { return }
                guard let self, let state = linkageState, state.playing else { return }
                let t = (ProcessInfo.processInfo.systemUptime - start) * speed + Double(initial)
                if !loop && t >= Double(last) { seekLinkage(last); return }
                let next = Int(t.truncatingRemainder(dividingBy: Double(last)))
                if next != state.step { seekLinkage(next, playing: true) }
            }
        }
    }
}

struct LinkagePanel: View {
    @ObservedObject var document: SceneDocument
    @CurrentWorkspaceStyle private var style
    @State private var details = false

    var body: some View {
        if let s = document.linkageState {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Button { s.playing ? document.seekLinkage(s.step) : document.playLinkage() } label: {
                        Label(s.playing ? "Pause" : "Play", systemImage: s.playing ? "pause.fill" : "play.fill")
                    }.buttonStyle(.borderedProminent).disabled(s.report.frames.count < 2)
                    Slider(value: Binding(get: { Double(s.step) }, set: { document.seekLinkage(Int($0.rounded())) }),
                           in: 0...Double(max(1, s.report.frames.count - 1)), step: 1)
                        .accessibilityLabel("Input angle").disabled(s.report.frames.count < 2)
                    Text("\(s.frame.degrees, specifier: "%.1f")°").monospacedDigit()
                    if let d = s.frame.dynamics { Text("\(d.torqueNM, specifier: "%.3f") Nm").monospacedDigit() }
                    Button(details ? "Hide results" : "Results") { details.toggle() }
                    Button("Done") { document.closeLinkage() }
                }
                if let stop = s.report.stop { Text(stop).foregroundStyle(.orange) }
                if details { LinkageResults(state: s); camAngles(s) }
            }.font(.callout).padding(.horizontal, 14).padding(.vertical, 8).background(style.ledger).tint(style.controlTint)
            Divider()
        } else if document.canRunLinkage, let study = document.part.package.manifest.mechanism?.study {
            HStack {
                if document.linkageTask != nil {
                    ProgressView().controlSize(.small); Text("Solving linkage…"); Spacer()
                    Button("Cancel") { document.closeLinkage() }
                } else {
                    Button { document.runLinkage() } label: { Label("Run Linkage", systemImage: "play.circle.fill") }
                        .buttonStyle(.borderedProminent)
                    Text("\(study.rpm, specifier: "%g") rpm · \(study.steps) steps").foregroundStyle(.secondary)
                    Spacer()
                    Button("Edit Study…") { document.linkageOpen = true }
                }
            }.padding(.horizontal, 14).padding(.vertical, 6).background(style.ledger).tint(style.controlTint)
            Divider()
        }
    }

    @ViewBuilder private func camAngles(_ state: LinkagePlayback) -> some View {
        let cams = state.study.drivers.filter { $0.cam != nil }
        if !cams.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing: 16) {
                    ForEach(cams, id: \.constraint) { drive in
                        Text("Cam #\(drive.constraint) · \(drive.angleDegrees(at: state.frame.degrees), specifier: "%.1f")°")
                    }
                }.font(.caption.monospacedDigit())
            }.fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct LinkageResults: View {
    let state: LinkagePlayback
    @State private var reaction = 0
    var body: some View {
        HStack {
            if let dynamics = state.frame.dynamics {
                Canvas { context, size in
                    let torques = state.report.frames.map { $0.dynamics?.torqueNM ?? 0 }
                    let scale = size.height * 0.45 / max(1e-10, torques.map(abs).max() ?? 0)
                    let dx = size.width / Double(max(1, torques.count - 1))
                    context.stroke(.polyline(torques.enumerated().map { CGPoint(x: Double($0.offset) * dx, y: size.height / 2 - $0.element * scale) }),
                                   with: .color(.orange), lineWidth: 1.5)
                    context.fill(.circle(center: CGPoint(x: Double(state.step) * dx, y: size.height / 2 - dynamics.torqueNM * scale), radius: 3),
                                 with: .color(.primary))
                }.frame(minWidth: 100, maxWidth: 240, minHeight: 50, maxHeight: 56).accessibilityLabel("Input torque over the cycle")
                VStack(alignment: .leading) {
                    Text("Kinetic \(dynamics.kineticJ, specifier: "%.3g") J · Potential \(dynamics.potentialJ, specifier: "%.3g") J")
                    Text("Inertia \(dynamics.equivalentInertiaKGM2, specifier: "%.3g") kg·m²")
                    if let ratio = dynamics.mechanicalAdvantage { Text("Advantage \(ratio, specifier: "%.3g")×") }
                }
                if dynamics.reactions.indices.contains(reaction) {
                    let r = dynamics.reactions[reaction]
                    VStack(alignment: .leading) {
                        Picker("Joint", selection: $reaction) {
                            ForEach(dynamics.reactions.indices, id: \.self) { Text("#\(dynamics.reactions[$0].constraint)").tag($0) }
                        }.frame(width: 124)
                        Text("\(simd_length(r.forceN), specifier: "%.3g") N · \(simd_length(r.momentNM), specifier: "%.3g") Nm")
                    }
                }
            }
            if let t = state.frame.trace {
                Text("Trace (mm)\n\(t.x, specifier: "%.1f"), \(t.y, specifier: "%.1f"), \(t.z, specifier: "%.1f")")
            }
        }.font(.caption.monospacedDigit())
    }
}

struct LinkageEditor: View {
    let document: SceneDocument
    let graph: AssemblyMechanism
    let revision: UInt64
    @State private var study: LinkageStudy
    @State private var busy = false
    @State private var message = ""
    @Environment(\.dismiss) private var dismiss

    init(document: SceneDocument) {
        self.document = document
        let m = document.part.package.manifest
        revision = m.revision
        let g = m.mechanism ?? AssemblyMechanism(groups: [], constraints: [])
        graph = g
        let first = g.constraints.firstIndex { $0.kind == .hinge }
        _study = State(initialValue: g.study ?? LinkageStudy(drivers: first.map { [.init(constraint: $0 + 1)] } ?? []))
    }

    private func number(_ title: String, _ value: Binding<Double>) -> some View {
        HStack { Text(title); NumField(title, value: value, decimals: 6).labelsHidden() }
    }
    private func triplet(_ name: String, _ point: Binding<SIMD3<Double>>) -> some View {
        HStack {
            Text(name).frame(width: 118, alignment: .leading)
            ForEach(0..<3, id: \.self) { i in
                number(["X", "Y", "Z"][i], .map(point, get: { $0[i] }, set: { $0[i] = $1 }))
            }
        }
    }
    private func group(_ id: Binding<CADID>) -> some View {
        Picker("Rigid group", selection: id) {
            ForEach(graph.groups.indices, id: \.self) { i in
                let g = graph.groups[i]
                if let b = g.bodies.first { Text(g.name).tag(g.bodies.contains(id.wrappedValue) ? id.wrappedValue : b) }
            }
        }
    }

    @ViewBuilder private func drive(_ i: Int) -> some View {
        if let driver = $study.drivers.safeItem(i) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Picker("Hinge", selection: driver.constraint) {
                        ForEach(graph.constraints.indices, id: \.self) { n in
                            let rule = graph.constraints[n]
                            if rule.kind == .hinge {
                                let name = graph.groups.first { $0.bodies.contains { $0 == rule.b.body } }?.name ?? "Ground"
                                Text("#\(n + 1) · \(name)").tag(n + 1)
                            }
                        }
                    }
                    number("Ratio", driver.ratio).frame(width: 116)
                    Toggle("Cam", isOn: .toggle(driver.cam, default: .init(startDegrees: 180, durationDegrees: 180, liftDegrees: 25)))
                        .toggleStyle(.checkbox)
                        .help("Lift and return once per cam turn. The ratio sets cam turns per input turn.")
                    Button("Remove") { if study.drivers.indices.contains(i) { study.drivers.remove(at: i) } }
                }
                if let cam = Binding(driver.cam) {
                    HStack {
                        number("Start (°)", cam.startDegrees); number("Duration (°)", cam.durationDegrees); number("Lift (°)", cam.liftDegrees)
                    }
                    HStack {
                        camProfile(driver.wrappedValue)
                        Text("The hinge peaks halfway through the lift and return. The ratio sets cam turns per input turn.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func camProfile(_ drive: LinkageStudy.Driver) -> some View {
        let sweep = study.sweepDegrees, steps = study.steps
        return Canvas { context, size in
            guard let cam = drive.cam, (1...360).contains(cam.durationDegrees),
                  (-180...180).contains(cam.liftDegrees), (1...720).contains(steps) else { return }
            let values = (0...steps).map { drive.angleDegrees(at: sweep * Double($0) / Double(steps)) }
            guard values.allSatisfy(\.isFinite) else { return }
            let mid = size.height / 2, scale = (mid - 2) / max(1, abs(cam.liftDegrees))
            context.strokeLine(.init(x: 0, y: mid), .init(x: size.width, y: mid), color: .secondary.opacity(0.5))
            let pts = values.enumerated().map { CGPoint(x: size.width * Double($0.offset) / Double(steps), y: mid - scale * $0.element) }
            context.stroke(.polyline(pts), with: .color(.accentColor), lineWidth: 1.6)
        }.frame(width: 132, height: 32)
            .accessibilityLabel("Cam displacement over the sampled sweep")
            .help("Relative hinge angle at each study step. Increase steps to resolve short lifts.")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Linkage Study", systemImage: "waveform.path.ecg").font(.title2.bold())
            Text("Drive one hinge per independent motion. Positive angles turn B around A’s axis.").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        number("Sweep (°)", $study.sweepDegrees); number("rpm", $study.rpm)
                        Stepper("\(study.steps) steps", value: $study.steps, in: 1...720)
                    }
                    ForEach(study.drivers.indices, id: \.self) { drive($0) }
                    Button("Add drive") {
                        if let i = graph.constraints.indices.first(where: { n in
                            graph.constraints[n].kind == .hinge && !study.drivers.contains { $0.constraint == n + 1 }
                        }) { study.drivers.append(.init(constraint: i + 1)) }
                        else { message = "Add another hinge in Assembly Constraints." }
                    }
                    Divider()
                    Text("Dynamics").font(.headline)
                    Text("Authored coordinates in mm. Use world forces in N and principal inertias in kg·mm². Unspecified groups are massless.").font(.caption)
                    triplet("Gravity (m/s²)", $study.gravity)
                    number("Input radius (mm)", $study.inputRadiusMM)
                    if let trace = Binding($study.tracer), let id = Binding(trace.body) {
                        HStack { group(id); Button("Remove trace") { study.tracer = nil } }
                        triplet("Trace point", trace.point)
                    } else if let id = graph.groups.first?.bodies.first {
                        Button("Add trace point") { study.tracer = .init(body: id, point: .zero) }
                    }
                    ForEach(study.loads.indices, id: \.self) { load($0) }
                    if let id = graph.groups.first?.bodies.first {
                        Button("Add mass or force") { study.loads.append(.init(body: id, center: .zero, massKG: 1)) }
                    }
                }.padding(.trailing, 12)
            }
            if busy { ProgressView("Preparing study…").controlSize(.small) }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            HStack {
                if graph.study != nil { Button("Clear study") { run(clear: true) } }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Preview") { run(save: false) }
                Button("Save and run") { run() }.keyboardShortcut(.defaultAction)
            }
        }.disabled(busy).padding(22).frame(width: 656, height: 540)
    }

    @ViewBuilder private func load(_ i: Int) -> some View {
        if let value = $study.loads.safeItem(i) {
            VStack {
                Divider()
                HStack {
                    group(value.body); number("kg", value.massKG)
                    Button("Remove") { if study.loads.indices.contains(i) { study.loads.remove(at: i) } }
                }
                triplet("Mass center", value.center); triplet("Inertia", value.inertiaKGMM2); triplet("Force", value.forceN)
                if let p = Binding(value.point) {
                    triplet("Force position", p); Button("Use mass center") { value.point.wrappedValue = nil }
                } else { Button("Offset force") { value.point.wrappedValue = value.center.wrappedValue } }
            }
        }
    }

    private func run(save: Bool = true, clear: Bool = false) {
        let request = study; busy = true
        Task {
            defer { busy = false }
            do {
                var updated = graph
                if clear {
                    updated.study = nil; try await document.setMechanism(updated, at: revision, preview: false); dismiss(); return
                }
                let base = graph
                let result = try await Task.detached { try base.run(request) }.value
                guard revision == document.part.package.manifest.revision else { throw MCPFailure("Reopen the study after edits.") }
                if save && graph.study != request {
                    updated.study = request; try await document.setMechanism(updated, at: revision, preview: false)
                }
                try document.showLinkage(graph: updated, study: request, report: result, step: 0)
                dismiss(); document.playLinkage()
            } catch { message = error.localizedDescription }
        }
    }
}
