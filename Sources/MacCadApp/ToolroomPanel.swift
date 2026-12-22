import SwiftUI
import MacCadCore
import MacCadSketch

/// Machine controls stay above the canvas. Each strip scrolls in a narrow workspace.
struct ToolroomPanel: View {
    typealias D = ToolroomDrive
    @CurrentWorkspaceStyle private var style
    @ObservedObject var document: SceneDocument
    let rig: CompoundMotion
    let drive: D
    let session: ToolroomSession
    enum Page: String, CaseIterable { case drive = "Drive", wheels = "Handwheels", chuck = "Chuck", cut = "Turning" }
    @State private var page = Page.drive
    @State private var axis = D.Axis.carriage
    @State private var jaw = 1
    @State private var check = false
    private var report: D.Report { drive.report(session.displayed) }
    private var state: D.State { session.manual }
    private var cutting: Bool { session.position != nil }
    private func send(_ command: D.Command) {
        document.updateToolroom { next,_ in try next.operate(command, drive:drive) }
    }
    private func change(_ action: (inout ToolroomSession) -> Void) {
        document.updateToolroom { next,_ in action(&next) }
    }
    private func menu(_ title: String, _ options: [String], _ index: Int, _ choose: @escaping (Int) -> Void) -> some View {
        Picker(title, selection: Binding(get:{ index },set:{ choose($0) })) {
            ForEach(options.indices, id:\.self) { i in Text(options[i]).tag(i) }
        }.fixedSize()
    }
    private func strip<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView(.horizontal, showsIndicators:false) {
            HStack(spacing:12, content:content).fixedSize().padding(.vertical,2)
        }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:10) {
                Button {
                    change { s in
                        if s.position == 1 { s.position = 0 }
                        s.playing.toggle()
                    }
                } label: {
                    Label(session.playing ? "Pause" : (cutting ? "Run cut" : "Run drive"),
                          systemImage:session.playing ? "pause.fill" : "play.fill")
                }.buttonStyle(.borderedProminent)
                ScrollView(.horizontal, showsIndicators:false) {
                    HStack(spacing:10) {
                        Picker("Controls", selection: Binding(get: { cutting ? .cut : page }, set: { p in
                            page = p
                            if p == .cut || cutting {
                                change { $0.playing = false; $0.position = p == .cut ? 0 : nil }
                            }
                        })) {
                            ForEach(Page.allCases.filter { $0 != .cut || rig.turning != nil },id:\.self) { Text($0.rawValue).tag($0) }
                        }.labelsHidden().pickerStyle(.segmented).fixedSize()
                        if !(drive.covers ?? []).isEmpty {
                            Toggle("Cutaway", isOn:Binding(get:{session.cutaway},set:{ value in change { $0.cutaway = value } }))
                                .toggleStyle(.button)
                        }
                        if rig.turning != nil {
                            Button("Check travel", systemImage:"checkmark.viewfinder") {
                                change { $0.playing = false }; check = true
                            }.popover(isPresented:$check) {
                                ToolroomCheckPanel(document:document, rig:rig, session:session)
                            }
                        }
                    }.fixedSize()
                }
                Button("Reset") { page = .drive; change { $0 = .init() } }
                Button("Done") { document.closeCompound() }
            }
            if cutting { cutStrip }
            else {
                switch page {
                case .drive, .cut: driveStrip
                case .wheels: wheelStrip
                case .chuck: chuckStrip
                }
            }
            strip {
                if let problem = session.message {
                    Label(problem,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                } else if let reading = session.frame?.reading {
                    Text(reading.phase).bold()
                    Text(String(format:"Ø %.2f mm    ·    %.1f mm³ removed    ·    %.2f mm thread",reading.diameterMM,reading.removedMM3,reading.threadLengthMM))
                    Text("Preview only").foregroundStyle(style.secondary)
                } else {
                    Text(String(format:"Spindle  %.3f rev",session.displayed.spindleTurns)).bold()
                    Text(String(format:"Screw  %.3f   ·   Feed rod  %.3f rev",session.displayed.leadScrewTurns,session.displayed.feedRodTurns))
                    ForEach(report.axes,id:\.axis) { row in
                        Text(row.axis.rawValue.capitalized + String(format:"  %.3f mm",row.droMM))
                    }
                    Text("Click a lever or drag a handwheel sideways. Hold ⇧ for fine travel.").foregroundStyle(style.secondary)
                }
            }.font(.caption).monospacedDigit()
        }.padding(.horizontal,14).padding(.vertical,7).background(style.ledger)
            .font(.callout).tint(style.controlTint)
    }

    private var driveStrip: some View {
        strip {
            menu("Range",drive.gears.map(\.name),state.gear) { send(.init(gear:$0)) }
            Picker("Direction", selection:Binding(get:{state.direction},set:{send(.init(direction:$0))})) {
                ForEach(D.Direction.allCases,id:\.self) { Text($0.rawValue.capitalized).tag($0) }
            }.labelsHidden().accessibilityLabel("Direction")
            Toggle("Clutch",isOn:Binding(get:{state.clutch},set:{send(.init(clutch:$0))}))
            Picker("Engage", selection:Binding(get:{state.engagement},set:{send(.init(engagement:$0))})) {
                ForEach(D.Engagement.allCases,id:\.self) { e in
                    Text(e == .thread ? "Half-nut" : e.rawValue.capitalized).tag(e)
                }
            }
            menu("Feed",drive.feeds.map(\.name),state.feed) { send(.init(feed:$0)) }
            menu("Thread",drive.threads.map(\.name),state.thread) { send(.init(thread:$0)) }
            Button("+1 turn") { send(.init(turns:1)) }.help("Turn the input shaft one revolution")
            Text("Input RPM")
            TextField("Input RPM", value:Binding(get:{session.rpm},set:{ value in change { $0.rpm = value } }),
                      format:.number).frame(width:54)
        }
    }

    private var wheelStrip: some View {
        strip {
            if let slide = drive.axes.first(where:{$0.axis == axis}) ?? drive.axes.first,
               let reading = report.axes.first(where:{$0.axis == slide.axis}) {
                Picker("Axis",selection:Binding(get:{slide.axis},set:{axis=$0})) {
                    ForEach(drive.axes,id:\.axis) { a in Text(a.axis.rawValue.capitalized).tag(a.axis) }
                }
                Button("−1 turn") { send(.init(wheel:slide.axis,wheelTurns:-1)) }
                Button("−1 div") { send(.init(wheel:slide.axis,wheelTurns:-1/Double(slide.divisions))) }
                Text(String(format:"%.1f / %d",reading.graduation,slide.divisions)).monospacedDigit()
                Button("+1 div") { send(.init(wheel:slide.axis,wheelTurns:1/Double(slide.divisions))) }
                Button("+1 turn") { send(.init(wheel:slide.axis,wheelTurns:1)) }
                Button("Zero DRO") { send(.init(zero:slide.axis)) }
                Text(String(format:"Play %.3f / %.3f mm    ·    Limits %.1f … %.1f mm",
                            reading.freePlayMM,slide.backlash,slide.minimum,slide.maximum))
            } else { Text("This rig has no handwheels.") }
        }
    }

    private var chuckStrip: some View {
        strip {
            Picker("Workholding",selection:Binding(get:{report.chuck},set:{send(.init(chuck:$0))})) {
                ForEach(drive.chuckSets?.map(\.chuck) ?? D.Chuck.allCases,id:\.self) { c in
                    Text(c == .independent ? "Independent four-jaw" : c.rawValue.capitalized).tag(c)
                }
            }
            let independent = report.chuck == .independent
            if independent {
                Picker("Jaw",selection:$jaw) {
                    ForEach(1...4,id:\.self) { Text("\($0)").tag($0) }
                }.pickerStyle(.segmented)
            }
            let value = state.openings[independent ? jaw-1 : 0]
            Text("Radial offset")
            if drive.jawMinimum < drive.jawMaximum {
                Slider(value:Binding(get:{value},set:{send(.init(jaw:independent ? jaw : nil,openingMM:$0))}),
                       in:drive.jawMinimum...drive.jawMaximum).frame(width:168)
            }
            TextField("Offset", value:Binding(get:{value},set:{send(.init(jaw:independent ? jaw : nil,openingMM:$0))}),
                      format:.number).frame(width:60)
            Text("mm")
            Button("Home") { send(.init(jaw:independent ? jaw : nil,openingMM:0)) }
        }
    }

    private var cutStrip: some View {
        HStack {
            Text("Stock")
            Slider(value:Binding(get:{session.position ?? 0},set:{ value in
                change { $0.playing = false; $0.position = value }
            }),in:0...1)
            Text((session.position ?? 0).formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit().frame(width:44)
            Picker("Duration",selection:Binding(get:{session.cutSeconds},set:{value in change { $0.cutSeconds = value }})) {
                ForEach(Array(Set([8.0,16,30,60,session.cutSeconds])).sorted(),id:\.self) { Text("\($0.formatted()) s").tag($0) }
            }.frame(width:140)
            Button("Hand controls") { page = .drive; change { $0.position = nil; $0.playing = false } }
        }
    }
}

