import MacCadCore
import MacCadPersistence
import MacCadSketch
import SwiftUI

struct DynamicsSession {
    let id = UUID()
    let plan: RigDynamics
    let report: RigDynamics.Report
    var index = 0
    var playing = false
    var frame: RigDynamics.Sample { report.frames[index] }
    var fraction: Double { Double(index) / Double(report.frames.count - 1) }
}

extension SceneDocument {
    func dynamicsMasses(_ plan: RigDynamics, in rig: CompoundMotion) async throws -> RigDynamics.Inertias {
        let bodies = part.assembledBodies
        let evaluation = part.evaluationID
        try rig.validate(members: Set(bodies.map(\.id)))
        try plan.validate(rig)
        let records = Dictionary(uniqueKeysWithValues: part.package.manifest.bodies.map { ($0.id, $0) })
        var group = [CADID: Int]()
        for (i, j) in rig.joints.enumerated() {
            for id in j.bodies { group[id] = i }
        }
        let sets = Dictionary(grouping: bodies) { group[$0.id] ?? -1 }
        var masses = [RigDynamics.Mass]()
        for i in -1..<plan.axes.count {
            try Task.checkCancellation()
            guard let members = sets[i] else {
                masses.append(.empty)
                continue
            }
            let override = i < 0 ? nil : plan.axes[i].material?.density
            var count = 0
            let values = members.map { body -> Double in
                if let v = override ?? records[body.id]?.densityKgM3 { return v }
                count += 1
                return plan.fallback.density
            }
            let m = try await geometry.physicalMassProperties(
                of: members.map(\.scene.solid), densitiesKgM3: values, study: true)
            guard evaluation == part.evaluationID else { throw MCPFailure("Geometry changed. Recalculate loads.") }
            masses.append(
                .init(
                    kg: m.mass, centerMM: m.centroid, diagonal: m.diagonal, offDiagonal: m.offDiagonal, fallbackCount: count))
        }
        return .init(fixed: masses[0], links: Array(masses.dropFirst()))
    }

    func analyzeLoads(_ plan: RigDynamics, samples: Int = 121, balance: Bool = false) async throws -> (
        DynamicsSession, RigDynamics.Balance?
    ) {
        guard let rig = part.package.manifest.compoundMotion else { throw MCPFailure("Save a set of joints first.") }
        let evaluation = part.evaluationID
        let revision = part.package.manifest.revision
        let masses = try await dynamicsMasses(plan, in: rig)
        let result = try await MacCadMCP.runDetached {
            let search = balance ? try plan.balance(rig, masses, samples: samples) : nil
            let chosen = search?.best ?? plan
            return (chosen, try chosen.solve(rig, masses, samples: samples), search)
        }
        guard evaluation == part.evaluationID, revision == part.package.manifest.revision else {
            throw MCPFailure("The assembly changed during analysis. Try again.")
        }
        return (.init(plan: result.0, report: result.1), result.2)
    }

    func saveLoads(_ plan: RigDynamics?, at revision: UInt64) async throws {
        guard revision == part.package.manifest.revision, var rig = part.package.manifest.compoundMotion else {
            throw MCPFailure("Refresh the document before saving loads.")
        }
        rig.dynamics = plan
        try rig.validate(members: Set(part.assembledBodies.map(\.id)))
        if dynamicsSession != nil { closeCompound() }
        guard canOpenCompound else { throw MCPFailure("Finish the current operation first.") }
        guard rig.dynamics != part.package.manifest.compoundMotion?.dynamics else { return }
        var package = part.package
        package.manifest.compoundMotion = rig
        _ = try await evaluateMCPModel(at: revision) { try await $0.prepare(package) }
    }

    func openDynamics() {
        guard canOpenCompound, let rig = part.package.manifest.compoundMotion else { return }
        loadingLoads = true
        compoundState = CompoundControls()
        compoundTask = Task { @MainActor in
            do {
                let (session, _) = try await analyzeLoads(rig.dynamics ?? .init(joints: rig.joints.count))
                guard !Task.isCancelled, loadingLoads else { return }
                compoundTask = nil
                loadingLoads = false
                compoundState = nil
                try presentLoads(session)
            } catch {
                guard !Task.isCancelled else { return }
                closeCompound()
                report(error)
            }
        }
    }

    func presentLoads(_ session: DynamicsSession, fraction: Double = 0) throws {
        guard (0...1).contains(fraction), canOpenCompound || dynamicsSession != nil else {
            throw MCPFailure("Finish the current operation and use a fraction between zero and one.")
        }
        compoundTask?.cancel()
        compoundTask = nil
        if dynamicsSession == nil { compoundState = CompoundControls() }
        dynamicsSession = session
        scrubLoads(fraction)
    }

    func scrubLoads(_ fraction: Double) {
        guard var s = dynamicsSession, let rig = part.package.manifest.compoundMotion, fraction.isFinite else { return }
        s.index = Int((Double(s.report.frames.count - 1) * max(0, min(1, fraction))).rounded())
        let positions = Dictionary(uniqueKeysWithValues: s.frame.positions.enumerated().map { ($0.offset, $0.element) })
        compoundPose = s.plan.adjusted(rig).frame(.zero, positions: positions)
        dynamicsSession = s
    }

    func playLoads(_ play: Bool) {
        guard let s = dynamicsSession else { return }
        compoundTask?.cancel()
        compoundTask = nil
        dynamicsSession?.playing = play
        guard play else { return }
        let start = ProcessInfo.processInfo.systemUptime
        let from = s.fraction >= 1 ? 0 : s.fraction
        compoundTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self, self.dynamicsSession?.id == s.id else { return }
                let f = from + (ProcessInfo.processInfo.systemUptime - start) / s.plan.seconds
                self.scrubLoads(f)
                if f >= 1 {
                    self.dynamicsSession?.playing = false
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }
}

struct DynamicsPanel: View {
    @ObservedObject var document: SceneDocument
    let session: DynamicsSession
    let rig: CompoundMotion
    @CurrentWorkspaceStyle private var style
    @State private var selection: Int?
    @State private var editing = false
    @State private var busy = false
    @State private var note = ""
    @State private var original: DynamicsSession?
    private var frame: RigDynamics.Sample { session.frame }
    private var axis: Int { min(selection ?? session.plan.search?.drive ?? 0, rig.joints.count - 1) }
    private var joint: CompoundMotion.Joint { rig.joints[axis] }
    private var row: RigDynamics.Reaction { frame.reactions[axis] }
    private var unit: String { joint.linear ? "N" : "N·m" }
    private var tint: Color { session.report.passed ? .teal : .orange }
    private func f(_ n: Double) -> String { String(format: "%.2f", n) }
    private func jump(_ i: Int) {
        document.playLoads(false)
        document.scrubLoads(Double(i) / Double(session.report.frames.count - 1))
        selection = session.report.frames[i].reactions.firstIndex { !$0.warnings.isEmpty } ?? axis
    }
    private func update(_ plan: RigDynamics, balance: Bool = false) {
        busy = true
        note = ""
        document.playLoads(false)
        Task { @MainActor in
            defer { busy = false }
            do {
                let (next, search) = try await document.analyzeLoads(plan, balance: balance)
                guard session.id == document.dynamicsSession?.id else { return }
                if let search, let s = plan.search {
                    guard let i = search.bestIndex else {
                        note = "No match in \(search.trials.count) trials. Review ratings and travel."
                        return
                    }
                    let t = search.trials[i]
                    let gain =
                        s.minimizeBearing == true
                        ? "\(f(session.report.peakBearingN[s.drive])) → \(f(t.peakBearingN)) N"
                        : "\(f(session.report.peakEfforts[s.drive])) → \(f(t.peakEffort)) N·m"
                    note =
                        "\(search.trials.count) trials   ·   Slide \(f(t.locationMM)) mm   ·   Pivot \(f(t.pivotOffsetMM)) mm   ·   \(f(t.ballastKg)) kg   ·   Peak \(gain)"
                    selection = s.drive
                }
                original = session
                try document.presentLoads(next, fraction: session.fraction)
            } catch { note = error.localizedDescription }
        }
    }