private struct ToolroomCheckPanel: View {
    @ObservedObject var document: SceneDocument
    let rig: CompoundMotion
    let session: ToolroomSession
    @State private var samples = 24
    @State private var gap = 0.0
    @State private var report: ToolroomCut.Report?
    @State private var error: String?
    @State private var request: UUID?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Label("Tool and fixture clearance",systemImage:"checkmark.viewfinder").font(.headline)
            HStack {
                Stepper("\(samples) intervals", value:$samples,in:1...128)
                Text("Gap (mm)")
                TextField("Gap",value:$gap,format:.number).frame(width:66)
            }.disabled(request != nil)
            .onChange(of:samples) { report = nil }
            .onChange(of:gap) { report = nil }
            if let report {
                Label(report.passed ? "Clear at \(report.posesChecked) poses" : report.complete ? "Conflict found" : "Incomplete check",
                      systemImage:report.passed ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(report.passed ? Color.mint : .orange)
                if let hit = report.firstConflict {
                    let names = document.part.package.manifest.bodies
                    Text([hit.tool,hit.obstacle].map { id in names.first(where:{$0.id == id})?.name ?? id.description }.joined(separator:"  /  "))
                    if let gap = hit.gapMM { Text(String(format:"Gap %.3f mm at %.1f%%",gap,hit.fraction * 100)) }
                    if let overlap = hit.overlapMM3 { Text(String(format:"Overlap %.3f mm³ at %.1f%%",overlap,hit.fraction * 100)) }
                    Button("Show first conflict") {
                        document.updateToolroom { s,_ in s.position = hit.fraction; s.playing = false }
                        dismiss()
                    }
                }
                if let issue = report.issues.first { Text(issue) }
            }
            if let error { Text(error).foregroundStyle(.orange) }
            Text("Samples the full turning cycle and pass transitions. Excludes stock and internal fits. Motion between samples is unverified.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            HStack {
                Button("Check travel") { report = nil; error = nil; request = UUID() }.disabled(request != nil)
                if request != nil {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { request = nil }
                }
            }
        }.frame(width:348).padding().task(id:request) {
            guard let token = request else { return }
            do {
                let part = document.part
                let value = try await ToolroomCut.check(session.profile(rig),in:part,samples:samples,clearanceMM:gap,
                                                        from:session.manual,using:document.geometry)
                guard token == request, document.part.evaluationID == part.evaluationID else { return }
                report = value
            } catch { if request == token { self.error = error.localizedDescription } }
            if request == token { request = nil }
        }
    }
}