    private var trace: some View {
        Canvas { context, size in
            let values = session.report.frames.map { $0.reactions[axis].effort }
            let limit = session.plan.axes[axis].maxEffort
            let h = size.height
            let w = size.width
            let peak = max(0.0001, values.map(abs).max() ?? 0, limit ?? 0)
            func y(_ value: Double) -> Double { h * (0.5 - 0.45 * value / peak) }
            func line(_ value: Double, _ color: Color) {
                var path = Path()
                path.move(to: .init(x: 0, y: y(value)))
                path.addLine(to: .init(x: w, y: y(value)))
                context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            line(0, .secondary.opacity(0.6))
            if let limit {
                line(limit, .orange)
                line(-limit, .orange)
            }
            var path = Path()
            for (i, value) in values.enumerated() {
                let point = CGPoint(x: w * Double(i) / Double(values.count - 1), y: y(value))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
            context.stroke(path, with: .color(.teal), lineWidth: 2)
            let x = w * session.fraction
            context.fill(Path(CGRect(x: x, y: 0, width: 1, height: h)), with: .color(.primary.opacity(0.6)))
            context.fill(Path(ellipseIn: CGRect(x: x - 4, y: y(row.effort) - 4, width: 8, height: 8)), with: .color(tint))
        }.frame(width: 154, height: 48).padding(5).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel("Drive effort, peak \(f(session.report.peakEfforts[axis])) \(unit)")
    }

    private func footprint(_ support: RigDynamics.Footprint) -> some View {
        Canvas { c, size in
            let w = support.widthMM
            let h = support.depthMM
            let scale = min(size.width / (w + 1), size.height / (h + 1)) * 0.84
            let rect = CGRect(
                x: (size.width - w * scale) / 2, y: (size.height - h * scale) / 2, width: w * scale, height: h * scale)
            c.stroke(Path(rect), with: .color(.secondary))
            let pad = support.marginMM * scale
            if 2 * pad < min(rect.width, rect.height) {
                c.fill(Path(rect.insetBy(dx: pad, dy: pad)), with: .color(.teal.opacity(0.22)))
            }
            func mark(_ p: RigDynamics.V, _ color: Color, _ r: Double) {
                let x = rect.midX + scale * (p.x - support.center.x)
                let y = rect.midY - scale * (p.y - support.center.y)
                let box = CGRect(
                    x: min(size.width - r, max(r, x)) - r, y: min(size.height - r, max(r, y)) - r, width: 2 * r, height: 2 * r
                )
                c.fill(Path(ellipseIn: box), with: .color(color))
            }
            mark(frame.centerMM, .primary, 4)
            if let p = frame.pressureMM { mark(p, frame.outside ? .orange : .teal, 2.8) }
        }.frame(width: 86, height: 58).help(
            "Plan view · Center of mass in foreground color, center of pressure in teal or orange. Markers stop at the chart edge."
        )
    }

    private func metric(_ title: String, _ text: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(style.secondary)
            Text(text).font(.system(.body, design: .rounded).weight(.semibold))
            Text(detail).font(.caption).foregroundStyle(style.secondary)
        }.fixedSize()
    }
    private var status: String {
        if frame.liftOff { return "No compressive support. Slow the move." }
        if frame.outside { return "Support margin too small. Widen the stance or shift ballast." }
        for (i, reaction) in frame.reactions.enumerated() {
            if let reason = reaction.warnings.first { return rig.joints[i].name + " · " + reason }
        }
        let m = session.report.inertias
        let count = m.links.reduce(m.fixed.fallbackCount) { $0 + $1.fallbackCount }
        return
            "\(f(frame.massKg)) kg   ·   \(count) bodies using \(session.plan.fallback.name) fallback   ·   Sampled estimates"
    }
    private var readings: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 18) {
                Picker("Joint", selection: Binding(get: { axis }, set: { selection = $0 })) {
                    ForEach(rig.joints.indices, id: \.self) { i in Text(rig.joints[i].name).tag(i) }
                }.labelsHidden().frame(width: 162)
                trace
                metric("Drive", f(row.effort) + " " + unit, "Peak " + f(session.report.peakEfforts[axis]))
                metric("Bearing", f(row.bearingN) + " N", "Peak " + f(session.report.peakBearingN[axis]))
                metric("Power", f(row.powerW) + " W", "Peak " + f(session.report.peakPowerW[axis]))
                if let b = session.plan.footprint {
                    footprint(b)
                    metric("Support margin", frame.marginMM.map { f($0) + " mm" } ?? "Lift-off", "Need " + f(b.marginMM))
                }
                if let d = row.deflectionMM, let stress = row.stressMPa {
                    metric("Flex estimate", f(d) + " mm", f(stress) + " MPa")
                }
                metric("Axial / radial", f(row.axialN) + " N", f(row.radialN) + " N")
                metric("Link mass", f(session.report.inertias.links[axis].kg) + " kg", "Geometry only")
            }
        }
    }
    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Label("Machine Loads", systemImage: "chart.xyaxis.line").font(.headline)
                Button {
                    document.playLoads(!session.playing)
                } label: {
                    Image(systemName: session.playing ? "pause.fill" : "play.fill")
                }.help(session.playing ? "Pause" : "Play move")
                Slider(
                    value: Binding(
                        get: { session.fraction },
                        set: {
                            document.playLoads(false)
                            document.scrubLoads($0)
                        }), in: 0...1
                ).frame(minWidth: 80)
                Text(f(frame.time) + " s")
                if let i = session.report.firstIssue {
                    Button("First issue", systemImage: "exclamationmark.triangle.fill") { jump(i) }.foregroundStyle(tint)
                } else {
                    Label("Within set limits", systemImage: "checkmark.circle.fill").foregroundStyle(tint)
                }
                Button("Setup…") {
                    document.playLoads(false)
                    editing = true
                }
                if session.plan.search != nil {
                    Button("Balance") { update(session.plan, balance: true) }.buttonStyle(.borderedProminent)
                }
                if let prior = original {
                    Button("Compare") {
                        try? document.presentLoads(prior, fraction: session.fraction)
                        original = session
                        note = ""
                    }
                }
                Button("Save study") {
                    let revision = document.part.package.manifest.revision
                    Task { do { try await document.saveLoads(session.plan, at: revision) } catch { document.report(error) } }
                }.disabled(session.plan == rig.dynamics)
                Button {
                    document.closeCompound()
                } label: {
                    Image(systemName: "xmark")
                }.help("Close without saving")
            }.disabled(busy)
            readings
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(note.isEmpty ? status : note).lineLimit(2).foregroundStyle(frame.passed ? style.secondary : Color.orange)
                Spacer()
                Text(joint.name + "   " + f(frame.positions[axis]) + (joint.linear ? " mm" : "°")).fontWeight(.medium)
            }.font(.caption)
        }.font(.callout).monospacedDigit().padding(.horizontal, 14).padding(.vertical, 8).background(style.ledger)
            .tint(style.controlTint).sheet(isPresented: $editing) {
                LoadEditor(plan: session.plan, rig: rig, index: axis) { update($0) }
            }
        Divider()
    }
}

private struct LoadEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var plan: RigDynamics
    let rig: CompoundMotion
    @State var index: Int
    let apply: (RigDynamics) -> Void
    @State private var source = ""
    @State private var advanced = false
    @State private var page = 0
    @State private var error = ""
    private func field(_ title: String, _ value: Binding<Double>) -> some View {
        TextField(title, value: value, format: .number.precision(.fractionLength(0...6))).multilineTextAlignment(.trailing)
    }
    private func optional(_ title: String, _ value: Binding<Double?>) -> some View {
        HStack {
            Toggle(title, isOn: Binding(get: { value.wrappedValue != nil }, set: { value.wrappedValue = $0 ? 1 : nil }))
            if value.wrappedValue != nil {
                field("", Binding(get: { value.wrappedValue ?? 0 }, set: { value.wrappedValue = $0 })).labelsHidden().frame(
                    width: 115)
            }
        }
    }
    @ViewBuilder private var trajectory: some View {
        Section("Trajectory") {
            field("Move time (s)", $plan.seconds)
            Picker("Joint", selection: $index) {
                ForEach(rig.joints.indices, id: \.self) { i in Text(rig.joints[i].name).tag(i) }
            }
            field(rig.joints[index].linear ? "Start (mm)" : "Start (°)", $plan.axes[index].start)
            field(rig.joints[index].linear ? "End (mm)" : "End (°)", $plan.axes[index].end)
            Picker(
                "Physical material",
                selection: Binding(
                    get: {
                        RigDynamics.Material.library.firstIndex { $0 == plan.axes[index].material }
                            ?? (plan.axes[index].material == nil ? -1 : -2)
                    },
                    set: { i in
                        if i != -2 { plan.axes[index].material = i < 0 ? nil : RigDynamics.Material.library[i] }
                    })
            ) {
                Text("Body densities, then fallback").tag(-1)
                if let mat = plan.axes[index].material, !RigDynamics.Material.library.contains(mat) {
                    Text(mat.name).tag(-2)
                }
                ForEach(RigDynamics.Material.library.indices, id: \.self) { i in
                    Text(RigDynamics.Material.library[i].name).tag(i)
                }
            }
        }
        Section("Applied load and limits") {
            optional("Added payload (kg)", $plan.axes[index].payloadKg)
            if plan.axes[index].payloadKg != nil {
                ForEach(0..<3, id: \.self) { i in
                    field(
                        "Rest " + ["X", "Y", "Z"][i] + " (mm)",
                        Binding(
                            get: { (plan.axes[index].payloadAt ?? rig.joints[index].pivot)[i] },
                            set: { v in
                                var at = plan.axes[index].payloadAt ?? rig.joints[index].pivot
                                at[i] = v
                                plan.axes[index].payloadAt = at
                            }))
                }
            }
            optional(rig.joints[index].linear ? "Thrust (N)" : "Torque (N·m)", $plan.axes[index].maxEffort)
            optional("Bearing (N)", $plan.axes[index].maxBearingN)
            optional("Drive power (W)", $plan.axes[index].maxPowerW)
        }
        Section("Spring assistance") {
            optional(rig.joints[index].linear ? "Spring (N/m)" : "Spring (N·m/rad)", $plan.axes[index].springRate)
            if plan.axes[index].springRate != nil {
                field(
                    rig.joints[index].linear ? "Rest (mm)" : "Rest (°)",
                    Binding(get: { plan.axes[index].neutral ?? 0 }, set: { plan.axes[index].neutral = $0 }))
            }
        }
    }

    @ViewBuilder private var materials: some View {
        Section("Material when a body has no density") { materialFields($plan.fallback) }
        Section("Link properties") {
            Picker("Joint", selection: $index) {
                ForEach(rig.joints.indices, id: \.self) { i in Text(rig.joints[i].name).tag(i) }
            }
            Toggle(
                "Override body densities",
                isOn: Binding(
                    get: { plan.axes[index].material != nil },
                    set: { plan.axes[index].material = $0 ? plan.fallback : nil }))
            if let material = Binding($plan.axes[index].material) { materialFields(material) }
        }
        Section("Weak-axis section estimate") {
            Toggle(
                "Check a cantilever",
                isOn: Binding(
                    get: { plan.axes[index].beam != nil },
                    set: {
                        plan.axes[index].beam =
                            $0
                            ? .init(
                                lengthMM: 100, widthMM: 20, heightMM: 10, wallMM: 0,
                                maxDeflectionMM: 1, direction: [1, 0, 0]) : nil
                    }))
            if let b = Binding($plan.axes[index].beam) {
                field("Span (mm)", b.lengthMM)
                field("Width (mm)", b.widthMM)
                field("Height (mm)", b.heightMM)
                field("Wall (mm, zero for solid)", b.wallMM)
                field("Maximum flex (mm)", b.maxDeflectionMM)
                vector("Beam direction", b.direction)
            }
        }
    }

    @ViewBuilder private func materialFields(_ m: Binding<RigDynamics.Material>) -> some View {
        TextField("Name", text: m.name)
        field("Density (kg/m³)", m.density)
        field("Elastic modulus (MPa)", m.youngMPa)
        field("Allowable stress (MPa)", m.yieldMPa)
    }
    private func vector(_ label: String, _ v: Binding<RigDynamics.V>) -> some View {
        LabeledContent(label) {
            ForEach(0..<3, id: \.self) { i in
                field(["X", "Y", "Z"][i], Binding(get: { v.wrappedValue[i] }, set: { v.wrappedValue[i] = $0 })).labelsHidden()
                    .frame(width: 78)
            }
        }
    }
    @ViewBuilder private var base: some View {
        Section("Horizontal support") {
            field("Gravity (m/s²)", Binding(get: { plan.gravity ?? 9.81 }, set: { plan.gravity = $0 }))
            Toggle(
                "Check ground pressure",
                isOn: Binding(
                    get: { plan.footprint != nil },
                    set: {
                        plan.footprint = $0 ? .init(center: .zero, widthMM: 200, depthMM: 200, marginMM: 10) : nil
                    }))
            if let f = Binding($plan.footprint) {
                vector("Center (mm)", f.center)
                field("Width along X (mm)", f.widthMM)
                field("Depth along Y (mm)", f.depthMM)
                field("Minimum edge margin (mm)", f.marginMM)
            }
        }
        Section("Counterbalance") {
            if let slide = rig.joints.firstIndex(where: { $0.linear }),
                let drive = rig.joints.firstIndex(where: { !$0.linear })
            {
                Toggle(
                    "Search slide positions",
                    isOn: Binding(
                        get: { plan.search != nil },
                        set: {
                            plan.search = $0 ? .init(slide: slide, drive: drive, lowMM: -50, highMM: 50) : nil
                        }))
                if let s = Binding($plan.search) {
                    Picker("Moving weight", selection: s.slide) {
                        ForEach(rig.joints.indices.filter { rig.joints[$0].linear }, id: \.self) { i in
                            Text(rig.joints[i].name).tag(i)
                        }
                    }
                    Picker("Bearing", selection: s.drive) {
                        ForEach(rig.joints.indices.filter { !rig.joints[$0].linear }, id: \.self) { i in
                            Text(rig.joints[i].name).tag(i)
                        }
                    }
                    field("First position (mm)", s.lowMM)
                    field("Last position (mm)", s.highMM)
                    Stepper("Positions · \(s.wrappedValue.steps)", value: s.steps, in: 2...101)
                    Toggle(
                        "Minimize bearing force instead of torque",
                        isOn: Binding(
                            get: { s.wrappedValue.minimizeBearing ?? false }, set: { s.wrappedValue.minimizeBearing = $0 }))
                    if s.wrappedValue.pivotOffsetsMM != nil {
                        Button("Keep original pivot") {
                            s.wrappedValue.pivotOffsetsMM = nil
                            plan.pivotJoint = nil
                            plan.pivotShiftMM = nil
                        }
                    }
                    Text("Advanced JSON can add ballast masses and pivot offsets. Use at most 256 combinations.").font(
                        .caption)
                }
            } else {
                Text("A counterbalance study needs a rotary joint and a separate sliding weight.")
            }
        }
    }
    private var form: some View {
        VStack {
            Picker("Study", selection: $page) {
                Text("Motion & loads").tag(0)
                Text("Materials & flex").tag(1)
                Text("Support & balance").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
            Form {
                switch page {
                case 0: trajectory
                case 1: materials
                default: base
                }
            }.formStyle(.grouped)
        }
    }
    var body: some View {
        VStack(alignment: .leading) {
            Text("Machine Loads").font(.title2.bold())
            if !advanced {
                form
            } else {
                Text("Advanced study · Edit material, section, spring, support and balance settings in document units.")
                TextEditor(text: $source).font(.system(.body, design: .monospaced))
            }
            if !error.isEmpty { Text(error).foregroundStyle(.orange) }
            HStack {
                if !advanced {
                    Button("Advanced JSON…") {
                        fillPoints()
                        let e = JSONEncoder()
                        e.outputFormatting = [.prettyPrinted, .sortedKeys]
                        if let bytes = try? e.encode(plan) {
                            source = String(decoding: bytes, as: UTF8.self)
                            advanced = true
                        }
                    }
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Calculate") {
                    do {
                        fillPoints()
                        let p = !advanced ? plan : try JSONDecoder().decode(RigDynamics.self, from: Data(source.utf8))
                        try p.validate(rig)
                        apply(p)
                        dismiss()
                    } catch { self.error = error.localizedDescription }
                }.keyboardShortcut(.defaultAction)
            }
        }.padding(18).frame(width: 520, height: 600)
    }
    private func fillPoints() {
        for i in plan.axes.indices where plan.axes[i].payloadKg != nil && plan.axes[i].payloadAt == nil {
            plan.axes[i].payloadAt = rig.joints[i].pivot
        }
    }
}
